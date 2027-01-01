(** A small immediate-mode toolkit, on {!Display} and {!Gfx}
    (doc/decisions/gui.md).

    A program gives {!run} its state and a function that draws a frame
    from it, and returns the next state: widgets are drawn and answer in
    the same call ([button] returns [true] when it was clicked).

    {[
      let () =
        Gui.run ~title:"Counter" 200 90 0 (fun ui n ->
            Gui.label ui 16 16 (Printf.sprintf "Clicked %d times" n);
            if Gui.button ui 16 44 120 "Click me" then n + 1 else n)
    ]} *)

type ui = {
  mutable window : Display.window;
  mutable g : Gfx.t;              (** the window's pixels (new ones after a resize) *)
  mutable mx : int;               (** the pointer, in the window *)
  mutable my : int;
  mutable buttons : int;
  mutable clicked : bool;         (** the left button was released in this frame *)
  mutable press : int * int;      (** where it was pressed *)
  mutable presses : int;          (** the left button's presses so far (a widget tells a new one) *)
  mutable clicks : int;           (** the last press: 1, 2 (a double click), 3... in a row at one place *)
  mutable keys : string list;     (** typed in this frame, oldest first *)
  mutable focused : bool;
  mutable tick : bool;            (** this frame is a timer's *)
  mutable field : int;            (** the text field that has the keys (-1: none) *)
  mutable wheel : int;            (** the wheel's notches in this frame (positive: down) *)
  mutable released : string list; (** let go in this frame, as they were typed *)
  mutable held : string list;     (** the keys held down now (games): typed, not yet
                                      let go; none while the window has not the focus *)
  mutable pointer : Display.pointer;  (** the pointer's shape over the window in this frame:
                                      the arrow unless the frame sets it (a link: Hand) *)
}

(** Colours *)

val background : int
val foreground : int
val muted : int
val accent : int
val panel_colour : int

(** {1 Text, which the mouse selects}

    What {!label}, {!paragraph} and {!text} draw, the user can select:
    dragging over it (within the scroll box where the drag began) or a
    double click on a word. The selection shows in blue, and is copied to
    the clipboard (module {!Clipboard}) when the button is let go, as in a
    Terminal: another program pastes it. A click elsewhere clears it. Text
    drawn with {!Gfx.text} directly (buttons, list items) is not
    selectable. *)

val label : ?colour:int -> ?bold:bool -> ui -> int -> int -> string -> unit

val paragraph : ?colour:int -> ui -> int -> int -> int -> string -> int
(** [paragraph ui x y width text]: the text, wrapped at words to the width
    (pixels): the height used. *)

val text : ?bold:bool -> ?max:int -> ui -> int -> int -> string -> int -> int
(** [text ui x y s colour]: {!Gfx.text} on the window, selectable. *)

val selectable : ?max:int -> int -> int -> string -> unit
(** [selectable x y s]: [s], drawn by the program at [(x, y)] its own
    way (cell by cell, in colours), is selectable as if {!text} drew it. *)

val panel : ?colour:int -> ui -> int -> int -> int -> int -> unit

val button : ?h:int -> ui -> int -> int -> int -> string -> bool
(** [button ui x y width label]: [true] in the frame where it is clicked. *)

val hovered : ui -> int -> int -> int -> int -> bool
(** The pointer is in the rectangle, and in the clip in force (a widget
    scrolled out of sight is not hovered). *)

val bar_w : int
(** A {!scroll} box's bar's width: its content's clip is [x + 1], [y + 1],
    [w - 2 - bar_w], [h - 2]. *)

val scroll : ?colour:int -> ?fill:bool -> ui -> int -> int -> int -> int -> int -> (int -> int) -> unit
(** [scroll ui id x y w h content]: a box whose content may be taller than
    it. [content top] draws the content from [top] (the box's top, less
    how far it is scrolled), clipped to the box, and returns its height.
    The wheel over the box, and its bar (clicked or dragged), scroll it.
    [id] tells a window's boxes apart. [~fill:false]: the box not filled
    with [colour] first ([content] draws all of it). *)

val scroll_to_end : ui -> int -> unit

val scroll_to : ?content:int -> ui -> int -> int -> unit
(** [scroll_to ui id offset]: the box [id] scrolled so that its content's
    pixel [offset] is at its top, at the next frame (a line found).
    [content]: the height of what it will show, if other than the last it
    drew, which limits the place else. *)
(** The box [id], scrolled to its end at the next frame (a log, a
    conversation). *)

val field_select_all : ui -> int -> string -> unit
(** [field_select_all ui id value]: the field [id] given the keys, [value]
    in it all selected, so that typing replaces it (a name renamed). *)

val text_field : ?select_on_focus:bool -> ?secret:bool -> ui -> int -> int -> int -> int -> string -> string
(** [text_field ui id x y width value]: an editable line; [id] tells the
    fields of a window apart (a press gives the keys to one, and puts the
    cursor there; dragging selects; a double click selects a word, a
    triple click all of it; [select_on_focus]: the first press in it
    selects all of it, as an address bar). The value, edited by this
    frame's keys at the cursor: Left, Right, Home and End (or Ctrl-A,
    Ctrl-E), with Shift extending the selection; typing, Backspace and
    Delete replace or take away the selection; Ctrl-U (all gone), Ctrl-C
    and Ctrl-X (the selection, else the field), Ctrl-V (the clipboard,
    over the selection). A value the program changes puts the cursor at
    its end. With [~secret:true] (a passphrase) each character shows as
    [*], and Ctrl-C and Ctrl-X copy nothing. *)

val list_item : ui -> int -> int -> int -> selected:bool -> string -> bool
(** [list_item ui x y width ~selected label]: a row of a list; [true] when
    clicked. *)

(** {1 Files} *)

type entry = { name : string; is_dir : bool; size : int }

val entries : string -> entry list
(** A directory's entries: directories first, then files, by name ([] if
    it cannot be read). *)

val size_text : int -> string
(** ["512 B"], ["12 KB"], ["1.4 MB"]. *)

val parent : string -> string
val join : string -> string -> string

(** {1 The file picker}

    A panel over the window: the places ([/], [/tmp], [/home/user]), the path
    (each part goes there), the entries (directories, and the files the
    filter keeps, or all of them). A click enters a directory or chooses a
    file; a second click, Open or Enter, picks it; Cancel or Escape gives
    up. While it is open, the window's other widgets get no pointer and no
    keys.

    {[
      if Gui.button ui 8 8 80 "Open..." then
        Gui.open_file_picker ~filter:(fun n -> Filename.check_suffix n ".trc") 1;
      match Gui.file_picker ui 1 with
      | Some (Gui.Picked path) -> load path
      | Some Gui.Cancelled | None -> ()
    ]}
    Draw it last, so that it is over the rest. *)

type picked = Picked of string | Cancelled

val open_file_picker :
  ?title:string -> ?dir:string -> ?filter:(string -> bool) -> ?multi:bool -> int -> unit
(** Open the picker [id] at [dir] (a directory, or a file: chosen in its
    directory). [~multi:true]: several files of a directory may be picked
    (Ctrl and a click: one more or one less; Shift: a run; Ctrl+A: all
    shown); [Picked] gives the first, {!picked_files} all of them. *)

val picked_files : unit -> string list
(** The files of the last [Picked]: all those chosen (in the listing's
    order) when the picker was opened [~multi:true], else the one. *)

val file_picker : ui -> int -> picked option
(** Draw the picker [id] if it is open: [Some] once it is answered (it is
    closed then). *)

(** {1 The right button, Shift and Ctrl, a menu} *)

val right_clicked : ui -> int -> int -> int -> int -> bool
(** The right button was pressed in this frame, in the rectangle. *)

val modifiers : ui -> bool * bool
(** Shift and Ctrl, held now (with a click: to choose several). Call it at
    every frame. *)

val open_menu : ui -> int -> string list -> unit
(** [open_menu ui id labels]: a menu at the pointer; ["-"]: a line between
    two groups. While it is open, the window's other widgets get no pointer
    and no keys. *)

val menu : ui -> int -> int option
(** Draw the menu [id] if it is open, last, over the rest: [Some i] in the
    frame where its [i]-th label was chosen. A click elsewhere or Escape
    closes it. *)

val menu_open : int -> bool

val modal_open : unit -> bool
(** A picker, menu or dialog of Gui's is open: what a program draws under
    it and reads the pointer itself (a press, a drag) should not see it. *)

val menus_over_layers : bool ref
(** Set by a program whose window has layers (display/1's): its menus
    (the menu bar's too) shown in a layer of their own while open, over
    the others; [false] again by itself where displayd cannot (the
    program then hides its layers under an open menu). *)

(** {1 A menu bar} *)

val menu_bar_height : int
(** The bar's height: what is under it starts there. *)

val menu_bar : ui -> int -> (string * string list) list -> (int * int) option
(** [menu_bar ui id menus]: a bar across the top of the window, each
    [(title, labels)] a title opening its menu ({!menu}'s) under it:
    [Some (m, i)] in the frame the [i]-th label of menu [m] was chosen.
    Draw it last (its menus over the rest); while one is open the
    window's other widgets get no pointer and no keys. *)

val menu_bar_open : int -> bool
(** One of the bar [id]'s menus is open (a program drawing over its
    window's content, a layer, hides it meanwhile). *)

exception Quit

val buffers_hook : (Display.window -> Gfx.t array option) ref
(** How {!run} [~direct] gets a window's buffers from displayd: set by
    Display_buffers when a program links it (the system's programs). *)

val run : ?title:string -> ?tick:float -> ?settle:float -> ?clear:bool -> ?resizable:int * int -> ?unsaved:(unit -> bool) ->
  ?back:bool -> ?direct:bool -> ?scale:bool -> int -> int -> 'a -> (ui -> 'a -> 'a) -> unit
(** [run width height state frame]: a window, drawn by [frame] at every
    event (and every [tick] seconds, if given), until it is closed (its
    close box, or [frame] raising {!Quit}). Outside the graphical session
    it says so, and ends the program (exit status 2). With [~resizable:(min_w,
    min_h)] the user may resize it (its grip, a double click on its title
    to maximize): [frame] then lays out by {!width} and {!height}. With
    [~unsaved], its close box asks "Close without saving?" while
    [unsaved ()] is true. With [~settle] (and [~back:true]): while
    {!settled} and no frame shows anything new (no event, no pixel
    changed), the ticks come further apart, twice as far each time, up
    to [settle] seconds; an event, a changed pixel, {!set_tick} or
    [settled] false bring back [tick] at once. With [~clear:false] the
    window is not filled with {!background} before each frame: [frame]
    draws all of it (with [~back:true], what it does not draw keeps the
    last frame's pixels). 

    [~direct]: each frame drawn in a buffer displayd gives, shown as it
    is, in turn (display/1's buffers: no copy where the display shows
    them itself), for a program that draws only through {!Gfx} (a frame's
    buffer's rows are [ui.g.stride] long, not its width). Each frame drawn
    whole ([~clear]); with [~back:true], only what changed is shown and
    kept in both buffers, as [~back] keeps its own (see {!present_hook}).
    Without the buffers (Display_buffers not linked, an older displayd),
    as without it.

    The window is drawn at the user's scale ({!Guiscale}, mynos-69ff): the
    program's sizes, its drawing and the pointer are in its own pixels,
    each [pct / 100] of the window's ({!Gfx.scale_of}); a change of the
    setting is followed when the window gets the focus (made again at the
    new scale, its frame drawn). [~scale:false]: none, for a program
    that draws into [ui.g]'s pixels itself (an emulator, a canvas, a web
    page). *)

val unchanged : ((int * int * int * int) * (int * int * int * int) list) option ref
(** Set by [frame] ([run ~back:true]): [Some (r, parts)], in rectangle
    [r] nothing differs from the last frame but in [parts] (what it drew
    there; nothing else drawn in [r] since): the frame's changes looked
    for there alone. Back to [None] after each frame. *)

val settled : bool ref
(** Set by [frame]: nothing it shows can change unless an event (a
    {!next_event}'s [Tick] included) tells it so; {!run}'s [~settle]
    then spaces its ticks. *)

val present_lock : Mutex.t
val present_hook : (Display.window -> unit) ref
(** With [run ~back:true] a frame is drawn in a buffer of its own, then
    copied to the window's pixels (displayd's), the rows that changed, under
    [present_lock], and [!present_hook] called, the lock still held. Another domain may draw
    in the window's pixels between frames, under the lock, and tell
    displayd itself ({!Display.damage}): Ariadne's videos.

    With [run ~back:true ~direct:true] and displayd's buffers, there is no
    copy: the frame is drawn in the buffer not shown, shown with the rows
    that changed, which are then copied into the other (both keep the last
    frame's pixels); [!present_hook] is called before it is shown, the
    lock held, with {!present_target} that buffer. Another domain then
    draws in {!present_target} and tells displayd with {!present_damage},
    both under the lock. *)

val promise_check : (int -> int -> unit) option ref
(** A check of {!unchanged}'s promises: [Some told], each frame's rows are
    compared without it too, and [told y n] the band of rows that differed
    though promised the same. *)

val frame_hook : (bool -> float -> float -> unit) option ref
(** [Some f]: after each frame of {!run}, [f wheeled start end]: whether
    it had the wheel's notches, when it began and when it was shown
    ({!Mynos.uptime}). *)

val add_entry : Display.present_entry -> unit
(** A layer's show or place for this frame: sent after it, with the
    window's own show, in one {!Display.present} (one wait, switched
    together); a displayd without it: each on its own. *)

val entries_hook : (unit -> unit) ref
(** Called as a frame's entries are sent, under [present_lock]: another
    domain that shows the same layers (Ariadne's videos, mynos-b9xa.9)
    uses their new places and offsets from then on. *)

val entries_seen : ((int * (int * int * int * int) option) option -> Display.present_entry list -> unit) ref
(** A measure: called with each present's window show (its buffer and
    rectangle) and its entries, as sent, under [present_lock]. *)

val present_called : (float * float) ref
(** A measure: the last present's call (its window show and entries, as
    one present or one by one), when it was sent and when it returned
    ({!Mynos.uptime}). *)

val present_fell_back : (string -> unit) ref
(** A measure: called when a present is refused, with why; its entries
    are then sent one by one, for that frame only (presents stop only
    where displayd has none). *)

val forget_layer : Display.layer -> unit
(** The layer's entries of this frame taken back (it is dropped). *)

val entries_failed : bool ref
(** Set when an entry was refused (its layer then shows what it did):
    the program reads and clears it. *)

val present_target : Display.window -> Gfx.t
(** The pixels displayd shows for the window: its buffer shown now
    ([run ~back:true ~direct:true]), else the window's pixels. *)

val present_damage : Display.window -> x:int -> y:int -> w:int -> h:int -> unit
(** The rectangle of {!present_target} drawn in, told to displayd
    ({!Display.show} again, or {!Display.damage}); under [present_lock]. *)

val present_whole : unit -> unit
(** This frame's pixels all copied, not the changed rows alone: what
    another domain drew over the window's is to go. *)

val set_tick : float option -> unit
(** [Some t]: {!run}'s frames every [t] seconds from now on (a video
    playing); [None]: its own tick again. *)

val next_event : (timeout:float -> Display.window -> Display.event) ref
(** How {!run} waits for the window's next event: {!Display.next_event}. A
    program may put its own in its place, one that its other threads cut
    short, answering [Display.Tick]: a frame when they have something to
    show, not at the next tick (Ariadne's pages). *)

val follow_scale : unit -> unit
(** The scale's setting ({!Guiscale}) read again at the next frame, the
    window made again if it changed (Settings, which changes it). *)

val width : ui -> int
val height : ui -> int
(** The window's size now. *)

val spawn : ?args:string list -> string -> unit
(** Start a program with these arguments: bytecode (a .byte, of the RAM
    disk or /usr/local/bin) on ocamlrun, a native program (an ELF: pkg
    optimize's PROG.opt) by itself. *)

(** {1 Second windows}

    A program in {!run} may open more windows (an effect chain beside the
    main one, say), each drawn at its frames with Gui's widgets on a [ui]
    of its own, shown as [run ~back] shows the main window: only what
    changed. The main loop waits on all of them (display/1's next_events;
    on an older displayd, the second windows looked at every 50 ms while
    one is open). *)

type sub

val open_window : ?title:string -> ?resizable:int * int -> ?above:ui -> int -> int -> sub
(** A second window of that size (resizable down to the size given);
    [~above]: kept just above that window (the main one's [ui]: a tool
    window, never under it; displayd's keep_above). *)

val window_frame : sub -> (ui -> unit) -> bool
(** [window_frame s draw], at each of the main window's frames: its events
    taken, [draw] given its ui, what changed shown. [false] in the frame
    after the user clicked its close box: the program closes it with
    {!close_window} (or keeps it open). *)

val window_open : sub -> bool
val close_window : sub -> unit
val raise_sub : sub -> unit
(** Brought over the others, given the keys. *)
