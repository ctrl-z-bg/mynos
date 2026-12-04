(* WOFF 2.0 (W3C Recommendation): a font in WOFF2 back to an sfnt. The
   header and table directory (known tags by index, UIntBase128 lengths),
   the tables' Brotli stream, the glyf and loca tables' transform (§5:
   contours, points, flags, the coordinate triplets, composites, bounding
   boxes, instructions; loca rebuilt) and hmtx's (§5.4: left side bearings
   from the glyphs' xMin). One font (not a collection). *)

exception Error of string
let fail fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

let known_tags = [|
  "cmap"; "head"; "hhea"; "hmtx"; "maxp"; "name"; "OS/2"; "post"; "cvt "; "fpgm"; "glyf"; "loca"; "prep"; "CFF ";
  "VORG"; "EBDT"; "EBLC"; "gasp"; "hdmx"; "kern"; "LTSH"; "PCLT"; "VDMX"; "vhea"; "vmtx"; "BASE"; "GDEF"; "GPOS";
  "GSUB"; "EBSC"; "JSTF"; "MATH"; "CBDT"; "CBLC"; "COLR"; "CPAL"; "SVG "; "sbix"; "acnt"; "avar"; "bdat"; "bloc";
  "bsln"; "cvar"; "fdsc"; "feat"; "fmtx"; "fvar"; "gvar"; "hsty"; "just"; "lcar"; "mort"; "morx"; "opbd"; "prop";
  "trak"; "Zapf"; "Silf"; "Glat"; "Gloc"; "Feat"; "Sill" |]

(* a cursor over a string *)
type cur = { d : string; mutable p : int; lim : int }
let cur ?(off = 0) ?len d = { d; p = off; lim = (match len with Some l -> off + l | None -> String.length d) }
let need c n = if c.p + n > c.lim then fail "woff2: data ends early"
let u8 c = need c 1; let v = Char.code c.d.[c.p] in c.p <- c.p + 1; v
let u16 c = let a = u8 c in let b = u8 c in (a lsl 8) lor b
let s16 c = let v = u16 c in if v >= 0x8000 then v - 0x10000 else v
(* (more than an int holds on a 32-bit OCaml, 2^30 and up: refused there,
   no WOFF2 field so large being valid; mynos-67if) *)
let u32 c = let a = u16 c in let b = u16 c in
  if a > max_int lsr 16 then fail "woff2: a 32-bit field too large here" else (a lsl 16) lor b
let base128 c =
  let v = ref 0 and fin = ref false and k = ref 0 in
  while not !fin do
    if !k = 5 then fail "woff2: UIntBase128 too long";
    let b = u8 c in
    if !k = 0 && b = 0x80 then fail "woff2: UIntBase128 with a leading zero";
    (* (past 32 bits; on a 32-bit OCaml, past its int: mynos-67if) *)
    if !v lsr 25 <> 0 || !v > max_int lsr 7 then fail "woff2: UIntBase128 overflow";
    v := (!v lsl 7) lor (b land 0x7f);
    if b land 0x80 = 0 then fin := true;
    incr k
  done;
  !v
let u255 c =
  match u8 c with
  | 253 -> u16 c
  | 255 -> u8 c + 253
  | 254 -> u8 c + 506
  | v -> v

(* a point's delta from its flag and the glyph stream (§5.2's triplet
   encoding); the flag's top bit: off-curve *)
let triplet flag c =
  let sign f v = if f land 1 = 1 then v else - v in
  let f = flag land 0x7f in
  if f < 10 then (0, sign f (((f land 14) lsl 7) + u8 c))
  else if f < 20 then (sign f ((((f - 10) land 14) lsl 7) + u8 c), 0)
  else if f < 84 then begin
    let b0 = f - 20 and b1 = u8 c in
    (sign f (1 + (b0 land 0x30) + (b1 lsr 4)), sign (f lsr 1) (1 + ((b0 land 0x0c) lsl 2) + (b1 land 0x0f)))
  end else if f < 120 then begin
    let b0 = f - 84 in
    let a = u8 c in let b = u8 c in
    (sign f (1 + ((b0 / 12) lsl 8) + a), sign (f lsr 1) (1 + (((b0 mod 12) lsr 2) lsl 8) + b))
  end else if f < 124 then begin
    let a = u8 c in let b2 = u8 c in let d = u8 c in
    (sign f ((a lsl 4) + (b2 lsr 4)), sign (f lsr 1) (((b2 land 0x0f) lsl 8) + d))
  end else begin
    let a = u8 c in let b = u8 c in let e = u8 c in let d = u8 c in
    (sign f ((a lsl 8) + b), sign (f lsr 1) ((e lsl 8) + d))
  end

(* big-endian writing *)
let put8 b v = Buffer.add_char b (Char.chr (v land 255))
let put16 b v = put8 b (v lsr 8); put8 b v
let put32 b v = put16 b ((v lsr 16) land 0xFFFF); put16 b (v land 0xFFFF)

(* the transformed glyf (§5.1): the glyf table and the loca table *)
let glyf_of data index_format_loca =
  let c = cur data in
  ignore (u16 c);                                    (* reserved *)
  let options = u16 c in
  let num_glyphs = u16 c in
  let index_format = u16 c in
  ignore index_format_loca;
  let sizes = Array.init 7 (fun _ -> u32 c) in
  let start = ref c.p in
  let stream i = let s = cur ~off:!start ~len:sizes.(i) data in start := !start + sizes.(i); s in
  let ncontour = stream 0 and npoints = stream 1 and flags = stream 2 and glyphs = stream 3
  and composites = stream 4 and bboxes = stream 5 and instructions = stream 6 in
  (* the bounding boxes' bitmap, then their values *)
  let bitmap_len = 4 * ((num_glyphs + 31) / 32) in
  need bboxes bitmap_len;
  let bitmap = String.sub data bboxes.p bitmap_len in
  bboxes.p <- bboxes.p + bitmap_len;
  let has_bbox g = Char.code bitmap.[g lsr 3] land (0x80 lsr (g land 7)) <> 0 in
  (* the overlap bitmap (option bit 0): read past, not needed *)
  if options land 1 = 1 then ignore (String.sub data !start (min (String.length data - !start) ((num_glyphs + 7) / 8)));
  let glyf = Buffer.create (String.length data * 2) in
  let offsets = Array.make (num_glyphs + 1) 0 in
  for g = 0 to num_glyphs - 1 do
    offsets.(g) <- Buffer.length glyf;
    let n = s16 ncontour in
    if n = 0 then begin
      if has_bbox g then fail "woff2: an empty glyph with a bounding box"
    end else if n > 0 then begin
      (* a simple glyph *)
      let ends = Array.make n 0 and total = ref 0 in
      for k = 0 to n - 1 do total := !total + u255 npoints; ends.(k) <- !total - 1 done;
      let np = !total in
      let xs = Array.make np 0 and ys = Array.make np 0 and on = Array.make np false in
      let x = ref 0 and y = ref 0 in
      for k = 0 to np - 1 do
        let f = u8 flags in
        let dx, dy = triplet f glyphs in
        x := !x + dx; y := !y + dy;
        xs.(k) <- !x; ys.(k) <- !y; on.(k) <- f land 0x80 = 0
      done;
      let ilen = u255 glyphs in
      need instructions ilen;
      let instr = String.sub data instructions.p ilen in
      instructions.p <- instructions.p + ilen;
      let xmin, ymin, xmax, ymax =
        if has_bbox g then (let a = s16 bboxes in let b = s16 bboxes in let c' = s16 bboxes in let d = s16 bboxes in (a, b, c', d))
        else if np = 0 then (0, 0, 0, 0)
        else (Array.fold_left min max_int xs, Array.fold_left min max_int ys, Array.fold_left max min_int xs, Array.fold_left max min_int ys) in
      put16 glyf n; put16 glyf xmin; put16 glyf ymin; put16 glyf xmax; put16 glyf ymax;
      Array.iter (put16 glyf) ends;
      put16 glyf ilen; Buffer.add_string glyf instr;
      (* flags and coordinates: short forms where they fit *)
      let fl = Array.make np 0 in
      let px = ref 0 and py = ref 0 in
      let dxs = Array.make np 0 and dys = Array.make np 0 in
      for k = 0 to np - 1 do
        let dx = xs.(k) - !px and dy = ys.(k) - !py in
        px := xs.(k); py := ys.(k);
        dxs.(k) <- dx; dys.(k) <- dy;
        let f = ref (if on.(k) then 1 else 0) in
        if dx = 0 then f := !f lor 0x10
        else if abs dx < 256 then f := !f lor 0x02 lor (if dx > 0 then 0x10 else 0);
        if dy = 0 then f := !f lor 0x20
        else if abs dy < 256 then f := !f lor 0x04 lor (if dy > 0 then 0x20 else 0);
        fl.(k) <- !f
      done;
      Array.iter (put8 glyf) fl;
      for k = 0 to np - 1 do
        let dx = dxs.(k) in
        if dx <> 0 then (if abs dx < 256 then put8 glyf (abs dx) else put16 glyf dx)
      done;
      for k = 0 to np - 1 do
        let dy = dys.(k) in
        if dy <> 0 then (if abs dy < 256 then put8 glyf (abs dy) else put16 glyf dy)
      done
    end else begin
      (* a composite glyph: its components as they are, then its
         instructions if a component says so *)
      if not (has_bbox g) then fail "woff2: a composite glyph without its bounding box";
      let a = s16 bboxes in let b = s16 bboxes in let c' = s16 bboxes in let d = s16 bboxes in
      put16 glyf (-1); put16 glyf a; put16 glyf b; put16 glyf c'; put16 glyf d;
      let start = composites.p in
      let more = ref true and instr = ref false in
      while !more do
        let f = u16 composites in
        ignore (u16 composites);
        let argsize = if f land 0x0001 <> 0 then 4 else 2 in
        let tsize = if f land 0x0008 <> 0 then 2 else if f land 0x0040 <> 0 then 4 else if f land 0x0080 <> 0 then 8 else 0 in
        need composites (argsize + tsize);
        composites.p <- composites.p + argsize + tsize;
        if f land 0x0100 <> 0 then instr := true;
        more := f land 0x0020 <> 0
      done;
      Buffer.add_string glyf (String.sub data start (composites.p - start));
      if !instr then begin
        let ilen = u255 glyphs in
        need instructions ilen;
        put16 glyf ilen;
        Buffer.add_string glyf (String.sub data instructions.p ilen);
        instructions.p <- instructions.p + ilen
      end
    end;
    (* each glyph on a 4-byte boundary (loca's short offsets need 2) *)
    while Buffer.length glyf land 3 <> 0 do put8 glyf 0 done
  done;
  offsets.(num_glyphs) <- Buffer.length glyf;
  let loca = Buffer.create (4 * (num_glyphs + 1)) in
  Array.iter (fun o -> if index_format = 0 then put16 loca (o / 2) else put32 loca o) offsets;
  (Buffer.contents glyf, Buffer.contents loca, num_glyphs, offsets)

(* hmtx's transform (§5.4): advances, and the left side bearings given or
   taken from the glyphs' xMin *)
let hmtx_of data ~num_hmetrics ~num_glyphs ~xmin =
  let c = cur data in
  let flags = u8 c in
  let adv = Array.init num_hmetrics (fun _ -> u16 c) in
  let lsb = Array.init num_hmetrics (fun g -> if flags land 1 = 0 then s16 c else xmin g) in
  let mono = Array.init (num_glyphs - num_hmetrics) (fun k -> if flags land 2 = 0 then s16 c else xmin (num_hmetrics + k)) in
  let b = Buffer.create (4 * num_glyphs) in
  Array.iteri (fun i a -> put16 b a; put16 b lsb.(i)) adv;
  Array.iter (put16 b) mono;
  Buffer.contents b

(* an sfnt from its tables (tag order, padded, checksummed) *)
let sfnt flavor tables =
  let tables = List.sort (fun (a, _) (b, _) -> compare a b) tables in
  let n = List.length tables in
  let b = Buffer.create 65536 in
  Buffer.add_string b flavor;
  let rec lg x k = if x >= 2 then lg (x / 2) (k + 1) else k in
  let sel = lg n 0 in
  put16 b n; put16 b (16 lsl sel); put16 b sel; put16 b (n * 16 - (16 lsl sel));
  let pad l = (l + 3) land lnot 3 in
  (* the sum of its 32-bit words, modulo 2^32, as its two 16-bit halves
     (an int of a 32-bit OCaml holds 31 bits: mynos-67if); the low
     halves' carries into the high one every 8192 words, before a sum of
     them could pass 2^30 *)
  let checksum s =
    let hi = ref 0 and lo = ref 0 in
    let s = s ^ String.make (pad (String.length s) - String.length s) '\000' in
    for k = 0 to String.length s / 4 - 1 do
      hi := !hi + ((Char.code s.[4 * k] lsl 8) lor Char.code s.[4 * k + 1]);
      lo := !lo + ((Char.code s.[4 * k + 2] lsl 8) lor Char.code s.[4 * k + 3]);
      if k land 8191 = 8191 then (hi := (!hi + !lo lsr 16) land 0xFFFF; lo := !lo land 0xFFFF)
    done;
    ((!hi + !lo lsr 16) land 0xFFFF, !lo land 0xFFFF) in
  let off = ref (12 + 16 * n) in
  List.iter (fun (tag, data) ->
      let sh, sl = checksum data in
      Buffer.add_string b tag; put16 b sh; put16 b sl; put32 b !off; put32 b (String.length data);
      off := !off + pad (String.length data)) tables;
  List.iter (fun (_, data) ->
      Buffer.add_string b data;
      Buffer.add_string b (String.make (pad (String.length data) - String.length data) '\000')) tables;
  Buffer.contents b

let to_sfnt (d : string) =
  let c = cur d in
  if String.length d < 48 || String.sub d 0 4 <> "wOF2" then fail "woff2: not WOFF2";
  c.p <- 4;
  (* (its four bytes: 0x74746366, "ttcf", a collection) *)
  let flavor = String.sub d 4 4 in
  c.p <- 8;
  if flavor = "ttcf" then fail "woff2: a font collection";
  ignore (u32 c);                                       (* length *)
  let num_tables = u16 c in
  ignore (u16 c); ignore (u32 c);
  let total_compressed = u32 c in
  c.p <- 48;
  (* the directory *)
  let dir = List.init num_tables (fun _ ->
      let flags = u8 c in
      let tag = if flags land 0x3f = 63 then (need c 4; let t = String.sub d c.p 4 in c.p <- c.p + 4; t) else known_tags.(flags land 0x3f) in
      let version = flags lsr 6 in
      let orig = base128 c in
      let transformed = match tag with "glyf" | "loca" -> version = 0 | _ -> version <> 0 in
      let len = if transformed then base128 c else orig in
      (tag, transformed, orig, len)) in
  need c total_compressed;
  let stream = Brotli.decompress ~limit:(64 * 1024 * 1024) (String.sub d c.p total_compressed) in
  (* each table's bytes in the stream, in the directory's order *)
  let at = ref 0 in
  let raw = List.map (fun (tag, tr, orig, len) ->
      if !at + len > String.length stream then fail "woff2: a table past the stream";
      let s = String.sub stream !at len in
      at := !at + len;
      (tag, tr, orig, s)) dir in
  let find tag = List.find_opt (fun (t, _, _, _) -> t = tag) raw in
  let u16_at s i = (Char.code s.[i] lsl 8) lor Char.code s.[i + 1] in
  let glyf_loca = match find "glyf" with
    | Some (_, true, _, s) ->
      let index_format = match find "head" with Some (_, _, _, h) when String.length h >= 52 -> u16_at h 50 | _ -> 0 in
      Some (glyf_of s index_format)
    | _ -> None in
  let tables = List.filter_map (fun (tag, tr, _, s) ->
      match tag, glyf_loca with
      | "glyf", Some (g, _, _, _) when tr -> Some (tag, g)
      | "loca", Some (_, l, _, _) when tr -> Some (tag, l)
      | "hmtx", _ when tr ->
        let num_hmetrics = match find "hhea" with Some (_, _, _, h) when String.length h >= 36 -> u16_at h 34 | _ -> fail "woff2: no hhea" in
        let num_glyphs = match find "maxp" with Some (_, _, _, m) when String.length m >= 6 -> u16_at m 4 | _ -> fail "woff2: no maxp" in
        let xmin g = match glyf_loca with
          | Some (gl, _, n, offs) when g < n && offs.(g + 1) > offs.(g) ->
            let v = u16_at gl (offs.(g) + 2) in if v >= 0x8000 then v - 0x10000 else v
          | _ -> 0 in
        Some (tag, hmtx_of s ~num_hmetrics ~num_glyphs ~xmin)
      | _ when tr -> fail "woff2: an unknown transform (%s)" tag
      | _ -> Some (tag, s)) raw in
  sfnt flavor tables
