(* TrueType fonts (and the sfnt wrapping of OpenType's), as PDF embeds them
   (FontFile2): often subsets with only the tables a renderer needs. The
   outlines (glyf: simple and composite glyphs, quadratic curves made
   cubic), the character maps (formats 0, 4, 6, 12), the advances (hmtx),
   the glyphs' names (post), all in ems. No hinting. *)

type t = {
  data : string;
  tables : (string, int * int) Hashtbl.t;
  upem : float;
  long_loca : bool;
  nglyphs : int;
  cmaps : ((int * int) * int) list;      (* (platform, encoding), the subtable's offset *)
}

exception Bad of string

let u8 d o = if o < String.length d then Char.code (String.unsafe_get d o) else 0
let u16 d o = (u8 d o lsl 8) lor u8 d (o + 1)
let i16 d o = let v = u16 d o in if v >= 0x8000 then v - 0x10000 else v
let u32 d o = (u16 d o lsl 16) lor u16 d (o + 2)

let table t tag = Hashtbl.find_opt t.tables tag

let load data =
  if String.length data < 12 then raise (Bad "too short");
  let tag0 = String.sub data 0 4 in
  if not (List.mem tag0 [ "\000\001\000\000"; "true"; "OTTO"; "typ1" ]) then raise (Bad "not an sfnt");
  let n = u16 data 4 in
  let tables = Hashtbl.create 16 in
  for i = 0 to n - 1 do
    let o = 12 + 16 * i in
    if o + 16 <= String.length data then
      Hashtbl.replace tables (String.sub data o 4) (u32 data (o + 8), u32 data (o + 12))
  done;
  let head = Hashtbl.find_opt tables "head" in
  let upem = match head with Some (o, _) -> float (max 16 (u16 data (o + 18))) | None -> 1000. in
  let long_loca = match head with Some (o, _) -> i16 data (o + 50) = 1 | None -> false in
  let nglyphs = match Hashtbl.find_opt tables "maxp" with Some (o, _) -> u16 data (o + 4) | None -> 0 in
  let cmaps = match Hashtbl.find_opt tables "cmap" with
    | Some (o, _) ->
      let n = u16 data (o + 2) in
      List.init n (fun i ->
          let e = o + 4 + 8 * i in
          ((u16 data e, u16 data (e + 2)), o + u32 data (e + 4)))
    | None -> [] in
  { data; tables; upem; long_loca; nglyphs; cmaps }

let has_cmap t key = List.mem_assoc key t.cmaps

(* a character code to a glyph through a subtable *)
let cmap_lookup t key code =
  match List.assoc_opt key t.cmaps with
  | None -> None
  | Some o ->
    let d = t.data in
    let found g = if g = 0 then None else Some g in
    match u16 d o with
    | 0 -> if code < 256 then found (u8 d (o + 6 + code)) else None
    | 4 ->
      let segx2 = u16 d (o + 6) in
      let ends = o + 14 in
      let starts = ends + segx2 + 2 in
      let deltas = starts + segx2 in
      let ranges = deltas + segx2 in
      let rec seek lo hi =
        if lo > hi then None
        else
          let mid = (lo + hi) / 2 in
          let e = u16 d (ends + 2 * mid) in
          if code > e then seek (mid + 1) hi
          else
            let s = u16 d (starts + 2 * mid) in
            if code < s then (if mid = lo then None else seek lo (mid - 1))
            else begin
              let delta = u16 d (deltas + 2 * mid) and ro = u16 d (ranges + 2 * mid) in
              if ro = 0 then found ((code + delta) land 0xFFFF)
              else
                let g = u16 d (ranges + 2 * mid + ro + 2 * (code - s)) in
                if g = 0 then None else found ((g + delta) land 0xFFFF)
            end in
      seek 0 (segx2 / 2 - 1)
    | 6 ->
      let first = u16 d (o + 6) and count = u16 d (o + 8) in
      if code >= first && code < first + count then found (u16 d (o + 10 + 2 * (code - first))) else None
    | 12 ->
      let n = u32 d (o + 12) in
      let rec seek lo hi =
        if lo > hi then None
        else
          let mid = (lo + hi) / 2 in
          let g = o + 16 + 12 * mid in
          let s = u32 d g and e = u32 d (g + 4) in
          if code < s then seek lo (mid - 1) else if code > e then seek (mid + 1) hi
          else found (u32 d (g + 8) + code - s) in
      seek 0 (n - 1)
    | _ -> None

(* ---- advances ---- *)

let advance t g =
  match table t "hhea", table t "hmtx" with
  | Some (ho, _), Some (mo, ml) ->
    let nh = u16 t.data (ho + 34) in
    if nh = 0 then 0.
    else
      let i = min g (nh - 1) in
      if mo + 4 * i + 2 > mo + ml then 0. else float (u16 t.data (mo + 4 * i)) /. t.upem
  | _ -> 0.

(* ---- names (post, format 2) ---- *)

let names t =
  let h = Hashtbl.create 256 in
  (match table t "post" with
   | Some (o, len) when u32 t.data o = 0x20000 ->
     let d = t.data in
     let n = u16 d (o + 32) in
     let strings = o + 34 + 2 * n in
     (* the Pascal strings, in order *)
     let extra = ref [] and p = ref strings in
     while !p < o + len do
       let l = u8 d !p in
       extra := String.sub d (!p + 1) (min l (String.length d - !p - 1)) :: !extra;
       p := !p + 1 + l
     done;
     let extra = Array.of_list (List.rev !extra) in
     for g = 0 to n - 1 do
       let idx = u16 d (o + 34 + 2 * g) in
       let name = if idx < 258 then Mac_names.names.(idx) else if idx - 258 < Array.length extra then extra.(idx - 258) else "" in
       if name <> "" && not (Hashtbl.mem h name) then Hashtbl.replace h name g
     done
   | Some (o, _) when u32 t.data o = 0x10000 ->
     Array.iteri (fun g name -> Hashtbl.replace h name g) Mac_names.names
   | _ -> ());
  h

(* ---- outlines ---- *)

let glyph_range t g =
  match table t "loca", table t "glyf" with
  | Some (lo, _), Some (go, gl) ->
    let a, b = if t.long_loca then (u32 t.data (lo + 4 * g), u32 t.data (lo + 4 * g + 4))
      else (2 * u16 t.data (lo + 2 * g), 2 * u16 t.data (lo + 2 * g + 2)) in
    if b <= a || a >= gl then None else Some (go + a, min b gl - a)
  | _ -> None

(* contours: points (x, y, on the curve) in font units, through a matrix *)
let rec contours ?(depth = 0) t g (m : Path.matrix) acc =
  if depth > 8 then acc
  else match glyph_range t g with
    | None -> acc
    | Some (o, _) ->
      let d = t.data in
      let nc = i16 d o in
      if nc >= 0 then begin
        let ends = Array.init nc (fun i -> u16 d (o + 10 + 2 * i)) in
        let npts = if nc = 0 then 0 else ends.(nc - 1) + 1 in
        let ilen = u16 d (o + 10 + 2 * nc) in
        let p = ref (o + 12 + 2 * nc + ilen) in
        let flags = Array.make npts 0 in
        let i = ref 0 in
        while !i < npts do
          let f = u8 d !p in incr p;
          flags.(!i) <- f; incr i;
          if f land 8 <> 0 then begin
            let r = u8 d !p in incr p;
            for _ = 1 to r do if !i < npts then (flags.(!i) <- f; incr i) done
          end
        done;
        let coords short same =
          let v = ref 0 in
          Array.map (fun f ->
              if f land short <> 0 then begin
                let dv = u8 d !p in incr p;
                v := !v + (if f land same <> 0 then dv else - dv)
              end else if f land same = 0 then begin
                v := !v + i16 d !p; p := !p + 2
              end;
              !v) flags in
        let xs = coords 2 16 in
        let ys = coords 4 32 in
        let start = ref 0 in
        let acc = ref acc in
        Array.iter (fun e ->
            if e >= !start && e < npts then begin
              let c = Array.init (e - !start + 1) (fun k ->
                  let j = !start + k in
                  let x, y = Path.apply m (float xs.(j)) (float ys.(j)) in
                  (x, y, flags.(j) land 1 <> 0)) in
              acc := c :: !acc
            end;
            start := e + 1) ends;
        !acc
      end else begin
        (* a composite: its parts, each through its own matrix *)
        let p = ref (o + 10) in
        let acc = ref acc in
        let more = ref true in
        while !more do
          let flags = u16 d !p and gi = u16 d (!p + 2) in
          p := !p + 4;
          let dx, dy =
            if flags land 1 <> 0 then (let a = i16 d !p and b = i16 d (!p + 2) in p := !p + 4; (a, b))
            else (let a = u8 d !p and b = u8 d (!p + 1) in p := !p + 2;
                  ((if a >= 128 then a - 256 else a), (if b >= 128 then b - 256 else b))) in
          let f2 o = float (i16 d o) /. 16384. in
          let a, b, c, dd =
            if flags land 8 <> 0 then (let s = f2 !p in p := !p + 2; (s, 0., 0., s))
            else if flags land 0x40 <> 0 then (let x = f2 !p and y = f2 (!p + 2) in p := !p + 4; (x, 0., 0., y))
            else if flags land 0x80 <> 0 then (let a = f2 !p and b = f2 (!p + 2) and c = f2 (!p + 4) and dd = f2 (!p + 6) in p := !p + 8; (a, b, c, dd))
            else (1., 0., 0., 1.) in
          (* offsets as x, y (ARGS_ARE_XY_VALUES); point matching is rare: taken as 0 *)
          let ox, oy = if flags land 2 <> 0 then (float dx, float dy) else (0., 0.) in
          let part = { Path.a; b; c; d = dd; e = ox; f = oy } in
          acc := contours ~depth:(depth + 1) t gi (Path.mul part m) !acc;
          more := flags land 0x20 <> 0
        done;
        !acc
      end

(* a glyph's outline in ems, as a path *)
let outline t g =
  let s = 1. /. t.upem in
  let m = { Path.identity with a = s; d = s } in
  let p = Path.create () in
  List.iter (fun (c : (float * float * bool) array) ->
      let n = Array.length c in
      if n > 0 then begin
        (* start on a point on the curve (or between two off it) *)
        let first =
          let rec f i = if i >= n then -1 else let (_, _, on) = c.(i) in if on then i else f (i + 1) in f 0 in
        let sx, sy, rot =
          if first >= 0 then (let (x, y, _) = c.(first) in (x, y, first))
          else (let (x0, y0, _) = c.(0) and (x1, y1, _) = c.(1 mod n) in ((x0 +. x1) /. 2., (y0 +. y1) /. 2., 0)) in
        Path.move p sx sy;
        let cx = ref sx and cy = ref sy in
        let quad qx qy x y =
          Path.curve p (!cx +. 2. /. 3. *. (qx -. !cx)) (!cy +. 2. /. 3. *. (qy -. !cy))
            (x +. 2. /. 3. *. (qx -. x)) (y +. 2. /. 3. *. (qy -. y)) x y;
          cx := x; cy := y in
        let pending = ref None in
        for k = 1 to n do
          let (x, y, on) = c.((rot + k) mod n) in
          match on, !pending with
          | true, None -> Path.line p x y; cx := x; cy := y
          | true, Some (qx, qy) -> quad qx qy x y; pending := None
          | false, None -> pending := Some (x, y)
          | false, Some (qx, qy) -> quad qx qy ((qx +. x) /. 2.) ((qy +. y) /. 2.); pending := Some (x, y)
        done;
        (match !pending with Some (qx, qy) -> quad qx qy sx sy | None -> ());
        Path.close p
      end) (List.rev (contours t g m []));
  p
