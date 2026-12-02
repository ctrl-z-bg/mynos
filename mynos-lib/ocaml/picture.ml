(* Pictures drawn on a Gfx.t: see picture.mli. *)
external draw_raw : Gfx.t -> int -> int -> string -> int -> int -> int -> int -> unit
  = "caml_gfx_draw_image_byte" "caml_gfx_draw_image"

let draw ?(opacity = 255) ?tint g x y (i : Gfx.image) =
  draw_raw g x y i.bgra i.image_width i.image_height (max 0 (min 255 opacity))
    (match tint with Some c -> c land 0xFFFFFF | None -> -1)
