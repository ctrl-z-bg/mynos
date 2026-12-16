(* Paths (ISO 32000-1, 8.5): built in user space, flattened (Bézier curves
   into lines, finer than a quarter of a device pixel), and stroked (8.5.3:
   the line's width, joins, caps, miter limit, dashes) into polygons that
   the rasterizer fills with the nonzero rule: every piece (a segment's
   rectangle, a join, a cap) turns the same way, so that where they overlap
   their windings add instead of cancelling. *)

type matrix = { a : float; b : float; c : float; d : float; e : float; f : float }

let identity = { a = 1.; b = 0.; c = 0.; d = 1.; e = 0.; f = 0. }

(* m1 then m2 (PDF's row vectors: [x y 1] m1 m2) *)
let mul m1 m2 =
  { a = m1.a *. m2.a +. m1.b *. m2.c; b = m1.a *. m2.b +. m1.b *. m2.d;
    c = m1.c *. m2.a +. m1.d *. m2.c; d = m1.c *. m2.b +. m1.d *. m2.d;
    e = m1.e *. m2.a +. m1.f *. m2.c +. m2.e; f = m1.e *. m2.b +. m1.f *. m2.d +. m2.f }

let apply m x y = (m.a *. x +. m.c *. y +. m.e, m.b *. x +. m.d *. y +. m.f)

let invert m =
  let det = m.a *. m.d -. m.b *. m.c in
  if Float.abs det < 1e-12 then None
  else
    let a = m.d /. det and b = -. m.b /. det and c = -. m.c /. det and d = m.a /. det in
    Some { a; b; c; d; e = -. (m.e *. a +. m.f *. c); f = -. (m.e *. b +. m.f *. d) }

(* how much the matrix scales lengths (the geometric mean of its axes) *)
let scale m = sqrt (Float.abs (m.a *. m.d -. m.b *. m.c))

type seg =
  | Move of float * float
  | Line of float * float
  | Curve of float * float * float * float * float * float
  | Close

(* a path being built: its segments, last first *)
type t = { mutable segs : seg list; mutable cx : float; mutable cy : float; mutable sx : float; mutable sy : float }

let create () = { segs = []; cx = 0.; cy = 0.; sx = 0.; sy = 0. }
let is_empty p = p.segs = []
let reset p = p.segs <- []

let move p x y = p.segs <- Move (x, y) :: p.segs; p.cx <- x; p.cy <- y; p.sx <- x; p.sy <- y
let line p x y =
  if p.segs = [] then move p x y
  else (p.segs <- Line (x, y) :: p.segs; p.cx <- x; p.cy <- y)
let curve p x1 y1 x2 y2 x3 y3 =
  if p.segs = [] then move p x1 y1;
  p.segs <- Curve (x1, y1, x2, y2, x3, y3) :: p.segs; p.cx <- x3; p.cy <- y3
let close p = if p.segs <> [] then (p.segs <- Close :: p.segs; p.cx <- p.sx; p.cy <- p.sy)
(* another path's segments, moved *)
let append p (q : t) dx dy =
  List.iter (fun s ->
      match s with
      | Move (x, y) -> move p (x +. dx) (y +. dy)
      | Line (x, y) -> line p (x +. dx) (y +. dy)
      | Curve (a, b, c, d, e, f) -> curve p (a +. dx) (b +. dy) (c +. dx) (d +. dy) (e +. dx) (f +. dy)
      | Close -> close p) (List.rev q.segs)

let rect p x y w h = move p x y; line p (x +. w) y; line p (x +. w) (y +. h); line p x (y +. h); close p

(* ---- flattening ---- *)

(* a polyline: points (x, y, x, y ...), closed or not *)
type poly = { pts : float array; closed : bool }

let flatten_curve buf tol x0 y0 x1 y1 x2 y2 x3 y3 =
  (* the number of lines from the control polygon's deviation *)
  let dd = Float.max (Float.abs (x0 -. 2. *. x1 +. x2) +. Float.abs (y0 -. 2. *. y1 +. y2))
      (Float.abs (x1 -. 2. *. x2 +. x3) +. Float.abs (y1 -. 2. *. y2 +. y3)) in
  let n = if dd <= 0. then 1 else min 200 (max 1 (int_of_float (Float.ceil (sqrt (dd *. 0.75 /. tol))))) in
  for i = 1 to n do
    let t = float i /. float n in
    let mt = 1. -. t in
    let a = mt *. mt *. mt and b = 3. *. mt *. mt *. t and c = 3. *. mt *. t *. t and d = t *. t *. t in
    buf := (d *. y3 +. c *. y2 +. b *. y1 +. a *. y0) :: (d *. x3 +. c *. x2 +. b *. x1 +. a *. x0) :: !buf
  done

(* the path's subpaths as polylines, through a matrix, flattened to [tol] *)
let flatten ?(m = identity) ~tol (p : t) =
  let polys = ref [] in
  let cur = ref [] and closed = ref false in
  let cx = ref 0. and cy = ref 0. in
  let finish () =
    (match !cur with
     | [] -> ()
     | l -> polys := { pts = Array.of_list (List.rev l); closed = !closed } :: !polys);
    cur := []; closed := false in
  List.iter (fun s ->
      match s with
      | Move (x, y) ->
        finish ();
        let x, y = apply m x y in
        cur := [ y; x ]; cx := x; cy := y
      | Line (x, y) ->
        let x, y = apply m x y in
        cur := y :: x :: !cur; cx := x; cy := y
      | Curve (x1, y1, x2, y2, x3, y3) ->
        let x1, y1 = apply m x1 y1 and x2, y2 = apply m x2 y2 and x3, y3 = apply m x3 y3 in
        flatten_curve cur tol !cx !cy x1 y1 x2 y2 x3 y3; cx := x3; cy := y3
      | Close ->
        (* the next segment starts where this subpath did *)
        closed := true;
        let start = match List.rev !cur with x :: y :: _ -> Some (x, y) | _ -> None in
        finish ();
        (match start with Some (x, y) -> cur := [ y; x ]; cx := x; cy := y | None -> ())) (List.rev p.segs);
  finish ();
  (* a lone point left by a close is no subpath *)
  List.rev (List.filter (fun q -> not (Array.length q.pts = 2 && not q.closed && false)) !polys)

(* ---- stroking ---- *)

type style = {
  width : float;
  cap : int;          (* 0 butt, 1 round, 2 square *)
  join : int;         (* 0 miter, 1 round, 2 bevel *)
  miter : float;
  dash : float array;
  phase : float;
}

let signed_area (p : float array) =
  let n = Array.length p / 2 in
  let s = ref 0. in
  for i = 0 to n - 1 do
    let j = (i + 1) mod n in
    s := !s +. p.(2 * i) *. p.(2 * j + 1) -. p.(2 * j) *. p.(2 * i + 1)
  done;
  !s

(* every piece turning the same way *)
let oriented p = if signed_area p > 0. then begin
    let n = Array.length p / 2 in
    Array.init (2 * n) (fun k -> let i = n - 1 - k / 2 in p.(2 * i + k mod 2))
  end else p

let circle ~steps cx cy r =
  Array.init (2 * steps) (fun k ->
      let a = 2. *. Float.pi *. float (k / 2) /. float steps in
      if k mod 2 = 0 then cx +. r *. cos a else cy +. r *. sin a)

(* the dashes' pieces of a polyline: open polylines *)
let dashed style (q : poly) =
  let total = Array.fold_left ( +. ) 0. style.dash in
  if Array.length style.dash = 0 || total <= 0. then [ q ]
  else begin
    let pts = if q.closed then Array.append q.pts [| q.pts.(0); q.pts.(1) |] else q.pts in
    let n = Array.length pts / 2 in
    let nd = Array.length style.dash in
    (* where the phase puts us in the pattern *)
    let i = ref 0 and left = ref 0. and on = ref true in
    let ph = Float.rem style.phase (if nd mod 2 = 1 then 2. *. total else total) in
    let ph = ref (if ph < 0. then ph +. total else ph) in
    let k = ref 0 in
    while !ph > 0. && !k < 10000 do
      let d = style.dash.(!i mod nd) in
      if !ph >= d then (ph := !ph -. d; incr i; on := not !on) else (left := d -. !ph; ph := 0.);
      incr k
    done;
    if !left = 0. then left := style.dash.(!i mod nd);
    let out = ref [] and cur = ref [] in
    if !on then cur := [ pts.(1); pts.(0) ];
    for s = 0 to n - 2 do
      let x0 = pts.(2 * s) and y0 = pts.(2 * s + 1) and x1 = pts.(2 * s + 2) and y1 = pts.(2 * s + 3) in
      let len = sqrt ((x1 -. x0) ** 2. +. (y1 -. y0) ** 2.) in
      let pos = ref 0. in
      let guard = ref 0 in
      while len -. !pos > !left && !guard < 100000 do
        incr guard;
        pos := !pos +. !left;
        let t = !pos /. len in
        let x = x0 +. (x1 -. x0) *. t and y = y0 +. (y1 -. y0) *. t in
        if !on then begin
          cur := y :: x :: !cur;
          out := { pts = Array.of_list (List.rev !cur); closed = false } :: !out;
          cur := []
        end else cur := [ y; x ];
        on := not !on;
        incr i;
        left := style.dash.(!i mod nd);
        if !left <= 0. then left := 1e-9
      done;
      left := !left -. (len -. !pos);
      if !on then cur := y1 :: x1 :: !cur
    done;
    (match !cur with
     | _ :: _ :: _ :: _ :: _ -> out := { pts = Array.of_list (List.rev !cur); closed = false } :: !out
     | _ -> ());
    List.rev !out
  end

(* a polyline's outline as polygons; [steps] for round joins and caps *)
let stroke_poly style ~steps (q : poly) acc =
  let hw = style.width /. 2. in
  (* the points without repeats *)
  let raw = q.pts in
  let n0 = Array.length raw / 2 in
  let xs = ref [] in
  for i = 0 to n0 - 1 do
    let x = raw.(2 * i) and y = raw.(2 * i + 1) in
    match !xs with
    | (px, py) :: _ when Float.abs (px -. x) < 1e-9 && Float.abs (py -. y) < 1e-9 -> ()
    | _ -> xs := (x, y) :: !xs
  done;
  let pts = Array.of_list (List.rev !xs) in
  let pts = if q.closed && Array.length pts > 1 && pts.(0) = pts.(Array.length pts - 1) then Array.sub pts 0 (Array.length pts - 1) else pts in
  let n = Array.length pts in
  let out = ref acc in
  let add p = out := oriented p :: !out in
  if n = 1 then begin
    (* a dot: only round and square caps show it *)
    let x, y = pts.(0) in
    if style.cap = 1 then add (circle ~steps x y hw)
    else if style.cap = 2 then add [| x -. hw; y -. hw; x +. hw; y -. hw; x +. hw; y +. hw; x -. hw; y +. hw |]
  end else if n >= 2 then begin
    let segs = if q.closed then n else n - 1 in
    let dir i = let (x0, y0) = pts.(i) and (x1, y1) = pts.((i + 1) mod n) in
      let l = sqrt ((x1 -. x0) ** 2. +. (y1 -. y0) ** 2.) in
      if l = 0. then (1., 0.) else ((x1 -. x0) /. l, (y1 -. y0) /. l) in
    for i = 0 to segs - 1 do
      let (x0, y0) = pts.(i) and (x1, y1) = pts.((i + 1) mod n) in
      let dx, dy = dir i in
      let nx = -. dy *. hw and ny = dx *. hw in
      (* a square cap lengthens the first and the last segment *)
      let x0, y0 = if not q.closed && i = 0 && style.cap = 2 then (x0 -. dx *. hw, y0 -. dy *. hw) else (x0, y0) in
      let x1, y1 = if not q.closed && i = segs - 1 && style.cap = 2 then (x1 +. dx *. hw, y1 +. dy *. hw) else (x1, y1) in
      add [| x0 +. nx; y0 +. ny; x1 +. nx; y1 +. ny; x1 -. nx; y1 -. ny; x0 -. nx; y0 -. ny |]
    done;
    (* the joins *)
    let joins = if q.closed then n else n - 2 in
    for k = 0 to joins - 1 do
      let i = if q.closed then k else k + 1 in
      let (x, y) = pts.(i) in
      let d0x, d0y = dir ((i - 1 + n) mod n) and d1x, d1y = dir i in
      let cross = d0x *. d1y -. d0y *. d1x in
      if Float.abs cross > 1e-9 || d0x *. d1x +. d0y *. d1y < 0. then begin
        if style.join = 1 then add (circle ~steps x y hw)
        else begin
          (* the outer side: the turn's other side *)
          let side = if cross > 0. then -1. else 1. in
          let ax = x +. side *. (-. d0y) *. hw and ay = y +. side *. d0x *. hw in
          let bx = x +. side *. (-. d1y) *. hw and by = y +. side *. d1x *. hw in
          let cosang = d0x *. d1x +. d0y *. d1y in
          (* the miter's length over the width: 1 / sin(half the angle between the segments) *)
          let theta = Float.acos (Float.max (-1.) (Float.min 1. (-. cosang))) in
          let ratio = if theta > 1e-6 then 1. /. sin (theta /. 2.) else infinity in
          if style.join = 0 && ratio <= style.miter then begin
            (* the miter's point: along the bisector of the outer normals *)
            let mx = (ax +. bx) /. 2. -. x and my = (ay +. by) /. 2. -. y in
            let ml = sqrt (mx *. mx +. my *. my) in
            if ml > 1e-9 then begin
              let len = hw *. ratio in
              let px = x +. mx /. ml *. len and py = y +. my /. ml *. len in
              add [| x; y; ax; ay; px; py; bx; by |]
            end else add [| x; y; ax; ay; bx; by |]
          end else add [| x; y; ax; ay; bx; by |]
        end
      end
    done;
    (* round caps *)
    if not q.closed && style.cap = 1 then begin
      let (x0, y0) = pts.(0) and (x1, y1) = pts.(n - 1) in
      add (circle ~steps x0 y0 hw); add (circle ~steps x1 y1 hw)
    end
  end;
  !out

(* a path's stroke as polygons in user space; [m] maps to the device,
   whose resolution decides the curves' flattening *)
let stroke ~m style (p : t) =
  let sc = Float.max 1e-6 (scale m) in
  let tol = 0.25 /. sc in
  let polys = flatten ~tol p in
  let steps = max 8 (min 64 (int_of_float (style.width *. sc))) in
  let polys = List.concat_map (dashed style) polys in
  List.fold_left (fun acc q -> stroke_poly style ~steps q acc) [] polys
