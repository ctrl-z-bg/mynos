(* The Labyrinth, MyNOS's screensaver (mynos-o31g): its picture, a frame at
   a time. Screensaver shows it.

   A round labyrinth is built around the logo's minotaur, wall after wall,
   then carved (a depth-first walk, so that one way leads from each place to
   each other). Ariadne's thread comes in from the edge, tries the corridors,
   winds back from the dead ends, and reaches him; his eyes light up. The
   walls crumble, and another labyrinth begins.

   Drawn with Gfx's masks: soft discs stamped along the lines, in C. What
   stays is drawn in [base]; what moves (the lights, the dust) over a copy of
   it on the window, and taken away from there by copying it again. *)

let back = 0x04070B
let wall_in = 0x2F6FA6 and wall_out = 0x17324C
let orange = 0xF29B38
let ember = 0x2C1C0C                             (* where the thread has been *)

(* ---- soft discs ---- *)

(* a disc of radius r, its edge a pixel wide; soft: a light, brightest in the
   middle *)
let disc ?(soft = false) r =
  let n = 2 * (int_of_float (ceil r) + 1) + 1 in
  let c = float (n / 2) in
  let grey = String.init (n * n) (fun i ->
      let x = float (i mod n) -. c and y = float (i / n) -. c in
      let d = sqrt (x *. x +. y *. y) in
      let ink = if soft then (let t = Float.max 0. (1. -. d /. r) in t *. t)
        else Float.max 0. (Float.min 1. (r +. 0.5 -. d)) in
      Char.chr (255 - int_of_float (255. *. ink))) in
  { Gfx.mask_width = n; mask_height = n; grey }

(* ---- the labyrinth: rings of cells around the chamber ---- *)

