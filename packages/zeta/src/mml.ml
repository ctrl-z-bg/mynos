(* MML (MSX BASIC's PLAY dialect) to the per-channel event streams that
   runtime/music.asm plays: msxdsl's mml.py (compile_song), byte for byte.

   A-G [#|+|-] [len] [.]  note;  R [len] [.]  rest;  N n  note number;
   O n  < >  octave;  L n [.]  default length;  T n  tempo;  V n  volume;
   &  tie;  [ ... ] n  repeat (the outermost a loop in the stream).
   24 ticks a quarter note; lengths that are not whole ticks are rounded on
   a running total (Python's round: half to even).

   Stream: 0x00-0x0F p  note (period high, then low); 0x80-0x8F volume;
   0x90 rest; 0x91 hold; 0x92 d length; 0x93 n repeat; 0x94 repeat end;
   0x95 loop; 0x96 stop; 0x97 t tempo; 0x98 release. The image: three
   little-endian offsets, then the streams.

   An SCC song (compile_song ~scc:true, runtime/scc.asm): five channels
   (a to e), the SCC's periods (its clock over 32 (p + 1)), and `@n`:
   0x9A n, the n-th wave (the program's `wave`s, in their order). *)

exception Error of string

let err fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

let tpq = 24
(* the AY's clock, twice (the MSX's: 3,579,545 / 2; a Spectrum 128K's
   3,546,900 / 2), and the CPU's for the beeper: the machine built's *)
let psg_clock = ref 3579545.
let cpu_clock = ref 3_500_000

let op_vol = 0x80 and op_rest = 0x90 and op_hold = 0x91 and op_len = 0x92 and op_rep = 0x93
and op_endrep = 0x94 and op_loop = 0x95 and op_stop = 0x96 and op_tempo = 0x97 and op_release = 0x98
and op_wave = 0x9A
let release_min = 6

(* exact fractions *)
let rec gcd a b = if b = 0 then abs a else gcd b (a mod b)
let q n d = let g = gcd n d in let g = if g = 0 then 1 else g in
  if d < 0 then (- n / g, - d / g) else (n / g, d / g)
let qadd (a, b) (c, d) = q (a * d + c * b) (b * d)
let qdiv2 (a, b) = q a (b * 2)
let qmul_int (a, b) k = q (a * k) b

(* Python's round of a Fraction: to the nearest, half to even *)
let qround (n, d) =
  let fl = if n >= 0 then n / d else - ((- n + d - 1) / d) in
  let r2 = 2 * (n - fl * d) in
  if r2 < d then fl else if r2 > d then fl + 1 else if fl land 1 = 0 then fl else fl + 1

(* Python's round of a float: half to even too *)
let fround x =
  let fl = Float.floor x in
  let diff = x -. fl in
  if diff < 0.5 then int_of_float fl
  else if diff > 0.5 then int_of_float fl + 1
  else let f = int_of_float fl in if f land 1 = 0 then f else f + 1

let period_of pitch =
  let f = 440.0 *. (2.0 ** (float_of_int (pitch - 57) /. 12.0)) in
  max 1 (min 4095 (fround (!psg_clock /. 32. /. f)))

(* the SCC's: a channel steps through its 32 samples at 3,579,545 / (p + 1) *)
let scc_period_of pitch =
  let f = 440.0 *. (2.0 ** (float_of_int (pitch - 57) /. 12.0)) in
  max 9 (min 4095 (fround (3579545. /. 32. /. f) - 1))

(* an AY period of the MSX (SPEC §B3) for the machine built: the same pitch *)
let rescale p = if !psg_clock = 3579545. then p else max 1 (min 4095 (fround (float_of_int p *. !psg_clock /. 3579545.)))

(* ---------------------------------------------------------------- parser *)

type item =
  | Note of int option * int option * int * bool ref        (* semitone, length, dots, tie *)
  | Nabs of int * int * bool ref                            (* N n, dots, tie *)
  | Oct of int | Down | Up
  | Len of int * int
  | Tempo of int
  | Vol of int
  | Wave of int
  | Rep of item list * int

let semi = function 'C' -> Some 0 | 'D' -> Some 2 | 'E' -> Some 4 | 'F' -> Some 5
                  | 'G' -> Some 7 | 'A' -> Some 9 | 'B' -> Some 11 | _ -> None

let parse ch text =
  let s = String.uppercase_ascii text |> String.to_seq
          |> Seq.filter (fun c -> not (List.mem c [ ' '; '\t'; '\n'; '\r'; '\011'; '\012' ])) |> String.of_seq in
  let n = String.length s in
  let i = ref 0 in
  let fail msg =
    let a = max 0 (!i - 8) in
    let ctx = String.sub s a (min (n - a) (!i + 8 - a)) in
    err "MML channel %c: %s at position %d (...%s...)" ch msg !i ctx in
  let peek () = if !i < n then s.[!i] else '\000' in
  let num lo hi what =
    let j = !i in
    while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do incr i done;
    if j = !i then None
    else begin
      let v = int_of_string (String.sub s j (!i - j)) in
      if v < lo || v > hi then (i := j; fail (Printf.sprintf "%s %d out of range %d..%d" what v lo hi));
      Some v
    end in
  let dots () = let k = ref 0 in while peek () = '.' do incr i; incr k done; !k in
  let rec items depth =
    let out = ref [] in
    let fin = ref false in
    while not !fin && !i < n do
      let c = s.[!i] in
      incr i;
      (match semi c with
       | Some st ->
         let acc = ref 0 in
         while peek () = '#' || peek () = '+' || peek () = '-' do
           acc := !acc + (if peek () = '-' then -1 else 1); incr i done;
         let ln = num 1 64 "length" in
         let d = dots () in
         out := Note (Some (st + !acc), ln, d, ref false) :: !out
       | None ->
         match c with
         | 'R' -> let ln = num 1 64 "length" in out := Note (None, ln, dots (), ref false) :: !out
         | 'N' ->
           (match num 0 96 "note number" with
            | None -> fail "N needs a number"
            | Some k -> out := Nabs (k, dots (), ref false) :: !out)
         | 'O' -> (match num 1 8 "octave" with None -> fail "O needs a number" | Some k -> out := Oct k :: !out)
         | '<' -> out := Down :: !out
         | '>' -> out := Up :: !out
         | 'L' -> (match num 1 64 "length" with None -> fail "L needs a number" | Some k -> out := Len (k, dots ()) :: !out)
         | 'T' -> (match num 32 255 "tempo" with None -> fail "T needs a number" | Some k -> out := Tempo k :: !out)
         | 'V' -> (match num 0 15 "volume" with None -> fail "V needs a number" | Some k -> out := Vol k :: !out)
         | '@' -> (match num 0 255 "wave" with None -> fail "@ needs a wave's number" | Some k -> out := Wave k :: !out)
         | '&' ->
           (match !out with
            | (Note (_, _, _, t) | Nabs (_, _, t)) :: _ -> t := true
            | _ -> fail "`&` must follow a note")
         | '[' ->
           let body = items (depth + 1) in
           if !i > n || s.[!i - 1] <> ']' then fail "missing `]`";
           let k = num 1 255 "repeat count" in
           out := Rep (body, Option.value k ~default:2) :: !out
         | ']' -> if depth = 0 then fail "`]` without `[`"; fin := true
         | c -> decr i; fail (Printf.sprintf "unknown MML command `%c`" c))
    done;
    if not !fin && depth > 0 then fail "missing `]`";
    List.rev !out in
  items 0

(* ---------------------------------------------------------------- compiler *)

(* the highest `@k` an SCC song named (the program checks its waves) *)
let wave_max = ref (-1)

type chan = {
  ch : char;
  mutable octave : int;
  mutable deflen : int * int;
  out : int Dynarray.t;
  mutable cur_len : int option;
  mutable t : int * int;
  mutable tick : int;
  mutable pending : (int option * int * bool) option;
  period : int -> int;
}

let dur c ln dots =
  let ln, dots = match ln with Some l -> l, dots | None -> let l, d0 = c.deflen in l, (if dots <> 0 then dots else d0) in
  let qq = q (4 * tpq) ln in
  let add = ref qq and f = ref qq in
  for _ = 1 to dots do f := qdiv2 !f; add := qadd !add !f done;
  !add

let advance c d =
  c.t <- qadd c.t d;
  let e = qround c.t in
  let k = e - c.tick in
  c.tick <- e; k

let push c l = List.iter (Dynarray.add_last c.out) l

let setlen c k = if c.cur_len <> Some k then (push c [ op_len; k ]; c.cur_len <- Some k)

let flush c =
  match c.pending with
  | None -> ()
  | Some (pitch, ticks, tie) ->
    c.pending <- None;
    if ticks > 0 then
      match pitch with
      | None ->
        let t = ref ticks in
        while !t > 0 do let k = min !t 255 in t := !t - k; setlen c k; push c [ op_rest ] done
      | Some p ->
        let per = c.period p in
        if not tie && release_min <= ticks && ticks <= 256 then begin
          setlen c (ticks - 1); push c [ per lsr 8; per land 0xFF; op_release ]
        end else begin
          let t = ref ticks and first = ref true in
          while !t > 0 do
            let k = min !t 255 in
            t := !t - k; setlen c k;
            if !first then push c [ per lsr 8; per land 0xFF ] else push c [ op_hold ];
            first := false
          done
        end

let note c pitch d tie =
  let ticks = advance c d in
  match c.pending with
  | Some (pp, pt, true) when pp = pitch && pitch <> None -> c.pending <- Some (pp, pt + ticks, tie)
  | _ -> flush c; c.pending <- Some (pitch, ticks, tie)

let emit c l = flush c; push c l

let loopable c body =
  let oct_ = ref c.octave and dl = ref c.deflen and ok = ref true in
  let rec walk l = List.iter (function
      | (Note _ | Nabs _) as it ->
        let ln, dots = match it with Note (_, ln, d, _) -> ln, d | Nabs (_, d, _) -> None, d | _ -> assert false in
        let ln, dots = match ln with Some l -> l, dots | None -> let l, d0 = !dl in l, (if dots <> 0 then dots else d0) in
        let qq = q (4 * tpq) ln in
        let f = ref qq and add = ref qq in
        for _ = 1 to dots do f := qdiv2 !f; add := qadd !add !f done;
        if snd !add <> 1 then ok := false
      | Oct k -> oct_ := k
      | Down -> decr oct_
      | Up -> incr oct_
      | Len (k, d) -> dl := (k, d)
      | Rep (b, k) -> for _ = 1 to k do walk b done
      | Tempo _ | Vol _ | Wave _ -> ()) l in
  walk body;
  !ok && !oct_ = c.octave && !dl = c.deflen && snd c.t = 1

let rec run c ?(top = true) items =
  List.iter (fun it ->
      match it with
      | Note _ | Nabs _ ->
        let pitch, ln, dots, tie = match it with
          | Nabs (k, d, t) -> (if k = 0 then None else Some ((k - 1) / 12 * 12 + 12 + (k - 1) mod 12)), None, d, t
          | Note (st, ln, d, t) -> Option.map (fun s -> c.octave * 12 + s) st, ln, d, t
          | _ -> assert false in
        (match pitch with Some p when p < 11 || p > 108 -> err "MML channel %c: note out of range" c.ch | _ -> ());
        note c pitch (dur c ln dots) !tie
      | Oct k -> c.octave <- k
      | Down -> if c.octave = 1 then err "MML channel %c: `<` below octave 1" c.ch; c.octave <- c.octave - 1
      | Up -> if c.octave = 8 then err "MML channel %c: `>` above octave 8" c.ch; c.octave <- c.octave + 1
      | Len (k, d) -> c.deflen <- (k, d)
      | Tempo k -> emit c [ op_tempo; k ]
      | Vol k -> emit c [ op_vol lor k ]
      | Wave k -> wave_max := max !wave_max k; emit c [ op_wave; k ]
      | Rep (body, k) ->
        if top && k > 1 && loopable c body then repeat c body k
        else for _ = 1 to k do run c ~top:false body done) items

and repeat c body k =
  flush c;
  push c [ op_rep; k ];
  let m0 = Dynarray.length c.out and t0 = c.t and tick0 = c.tick and oct0 = c.octave and dl0 = c.deflen in
  let len0 = c.cur_len in
  (try
     List.iter (fun force ->
         c.cur_len <- (if force then None else len0);
         run c ~top:false body;
         flush c;
         if force || c.cur_len = len0 then raise Exit;
         Dynarray.truncate c.out m0;
         c.t <- t0; c.tick <- tick0; c.octave <- oct0; c.deflen <- dl0) [ false; true ]
   with Exit -> ());
  let cl = match c.cur_len with Some l -> l | None -> -1 in
  if Dynarray.length c.out > m0 + 1 && Dynarray.get c.out m0 = op_len && Dynarray.get c.out (m0 + 1) = cl then begin
    Dynarray.set c.out (m0 - 2) op_len; Dynarray.set c.out (m0 - 1) cl;
    Dynarray.set c.out m0 op_rep; Dynarray.set c.out (m0 + 1) k
  end;
  push c [ op_endrep ];
  let body_ticks = c.tick - tick0 in
  c.t <- qadd c.t (qmul_int (body_ticks, 1) (k - 1));
  c.tick <- c.tick + body_ticks * (k - 1)

(* the song's image and each channel's length in ticks *)
let compile_song ?(loop = true) ?volume ?(scc = false) (channels : string list) =
  let nch = if scc then 5 else 3 in
  let channels = channels @ List.init (max 0 (nch - List.length channels)) (fun _ -> "") in
  if List.length channels <> nch then
    err (if scc then "an SCC song has at most 5 channels (a to e)" else "a song has at most 3 channels (a, b, c)");
  let res = List.mapi (fun i text ->
      let ch = "abcde".[i] in
      let items = parse ch text in
      let rec has_wave l = List.exists (function Wave _ -> true | Rep (b, _) -> has_wave b | _ -> false) l in
      if not scc && has_wave items then err "MML channel %c: `@` (a wave) is an SCC song's (song … = scc)" ch;
      let c = { ch; octave = 4; deflen = (4, 0); out = Dynarray.create (); cur_len = None; t = (0, 1); tick = 0;
                pending = None; period = (if scc then scc_period_of else period_of) } in
      (match volume with Some v -> push c [ op_vol lor v ] | None -> ());
      run c items;
      flush c;
      push c [ (if loop && c.tick > 0 then op_loop else op_stop) ];
      Dynarray.to_list c.out, c.tick) channels in
  if loop then begin
    let sounding = List.sort_uniq compare (List.filter (( <> ) 0) (List.map snd res)) in
    if List.length sounding > 1 then
      err "looping song: channels have different lengths (%s ticks, 24 a quarter): pad with rests or say once"
        (String.concat ", " (List.mapi (fun i (_, t) -> Printf.sprintf "%c %d" "abcde".[i] t) res))
  end;
  let data = Dynarray.of_list (List.init (2 * nch) (fun _ -> 0)) in
  List.iteri (fun i (s, _) ->
      let off = Dynarray.length data in
      Dynarray.set data (2 * i) (off land 0xFF); Dynarray.set data (2 * i + 1) (off lsr 8);
      List.iter (Dynarray.add_last data) s) res;
  Dynarray.to_list data, List.map snd res

(* an effect (msxdsl's Sfx): one entry a frame, volume 0..15 and a period
   (a tone's 12 bits, or with noise the 5-bit noise period); a shorter
   period list repeats its last value. Flags byte, then volume, period low,
   period high a frame, then 0xFF. *)
let sfx ~noise (vol : int list) (per : int list) =
  if vol = [] then err "sfx: an empty volume list";
  if List.exists (fun v -> v < 0 || v > 15) vol then err "sfx: volumes are 0..15";
  let per = if per = [] then [ 0 ] else per in
  let last = List.nth per (List.length per - 1) in
  let per = per @ List.init (max 0 (List.length vol - List.length per)) (fun _ -> last) in
  let lim = if noise then 31 else 4095 in
  if List.exists (fun p -> p < 0 || p > lim) per then
    err "sfx: periods are 0..%d%s" lim (if noise then " (noise)" else "");
  ((if noise then 1 else 0) :: List.concat (List.mapi (fun i v -> let p = List.nth per i in [ v; p land 0xFF; p lsr 8 ]) vol))
  @ [ 0xFF ]

(* {1 The beeper (ZX 48K)}

   An effect a step a frame, each sounding [ms] milliseconds within the
   frame (SPEC §B3): a flags byte (1: noise), then per step the delay of a
   half period in the player's loop (26 T an iteration; 1 for a silent
   step) and the half periods to play (0: silent), two little-endian
   words each, then a 0 word. *)
let beep ~noise ~ms (steps : int option list) =
  let w v = [ v land 0xFF; (v lsr 8) land 0xFF ] in
  let step = function
    | None -> w 1 @ w 0
    | Some hz ->
      let hz = max 50 (min 20000 hz) in
      let half = !cpu_clock / (2 * hz) in
      w (max 1 ((half - 40) / 26)) @ w (max 1 (ms * (!cpu_clock / 1000) / half)) in
  ((if noise then 1 else 0) :: List.concat_map step steps) @ w 0

(* a tone's beep (the derived beep): the AY's period as a frequency on the
   MSX's clock, a step at volume 0 silent; noise steps for noise *)
let beep_of_tone ~noise (vol : int list) (per : int list) =
  let per = if per = [] then [ 0 ] else per in
  let last = List.nth per (List.length per - 1) in
  let per = per @ List.init (max 0 (List.length vol - List.length per)) (fun _ -> last) in
  beep ~noise ~ms:3 (List.mapi (fun i v ->
      let p = List.nth per i in
      if v = 0 then None
      else if noise then Some (1200 + 60 * (p land 31))
      else Some (fround (1789772.5 /. (16. *. float_of_int (max 1 p))))) vol)

(* a song kept in a text file (msxdsl's Song.from_file, mml.parse_file):
   `;` comments, `A: <mml>`, `B:`, `C:` append to that channel (over
   several lines too, any case), blank lines ignored, an optional header
   `loop: yes|no`. The three channels' texts, and the header's loop *)
let parse_file ?(scc = false) name text =
  let chans = Array.make (if scc then 5 else 3) [] and loop = ref None in
  List.iteri (fun i raw ->
      let n = i + 1 in
      let line = String.trim (match String.index_opt raw ';' with Some k -> String.sub raw 0 k | None -> raw) in
      if line <> "" then begin
        let key, body = match String.index_opt line ':' with
          | Some k -> String.lowercase_ascii (String.trim (String.sub line 0 k)),
                      String.trim (String.sub line (k + 1) (String.length line - k - 1))
          | None -> "", "" in
        match key with
        | "a" | "b" | "c" -> let c = Char.code key.[0] - Char.code 'a' in chans.(c) <- body :: chans.(c)
        | "d" | "e" when scc -> let c = Char.code key.[0] - Char.code 'a' in chans.(c) <- body :: chans.(c)
        | "loop" ->
          (match String.lowercase_ascii body with
           | "yes" | "true" | "1" -> loop := Some true
           | "no" | "false" | "0" -> loop := Some false
           | _ -> err "%s:%d: loop: %s: yes or no" name n body)
        | _ -> err "%s:%d: unknown tag %s (a line is `A: <mml>`, `B:`, `C:`, `loop: yes|no` or a `;` comment)"
                 name n (List.hd (String.split_on_char ' ' line))
      end) (String.split_on_char '\n' text);
  Array.to_list (Array.map (fun l -> String.concat " " (List.rev l)) chans), !loop

(* an ayFX bank (.afb, AY Sound FX Editor; msxdsl's audio.parse_afb): its
   effects, each its name (None: none) and its bytes, to the D0 20 end *)
let afx_end (d : string) start =
  let n = String.length d in
  let rec go i =
    if i >= n then err "an ayFX effect without the D0 20 end marker";
    let f = Char.code d.[i] in
    let i = i + 1 in
    let i = if f land 0x20 <> 0 then i + 2 else i in
    if f land 0x40 <> 0 then begin
      if i >= n then err "an ayFX effect cut in the middle of a frame";
      if Char.code d.[i] >= 0x20 then i + 1 else go (i + 1)
    end else go i in
  go start

let parse_afb (d : string) =
  let len = String.length d in
  if len = 0 then err "an empty ayFX bank";
  let n = match Char.code d.[0] with 0 -> 256 | n -> n in
  if len < 1 + 2 * n then err "ayFX bank: %d effects but the offset table is cut" n;
  let w i = Char.code d.[i] lor (Char.code d.[i + 1] lsl 8) in
  let off k = (w (1 + 2 * k) + 2 + 2 * k) land 0xFFFF in
  List.init n (fun k ->
      let o = off k in
      if o >= len then err "ayFX bank: effect %d points outside the file" k;
      let e = afx_end d o in
      let name =
        if e >= len then None
        else
          let later = List.filter (fun x -> x > o) (List.init n off) in
          let lim = List.fold_left min len later in
          match String.index_from_opt d e '\000' with
          | Some z when z < lim && z > e -> Some (String.sub d e (z - e))
          | _ -> None in
      name, List.init (e - o) (fun i -> Char.code d.[o + i]))

(* an ayFX effect's beep (ZX 48K: the derived beep, as a tone's): its
   frames as msxdsl's ayfx_frames reads them (a flags byte: volume, bit 4
   tone off, bit 5 a tone period follows, bit 6 a noise period follows,
   bit 7 noise off; the noise period 0x20 up ends it); a frame with the
   tone on sounds its period, one with the noise only a noise step, the
   others are silent; the effect is noise when most of its sounding
   frames are noise only *)
let beep_of_afx (data : int list) =
  let d = Array.of_list data in
  let n = Array.length d in
  let rec frames i tone noise acc =
    if i >= n then List.rev acc
    else begin
      let f = d.(i) in
      let i = i + 1 in
      let tone, i = if f land 0x20 <> 0 && i + 1 < n then d.(i) lor (d.(i + 1) lsl 8), i + 2 else tone, i in
      if f land 0x40 <> 0 && i < n && d.(i) >= 0x20 then List.rev acc
      else begin
        let noise, i = if f land 0x40 <> 0 && i < n then d.(i), i + 1 else noise, i in
        frames i tone noise ((f land 15, tone, noise, f land 0x10 = 0, f land 0x80 = 0) :: acc)
      end
    end in
  let fr = frames 0 0 0 [] in
  let sounding = List.filter (fun (v, _, _, t, nz) -> v > 0 && (t || nz)) fr in
  let noisy = List.length (List.filter (fun (_, _, _, t, _) -> not t) sounding) in
  let noise = 2 * noisy > List.length sounding in
  beep ~noise ~ms:3 (List.map (fun (v, tone, nz, ton, non) ->
      if v = 0 then None
      else if ton && not noise then Some (fround (1789772.5 /. (16. *. float_of_int (max 1 tone))))
      else if non || ton then Some (1200 + 60 * (nz land 31))
      else None) fr)

(* ---------------------------------------------------------------- PT3 tables *)

(* msxdsl's audio.note_table / volume_table: the 96 tone periods of PT3
   tone table [number] (0..3) for a module of version 3.[version], and the
   256-byte volume table (entry volume * 16 + amplitude) *)
let pt3_base = function
  | "PT" -> [| 0x0C22; 0x0B73; 0x0ACF; 0x0A33; 0x09A1; 0x0917; 0x0894; 0x0819; 0x07A4; 0x0737; 0x06CF; 0x066D |]
  | "ST" -> [| 0x0EF8; 0x0E10; 0x0D60; 0x0C80; 0x0BD8; 0x0B28; 0x0A88; 0x09F0; 0x0960; 0x08E0; 0x0858; 0x07E0 |]
  | "ASM_OLD" -> [| 0x0D3E; 0x0C80; 0x0BCC; 0x0B22; 0x0A82; 0x09EC; 0x095C; 0x08D6; 0x0858; 0x07E0; 0x076E; 0x0704 |]
  | "ASM" -> [| 0x0D10; 0x0C55; 0x0BA4; 0x0AFC; 0x0A5F; 0x09CA; 0x093D; 0x08B8; 0x083B; 0x07C5; 0x0755; 0x06EC |]
  | _ (* RS *) -> [| 0x0CDA; 0x0C22; 0x0B73; 0x0ACF; 0x0A33; 0x09A1; 0x0917; 0x0894; 0x0819; 0x07A4; 0x0737; 0x06CF |]

let pt3_corr = function
  | "PT_OLD" -> List.map (fun n -> n, -1) [ 0; 2; 4; 5; 6; 7; 9; 10; 12; 18; 30 ]
  | "PT" -> List.map (fun n -> n, -1) [ 14; 16; 17; 19; 21; 22; 24; 42; 94; 95 ]
  | "ST" -> [ 46, -1 ]
  | "ASM_OLD" -> List.map (fun n -> n, -1) [ 24; 27; 38; 41; 47; 56 ]
                 @ List.map (fun n -> n, 1) [ 65; 70; 78; 79; 80; 83; 84; 85; 86; 87; 87 ]
  | "ASM" -> List.map (fun n -> n, -1) [ 13; 16; 18; 20; 21; 29; 38; 47; 93; 94; 95 ]
  | "RS_OLD" -> List.map (fun n -> n, -1) [ 15; 17; 18; 20; 22; 23; 25; 95 ]
  | _ (* RS *) -> List.map (fun n -> n, -1) [ 43; 15; 17; 18; 20; 22; 23; 25; 95 ]

let pt3_note_table number version =
  let old = version < 4 in
  let base, rnd, corr = match number land 3, old with
    | 0, false -> "PT", true, "PT" | 0, true -> "PT", false, "PT_OLD"
    | 1, _ -> "ST", false, "ST"
    | 2, false -> "ASM", true, "ASM" | 2, true -> "ASM_OLD", true, "ASM_OLD"
    | _, false -> "RS", true, "RS" | _, true -> "RS", true, "RS_OLD" in
  let nt = Array.make 96 0 in
  Array.iteri (fun n b ->
      let v = ref (b * 2) in
      for o = 0 to 7 do
        let out = !v land 1 in
        v := !v lsr 1;
        nt.(o * 12 + n) <- !v + (if rnd then out else 0)
      done) (pt3_base base);
  if base = "ST" then nt.(23) <- (nt.(23) land 0xFF00) lor 0xFD;
  List.iter (fun (n, d) -> nt.(n) <- (nt.(n) land 0xFF00) lor ((nt.(n) + d) land 0xFF)) (pt3_corr corr);
  Array.to_list nt

let pt3_volume_table version =
  let nw = version >= 5 in
  let vt = ref (List.init 16 (fun _ -> 0)) in
  let step = ref (if nw then 0 else 0x10) in
  for _v = 1 to 15 do
    step := !step + (if nw then 0x11 else 0x10);
    vt := !vt @ List.init 16 (fun a ->
        let x = a * !step in
        ((x lsr 8) + (if nw then (x lsr 7) land 1 else 0)) land 0xFF);
    if nw && !step = 0x77 then step := 0x78
  done;
  !vt

(* ---------------------------------------------------------------- the 48K's beeper *)

(* a song for the 48K's beeper (runtime/zx.asm's zbs_halt): channels a and b
   (c, if any, is not played), each note as it is timed (T, L, lengths,
   dots, ties, repeats; V is ignored), cut 1/8 short (at most 20 ms)
   unless tied. The song as segments where neither voice changes: the
   segment's length in turns of the player's loop (loop_rate a second),
   then each voice's phase step (a 16-bit accumulator whose bit 12 is
   the square: f = loop_rate x step / 8192; 0 silent); 6 bytes each,
   little-endian, ended by a length of 0; before them a byte, 1 when the
   song starts again at its end, 0 when it stops there (once). *)
let beeper_song ?(loop = true) ~loop_rate (channels : string list) =
  let voice ch text =
    let items = parse ch text in
    let octave = ref 4 and deflen = ref (4, 0) and tempo = ref 120. and t = ref 0. in
    let notes = ref [] in             (* (start, end, pitch option, tied), latest first *)
    let length ln dots =
      let k, d = match ln with Some k -> k, dots | None -> fst !deflen, (if dots > 0 then dots else snd !deflen) in
      let base = 4. /. float_of_int k *. 60. /. !tempo in
      let r = ref base and add = ref (base /. 2.) in
      for _ = 1 to d do r := !r +. !add; add := !add /. 2. done;
      !r in
    let rec walk items =
      List.iter (fun it ->
          match it with
          | Note (st, ln, dots, tie) ->
            let d = length ln dots in
            let p = Option.map (fun s -> !octave * 12 + s) st in
            notes := (!t, !t +. d, p, !tie) :: !notes;
            t := !t +. d
          | Nabs (k, dots, tie) ->
            let d = length None dots in
            let p = if k = 0 then None else Some ((k - 1) / 12 * 12 + 12 + (k - 1) mod 12) in
            notes := (!t, !t +. d, p, !tie) :: !notes;
            t := !t +. d
          | Oct k -> octave := k
          | Down -> decr octave
          | Up -> incr octave
          | Len (k, d) -> deflen := (k, d)
          | Tempo k -> tempo := float_of_int k
          | Vol _ | Wave _ -> ()
          | Rep (body, k) -> for _ = 1 to k do walk body done) items in
    walk items;
    (* the sounding spans: a note to its end, less its cut unless tied to
       the next one of the same pitch *)
    let ns = List.rev !notes in
    let rec spans = function
      | [] -> []
      | (a, b, Some p, tie) :: rest ->
        let joined = tie && (match rest with (_, _, Some q, _) :: _ -> q = p | _ -> false) in
        let cut = if joined then 0. else Float.min 0.02 ((b -. a) /. 8.) in
        (a, b -. cut, p) :: spans rest
      | (_, _, None, _) :: rest -> spans rest in
    spans ns, !t in
  let a, ta = voice 'a' (match channels with x :: _ -> x | [] -> "") in
  let b, tb = voice 'b' (match channels with _ :: x :: _ -> x | _ -> "") in
  let total = Float.max ta tb in
  if total <= 0. then err "a song for the beeper needs notes in a or b";
  let step p = let f = 440.0 *. (2.0 ** (float_of_int (p - 57) /. 12.0)) in
    max 1 (min 16383 (fround (f *. 8192. /. loop_rate))) in
  let at spans x = match List.find_opt (fun (s, e, _) -> s <= x && x < e) spans with Some (_, _, p) -> step p | None -> 0 in
  let cuts = List.sort_uniq compare (0. :: total :: List.concat_map (fun (s, e, _) -> [ s; e ]) (a @ b)) in
  let cuts = List.filter (fun x -> x >= 0. && x <= total) cuts in
  let segs = ref [] in
  let rec go = function
    | x :: (y :: _ as rest) ->
      let fa = at a x and fb = at b x in
      (match !segs with
       | (d, ga, gb) :: tl when ga = fa && gb = fb -> segs := (d +. (y -. x), ga, gb) :: tl
       | _ -> segs := (y -. x, fa, fb) :: !segs);
      go rest
    | _ -> () in
  go cuts;
  let out = Buffer.create 256 in
  Buffer.add_char out (if loop then '\001' else '\000');
  let w v = Buffer.add_char out (Char.chr (v land 255)); Buffer.add_char out (Char.chr ((v lsr 8) land 255)) in
  List.iter (fun (d, fa, fb) ->
      let n = ref (fround (d *. loop_rate)) in
      while !n > 0 do
        let k = min !n 65535 in
        w k; w fa; w fb; n := !n - k
      done) (List.rev !segs);
  w 0;
  List.init (Buffer.length out) (fun i -> Char.code (Buffer.nth out i))
