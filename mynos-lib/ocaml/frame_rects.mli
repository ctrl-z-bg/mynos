(* Frame_rects: the rectangles of a frame that changed (Gui's ~back
   frames, mynos-r3lm): within the runs of rows that differ, each band of
   rows narrowed to the columns that differ, bands of near columns joined.
   A thin change down the window (a playhead's 1-pixel line) is then a
   rectangle a few pixels wide, not the window's width: displayd copies and
   draws what changed, not every row it crosses.

   Pixels: int32 Bigarrays, a row [stride] elements after the one before
   (Gfx.t's [pixels] and [stride]). *)

type pixels = (int32, Bigarray.int32_elt, Bigarray.c_layout) Bigarray.Array1.t

(** [rects ~width a sa b sb runs]: the rectangles (x, y, w, h) covering
    every pixel where [a] (stride [sa]) differs from [b] (stride [sb]) in
    the rows of [runs] ((y, rows) each, as Gui's bands give them), at most
    [max] of them (8 by default: each is a request to displayd), in no
    particular order. Rows of a run that do not differ at all give none. *)
val rects : ?max:int -> width:int -> pixels -> int -> pixels -> int -> (int * int) list
  -> (int * int * int * int) list

(** [band] rows in a band (16, Gui's) *)
val band : int

(** the runtime's search of a band's columns, when it has one
    (caml_gfx_band_columns, called by name: Display_buffers sets it):
    [f a b (sa, sb, y, n, width)] is first * 65536 + end, or -1; None: in
    OCaml, Bigarray views compared *)
val fast : (pixels -> pixels -> int * int * int * int * int -> int) option ref