type t = {
  base : Gfx.t;
  w : int; h : int;
  cx : float; cy : float;
  scale : float;
  r0 : float;                       (* the chamber *)
  step : float;                     (* a ring's width *)
  cells : int array;                (* how many in each ring, from the inside *)
  inward : bool array array;        (* open towards the centre *)
  right : bool array array;         (* open towards the next cell of the ring *)
  mutable dirty : (int * int * int * int) list;     (* of base, to copy and show *)
  mutable sprites : (int * int * int * int) list;   (* on the window, to take away *)
}

let pi = Float.pi

(* the cells' places: ring k, its n-th *)
let radius l k = l.r0 +. l.step *. float k            (* its inner wall *)
let middle l k = radius l k +. l.step /. 2.
let angle l k n = 2. *. pi *. float n /. float l.cells.(k)
let centre l (k, n) = 2. *. pi *. (float n +. 0.5) /. float l.cells.(k)

let touch l x y r =
  l.dirty <- (int_of_float (x -. r) - 2, int_of_float (y -. r) - 2,
              2 * int_of_float r + 5, 2 * int_of_float r + 5) :: l.dirty

let stamp ?opacity g (m : Gfx.mask) x y colour =
  Gfx.draw_mask ?opacity g (int_of_float (Float.round x) - m.mask_width / 2)
    (int_of_float (Float.round y) - m.mask_height / 2) m colour

let at l r a = (l.cx +. r *. cos a, l.cy +. r *. sin a)

(* an arc, or a spoke, stamped a pixel at a time *)
let arc l m colour r a0 a1 =
  let n = max 1 (int_of_float (r *. Float.abs (a1 -. a0))) in
  for i = 0 to n do
    let x, y = at l r (a0 +. (a1 -. a0) *. float i /. float n) in
    stamp l.base m x y colour
  done;
  let x, y = at l r ((a0 +. a1) /. 2.) in
  touch l x y (r *. Float.abs (a1 -. a0) /. 2. +. 4.)
let spoke l m colour a r0 r1 =
  let n = max 1 (int_of_float (Float.abs (r1 -. r0))) in
  for i = 0 to n do
    let x, y = at l (r0 +. (r1 -. r0) *. float i /. float n) a in
    stamp l.base m x y colour
  done;
  let x, y = at l ((r0 +. r1) /. 2.) a in
  touch l x y (Float.abs (r1 -. r0) /. 2. +. 4.)

(* ---- the walls ---- *)

type wall = Arc of int * int        (* a cell's, towards the centre; ring = the rings' number: the edge *)
          | Spoke of int * int      (* between a cell and the next of its ring *)

let rings l = Array.length l.cells

let wall_colour l k = Gfx.mix wall_in wall_out (float k /. float (rings l))

let draw_wall ?colour ?(inset = 0.) l m w =
  match w with
  | Arc (k, n) ->
    let of_ring = min k (rings l - 1) in
    let r = radius l k in
    let c = Option.value colour ~default:(wall_colour l k) in
    arc l m c r (angle l of_ring n +. inset /. r) (angle l of_ring (n + 1) -. inset /. r)
  | Spoke (k, n) ->
    let c = Option.value colour ~default:(wall_colour l k) in
    spoke l m c (angle l k (n + 1)) (radius l k +. inset) (radius l (k + 1) -. inset)

(* the cells beside one, and the wall between *)
let neighbours l (k, n) =
  let c = l.cells.(k) in
  let next = (n + 1) mod c and before = (n + c - 1) mod c in
  [ ((k, next), Spoke (k, n)); ((k, before), Spoke (k, before)) ]
  @ (if k > 0 then [ ((k - 1, n * l.cells.(k - 1) / c), Arc (k, n)) ] else [])
  @ (if k + 1 < rings l then
       let ratio = l.cells.(k + 1) / c in
       List.init ratio (fun i -> ((k + 1, n * ratio + i), Arc (k + 1, n * ratio + i)))
     else [])

let is_open l = function
  | Arc (k, n) -> k < rings l && l.inward.(k).(n)
  | Spoke (k, n) -> l.right.(k).(n)
let set_open l = function
  | Arc (k, n) -> l.inward.(k).(n) <- true
  | Spoke (k, n) -> l.right.(k).(n) <- true

let shuffle l =
  List.map (fun x -> (Random.bits (), x)) l |> List.sort (fun (a, _) (b, _) -> compare a b) |> List.map snd

(* ---- its story: each phase gives the next frame's work ---- *)

type picture = {
  l : t;
  wall : Gfx.mask; erase : Gfx.mask;
  thread : Gfx.mask; unthread : Gfx.mask; trace : Gfx.mask;
  glow : Gfx.mask; spark : Gfx.mask; eye : Gfx.mask; pupil : Gfx.mask;
  head : Gfx.mask;                  (* the minotaur, cut to the chamber *)
  head_at : int * int;
  eyes : (float * float) list;
}

(* what is drawn over base in this frame: a light *)
let light p g x y m ?opacity colour =
  stamp ?opacity g m x y colour;
  let r = m.Gfx.mask_width / 2 + 1 in
  p.l.sprites <- (int_of_float x - r, int_of_float y - r, 2 * r + 2, 2 * r + 2) :: p.l.sprites

(* the logo's head (gui/mynos-logo-2x.pgm), at the chamber's size, fading at
   its edge. In integers (256ths of the logo's pixels), and nothing more
   where there is no ink: in floats it took a second on a large screen *)
let head_mask (logo : Gfx.mask) r =
  let s = int_of_float (92. *. 256. /. r) in      (* the logo's pixels in one of ours *)
  let half = int_of_float r in
  let n = 2 * half in
  let lw = logo.mask_width and lh = logo.mask_height in
  let grey = Bytes.make (n * n) '\255' in
  for y = 0 to n - 1 do
    let v = 88 * 256 + (y - half) * s in
    let j = v asr 8 and fv = v land 255 in
    if j >= 0 && j < lh - 1 then
      for x = 0 to n - 1 do
        let u = 138 * 256 + (x - half) * s in
        let i = u asr 8 and fu = u land 255 in
        if i >= 0 && i < lw - 1 then begin
          let k = j * lw + i in
          let a = Char.code logo.grey.[k] and b = Char.code logo.grey.[k + 1]
          and c = Char.code logo.grey.[k + lw] and d = Char.code logo.grey.[k + lw + 1] in
          if a + b + c + d < 4 * 255 then begin
            let g = ((a * (256 - fu) + b * fu) * (256 - fv) + (c * (256 - fu) + d * fu) * fv) asr 16 in
            let far = hypot (float (x - half)) (float (y - half)) /. r in
            let fade = Float.max 0. (Float.min 1. ((0.94 -. far) /. 0.16)) in
            Bytes.set grey (y * n + x) (Char.chr (255 - int_of_float (fade *. float (255 - g))))
          end
        end
      done
  done;
  { Gfx.mask_width = n; mask_height = n; grey = Bytes.unsafe_to_string grey }

let chamber w h = 92. *. float (min w h) /. 768.

let make head w h =
  let side = float (min w h) in
  let scale = side /. 768. in
  let r0 = chamber w h in
  let outer = side /. 2. -. 14. *. scale in
  let count = int_of_float ((outer -. r0) /. (22. *. scale)) in
  let step = (outer -. r0) /. float count in
  let cells = Array.make count 12 in
  for k = 1 to count - 1 do
    (* twice as many as in the ring inside when they would be long *)
    let long = 2. *. pi *. (r0 +. step *. (float k +. 0.5)) /. float cells.(k - 1) in
    cells.(k) <- if long > 2.7 *. step then 2 * cells.(k - 1) else cells.(k - 1)
  done;
  (* not always the same pixels lit, over the years: a little aside *)
  let aside room = (Random.float 2. -. 1.) *. Float.max 0. room in
  let cx = float w /. 2. +. aside ((float w -. side) /. 2.5) and cy = float h /. 2. +. aside (6. *. scale) in
  let base = Gfx.create w h in
  Gfx.fill base 0 0 w h back;
  let l = { base; w; h; cx; cy; scale; r0; step; cells;
            inward = Array.map (fun n -> Array.make n false) cells;
            right = Array.map (fun n -> Array.make n false) cells;
            dirty = [ (0, 0, w, h) ]; sprites = [] } in
  let place (x, y) = (cx +. (x -. 138.) *. r0 /. 92., cy +. (y -. 88.) *. r0 /. 92.) in
  { l; wall = disc (1.1 *. scale); erase = disc (2.6 *. scale);
    thread = disc (2.1 *. scale); unthread = disc (4.2 *. scale); trace = disc (1.2 *. scale);
    glow = disc ~soft:true (15. *. scale); spark = disc (1.4 *. scale);
    eye = disc ~soft:true (13. *. scale); pupil = disc (2.2 *. scale);
    head; head_at = (int_of_float (cx -. r0), int_of_float (cy -. r0));
    eyes = [ place (110., 70.); place (142., 63.) ] }

(* the minotaur, as bright as [t] (0. to 1.), [warm] towards orange *)
let draw_head p t warm =
  let l = p.l in
  let x, y = p.head_at in
  let colour = Gfx.mix back (Gfx.mix 0x9FB9CC orange warm) t in
  (* drawn again whole: its soft edge would thicken *)
  Gfx.fill l.base (x + p.head.mask_width / 8) (y + p.head.mask_height / 8)
    (p.head.mask_width * 3 / 4) (p.head.mask_height * 3 / 4) back;
  Gfx.draw_mask l.base x y p.head colour;
  l.dirty <- (x, y, p.head.mask_width, p.head.mask_height) :: l.dirty

(* the walls, all of them, from the chamber outwards *)
let build p () =
  let l = p.l in
  let n = rings l in
  let all = List.concat (List.init (n + 1) (fun k ->
      let count = l.cells.(min k (n - 1)) in
      List.init count (fun i -> Arc (k, i))
      @ if k < n then List.init count (fun i -> Spoke (k, i)) else [])) in
  let per_frame = max 1 (List.length all / 55) in
  let rec go i rest () = match rest with
    | [] -> Seq.Nil
    | _ ->
      let rec take n l = if n = 0 then l else match l with
          | [] -> [] | x :: r -> draw_wall p.l p.wall x; take (n - 1) r in
      let rest = take per_frame rest in
      if i mod 3 = 0 then draw_head p (Float.min 0.55 (float i /. 100.)) 0.;
      Seq.Cons ((fun _ -> ()), go (i + 1) rest) in
  go 0 all ()

(* carved: from a cell to one not seen yet, back when there is none *)
let carve p () =
  let l = p.l in
  let seen = Array.map (fun n -> Array.make n false) l.cells in
  let total = Array.fold_left ( + ) 0 l.cells in
  let start = let k = Random.int (rings l) in (k, Random.int l.cells.(k)) in
  seen.(fst start).(snd start) <- true;
  let stack = ref [ start ] and here = ref start in
  let one () = match !stack with
    | [] -> ()
    | (c :: rest) as whole ->
      here := c;
      match List.filter (fun ((k, n), _) -> not seen.(k).(n)) (neighbours l c) with
      | [] -> stack := rest
      | some ->
        let (k, n) as next, w = List.nth some (Random.int (List.length some)) in
        seen.(k).(n) <- true;
        set_open l w;
        draw_wall ~colour:back ~inset:(3.2 *. l.scale) l p.erase w;
        here := next;
        stack := next :: whole in
  let per_frame = max 2 (2 * total / 260) in
  let rec go () =
    if !stack = [] then Seq.Nil
    else begin
      for _ = 1 to per_frame do one () done;
      let x, y = at l (middle l (fst !here)) (centre l !here) in
      Seq.Cons ((fun g ->
          light p g x y p.glow 0x8CC6F0;
          light p g x y p.spark 0xFFFFFF), go)
    end in
  go ()

(* the way from a cell to one beside it, a point a pixel: along its ring to
   the other's angle, then across *)
let way l a b =
  let turn r a0 a1 =
    let d = Float.rem (a1 -. a0 +. 5. *. pi) (2. *. pi) -. pi in
    let n = max 1 (int_of_float (r *. Float.abs d)) in
    List.init n (fun i -> at l r (a0 +. d *. float (i + 1) /. float n)) in
  let cross th r0 r1 =
    let n = max 1 (int_of_float (Float.abs (r1 -. r0))) in
    List.init n (fun i -> at l (r0 +. (r1 -. r0) *. float (i + 1) /. float n) th) in
  let ra = middle l (fst a) and rb = middle l (fst b) in
  if fst a = fst b then turn ra (centre l a) (centre l b)
  else if fst a < fst b then turn ra (centre l a) (centre l b) @ cross (centre l b) ra rb
  else cross (centre l a) ra rb @ turn rb (centre l a) (centre l b)

(* the thread: in through the edge, to the chamber's door *)
let follow p line () =
  let l = p.l in
  let last = rings l - 1 in
  let entry = (last, Random.int l.cells.(last)) and door = (0, Random.int l.cells.(0)) in
  draw_wall ~colour:back ~inset:(3.2 *. l.scale) l p.erase (Arc (rings l, snd entry));
  (* from each cell, the next one towards the door *)
  let towards = Hashtbl.create 997 in
  let rec spread = function
    | [] -> ()
    | cells ->
      spread (List.concat_map (fun c ->
          List.filter_map (fun (d, w) ->
              if is_open l w && not (Hashtbl.mem towards d) then (Hashtbl.replace towards d c; Some d)
              else None) (neighbours l c)) cells) in
  Hashtbl.replace towards door door;
  spread [ door ];
  let draw (x, y) = stamp l.base p.thread x y orange; touch l x y (3. *. l.scale) in
  let pace = max 3 (int_of_float (7. *. l.scale)) in
  let frame = ref 0 in
  let head g = match !line with
    | [] -> ()
    | (x, y) :: _ ->
      incr frame;
      light p g x y p.glow ~opacity:(170 + int_of_float (60. *. sin (float !frame /. 4.))) orange;
      light p g x y p.spark 0xFFF1DC in
  (* points laid down, [pace] a frame; then k *)
  let rec lay points k () = match points with
    | [] -> k ()
    | _ ->
      let rec go n = function
        | q :: r when n > 0 -> line := q :: !line; draw q; go (n - 1) r
        | r -> r in
      let rest = go pace points in
      Seq.Cons (head, lay rest k) in
  (* the last n points taken back, faster *)
  let rec wind n k () =
    if n <= 0 then k ()
    else begin
      let gone = ref [] in
      let rec go i = match !line with
        | q :: r when i > 0 -> gone := q :: !gone; line := r; go (i - 1)
        | _ -> () in
      go (min n (2 * pace));
      List.iter (fun (x, y) -> stamp l.base p.unthread x y back; touch l x y (5. *. l.scale)) !gone;
      List.iter (fun (x, y) -> stamp l.base p.trace x y ember) !gone;
      (* what is left near there was rubbed too *)
      List.iteri (fun i q -> if i < 12 then draw q) !line;
      Seq.Cons (head, wind (n - 2 * pace) k)
    end in
  (* a wrong turn: on until a dead end, not for long *)
  let rec stray n from c acc =
    let ahead = List.filter (fun (d, w) -> is_open l w && d <> from) (neighbours l c) in
    if n = 0 || ahead = [] then acc
    else
      let d, _ = List.nth ahead (Random.int (List.length ahead)) in
      stray (n - 1) c d (acc @ way l c d) in
  let rec walk from c () =
    if c = door then begin
      let th = centre l door in
      draw_wall ~colour:back ~inset:(3.2 *. l.scale) l p.erase (Arc (0, snd door));
      let a = middle l 0 and b = l.r0 *. 0.97 in
      let n = int_of_float (a -. b) in
      lay (List.init n (fun i -> at l (a -. float (i + 1)) th)) (fun () -> Seq.Nil) ()
    end else begin
      let next = Hashtbl.find towards c in
      let wrong = List.filter (fun (d, w) -> is_open l w && d <> from && d <> next) (neighbours l c) in
      let on = lay (way l c next) (walk c next) in
      match wrong with
      | (d, _) :: _ when Random.int 100 < 34 ->
        let points = way l c d @ stray (2 + Random.int 7) c d [] in
        lay points (wind (List.length points) on) ()
      | _ -> on ()
    end in
  let th = centre l entry in
  let from = radius l (last + 1) +. 13. *. l.scale and into = middle l last in
  lay (List.init (int_of_float (from -. into)) (fun i -> at l (from -. float i) th)) (walk (-1, -1) entry) ()

(* he sees it: his eyes, and a light that runs back along the thread *)
let wake p line () =
  let points = Array.of_list !line in             (* the last laid first *)
  let n = Array.length points in
  let frames = 110 in
  let rec go i () =
    if i > frames then Seq.Nil
    else begin
      let t = Float.min 1. (float i /. 22.) in
      if i <= 24 && i mod 2 = 0 then draw_head p (0.55 +. 0.45 *. t) (0.35 *. t);
      Seq.Cons ((fun g ->
          let breath = 0.8 +. 0.2 *. sin (float i /. 7.) in
          List.iter (fun (x, y) ->
              light p g x y p.eye ~opacity:(int_of_float (255. *. t *. breath)) orange;
              light p g x y p.pupil ~opacity:(int_of_float (255. *. t)) 0xFFE9C8) p.eyes;
          let front = n * i / (frames - 20) in
          for j = 0 to 13 do
            let q = front - j * 5 in
            if q >= 0 && q < n then
              let x, y = points.(q) in
              light p g x y p.glow ~opacity:(150 - 10 * j) 0xFFC978
          done), go (i + 1))
    end in
  go 0 ()

(* all falls: pieces of the walls and of the thread, each a bit of dust *)
let crumble p line () =
  let l = p.l in
  let n = rings l in
  let pieces = List.concat (List.init (n + 1) (fun k ->
      let of_ring = min k (n - 1) in
      List.concat (List.init l.cells.(of_ring) (fun i ->
          (if is_open l (Arc (k, i)) then [] else begin
              let r = radius l k and a0 = angle l of_ring i and a1 = angle l of_ring (i + 1) in
              let m = max 1 (int_of_float (r *. (a1 -. a0) /. (9. *. l.scale))) in
              List.init m (fun j -> (at l r (a0 +. (a1 -. a0) *. (float j +. 0.5) /. float m), wall_colour l k))
            end)
          @ (if k = n || is_open l (Spoke (k, i)) then [] else
               let a = angle l k (i + 1) in
               List.init 3 (fun j ->
                   (at l (radius l k +. l.step *. (float j +. 0.5) /. 3.) a, wall_colour l k))))))) in
  let thread = List.filteri (fun i _ -> i mod 7 = 0) !line |> List.map (fun q -> (q, orange)) in
  (* from the middle outwards, unevenly *)
  let far ((x, y), _) = hypot (x -. l.cx) (y -. l.cy) +. Random.float (150. *. l.scale) in
  let all = List.map (fun q -> (far q, q)) (pieces @ thread)
            |> List.sort (fun (a, _) (b, _) -> compare a b) |> List.map snd in
  let rub = disc (6.5 *. l.scale) in
  let per_frame = max 1 (List.length all / 85) in
  let rec go i rest dust () =
    if rest = [] && dust = [] then begin
      Gfx.fill l.base 0 0 l.w l.h back;
      l.dirty <- [ (0, 0, l.w, l.h) ];
      Seq.Nil
    end else begin
      let rec take k acc rest = if k = 0 then (acc, rest) else match rest with
          | [] -> (acc, [])
          | ((x, y), c) :: r ->
            stamp l.base rub x y back; touch l x y (7.5 *. l.scale);
            (* (two in three leave dust: enough to see) *)
            take (k - 1) (if k mod 3 = 0 then acc else
                            (x, y, Random.float 1.6 -. 0.8, Random.float 1.2 -. 1.4, c, 0) :: acc) r in
      let fresh, rest = take per_frame [] rest in
      let dust = List.filter_map (fun (x, y, u, v, c, age) ->
          if age > 26 || y > float l.h then None
          else Some (x +. u *. l.scale, y +. v *. l.scale, u, v +. 0.42, c, age + 1)) (fresh @ dust) in
      if i mod 3 = 0 && i < 80 then draw_head p (Float.max 0. (1. -. float i /. 70.)) 0.35;
      Seq.Cons ((fun g ->
          let fade = Float.max 0. (1. -. float i /. 60.) in
          if fade > 0. then List.iter (fun (x, y) ->
              light p g x y p.eye ~opacity:(int_of_float (235. *. fade)) orange) p.eyes;
          List.iter (fun (x, y, _, _, c, age) ->
              light p g x y p.spark ~opacity:(255 - 9 * age) (Gfx.mix c 0xFFFFFF 0.25)) dust),
                go (i + 1) rest dust)
    end in
  go 0 all [] ()

(* n frames with nothing new *)
let rest n = Seq.init n (fun _ _ -> ())

(* the whole story of one labyrinth: a frame's work each time it is asked
   for, and what to draw over it *)
let story p =
  let line = ref [] in                            (* the thread, its end first *)
  Seq.concat (List.to_seq
                [ build p; rest 10; carve p; rest 25; follow p line; wake p line; crumble p line; rest 20 ])

(* ---- frames ---- *)

type show = { head : Gfx.mask; width : int; height : int;
              mutable now : picture; mutable frames : (Gfx.t -> unit) Seq.t }

let start logo width height =
  let head = head_mask logo (chamber width height) in
  let now = make head width height in
  { head; width; height; now; frames = story now }

(* the next frame on g (the window's pixels): the rectangles that changed *)
let rec frame s g =
  match s.frames () with
  | Seq.Nil ->
    s.now <- make s.head s.width s.height;
    s.frames <- story s.now;
    frame s g
  | Seq.Cons (over, more) ->
    s.frames <- more;
    let l = s.now.l in
    let clip (x, y, w, h) =
      let x0 = max 0 x and y0 = max 0 y in
      (x0, y0, min l.w (x + w) - x0, min l.h (y + h) - y0) in
    let on_screen rects = List.filter (fun (_, _, w, h) -> w > 0 && h > 0) (List.map clip rects) in
    (* many (the dust): the whole picture at once, faster than each *)
    let many = List.compare_length_with l.sprites 120 > 0 in
    let seen = if many then [ (0, 0, l.w, l.h) ] else on_screen (l.dirty @ l.sprites) in
    List.iter (fun (x, y, w, h) -> Gfx.blit l.base x y g x y w h) seen;
    l.dirty <- []; l.sprites <- [];
    over g;
    if many then seen else seen @ on_screen l.sprites
