(** MyNOS programs' text in an antialiased TrueType face (mynos-uqow,
    doc/decisions/gui.md 7): Liberation Mono's glyphs, drawn by fontd
    (fetched in batches, kept), each in {!Gfx.text}'s 8x16 cell, so that
    no program's layout changes; Terminus's bitmap where a glyph is
    missing or fontd is not there. {!Gui.run} installs it. *)

val install : unit -> unit
(** {!Gfx.text} drawn so from now on, if fontd and the faces are there
    (else nothing changes); MYNOS_BITMAP_FONT=1 keeps Terminus. *)

(** {2 Cells of any size}

    A terminal's text (mynos-qmih): Liberation Mono at a size the user
    chooses, each character in a cell of that size; Terminus's bitmaps
    scaled to the cell where the face has no glyph, for box drawing and
    block elements (U+2500 to U+259F: they fill the cell, so that lines
    join), and for every character when fontd or the face is missing (or
    with MYNOS_BITMAP_FONT=1). *)

type cells

val cell_w : cells -> int
val cell_h : cells -> int
(** A character's cell, in pixels. *)

val size : cells -> int
(** Its pixels to the em. *)

val default_size : int
(** 13: the cells of {!Gfx.text}, 8 x 16. *)

val cells : int -> cells
(** The cells at this size (6 to 96 pixels to the em), made once. *)

val draw_cells : ?bold:bool -> ?max:int -> ?base:int -> ?cw:int -> cells -> Gfx.t -> int -> int -> string -> int -> int
(** [draw_cells c g x y s colour]: as {!Gfx.text} (no tabs expanded), in
    [c]'s cells: the cells written. [base], [cw]: another baseline (from
    the cell's top) and cell width than [c]'s (a program's window at a
    scale, mynos-69ff). *)
