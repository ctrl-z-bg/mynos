(* A tape, played edge by edge, and loaded at once where the ROM's own
   timing allows (tape.mli). *)

(* a step of the signal: an edge, then so many T-states at its level; or
   the level set (a pause, a direct recording), then so many *)
type step = Edge of int | Set of bool * int

type data = {
  pilot : int; sync1 : int; sync2 : int; zero : int; one : int;
  pilot_n : int; last_bits : int; pause : int; bytes : string;
  std : bool;                           (* the ROM's timing: the trap may load it *)
}

type block =
  | Data of data
  | Tone of int * int                   (* a pulse's length, how many *)
  | Pulses of int array
  | Direct of int * int * int * string  (* T-states a sample, the pause, the last byte's samples, the samples *)
  | Pause of int                        (* ms; 0: the tape stops *)
  | Stop48
  | Level of bool
  | Jump of int
  | Loop_start of int
  | Loop_end
  | Nothing

let ms = 3500                           (* T-states a millisecond, at 3.5 MHz *)

type t = {
  b : block array;
  m128 : bool;
  mutable bi : int;                     (* the block playing *)
  mutable cur : step Seq.t;             (* its steps to come *)
  mutable pos : int;                    (* its steps taken *)
  mutable left_t : int;                 (* T-states till the next step *)
  mutable lvl : bool;
  mutable play : bool;
  mutable loops : (int * int) list;     (* a loop's first block, its rounds left *)
}

let rom_data bytes ~pause =
  let flag = if bytes = "" then 0 else Char.code bytes.[0] in
  { pilot = 2168; sync1 = 667; sync2 = 735; zero = 855; one = 1710;
    pilot_n = (if flag < 128 then 8063 else 3223); last_bits = 8; pause; bytes; std = true }

(* the edge after the last pulse, then the pause at the low level *)
let pause_steps p =
  if p <= 0 then Seq.empty
  else List.to_seq ([ Edge ms ] @ (if p > 1 then [ Set (false, (p - 1) * ms) ] else []))

let data_steps d =
  let n = String.length d.bytes in
  let bits = Seq.flat_map (fun i ->
      let byte = Char.code d.bytes.[i] in
      let nb = if i = n - 1 then d.last_bits else 8 in
      Seq.flat_map (fun k ->
          let l = if byte land (0x80 lsr k) <> 0 then d.one else d.zero in
          List.to_seq [ Edge l; Edge l ]) (Seq.init nb Fun.id)) (Seq.init n Fun.id) in
  Seq.append (Seq.init d.pilot_n (fun _ -> Edge d.pilot))
    (Seq.append (List.to_seq ((if d.sync1 > 0 then [ Edge d.sync1 ] else []) @ (if d.sync2 > 0 then [ Edge d.sync2 ] else [])))
       (Seq.append bits (pause_steps d.pause)))

let direct_steps (tps, pause, last, s) =
  let n = String.length s in
  let total = if n = 0 then 0 else (n - 1) * 8 + last in
  let sample i = Char.code s.[i / 8] land (0x80 lsr (i mod 8)) <> 0 in
  (* runs of the same sample: one step each *)
  let rec runs i () =
    if i >= total then pause_steps pause ()
    else
      let v = sample i in
      let j = ref (i + 1) in
      while !j < total && sample !j = v do incr j done;
      Seq.Cons (Set (v, (!j - i) * tps), runs !j) in
  runs 0

let steps = function
  | Data d -> data_steps d
  | Tone (l, n) -> Seq.init n (fun _ -> Edge l)
  | Pulses a -> Seq.map (fun l -> Edge l) (Array.to_seq a)
  | Direct (tps, p, last, s) -> direct_steps (tps, p, last, s)
  | Pause p -> pause_steps p
  | _ -> Seq.empty

let signal = function Data _ | Tone _ | Pulses _ | Direct _ -> true | Pause p -> p > 0 | _ -> false

(* the block at bi, or the first that carries a signal after it (the
   control blocks done on the way) *)
let rec start t =
  t.pos <- 0; t.cur <- Seq.empty;
  if t.bi >= Array.length t.b then t.play <- false
  else match t.b.(t.bi) with
    | Jump r -> t.bi <- max 0 (t.bi + r); start t
    | Loop_start n -> t.loops <- (t.bi + 1, n) :: t.loops; t.bi <- t.bi + 1; start t
    | Loop_end ->
      (match t.loops with
       | (s, n) :: rest when n > 1 -> t.loops <- (s, n - 1) :: rest; t.bi <- s
       | _ :: rest -> t.loops <- rest; t.bi <- t.bi + 1
       | [] -> t.bi <- t.bi + 1);
      start t
    | Pause 0 -> t.play <- false; t.bi <- t.bi + 1; start_quiet t
    | Stop48 -> if not t.m128 then t.play <- false; t.bi <- t.bi + 1; start_quiet t
    | Level v -> t.lvl <- v; t.bi <- t.bi + 1; start t
    | Nothing -> t.bi <- t.bi + 1; start t
    | blk -> t.cur <- steps blk
(* (after a stop: the next block made ready, the tape still stopped) *)
and start_quiet t = let p = t.play in start t; t.play <- p

let next_block t = t.bi <- t.bi + 1; start t

let make ?(m128 = true) b =
  let t = { b; m128; bi = 0; cur = Seq.empty; pos = 0; left_t = 0; lvl = false; play = false; loops = [] } in
  start t; t.play <- false; t

let advance t n =
  if t.play then begin
    t.left_t <- t.left_t - n;
    while t.play && t.left_t <= 0 do
      match t.cur () with
      | Seq.Nil -> next_block t
      | Seq.Cons (s, rest) ->
        t.cur <- rest; t.pos <- t.pos + 1;
        (match s with
         | Edge d -> t.lvl <- not t.lvl; t.left_t <- t.left_t + d
         | Set (v, d) -> t.lvl <- v; t.left_t <- t.left_t + d)
    done
  end

let playing t = t.play
let level t = t.lvl

(* the user's (the Media menu, mynos-cmkg): stopped, on from where it is,
   back to its start (stopped) *)
let stop t = t.play <- false
let play t = if t.bi < Array.length t.b then t.play <- true
let rewind t = t.bi <- 0; t.loops <- []; start t; t.play <- false
let blocks t = Array.fold_left (fun n b -> if signal b then n + 1 else n) 0 t.b
let left t =
  let n = ref 0 in
  for i = t.bi to Array.length t.b - 1 do if signal t.b.(i) then incr n done; !n

(* ---- the files ---- *)

let of_string s =
  let n = String.length s in
  let rec go i acc =
    if i = n then Array.of_list (List.rev acc)
    else if i + 2 > n then failwith "tape: not a .tap (a block's length cut)"
    else
      let len = Char.code s.[i] lor (Char.code s.[i + 1] lsl 8) in
      if len = 0 || i + 2 + len > n then failwith "tape: not a .tap (a block longer than the file)"
      else go (i + 2 + len) (Data (rom_data (String.sub s (i + 2) len) ~pause:1000) :: acc) in
  let b = go 0 [] in
  if b = [||] then failwith "tape: an empty .tap";
  make b

let of_tzx ?(m128 = true) s =
  let n = String.length s in
  if n < 10 || String.sub s 0 8 <> "ZXTape!\x1A" then failwith "tape: not a .tzx";
  let u8 i = if i < n then Char.code s.[i] else failwith "tape: a .tzx cut short" in
  let u16 i = u8 i lor (u8 (i + 1) lsl 8) in
  let u24 i = u16 i lor (u8 (i + 2) lsl 16) in
  let u32 i = u24 i lor (u8 (i + 3) lsl 24) in
  let sub i l = if i + l > n then failwith "tape: a .tzx block cut short" else String.sub s i l in
  let rec go i acc =
    if i >= n then Array.of_list (List.rev acc)
    else
      let id = u8 i and p = i + 1 in
      let blk, len = match id with
        | 0x10 -> let l = u16 (p + 2) in Data (rom_data (sub (p + 4) l) ~pause:(u16 p)), 4 + l
        | 0x11 ->
          let l = u24 (p + 15) in
          Data { pilot = u16 p; sync1 = u16 (p + 2); sync2 = u16 (p + 4); zero = u16 (p + 6); one = u16 (p + 8);
                 pilot_n = u16 (p + 10); last_bits = (let b = u8 (p + 12) in if b = 0 then 8 else b);
                 pause = u16 (p + 13); bytes = sub (p + 18) l; std = false }, 18 + l
        | 0x12 -> Tone (u16 p, u16 (p + 2)), 4
        | 0x13 -> let c = u8 p in Pulses (Array.init c (fun k -> u16 (p + 1 + 2 * k))), 1 + 2 * c
        | 0x14 ->
          let l = u24 (p + 7) in
          Data { pilot = 0; sync1 = 0; sync2 = 0; zero = u16 p; one = u16 (p + 2); pilot_n = 0;
                 last_bits = (let b = u8 (p + 4) in if b = 0 then 8 else b); pause = u16 (p + 5);
                 bytes = sub (p + 10) l; std = false }, 10 + l
        | 0x15 -> let l = u24 (p + 5) in Direct (u16 p, u16 (p + 2), (let b = u8 (p + 4) in if b = 0 then 8 else b), sub (p + 8) l), 8 + l
        | 0x18 | 0x19 -> Nothing, 4 + u32 p
        | 0x20 -> Pause (u16 p), 2
        | 0x21 -> Nothing, 1 + u8 p
        | 0x22 -> Nothing, 0
        | 0x23 -> let r = u16 p in Jump (if r >= 0x8000 then r - 0x10000 else r), 2
        | 0x24 -> Loop_start (u16 p), 2
        | 0x25 -> Loop_end, 0
        | 0x26 -> Nothing, 2 + 2 * u16 p
        | 0x27 -> Nothing, 0
        | 0x28 -> Nothing, 2 + u16 p
        | 0x2A -> Stop48, 4
        | 0x2B -> Level (u8 (p + 4) <> 0), 5
        | 0x30 -> Nothing, 1 + u8 p
        | 0x31 -> Nothing, 2 + u8 (p + 1)
        | 0x32 -> Nothing, 2 + u16 p
        | 0x33 -> Nothing, 1 + 3 * u8 p
        | 0x35 -> Nothing, 20 + u32 (p + 16)
        | 0x5A -> Nothing, 9
        | _ -> Nothing, 4 + u32 p      (* (an unknown block: its length after its id, as TZX 1.10 has it) *)
      in
      (* (a jump counts blocks: the skipped ones kept as Nothing, in place) *)
      go (p + len) (blk :: acc) in
  let b = go 10 [] in
  if not (Array.exists signal b) then failwith "tape: a .tzx with no signal";
  make ~m128 b

(* ---- the ROM's LD-BYTES, at once ---- *)

let trap ?(instant = true) t z poke =
  t.play <- true;
  if not instant then false else
  (* the block's pause played already (its data read by the ROM): the next *)
  let rec here () =
    if t.bi >= Array.length t.b then None
    else match t.b.(t.bi) with
      | Data d when d.std ->
        let data_end = d.pilot_n + 2 + 16 * String.length d.bytes in
        if t.pos <= d.pilot_n then Some d
        else if t.pos >= data_end then begin next_block t; t.play <- true; here () end
        else None
      | _ -> None in
  match here () with
  | None -> false
  | Some d ->
    let block = d.bytes in
    next_block t; t.play <- true; t.left_t <- 0;
    let a = Z80.get z Z80.A and f = Z80.get z Z80.F in
    let loading = f land 1 <> 0 in
    let ix = Z80.get z Z80.IX and de = Z80.get z Z80.DE in
    let ok =
      if String.length block < 1 || Char.code block.[0] <> a then false   (* another flag: skipped *)
      else begin
        let data = String.length block - 2 in                (* flag and checksum apart *)
        let n = min de (max 0 data) in
        let same = ref true in
        for i = 0 to n - 1 do
          let b = Char.code block.[i + 1] in
          if loading then poke ((ix + i) land 0xFFFF) b
          else if (Z80.bus z).Z80.read ((ix + i) land 0xFFFF) <> b then same := false
        done;
        (* the checksum: of every byte of the block, the flag's included *)
        let all = ref 0 in
        String.iter (fun c -> all := !all lxor Char.code c) block;
        Z80.set z Z80.IX ((ix + n) land 0xFFFF);
        Z80.set z Z80.DE ((de - n) land 0xFFFF);
        n = de && !all = 0 && !same
      end in
    Z80.set z Z80.F (if ok then f lor 1 else f land lnot 1);
    (* LD-BYTES's RET *)
    let sp = Z80.get z Z80.SP in
    let mem = (Z80.bus z).Z80.read in
    Z80.set z Z80.PC (mem sp lor (mem ((sp + 1) land 0xFFFF) lsl 8));
    Z80.set z Z80.SP ((sp + 2) land 0xFFFF);
    true
