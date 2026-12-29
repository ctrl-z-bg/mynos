(** The scale of programs' windows (mynos-69ff): text, controls, pictures
    of every program drawn with {!Gui} larger or smaller, sharp (Gfx draws
    at the scale: {!Gfx.scale_of}). The setting, [~/.gui-scale]: [scale
    auto] (the default: from the screen's density) or [scale N], N one of
    {!steps}. Settings changes it; {!Gui.run} reads it at its start and
    when its window gets the focus. *)

val steps : int list
(** 75, 100, 125, 150, 175, 200 (percent): a cell of 8 x 16 is whole
    pixels at each. *)

type t = Auto | Percent of int

val read : unit -> t
val write : t -> unit

val auto : ?display:Display.t -> unit -> int * float option
(** The scale from the screen: 100% at 96 pixels an inch, as much more as
    the screen is denser (its picture's size from its EDID,
    {!Display.physical}), to the nearest step; never below 100, never so
    large that the screen holds less than 1024 x 720 of programs' pixels.
    With the density; 100 and None where the screen's size is not known. *)

val percent : ?display:Display.t -> t -> int
val larger : int -> int
val smaller : int -> int
