(* The display over typed IPC: see display.mli. The service is displayd
   (services/display/displayd.c), which follows the case numbers below. *)

type event =
  | Key of string
  | Mouse of { x : int; y : int; buttons : int }
  | Close
  | Tick
  | Focus of bool
  | Wheel of int
  | Key_up of string
  | Resize of int * int
  | Scan of int
  | Animation_ended of int * int
  | Moved of int * int
  | Motion of { dx : int; dy : int; buttons : int }

type changes = {
  active : bool;
  width : int;
  height : int;
  rects : (int * int * int * int) list;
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
  | Pointer : int * int -> unit request
  | Remote_calls : bool -> unit request
  | Attach_copy : int -> unit request
  | Put : int * ((int * int) * (int * int) * string) list -> unit request
  | Resize_copy : int * int * int -> unit request
  | Wait_idle : int -> bool request
  | Screen_off : unit request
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
  | Popup : (int * int * int) * (int * int) -> int request
  | Frame_shown : int * bool -> unit request
  | Place : int * bool -> (int * int) request
  | Pointer_image : (int * int * int) * ((int * int) * string) -> unit request
  | Raise : int * bool -> unit request
  | Drag : int * bool -> unit request
  | Seat : int * int * int -> unit request
  | Sitter : int request
  | Lock : unit request
  | Next_events : int list * int -> (int * event) request
  | Physical : (int * int) request
  | Keep_above : int * int -> unit request
  | Hold_pointer : int * bool -> unit request

let window_f = Wire.(field "window" int)
let size_codec = Wire.(pair (field "width" int) (field "height" int))
let create_args = Wire.(triple (field "title" string) (field "width" int) (field "height" int))
let damage_args = Wire.(pair (triple window_f (field "x" int) (field "y" int)) size_codec)
let event_args = Wire.(pair window_f (field "timeout_ms" int))
let events_args = Wire.(pair (field "windows" (list int)) (field "timeout_ms" int))
let title_args = Wire.(pair window_f (field "title" string))
let move_args = Wire.(triple window_f (field "x" int) (field "y" int))
let resize_args = Wire.(triple window_f (field "width" int) (field "height" int))
let video_layer_args =
  Wire.(triple window_f (pair (field "x" int) (field "y" int)) (pair (field "width" int) (field "height" int)))
let video_frames_args =
  Wire.(pair (pair (field "token" int) (field "width" int)) (pair (field "height" int) (field "slots" int)))
let video_frames_reply = Wire.(triple (field "pitch" int) (field "frame" int) (field "layout" int))
let video_show_args = Wire.(triple (field "token" int) (field "slot" int) (field "colours" int))
let video_pool_args = Wire.(pair (field "token" int) (field "bytes" int))
let video_show_at_args =
  Wire.(pair (triple (field "token" int) (field "pool" int) (field "y" int))
          (pair (triple (field "cb" int) (field "cr" int) (field "ypitch" int))
             (pair (triple (field "cpitch" int) (field "width" int) (field "height" int)) (field "colours" int))))
let put_args = Wire.(pair window_f
                       (field "tiles" (list (triple (pair (field "x" int) (field "y" int))
                                               size_codec (field "pixels" string)))))
let resizable_args = Wire.(triple window_f (field "min_width" int) (field "min_height" int))
let buffers_reply = Wire.(pair (field "count" int) (field "pitch" int))
let show_args = Wire.(pair (triple window_f (field "buffer" int) (field "x" int))
                        (triple (field "y" int) (field "width" int) (field "height" int)))
let layer_f = Wire.(field "layer" int)
let layer_args =
  Wire.(pair (triple window_f (field "x" int) (field "y" int))
          (pair size_codec
             (pair (pair (field "bwidth" int) (field "bheight" int)) (pair (field "count" int) (field "flags" int)))))
let layer_reply = Wire.(pair layer_f buffers_reply)
let layer_show_args =
  Wire.(pair (triple layer_f (field "buffer" int) (pair (field "ox" int) (field "oy" int)))
          (pair (pair (field "x" int) (field "y" int)) size_codec))
let layer_place_args = Wire.(pair (triple layer_f (field "x" int) (field "y" int)) size_codec)
let layer_view_args = Wire.(pair (pair layer_f (field "width" int)) (pair (field "height" int) (field "filter" int)))
let how_item = Wire.(triple (field "what" string) (field "how" string) (field "why" string))
let how_r = Wire.list how_item
let how_all_r = Wire.(list (pair (pair window_f (field "title" string)) (field "items" (list how_item))))
let backend_r = Wire.(pair (pair (field "name" string) (field "can" (list string))) (field "switches" (list string)))
let physical_r = Wire.(pair (field "width_mm" int) (field "height_mm" int))
let output_r = Wire.(pair (field "driven" size_codec) (triple (field "name" string) (field "own" size_codec) (field "hz" int)))
let workspaces_r = Wire.(pair (field "current" int) (field "count" int))
let layer_kernel_args = Wire.(pair (pair layer_f (field "axis" int)) (field "weights" (list int)))
let kf_start = Wire.(pair (triple (field "x" int) (field "y" int) (field "opacity" int)) (field "flags" int))
let kf_segment =
  Wire.(pair (triple (field "ms" int) (field "x" int) (field "y" int))
          (pair (pair (field "opacity" int) (field "flags" int))
             (triple (field "timing" int) (pair (field "a" int) (field "b" int)) (pair (field "c" int) (field "d" int)))))
let keyframes_args =
  Wire.(pair (triple window_f layer_f (field "delay" int))
          (pair (triple (field "iterations" int) (field "direction" int) (field "fill" int))
             (pair (pair (field "notify" int) kf_start) (field "segments" (list kf_segment)))))
let present_entry =
  Wire.(pair (triple layer_f (field "kind" int) (field "buffer" int))
          (pair (pair (field "ox" int) (field "oy" int)) (pair (pair (field "x" int) (field "y" int)) size_codec)))
let present_args =
  Wire.(pair (triple window_f (field "show" int) (triple (field "x" int) (field "y" int) size_codec))
          (field "entries" (list present_entry)))
let animate_args =
  Wire.(pair (triple window_f layer_f (field "ms" int))
          (pair (pair (field "x" int) (field "y" int)) (pair (field "opacity" int) (field "flags" int))))

let event_codec =
  Wire.(variant [
      case ~name:"key" 0 string (fun s -> Key s) (function Key s -> Some s | _ -> None);
      case ~name:"mouse" 1 (triple (field "x" int) (field "y" int) (field "buttons" int))
        (fun (x, y, buttons) -> Mouse { x; y; buttons })
        (function Mouse { x; y; buttons } -> Some (x, y, buttons) | _ -> None);
      case ~name:"close" 2 unit (fun () -> Close) (function Close -> Some () | _ -> None);
      case ~name:"tick" 3 unit (fun () -> Tick) (function Tick -> Some () | _ -> None);
      case ~name:"focus" 4 bool (fun b -> Focus b) (function Focus b -> Some b | _ -> None);
      case ~name:"wheel" 5 int (fun n -> Wheel n) (function Wheel n -> Some n | _ -> None);
      case ~name:"key_up" 6 string (fun s -> Key_up s) (function Key_up s -> Some s | _ -> None);
      case ~name:"resize" 7 size_codec (fun (w, h) -> Resize (w, h))
        (function Resize (w, h) -> Some (w, h) | _ -> None);
      case ~name:"scan" 8 int (fun c -> Scan c) (function Scan c -> Some c | _ -> None);
      case ~name:"animation_ended" 9 (pair (field "layer" int) (field "iterations" int))
        (fun (l, i) -> Animation_ended (l, i)) (function Animation_ended (l, i) -> Some (l, i) | _ -> None);
      case ~name:"moved" 10 (pair (field "x" int) (field "y" int))
        (fun (x, y) -> Moved (x, y)) (function Moved (x, y) -> Some (x, y) | _ -> None);
      case ~name:"motion" 11 (triple (field "dx" int) (field "dy" int) (field "buttons" int))
        (fun (dx, dy, buttons) -> Motion { dx; dy; buttons })
        (function Motion { dx; dy; buttons } -> Some (dx, dy, buttons) | _ -> None) ])

let on_args = Wire.(pair window_f (field "on" bool))
let popup_args = Wire.(pair (triple window_f (field "x" int) (field "y" int)) size_codec)
let place_r = Wire.(pair (field "x" int) (field "y" int))
let pointer_image_args =
  Wire.(pair (triple window_f (field "x" int) (field "y" int)) (pair size_codec (field "pixels" string)))
let raise_args = Wire.(pair window_f (field "focus" bool))
let keep_above_args = Wire.(pair window_f (field "over" int))
let drag_args = Wire.(pair window_f (field "resize" bool))

let raw_keys_args = Wire.(pair window_f (field "on" bool))
let fullscreen_args = Wire.(pair window_f (field "on" bool))
let viewer_f = Wire.(field "viewer" int)
let rect_codec = Wire.(pair (pair (field "x" int) (field "y" int)) size_codec)
let changes_codec =
  Wire.(conv (fun c -> ((c.active, c.width, c.height), List.map (fun (x, y, w, h) -> ((x, y), (w, h))) c.rects))
          (fun ((active, width, height), rs) ->
             { active; width; height; rects = List.map (fun ((x, y), (w, h)) -> (x, y, w, h)) rs })
          (pair (triple (field "active" bool) (field "width" int) (field "height" int))
             (field "rects" (list rect_codec))))
let changes_args = Wire.(pair viewer_f (field "timeout_ms" int))
let frame_args = Wire.(pair viewer_f rect_codec)
let inject_keys_args = Wire.(pair viewer_f (field "keys" string))
let inject_pointer_args =
  Wire.(pair (triple viewer_f (field "x" int) (field "y" int))
          (pair (field "buttons" int) (field "wheel" int)))

let seat_args = Wire.(triple (field "port" int) (field "width" int) (field "height" int))

module Protocol = struct
  let id = "display/1"
  let summary =
    "The display (displayd, in C): the graphical session, windows (their \
     pixels shared with it, or copied, from another machine), their events."
  let requests = Ipc.[
      request ~safe:true 0 "info" "The screen's size, in pixels." Wire.unit size_codec;
      request 1 "create" "A window, of this size (its content): its number. It shows once attached."
        create_args Wire.int;
      request 2 "attach"
        "Give a window its pixels: the same connection then carries a shared message \
         of width x height 32-bit pixels (0xRRGGBB), which stays shared with the display."
        window_f Wire.unit;
      request 3 "damage" "A part of the window's pixels changed: it is shown again."
        damage_args Wire.unit;
      request 4 "next_event"
        "The window's next event: keys (UTF-8, VT100 sequences for the others) and \
         their releases (key_up: the same text), the \
         mouse in the window (buttons: 1 left, 2 right, 4 middle), close, focus, the \
         wheel over it (its notches, positive towards the user: down), resize (the size \
         the user asked for: answer with resize), scan (a key's scan code, set 1: \
         0x80 on its release, 0xE000 + the grey keys', after raw_keys), moved (where its \
         content is on the screen, after place); tick when none \
         came within timeout_ms (0: wait forever; negative: do not wait). Waits."
        event_args event_codec;
      request 5 "destroy" "Close a window." window_f Wire.unit;
      request 6 "set_title" "A window's title." title_args Wire.unit;
      request 7 "start" "Start the graphical session: the screen leaves text mode."
        Wire.unit Wire.unit;
      request 8 "wait_session" "Wait until the graphical session ends. Waits."
        Wire.unit Wire.unit;
      request 9 "stop" "End the graphical session: windows get close, text mode is back."
        Wire.unit Wire.unit;
      request 10 "move" "Move a window (its content's top left corner)." move_args Wire.unit;
      request 11 "resize"
        "A window's new size: the same connection then carries a shared message of its \
         pixels, as attach does, which replaces the old one."
        resize_args Wire.unit;
      request 12 "resizable"
        "Let the user resize a window (a grip, a double click on the title to maximize), \
         down to this size; 0: not resizable."
        resizable_args Wire.unit;
      request 13 "start_at"
        "Start the graphical session with the screen at this size (from 800x600, a width \
         multiple of 8, within the video memory)."
        Wire.(pair (field "width" int) (field "height" int)) Wire.unit;
      request ~safe:true 14 "sizes"
        "The usual screen sizes the video memory holds (start_at takes others too)."
        Wire.unit Wire.(list (pair (field "width" int) (field "height" int)));
      request 15 "raw_keys"
        "A window's keys as they are too: a scan event for every key pressed, repeated \
         and released, Shift, Ctrl and Alt alone included (an emulator's keyboard)."
        raw_keys_args Wire.unit;
      request 16 "screen_open"
        "A viewer of the screen as composed (a screenshot, vncd): its number. With input, \
         it may also type keys and move the pointer (only vncd, started by a person). While one is open the top bar says \
         SHARED (REMOTE with input). Its first changes is the whole screen."
        (Wire.field "input" Wire.bool) Wire.int;
      request 17 "changes"
        "What the screen changed since the viewer's last changes: the session (active), the \
         screen's size, the rectangles composed again (none within timeout_ms; 0: wait \
         forever; negative: do not wait). Waits."
        changes_args changes_codec;
      request 18 "frame"
        "The pixels of a rectangle of the screen, as composed: width x height 32-bit \
         little-endian pixels, 0xRRGGBB, row after row."
        frame_args Wire.string;
      request 19 "inject_keys"
        "Keys for the focused window, as the console gives them in raw mode: UTF-8, VT100 \
         sequences, releases (ESC [ n ; 1:3 u...), scan codes (ESC [ > code k). A viewer \
         opened with input only."
        inject_keys_args Wire.unit;
      request 20 "inject_pointer"
        "The pointer at x, y on the screen, its buttons (1 left, 2 right, 4 middle), the \
         wheel's notches (positive: up). A viewer opened with input only."
        inject_pointer_args Wire.unit;
      request 21 "screen_close" "Close a viewer." viewer_f Wire.unit;
      request 22 "own_pointer"
        "The viewer draws the pointer itself (a VNC client's cursor): its frames from now on \
         show what the pointer covers instead. The pointer's shape: rows of X (black), . \
         (white), space (transparent); its hot spot is the top left corner."
        viewer_f Wire.(pair size_codec (field "rows" (list string)));
      request 23 "fullscreen"
        "A window has the whole screen (on), or its place back: no desktop, no top bar, no \
         frame; the keys and the mouse go to it. It gets a resize event to the screen's \
         size (or its old one), to answer with resize. One window at a time."
        fullscreen_args Wire.unit;
      request 24 "pointer"
        "The pointer's shape over the window's content: 0 an arrow, 1 a hand (a link), 2 a \
         text I-beam, 3 none (the window shows one of its own)."
        Wire.(pair (field "window" int) (field "shape" int)) Wire.unit;
      request 25 "remote_calls"
        "This machine's services are being called from another machine (on), or no longer: \
         the top bar says IPC while it is on and the caller (ipcd) runs."
        Wire.(field "on" bool) Wire.unit;
      request 26 "attach_copy"
        "Give a window pixels that displayd keeps, white, instead of shared ones: for a \
         program of another machine (no shared memory), which sends them with put."
        window_f Wire.unit;
      request 27 "put"
        "Rectangles of an attach_copy window's pixels: width x height 32-bit little-endian \
         pixels, 0xRRGGBB, row after row; shown at once."
        put_args Wire.unit;
      request 28 "resize_copy"
        "An attach_copy window's new size: its pixels white again, to put."
        resize_args Wire.unit;
      request 29 "wait_idle"
        "Wait until no key was pressed and the pointer did not move for so many seconds (a \
         window with the whole screen counts as somebody there): true; false if the session \
         ended, or another program waits instead (one at a time). Waits."
        Wire.(field "seconds" int) Wire.bool;
      request 30 "screen_off"
        "The screen off, until a key, the pointer or the wheel (which goes where it would \
         have gone)."
        Wire.unit Wire.unit;
      request 31 "video_layer"
        "A rectangle of the window (its own pixels) shown from pictures the display controller \
         scales and converts (a Pi 5's), under the screen: what the window draws there is \
         replaced. A token, for who makes the pictures (video_frames, video_show); again: the \
         rectangle moved; width 0: no layer. Refused where there is no such controller, or \
         none free: the window draws the pictures itself."
        video_layer_args Wire.int;
      request 32 "video_frames"
        "Memory for slots pictures of width x height, YUV 4:2:0, frame bytes each, laid out as \
         the controller reads them: layout 0, three planes (Y, then Cb, then Cr, Y's rows pitch \
         bytes apart, the others' pitch / 2); layout 1, NV12 (Y, then from the next 4 KB Cb and \
         Cr interleaved, both pitch bytes a row). The same connection then carries it, a shared message. \
         Written, then shown with video_show; the processor's caches cleaned first (the \
         controller reads the memory)."
        video_frames_args video_frames_reply;
      request 33 "video_show"
        "The layer shows that picture, from the next frame of the screen; its colours: 0 BT.601, \
         1 BT.709, 2 BT.2020, + 3 for the full range (else the studio's, 16-235)."
        video_show_args Wire.unit;
      request 34 "video_pool"
        "Memory of the layer's that the decoder writes its pictures into, shown where they are \
         (video_show_at): no copy. Its number (up to 4 a video), then the same connection carries \
         it, a shared message, zeroed. Layout 0 only (three planes); refused elsewhere."
        video_pool_args Wire.int;
      request 35 "video_show_at"
        "The layer shows the picture in that pool: its Y, Cb and Cr planes at those offsets, Y's \
         rows ypitch bytes apart, Cb's and Cr's cpitch, width x height; its colours as \
         video_show's. The processor's caches cleaned first."
        video_show_at_args Wire.unit;
      request 36 "screen_on"
        "The screen on again (a laptop's lid opened: acpid)."
        Wire.unit Wire.unit;
      request 37 "brightness"
        "The backlight a step brighter (1) or dimmer (-1), 10% each (never under 5%): its level in percent. An error where displayd drives none (a laptop's brightness keys: acpid)."
        Wire.(field "step" int) Wire.int;
      request 38 "buffers"
        "Buffers for a window's content, which the display reads where it can show them as they are: count of them, each width x height 32-bit pixels (0xRRGGBB), rows pitch pixels apart. The same connection then carries them, shared messages, white. Drawn by the program, shown with show; a window's resize lets them go (asked again)."
        window_f buffers_reply;
      request 39 "show"
        "The window shows that buffer from now on; the rectangle is what changed since the buffer shown before (the whole window the first time). The answer comes once the display reads the other buffers no more: then they are the program's to draw in."
        show_args Wire.unit;
      request 40 "layer"
        "A layer of the window: its rectangle x, y, width x height (of its content; 0 wide or high: hidden) shows a buffer of its own, bwidth x bheight, from an offset (layer_show): scrolling is the offset changed. Over the window's content and its video, in the order made. count buffers (1 or 2), 32-bit pixels, rows pitch pixels apart, then on the same connection, shared messages: white, or, flags 1 (its pixels' alpha read: 0xAARRGGBB, not premultiplied), transparent. Shown by the display where it can as they are; it goes with its window."
        layer_args layer_reply;
      request 41 "layer_show"
        "The layer shows that buffer from (ox, oy) from now on; the rectangle (the buffer's coordinates) is what changed since the buffer shown before. The answer comes once the display reads only what it shows now: the other buffer, and the shown one's parts out of view, are the program's to draw in."
        layer_show_args Wire.unit;
      request 42 "layer_place"
        "The layer's rectangle in its window, from now on (within its buffer from its offset)."
        layer_place_args Wire.unit;
      request 43 "layer_drop"
        "The layer gone, its buffers with it."
        layer_f Wire.unit;
      request 44 "animate"
        "The window (layer 0: its content's place on the screen, as move's) or one of its layers (its place in the window) goes to x, y (flags 1) and to that opacity, 0 to 255 (flags 2), in ms milliseconds (0: at once), eased, drawn by the display without the program: a slide, a fade. Another of the same replaces it from where it is. Answered at once."
        animate_args Wire.unit;
      request 45 "layer_view"
        "The layer's view in its buffer, from its offset, width x height (0: its rectangle's size), scaled to its rectangle: filter 0 the nearest pixel (crisp: pixel art, an emulator's screen), 1 smooth. The display scales it where it can, else displayd does."
        layer_view_args Wire.unit;
      request 46 "keyframes"
        "A CSS animation run by the display: the window (layer 0) or one of its layers goes through segments in turn, each ms long, ending at x, y (flags 1) and opacity (flags 2), its timing 0 linear, 1 cubic-bezier(a, b, c, d in thousandths), 2 steps(a; b: 0 jump-end, 1 jump-start, 2 jump-none, 3 jump-both), 3 ease, 4 ease-in, 5 ease-out, 6 ease-in-out; from the 0% values given (flags), else where it is. delay ms (negative: started that long ago); iterations in thousandths (0: infinite); direction 0 normal, 1 reverse, 2 alternate, 3 alternate-reverse; fill 0 none, 1 forwards, 2 backwards, 3 both; notify: an animation_ended event at its end. Another keyframes or animate for the same replaces it. Answered at once."
        keyframes_args Wire.unit;
      request 47 "present"
        "A frame of the window at once: its layers' entries (kind 0: shows that buffer from (ox, oy), the rectangle what changed in it; kind 1: placed at x, y, width x height, 0 wide or high hidden) and, show 0 or more, the window's own buffer shown (the rectangle what changed; 0 wide or high: all of it). Applied together, the display's list written once: the answer once the display shows them (as show's and layer_show's). At most 32 entries."
        present_args Wire.unit;
      request 48 "layer_kernel"
        "The layer's scaling filter along an axis (0 across, 1 down), in place of layer_view's: a symmetric kernel, 16 weights in 1/256ths, its values at 0, 1/8, 2/8 ... 15/8 of a source pixel from its centre (0 from 2 on). They need not add up to 256: a kernel narrower than a pixel leaves darker gaps between the pixels (an old screen's scanlines). layer_view sets both axes back to its filter. The display scales with it where it can, else displayd does."
        layer_kernel_args Wire.unit;
      request ~safe:true 49 "how"
        "How the window and each of its layers are shown: by the display controller (an element, a plane, scaled by it) or composed by displayd, and why when displayd composes it."
        window_f how_r;
      request ~safe:true 50 "how_all"
        "how, for every window on the screen, bottom to top: through a viewer (screen_open)."
        viewer_f how_all_r;
      request ~safe:true 51 "backend"
        "The display's backend: its name, what it does in hardware, and the switches (/etc/drivers) that change it."
        Wire.unit backend_r;
      request ~safe:true 52 "output"
        "The screen: the mode it is driven at, and its own (from its EDID: its name, its size, its refresh in Hz); 0 x 0 where not known. A screen driven at another mode than its own shows a scaled, perhaps distorted, picture."
        Wire.unit output_r;
      request 53 "set_size"
        "The screen's size changed while the session runs, its windows kept (moved inside it; a maximized or fullscreen window resized to it, its program told). From 800x600, a width multiple of 8, within the video memory; refused where the firmware or the output's mode fixes the size."
        Wire.(pair (field "width" int) (field "height" int)) Wire.unit;
      request ~safe:true 54 "workspaces"
        "The workspaces: the current one (from 0) and how many there are. Each window is on one; the current one's are shown, the others' programs go on as covered windows'."
        Wire.unit workspaces_r;
      request 55 "set_workspace"
        "Workspace n (from 0) the current one: its windows shown, its focus back."
        Wire.(field "workspace" int) Wire.unit;
      request 56 "set_workspaces"
        "How many workspaces (1 to 8); the windows on those gone moved to the last one left."
        Wire.(field "count" int) Wire.unit;
      request 57 "popup"
        "A window for a menu, a tooltip, a list that drops down: no frame, no place in the bar, \
         never the focus (the keys go where they went). It belongs to the window given: above \
         it, at x, y in its pixels, from its content's corner (anywhere on the screen), moving \
         with it, as large, gone with it; window 0: to none, at x, y on the screen. Its number: \
         then as a window's (attach, next_event, move, resize, destroy). Over it the pointer is \
         told as place's windows are. A press in no window of the program is told to the topmost \
         popup as well, and what follows until the button is let go (x, y outside it): a menu \
         closes."
        popup_args Wire.int;
      request 58 "window_frame"
        "A window's frame (its title bar, its border), or none: a program that draws its own \
         (drag)."
        on_args Wire.unit;
      request 59 "place"
        "Where the window's content is on the screen; and, on, a moved event from now on each \
         time it changes. Such a window is told of the pointer whenever it is over it, focused \
         or not, and of all it does while a button pressed in it is held, wherever it goes."
        on_args place_r;
      request 60 "pointer_image"
        "The pointer over the window's content is this picture, x, y its hot spot: width x \
         height (64 at most, 0: none) 32-bit little-endian pixels, 0xAARRGGBB, premultiplied, \
         row after row. With the whole screen too. pointer goes back to a shape."
        pointer_image_args Wire.unit;
      request 61 "raise"
        "The window above the others and, focus, the keys to it: when the focused window is the \
         caller's too, or none is. Else the keys stay with the program the user is in, and the \
         window's tab in the bar is lit until it is chosen."
        raise_args Wire.unit;
      request 62 "drag"
        "The user drags the window from where the pointer is (resize: its corner), as by its \
         title or its grip: a press in a part of the window that the program draws as its title. \
         Nothing if no button is held."
        drag_args Wire.unit;
      request 63 "seat"
        "A session in memory (displayd -m) shown by the displayd at that port, whose screen has that size: \
         as a window that has all of it. The main displayd's gate asks it."
        seat_args Wire.unit;
      request ~safe:true 64 "sitter"
        "Who sits at the screen: a user's number; 0 if there is no graphical session, -1 while it asks \
         who is there. For the microphone and the camera."
        Wire.unit Wire.int;
      request 65 "lock"
        "The next key, or the pointer moved, finds the gate, which asks the password: the \
         screensaver's. Nothing where the first user has none. From another user's desktop at \
         the screen (its menu's Switch user): the gate at once."
        Wire.unit Wire.unit;
      request 66 "next_events"
        "next_event over several of the caller's windows (1 to 16), the first's queue first: whose \
         event it is, and the event. A program with a second window (Gui's) waits on them all."
        events_args Wire.(pair (field "window" int) (field "event" event_codec));
      request ~safe:true 67 "physical"
        "The screen's picture size in millimetres, from its EDID (its first detailed timing, else its \
         size in centimetres); 0 x 0 where not known (no EDID read here, a projector, a TV giving only \
         its aspect ratio). With the session's size, its pixels' density: what text's size follows."
        Wire.unit physical_r;
      request 68 "keep_above"
        "Keep a window just above another of the caller's (over; 0: no more): raised with it, never \
         under it; still focused, moved and closed as any (a tool window: an effect's controls above \
         the program playing)."
        keep_above_args Wire.unit;
      request 69 "hold_pointer"
        "Hold the pointer for a window, the one with the keys (a game that looks round with the \
         mouse): no arrow, and motion events, how far the mouse went, with no edge, in place of \
         mouse's. Let go by on false, and whenever the window loses the keys (its focus event \
         says so: ask again when they are back); Ctrl-Alt-Esc takes them."
        on_args Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Info -> case 0
    | Create (t, x, y) -> case 1; Wire.write w create_args (t, x, y)
    | Attach i -> case 2; Wire.write w window_f i
    | Damage (i, x, y, dw, dh) -> case 3; Wire.write w damage_args ((i, x, y), (dw, dh))
    | Next_event (i, t) -> case 4; Wire.write w event_args (i, t)
    | Destroy i -> case 5; Wire.write w window_f i
    | Set_title (i, t) -> case 6; Wire.write w title_args (i, t)
    | Start -> case 7
    | Wait_session -> case 8
    | Stop -> case 9
    | Move (i, x, y) -> case 10; Wire.write w move_args (i, x, y)
    | Resize_to (i, x, y) -> case 11; Wire.write w resize_args (i, x, y)
    | Resizable (i, x, y) -> case 12; Wire.write w resizable_args (i, x, y)
    | Start_at (x, y) -> case 13; Wire.write w Wire.(pair (field "width" int) (field "height" int)) (x, y)
    | Sizes -> case 14
    | Raw_keys (i, b) -> case 15; Wire.write w raw_keys_args (i, b)
    | Screen_open b -> case 16; Wire.write w Wire.bool b
    | Changes (v, t) -> case 17; Wire.write w changes_args (v, t)
    | Frame (v, x, y, fw, fh) -> case 18; Wire.write w frame_args (v, ((x, y), (fw, fh)))
    | Inject_keys (v, k) -> case 19; Wire.write w inject_keys_args (v, k)
    | Inject_pointer (v, x, y, b, z) -> case 20; Wire.write w inject_pointer_args ((v, x, y), (b, z))
    | Screen_close v -> case 21; Wire.write w viewer_f v
    | Own_pointer v -> case 22; Wire.write w viewer_f v
    | Fullscreen (i, b) -> case 23; Wire.write w fullscreen_args (i, b)
    | Pointer (wid, k) -> case 24; Wire.write w Wire.(pair (field "window" int) (field "shape" int)) (wid, k)
    | Remote_calls b -> case 25; Wire.write w Wire.(field "on" bool) b
    | Attach_copy i -> case 26; Wire.write w window_f i
    | Put (i, l) -> case 27; Wire.write w put_args (i, l)
    | Resize_copy (i, x, y) -> case 28; Wire.write w resize_args (i, x, y)
    | Wait_idle s -> case 29; Wire.write w Wire.(field "seconds" int) s
    | Screen_off -> case 30
    | Video_layer (i, xy, wh) -> case 31; Wire.write w video_layer_args (i, xy, wh)
    | Video_frames (a, b) -> case 32; Wire.write w video_frames_args (a, b)
    | Video_show (t, k, c) -> case 33; Wire.write w video_show_args (t, k, c)
    | Video_pool (a, b) -> case 34; Wire.write w video_pool_args (a, b)
    | Video_show_at (a, b) -> case 35; Wire.write w video_show_at_args (a, b)
    | Screen_on -> case 36
    | Brightness n -> case 37; Wire.write w Wire.(field "step" int) n
    | Buffers i -> case 38; Wire.write w window_f i
    | Show (a, b) -> case 39; Wire.write w show_args (a, b)
    | Layer (a, b) -> case 40; Wire.write w layer_args (a, b)
    | Layer_show (a, b) -> case 41; Wire.write w layer_show_args (a, b)
    | Layer_place (a, b) -> case 42; Wire.write w layer_place_args (a, b)
    | Layer_drop l -> case 43; Wire.write w layer_f l
    | Animate (a, b) -> case 44; Wire.write w animate_args (a, b)
    | Layer_view (a, b) -> case 45; Wire.write w layer_view_args (a, b)
    | Keyframes (a, b) -> case 46; Wire.write w keyframes_args (a, b)
    | Present (a, b) -> case 47; Wire.write w present_args (a, b)
    | Layer_kernel (a, b) -> case 48; Wire.write w layer_kernel_args (a, b)
    | How i -> case 49; Wire.write w window_f i
    | How_all v -> case 50; Wire.write w viewer_f v
    | Backend -> case 51
    | Output -> case 52
    | Set_size (x, y) -> case 53; Wire.write w Wire.(pair (field "width" int) (field "height" int)) (x, y)
    | Workspaces -> case 54
    | Set_workspace n -> case 55; Wire.write w Wire.(field "workspace" int) n
    | Set_workspaces n -> case 56; Wire.write w Wire.(field "count" int) n
    | Popup (a, b) -> case 57; Wire.write w popup_args (a, b)
    | Frame_shown (i, b) -> case 58; Wire.write w on_args (i, b)
    | Place (i, b) -> case 59; Wire.write w on_args (i, b)
    | Pointer_image (a, b) -> case 60; Wire.write w pointer_image_args (a, b)
    | Raise (i, b) -> case 61; Wire.write w raise_args (i, b)
    | Drag (i, b) -> case 62; Wire.write w drag_args (i, b)
    | Seat (p, a, b) -> case 63; Wire.write w seat_args (p, a, b)
    | Sitter -> case 64; Wire.write w Wire.unit ()
    | Lock -> case 65; Wire.write w Wire.unit ()
    | Next_events (ws, t) -> case 66; Wire.write w events_args (ws, t)
    | Physical -> case 67
    | Keep_above (i, o) -> case 68; Wire.write w keep_above_args (i, o)
    | Hold_pointer (i, b) -> case 69; Wire.write w on_args (i, b)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Info
    | 1 -> let t, x, y = Wire.read r create_args in Request (Create (t, x, y))
    | 2 -> Request (Attach (Wire.read r window_f))
    | 3 -> let (i, x, y), (dw, dh) = Wire.read r damage_args in Request (Damage (i, x, y, dw, dh))
    | 4 -> let i, t = Wire.read r event_args in Request (Next_event (i, t))
    | 5 -> Request (Destroy (Wire.read r window_f))
    | 6 -> let i, t = Wire.read r title_args in Request (Set_title (i, t))
    | 7 -> Request Start
    | 8 -> Request Wait_session
    | 9 -> Request Stop
    | 10 -> let i, x, y = Wire.read r move_args in Request (Move (i, x, y))
    | 11 -> let i, x, y = Wire.read r resize_args in Request (Resize_to (i, x, y))
    | 12 -> let i, x, y = Wire.read r resizable_args in Request (Resizable (i, x, y))
    | 13 -> let x, y = Wire.read r Wire.(pair (field "width" int) (field "height" int)) in
      Request (Start_at (x, y))
    | 14 -> Request Sizes
    | 15 -> let i, b = Wire.read r raw_keys_args in Request (Raw_keys (i, b))
    | 16 -> Request (Screen_open (Wire.read r Wire.bool))
    | 17 -> let v, t = Wire.read r changes_args in Request (Changes (v, t))
    | 18 -> let v, ((x, y), (fw, fh)) = Wire.read r frame_args in Request (Frame (v, x, y, fw, fh))
    | 19 -> let v, k = Wire.read r inject_keys_args in Request (Inject_keys (v, k))
    | 20 -> let (v, x, y), (b, z) = Wire.read r inject_pointer_args in
      Request (Inject_pointer (v, x, y, b, z))
    | 21 -> Request (Screen_close (Wire.read r viewer_f))
    | 22 -> Request (Own_pointer (Wire.read r viewer_f))
    | 23 -> let i, b = Wire.read r fullscreen_args in Request (Fullscreen (i, b))
    | 24 -> let w, k = Wire.read r Wire.(pair (field "window" int) (field "shape" int)) in Request (Pointer (w, k))
    | 25 -> Request (Remote_calls (Wire.read r Wire.(field "on" bool)))
    | 26 -> Request (Attach_copy (Wire.read r window_f))
    | 27 -> let i, l = Wire.read r put_args in Request (Put (i, l))
    | 28 -> let i, x, y = Wire.read r resize_args in Request (Resize_copy (i, x, y))
    | 29 -> Request (Wait_idle (Wire.read r Wire.(field "seconds" int)))
    | 30 -> Request Screen_off
    | 31 -> let i, xy, wh = Wire.read r video_layer_args in Request (Video_layer (i, xy, wh))
    | 32 -> let a, b = Wire.read r video_frames_args in Request (Video_frames (a, b))
    | 33 -> let t, k, c = Wire.read r video_show_args in Request (Video_show (t, k, c))
    | 34 -> let a, b = Wire.read r video_pool_args in Request (Video_pool (a, b))
    | 35 -> let a, b = Wire.read r video_show_at_args in Request (Video_show_at (a, b))
    | 36 -> Request Screen_on
    | 37 -> Request (Brightness (Wire.read r Wire.(field "step" int)))
    | 38 -> Request (Buffers (Wire.read r window_f))
    | 39 -> let a, b = Wire.read r show_args in Request (Show (a, b))
    | 40 -> let a, b = Wire.read r layer_args in Request (Layer (a, b))
    | 41 -> let a, b = Wire.read r layer_show_args in Request (Layer_show (a, b))
    | 42 -> let a, b = Wire.read r layer_place_args in Request (Layer_place (a, b))
    | 43 -> Request (Layer_drop (Wire.read r layer_f))
    | 44 -> let a, b = Wire.read r animate_args in Request (Animate (a, b))
    | 45 -> let a, b = Wire.read r layer_view_args in Request (Layer_view (a, b))
    | 46 -> let a, b = Wire.read r keyframes_args in Request (Keyframes (a, b))
    | 47 -> let a, b = Wire.read r present_args in Request (Present (a, b))
    | 48 -> let a, b = Wire.read r layer_kernel_args in Request (Layer_kernel (a, b))
    | 49 -> Request (How (Wire.read r window_f))
    | 50 -> Request (How_all (Wire.read r viewer_f))
    | 51 -> Request Backend
    | 52 -> Request Output
    | 53 -> let x, y = Wire.read r Wire.(pair (field "width" int) (field "height" int)) in Request (Set_size (x, y))
    | 54 -> Request Workspaces
    | 55 -> Request (Set_workspace (Wire.read r Wire.(field "workspace" int)))
    | 56 -> Request (Set_workspaces (Wire.read r Wire.(field "count" int)))
    | 57 -> let a, b = Wire.read r popup_args in Request (Popup (a, b))
    | 58 -> let i, b = Wire.read r on_args in Request (Frame_shown (i, b))
    | 59 -> let i, b = Wire.read r on_args in Request (Place (i, b))
    | 60 -> let a, b = Wire.read r pointer_image_args in Request (Pointer_image (a, b))
    | 61 -> let i, b = Wire.read r raise_args in Request (Raise (i, b))
    | 62 -> let i, b = Wire.read r drag_args in Request (Drag (i, b))
    | 63 -> let p, a, b = Wire.read r seat_args in Request (Seat (p, a, b))
    | 64 -> Wire.read r Wire.unit; Request Sitter
    | 65 -> Wire.read r Wire.unit; Request Lock
    | 66 -> let ws, t = Wire.read r events_args in Request (Next_events (ws, t))
    | 67 -> Request Physical
    | 68 -> let i, o = Wire.read r keep_above_args in Request (Keep_above (i, o))
    | 69 -> let i, b = Wire.read r on_args in Request (Hold_pointer (i, b))
    | n -> raise (Wire.Error (Printf.sprintf "display: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Info -> size_codec
    | Create _ -> Wire.int
    | Next_event _ -> event_codec
    | Attach _ -> Wire.unit
    | Damage _ -> Wire.unit
    | Destroy _ -> Wire.unit
    | Set_title _ -> Wire.unit
    | Start -> Wire.unit
    | Wait_session -> Wire.unit
    | Stop -> Wire.unit
    | Move _ -> Wire.unit
    | Resize_to _ -> Wire.unit
    | Resizable _ -> Wire.unit
    | Start_at _ -> Wire.unit
    | Sizes -> Wire.(list (pair (field "width" int) (field "height" int)))
    | Raw_keys _ -> Wire.unit
    | Screen_open _ -> Wire.int
    | Changes _ -> changes_codec
    | Frame _ -> Wire.string
    | Inject_keys _ -> Wire.unit
    | Inject_pointer _ -> Wire.unit
    | Screen_close _ -> Wire.unit
    | Own_pointer _ -> Wire.(pair size_codec (field "rows" (list string)))
    | Fullscreen _ -> Wire.unit
    | Pointer _ -> Wire.unit
    | Remote_calls _ -> Wire.unit
    | Attach_copy _ -> Wire.unit
    | Put _ -> Wire.unit
    | Resize_copy _ -> Wire.unit
    | Wait_idle _ -> Wire.bool
    | Screen_off -> Wire.unit
    | Video_layer _ -> Wire.int
    | Video_frames _ -> video_frames_reply
    | Video_show _ -> Wire.unit
    | Video_pool _ -> Wire.int
    | Video_show_at _ -> Wire.unit
    | Screen_on -> Wire.unit
    | Brightness _ -> Wire.int
    | Buffers _ -> buffers_reply
    | Show _ -> Wire.unit
    | Layer _ -> layer_reply
    | Layer_show _ -> Wire.unit
    | Layer_place _ -> Wire.unit
    | Layer_drop _ -> Wire.unit
    | Animate _ -> Wire.unit
    | Layer_view _ -> Wire.unit
    | Keyframes _ -> Wire.unit
    | Present _ -> Wire.unit
    | Layer_kernel _ -> Wire.unit
    | How _ -> how_r
    | How_all _ -> how_all_r
    | Backend -> backend_r
    | Output -> output_r
    | Set_size _ -> Wire.unit
    | Workspaces -> workspaces_r
    | Set_workspace _ -> Wire.unit
    | Set_workspaces _ -> Wire.unit
    | Popup _ -> Wire.int
    | Frame_shown _ -> Wire.unit
    | Place _ -> place_r
    | Pointer_image _ -> Wire.unit
    | Raise _ -> Wire.unit
    | Drag _ -> Wire.unit
    | Seat _ -> Wire.unit
    | Sitter -> Wire.int
    | Lock -> Wire.unit
    | Next_events _ -> Wire.(pair (field "window" int) (field "event" event_codec))
    | Physical -> physical_r
    | Keep_above _ -> Wire.unit
    | Hold_pointer _ -> Wire.unit
end

module I = Ipc.Make (Protocol)

let window_requests =
  [ "info"; "create"; "damage"; "next_event"; "destroy"; "set_title"; "move";
    "resizable"; "sizes"; "raw_keys"; "fullscreen"; "pointer";
    "attach_copy"; "put"; "resize_copy" ]

type t = I.client

(* the display: "display", or MYNOS_DISPLAY's name, another machine's
   display through ipcd (pi400/display: doc/decisions/remote-ipc.md) *)
let name () =
  match Sys.getenv_opt "MYNOS_DISPLAY" with
  | Some n when n <> "" -> n
  | _ -> "display"

let connect () =
  let name = name () in
  let rec go tries =
    match I.connect name with
    | c -> c
    | exception Mynos.Error _ when tries > 0 -> Mynos.sleep 0.1; go (tries - 1) in
  go 50

let call = I.call

let screen_size d = call d Info

type window = { display : t; id : int; pixels : Gfx.t }

(* A window of another machine's display (its name not "display": a
   proxy of ipcd's) cannot share its pixels: displayd keeps them
   (attach_copy), and [damage] sends the 16 x 16 tiles that differ from
   what it sent before, kept here, by window *)
let shadows : (int, Gfx.t) Hashtbl.t = Hashtbl.create 4
let shadows_lock = Mutex.create ()
let shadow id = Mutex.protect shadows_lock (fun () -> Hashtbl.find_opt shadows id)
let set_shadow id s = Mutex.protect shadows_lock (fun () ->
    match s with Some g -> Hashtbl.replace shadows id g | None -> Hashtbl.remove shadows id)
let remote d = I.service d <> "display"

let attached d id w h =
  let pixels = Gfx.create w h in
  if remote d then begin
    call d (Attach_copy id);
    set_shadow id (Some (Gfx.create w h));
    { display = d; id; pixels }
  end else
  (* attach: the request, then the pixels, shared, on the same connection *)
  let ch = Mynos.connect (Mynos.lookup (I.service d)) in
  let answer =
    Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ())
      (fun () ->
         Mynos.send ch (I.request_message (Attach id));
         Gfx.send_shared ch pixels;
         Mynos.recv ch) in
  I.read_reply answer (Attach id);
  { display = d; id; pixels }

let window ?display ?(title = "") w h =
  let d = match display with Some d -> d | None -> connect () in
  attached d (call d (Create (title, w, h))) w h

let popup win ~x ~y w h = attached win.display (call win.display (Popup ((win.id, x, y), (w, h)))) w h
let set_frame win on = call win.display (Frame_shown (win.id, on))
let place win = call win.display (Place (win.id, true))
let raise_window ?(focus = true) win = call win.display (Raise (win.id, focus))
let drag ?(resize = false) win = call win.display (Drag (win.id, resize))

let set_pointer_image win ~hot:(x, y) w h argb =
  if Array.length argb <> w * h then invalid_arg "Display.set_pointer_image: w x h pixels";
  let b = Bytes.create (w * h * 4) in
  Array.iteri (fun i v -> Bytes.set_int32_le b (4 * i) v) argb;
  call win.display (Pointer_image ((win.id, x, y), ((w, h), Bytes.unsafe_to_string b)))

(* how a picture displayd shares is received (recv ch width pitch height):
   Display_buffers sets it, a primitive of the runtime newer than 2.0's;
   None in a program linked for 2.0 (a package): then no buffers nor
   layers, the program draws as before *)
let shared_recv : (int -> int -> int -> int -> Gfx.t) option ref = ref None

(* the window's content in buffers of displayd's (mynos-vpe1), received
   by [recv ch width pitch height] (Display_buffers': a primitive of the
   system's runtime, not 2.0's); None: a remote display, or a displayd
   without them *)
let buffers ?recv win =
  match (match recv with Some r -> Some r | None -> !shared_recv) with
  | None -> None
  | Some recv ->
  if remote win.display then None else
  let d = win.display in
  match Mynos.connect (Mynos.lookup (I.service d)) with
  | exception Mynos.Error _ -> None
  | ch ->
    Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ()) (fun () ->
        try
          Mynos.send ch (I.request_message (Buffers win.id));
          let count, pitch = I.read_reply (Mynos.recv ch) (Buffers win.id) in
          let w = win.pixels.Gfx.width and h = win.pixels.Gfx.height in
          Some (Array.init count (fun _ -> recv ch w pitch h))
        with Ipc.Remote_error _ | Mynos.Error _ | Failure _ -> None)

(* buffer k shown from now on, the rectangle what changed since the one
   shown before; returns once the others are the program's again *)
let show win k ~x ~y ~w ~h = call win.display (Show ((win.id, k, x), (y, w, h)))

(* a layer of a window (display/1's layer, mynos-irm1): its rectangle of
   the window shows one of its buffers from an offset *)
type layer = { layer_id : int; layer_window : window; layer_buffers : Gfx.t array }

let layer ?recv ?(count = 2) ?(alpha = false) win ~x ~y ~w ~h ~bw ~bh =
  match (match recv with Some r -> Some r | None -> !shared_recv) with
  | None -> None
  | Some recv ->
  if remote win.display then None else
  match Mynos.connect (Mynos.lookup (I.service win.display)) with
  | exception Mynos.Error _ -> None
  | ch ->
    Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ()) (fun () ->
        let req = Layer ((win.id, x, y), ((w, h), ((bw, bh), (count, if alpha then 1 else 0)))) in
        Mynos.send ch (I.request_message req);
        let id, (n, pitch) = I.read_reply (Mynos.recv ch) req in
        Some { layer_id = id; layer_window = win;
               layer_buffers = Array.init n (fun _ -> recv ch bw pitch bh) })

let layer_show l k ~ox ~oy ?(x = 0) ?(y = 0) ?(w = 0) ?(h = 0) () =
  call l.layer_window.display (Layer_show ((l.layer_id, k, (ox, oy)), ((x, y), (w, h))))

let layer_place l ~x ~y ~w ~h = call l.layer_window.display (Layer_place ((l.layer_id, x, y), (w, h)))

let layer_drop l = call l.layer_window.display (Layer_drop l.layer_id)

let layer_view ?(smooth = false) l ~w ~h =
  call l.layer_window.display (Layer_view ((l.layer_id, w), (h, if smooth then 1 else 0)))

type present_entry =
  | Show_layer of layer * int * int * int * (int * int * int * int) option
  | Place_layer of layer * int * int * int * int

let present ?show win entries =
  let ent = function
    | Show_layer (l, k, ox, oy, r) ->
      let x, y, w, h = Option.value r ~default:(0, 0, 0, 0) in
      ((l.layer_id, 0, k), ((ox, oy), ((x, y), (w, h))))
    | Place_layer (l, x, y, w, h) -> ((l.layer_id, 1, 0), ((0, 0), ((x, y), (w, h)))) in
  let k, (x, y, w, h) = match show with
    | Some (k, r) -> k, Option.value r ~default:(0, 0, 0, 0)
    | None -> -1, (0, 0, 0, 0) in
  call win.display (Present ((win.id, k, (x, y, (w, h))), List.map ent entries))

let kernel f = Array.init 16 (fun i -> int_of_float (Float.round (256. *. f (float i /. 8.))))

let layer_kernel l ~axis weights =
  if Array.length weights <> 16 then invalid_arg "Display.layer_kernel: 16 weights";
  call l.layer_window.display
    (Layer_kernel ((l.layer_id, (match axis with `Across -> 0 | `Down -> 1)), Array.to_list weights))

type timing = Linear | Cubic_bezier of float * float * float * float
            | Steps of int * [ `End | `Start | `None | `Both ] | Ease | Ease_in | Ease_out | Ease_in_out

type keyframe = { ms : int; pos : (int * int) option; opacity : int option; timing : timing }

let keyframes ?layer ?(delay = 0) ?(iterations = 1.0) ?(direction = `Normal) ?(fill = `None) ?(notify = false)
    ?from_pos ?from_opacity win frames =
  let th f = int_of_float (Float.round (f *. 1000.)) in
  let seg { ms; pos; opacity; timing } =
    let x, y = Option.value pos ~default:(0, 0) in
    let flags = (if pos <> None then 1 else 0) lor (if opacity <> None then 2 else 0) in
    let t, a, b, c, d = match timing with
      | Linear -> 0, 0, 0, 0, 0
      | Cubic_bezier (x1, y1, x2, y2) -> 1, th x1, th y1, th x2, th y2
      | Steps (n, j) -> 2, n, (match j with `End -> 0 | `Start -> 1 | `None -> 2 | `Both -> 3), 0, 0
      | Ease -> 3, 0, 0, 0, 0 | Ease_in -> 4, 0, 0, 0, 0 | Ease_out -> 5, 0, 0, 0, 0 | Ease_in_out -> 6, 0, 0, 0, 0 in
    ((ms, x, y), ((Option.value opacity ~default:255, flags), (t, (a, b), (c, d)))) in
  let sx, sy = Option.value from_pos ~default:(0, 0) in
  let sflags = (if from_pos <> None then 1 else 0) lor (if from_opacity <> None then 2 else 0) in
  let lid = match layer with Some l -> l.layer_id | None -> 0 in
  let iters = if Float.is_integer iterations && iterations = 0. || iterations = Float.infinity then 0 else th iterations in
  call win.display
    (Keyframes ((win.id, lid, delay),
                ((iters, (match direction with `Normal -> 0 | `Reverse -> 1 | `Alternate -> 2 | `Alternate_reverse -> 3),
                  (match fill with `None -> 0 | `Forwards -> 1 | `Backwards -> 2 | `Both -> 3)),
                 (((if notify then 1 else 0), ((sx, sy, Option.value from_opacity ~default:255), sflags)),
                  List.map seg frames))))

let animate ?layer ?(ms = 0) ?pos ?opacity win =
  let x, y = Option.value pos ~default:(0, 0) in
  let flags = (if pos <> None then 1 else 0) lor (if opacity <> None then 2 else 0) in
  if flags <> 0 then
    let lid = match layer with Some l -> l.layer_id | None -> 0 in
    call win.display (Animate ((win.id, lid, ms), ((x, y), (Option.value opacity ~default:255, flags))))

let tile = 16

(* a remote window's rectangle: the runs of tiles that changed since
   [s], sent with put, and copied into [s] *)
let put_changes win s x y w h =
  let p = win.pixels in
  let pw = p.Gfx.width and ph = p.Gfx.height in
  let x0 = max 0 x and y0 = max 0 y and x1 = min pw (x + w) and y1 = min ph (y + h) in
  let module A = Bigarray.Array1 in
  let row_of g r a b = A.sub g.Gfx.pixels (r * pw + a) (b - a) in
  let out = ref [] in
  let emit a ra b rb =
    let rw = b - a and rh = rb - ra in
    let bytes = Bytes.create (rw * rh * 4) in
    for r = 0 to rh - 1 do
      let base = (ra + r) * pw + a in
      for c = 0 to rw - 1 do
        Bytes.set_int32_le bytes ((r * rw + c) * 4) (A.unsafe_get p.Gfx.pixels (base + c))
      done;
      A.blit (row_of p (ra + r) a b) (row_of s (ra + r) a b)
    done;
    out := ((a, ra), (rw, rh), Bytes.unsafe_to_string bytes) :: !out in
  let ty = ref (y0 / tile * tile) in
  while !ty < y1 do
    let ra = max !ty y0 and rb = min (!ty + tile) y1 in
    let run = ref (-1) in
    let tx = ref (x0 / tile * tile) in
    while !tx < x1 do
      let a = max !tx x0 and b = min (!tx + tile) x1 in
      let rec differs r = r < rb && (row_of p r a b <> row_of s r a b || differs (r + 1)) in
      if differs ra then (if !run < 0 then run := a)
      else if !run >= 0 then (emit !run ra a rb; run := -1);
      tx := !tx + tile
    done;
    if !run >= 0 then emit !run ra x1 rb;
    ty := !ty + tile
  done;
  if !out <> [] then call win.display (Put (win.id, List.rev !out))

let damage ?(x = 0) ?(y = 0) ?w ?h win =
  let w = Option.value w ~default:win.pixels.Gfx.width
  and h = Option.value h ~default:win.pixels.Gfx.height in
  match shadow win.id with
  | Some s when s.Gfx.width = win.pixels.Gfx.width && s.Gfx.height = win.pixels.Gfx.height ->
    put_changes win s x y w h
  | Some _ -> ()                       (* a window of an old size: resized since *)
  | None -> call win.display (Damage (win.id, x, y, w, h))

let next_event ?(timeout = 0.) win =
  call win.display (Next_event (win.id, int_of_float (timeout *. 1000.)))

let poll win = call win.display (Next_event (win.id, -1))

(* the next event of any of these windows (one display's): whose, and it *)
let next_events ?(timeout = 0.) = function
  | [] -> invalid_arg "Display.next_events"
  | (w :: _) as ws -> call w.display (Next_events (List.map (fun w -> w.id) ws, int_of_float (timeout *. 1000.)))

let set_title win t = call win.display (Set_title (win.id, t))
let move win x y = call win.display (Move (win.id, x, y))

(* new pixels of the new size, shared, on the request's connection: as
   [window]'s attach *)
let resize win w h =
  let pixels = Gfx.create w h in
  if shadow win.id <> None then begin
    call win.display (Resize_copy (win.id, w, h));
    set_shadow win.id (Some (Gfx.create w h));
    { win with pixels }
  end else
  let req = Resize_to (win.id, w, h) in
  let ch = Mynos.connect (Mynos.lookup (I.service win.display)) in
  let answer =
    Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ())
      (fun () ->
         Mynos.send ch (I.request_message req);
         Gfx.send_shared ch pixels;
         Mynos.recv ch) in
  I.read_reply answer req;
  { win with pixels }

let set_resizable win w h = call win.display (Resizable (win.id, w, h))

let keep_above win over =
  call win.display (Keep_above (win.id, match over with Some o -> o.id | None -> 0))
let raw_keys win on = call win.display (Raw_keys (win.id, on))
let fullscreen win on = call win.display (Fullscreen (win.id, on))

(* a video layer over the window's rectangle (a Pi 5's display controller):
   its token, for mediad; None where there is none, and the window draws
   the video itself. w = 0: the layer gone *)
let video_layer win ~x ~y ~w ~h =
  match call win.display (Video_layer (win.id, (x, y), (w, h))) with
  | t -> if w > 0 then Some t else None
  | exception Ipc.Remote_error _ -> None

type pointer = Arrow | Hand | Text | Hidden

let set_pointer win p =
  call win.display (Pointer (win.id, match p with Arrow -> 0 | Hand -> 1 | Text -> 2 | Hidden -> 3))
let hold_pointer win on = call win.display (Hold_pointer (win.id, on))

let destroy win =
  set_shadow win.id None;
  try call win.display (Destroy win.id) with Ipc.Remote_error _ -> ()

(* the screen as composed, read (and driven) by a program: vncd, a
   screenshot *)
type viewer = { vdisplay : t; vid : int }

let screen_open ?display ?(input = false) () =
  let d = match display with Some d -> d | None -> connect () in
  { vdisplay = d; vid = call d (Screen_open input) }

let changes ?(timeout = 0.) v =
  call v.vdisplay (Changes (v.vid, if timeout < 0. then -1 else int_of_float (timeout *. 1000.)))

let frame v x y w h = call v.vdisplay (Frame (v.vid, x, y, w, h))
let inject_keys v k = call v.vdisplay (Inject_keys (v.vid, k))
let inject_pointer ?(wheel = 0) v x y buttons = call v.vdisplay (Inject_pointer (v.vid, x, y, buttons, wheel))
let screen_close v = try call v.vdisplay (Screen_close v.vid) with Ipc.Remote_error _ -> ()

type how = { what : string; how : string; why : string }

let how_of (what, how, why) = { what; how; why }

let how win = List.map how_of (call win.display (How win.id))

let how_all v = List.map (fun ((id, title), items) -> (id, title, List.map how_of items)) (call v.vdisplay (How_all v.vid))

let backend ?display () =
  let d = match display with Some d -> d | None -> connect () in
  let (name, can), switches = call d Backend in
  name, can, switches

type output = { driven : (int * int) option; name : string; own : (int * int) option; hz : int }

let output ?display () =
  let d = match display with Some d -> d | None -> connect () in
  let known (w, h) = if w > 0 && h > 0 then Some (w, h) else None in
  let driven, (name, own, hz) = call d Output in
  { driven = known driven; name; own = known own; hz }

let physical ?display () =
  let d = match display with Some d -> d | None -> connect () in
  match call d Physical with
  | w, h when w > 0 && h > 0 -> Some (w, h)
  | _ -> None
  | exception (Ipc.Remote_error _ | Wire.Error _) -> None

let set_size ?display w h =
  let d = match display with Some d -> d | None -> connect () in
  call d (Set_size (w, h))

let workspaces ?display () =
  let d = match display with Some d -> d | None -> connect () in
  call d Workspaces

let set_workspace ?display n =
  let d = match display with Some d -> d | None -> connect () in
  call d (Set_workspace n)

let set_workspaces ?display n =
  let d = match display with Some d -> d | None -> connect () in
  call d (Set_workspaces n)
let own_pointer v = snd (call v.vdisplay (Own_pointer v.vid))
