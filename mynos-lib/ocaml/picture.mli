(** Pictures ({!Gfx.image}: 4 bytes a pixel) drawn on a {!Gfx.t}. A
    module of its own, not in {!Gfx}: its C primitive (caml_gfx_draw_image)
    came after MyNOS 1.0.1, and a bytecode program carries the primitives
    of every module it links, so a package that links only [Gfx] still
    starts on a 1.0.1 (or a [v1.x]) system (as {!Machine}). Ariadne's. *)

val draw : ?opacity:int -> ?tint:int -> Gfx.t -> int -> int -> Gfx.image -> unit
(** [draw g x y i]: the picture's top left at [(x, y)], blended by its
    alpha (times [opacity]/255, 255 by default); clipped. With [tint] (a
    colour), only its alpha counts, in that colour: a mask (CSS's
    [mask-image] over a background colour). *)
