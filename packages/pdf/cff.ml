(* CFF fonts (Adobe's Technical Note 5176) and their Type 2 charstrings
   (5177), as PDF embeds them (FontFile3: Type1C, CIDFontType0C, and
   OpenType's "CFF " table): the tables, the charset (glyph names, or CIDs
   for a CID-keyed font), the built-in encoding, and the outlines (cubic
   curves; hints read and ignored). Outlines are in ems: the font matrix
   applied. *)

exception Bad of string

type index = { ioff : int array; idata : int }   (* offsets (count + 1), where the data starts - 1 *)

type priv = { subrs : index option; default_w : float; nominal_w : float }

type t = {
  d : string;
  charstrings : index;
  gsubrs : index;
  privs : priv array;               (* one, or the FDArray's *)
  fdselect : int -> int;            (* a glyph's private dict *)
  charset : int array;              (* glyph -> SID (or CID) *)
  strings : index;
  cid : bool;
  matrix : Path.matrix;             (* glyph space to ems *)
  encoding : int array;             (* code -> glyph, the font's own (simple fonts) *)
  names : (string, int) Hashtbl.t Lazy.t;
}

let u8 d o = if o >= 0 && o < String.length d then Char.code (String.unsafe_get d o) else 0
let u16 d o = (u8 d o lsl 8) lor u8 d (o + 1)
(* a signed 32-bit number, as a float (31-bit integers on i386) *)
let s32 d o = let hi = u16 d o in float (if hi >= 0x8000 then hi - 0x10000 else hi) *. 65536. +. float (u16 d (o + 2))
let uoff d o size = let v = ref 0 in for i = 0 to size - 1 do v := (!v lsl 8) lor u8 d (o + i) done; !v

(* an INDEX at [o]: it, and where it ends *)
let read_index d o =
  let count = u16 d o in
  if count = 0 then ({ ioff = [| 1 |]; idata = o + 2 }, o + 2)
  else begin
    let size = u8 d (o + 2) in
    let ioff = Array.init (count + 1) (fun i -> uoff d (o + 3 + i * size) size) in
    let idata = o + 3 + (count + 1) * size - 1 in
    ({ ioff; idata }, idata + ioff.(count))
  end

let count ix = Array.length ix.ioff - 1
let item ix i = (ix.idata + ix.ioff.(i), ix.ioff.(i + 1) - ix.ioff.(i))
let item_string d ix i = let o, l = item ix i in if o + l <= String.length d && l >= 0 then String.sub d o l else ""

(* ---- DICTs ---- *)

let real d o =
  let b = Buffer.create 16 in
  let p = ref o and fin = ref false in
  while not !fin && !p < String.length d do
    let byte = u8 d !p in incr p;
    List.iter (fun n ->
        if not !fin then
          match n with
          | 0xa -> Buffer.add_char b '.'
          | 0xb -> Buffer.add_char b 'E'
          | 0xc -> Buffer.add_string b "E-"
          | 0xe -> Buffer.add_char b '-'
          | 0xf -> fin := true
          | 0xd -> ()
          | n -> Buffer.add_char b (Char.chr (48 + n))) [ byte lsr 4; byte land 15 ]
  done;
  (Option.value (float_of_string_opt (Buffer.contents b)) ~default:0., !p)

(* a DICT: operator (12 x as 1200 + x) -> operands *)
let read_dict d o len =
  let h = Hashtbl.create 16 in
  let p = ref o and ops = ref [] in
  let e = o + len in
  while !p < e do
    let b0 = u8 d !p in
    if b0 <= 21 then begin
      let op = if b0 = 12 then (incr p; 1200 + u8 d !p) else b0 in
      incr p;
      Hashtbl.replace h op (List.rev !ops); ops := []
    end else if b0 = 28 then (let v = u16 d (!p + 1) in ops := float (if v >= 0x8000 then v - 0x10000 else v) :: !ops; p := !p + 3)
    else if b0 = 29 then (ops := s32 d (!p + 1) :: !ops; p := !p + 5) else if b0 = 30 then (let v, q = real d (!p + 1) in ops := v :: !ops; p := q)
    else if b0 >= 32 && b0 <= 246 then (ops := float (b0 - 139) :: !ops; incr p)
    else if b0 >= 247 && b0 <= 250 then (ops := float ((b0 - 247) * 256 + u8 d (!p + 1) + 108) :: !ops; p := !p + 2)
    else if b0 >= 251 && b0 <= 254 then (ops := float (- (b0 - 251) * 256 - u8 d (!p + 1) - 108) :: !ops; p := !p + 2)
    else incr p
  done;
  h

let dget h op = Hashtbl.find_opt h op
let dint h op default = match dget h op with Some (v :: _) -> int_of_float v | _ -> default
let dnum h op default = match dget h op with Some (v :: _) -> v | _ -> default

let read_private d h =
  match dget h 18 with
  | Some [ size; off ] ->
    let off = int_of_float off and size = int_of_float size in
    let ph = read_dict d off size in
    let subrs = match dget ph 19 with
      | Some (s :: _) -> Some (fst (read_index d (off + int_of_float s)))
      | _ -> None in
    { subrs; default_w = dnum ph 20 0.; nominal_w = dnum ph 21 0. }
  | _ -> { subrs = None; default_w = 0.; nominal_w = 0. }

(* ---- charsets, encodings ---- *)

let read_charset d o nglyphs =
  let cs = Array.make (max 1 nglyphs) 0 in
  if o = 0 then Array.iteri (fun i _ -> cs.(i) <- i) cs        (* ISOAdobe: SID = glyph *)
  else if o = 1 || o = 2 then ()                                (* Expert's: rare, names unknown *)
  else begin
    let fmt = u8 d o in
    let p = ref (o + 1) and g = ref 1 in
    if fmt = 0 then
      while !g < nglyphs do cs.(!g) <- u16 d !p; p := !p + 2; incr g done
    else begin
      let guard = ref 0 in
      while !g < nglyphs && !guard < 65536 do
        incr guard;
        let first = u16 d !p in
        let left = if fmt = 1 then u8 d (!p + 2) else u16 d (!p + 2) in
        p := !p + (if fmt = 1 then 3 else 4);
        for k = 0 to left do if !g < nglyphs then (cs.(!g) <- first + k; incr g) done
      done
    end
  end;
  cs

let sid_name d strings sid =
  if sid < 391 then Pdf_tables.cff_strings.(sid)
  else let i = sid - 391 in if i < count strings then item_string d strings i else ""

(* ---- loading ---- *)

let load d =
  if String.length d < 4 then raise (Bad "too short");
  let hdr = u8 d 2 in
  let _names, p = read_index d hdr in
  let tops, p = read_index d p in
  let strings, p = read_index d p in
  let gsubrs, _ = read_index d p in
  if count tops < 1 then raise (Bad "no top dict");
  let to_, tl = item tops 0 in
  let top = read_dict d to_ tl in
  let charstrings = match dget top 17 with
    | Some (o :: _) -> fst (read_index d (int_of_float o))
    | _ -> raise (Bad "no charstrings") in
  let nglyphs = count charstrings in
  let cid = dget top 1230 <> None in
  let matrix = match dget top 1207 with
    | Some [ a; b; c; dd; e; f ] -> { Path.a; b; c; d = dd; e; f }
    | _ -> { Path.identity with a = 0.001; d = 0.001 } in
  let charset = read_charset d (dint top 15 0) nglyphs in
  let privs, fdselect, matrix =
    if cid then begin
      let fda = match dget top 1236 with Some (o :: _) -> fst (read_index d (int_of_float o)) | _ -> raise (Bad "no FDArray") in
      let fds = Array.init (count fda) (fun i -> let o, l = item fda i in read_dict d o l) in
      let privs = Array.map (read_private d) fds in
      (* a font dict's own matrix, after the top's (rare; the first's taken) *)
      let matrix = match (if Array.length fds > 0 then dget fds.(0) 1207 else None) with
        | Some [ a; b; c; dd; e; f ] -> Path.mul { Path.a; b; c; d = dd; e; f } (match dget top 1207 with
            | Some [ a; b; c; dd; e; f ] -> { Path.a; b; c; d = dd; e; f } | _ -> Path.identity)
        | _ -> matrix in
      let sel = Array.make (max 1 nglyphs) 0 in
      (match dget top 1237 with
       | Some (o :: _) ->
         let o = int_of_float o in
         (match u8 d o with
          | 0 -> for g = 0 to nglyphs - 1 do sel.(g) <- u8 d (o + 1 + g) done
          | 3 ->
            let n = u16 d (o + 1) in
            for r = 0 to n - 1 do
              let first = u16 d (o + 3 + 3 * r) and fd = u8 d (o + 5 + 3 * r) in
              let next = u16 d (o + 6 + 3 * r) in
              for g = first to min (next - 1) (nglyphs - 1) do sel.(g) <- fd done
            done
          | _ -> ())
       | _ -> ());
      let nfd = Array.length privs in
      (privs, (fun g -> if g < Array.length sel && sel.(g) < nfd then sel.(g) else 0), matrix)
    end else ([| read_private d top |], (fun _ -> 0), matrix) in
  let names = lazy (
    let h = Hashtbl.create nglyphs in
    if not cid then Array.iteri (fun g sid -> let n = sid_name d strings sid in if n <> "" && not (Hashtbl.mem h n) then Hashtbl.replace h n g) charset;
    h) in
  let encoding = Array.make 256 0 in
  if not cid then begin
    let eo = dint top 16 0 in
    let by_name name = Option.value (Hashtbl.find_opt (Lazy.force names) name) ~default:0 in
    if eo = 0 then Array.iteri (fun code name -> if name <> ".notdef" then encoding.(code) <- by_name name) Pdf_tables.standard
    else if eo = 1 then Array.iteri (fun code name -> if name <> ".notdef" then encoding.(code) <- by_name name) Pdf_tables.mac_expert
    else begin
      let fmt = u8 d eo in
      let p = ref (eo + 1) in
      (match fmt land 0x7f with
       | 0 ->
         let n = u8 d !p in incr p;
         for g = 1 to n do let c = u8 d !p in incr p; if g < nglyphs then encoding.(c) <- g done
       | 1 ->
         let n = u8 d !p in incr p;
         let g = ref 1 in
         for _ = 1 to n do
           let first = u8 d !p and left = u8 d (!p + 1) in p := !p + 2;
           for k = 0 to left do if first + k < 256 && !g < nglyphs then encoding.(first + k) <- !g; incr g done
         done
       | _ -> ());
      if fmt land 0x80 <> 0 then begin
        let n = u8 d !p in incr p;
        for _ = 1 to n do
          let code = u8 d !p and sid = u16 d (!p + 1) in p := !p + 3;
          encoding.(code) <- by_name (sid_name d strings sid)
        done
      end
    end
  end;
  { d; charstrings; gsubrs; privs; fdselect; charset; strings; cid; matrix; encoding; names }

let glyph_by_name t name = Hashtbl.find_opt (Lazy.force t.names) name

let gid_of_cid t cid =
  if not t.cid then (if cid < count t.charstrings then Some cid else None)
  else begin
    (* the charset maps glyphs to CIDs: searched once into a table *)
    let n = Array.length t.charset in
    let rec find g = if g >= n then None else if t.charset.(g) = cid then Some g else find (g + 1) in
    if cid = 0 then Some 0 else find 1
  end

let cid_table t =
  let h = Hashtbl.create (Array.length t.charset) in
  Array.iteri (fun g c -> if not (Hashtbl.mem h c) then Hashtbl.replace h c g) t.charset;
  h

(* ---- Type 2 charstrings ---- *)

let bias ix = let n = count ix in if n < 1240 then 107 else if n < 33900 then 1131 else 32768

exception Seac of int option * int option * float * float * float

(* a glyph's outline (in ems) and its advance (in glyph space, the font
   matrix not applied) *)
let raw_glyph t g =
  let p = Path.create () in
  let width = ref None in
  if g < 0 || g >= count t.charstrings then (p, 0.)
  else begin
    let pr = t.privs.(t.fdselect g) in
    let d = t.d in
    let st = Array.make 64 0. and sp = ref 0 in
    let x = ref 0. and y = ref 0. in
    let nstems = ref 0 and open_ = ref false in
    let trans = Array.make 32 0. in
    let m = t.matrix in
    let mv dx dy =
      if !open_ then Path.close p;
      x := !x +. dx; y := !y +. dy;
      let px, py = Path.apply m !x !y in
      Path.move p px py; open_ := true in
    let ln dx dy = x := !x +. dx; y := !y +. dy; let px, py = Path.apply m !x !y in Path.line p px py in
    let cv dx1 dy1 dx2 dy2 dx3 dy3 =
      let x1 = !x +. dx1 and y1 = !y +. dy1 in
      let x2 = x1 +. dx2 and y2 = y1 +. dy2 in
      let x3 = x2 +. dx3 and y3 = y2 +. dy3 in
      let a1, b1 = Path.apply m x1 y1 and a2, b2 = Path.apply m x2 y2 and a3, b3 = Path.apply m x3 y3 in
      Path.curve p a1 b1 a2 b2 a3 b3; x := x3; y := y3 in
    (* the width: an odd argument before the first stack-clearing operator *)
    let take_width expected_even =
      if !width = None then
        width := Some (if (if expected_even then !sp mod 2 = 1 else !sp > 0) then pr.nominal_w +. st.(0) else pr.default_w) in
    let shift () = (* drop the width's argument from the stack's bottom *)
      if !sp > 0 then (Array.blit st 1 st 0 (!sp - 1); decr sp) in
    let stems () =
      let odd = !sp mod 2 = 1 in
      if !width = None then (take_width true; if odd then shift ());
      nstems := !nstems + !sp / 2; sp := 0 in
    let depth = ref 0 in
    let ended = ref false in
    let rec run o len =
      let e = o + len in
      let i = ref o in
      while !i < e && not !ended do
        let b0 = u8 d !i in
        if b0 >= 32 || b0 = 28 then begin
          (* a number *)
          let v, adv =
            if b0 = 28 then (let v = u16 d (!i + 1) in (float (if v >= 0x8000 then v - 0x10000 else v), 3))
            else if b0 <= 246 then (float (b0 - 139), 1)
            else if b0 <= 250 then (float ((b0 - 247) * 256 + u8 d (!i + 1) + 108), 2)
            else if b0 <= 254 then (float (- (b0 - 251) * 256 - u8 d (!i + 1) - 108), 2)
            else (s32 d (!i + 1) /. 65536., 5) in
          if !sp < 48 then (st.(!sp) <- v; incr sp);
          i := !i + adv
        end else begin
          incr i;
          let arg k = if k < !sp then st.(k) else 0. in
          match b0 with
          | 1 | 3 | 18 | 23 -> stems ()
          | 19 | 20 ->
            (* hintmask: the stems not declared yet are vstems' arguments *)
            if !sp > 0 then stems ();
            i := !i + (!nstems + 7) / 8
          | 21 ->
            if !width = None then (take_width false; if !sp > 2 then shift ());
            mv (arg 0) (arg 1); sp := 0
          | 22 ->
            if !width = None then (take_width false; if !sp > 1 then shift ());
            mv (arg 0) 0.; sp := 0
          | 4 ->
            if !width = None then (take_width false; if !sp > 1 then shift ());
            mv 0. (arg 0); sp := 0
          | 5 -> let k = ref 0 in while !k + 1 < !sp do ln st.(!k) st.(!k + 1); k := !k + 2 done; sp := 0
          | 6 | 7 ->
            let horiz = ref (b0 = 6) in
            for k = 0 to !sp - 1 do (if !horiz then ln st.(k) 0. else ln 0. st.(k)); horiz := not !horiz done;
            sp := 0
          | 8 -> let k = ref 0 in while !k + 5 < !sp do cv st.(!k) st.(!k + 1) st.(!k + 2) st.(!k + 3) st.(!k + 4) st.(!k + 5); k := !k + 6 done; sp := 0
          | 24 ->
            let k = ref 0 in
            while !k + 5 < !sp - 2 do cv st.(!k) st.(!k + 1) st.(!k + 2) st.(!k + 3) st.(!k + 4) st.(!k + 5); k := !k + 6 done;
            ln (arg !k) (arg (!k + 1)); sp := 0
          | 25 ->
            let k = ref 0 in
            while !k + 1 < !sp - 6 do ln st.(!k) st.(!k + 1); k := !k + 2 done;
            cv (arg !k) (arg (!k + 1)) (arg (!k + 2)) (arg (!k + 3)) (arg (!k + 4)) (arg (!k + 5)); sp := 0
          | 26 ->
            let k = ref 0 in
            let dx1 = if !sp mod 4 = 1 then (k := 1; st.(0)) else 0. in
            let first = ref true in
            while !k + 3 < !sp do
              cv (if !first then dx1 else 0.) st.(!k) st.(!k + 1) st.(!k + 2) 0. st.(!k + 3); first := false; k := !k + 4
            done; sp := 0
          | 27 ->
            let k = ref 0 in
            let dy1 = if !sp mod 4 = 1 then (k := 1; st.(0)) else 0. in
            let first = ref true in
            while !k + 3 < !sp do
              cv st.(!k) (if !first then dy1 else 0.) st.(!k + 1) st.(!k + 2) st.(!k + 3) 0.; first := false; k := !k + 4
            done; sp := 0
          | 30 | 31 ->
            (* vhcurveto, hvcurveto: alternating; a last odd argument *)
            let k = ref 0 and vert = ref (b0 = 30) in
            while !k + 3 < !sp do
              let last = !k + 5 = !sp in
              let extra = if last then st.(!k + 4) else 0. in
              if !vert then cv 0. st.(!k) st.(!k + 1) st.(!k + 2) st.(!k + 3) extra
              else cv st.(!k) 0. st.(!k + 1) st.(!k + 2) extra st.(!k + 3);
              vert := not !vert; k := !k + 4
            done; sp := 0
          | 10 | 29 ->
            if !sp > 0 then begin
              decr sp;
              let ix = if b0 = 10 then pr.subrs else Some t.gsubrs in
              match ix with
              | Some ix ->
                let n = int_of_float st.(!sp) + bias ix in
                if n >= 0 && n < count ix && !depth < 10 then begin
                  incr depth; let o, l = item ix n in run o l; decr depth
                end
              | None -> ()
            end
          | 11 -> i := e
          | 14 ->
            if !width = None then (take_width false; if !sp = 1 || !sp = 5 then shift ());
            if !sp >= 4 then begin
              (* seac's way: an accented character from two standard ones *)
              let adx = st.(0) and ady = st.(1) and bchar = int_of_float st.(2) and achar = int_of_float st.(3) in
              let by_code c = if c >= 0 && c < 256 then glyph_by_name t Pdf_tables.standard.(c) else None in
              raise (Seac (by_code bchar, by_code achar, adx, ady, Option.value !width ~default:pr.default_w))
            end;
            ended := true
          | 12 ->
            let op = u8 d !i in incr i;
            (match op with
             | 35 -> cv (arg 0) (arg 1) (arg 2) (arg 3) (arg 4) (arg 5); cv (arg 6) (arg 7) (arg 8) (arg 9) (arg 10) (arg 11)
             | 34 ->
               let y0 = !y in
               cv (arg 0) 0. (arg 1) (arg 2) (arg 3) 0.;
               cv (arg 4) 0. (arg 5) (y0 -. !y) (arg 6) 0.
             | 36 ->
               let y0 = !y in
               cv (arg 0) (arg 1) (arg 2) (arg 3) (arg 4) 0.;
               cv (arg 5) 0. (arg 6) (arg 7) (arg 8) (y0 -. !y)
             | 37 ->
               let x0 = !x and y0 = !y in
               let dx = arg 0 +. arg 2 +. arg 4 +. arg 6 +. arg 8 and dy = arg 1 +. arg 3 +. arg 5 +. arg 7 +. arg 9 in
               cv (arg 0) (arg 1) (arg 2) (arg 3) (arg 4) (arg 5);
               if Float.abs dx > Float.abs dy then cv (arg 6) (arg 7) (arg 8) (arg 9) (arg 10) (y0 -. !y)
               else cv (arg 6) (arg 7) (arg 8) (arg 9) (x0 -. !x) (arg 10)
             | 3 -> if !sp >= 2 then (st.(!sp - 2) <- (if st.(!sp - 2) <> 0. && st.(!sp - 1) <> 0. then 1. else 0.); decr sp)
             | 4 -> if !sp >= 2 then (st.(!sp - 2) <- (if st.(!sp - 2) <> 0. || st.(!sp - 1) <> 0. then 1. else 0.); decr sp)
             | 5 -> if !sp >= 1 then st.(!sp - 1) <- (if st.(!sp - 1) = 0. then 1. else 0.)
             | 9 -> if !sp >= 1 then st.(!sp - 1) <- Float.abs st.(!sp - 1)
             | 10 -> if !sp >= 2 then (st.(!sp - 2) <- st.(!sp - 2) +. st.(!sp - 1); decr sp)
             | 11 -> if !sp >= 2 then (st.(!sp - 2) <- st.(!sp - 2) -. st.(!sp - 1); decr sp)
             | 12 -> if !sp >= 2 then (st.(!sp - 2) <- (if st.(!sp - 1) = 0. then 0. else st.(!sp - 2) /. st.(!sp - 1)); decr sp)
             | 14 -> if !sp >= 1 then st.(!sp - 1) <- -. st.(!sp - 1)
             | 15 -> if !sp >= 2 then (st.(!sp - 2) <- (if st.(!sp - 2) = st.(!sp - 1) then 1. else 0.); decr sp)
             | 18 -> if !sp >= 1 then decr sp
             | 20 -> if !sp >= 2 then (let idx = int_of_float st.(!sp - 1) in if idx >= 0 && idx < 32 then trans.(idx) <- st.(!sp - 2); sp := !sp - 2)
             | 21 -> if !sp >= 1 then (let idx = int_of_float st.(!sp - 1) in st.(!sp - 1) <- (if idx >= 0 && idx < 32 then trans.(idx) else 0.))
             | 22 -> if !sp >= 4 then (st.(!sp - 4) <- (if st.(!sp - 2) <= st.(!sp - 1) then st.(!sp - 4) else st.(!sp - 3)); sp := !sp - 3)
             | 23 -> if !sp < 48 then (st.(!sp) <- 0.5; incr sp)
             | 24 -> if !sp >= 2 then (st.(!sp - 2) <- st.(!sp - 2) *. st.(!sp - 1); decr sp)
             | 26 -> if !sp >= 1 then st.(!sp - 1) <- sqrt (Float.abs st.(!sp - 1))
             | 27 -> if !sp >= 1 && !sp < 48 then (st.(!sp) <- st.(!sp - 1); incr sp)
             | 28 -> if !sp >= 2 then (let a = st.(!sp - 1) in st.(!sp - 1) <- st.(!sp - 2); st.(!sp - 2) <- a)
             | 29 -> if !sp >= 1 then (let idx = int_of_float st.(!sp - 1) in st.(!sp - 1) <- (if idx >= 0 && idx < !sp - 1 then st.(!sp - 2 - idx) else 0.))
             | 30 -> if !sp >= 2 then sp := !sp - 2
             | _ -> ());
            if op >= 34 && op <= 37 then sp := 0
          | _ -> sp := 0
        end
      done in
    let o, l = item t.charstrings g in
    run o l;
    if !open_ then Path.close p;
    (p, Option.value !width ~default:pr.default_w)
  end

(* an accented glyph (endchar's seac): its two parts, the accent moved *)
let glyph t g =
  try raw_glyph t g
  with Seac (base, accent, adx, ady, w) ->
    let p = Path.create () in
    (match base with Some b -> Path.append p (fst (raw_glyph t b)) 0. 0. | None -> ());
    (match accent with
     | Some a ->
       let m = t.matrix in
       Path.append p (fst (raw_glyph t a)) (m.Path.a *. adx +. m.Path.c *. ady) (m.Path.b *. adx +. m.Path.d *. ady)
     | None -> ());
    (p, w)
