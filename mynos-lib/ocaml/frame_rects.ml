(* Frame_rects: the rectangles of a frame that changed (frame_rects.mli) *)

type pixels = (int32, Bigarray.int32_elt, Bigarray.c_layout) Bigarray.Array1.t

let band = 16

(* columns x0 .. x1 (excluded) of row r the same in both *)
let same (a : pixels) sa (b : pixels) sb r x0 x1 =
  x1 <= x0 || compare (Bigarray.Array1.sub a (r * sa + x0) (x1 - x0))
                (Bigarray.Array1.sub b (r * sb + x0) (x1 - x0)) = 0

(* the runtime's search (caml_gfx_band_columns, set by Display_buffers when
   the runtime has it): first * 65536 + end, or -1 *)
let fast : (pixels -> pixels -> int * int * int * int * int -> int) option ref = ref None

(* the columns where rows y .. y + n - 1 differ: (first, end excluded), or
   None. In OCaml: each row costs two comparisons (C's, of Bigarray views),
   a search by halves only when it differs beyond the columns found so far *)
let columns_ml ~width a sa b sb y n =
  let l = ref width and e = ref 0 in
  for r = y to y + n - 1 do
    if !l > 0 && not (same a sa b sb r 0 !l) then begin
      (* [0, lo) the same, [lo, hi) not: column lo is the first that
         differs once hi = lo + 1 (each step compares only [lo, m)) *)
      let lo = ref 0 and hi = ref !l in
      while !hi - !lo > 1 do
        let m = (!lo + !hi) / 2 in
        if same a sa b sb r !lo m then lo := m else hi := m
      done;
      l := !lo
    end;
    if !e < width && not (same a sa b sb r !e width) then begin
      (* [lo, hi) not the same, [hi, width) the same: lo is the last
         once hi = lo + 1 (each step compares only [m, hi)) *)
      let lo = ref !e and hi = ref width in
      while !hi - !lo > 1 do
        let m = (!lo + !hi) / 2 in
        if same a sa b sb r m !hi then hi := m else lo := m
      done;
      e := !hi
    end
  done;
  if !l < !e then Some (!l, !e) else None

let columns ~width a sa b sb y n =
  match !fast with
  | Some f when width <= 65535 ->
    let r = f a b (sa, sb, y, n, width) in
    if r < 0 then None else Some (r lsr 16, r land 0xFFFF)
  | _ -> columns_ml ~width a sa b sb y n

(* rectangles as (x0, y0, x1, y1), ends excluded *)
let area (x0, y0, x1, y1) = (x1 - x0) * (y1 - y0)
let join (ax0, ay0, ax1, ay1) (bx0, by0, bx1, by1) = (min ax0 bx0, min ay0 by0, max ax1 bx1, max ay1 by1)

(* joining two costs the pixels it adds; a rectangle more costs a request
   to displayd, worth about this many pixels copied *)
let request_px = 4096

let rects ?(max = 8) ~width a sa b sb runs =
  if width <= 0 then [] else begin
    let bands =
      List.concat_map (fun (y, n) ->
          let rec go y0 acc =
            if y0 >= y + n then List.rev acc
            else
              let k = min band (y + n - y0) in
              let acc = match columns ~width a sa b sb y0 k with
                | Some (x0, x1) -> (x0, y0, x1, y0 + k) :: acc
                | None -> acc in
              go (y0 + k) acc in
          go y []) runs
      |> List.sort (fun (_, a, _, _) (_, b, _, _) -> compare a b) in
    (* each band to the rectangle above it when they touch and joining adds
       less than a request costs, or half of what they cover *)
    let rec merge acc = function
      | [] -> List.rev acc
      | r :: rest ->
        (match acc with
         | ((_, _, _, ay1) as a) :: acc'
           when (let (_, ry0, _, _) = r in ry0 = ay1)
             && (let added = area (join a r) - area a - area r in
                 added <= request_px || 2 * added <= area a + area r) ->
           merge (join a r :: acc') rest
         | _ -> merge (r :: acc) rest) in
    let rs = ref (merge [] bands) in
    (* at most [max]: the two neighbours (in y) whose join adds least, joined *)
    while List.length !rs > max do
      let arr = Array.of_list !rs in
      let best = ref 0 and cost = ref max_int in
      for i = 0 to Array.length arr - 2 do
        let c = area (join arr.(i) arr.(i + 1)) - area arr.(i) - area arr.(i + 1) in
        if c < !cost then (cost := c; best := i)
      done;
      rs := List.concat (List.mapi (fun i r ->
          if i = !best then [ join r arr.(i + 1) ] else if i = !best + 1 then [] else [ r ]) (Array.to_list arr))
    done;
    List.map (fun (x0, y0, x1, y1) -> (x0, y0, x1 - x0, y1 - y0)) !rs
  end
