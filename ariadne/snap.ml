(* CSS Scroll Snap (css-scroll-snap-1): where a scroll container's scrolling
   ends. No input or output: the container's port and its snap areas, in
   its scrolled content's coordinates, from ariadne.ml. An axis at a time,
   the other one only to tell whether an area is in view there. *)

type align = Start | End | Center

(* a snap area, its element's border box and its scroll-margin: its edges
   along the axis and across it; stop: scroll-snap-stop: always *)
type area = { id : int; a0 : int; a1 : int; c0 : int; c1 : int; align : align; stop : bool }

(* the snapport along the axis (the scrollport less its scroll-padding):
   the scrollport's size, the padding at its start and its end; the
   furthest offset; and across it, from where to where it is in view *)
type port = { size : int; p0 : int; p1 : int; furthest : int; v0 : int; v1 : int }

type strictness = Mandatory | Proximity

(* what the scroll was meant to do (6.2): end there (scrollTo, a drag), or
   go that way, about that far (the wheel, a key) *)
type intent = To of int | Toward of int

let clamp p x = max 0 (min p.furthest x)
let inner p = max 0 (p.size - p.p0 - p.p1)

(* the offset that aligns an area; one out of reach: as near as it goes (6.1) *)
let offset p a =
  clamp p (match a.align with
      | Start -> a.a0 - p.p0
      | End -> a.a1 - (p.size - p.p1)
      | Center -> (a.a0 + a.a1) / 2 - (p.p0 + inner p / 2))

(* only an area in view across the axis is snapped to (6.1) *)
let in_view p a = a.c1 > p.v0 && a.c0 < p.v1 || (a.c0 = a.c1 && a.c0 >= p.v0 && a.c0 <= p.v1)

(* an area larger than the snapport: any offset at which it covers it is
   valid, if the snap positions before and after are further apart than the
   snapport (6.1.1: what it holds is read by scrolling freely) *)
let covered p areas x =
  let gap = lazy (
    let before, after = List.fold_left (fun (b, f) a ->
        let o = offset p a in ((if o <= x then max b o else b), if o > x then min f o else f)) (min_int, max_int) areas in
    before = min_int || after = max_int || after - before > inner p) in
  List.find_opt (fun a -> a.a1 - a.a0 > inner p && a.a0 - p.p0 <= x && x <= a.a1 - (p.size - p.p1) && Lazy.force gap) areas

(* proximity: near enough to be caught (the specification leaves it to the
   browser): a third of the snapport *)
let near p x y = abs (x - y) <= inner p / 3

(* where a scroll from [from] ends, and the area it is snapped to *)
let settle strictness p areas ~from intent =
  let areas = List.filter (in_view p) areas in
  let closest x = List.fold_left (fun best a ->
      let o = offset p a in
      match best with
      | Some (o', _) when abs (o' - x) <= abs (o - x) -> best
      | _ -> Some (o, a)) None in
  let caught x = function
    | Some (o, a) when strictness = Mandatory || near p x o -> (o, Some a)
    | _ -> (x, None) in
  match intent with
  | To x ->
    let x = clamp p x in
    (match covered p areas x with
     | Some a -> (x, Some a)
     | None -> caught x (closest x areas))
  | Toward x ->
    let onward = x >= from in                      (* (the way meant, at an end too) *)
    let x = clamp p x in
    let ahead o = if onward then o > from else o < from in
    let there = List.filter (fun a -> ahead (offset p a)) areas in
    (* the first that must not be passed over, that way *)
    let first = List.fold_left (fun best a ->
        let o = offset p a in
        match best with
        | Some (o', _) when abs (o' - from) <= abs (o - from) -> best
        | _ -> Some (o, a)) None (List.filter (fun a -> a.stop) there) in
    let held (o, a) = match first with
      | Some (f, fa) when abs (o - from) > abs (f - from) -> (f, Some fa)
      | _ -> (o, a) in
    match covered p areas x with
    | Some a -> held (x, Some a)
    | None ->
      match closest x there with
      | Some (o, a) when strictness = Mandatory || near p x o -> held (o, Some a)
      | Some _ -> held (x, None)
      (* nothing further that way: where the last one leaves it (its end, if
         it covers the snapport, so that all of it can be read) *)
      | None ->
        if strictness = Proximity then caught x (closest x areas)
        else match closest from areas with
          | None -> (x, None)
          | Some (o, a) ->
            let reach = if a.a1 - a.a0 > inner p then clamp p (if onward then a.a1 - (p.size - p.p1) else a.a0 - p.p0) else o in
            ((if onward then max o (min x reach) else min o (max x reach)), Some a)

(* a new layout (6.3): the area it was snapped to followed to its place, if
   it is still one; else the nearest to where it is; with proximity, one
   that was not snapped is left where it is *)
let resettle strictness p areas ~at ~snapped =
  let there = match snapped with
    | Some id -> List.find_opt (fun a -> a.id = id && in_view p a) areas
    | None -> None in
  match there with
  | Some a when a.a1 - a.a0 > inner p && a.a0 - p.p0 <= at && at <= a.a1 - (p.size - p.p1) -> (at, Some a)
  | Some a -> (offset p a, Some a)
  | None ->
    if areas = [] || (strictness = Proximity && snapped = None) then (clamp p at, None)
    else settle strictness p areas ~from:at (To at)
