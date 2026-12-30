(** Drawing on buffers of 32-bit pixels (doc/decisions/gui.md). The
    primitives are in C (mynos-runtime/gfx_stubs.c): OCaml bytecode is too
    slow for loops over pixels. Colours are [0xRRGGBB]. Text is UTF-8, in
    the Terminus 8x16 font: a character is a cell of {!char_w} x {!char_h}
    pixels.

    {[
      let g = Gfx.create 200 100 in
      Gfx.fill g 0 0 200 100 0x1B3A57;
      ignore (Gfx.text g 10 10 "Ciao, MyNOS" 0xFFFFFF)
    ]} *)

type t = private {
  pixels : (int32, Bigarray.int32_elt, Bigarray.c_layout) Bigarray.Array1.t;
  width : int;
  height : int;
  stride : int;  (** its rows' length in pixels: [width], but in a buffer of
                     another's whose rows are padded (a display's: {!Display}) *)
}

val index : t -> int -> int -> int
(** [index g x y]: the pixel (x, y)'s index in [g.pixels] ([y * g.stride + x]):
    what code reading or writing [pixels] itself uses, not [width]. *)

val create : int -> int -> t
(** [create width height], white. Its pixels are page aligned, so that a
    window can share them with the display ({!Display}). *)

val char_w : int
val char_h : int

(** {2 A scale (mynos-69ff)}

    A buffer may be drawn at a scale: its program draws in its own pixels,
    each [pct / 100] of the buffer's (75 to 200, in steps of 25, so that a
    cell of {!char_w} x {!char_h} is whole pixels). {!fill}, {!rect},
    {!line}, {!get}, {!blit}, {!with_clip} scale the coordinates; {!text}
    and {!label} draw at the real size (fontd's glyphs: sharp); masks and
    pictures are resampled (kept). {!Gui.run} scales its windows by the
    user's setting. At 100% nothing changes (one test a call). The [*_raw]
    and [*_unscaled] functions draw in the buffer's own pixels, whatever
    its scale. *)

val scale_of : t -> int
(** The buffer's scale, in percent (100 when none was set). *)

val set_scale : t -> int -> unit
val forget_scale : t -> unit
(** [set_scale g pct] ([100]: as {!forget_scale}). A program's last few
    buffers are kept so. *)

val width_of : t -> int
val height_of : t -> int
(** Its size in its program's pixels ([width], [height] are the buffer's). *)

