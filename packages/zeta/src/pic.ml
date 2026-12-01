(* Pictures for the build: PNG read with its alpha, the TMS9918's colours,
   and msxdsl's rules for cutting a picture into sprite frames
   (Sprites.from_png) and into tiles (Tiles.from_png, _encode_cell). *)

exception Error of string

let err fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

(* ---------------------------------------------------------------- PNG *)

type image = { w : int; h : int; rgb : int array; alpha : int array }

let be32 s o =
  (Char.code s.[o] lsl 24) lor (Char.code s.[o + 1] lsl 16) lor (Char.code s.[o + 2] lsl 8) lor Char.code s.[o + 3]

let paeth a b c =
  let p = a + b - c in
  let pa = abs (p - a) and pb = abs (p - b) and pc = abs (p - c) in
  if pa <= pb && pa <= pc then a else if pb <= pc then b else c

let read_png name s =
  if String.length s < 8 || String.sub s 0 8 <> "\137PNG\r\n\026\n" then err "%s: not a PNG file" name;
  let width = ref 0 and height = ref 0 and depth = ref 0 and ctype = ref 0 and interlace = ref 0 in
  let palette = ref [||] and trns = ref [||] and idat = Buffer.create (String.length s) in
  let rec chunks o =
    if o + 8 <= String.length s then begin
      let len = be32 s o and kind = String.sub s (o + 4) 4 in
      if o + 12 + len > String.length s then err "%s: the file is cut short" name;
      let d = String.sub s (o + 8) len in
      (match kind with
       | "IHDR" -> width := be32 d 0; height := be32 d 4; depth := Char.code d.[8]; ctype := Char.code d.[9];
         interlace := Char.code d.[12]
       | "PLTE" -> palette := Array.init (len / 3) (fun i ->
           (Char.code d.[3 * i] lsl 16) lor (Char.code d.[3 * i + 1] lsl 8) lor Char.code d.[3 * i + 2])
       | "tRNS" -> trns := Array.init len (fun i -> Char.code d.[i])
       | "IDAT" -> Buffer.add_string idat d
       | _ -> ());
      if kind <> "IEND" then chunks (o + 12 + len)
    end in
  chunks 8;
  let w = !width and h = !height and depth = !depth and ctype = !ctype in
  if w <= 0 || h <= 0 || w * h > 4_000_000 then err "%s: an image of %d x %d" name w h;
  if !interlace <> 0 then err "%s: an interlaced PNG (save it without interlacing)" name;
  let channels = match ctype with 0 -> 1 | 2 -> 3 | 3 -> 1 | 4 -> 2 | 6 -> 4 | _ -> err "%s: colour type %d" name ctype in
  let raw = try Inflate.zlib (Buffer.contents idat) with Inflate.Error m -> err "%s: %s" name m in
  let bpp = max 1 (channels * depth / 8) in
  let rgb = Array.make (w * h) 0 and alpha = Array.make (w * h) 255 in
  let stride = (w * channels * depth + 7) / 8 in
  let prev = Bytes.make stride '\000' and cur = Bytes.make stride '\000' in
  let pos = ref 0 in
  for y = 0 to h - 1 do
    if !pos + 1 + stride > String.length raw then err "%s: the pixels are cut short" name;
    let ft = Char.code raw.[!pos] in
    for i = 0 to stride - 1 do
      let x = Char.code raw.[!pos + 1 + i] in
      let a = if i >= bpp then Char.code (Bytes.get cur (i - bpp)) else 0 in
      let b = Char.code (Bytes.get prev i) in
      let c = if i >= bpp then Char.code (Bytes.get prev (i - bpp)) else 0 in
      let v = match ft with
        | 0 -> x | 1 -> x + a | 2 -> x + b | 3 -> x + (a + b) / 2 | 4 -> x + paeth a b c
        | _ -> err "%s: a bad filter" name in
      Bytes.set cur i (Char.chr (v land 255))
    done;
    pos := !pos + 1 + stride;
    let sample k =
      if depth = 8 then Char.code (Bytes.get cur k)
      else if depth = 16 then Char.code (Bytes.get cur (2 * k))
      else
        let per = 8 / depth in
        let byte = Char.code (Bytes.get cur (k / per)) in
        (byte lsr (8 - depth * (k mod per + 1))) land ((1 lsl depth) - 1) in
    let scale v = if depth >= 8 then v else v * 255 / ((1 lsl depth) - 1) in
    for x = 0 to w - 1 do
      let k = x * channels and i = y * w + x in
      (match ctype with
       | 0 -> let g = scale (sample k) in rgb.(i) <- (g lsl 16) lor (g lsl 8) lor g
       | 2 -> rgb.(i) <- (sample k lsl 16) lor (sample (k + 1) lsl 8) lor sample (k + 2)
       | 3 ->
         let idx = sample k in
         rgb.(i) <- (if idx < Array.length !palette then !palette.(idx) else 0);
         if idx < Array.length !trns then alpha.(i) <- !trns.(idx)
       | 4 -> let g = scale (sample k) in rgb.(i) <- (g lsl 16) lor (g lsl 8) lor g; alpha.(i) <- sample (k + 1)
       | _ -> rgb.(i) <- (sample k lsl 16) lor (sample (k + 1) lsl 8) lor sample (k + 2); alpha.(i) <- sample (k + 3))
    done;
    Bytes.blit cur 0 prev 0 stride
  done;
  { w; h; rgb; alpha }

