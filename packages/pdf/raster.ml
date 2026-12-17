(* Filling polygons with antialiasing: signed area accumulated, as font-rs
   does (and Ariadne's Ttf): every edge adds to the cells it crosses how
   much of them it covers, and how much to their right; a running sum along
   each row then gives each pixel's winding, its coverage. Exact area, any
   number of edges, a pass over the edges and one over the pixels of the
   polygons' box. Nonzero by clamping the winding, even-odd by folding it.

   The result is a coverage map (a byte a pixel over a box), which the
   renderer paints with a colour, a shading or an image, or keeps as a
   clip. No input or output. *)

type canvas = { w : int; h : int; px : int array }      (* 0xRRGGBB, rows from the top *)

let canvas w h colour = { w; h; px = Array.make (w * h) colour }

(* coverage over a box: 0 none, 255 all *)
type cov = { x : int; y : int; cw : int; ch : int; c : Bytes.t }

let empty_cov = { x = 0; y = 0; cw = 0; ch = 0; c = Bytes.empty }

(* a clip: a box of the canvas, and inside it a coverage, or all of it *)
type clip = { bx0 : int; by0 : int; bx1 : int; by1 : int; mask : cov option }

let full_clip (cv : canvas) = { bx0 = 0; by0 = 0; bx1 = cv.w; by1 = cv.h; mask = None }

(* ---- accumulation ---- *)

let scratch = ref (Float.Array.make 0 0.)

let buffer n =
  if Float.Array.length !scratch < n then scratch := Float.Array.make (max n (2 * Float.Array.length !scratch)) 0.;
  !scratch

(* an edge whose x is inside [0, w] (a row is w + 2 cells) *)
let line a stride h x0 y0 x1 y1 =
  if y0 <> y1 then begin
    let dir, x0, y0, x1, y1 = if y0 < y1 then (1., x0, y0, x1, y1) else (-1., x1, y1, x0, y0) in
    let dxdy = (x1 -. x0) /. (y1 -. y0) in
    let x = ref (if y0 < 0. then x0 -. y0 *. dxdy else x0) in
    let ystart = if y0 < 0. then 0 else int_of_float y0 in
    let yend = min h (int_of_float (Float.ceil y1)) in
    for y = ystart to yend - 1 do
      let row = y * stride in
      let fy = float y in
      let dy = Float.min (fy +. 1.) y1 -. Float.max fy y0 in
      let xnext = !x +. dxdy *. dy in
      let d = dy *. dir in
      let xa, xb = if !x < xnext then (!x, xnext) else (xnext, !x) in
      let xa = Float.max 0. xa and xb = Float.max 0. xb in
      let x0floor = Float.of_int (int_of_float xa) in
      let x0i = int_of_float x0floor in
      let x1ceil = Float.ceil xb in
      let x1i = int_of_float x1ceil in
      if x1i <= x0i + 1 then begin
        let xmf = 0.5 *. (!x +. xnext) -. x0floor in
        let i = row + x0i in
        Float.Array.unsafe_set a i (Float.Array.unsafe_get a i +. d -. d *. xmf);
        Float.Array.unsafe_set a (i + 1) (Float.Array.unsafe_get a (i + 1) +. d *. xmf)
      end else begin
        let s = 1. /. (xb -. xa) in
        let x0f = xa -. x0floor in
        let a0 = 0.5 *. s *. (1. -. x0f) *. (1. -. x0f) in
        let x1f = xb -. x1ceil +. 1. in
        let am = 0.5 *. s *. x1f *. x1f in
        let i = row + x0i in
        Float.Array.unsafe_set a i (Float.Array.unsafe_get a i +. d *. a0);
        if x1i = x0i + 2 then
          Float.Array.unsafe_set a (i + 1) (Float.Array.unsafe_get a (i + 1) +. d *. (1. -. a0 -. am))
        else begin
          let a1 = s *. (1.5 -. x0f) in
          Float.Array.unsafe_set a (i + 1) (Float.Array.unsafe_get a (i + 1) +. d *. (a1 -. a0));
          let ds = d *. s in
          for xi = x0i + 2 to x1i - 2 do
            Float.Array.unsafe_set a (row + xi) (Float.Array.unsafe_get a (row + xi) +. ds)
          done;
          let a2 = a1 +. float (x1i - x0i - 3) *. s in
          Float.Array.unsafe_set a (row + x1i - 1) (Float.Array.unsafe_get a (row + x1i - 1) +. d *. (1. -. a2 -. am))
        end;
        Float.Array.unsafe_set a (row + x1i) (Float.Array.unsafe_get a (row + x1i) +. d *. am)
      end;
      x := xnext
    done
  end

(* an edge cut where it leaves [0, w]: the part to the left becomes an
   edge on x = 0 (it covers all the row to its right), the part to the
   right one on x = w *)
let rec edge a stride w h x0 y0 x1 y1 =
  let fw = float w in
  if y0 = y1 then ()
  else if x0 <= 0. && x1 <= 0. then line a stride h 0. y0 0. y1
  else if x0 >= fw && x1 >= fw then line a stride h fw y0 fw y1
  else if (x0 < 0.) <> (x1 < 0.) then begin
    let yi = y0 +. (y1 -. y0) *. (0. -. x0) /. (x1 -. x0) in
    edge a stride w h x0 y0 0. yi; edge a stride w h 0. yi x1 y1
  end else if (x0 > fw) <> (x1 > fw) then begin
    let yi = y0 +. (y1 -. y0) *. (fw -. x0) /. (x1 -. x0) in
    edge a stride w h x0 y0 fw yi; edge a stride w h fw yi x1 y1
  end else line a stride h x0 y0 x1 y1

(* polygons (x, y, x, y ... closed implicitly) to coverage, in the clip *)
let coverage ?(evenodd = false) (clip : clip) (polys : float array list) =
  let minx = ref infinity and miny = ref infinity and maxx = ref neg_infinity and maxy = ref neg_infinity in
  List.iter (fun p ->
      let n = Array.length p / 2 in
      for i = 0 to n - 1 do
        let x = Array.unsafe_get p (2 * i) and y = Array.unsafe_get p (2 * i + 1) in
        if x < !minx then minx := x; if x > !maxx then maxx := x;
        if y < !miny then miny := y; if y > !maxy then maxy := y
      done) polys;
  if !minx > !maxx || Float.is_nan !minx || Float.is_nan !maxx then empty_cov
  else begin
    let clampi v = if v < -1e6 then -1000000 else if v > 1e6 then 1000000 else int_of_float v in
    let x0 = max clip.bx0 (clampi (Float.floor !minx)) and y0 = max clip.by0 (clampi (Float.floor !miny)) in
    let x1 = min clip.bx1 (clampi (Float.ceil !maxx)) and y1 = min clip.by1 (clampi (Float.ceil !maxy)) in
    if x1 <= x0 || y1 <= y0 then empty_cov
    else begin
      let w = x1 - x0 and h = y1 - y0 in
      let stride = w + 2 in
      let a = buffer (stride * h) in
      let fx = float x0 and fy = float y0 in
      List.iter (fun p ->
          let n = Array.length p / 2 in
          if n >= 2 then
            for i = 0 to n - 1 do
              let j = if i + 1 = n then 0 else i + 1 in
              let ax = Array.unsafe_get p (2 * i) -. fx and ay = Array.unsafe_get p (2 * i + 1) -. fy in
              let bx = Array.unsafe_get p (2 * j) -. fx and by = Array.unsafe_get p (2 * j + 1) -. fy in
              if ay <> by && not (Float.is_nan ax || Float.is_nan bx) then edge a stride w h ax ay bx by
            done) polys;
      let c = Bytes.make (w * h) '\000' in
      for y = 0 to h - 1 do
        let row = y * stride and o = y * w in
        let acc = ref 0. in
        for x = 0 to w - 1 do
          acc := !acc +. Float.Array.unsafe_get a (row + x);
          Float.Array.unsafe_set a (row + x) 0.;
          let v = Float.abs !acc in
          let v = if evenodd then (let m = Float.rem v 2. in if m > 1. then 2. -. m else m) else v in
          if v > 0.002 then
            Bytes.unsafe_set c (o + x) (Char.unsafe_chr (if v >= 1. then 255 else int_of_float (v *. 255. +. 0.5)))
        done;
        Float.Array.unsafe_set a (row + w) 0.; Float.Array.unsafe_set a (row + w + 1) 0.
      done;
      let cv = { x = x0; y = y0; cw = w; ch = h; c } in
      match clip.mask with
      | None -> cv
      | Some m ->
        (* the clip's coverage multiplied in *)
        for y = 0 to h - 1 do
          let my = y0 + y - m.y in
          for x = 0 to w - 1 do
            let i = y * w + x in
            let v = Char.code (Bytes.unsafe_get c i) in
            if v > 0 then begin
              let mx = x0 + x - m.x in
              let mv = if my >= 0 && my < m.ch && mx >= 0 && mx < m.cw then Char.code (Bytes.unsafe_get m.c (my * m.cw + mx)) else 0 in
              Bytes.unsafe_set c i (Char.unsafe_chr ((v * mv + 127) / 255))
            end
          done
        done;
        cv
    end
  end

(* a clip narrowed by a coverage (W n) *)
let intersect (clip : clip) (cv : cov) =
  if cv.cw = 0 then { bx0 = 0; by0 = 0; bx1 = 0; by1 = 0; mask = None }
  else
    (* the coverage was made in the clip (its mask multiplied in): it is the clip's new mask *)
    let full = ref true in
    Bytes.iter (fun ch -> if ch <> '\255' then full := false) cv.c;
    { bx0 = max clip.bx0 cv.x; by0 = max clip.by0 cv.y; bx1 = min clip.bx1 (cv.x + cv.cw); by1 = min clip.by1 (cv.y + cv.ch);
      mask = (if !full && clip.mask = None then None else Some cv) }

(* the clip's coverage over a box (for what is painted without a polygon:
   images, shadings): 255 where the clip has no mask *)
let clip_at (clip : clip) x y =
  if x < clip.bx0 || x >= clip.bx1 || y < clip.by0 || y >= clip.by1 then 0
  else match clip.mask with
    | None -> 255
    | Some m ->
      let mx = x - m.x and my = y - m.y in
      if mx >= 0 && my >= 0 && mx < m.cw && my < m.ch then Char.code (Bytes.unsafe_get m.c (my * m.cw + mx)) else 0

(* ---- painting ---- *)

let blend dst src a =
  if a >= 255 then src
  else if a <= 0 then dst
  else begin
    let ia = 255 - a in
    let r = (((src lsr 16) land 255) * a + ((dst lsr 16) land 255) * ia + 127) / 255
    and g = (((src lsr 8) land 255) * a + ((dst lsr 8) land 255) * ia + 127) / 255
    and b = ((src land 255) * a + (dst land 255) * ia + 127) / 255 in
    (r lsl 16) lor (g lsl 8) lor b
  end

(* a colour through a coverage, at an opacity (0..255) *)
let paint (cv : canvas) (c : cov) colour alpha =
  let px = cv.px in
  for y = 0 to c.ch - 1 do
    let row = (c.y + y) * cv.w + c.x and o = y * c.cw in
    for x = 0 to c.cw - 1 do
      let v = Char.code (Bytes.unsafe_get c.c (o + x)) in
      if v > 0 then begin
        let a = if alpha >= 255 then v else (v * alpha + 127) / 255 in
        let i = row + x in
        Array.unsafe_set px i (blend (Array.unsafe_get px i) colour a)
      end
    done
  done

(* each pixel's colour from a function of its position (shadings, images) *)
let paint_with (cv : canvas) (c : cov) alpha (colour_at : int -> int -> int) =
  let px = cv.px in
  for y = 0 to c.ch - 1 do
    let row = (c.y + y) * cv.w + c.x and o = y * c.cw in
    for x = 0 to c.cw - 1 do
      let v = Char.code (Bytes.unsafe_get c.c (o + x)) in
      if v > 0 then begin
        let col = colour_at (c.x + x) (c.y + y) in
        if col >= 0 then begin
          let a = if alpha >= 255 then v else (v * alpha + 127) / 255 in
          let i = row + x in
          Array.unsafe_set px i (blend (Array.unsafe_get px i) col a)
        end
      end
    done
  done

(* a coverage made elsewhere (a glyph's, cached), moved by (dx, dy), in a
   clip *)
let paint_moved (cv : canvas) (c : cov) dx dy (clip : clip) colour alpha =
  let x0 = max clip.bx0 (c.x + dx) and x1 = min clip.bx1 (c.x + dx + c.cw) in
  let y0 = max clip.by0 (c.y + dy) and y1 = min clip.by1 (c.y + dy + c.ch) in
  let px = cv.px in
  for y = y0 to y1 - 1 do
    let row = y * cv.w and o = (y - c.y - dy) * c.cw - c.x - dx in
    for x = x0 to x1 - 1 do
      let v = Char.code (Bytes.unsafe_get c.c (o + x)) in
      if v > 0 then begin
        let v = match clip.mask with None -> v | Some _ -> (v * clip_at clip x y + 127) / 255 in
        let a = if alpha >= 255 then v else (v * alpha + 127) / 255 in
        if a > 0 then Array.unsafe_set px (row + x) (blend (Array.unsafe_get px (row + x)) colour a)
      end
    done
  done

(* the clip's own coverage over its box (what a shading paints with sh) *)
let clip_cov (clip : clip) =
  let w = clip.bx1 - clip.bx0 and h = clip.by1 - clip.by0 in
  if w <= 0 || h <= 0 then empty_cov
  else begin
    let c = Bytes.make (w * h) '\255' in
    (match clip.mask with
     | None -> ()
     | Some _ -> for y = 0 to h - 1 do for x = 0 to w - 1 do
           Bytes.unsafe_set c (y * w + x) (Char.unsafe_chr (clip_at clip (clip.bx0 + x) (clip.by0 + y))) done done);
    { x = clip.bx0; y = clip.by0; cw = w; ch = h; c }
  end

(* an RGB colour and an alpha (0..255) a pixel, through a coverage *)
let paint_rgba (cv : canvas) (c : cov) alpha (at : int -> int -> int) (alpha_at : int -> int -> int) =
  let px = cv.px in
  for y = 0 to c.ch - 1 do
    let row = (c.y + y) * cv.w + c.x and o = y * c.cw in
    for x = 0 to c.cw - 1 do
      let v = Char.code (Bytes.unsafe_get c.c (o + x)) in
      if v > 0 then begin
        let pa = alpha_at (c.x + x) (c.y + y) in
        if pa > 0 then begin
          let col = at (c.x + x) (c.y + y) in
          let a = v * pa / 255 in
          let a = if alpha >= 255 then a else (a * alpha + 127) / 255 in
          let i = row + x in
          Array.unsafe_set px i (blend (Array.unsafe_get px i) col a)
        end
      end
    done
  done