val set_clip_scale : int -> unit
(** The scale {!with_clip}'s rectangles are applied at, in this domain (the
    window being drawn's: {!Gui.run} sets it). *)

val sc : int -> int -> int
(** [sc pct v]: [v] at [pct], rounded to the nearest. *)

val fill_raw : t -> int -> int -> int -> int -> int -> unit
val line_raw : t -> int -> int -> int -> int -> int -> unit
val blit_raw : t -> int -> int -> t -> int -> int -> int -> int -> unit
val get_raw : t -> int -> int -> int

val fill : t -> int -> int -> int -> int -> int -> unit
(** [fill g x y w h colour]; clipped to the buffer. *)

val text : ?bold:bool -> ?max:int -> t -> int -> int -> string -> int -> int
(** [text g x y s colour]: [s] with its top left at [(x, y)], at most
    [max] cells: the cells written. A tab goes to the next multiple of 8
    cells from the start of [s]. *)

val text_hook : (t -> int -> int -> string -> int -> bool -> int -> int) option ref
(** A drawer of text in {!text}'s place, given [g x y s colour bold max]
    ([s]'s tabs expanded already), drawing in the same 8x16 cells and
    answering the cells written: {!Uifont}'s antialiased TrueType glyphs,
    installed by {!Gui.run}. [None]: Terminus's bitmaps. *)

val scaled_text_hook : (int -> t -> int -> int -> string -> int -> bool -> int -> int) option ref
(** {!text} at a scale: [pct g x y s colour bold max], the cell's top left
    in the buffer's pixels, the cells [8 x 16 * pct / 100] ({!Uifont}'s,
    installed by {!Gui.run}). *)

val bitmap_text : ?bold:bool -> ?max:int -> t -> int -> int -> string -> int -> int
(** {!text} with Terminus's bitmaps whatever {!text_hook} says (no tabs
    expanded). *)

val label_hook : ((t -> int -> int -> string -> int -> bool -> int -> int) * (string -> bool -> int)) option ref
(** A proportional face for {!label}: its drawer ([g x y s colour bold
    max_w], answering the pixels drawn) and its measure ([s bold]):
    {!Uifont}'s, installed by {!Gui.run}. [None]: the cells. *)

val scaled_label_hook : (int -> t -> int -> int -> string -> int -> bool -> int -> int) option ref
(** {!label} at a scale: [pct g x y s colour bold max_w], its top left in
    the buffer's pixels, [max_w] and the answer in its program's. *)

val label : ?bold:bool -> ?max_w:int -> t -> int -> int -> string -> int -> int
(** [label g x y s colour]: [s] as a label (a proportional face when there
    is one, else {!text}'s cells), its top left at [(x, y)], at most
    [max_w] pixels wide: the pixels drawn. For what is read, not edited:
    a cursor or a column of characters wants {!text}. *)

val label_width : ?bold:bool -> string -> int
(** The pixels {!label} would draw. *)

val cells : string -> int
(** The cells of a UTF-8 string (its characters, a tab as {!text} draws
    it). *)

val expand_tabs : string -> string
(** [s], each tab replaced by the spaces {!text} would leave for it. *)

val line : t -> int -> int -> int -> int -> int -> unit
(** [line g x0 y0 x1 y1 colour]. *)

val blit : t -> int -> int -> t -> int -> int -> int -> int -> unit
(** [blit src sx sy dst dx dy w h]; [src] and [dst] may be the same
    buffer (scrolling). *)

val with_clip : int -> int -> int -> int -> (unit -> 'a) -> 'a
(** [with_clip x y w h f]: [f ()], every primitive drawing only inside
    the rectangle (within the clip around it, if any). The clip is the
    calling domain's: other domains draw unclipped by it. *)

val clip : unit -> (int * int * int * int) option
(** The clip in force: [(x, y, w, h)]. *)

val without_clip : (unit -> 'a) -> 'a
(** [without_clip f]: [f ()] with no clip in force (drawing on a surface of
    one's own while a clip for another is set); the clips restored after. *)

val get : t -> int -> int -> int
(** The pixel's colour; -1 outside. *)

val rect : t -> int -> int -> int -> int -> int -> unit
(** [rect g x y w h colour]: its outline. *)

val rgb : int -> int -> int -> int
val mix : int -> int -> float -> int
(** [mix a b t]: from [a] (0.) to [b] (1.). *)

val send_shared : int -> t -> unit
(** Send the pixels on an IPC channel, shared: the receiver sees the same
    memory from then on. *)

(** {2 Masks}

    A grey image drawn as ink of one colour: black is the ink, white the
    paper (left as it was), greys in between. The same drawing serves on a
    light background and on a dark one (the MyNOS logo, /share/mynos-logo.pgm). *)

type mask = { mask_width : int; mask_height : int; grey : string }
(** [grey]: one byte a pixel, row by row; 0 is the ink. *)

val load_mask : string -> mask
(** A PGM file (binary, P5, 8 bits). @raise Failure if it is not one. *)

val mask_of_pgm : string -> mask

val draw_mask_unscaled : ?opacity:int -> t -> int -> int -> mask -> int -> unit

val draw_mask : ?opacity:int -> t -> int -> int -> mask -> int -> unit
(** [draw_mask g x y m colour]: the mask's top left at [(x, y)], each pixel
    taking [colour] as much as it has ink, times [opacity] (0-255, 255 by
    default); within the clip. *)


(** {2 Pictures}

    Colour pictures with transparency, as the picture service decodes them
    ({!Images}). *)

type image = { image_width : int; image_height : int; bgra : string }
(** [bgra]: 4 bytes a pixel, row by row: blue, green, red, alpha (255:
    opaque; not premultiplied). *)

(** Drawn by {!Picture.draw}. *)

(** The primitives without the scale's test, exactly as before it: for a
    program that asks for no scale ({!Gui.run} [~scale:false]) and draws
    much (Ariadne's pages): [module Gfx = struct include Gfx include
    Gfx.Raw end] *)
module Raw : sig
  val fill : t -> int -> int -> int -> int -> int -> unit
  val blit : t -> int -> int -> t -> int -> int -> int -> int -> unit
  val get : t -> int -> int -> int
  val line : t -> int -> int -> int -> int -> int -> unit
  val draw_mask : ?opacity:int -> t -> int -> int -> mask -> int -> unit
end

(** {1 The open hood (Talo, mynos-mnd8)}

    While [probe] is a point, each call of this module that covers it leaves
    in [probed], the last first, its kind and the code addresses it was
    called from ({!addresses}: the callers', at most n; [[||]] in a native
    program). Gui.run's, at a Ctrl-Alt-click. *)

val probe : (int * int) option ref
val probed : (string * int array) list ref
val addresses : int -> int array