(* ---------------------------------------------------------------- the TMS9918's colours *)

let palette = [| 0, 0, 0; 0, 0, 0; 33, 200, 66; 94, 220, 120; 84, 85, 237; 125, 118, 252; 212, 82, 77;
                 66, 235, 245; 252, 85, 84; 255, 121, 120; 212, 193, 84; 230, 206, 128; 33, 176, 59;
                 201, 91, 186; 204, 204, 204; 255, 255, 255 |]

(* msxdsl's nearest_color: a weighted distance, never 0 (transparent) *)
(* a game's palette (an MSX2 sprite's `palette P`): the colours to match
   instead of the TMS9918's, entry 0 left out (transparent) *)
let custom : (int * int * int) array option ref = ref None

let nearest c =
  let r = c lsr 16 and g = (c lsr 8) land 255 and b = c land 255 in
  let best = ref max_int and bi = ref 1 in
  let palette = match !custom with Some p -> p | None -> palette in
  Array.iteri (fun i (pr, pg, pb) ->
      if i > 0 then begin
        let d = 2 * (r - pr) * (r - pr) + 4 * (g - pg) * (g - pg) + 3 * (b - pb) * (b - pb) in
        if d < !best then (best := d; bi := i)
      end) palette;
  !bi

(* the picture as colour numbers, 0 where transparent: alpha < 128, or the
   colour [transparent] *)
let colours ?transparent (im : image) =
  Array.init (im.w * im.h) (fun i ->
      if im.alpha.(i) < 128 || Some im.rgb.(i) = transparent then 0 else nearest im.rgb.(i))

(* ---------------------------------------------------------------- sprites *)

(* the frames of a sheet: size x size cells, left to right, top to bottom;
   with no alpha in the picture its top-left colour is transparent. Each
   frame's planes (layers 1: every pixel, in the frame's most frequent
   colour; layers 2: that colour, then the others in the second most
   frequent), each a size x size grid of 0/1, and their colours; then,
   with mirror, the same mirrored within the first [width] columns. *)
let sprite_frames ~name ~size ~layers ~mirror ~width ?count (im : image) =
  if layers < 1 || layers > 2 then err "%s: layers 1 or 2" name;
  let has_alpha = Array.exists (fun a -> a < 255) im.alpha in
  let transparent = if has_alpha then None else Some im.rgb.(0) in
  let col = colours ?transparent im in
  let nx = im.w / size and ny = im.h / size in
  if nx = 0 || ny = 0 then err "%s is smaller than one %d x %d frame" name size size;
  let cells = List.concat (List.init ny (fun cy -> List.init nx (fun cx -> cx, cy))) in
  let cells = match count with Some n -> List.filteri (fun i _ -> i < n) cells | None -> cells in
  let planes = ref [] and cols = ref [] in
  List.iter (fun (cx, cy) ->
      let at x y = col.((cy * size + y) * im.w + cx * size + x) in
      let hist = Array.make 16 0 in
      for y = 0 to size - 1 do for x = 0 to size - 1 do
          let v = at x y in if v > 0 then hist.(v) <- hist.(v) + 1 done done;
      let order = List.sort (fun a b -> compare (- hist.(a), a) (- hist.(b), b))
          (List.filter (fun c -> hist.(c) > 0) (List.init 16 Fun.id)) in
      let c1 = match order with c :: _ -> c | [] -> 15 in
      let grid f = Array.init size (fun y -> Array.init size (fun x -> if f (at x y) then 1 else 0)) in
      if layers = 1 then (planes := grid (fun v -> v > 0) :: !planes; cols := c1 :: !cols)
      else begin
        let c2 = match order with _ :: c :: _ -> c | _ -> c1 in
        (* the main colour's plane, then every other pixel in the second *)
        planes := grid (fun v -> v > 0 && v <> c1) :: grid (fun v -> v = c1) :: !planes;
        cols := c2 :: c1 :: !cols
      end) cells;
  let planes = List.rev !planes and cols = List.rev !cols in
  let width = match width with Some w -> w | None -> size in
  let mirrored = if mirror then
      List.map (fun g -> Array.map (fun row -> Array.init size (fun x -> if x < width then row.(width - 1 - x) else row.(x))) g) planes
    else [] in
  List.length cells, planes @ mirrored, cols

(* the MSX2's sprite mode 2 (msxdsl's _spr2_lines): a colour a line. Each
   line's most frequent colour (ties: the lower) is the first plane's
   colour there, and with one layer every pixel of the line is drawn in
   it; with two, the line's other pixels go to the second plane, in their
   most frequent colour (a CC sprite, OR-mixed). -> frames, planes (as
   sprite_frames: a frame's layers in order, then the mirrored ones), and
   each original plane's line colours *)
let rec sprite_frames_lines ?(shared = false) ?(overlap = false) ?figure ~name ~size ~layers ~mirror ~width ?count (im : image) =
  if layers < 1 || layers > 2 then err "%s: layers 1 or 2" name;
  if overlap then sprite_overlap ~shared ~name ~size ~layers ~mirror ?count im else
  let has_alpha = Array.exists (fun a -> a < 255) im.alpha in
  let transparent = if has_alpha then None else Some im.rgb.(0) in
  let col = colours ?transparent im in
  let nx = im.w / size and ny = im.h / size in
  if nx = 0 || ny = 0 then err "%s is smaller than one %d x %d frame" name size size;
  (* figure (w, h) (msxdsl's figure=): frames of w x h, each cut into its
     16 x 16 quarters (row by row): a quarter a cell, in that order; the
     shared colours a quarter's over the frames *)
  let groups, cells = match figure with
    | None ->
      let cells = List.concat (List.init ny (fun cy -> List.init nx (fun cx -> cx, cy))) in
      1, (match count with Some n -> List.filteri (fun i _ -> i < n) cells | None -> cells)
    | Some (fw, fh) ->
      if fw mod size <> 0 || fh mod size <> 0 then err "%s: figure (%d, %d): multiples of %d" name fw fh size;
      if mirror then err "%s: figure with mirror: not yet" name;
      let qx = fw / size and qy = fh / size in
      let figs = List.concat (List.init (im.h / fh) (fun fy -> List.init (im.w / fw) (fun fx -> fx, fy))) in
      let figs = match count with Some n -> List.filteri (fun i _ -> i < n) figs | None -> figs in
      qx * qy, List.concat_map (fun (fx, fy) -> List.init (qx * qy) (fun q -> fx * qx + q mod qx, fy * qy + q / qx)) figs in
  let planes = ref [] and lines = ref [] in
  let order_of hist = List.sort (fun a b -> compare (- hist.(a), a) (- hist.(b), b))
      (List.filter (fun c -> hist.(c) > 0) (List.init 16 Fun.id)) in
  (* shared (msxdsl's shared_colors=True): each line's colours over all the
     frames, most frequent first (with one layer each frame's line counted
     as mode 2 shows it: its set pixels in its main colour); every frame
     then splits its line by them *)
  let joint_of cells = if not shared then None else begin
      let j1 = Array.make size 0 and j2 = Array.make size 0 in
      for y = 0 to size - 1 do
        let hist = Array.make 16 0 in
        List.iter (fun (cx, cy) ->
            let at x = col.((cy * size + y) * im.w + cx * size + x) in
            if layers = 1 then begin
              let h = Array.make 16 0 in
              for x = 0 to size - 1 do let v = at x in if v > 0 then h.(v) <- h.(v) + 1 done;
              match order_of h with
              | main :: _ -> hist.(main) <- hist.(main) + Array.fold_left ( + ) 0 h
              | [] -> ()
            end else
              for x = 0 to size - 1 do let v = at x in if v > 0 then hist.(v) <- hist.(v) + 1 done) cells;
        let order = order_of hist in
        if List.length order > layers then
          err "%s: shared colours: line %d has %d colours over the frames; a shared block holds %d" name y (List.length order) layers;
        (match order with c :: r -> j1.(y) <- c; (match r with d :: _ -> j2.(y) <- d | [] -> ()) | [] -> ())
      done;
      Some (j1, j2)
    end in
  let joints = Array.init groups (fun g -> joint_of (List.filteri (fun i _ -> i mod groups = g) cells)) in
  List.iteri (fun ci (cx, cy) ->
      let joint = joints.(ci mod groups) in
      let at x y = col.((cy * size + y) * im.w + cx * size + x) in
      let c1 = Array.make size 0 and c2 = Array.make size 0 in
      (match joint with
       | Some (j1, j2) -> Array.blit j1 0 c1 0 size; Array.blit j2 0 c2 0 size
       | None ->
         for y = 0 to size - 1 do
           let hist = Array.make 16 0 in
           for x = 0 to size - 1 do let v = at x y in if v > 0 then hist.(v) <- hist.(v) + 1 done;
           (match order_of hist with c :: r -> c1.(y) <- c; (match r with d :: _ -> c2.(y) <- d | [] -> ()) | [] -> ())
         done);
      let grid f = Array.init size (fun y -> Array.init size (fun x -> if f y (at x y) then 1 else 0)) in
      if layers = 1 then begin
        planes := grid (fun _ v -> v > 0) :: !planes; lines := Array.to_list c1 :: !lines
      end else begin
        planes := grid (fun y v -> v > 0 && v <> c1.(y)) :: grid (fun y v -> v = c1.(y)) :: !planes;
        lines := Array.to_list c2 :: Array.to_list c1 :: !lines
      end) cells;
  let planes = List.rev !planes and lines = List.rev !lines in
  let width = match width with Some w -> w | None -> size in
  let mirrored = if mirror then
      List.map (fun g -> Array.map (fun row -> Array.init size (fun x -> if x < width then row.(width - 1 - x) else row.(x))) g) planes
    else [] in
  List.length cells / groups, planes @ mirrored, lines

(* overlap (msxdsl's overlap=True, layers 2): the picture holds the planes
   side by side, cell 2f frame f's first plane, 2f + 1 its second; every
   opaque pixel of a cell is set in its plane (so the planes may overlap),
   each plane's line colours its lines' main colours (shared: over all the
   frames of that layer, as one layer's) *)
and sprite_overlap ~shared ~name ~size ~layers ~mirror ?count (im : image) =
  if layers <> 2 then err "%s: overlap takes two layers" name;
  if mirror then err "%s: overlap with mirror: not yet" name;
  let has_alpha = Array.exists (fun a -> a < 255) im.alpha in
  let transparent = if has_alpha then None else Some im.rgb.(0) in
  let col = colours ?transparent im in
  let nx = im.w / size and ny = im.h / size in
  let cells = List.concat (List.init ny (fun cy -> List.init nx (fun cx -> cx, cy))) in
  let cells = match count with Some n -> List.filteri (fun i _ -> i < 2 * n) cells | None -> cells in
  if List.length cells mod 2 <> 0 then err "%s: overlap: %d cells; the planes come in pairs" name (List.length cells);
  let order_of hist = List.sort (fun a b -> compare (- hist.(a), a) (- hist.(b), b))
      (List.filter (fun c -> hist.(c) > 0) (List.init 16 Fun.id)) in
  let main_lines (cx, cy) =
    Array.init size (fun y ->
        let h = Array.make 16 0 in
        for x = 0 to size - 1 do let v = col.((cy * size + y) * im.w + cx * size + x) in if v > 0 then h.(v) <- h.(v) + 1 done;
        h) in
  let joint k =
    let mine = List.filteri (fun i _ -> i mod 2 = k) cells in
    Array.init size (fun y ->
        let hist = Array.make 16 0 in
        List.iter (fun c -> let h = (main_lines c).(y) in
                    match order_of h with
                    | m :: _ -> hist.(m) <- hist.(m) + Array.fold_left ( + ) 0 h
                    | [] -> ()) mine;
        match order_of hist with
        | [] -> 0
        | [ c ] -> c
        | _ -> err "%s: shared colours: layer %d's line %d has more than one colour over the frames" name (k + 1) y) in
  let j = if shared then Some (joint 0, joint 1) else None in
  let planes = ref [] and lines = ref [] in
  List.iteri (fun i (cx, cy) ->
      let at x y = col.((cy * size + y) * im.w + cx * size + x) in
      let lc = match j with
        | Some (a, b) -> if i mod 2 = 0 then a else b
        | None -> Array.map (fun h -> match order_of h with c :: _ -> c | [] -> 0) (main_lines (cx, cy)) in
      planes := Array.init size (fun y -> Array.init size (fun x -> if at x y > 0 then 1 else 0)) :: !planes;
      lines := Array.to_list lc :: !lines) cells;
  List.length cells / 2, List.rev !planes, List.rev !lines

(* a plane as the VDP's bytes: 16 x 16 in the quadrant order (top left,
   bottom left, top right, bottom right), 8 x 8 as it is *)
let sprite_bytes size (g : int array array) =
  let byte y x0 = let v = ref 0 in for x = 0 to 7 do v := (!v lsl 1) lor g.(y).(x0 + x) done; !v in
  if size = 8 then List.init 8 (fun y -> byte y 0)
  else List.init 16 (fun y -> byte y 0) @ List.init 16 (fun y -> byte y 8)

(* ---------------------------------------------------------------- tiles *)

(* an 8 x 8 cell of colour numbers as 8 pattern bytes and 8 colour bytes
   (msxdsl's _encode_cell): the background the [bg] colour where the cell
   has it, else its most frequent colour; a row of one colour is 0x00 on
   the background or 0xFF in its colour *)
let encode_cell ~where ?bg (grid : int array array) =
  let hist = Hashtbl.create 4 in
  Array.iter (Array.iter (fun c -> Hashtbl.replace hist c (1 + try Hashtbl.find hist c with Not_found -> 0))) grid;
  let pick l = List.fold_left (fun best (c, k) ->
      match best with
      | Some (bc, bk) when bk > k || (bk = k && bc < c) -> best
      | _ -> Some (c, k)) None l in
  let all = Hashtbl.fold (fun c k acc -> (c, k) :: acc) hist [] in
  let cell_bg = match bg with
    | Some b when Hashtbl.mem hist b -> b
    | _ -> (match pick all with Some (c, _) -> c | None -> 0) in
  let cell_fg = match pick (List.filter (fun (c, _) -> c <> cell_bg) all) with Some (c, _) -> c | None -> cell_bg in
  let pats = ref [] and cols = ref [] in
  Array.iteri (fun y row ->
      let cs = List.sort_uniq compare (Array.to_list row) in
      match cs with
      | [ c ] ->
        if c = cell_bg then (pats := 0 :: !pats; cols := ((cell_fg lsl 4) lor c) :: !cols)
        else (pats := 0xFF :: !pats; cols := ((c lsl 4) lor cell_bg) :: !cols)
      | [ a; b ] ->
        let bgc = if a = cell_bg || b = cell_bg then cell_bg else a in
        let fg = if a = bgc then b else a in
        let bits = Array.fold_left (fun acc c -> (acc lsl 1) lor (if c = fg then 1 else 0)) 0 row in
        pats := bits :: !pats; cols := ((fg lsl 4) lor bgc) :: !cols
      | _ -> err "%s: pixel row %d uses %d colours; the TMS9918 allows 2 a row of 8" where y (List.length cs)) grid;
  List.rev !pats, List.rev !cols

(* a picture cut into 8 x 8 tiles, row by row *)
let tiles ~name ?bg ?count (im : image) =
  if im.w mod 8 <> 0 || im.h mod 8 <> 0 then err "%s is %d x %d, not a multiple of 8" name im.w im.h;
  let col = colours im in
  let n = (im.w / 8) * (im.h / 8) in
  let n = match count with Some c -> min c n | None -> n in
  let cols8 = im.w / 8 in
  let pats = ref [] and cs = ref [] in
  for k = 0 to n - 1 do
    let cx = k mod cols8 and cy = k / cols8 in
    let grid = Array.init 8 (fun y -> Array.init 8 (fun x -> col.((cy * 8 + y) * im.w + cx * 8 + x))) in
    let p, c = encode_cell ~where:(Printf.sprintf "%s: cell (%d, %d)" name cx cy) ?bg grid in
    pats := List.rev_append p !pats; cs := List.rev_append c !cs
  done;
  n, List.rev !pats, List.rev !cs
