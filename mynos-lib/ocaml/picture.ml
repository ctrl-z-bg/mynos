(* Pictures drawn on a Gfx.t: see picture.mli. *)
external draw_raw : Gfx.t -> int -> int -> string -> int -> int -> int -> int -> unit
  = "caml_gfx_draw_image_byte" "caml_gfx_draw_image"

(* a picture at pct (a buffer at a scale, mynos-69ff): each channel the
   mean of the pixels covered (smaller), or the nearest four blended
   (larger); kept by picture, the last few *)
let resample (i : Gfx.image) dw dh =
  let sw = i.image_width and sh = i.image_height and src = i.bgra in
  let out = Bytes.create (dw * dh * 4) in
  for y = 0 to dh - 1 do
    for x = 0 to dw - 1 do
      let o = (y * dw + x) * 4 in
      if dw <= sw && dh <= sh then begin
        let x0 = x * sw / dw and x1 = max (x * sw / dw + 1) ((x + 1) * sw / dw)
        and y0 = y * sh / dh and y1 = max (y * sh / dh + 1) ((y + 1) * sh / dh) in
        let n = (x1 - x0) * (y1 - y0) in
        for c = 0 to 3 do
          let sum = ref 0 in
          for yy = y0 to y1 - 1 do
            for xx = x0 to x1 - 1 do sum := !sum + Char.code (String.unsafe_get src ((yy * sw + xx) * 4 + c)) done
          done;
          Bytes.unsafe_set out (o + c) (Char.unsafe_chr (!sum / n))
        done
      end else begin
        let fx = Float.max 0. ((float x +. 0.5) *. float sw /. float dw -. 0.5)
        and fy = Float.max 0. ((float y +. 0.5) *. float sh /. float dh -. 0.5) in
        let x0 = min (sw - 1) (int_of_float fx) and y0 = min (sh - 1) (int_of_float fy) in
        let x1 = min (sw - 1) (x0 + 1) and y1 = min (sh - 1) (y0 + 1) in
        let ax = fx -. float x0 and ay = fy -. float y0 in
        for c = 0 to 3 do
          let v xx yy = float (Char.code (String.unsafe_get src ((yy * sw + xx) * 4 + c))) in
          let top = v x0 y0 *. (1. -. ax) +. v x1 y0 *. ax and bot = v x0 y1 *. (1. -. ax) +. v x1 y1 *. ax in
          Bytes.unsafe_set out (o + c) (Char.unsafe_chr (int_of_float (top *. (1. -. ay) +. bot *. ay +. 0.5)))
        done
      end
    done
  done;
  { Gfx.image_width = dw; image_height = dh; bgra = Bytes.unsafe_to_string out }

let kept : (string * int * Gfx.image) list ref = ref []

let at_scale (i : Gfx.image) p =
  match List.find_opt (fun (b, q, _) -> b == i.bgra && q = p) !kept with
  | Some (_, _, s) -> s
  | None ->
    let s = resample i (max 1 (Gfx.sc p i.image_width)) (max 1 (Gfx.sc p i.image_height)) in
    kept := (i.bgra, p, s) :: List.filteri (fun k _ -> k < 15) !kept;
    s

let draw ?(opacity = 255) ?tint g x y (i : Gfx.image) =
  let tint = match tint with Some c -> c land 0xFFFFFF | None -> -1 in
  let opacity = max 0 (min 255 opacity) in
  let p = Gfx.scale_of g in
  if p = 100 then draw_raw g x y i.bgra i.image_width i.image_height opacity tint
  else
    let s = at_scale i p in
    draw_raw g (Gfx.sc p x) (Gfx.sc p y) s.bgra s.image_width s.image_height opacity tint
