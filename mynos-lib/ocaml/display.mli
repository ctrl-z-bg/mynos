(** The display, over typed IPC with the service [display] (displayd,
    services/display; doc/decisions/gui.md). Protocol ["display/1"].

    A window's pixels are a {!Gfx.t} of its program, shared with the
    display: draw in it, then {!damage} what changed. Events come with
    {!next_event}. Module {!Gui} builds on this.

    {[
      let w = Display.window ~title:"Hello" 300 120 in
      Gfx.fill w.Display.pixels 0 0 300 120 0x2D6CA2;
      ignore (Gfx.text w.pixels 20 50 "Hello, MyNOS" 0xFFFFFF);
      Display.damage w;
      let rec loop () = match Display.next_event w with
        | Display.Close -> Display.destroy w
        | _ -> loop () in
      loop ()
    ]} *)

type event =
  | Key of string            (** typed: UTF-8, VT100 sequences for other keys *)
  | Mouse of { x : int; y : int; buttons : int }
      (** in the window; buttons: 1 left, 2 right, 4 middle *)
  | Close                    (** its close box, or the session's end *)
  | Tick                     (** no event within the timeout *)
  | Focus of bool
  | Wheel of int             (** the wheel over the window: notches, positive down *)
  | Key_up of string         (** a key let go: the text of its [Key] *)
  | Resize of int * int      (** the size the user asked for: answer with {!resize} *)
  | Scan of int
      (** a key as it is, after {!raw_keys}: its scan code (set 1; 0x80 set
          on its release; 0xE000 + the byte for the grey keys), Shift, Ctrl
          and Alt alone too *)
  | Animation_ended of int * int
      (** a {!keyframes}'s end, asked with [~notify]: the layer's id (0:
          the window's), its iterations in thousandths *)
  | Moved of int * int
      (** where the window's content is on the screen, after {!place} *)
  | Motion of { dx : int; dy : int; buttons : int }
      (** how far the mouse went, its buttons, while the window holds the
          pointer ({!hold_pointer}): in place of [Mouse] *)

(** What the screen changed, for a viewer ({!changes}). *)
type changes = {
  active : bool;              (** the graphical session is on *)
  width : int;
  height : int;               (** the screen's size (0 without a session) *)
  rects : (int * int * int * int) list;   (** x, y, width, height *)
}

type _ request =
  | Info : (int * int) request
  | Create : string * int * int -> int request
  | Attach : int -> unit request
  | Damage : int * int * int * int * int -> unit request
  | Next_event : int * int -> event request
  | Destroy : int -> unit request
  | Set_title : int * string -> unit request
  | Start : unit request
  | Wait_session : unit request
  | Stop : unit request
  | Move : int * int * int -> unit request
  | Resize_to : int * int * int -> unit request
  | Resizable : int * int * int -> unit request
  | Start_at : int * int -> unit request
  | Sizes : (int * int) list request
  | Raw_keys : int * bool -> unit request
  | Screen_open : bool -> int request
  | Changes : int * int -> changes request
  | Frame : int * int * int * int * int -> string request
  | Inject_keys : int * string -> unit request
  | Inject_pointer : int * int * int * int * int -> unit request
  | Screen_close : int -> unit request
  | Own_pointer : int -> ((int * int) * string list) request
  | Fullscreen : int * bool -> unit request
  | Pointer : int * int -> unit request   (** [(window, shape)]: 0 arrow, 1 hand, 2 text, 3 none *)
  | Remote_calls : bool -> unit request
      (** this machine's services called from another (ipcd): IPC in the
          top bar while on and the caller runs *)
  | Attach_copy : int -> unit request
      (** pixels displayd keeps, for a program of another machine *)
  | Put : int * ((int * int) * (int * int) * string) list -> unit request
      (** an attach_copy window's rectangles: ((x, y), (w, h), 32-bit pixels) *)
  | Resize_copy : int * int * int -> unit request
  | Wait_idle : int -> bool request
      (** nobody at the keyboard or the mouse for so many seconds: [true],
          then; a full-screen window counts as somebody there. [false]: the
          session ended, or another program waits instead (one at a time) *)
  | Screen_off : unit request
      (** the screen off, until a key, the pointer or the wheel *)
  | Video_layer : int * (int * int) * (int * int) -> int request
  | Video_frames : (int * int) * (int * int) -> (int * int * int) request
  | Video_show : int * int * int -> unit request
  | Video_pool : int * int -> int request
  | Video_show_at : (int * int * int) * ((int * int * int) * ((int * int * int) * int)) -> unit request
  | Screen_on : unit request
  | Brightness : int -> int request
  | Buffers : int -> (int * int) request
  | Show : (int * int * int) * (int * int * int) -> unit request
  | Layer : (int * int * int) * ((int * int) * ((int * int) * (int * int))) -> (int * (int * int)) request
  | Layer_show : (int * int * (int * int)) * ((int * int) * (int * int)) -> unit request
  | Layer_place : (int * int * int) * (int * int) -> unit request
  | Layer_drop : int -> unit request
  | Animate : (int * int * int) * ((int * int) * (int * int)) -> unit request
  | Layer_view : (int * int) * (int * int) -> unit request
  | Keyframes : (int * int * int) * ((int * int * int) * ((int * ((int * int * int) * int)) * ((int * int * int) * ((int * int) * (int * (int * int) * (int * int)))) list)) -> unit request
  | Present : (int * int * (int * int * (int * int))) * ((int * int * int) * ((int * int) * ((int * int) * (int * int)))) list -> unit request
  | Layer_kernel : (int * int) * int list -> unit request
  | How : int -> (string * string * string) list request
  | How_all : int -> ((int * string) * (string * string * string) list) list request
  | Backend : ((string * string list) * string list) request
  | Output : ((int * int) * (string * (int * int) * int)) request
  | Set_size : int * int -> unit request
  | Workspaces : (int * int) request
  | Set_workspace : int -> unit request
  | Set_workspaces : int -> unit request
      (** the screen on again (a laptop's lid opened: acpid) *)
  | Popup : (int * int * int) * (int * int) -> int request
  | Frame_shown : int * bool -> unit request
  | Place : int * bool -> (int * int) request
  | Pointer_image : (int * int * int) * ((int * int) * string) -> unit request
  | Raise : int * bool -> unit request
  | Drag : int * bool -> unit request
  | Seat : int * int * int -> unit request   (** the main displayd's port, its screen's size *)
  | Sitter : int request                     (** who is at the screen; 0 no session, -1 being asked *)
  | Lock : unit request                      (** the gate at the next key: the screensaver's *)
  | Next_events : int list * int -> (int * event) request
      (** [(windows, timeout_ms)]: next_event over several windows: whose event, and it *)
  | Physical : (int * int) request
      (** the screen's picture size in millimetres, from its EDID; (0, 0) not known *)
  | Keep_above : int * int -> unit request
  | Hold_pointer : int * bool -> unit request
      (** [(window, over)]: kept just above another of the caller's windows (0: no more) *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val window_requests : string list
(** The requests (their names) of a program's own windows, their pixels by
    value: what a display that is not this machine's displayd takes (ipcd's
    [windows], nettools' xbridge), and no other. *)

type t

val connect : unit -> t

val name : unit -> string
(** The display's name: ["display"], this machine's, or [MYNOS_DISPLAY]'s,
    a display far away (another machine's, an X screen's). *)
(** Waits up to 5 s for the service: "display", or the name in the
    environment's MYNOS_DISPLAY, another machine's display imported by
    ipcd ([MYNOS_DISPLAY=pi400/display]: the windows open on the Pi's
    screen; their pixels go by value, the tiles that changed at each
    {!damage}). *)

val screen_size : t -> int * int
(** The screen's width and height, in pixels (a window's largest size:
    less the top bar and its title bar, 24 and 22). *)

val call : t -> 'a request -> 'a

type window = { display : t; id : int; pixels : Gfx.t }

val window : ?display:t -> ?title:string -> int -> int -> window
(** A window of this size (its content), white until drawn. *)

val damage : ?x:int -> ?y:int -> ?w:int -> ?h:int -> window -> unit
(** Show a part of the pixels again (by default, all). *)

val next_event : ?timeout:float -> window -> event
(** The next event; [Tick] if none came within [timeout] seconds (0.:
    wait forever, the default). *)

val poll : window -> event

val next_events : ?timeout:float -> window list -> int * event
(** The next event of any of these windows (of one display; the first's
    queue first): its window's number, and the event. A program with a
    second window waits on them all. [Ipc.Remote_error] from a displayd
    without it. *)
(** The next event if one is waiting, [Tick] at once if none. *)

val set_title : window -> string -> unit
val move : window -> int -> int -> unit

val resize : window -> int -> int -> window
(** The window at a new size (the user's, from a [Resize] event, or the
    program's own): new pixels, shared, in the window it returns (the old
    ones are no longer shown). Draw, then {!damage}. *)

val set_resizable : window -> int -> int -> unit
(** [set_resizable w min_w min_h]: the user may resize it (a grip at its
    bottom right corner, a double click on its title to maximize), not
    below this size; 0 0: not. *)
val raw_keys : window -> bool -> unit
(** [raw_keys w true]: {!Scan} events too, for every key pressed, repeated
    and released (an emulator's keyboard); its {!Key} and {!Key_up} come as
    before. *)
type pointer = Arrow | Hand | Text | Hidden

val set_pointer : window -> pointer -> unit
(** The pointer's shape over the window's content (a hand over a link, an
    I-beam over text, none where the window shows one of its own: [Hidden],
    an arrow on a MyNOS from before 2026-12-24); the arrow elsewhere. *)

val set_pointer_image : window -> hot:int * int -> int -> int -> int32 array -> unit
(** [set_pointer_image win ~hot w h argb]: the pointer over the window's
    content is this picture, 64 x 64 at most, 0xAARRGGBB, premultiplied;
    [hot], where it points. {!set_pointer} goes back to a shape. *)

val popup : window -> x:int -> y:int -> int -> int -> window
(** [popup win ~x ~y w h]: a window for a menu, a tooltip or a list that
    drops down: no frame, never the focus, above [win], at [x], [y] from
    its content's corner (anywhere on the screen), moving and gone with it.
    A press that is in no window of the program comes to the topmost popup
    too ([Mouse] outside it), so that a menu closes. (mynos-1vvg.2) *)

val set_frame : window -> bool -> unit
(** The window with its frame, or without: a program that draws its own
    title, and has the user {!drag} it. *)

val drag : ?resize:bool -> window -> unit
(** On a press in what the program draws as its title: the user drags the
    window from there, or, [resize], its corner, until the button is let
    go. *)

val place : window -> int * int
(** Where its content is on the screen; {!Moved} from now on when that
    changes. The window is told of the pointer over it without the focus
    too, and of all it does while a button pressed in it is held. *)

val keep_above : window -> window option -> unit
(** [keep_above w (Some o)]: [w] kept just above [o], another of the
    caller's windows: raised with it, never under it (a tool window);
    [None]: no more. A displayd without it: Ipc.Remote_error
    (mynos-dchy.83). *)

val raise_window : ?focus:bool -> window -> unit
(** Above the others and, [focus] (the default), with the keys: if the
    focused window is this program's or none is; else its tab in the top
    bar is lit, and the user chooses. *)

val fullscreen : window -> bool -> unit
(** [fullscreen w true]: the window has the whole screen, without the
    desktop, the top bar or its frame; keys and mouse go to it. A
    [Resize] event follows, to the screen's size: answer it with
    {!resize}. [fullscreen w false] gives it its place and size back.
    One window at a time ([Ipc.Remote_error] for a second). *)

val video_layer : window -> x:int -> y:int -> w:int -> h:int -> int option
(** A video layer over the window's rectangle [x, y, w, h] (its own pixels):
    the display controller shows a video's pictures there, scaled and
    converted by it, under the screen (a Pi 5's; mynos-lm9z.11). [Some
    token]: give it to the pictures' maker (mediad), which asks displayd
    for their memory and shows them; the window's own pixels there are not
    seen. Again: the rectangle moved; [w = 0]: the layer gone ([None]).
    [None] where there is no such controller: the window draws the
    pictures itself. *)

val hold_pointer : window -> bool -> unit
(** [hold_pointer w true]: the pointer held for [w], the window with the
    keys (a game that looks round with the mouse): no arrow, and {!Motion}
    events, how far the mouse went, with no edge of the screen, in place of
    [Mouse]. Let go by [false] and whenever the window loses the keys: ask
    again at [Focus true]. The user takes both with Ctrl-Alt-Esc, and a click
    gives them back. [Ipc.Remote_error]: the window has not the keys, or a
    displayd without it. *)

val destroy : window -> unit

val shared_recv : (int -> int -> int -> int -> Gfx.t) option ref
(** How a picture displayd shares is received ([recv ch width pitch
    height]): set by Display_buffers, whose primitive is the runtime's
    after 2.0. None in a program linked for 2.0 (a package built with
    PRIMITIVES=2.0): {!buffers} and {!layer} then give None, and the
    program draws as before; the same code uses them once built for a
    release that has it. *)

val buffers : ?recv:(int -> int -> int -> int -> Gfx.t) -> window -> Gfx.t array option
(** The window's content in buffers displayd gives (display/1's buffers):
    drawn by the program, shown with {!show}, without a copy where the
    display can show them as they are. [recv ch width pitch height]
    receives one (Display_buffers gives it: the system's runtime). None: a
    remote display, or a displayd without them. A resize lets them go. *)

val show : window -> int -> x:int -> y:int -> w:int -> h:int -> unit
(** [show win k ~x ~y ~w ~h]: buffer [k] shown from now on, the rectangle
    what changed since the one shown before; returns once the others are
    the program's to draw in again. *)

type layer = { layer_id : int; layer_window : window; layer_buffers : Gfx.t array }
(** A layer of a window (display/1's layer): a rectangle of the window
    showing a buffer of its own from an offset, over the window's content
    and video, in the order made. *)

val layer : ?recv:(int -> int -> int -> int -> Gfx.t) -> ?count:int -> ?alpha:bool -> window ->
  x:int -> y:int -> w:int -> h:int -> bw:int -> bh:int -> layer option
(** [layer ~recv win ~x ~y ~w ~h ~bw ~bh]: a layer over the rectangle
    [x, y, w, h] of the window's content, its [count] buffers (1 or 2,
    default 2) [bw] x [bh] (rows [stride] apart), white; with [~alpha],
    transparent, their pixels' alpha read (0xAARRGGBB, not
    premultiplied). Not shown until {!layer_show}. [recv] as {!buffers}'s.
    None: a remote display, or a displayd without layers. *)

val layer_show : layer -> int -> ox:int -> oy:int -> ?x:int -> ?y:int -> ?w:int -> ?h:int -> unit -> unit
(** [layer_show l k ~ox ~oy ~x ~y ~w ~h ()]: buffer [k] shown from
    ([ox], [oy]); the rectangle (the buffer's coordinates; none: the
    offset alone) what changed since the buffer shown before. Returns once
    the display reads only what it shows now: the other buffer, and the
    shown one's parts out of view, are the program's to draw in.
    Scrolling: the offset changed. *)

val layer_place : layer -> x:int -> y:int -> w:int -> h:int -> unit
(** The layer's rectangle in its window, from now on (0 wide or high:
    hidden). *)

val layer_drop : layer -> unit
(** The layer gone (its window's going takes it too). *)

val layer_view : ?smooth:bool -> layer -> w:int -> h:int -> unit
(** [layer_view l ~w ~h]: the layer's view in its buffer from its offset
    is [w] x [h] (0, 0: its rectangle's size, as made), scaled to its
    rectangle by the display: the nearest pixel (crisp: an emulator's
    screen drawn at its own size, shown 3 x), or with [~smooth] filtered.
    Where the display controller scales (the Pis' HVS), for nothing. *)

type present_entry =
  | Show_layer of layer * int * int * int * (int * int * int * int) option
      (** [Show_layer (l, k, ox, oy, changed)]: as {!layer_show} *)
  | Place_layer of layer * int * int * int * int
      (** [Place_layer (l, x, y, w, h)]: as {!layer_place} (0 wide or
          high: hidden) *)

val present : ?show:int * (int * int * int * int) option -> window -> present_entry list -> unit
(** [present ~show:(k, changed) win entries]: a frame of the window at
    once: its layers' shows and places (at most 32) and, with [~show],
    its own buffer [k] shown ({!show}'s; [changed] x, y, w, h; None: all
    of it), applied
    together and switched by the display in the same frame; returns once
    the display shows them (one wait for all: what {!show} and
    {!layer_show} each wait for). Its layers only. A displayd before
    request 47 answers an error: use the separate requests. *)

val kernel : (float -> float) -> int array
(** [kernel f]: a scaling kernel for {!layer_kernel}, [f] at 0, 1/8 ..
    15/8 of a source pixel from the centre (a symmetric filter's half;
    1.0 the pixel itself), in 1/256ths. *)

val layer_kernel : layer -> axis:[ `Across | `Down ] -> int array -> unit
(** [layer_kernel l ~axis w]: the layer scaled along [axis] with that
    kernel (16 weights, as {!kernel} makes) in place of {!layer_view}'s
    filter, until the next {!layer_view}. The weights are used as given,
    not made to add up to one: a kernel down narrower than a pixel
    leaves darker gaps between the rows, an old screen's scanlines
    ([kernel (fun x -> exp (-. x *. x /. 0.18))]). Where the display
    controller scales with kernels, for nothing; else displayd does. *)

type timing = Linear | Cubic_bezier of float * float * float * float
            | Steps of int * [ `End | `Start | `None | `Both ] | Ease | Ease_in | Ease_out | Ease_in_out
(** CSS's timing functions *)

type keyframe = { ms : int; pos : (int * int) option; opacity : int option; timing : timing }
(** a segment: [ms] long, ending at [pos] (unchanged if None) and [opacity]
    (0 to 255), with its timing *)

val keyframes : ?layer:layer -> ?delay:int -> ?iterations:float ->
  ?direction:[ `Normal | `Reverse | `Alternate | `Alternate_reverse ] ->
  ?fill:[ `None | `Forwards | `Backwards | `Both ] -> ?notify:bool ->
  ?from_pos:int * int -> ?from_opacity:int -> window -> keyframe list -> unit
(** [keyframes win frames]: a CSS animation of the window (or [~layer])
    run by the display, the program drawing nothing: its segments in
    turn, from [from_pos]/[from_opacity] (the 0% keyframe; else where it
    is), evaluated continuously; [delay] ms (negative: started that long
    ago); [iterations] (fractional allowed; [infinity] or 0.: for ever);
    [direction] and [fill] as CSS's; with [notify], an {!Animation_ended}
    event at its end. Replaces an animation of the same. Returns at once. *)

val animate : ?layer:layer -> ?ms:int -> ?pos:int * int -> ?opacity:int -> window -> unit
(** [animate win ~pos:(x, y) ~opacity ~ms]: the window (or [~layer], one
    of its layers) goes to [pos] (the window: its content's place on the
    screen, as {!move}'s; a layer: its place in the window) and to
    [opacity] (0 to 255), in [ms] milliseconds (default 0: at once),
    eased; the display draws the steps, the program nothing (a slide, a
    fade). Returns at once; another for the same replaces it from where it
    is. Neither [pos] nor [opacity]: nothing. *)

(** {1 The screen as composed: viewers}

    A program may read the whole screen, as the display composed it (a
    screenshot, the display over the network: vncd), and, if it opened
    its viewer with [~input:true], type keys and move the pointer as the
    keyboard and the mouse do. While a viewer is open the top bar says
    SHARED (REMOTE with input). *)

type viewer

val screen_open : ?display:t -> ?input:bool -> unit -> viewer

val changes : ?timeout:float -> viewer -> changes
(** What changed since the last call: the first is the whole screen.
    Waits up to [timeout] seconds (0.: forever, the default; negative:
    not at all), then an empty list. *)

val frame : viewer -> int -> int -> int -> int -> string
(** [frame v x y w h]: the pixels of that rectangle, w x h 32-bit
    little-endian pixels (0xRRGGBB), row after row. *)

val inject_keys : viewer -> string -> unit
(** Keys for the focused window, as the console gives them in raw mode:
    UTF-8, VT100 sequences, releases ([ESC [ code ; 1:3 u]...), scan codes
    ([ESC [ > code k]). *)

val inject_pointer : ?wheel:int -> viewer -> int -> int -> int -> unit
(** [inject_pointer v x y buttons]: the pointer there (screen
    coordinates), these buttons held (1 left, 2 right, 4 middle); [wheel]:
    its notches, positive up. *)

val screen_close : viewer -> unit

(** {1 How things are shown (mynos-e704)}

    Whether the display controller shows a window or layer (an element,
    a plane, scaled by it) or displayd composes it, and why: to see that
    what one expected of the hardware really is so. *)

type how = { what : string; how : string; why : string }
(** [what]: "window" or "layer N"; [how] it is shown; [why] displayd
    composes it ("" if it does not) *)

val how : window -> how list
(** The window, then each of its layers shown. *)

val how_all : viewer -> (int * string * how list) list
(** Every window on the screen (its number, its title, its [how]),
    bottom to top. *)

val backend : ?display:t -> unit -> string * string list * string list
(** The display's backend: its name, what it does in hardware, the
    switches in /home/user that change it. *)

type output = { driven : (int * int) option; name : string; own : (int * int) option; hz : int }
val output : ?display:t -> unit -> output
(** The screen: the mode it is driven at, and its own (from its EDID:
    its name, size and refresh rate in Hz); None where not known. A
    screen driven at another mode than its own shows a scaled picture
    (mynos-1fj6). *)

val physical : ?display:t -> unit -> (int * int) option
(** The screen's picture size in millimetres (width, height), from its
    EDID (mynos-qmih): with the session's size ({!screen_size}), the
    density of its pixels, what text's size can follow. None where it is
    not known: no EDID read there (the PC's firmware's screens), a
    projector or a TV that gives only its aspect ratio, a displayd from
    before. *)

val set_size : ?display:t -> int -> int -> unit
(** [set_size w h]: the screen's size changed while the session runs, its
    windows kept (mynos-scmz.1). [Ipc.Remote_error] with the reason where
    it cannot be: a size the display refuses (the size before kept), a
    screen whose size its firmware or output fixes. *)

val workspaces : ?display:t -> unit -> int * int
(** The workspaces (mynos-3ko8): the current one (from 0) and how many
    there are. *)

val set_workspace : ?display:t -> int -> unit
(** [set_workspace n]: workspace [n] (from 0) the current one: its windows
    shown, the others' programs going on as covered windows'. *)

val set_workspaces : ?display:t -> int -> unit
(** [set_workspaces n]: [n] workspaces (1 to 8); the windows on those gone
    moved to the last one left. *)

val own_pointer : viewer -> string list
(** The viewer draws the pointer itself (a VNC client's cursor): its
    {!frame}s from now on show what the pointer covers instead. The
    pointer's shape, its rows: ['X'] black, ['.'] white, [' ']
    transparent; its hot spot is the top left corner. *)
