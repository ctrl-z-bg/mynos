(** MyNOS programs' text in an antialiased TrueType face (mynos-uqow,
    doc/decisions/gui.md 7): Liberation Mono's glyphs, drawn by fontd
    (fetched in batches, kept), each in {!Gfx.text}'s 8x16 cell, so that
    no program's layout changes; Terminus's bitmap where a glyph is
    missing or fontd is not there. {!Gui.run} installs it. *)

val install : unit -> unit
(** {!Gfx.text} drawn so from now on, if fontd and the faces are there
    (else nothing changes); MYNOS_BITMAP_FONT=1 keeps Terminus. *)
