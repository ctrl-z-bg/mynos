(* The DOM's operations for JavaScript (M6; doc/decisions/browser.md, rule
   2): a page's scripts run in jsd, and reach the nodes through integer
   handles (a node's id), an operation and string arguments at a time
   (dom/1's call (op, args) -> strings, which Ariadne serves). The API
   scripts see (document, Element, querySelector...) is JavaScript over
   these operations: Js_prelude. No input or output here: the host tests
   it. An error is [Failure], its message the script's exception. *)

(* what scripts learn of the layout (the browser's: a layout of the page
   as it is now) *)
type geometry = {
  box : Dom.node -> (int * int * int * int * int array) option;
      (* the border box on the page (transformed: its bounds), and the
         borders' widths (top, right, bottom, left); None: no box
         (display: none) *)
  laid_box : Dom.node -> (int * int * int * int) option;
      (* the border box as laid out, before transforms (CSSOM View's
         offset and client sizes); None: the same as box's *)
  content_box : Dom.node -> int list;
      (* a ResizeObserver's sizes, as laid out (no transform): the content
         box's width and height, the padding at its left and top, the
         border box's width and height; [] for no box, and for an inline
         box that is not replaced (Resize Observer, 1: none has a size) *)
  viewport : unit -> int * int * int * int;         (* scroll x, y; width, height (no layout) *)
  page_height : unit -> int;                        (* the page's height (a layout) *)
  scroll_info : Dom.node -> int list;               (* a scroll container's: left, top, scrollWidth, scrollHeight, its padding box's width, height; [] *)
  offset_parent : Dom.node -> Dom.node option;
  io_root : Dom.node -> (int * int * int * int) option;
      (* an IntersectionObserver's root's rectangle on the page: its
         padding box if it clips its content, else its border box *)
  io_clip : Dom.node option -> (float * bool) array -> Dom.node list -> (int * int * int * int) option option list;
      (* what clips a target up to a root (None: the viewport): its
         containing block chain's boxes that clip their content, their
         padding boxes (scroll containers' grown by a scroll margin: top,
         right, bottom, left, each a length or a percentage) intersected
         (x0, y0, x1, y1); Some None: none clips; None: the root not in
         that chain *)
  computed : string option -> Dom.node -> string -> string;   (* getComputedStyle's value (of its ::before or ::after) *)
  scroll_to : int -> int -> unit;                   (* window.scrollTo *)
  element_at : int -> int -> Dom.node option;       (* the element at a point of the viewport (elementFromPoint) *)
  caret_at : int -> int -> (Dom.node * int) option; (* the text position at a point of the viewport: a text node, a byte of its data *)
  caret_rect : Dom.node -> int -> (int * int * int) option;   (* a text position's caret: x, y (the viewport's), height *)
  media : string -> bool;                           (* a media query, as the viewport is (matchMedia) *)
}

(* the screen's size and the browser window's (CSSOM View: screen.width,
   outerWidth...), as the window knows them: screen width, height, window
   width, height; 0: not known (the viewport's then) *)
let window_info : (int * int * int * int) Atomic.t = Atomic.make (0, 0, 0, 0)

(* (ARIADNE_DEBUG) the rules inserted into sheets, and those a sheet had already *)
let sheet_debug = ref (Sys.getenv_opt "ARIADNE_DEBUG" <> None)
let sheet_ins = ref 0 and sheet_dup = ref 0
let slow_call_log : (string -> unit) ref = ref prerr_endline
let no_geometry = {
  box = (fun _ -> None); laid_box = (fun _ -> None); content_box = (fun _ -> []); viewport = (fun () -> (0, 0, 0, 0)); page_height = (fun () -> 0); scroll_info = (fun _ -> []); offset_parent = (fun _ -> None);
  io_root = (fun _ -> None); io_clip = (fun _ _ ns -> List.map (fun _ -> Some None) ns);
  computed = (fun _ _ _ -> ""); scroll_to = (fun _ _ -> ());
  element_at = (fun _ _ -> None); caret_at = (fun _ _ -> None); caret_rect = (fun _ _ -> None); media = (fun _ -> false);
}

(* an EventSource's connection: what came, for the script to take
   (esPoll); closed by the script (esClose): the request ended at its next
   piece *)
type event_source = { es_lock : Mutex.t; mutable es_items : string list; mutable es_closed : bool;
                      es_dec : Encoding.decoder; mutable es_bom : bool }

(* the browser's User-Agent and the processor (Loader's, set by Scripts:
   Loader comes after this module) *)
let user_agent = ref ("Mozilla/5.0", "x86_64")
(* whether Ariadne shows PDF documents (Loader.pdf_viewer: the PDF reader installed) *)
let pdf_viewer = ref (fun () -> false)

type t = {
  doc : Dom.node;
  mutable geometry : geometry;
  mutable version : int;                           (* one more at each change: a layout's freshness *)
  (* querySelector(All)'s results, by root and selector, while the tree and
     the attributes are as they were (qstamp: Dom.mutations,
     Dom.attr_changes); selectors without a pseudo-class or element (a
     state's: :hover, :checked) *)
  qcache : (string, string list) Hashtbl.t;
  mutable qstamp : int * int;
  mutable parsed : int;                            (* one more at each node the parser inserts *)
  mutable parsed_iframes : Dom.node list;          (* iframes the parser inserted since its last script, latest first *)
  cookies : (unit -> string) * (string -> unit);   (* document.cookie: read, set (the Loader's jar) *)
  fetch : string list -> string list;              (* a request: the browser's (fetch, XMLHttpRequest) *)
  mutable layout_stamp : unit -> string;               (* another when the boxes or the scroll may be (Scripts') *)
  mutable fetched : int -> unit;                       (* a request's answer is in (Scripts': its poll at once) *)
  fetches : (int, string list option ref) Hashtbl.t;   (* requests started: their answers when in *)
  mutable spawn : (unit -> unit) -> unit;              (* work in a thread of its own (Scripts'); here, at once *)
  mutable gone : bool;                                 (* its page closed (left): a call waiting gives up *)
  mutable sleep : float -> unit;                       (* a pause, for a call that waits (Scripts': Thread.delay) *)
  prefetch : string -> unit;                       (* a script's src: fetched ahead, from now *)
  mutable prefetch_module : string -> unit;        (* a module's import: fetched ahead (a CORS request), from now *)
  mutable caret : (Dom.node * int) option;          (* the caret in an editing host (a node, a byte of its data): the window draws it *)
  mutable caret_range : int option;                 (* ... or the live range it is (Nodes.ranges): where the DOM's changes move it *)
  mutable sel_segments : (Dom.node * int * int) list;   (* a selection in an editing host: its texts' selected bytes (the window's highlight) *)
  mutable clipboard_read : unit -> string;          (* the system's clipboard (the window's: Clipboard.get), for copy/paste events *)
  mutable mic_has : unit -> bool;                   (* a microphone there is (the window's: Sound.input) *)
  mutable mic_asks : int list;                      (* getUserMedia's asks the window answers (__micAnswer), the first first *)
  mutable mic_next : int;
  mutable mic_live : bool;                          (* a microphone's track is live: the window's sign *)
  mutable cam_has : unit -> bool;                   (* a camera there is (the window's: "camera" registered) *)
  mutable ask_what : (int * string) list;           (* what an ask wants: "video", "both" (none: "audio", the microphone) *)
  mutable cam_live : bool;                          (* a camera's track is live: the window's sign *)
  mutable rtc_live : bool;                          (* a call's connection open (webrtc.js): a page busy *)
  mutable mic_test : string option;                 (* WPT's testdriver's set_permission (the runner's only): the origin's
                                                       choice to make, "granted", "denied" or "prompt" *)
  mutable clipboard_write : string -> unit;
  ready : string -> bool;                          (* ... and its answer in *)
  nodes : (int, Dom.node) Hashtbl.t;        (* the handles given out *)
  mutable runtime_nodes : (int, Dom.node) Hashtbl.t;
  mutable downloads_asked : (string * string * string option) list;   (* a script's hyperlink downloads: URL, name, a blob's bytes *)   (* every session's of its runtime (a same-origin frame's realm: its parent's) *)
  mutable changed : bool;                    (* the tree, an attribute or a text changed *)
  mutable image_state : Dom.node -> string list;
  mutable image_pixels : Dom.node -> string list;
  mutable decode_picture : string -> string list;      (* a picture's bytes decoded (createImageBitmap of a Blob): as image_pixels *)      (* an img's pixels for a canvas (the window's): width, height, RGBA bytes *)
  canvases : (int, int * int * string * int) Hashtbl.t;   (* canvases' bitmaps as last drawn, by node id: width, height, RGBA, generation (canvas_lock) *)
  mutable set_scroll : Dom.node -> int -> int -> unit;   (* a scroll container's offsets set (the window's) *)   (* an img's: complete (1/0), natural width, height, its current URL (the window's) *)
  images_watched : (int, Dom.node) Hashtbl.t;   (* imgs given a src out of the document (new Image()): fetched too *)
  images_restart : (int, Dom.node) Hashtbl.t;   (* imgs a relevant mutation asks to update their image data again *)
  mutable navigation : (string * bool) option;  (* a script asked to go to a URL (replacing this page or not) *)
  mutable target_navs : (string * string) list;  (* ... another navigable to go to one (a cross-origin window's location): its target ("frame:" a handle, "parent", "top"), the URL; the last first *)
  mutable opened : string list;              (* window.open's URLs, the last first: tabs to open *)
  mutable activation : float;                (* the user's last click (a time): what lets a page open a tab *)
  mutable sandbox : string list;             (* its document's active sandboxing flags (sandbox_flags) *)
  clock : unit -> float;
  mutable start_worker : string -> string -> string;   (* a Worker: its URL, its code if given (a blob's): its id *)
  mutable end_worker : string -> unit;                 (* terminate(), or the worker's close() ("self") *)
  mutable claim_port : string -> unit;                 (* a MessagePort (a global id) now lives here *)
  mutable websocket : string -> string list -> string list;   (* WebSockets' operations (Websocket.call) *)
  mutable media : string -> string list -> string list;       (* media elements' resources (Media_element.call) *)
  mutable media_end : unit -> unit;                            (* the page gone: its media end *)
  mutable media_playing : unit -> bool;                        (* one of its media elements plays (the window keeps its tab) *)
  mutable frame_realm : Dom.node -> string list;
  mutable frame_window : Dom.node -> string list;
  mutable frame_views : unit -> string list;   (* the rendering's update: frames' viewports from the page's layout; those of the agent resized (their contexts) *)
  (* the HTML Standard's windows of the tab, for a cross-origin window's
     proxy: a window ("self", "parent", "top", "frame:" a handle, "nav:" a
     navigable's number) and a step from it ("" itself, "parent", "top",
     "child:" an index, "name:" a target name, "length"); a window as its
     navigable's id and its context ("-1": none), [] none *)
  mutable window_step : string -> string -> string list;
  mutable sheet_text : Dom.node -> string option;      (* a <link>'s sheet as fetched *)
  mutable import_text : string -> string option;      (* an @import's sheet as fetched, by its URL *)
  mutable url_now : string option;                    (* the document's URL changed in place (pushState, a fragment): the window's to show *)
  mutable url_here : string option;                   (* the document's URL as it is now, when changed in place *)
  mutable history_at : int * int;                     (* the document's own session history entries (pushState's): the current one's index, their number *)
  mutable history_pushed : bool;                      (* one pushed since the window last looked: its forward entries (the tab's) dropped *)
  mutable event_stream : string -> string -> string -> head:(int -> string -> bool) -> write:(string -> unit) -> unit;
      (* an EventSource's request: URL, credentials mode, last event ID;
         [head status content-type] (-1: refused by CORS; false: not
         read), then [write] each piece; Failure: a network error *)
  event_sources : (int, event_source) Hashtbl.t;
  mutable focus_request : Dom.node option option;      (* a script focused an element (None: blurred): the window's keys follow *)
  mutable invalid_report : (Dom.node * string) option;  (* a control's problem to tell the user (a form not submitted): the window shows it *)
  mutable picker_request : Dom.node option;             (* a file input's picker to show (its activation, showPicker()): the window opens it *)
  mutable read_file : string -> string option;          (* a chosen file's bytes (the window's: read from the disk) *)
  mutable ignore_writes : int;                         (* the ignore-destructive-writes counter: an external script runs *)
  (* what the scripts changed since the last cascade: elements whose
     subtrees need their style again (all: dirt_all) *)
  dirt : (int, Dom.node) Hashtbl.t;
  check : (int, Dom.node) Hashtbl.t;
  (* of [dirt], the elements there only for their own declarations (their
     style attribute, a script's animations): no selector reads those, so
     below them an element whose style comes out the same keeps its
     subtree's (Style.compute's ~own); the last taken in [own_taken] *)
  own : (int, Dom.node) Hashtbl.t;
  own_taken : (int, Dom.node) Hashtbl.t;
  attr_changes : (int, Dom.node * (string * string option) list) Hashtbl.t;   (* attributes changed: their old values *)                   (* elements whose own style to compute again (their subtrees kept if it is the same) *)
  mutable dirt_all : bool;
  (* the elements whose children changed (an insertion's, a removal's
     parent, a text's): the layout's to look at (take_reshaped); [check]
     holds their children too, whose style alone may change (a row inserted
     in a list: its 1500 others were laid out again, not replayed,
     mynos-3a9g.89.8) *)
  reshaped : (int, Dom.node) Hashtbl.t;
  (* the parents whose children recheck_children put in [check] since it
     was last taken: one node inserted there is rechecked alone, the others
     are already (10000 appended to one parent: each insertion walked all
     its children, 21 s on a Pi 400, mynos-t0dw) *)
  kids_checked : (int, unit) Hashtbl.t;
  (* the scripts' layout while the page loads took the dirt (Scripts):
     the window's styles, when it takes the page, are made again *)
  mutable loading_restyled : bool;
  (* an iframe's window: its context, if a realm of this one's runtime *)
  (* an iframe's about:blank document made now, for its realm: its session, URL, size *)
  mutable set_realm_cx : string -> string -> unit;     (* that session's context (jsd's __realm) *)
  mutable prelude : unit -> string list;               (* the prelude's texts, for a realm to run *)
  mutable ever_active : bool;                          (* the user has clicked in it (navigator.userActivation) *)
  mutable storage : string list -> string list;        (* localStorage: the origin's, kept by Ariadne *)
  mutable session_storage : string list -> string list;   (* sessionStorage: the origin's in the tab, kept by Ariadne *)
  mutable submit_request : (Dom.node * Dom.node option * Forms.request) option;   (* a form sent: where (the scripts' submission algorithm made the request) *)
  (* form.submit() (no submit event) or requestSubmit() (one): the form, the submitter *)
  mutable outbox : (string * string * string) list;
  (* messages posted to other frames, the last first: to ("parent", "top",
     "frame:" ^ an iframe's handle), the data (JSON), the target origin *)
}

(* each document's Content-Security-Policy headers (its response's; CSP
   3), by document: the prelude enforces them *)
let doc_csp : (int, string list) Hashtbl.t = Hashtbl.create 8
let doc_csp_lock = Mutex.create ()
let set_doc_csp (doc : Dom.node) l =
  Mutex.protect doc_csp_lock (fun () ->
      if Hashtbl.length doc_csp > 64 then Hashtbl.reset doc_csp;
      if l <> [] then Hashtbl.replace doc_csp doc.Dom.id l)

(* each document's session (the scripts that run in it): a change a
   script makes to another session's document (a same-origin frame's, its
   parent's) is that document's to restyle and lay out again *)
let owners : (int, t) Hashtbl.t = Hashtbl.create 8
let owners_lock = Mutex.create ()
(* a closed page's: its entry gone, which kept its session, its layout, its
   document for good (mynos-mjac) *)
let disown t =
  Mutex.protect owners_lock (fun () ->
      Hashtbl.filter_map_inplace (fun _ o -> if o == t then None else Some o) owners)

let owner_of t (n : Dom.node) =
  let rec root (n : Dom.node) = match n.parent, n.host with
    | Some p, _ -> root p
    | None, Some h -> root h
    | None, None -> n in
  let r = root n in
  if r == t.doc then t
  else match Mutex.protect owners_lock (fun () -> Hashtbl.find_opt owners r.Dom.id) with
    | Some u when u != t && not u.gone && u.doc == r -> u
    | _ -> t

(* the HTML Standard's "parse a sandboxing directive": an iframe's sandbox
   attribute (or a CSP sandbox directive) as the flags it sets, each named
   for its flag ("scripts": the sandboxed scripts browsing context flag);
   its tokens ASCII case-insensitive, each allow- token lifting its flags *)
let sandbox_flags value =
  let tokens = String.split_on_char ' ' (String.map (function '\t' | '\n' | '\012' | '\r' -> ' ' | c -> c) value)
               |> List.filter (( <> ) "") |> List.map String.lowercase_ascii in
  let has t = List.mem t tokens in
  List.filter_map (fun (flag, lifted_by) -> if List.exists has lifted_by then None else Some flag)
    [ ("navigation", []);
      ("auxiliary-navigation", [ "allow-popups" ]);
      ("top-navigation", [ "allow-top-navigation" ]);
      ("top-navigation-user", [ "allow-top-navigation"; "allow-top-navigation-by-user-activation" ]);
      ("plugins", []);
      ("origin", [ "allow-same-origin" ]);
      ("forms", [ "allow-forms" ]);
      ("pointer-lock", [ "allow-pointer-lock" ]);
      ("scripts", [ "allow-scripts" ]);
      ("automatic-features", [ "allow-scripts" ]);
      ("document-domain", []);
      ("propagates", [ "allow-popups-to-escape-sandbox" ]);
      ("modals", [ "allow-modals" ]);
      ("orientation-lock", [ "allow-orientation-lock" ]);
      ("presentation", [ "allow-presentation" ]);
      ("downloads", [ "allow-downloads" ]);
      ("custom-protocols", [ "allow-top-navigation-to-custom-protocols"; "allow-popups"; "allow-top-navigation"; "allow-top-navigation-by-user-activation" ]);
      ("storage-access", [ "allow-storage-access-by-user-activation" ]) ]

(* two flag sets in one (a frame's: its iframe's and its parent's) *)
let sandbox_union a b = a @ List.filter (fun f -> not (List.mem f a)) b

let create ?(cookies = ((fun () -> ""), ignore)) ?(fetch = fun _ -> failwith "NetworkError: no network here")
    ?(prefetch = ignore) ?(ready = fun _ -> true) ?(clock = fun () -> 0.) doc =
  let t = { doc; cookies; fetch; layout_stamp = (fun () -> ""); fetched = ignore; fetches = Hashtbl.create 4; spawn = (fun f -> f ()); gone = false; sleep = ignore; prefetch; prefetch_module = ignore; caret = None; caret_range = None; sel_segments = []; clipboard_read = (fun () -> ""); clipboard_write = ignore; mic_has = (fun () -> false); mic_asks = []; mic_next = 0; mic_live = false; cam_has = (fun () -> false); ask_what = []; cam_live = false; rtc_live = false; mic_test = None; ready; nodes = Hashtbl.create 256; runtime_nodes = Hashtbl.create 256; downloads_asked = []; changed = false; image_state = (fun _ -> [ "1"; "0"; "0" ]); image_pixels = (fun _ -> []); decode_picture = (fun _ -> []); canvases = Hashtbl.create 2; set_scroll = (fun _ _ _ -> ()); images_watched = Hashtbl.create 4; images_restart = Hashtbl.create 4; geometry = no_geometry; version = 0; qcache = Hashtbl.create 64; qstamp = (-1, -1); parsed = 0; parsed_iframes = []; loading_restyled = false;
            navigation = None; target_navs = []; outbox = []; opened = []; activation = neg_infinity; sandbox = []; clock;
            start_worker = (fun _ _ -> failwith "no workers here"); end_worker = ignore; claim_port = ignore;
            ever_active = false; storage = (fun _ -> []); session_storage = (fun _ -> []); submit_request = None;
            websocket = (fun _ _ -> failwith "NetworkError: no WebSockets here");
            media = (fun op _ -> match op with "mediaCanPlay" -> [ "" ] | "mediaAutoplay" -> [ "0" ] | "mediaHwVideo" -> [] | _ -> [ ""; "no media here" ]); media_playing = (fun () -> false); media_end = ignore;
            frame_realm = (fun _ -> []); frame_window = (fun _ -> []); frame_views = (fun () -> []); window_step = (fun _ _ -> []); sheet_text = (fun _ -> None); import_text = (fun _ -> None); url_now = None; url_here = None; history_at = (0, 1); history_pushed = false;
            event_stream = (fun _ _ _ ~head:_ ~write:_ -> failwith "no event streams"); event_sources = Hashtbl.create 1; focus_request = None; invalid_report = None; picker_request = None; read_file = (fun _ -> None); ignore_writes = 0; dirt = Hashtbl.create 16; own = Hashtbl.create 16; own_taken = Hashtbl.create 1; check = Hashtbl.create 16; attr_changes = Hashtbl.create 16; dirt_all = false; reshaped = Hashtbl.create 16; kids_checked = Hashtbl.create 16; set_realm_cx = (fun _ _ -> ()); prelude = (fun () -> []) } in
  Hashtbl.replace t.nodes doc.Dom.id doc;
  Mutex.protect owners_lock (fun () -> Hashtbl.replace owners doc.Dom.id t);
  t

(* an element's subtree to style again; [own_add]: for its own
   declarations alone, unless it is there for more *)
let dirt_add t (n : Dom.node) = Hashtbl.remove t.own n.id; Hashtbl.replace t.dirt n.id n
let own_add t (n : Dom.node) =
  if not (Hashtbl.mem t.dirt n.id) || Hashtbl.mem t.own n.id then Hashtbl.replace t.own n.id n;
  Hashtbl.replace t.dirt n.id n

(* every handle given out in a runtime's sessions: a same-origin frame's
   realm and its parent's share their objects, so a node one hands out may
   come back through the other (the table goes with the sessions: one for
   every session ever would keep every page) *)
let all_lock = Mutex.create ()

let handle t (n : Dom.node) =
  Hashtbl.replace t.nodes n.id n;
  Mutex.protect all_lock (fun () -> Hashtbl.replace t.runtime_nodes n.id n);
  string_of_int n.id

let node t s =
  match int_of_string_opt s with
  | None -> failwith ("no node " ^ s)
  | Some i ->
    match Hashtbl.find_opt t.nodes i with
    | Some n -> n
    | None ->
      match Mutex.protect all_lock (fun () -> Hashtbl.find_opt t.runtime_nodes i) with
      | Some n -> Hashtbl.replace t.nodes i n; n
      | None -> failwith ("no node " ^ s)

let fail fmt = Printf.ksprintf failwith fmt

(* canvases' bitmaps (t.canvases), read by the window as it paints: one
   lock for all, and one more generation at each bitmap drawn *)
let canvas_lock = Mutex.create ()
let canvas_gen = ref 0

(* media elements' native controls, as the window draws them: each
   element's state (by its node's id: paused, current time, duration in
   seconds, nan unknown; muted), told by the prelude as it changes;
   [media_gen] one more each time (canvas_lock) *)
(* a video's cues to draw (its showing captions and subtitles' active
   cues, the prelude's): their text, as plain lines, and settings *)
type cue_shown = { c_text : string; c_line : float option; c_snap : bool; c_line_align : string;
                   c_position : float option; c_position_align : string; c_size : float; c_align : string;
                   c_vertical : string }
let video_cues : (int, cue_shown list) Hashtbl.t = Hashtbl.create 4
type media_shown = { m_paused : bool; m_time : float; m_duration : float; m_muted : bool }
let media_shown : (int, media_shown) Hashtbl.t = Hashtbl.create 4
let media_gen = ref 0
(* videos (V1), by node id: the element's resource (Media_element's id)
   and its video's own size (0 x 0: not known), for the layout and the
   window (canvas_lock) *)
type video = { v_res : string; mutable v_w : int; mutable v_h : int }
let videos : (int, video) Hashtbl.t = Hashtbl.create 4
let video_size id =
  Mutex.protect canvas_lock (fun () ->
      match Hashtbl.find_opt videos id with Some v when v.v_w > 0 && v.v_h > 0 -> Some (v.v_w, v.v_h) | _ -> None)
(* the setScroll under way (the tree held): to a place; a smooth scroll's
   step, not its end (no snapping); by a distance (scrollBy: snapping goes
   that way) *)
let scroll_kind : [ `To | `Passing | `By ] ref = ref `To
let video_res id = Mutex.protect canvas_lock (fun () -> Option.map (fun v -> v.v_res) (Hashtbl.find_opt videos id))

(* WPT's runner (ARIADNE_TESTDRIVER=1): its testdriver's clicks give the
   user's activation (the prelude's __ariadneClick) *)
let test_driver = Sys.getenv_opt "ARIADNE_TESTDRIVER" = Some "1"

(* an element's script animations, as the prelude lists them: each its
   delay, end delay, fill, iteration start, iterations, duration (ms),
   direction, easing, start (the epoch's ms, or ""), rate, held time (ms,
   or ""), its keyframes' count, then each keyframe's offset, easing,
   declarations' count and (property, value) pairs *)
let script_anims_of args =
  let f s = match float_of_string_opt s with Some v -> v | None -> 0. in
  let opt s = if s = "" then None else float_of_string_opt s in
  let easing e = match Style.timing_of (Css.parse_values e) with Some fn -> fn | None -> Fun.id in
  let rec frames k l acc = if k = 0 then (List.rev acc, l) else match l with
      | off :: fe :: nd :: rest ->
        let nd = int_of_string nd in
        let rec pairs i l acc = if i = 0 then (List.rev acc, l) else match l with
            | p :: v :: rest -> pairs (i - 1) rest ((p, v) :: acc) | _ -> (List.rev acc, []) in
        let ps, rest = pairs nd rest [] in
        let text = String.concat "; " (List.map (fun (p, v) -> p ^ ": " ^ v) ps) in
        let decls = Style.valid_decls (Css.parse_declarations text) in
        let decls = if fe = "" || fe = "linear" then decls
          else decls @ [ { Css.name = "animation-timing-function"; value = Css.parse_values fe; important = false } ] in
        frames (k - 1) rest (([ f off ], decls) :: acc)
      | _ -> (List.rev acc, []) in
  let rec go l acc = match l with
    | delay :: end_delay :: fill :: iter_start :: iters :: dur :: dir :: ease :: start :: rate :: hold :: nf :: rest ->
      let fr, rest = frames (int_of_string nf) rest [] in
      let a = { Style.sa_frames = fr; sa_delay = f delay; sa_end_delay = f end_delay; sa_fill = fill;
                sa_iter_start = f iter_start; sa_iters = f iters; sa_dur = f dur; sa_dir = dir; sa_easing = easing ease;
                sa_start = opt start; sa_rate = f rate; sa_hold = opt hold } in
      go rest (a :: acc)
    | _ -> List.rev acc in
  go args []

(* bytes as a reply's text: each a code point 0-255 (the prelude's
   bytesOfWire) *)
let wire_of_bytes s =
  let b = Buffer.create (String.length s * 2) in
  String.iter (fun c -> Encoding.add_utf8 b (Char.code c)) s;
  Buffer.contents b

(* a canvas's text (the HTML Standard's text preparation, its drawing):
   the font its font attribute names, its run's advance, the font's
   ascent and descent, and (with [mask]) the run's ink, as one mask: its
   left and top from the start of the text on its baseline, its size,
   its bytes (0: none, 255: full) *)
let canvas_text t family weight italic size s mask =
  let st = Style.initial () in
  st.font_family <- family;
  st.font_weight <- Option.value (int_of_string_opt weight) ~default:400;
  st.italic <- italic = "1";
  st.font_size <- Float.max 1. (Option.value (float_of_string_opt size) ~default:10.);
  st.scope <- t.doc.Dom.id;
  let f = Fonts.font_for st in
  let _, w = Fonts.glyph_run f s in
  let head = [ Printf.sprintf "%.3f" w; string_of_int f.size; string_of_int f.ascent; string_of_int f.descent ] in
  if mask <> "1" then head
  else
    let gl = Fonts.glyphs f s in
    match gl with
    | [] -> head @ [ "0"; "0"; "0"; "0"; "" ]
    | _ ->
      let x0 = List.fold_left (fun a (x, _, _) -> min a x) max_int gl
      and y0 = List.fold_left (fun a (_, y, _) -> min a y) max_int gl
      and x1 = List.fold_left (fun a (x, _, (b : Ttf.bitmap)) -> max a (x + b.width)) min_int gl
      and y1 = List.fold_left (fun a (_, y, (b : Ttf.bitmap)) -> max a (y + b.height)) min_int gl in
      let mw = x1 - x0 and mh = y1 - y0 in
      let ink = Bytes.make (mw * mh) '\000' in
      List.iter (fun (x, y, (b : Ttf.bitmap)) ->
          for j = 0 to b.height - 1 do
            for i = 0 to b.width - 1 do
              let v = 255 - Char.code b.grey.[j * b.width + i] in
              let k = (y - y0 + j) * mw + (x - x0 + i) in
              if v > Char.code (Bytes.get ink k) then Bytes.set ink k (Char.chr v)
            done
          done) gl;
      head @ [ string_of_int x0; string_of_int y0; string_of_int mw; string_of_int mh; wire_of_bytes (Bytes.to_string ink) ]

(* ---- serializing (innerHTML, outerHTML; the HTML Standard's 13.3) ---- *)

let void_elements = [ "area"; "base"; "br"; "col"; "embed"; "hr"; "img"; "input"; "link"; "meta";
                      "source"; "track"; "wbr"; "basefont"; "bgsound"; "frame"; "keygen"; "param" ]
let raw_text = [ "style"; "script"; "xmp"; "iframe"; "noembed"; "noframes"; "plaintext" ]

let escape ~attr s =
  let b = Buffer.create (String.length s) in
  String.iter (fun c -> match c with
      | '&' -> Buffer.add_string b "&amp;"
      | '<' when not attr -> Buffer.add_string b "&lt;"
      | '>' when not attr -> Buffer.add_string b "&gt;"
      | '"' when attr -> Buffer.add_string b "&quot;"
      | c -> Buffer.add_char b c) s;
  (* a no-break space *)
  let s = Buffer.contents b in
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let i = ref 0 in
  while !i < n do
    if !i + 1 < n && s.[!i] = '\xc2' && s.[!i + 1] = '\xa0' then (Buffer.add_string b "&nbsp;"; i := !i + 2)
    else (Buffer.add_char b s.[!i]; incr i)
  done;
  Buffer.contents b

(* a node's children as HTML (a loop: Dom.walk) *)
let rec inner_html (root : Dom.node) =
  match root.kind, root.content with
  | Element _, Some c -> inner_html c
  | _ ->
  let b = Buffer.create 1024 in
  let raw = ref 0 in
  Dom.walk root
    ~enter:(fun n ->
        if n == root then true
        else match n.kind with
          | Element { name; attrs; _ } ->
            Buffer.add_char b '<'; Buffer.add_string b name;
            List.iter (fun (a : Dom.attr) ->
                Printf.bprintf b " %s=\"%s\"" a.name (escape ~attr:true a.value)) attrs;
            Buffer.add_char b '>';
            if List.mem name raw_text then incr raw;
            (* a template: its contents (a recursion as deep as templates nest) *)
            (match n.content with Some c -> Buffer.add_string b (inner_html c) | None -> ());
            not (List.mem name void_elements)
          | Text { data } ->
            let parent_raw = match n.parent with
              | Some p -> List.mem (Dom.name p) raw_text && Dom.ns p = Some Dom.Html | None -> false in
            Buffer.add_string b (if parent_raw then data else escape ~attr:false data); false
          | Comment { data } -> Printf.bprintf b "<!--%s-->" data; false
          | Pi { target; data } -> Printf.bprintf b "<?%s %s>" target data; false
          | Doctype { name; _ } -> Printf.bprintf b "<!DOCTYPE %s>" name; false
          | Document _ | Fragment -> true)
    ~leave:(fun n ->
        if n != root then
          match n.kind with
          | Element { name; _ } when not (List.mem name void_elements) ->
            if List.mem name raw_text then decr raw;
            Printf.bprintf b "</%s>" name
          | _ -> ());
  Buffer.contents b

let outer_html (n : Dom.node) =
  match n.kind with
  | Element { name; attrs; _ } ->
    let b = Buffer.create 256 in
    Buffer.add_char b '<'; Buffer.add_string b name;
    List.iter (fun (a : Dom.attr) -> Printf.bprintf b " %s=\"%s\"" a.name (escape ~attr:true a.value)) attrs;
    Buffer.add_char b '>';
    if not (List.mem name void_elements) then begin
      Buffer.add_string b (inner_html n);
      Printf.bprintf b "</%s>" name
    end;
    Buffer.contents b
  | Text { data } -> escape ~attr:false data
  | Comment { data } -> "<!--" ^ data ^ "-->"
  | _ -> inner_html n

(* ---- queries ---- *)

(* a selector list parsed once, kept by its text: pages ask the same again
   and again (YouTube's Polymer, a list of every element it registered, up
   to 34 KB, 10-15 ms to parse, hundreds of times: mynos-9d65). Parsed
   selectors are not changed after, so the calls' threads share them; at
   most [selectors_kept] (the oldest go when full: a list that grows is a
   new text each time) *)
let selectors_kept = 256

(* whether an element matches a selector list: a long one indexed by its
   selectors' subjects (an id, a class, a type, an attribute's name, as
   the cascade's rules are), an element tried against those its own may
   match alone (the custom elements' reactions asked each node a page put
   in for all its element names, YouTube's hundreds, each tried; a page's
   hundreds of attribute selectors, Repubblica's) *)
let matcher (sels : Selector.complex list) : Dom.node -> bool =
  if List.compare_length_with sels 8 <= 0 then Selector.any sels
  else begin
    let any = ref [] and by_id = Hashtbl.create 16 and by_class = Hashtbl.create 16
    and by_tag = Hashtbl.create 16 and by_attr = Hashtbl.create 16 in
    let add t k c = Hashtbl.replace t k (c :: Option.value (Hashtbl.find_opt t k) ~default:[]) in
    List.iter (fun (c : Selector.complex) ->
        match Selector.key c with
        | Selector.K_id i -> add by_id i c
        | K_class k -> add by_class k c
        | K_tag t -> add by_tag t c
        | K_any ->
          let last = c.comps.(Array.length c.comps - 1) in
          match List.find_map (function Selector.Attr (a, _, _, _) -> Some a | _ -> None) last with
          | Some a -> add by_attr a c
          | None -> any := c :: !any) (List.rev sels);
    let any = !any in
    let test l n = List.exists (fun c -> Selector.matches c n) l in
    let bucket t k n = match Hashtbl.find_opt t k with Some l -> test l n | None -> false in
    let attrs = Hashtbl.length by_attr > 0 in
    fun n ->
      test any n
      || (match n.Dom.kind with
          | Dom.Element { name; _ } -> bucket by_tag (String.lowercase_ascii name) n
          | _ -> false)
      || (Hashtbl.length by_id > 0 && match Dom.attr n "id" with Some i -> bucket by_id i n | None -> false)
      || (Hashtbl.length by_class > 0 && List.exists (fun k -> bucket by_class k n) (Dom.classes n))
      || (attrs && List.exists (fun (a : Dom.attr) -> bucket by_attr (String.lowercase_ascii a.name) n) (Dom.attrs n))
  end

let parsed_selectors : (string, Selector.complex list * (Dom.node -> bool) Lazy.t) Hashtbl.t = Hashtbl.create 64
let parsed_order = Queue.create ()
let parsed_lock = Mutex.create ()
let parsed s =
  match Mutex.protect parsed_lock (fun () -> Hashtbl.find_opt parsed_selectors s) with
  | Some p -> p
  | None ->
    match Selector.parse_list (Css.parse_values s) with
    | Some l ->
      let p = (l, lazy (matcher l)) in
      Mutex.protect parsed_lock (fun () ->
          match Hashtbl.find_opt parsed_selectors s with
          | Some p -> p
          | None ->
            if Hashtbl.length parsed_selectors >= selectors_kept then
              Hashtbl.remove parsed_selectors (Queue.pop parsed_order);
            Hashtbl.replace parsed_selectors s p;
            Queue.push s parsed_order;
            p)
    | None -> fail "SyntaxError: '%s' is not a valid selector" s
let selectors s = fst (parsed s)
(* (forced under the lock: two threads' calls may ask at once) *)
let matcher_of s = let _, m = parsed s in Mutex.protect parsed_lock (fun () -> Lazy.force m)

(* the elements under [root] (not it) that match, in document order; the
   first only, with [first] *)
let query ?(first = false) root (m : Dom.node -> bool) =
  let out = ref [] and found = ref false in
  Dom.walk root ~leave:ignore ~enter:(fun n ->
      if !found then false
      else begin
        if n != root && (match n.kind with Element _ -> true | _ -> false) && m n then begin
          out := n :: !out;
          if first then found := true
        end;
        true
      end);
  List.rev !out

(* the shadow-including descendant elements of root that match, in
   shadow-including tree order (DOM 4.2.2: a host's shadow tree just after
   the host, before its children) *)
let query_deep root (m : Dom.node -> bool) =
  let out = ref [] in
  let rec go r = Dom.walk r ~leave:ignore ~enter:(fun n ->
      if n != root && (match n.kind with Element _ -> true | _ -> false) && m n then out := n :: !out;
      (match n.shadow with Some s -> go s | None -> ());
      true) in
  go root;
  List.rev !out

(* ARIADNE_DEBUG: a query slower than 2 ms told ([slow_query_log]): its
   selector, its root and where that root's tree hangs, the nodes under
   it, the matches (mynos-9d65: YouTube's selector lists took 20-46 ms) *)
let debug_queries = Sys.getenv_opt "ARIADNE_DEBUG" <> None
let style_diffs_told = ref 0

(* the nodes with a wheel listener that may stop the scroll (one not
   passive; true: their document's window), the prelude's wheelTold; and
   whether a wheel's event at [n] may be stopped: one on its path, an
   onwheel attribute. Asked by the window without the tree *)
let wheel_stops : (int * bool, unit) Hashtbl.t = Hashtbl.create 8
let wheel_lock = Mutex.create ()
let wheel_may_stop (n : Dom.node) =
  let rec up (n : Dom.node) =
    Mutex.protect wheel_lock (fun () -> Hashtbl.mem wheel_stops (n.id, false) || Hashtbl.mem wheel_stops (n.id, true))
    || (match n.kind with Dom.Element _ -> Dom.attr n "onwheel" <> None && not (Dom.is_html n "body" || Dom.is_html n "html") | _ -> false)
    || (match n.parent, n.host with Some p, _ | None, Some p -> up p | None, None -> false) in
  up n
let slow_query_log : (string -> unit) ref = ref prerr_endline
(* a page's failures, always told (the system's log, set by the window;
   one line each, no more than 300 a program): its media's errors (the
   prelude's mediaLog), its requests refused or failed (method, host and
   path, not the query). What a player met when it gave up, without a
   trace (mynos-ra82) *)
let note_log : (string -> unit) ref = ref prerr_endline
let notes = Atomic.make 0
let note m = if Atomic.fetch_and_add notes 1 < 300 then !note_log (if String.length m > 200 then String.sub m 0 200 else m)
(* ARIADNE_NOTES=all (Loader's too): a page's uncaught errors, unhandled
   rejections, console.error and console.warn, told (at most 2000) *)
let notes_all = Sys.getenv_opt "ARIADNE_NOTES" = Some "all"
let page_notes = Atomic.make 0
let note_fetch args r =
  let where u = match String.index_opt u '?' with Some i -> String.sub u 0 i | None ->
    (match String.index_opt u '#' with Some i -> String.sub u 0 i | None -> u) in
  match args, r with
  | meth :: url :: _, "!" :: m :: _ -> note (Printf.sprintf "fetch %s %s: failed: %s" meth (where url) m)
  | meth :: url :: _, st :: _ ->
    (match int_of_string_opt st with
     | Some s when s >= 400 -> note (Printf.sprintf "fetch %s %s: %d" meth (where url) s)
     | _ -> ())
  | _ -> ()
let describe_root (n : Dom.node) =
  let rec top (n : Dom.node) = match n.parent with Some p -> top p | None -> n in
  let where = match (top n).kind with
    | Document _ -> "in a document"
    | Fragment when Nodes.is_shadow_root (top n) -> "in a shadow tree"
    | Fragment -> "in a fragment (a template's contents, or not inserted)"
    | _ -> "not in a document" in
  Printf.sprintf "%s %s" (Nodes.node_name n) where
(* [parse ()] the selectors, [run sels] the walk: each timed apart, with
   the collector's work meanwhile (a slow query: its own work, the
   collector's, or other threads' turns?) *)
(* each thread's processor time (the kernel's: tid, name, ms): a hook,
   the core being built on the host too; and the process's, their sum.
   Not the runtime's processor time: MyNOS's getrusage counts the
   process's pages too, a walk of all its page tables, a large part of a
   millisecond under YouTube on a Pi, which made every profiled call look
   that slow (mynos-ra82, mynos-mbp5) *)
let thread_times : (unit -> (int * string * int) list) ref = ref (fun () -> [])
let process_cpu () = float (List.fold_left (fun a (_, _, c) -> a + c) 0 (!thread_times ())) /. 1000.
let timed_query clock op (root : Dom.node) sel parse run =
  if not debug_queries then run (parse ())
  else begin
    let g0 = Gc.quick_stat () in
    let c0 = process_cpu () in
    let t0 = clock () in
    let sels = parse () in
    let t1 = clock () in
    let r = run sels in
    let t2 = clock () in
    let g1 = Gc.quick_stat () in
    (* Ariadne's processor time meanwhile, all its threads': near [ms], its
       other threads were working (the runtime lock); far below, it was
       waiting on something else *)
    let cpu = (process_cpu () -. c0) *. 1000. in
    let ms = (t2 -. t0) *. 1000. in
    if ms > 2. then begin
      let k = ref 0 in
      Dom.walk root ~leave:ignore ~enter:(fun _ -> incr k; true);
      !slow_query_log (Printf.sprintf
                         "slow %s %S: %.1f ms (parse %.1f, walk %.1f; Ariadne's processor time %.0f); root %s; \
                          %d nodes under it, %d matched; \
                          gc: %d minor, %d major collections, %.0f kwords allocated, heap %d kwords"
                         op sel ms ((t1 -. t0) *. 1000.) ((t2 -. t1) *. 1000.) cpu (describe_root root) (!k - 1)
                         (List.length r) (g1.minor_collections - g0.minor_collections)
                         (g1.major_collections - g0.major_collections)
                         ((g1.minor_words -. g0.minor_words) /. 1000.) (g1.heap_words / 1000))
    end;
    r
  end

let is_element (n : Dom.node) = match n.kind with Element _ -> true | _ -> false

let node_type = Nodes.node_type
let node_name = Nodes.node_name

(* the type as the script is told it: an element's, with its namespace
   (1: HTML's, 1s: SVG's, 1m: MathML's, 1n: another or none), so that it
   makes its object of the right interface at once *)
let type_tag (n : Dom.node) = match n.kind with
  (* an HTML element whose local name is not in lower case (createElementNS's):
     its interface HTMLUnknownElement, which its nodeName cannot tell *)
  | Element { ns = Dom.Html; name; _ } when name <> String.lowercase_ascii name -> "1u"
  | Element { ns = Dom.Html; _ } -> "1"
  | Element { ns = Dom.Svg; _ } -> "1s"
  | Element { ns = Dom.Mathml; _ } -> "1m"
  | Element _ -> "1n"
  | Fragment when Nodes.is_shadow_root n -> "11s"
  | _ -> string_of_int (node_type n)

(* replace all (the DOM's, its mutation record too): [n]'s children, the
   fragment's or the node's now *)
let replace_children t (n : Dom.node) (node : Dom.node option) =
  Nodes.replace_all node n;
  t.changed <- true; t.version <- t.version + 1

(* a document's html, head, body elements (the HTML Standard's: the
   document element, if an html; its first head, body child) *)
let html_element_of (d : Dom.node) =
  match Nodes.document_element d with Some e when Dom.is_html e "html" -> Some e | _ -> None
let child_of d name = Option.bind (html_element_of d) (fun h ->
    List.find_opt (fun c -> List.exists (fun n -> Dom.is_html c n) name) (Dom.children h))
let body_of d = child_of d [ "body"; "frameset" ]
let head_of d = child_of d [ "head" ]
let html_element t = html_element_of t.doc
let body t = body_of t.doc
let head t = head_of t.doc

(* the XML Name production, as far as a byte test goes: what
   createProcessingInstruction's target must be *)
let xml_name s =
  let start c = Nodes.ascii_alpha c || c = '_' || c = ':' || Char.code c >= 0x80 in
  s <> "" && start s.[0]
  && String.for_all (fun c -> start c || Nodes.ascii_digit c || c = '-' || c = '.') s

let contains s sub =
  let n = String.length s and m = String.length sub in
  let rec go i = i + m <= n && (String.sub s i m = sub || go (i + 1)) in
  go 0

(* ---- CSSOM's rule tree: a sheet's rules as JSON for the script ---- *)

(* a valid declaration's, as CSSOM holds it: a shorthand's longhands
   (Shorthand), else itself *)
let longhand_values name value =
  match Shorthand.expand name value with
  | Some l -> l
  | None -> [ (name, Cssgrammar.serialize value) ]

let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter (fun c -> match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | c when Char.code c < 0x20 -> Printf.bprintf b "\\u%04x" (Char.code c)
      | c -> Buffer.add_char b c) s;
  Buffer.add_char b '"';
  Buffer.contents b

(* a prelude's text: its tokens, whitespace one space *)
let prelude_text cvs =
  let s = Css.to_string (Css.trim cvs) in
  let b = Buffer.create (String.length s) in
  String.iteri (fun i c ->
      if Css.is_ws c then (if i > 0 && not (Css.is_ws s.[i - 1]) then Buffer.add_char b ' ')
      else Buffer.add_char b c) s;
  String.trim (Buffer.contents b)

(* a valid media query serialized (CSSOM's serialize a media query): its
   types and keywords in lower case, a feature as (name: value), a range
   or a general-enclosed as written (whitespace collapsed) *)
let rec media_query_text (q : Css.cv list) =
  let toks = List.filter (fun c -> c <> Css.Tok Css.Whitespace) q in
  String.concat " " (List.map (function
      | Css.Tok (Css.Ident i) -> String.lowercase_ascii i
      | Css.Block ('(', inner) ->
        (match List.filter (fun c -> c <> Css.Tok Css.Whitespace) inner with
         | [ Css.Tok (Css.Ident f) ] -> "(" ^ String.lowercase_ascii f ^ ")"
         | Css.Tok (Css.Ident f) :: Css.Tok Css.Colon :: _ ->
           let rec value = function Css.Tok Css.Colon :: r -> r | _ :: r -> value r | [] -> [] in
           "(" ^ String.lowercase_ascii f ^ ": " ^ prelude_text (value inner) ^ ")"
         | t when List.exists (function Css.Block ('(', _) | Css.Func _ -> true | _ -> false) t -> "(" ^ media_query_text inner ^ ")"
         | _ -> "(" ^ prelude_text inner ^ ")")
      | c -> prelude_text [ c ]) toks)

(* (a sheet's rules: [top], those of the sheet itself, where @import and
   @namespace may be, Style.top_rules; else a rule's, where they may not) *)
let rec sheet_json ?(top = true) (rules : Css.rule list) =
  let rules = if top then Style.top_rules rules else Style.nested_rules rules in
  let decls ?(check = true) (ds : Css.decl list) =
    "[" ^ String.concat "," (List.concat_map (fun (d : Css.decl) ->
        if check && not (Cssgrammar.valid d.name d.value) then []
        else List.map (fun (n, v) -> Printf.sprintf "[%s,%s,%b]" (json_string n) (json_string v) d.important)
            (if check then longhand_values d.name d.value else [ (d.name, Cssgrammar.serialize d.value) ])) ds) ^ "]" in
  let obj fields = "{" ^ String.concat "," (List.map (fun (k, v) -> json_string k ^ ":" ^ v) fields) ^ "}" in
  "[" ^ String.concat "," (List.filter_map (fun (r : Css.rule) ->
      match r with
      | Css.Style { prelude; decls = ds } ->
        Some (obj [ ("t", json_string "style"); ("sel", json_string (prelude_text prelude)); ("decls", decls ds) ])
      | Css.At { name; prelude; block } ->
        let name = String.lowercase_ascii name in
        let cond = json_string (prelude_text prelude) in
        let inner () = match block with Some b -> sheet_json ~top:false (Css.block_rules b) | None -> "[]" in
        let block_decls ?check () = match block with Some b -> decls ?check (Css.declarations b) | None -> "[]" in
        match name with
        | "media" | "supports" | "container" | "scope" | "document" | "-moz-document" | "starting-style" ->
          Some (obj [ ("t", json_string name); ("cond", cond); ("rules", inner ()) ])
        | "layer" when block <> None -> Some (obj [ ("t", json_string "layer"); ("cond", cond); ("rules", inner ()) ])
        | "layer" -> Some (obj [ ("t", json_string "layer-stmt"); ("cond", cond) ])
        | "import" ->
          (* (its parts: CSSImportRule's href, layerName, supportsText, media) *)
          Option.map (fun (i : Style.import_prelude) ->
              let opt f = function Some x -> json_string (f x) | None -> "null" in
              obj [ ("t", json_string "import"); ("cond", cond); ("href", json_string i.i_url);
                    ("layer", opt Fun.id i.i_layer); ("supports", opt prelude_text i.i_supports);
                    ("supportsOk", string_of_bool (Style.import_supported i)); ("media", json_string (prelude_text i.i_media)) ])
            (Style.import_prelude prelude)
        | "namespace" -> Some (obj [ ("t", json_string "namespace"); ("cond", cond) ])
        | "font-face" | "page" | "property" | "counter-style" | "font-palette-values" | "view-transition" ->
          Some (obj [ ("t", json_string name); ("cond", cond); ("decls", block_decls ~check:false ()) ])
        | "keyframes" | "-webkit-keyframes" ->
          let frames = match block with
            | Some b -> "[" ^ String.concat "," (List.filter_map (function
                | Css.Style { prelude; decls = ds } ->
                  Some (obj [ ("t", json_string "keyframe"); ("sel", json_string (prelude_text prelude)); ("decls", decls ds) ])
                | _ -> None) (Css.block_rules b)) ^ "]"
            | None -> "[]" in
          Some (obj [ ("t", json_string "keyframes"); ("cond", cond); ("rules", frames) ])
        | _ -> None) rules) ^ "]"

(* ---- TextDecoder's decoders (the Encoding Standard's): their state kept
   between a stream's chunks ---- *)

type text_decoder = { d : Encoding.decoder; enc : Encoding.t; ignore_bom : bool; mutable bom_seen : bool }

let text_decoders : (int, text_decoder) Hashtbl.t = Hashtbl.create 4
let text_decoder_next = ref 0

(* a string of code points 0-255 (the script's bytes, as jsd sends them, in
   UTF-8) back to its bytes *)
let bytes_of s =
  let b = Buffer.create (String.length s) in
  let n = String.length s and i = ref 0 in
  while !i < n do
    let c = Char.code s.[!i] in
    if c < 0x80 then (Buffer.add_char b s.[!i]; incr i)
    else if c land 0xE0 = 0xC0 && !i + 1 < n then
      (Buffer.add_char b (Char.chr (((c land 0x1F) lsl 6) lor (Char.code s.[!i + 1] land 0x3F) land 255)); i := !i + 2)
    else incr i
  done;
  Buffer.contents b

(* a script element's type a classic script's (JavaScript) *)
let is_js s =
  match String.lowercase_ascii (String.trim (Option.value (Dom.attr s "type") ~default:"")) with
  | "" | "text/javascript" | "application/javascript" | "application/ecmascript" | "text/ecmascript"
  | "application/x-javascript" | "text/jscript" -> true
  | _ -> false

(* ---- the operations ---- *)

(* nodes are answered as (handle, type, name) triples: the script makes
   its object of the right class without asking again *)
(* a request's times, by URL (Loader's, set by Scripts: Loader comes
   after this module): seconds since it began and since it ended, status,
   sizes, type; [] if none *)
let resource_timing : (string -> string list) ref = ref (fun _ -> [])

(* a text node's data; UTF-16 offsets (the DOM's) and UTF-8 bytes (the
   layout's) of it *)
let text_data (n : Dom.node) = match n.kind with Dom.Text { data; _ } -> data | _ -> ""
let utf16_of_byte s b =
  let b = max 0 (min b (String.length s)) in
  let u = ref 0 and i = ref 0 in
  while !i < b do
    let c = Char.code s.[!i] in
    let l = if c < 0x80 then 1 else if c < 0xE0 then 2 else if c < 0xF0 then 3 else 4 in
    u := !u + (if l = 4 then 2 else 1); i := !i + l
  done;
  !u
let byte_of_utf16 s u =
  let n = String.length s in
  let k = ref 0 and i = ref 0 in
  while !i < n && !k < u do
    let c = Char.code s.[!i] in
    let l = if c < 0x80 then 1 else if c < 0xE0 then 2 else if c < 0xF0 then 3 else 4 in
    k := !k + (if l = 4 then 2 else 1); i := !i + l
  done;
  min !i n

(* getElementById: by root (a document, a shadow root, a fragment), the
   first element of each id in tree order, made from a walk; it stands
   while the tree and the ids have not changed. A lookup after a change
   searches as before (stopping at the first) and makes the index only
   at the second lookup with no change between: a script that inserts and
   looks up in turn walks no more than before. A search of the whole
   tree took 0.5 ms a call (mynos-3a9g.89) *)
(* a root's index of ids: the elements with each (in tree order when it
   was made, those inserted since after them), the place in Dom's log of
   insertions it has seen, how many it took from it *)
type id_index = { tbl : (string, Dom.node list) Hashtbl.t; mutable seen : int; mutable added : int }
let ids_by_root : (int, int ref * id_index option ref) Hashtbl.t = Hashtbl.create 4
let ids_lock = Mutex.create ()
(* a closed page's: its media's, its wheel listeners', its documents' ids
   (Nodes.forget) *)
let () = Nodes.forget_also := (fun mine ->
    let drop t = Hashtbl.filter_map_inplace (fun id v -> if mine id then None else Some v) t in
    Mutex.protect canvas_lock (fun () -> drop videos; drop media_shown; drop video_cues);
    Mutex.protect wheel_lock (fun () ->
        Hashtbl.filter_map_inplace (fun (id, _) v -> if mine id then None else Some v) wheel_stops);
    Mutex.protect ids_lock (fun () -> drop ids_by_root)) :: !Nodes.forget_also
let by_id (root : Dom.node) id =
  let is_element (n : Dom.node) = match n.kind with Dom.Element _ -> true | _ -> false in
  let rec within (x : Dom.node) = match x.parent with Some p -> p == root || within p | None -> false in
  let search () = Dom.find (fun n -> n != root && is_element n && Dom.attr n "id" = Some id) root in
  let add tbl (n : Dom.node) = match Dom.attr n "id" with
    | Some i when i <> "" && n != root && is_element n ->
      let l = Option.value (Hashtbl.find_opt tbl i) ~default:[] in
      if not (List.memq n l) then (Hashtbl.replace tbl i (l @ [ n ]); true) else false
    | _ -> false in
  Mutex.protect ids_lock (fun () ->
      let lookups, index = match Hashtbl.find_opt ids_by_root root.id with
        | Some e -> e
        | None ->
          if Hashtbl.length ids_by_root > 32 then Hashtbl.reset ids_by_root;
          let e = (ref 0, ref None) in Hashtbl.replace ids_by_root root.id e; e in
      (* (the index brought up to date: the subtrees inserted since in this
         root, and the elements whose id changed; too many since, or more
         taken than a fresh one would hold (the removed ones stay till
         looked up), none: made anew) *)
      (match !index with
       | Some ix ->
         (match Dom.ids_since ix.seen with
          | Some (nodes, now) when ix.added + List.length nodes <= 1024 + Hashtbl.length ix.tbl ->
            (* (each node once: a subtree within another logged one) *)
            let seen = Hashtbl.create 64 in
            List.iter (fun (x : Dom.node) -> if x == root || within x then
                          Dom.walk x ~leave:ignore ~enter:(fun n ->
                              not (Hashtbl.mem seen n.id) && begin
                                Hashtbl.replace seen n.id ();
                                if add ix.tbl n then ix.added <- ix.added + 1;
                                true end)) nodes;
            ix.seen <- now
          | _ -> index := None; lookups := 0)
       | None -> ());
      match !index with
      | Some ix ->
        (* (those no longer here, or with another id now, dropped; the
           first in tree order of those left) *)
        (match Hashtbl.find_opt ix.tbl id with
         | None -> None
         | Some l ->
           (match List.filter (fun n -> Dom.attr n "id" = Some id && within n) l with
            | [] -> Hashtbl.remove ix.tbl id; None
            | [ n ] as l' -> if List.compare_lengths l l' <> 0 then Hashtbl.replace ix.tbl id l'; Some n
            | l' ->
              if List.compare_lengths l l' <> 0 then Hashtbl.replace ix.tbl id l';
              let rec path (x : Dom.node) acc = if x == root then acc else match x.parent with Some p -> path p (x :: acc) | None -> acc in
              (* (a before b: their paths from the root, at the first
                 place they part, which sibling comes first) *)
              let before a b =
                let rec go pa pb = match pa, pb with
                  | x :: ra, y :: rb when x == y -> go ra rb
                  | x :: _, y :: _ ->
                    let rec first (s : Dom.node option) = match s with Some s -> if s == x then true else if s == y then false else first s.next | None -> false in
                    first (match x.parent with Some p -> p.first_child | None -> None)
                  | [], _ -> true
                  | _, [] -> false in
                go (path a []) (path b []) in
              Some (List.fold_left (fun m n -> if before n m then n else m) (List.hd l') (List.tl l'))))
      | None ->
        incr lookups;
        if !lookups < 2 then search ()
        else begin
          let seen = Dom.ids_logged () in
          let tbl = Hashtbl.create 256 in
          Dom.iter (fun n -> ignore (add tbl n)) root;
          index := Some { tbl; seen; added = 0 };
          match Hashtbl.find_opt tbl id with Some (n :: _) -> Some n | _ -> None
        end)

(* an element's box, for "box" and "boxes": x, y, width, height, its
   border widths, then the laid out box, if a transform changes it *)
let box_of t n =
  match t.geometry.box (node t n) with
  | Some (x, y, w, h, b) ->
    let laid = match t.geometry.laid_box (node t n) with
      | Some (lx, ly, lw, lh) when (lx, ly, lw, lh) <> (x, y, w, h) -> [ lx; ly; lw; lh ] | _ -> [] in
    List.map string_of_int ([ x; y; w; h ] @ Array.to_list b @ laid)
  | None -> []

(* iframes whose initial about:blank document's load event a script's
   insertion fired (the HTML Standard's "process the iframe attributes",
   initialInsertion): the window does not fire that document's again
   (mynos-3a9g.58). By node id, the process's; its threads' *)
let iframes_loaded : (int, unit) Hashtbl.t = Hashtbl.create 8
let iframes_loaded_lock = Mutex.create ()
let iframe_loaded_at_insertion id = Mutex.protect iframes_loaded_lock (fun () -> Hashtbl.mem iframes_loaded id)
let iframe_navigated id = Mutex.protect iframes_loaded_lock (fun () -> Hashtbl.remove iframes_loaded id)
let iframe_loaded id = Mutex.protect iframes_loaded_lock (fun () -> Hashtbl.replace iframes_loaded id ())
(* iframes whose src or srcdoc a script set, to the value it had too: the
   window navigates them again (the HTML Standard processes the iframe
   attributes whenever one is set) *)
let iframes_src_set : (int, unit) Hashtbl.t = Hashtbl.create 8
let iframe_src_set_take id =
  Mutex.protect iframes_loaded_lock (fun () -> let m = Hashtbl.mem iframes_src_set id in Hashtbl.remove iframes_src_set id; m)
(* its document the initial about:blank: no srcdoc, a src none, empty or
   about:blank (the window's Blank) *)
let iframe_blank (n : Dom.node) =
  Dom.attr n "srcdoc" = None
  && (match Dom.attr n "src" with Some s -> let s = String.trim s in s = "" || s = "about:blank" | None -> true)

let rec call_ t op (args : string list) : string list =
  let h n = [ handle t n; type_tag n; node_name n ] in
  let opt = function Some n -> h n | None -> [] in
  let many l = List.concat_map h l in
  let changed () = t.changed <- true; t.version <- t.version + 1 in
  (* document.write's nested parse: up to the insertion point (or, closed,
     to the end); a script's end tag: its turn (the writer runs it, unless
     an outer script runs: then it waits for it, the parse paused) *)
  let rec doc_continue ?limited (p : Treebuilder.p) =
    (* a script-created parser's input closed (document.close): to its end *)
    let limited = match limited with Some l -> l | None -> not (p.script_created && Tokenizer.is_closed p.tok) in
    if limited then Tokenizer.limit_to_insertion p.tok;
    let r = Fun.protect ~finally:(fun () -> if limited then Tokenizer.unlimit p.tok) (fun () -> Treebuilder.pump p) in
    changed ();
    match r with
    | Treebuilder.Script_end sc when is_js sc ->
      Treebuilder.save_insertion p;
      Tokenizer.set_insertion p.tok (Some (Tokenizer.pos p.tok));
      p.nesting <- p.nesting + 1;
      let src = match Dom.attr sc "src" with Some v -> String.trim v <> "" | None -> false in
      if not src then "run" :: h sc
      else if Dom.attr sc "async" <> None || Dom.attr sc "defer" <> None then "later" :: h sc
      else begin
        (* the pending parsing-blocking script: it waits for the outer
           script (nested), or for its fetch (the writer is told: "block") *)
        p.pending_script <- Some sc;
        p.nesting <- p.nesting - 1;
        Treebuilder.restore_insertion p;
        if p.nesting > 0 then [ "done" ] else "block" :: h sc
      end
    | Treebuilder.Script_end _ | Treebuilder.Yielded -> doc_continue ~limited p
    | Treebuilder.Finished ->
      Hashtbl.filter_map_inplace (fun _ q -> if q == p then None else Some q) Treebuilder.active;
      [ "done"; "1" ]
    | Treebuilder.Suspended -> [ "done" ] in
  (* a mutation record: its type, target, added and removed nodes (counted),
     siblings, attribute's name, namespace, old value ("0": null, "1...") *)
  let records l =
    let o = function Some x -> "1" ^ x | None -> "0" in
    List.concat_map (fun (r : Nodes.record) ->
        [ r.mtype ] @ h r.target
        @ (string_of_int (List.length r.added) :: many r.added)
        @ (string_of_int (List.length r.removed) :: many r.removed)
        @ (match r.prev with Some n -> h n | None -> [ ""; ""; "" ])
        @ (match r.next with Some n -> h n | None -> [ ""; ""; "" ])
        @ [ o r.aname; o r.ans; o r.old ]) l in
  match op, args with
  | "document", [] -> h t.doc
  | "documentElement", [ d ] -> opt (Nodes.document_element (node t d))
  | "body", [ d ] -> opt (body_of (node t d))
  | "head", [ d ] -> opt (head_of (node t d))
  (* the tree's version: one more at each change (the prelude's caches) *)
  (* (the tree's changes, a script's or the parser's: document.styleSheets
     walks the tree again only after one) *)
  | "domVersion", [] -> [ string_of_int t.version ^ "." ^ string_of_int t.parsed ]
  | "byId", [ root; id ] ->
    let root = node t root in
    if id = "" then []
    else opt (by_id root id)
  | "byTagName", [ root; q ] ->
    (* the Standard's "list of elements with qualified name": HTML
       elements in an HTML document by its lower case *)
    let root = node t root in
    let html = match Dom.node_document root with Some d -> Dom.is_html_document d | None -> true in
    let lq = String.lowercase_ascii q in
    let out = ref [] in
    Dom.walk root ~leave:ignore ~enter:(fun n ->
        (match n.kind with
         | Element { ns; _ } when n != root ->
           let qn = Nodes.qualified_name n in
           if (html && ns = Dom.Html && qn = lq) || ((not html || ns <> Dom.Html) && qn = q) then out := n :: !out
         | _ -> ());
        true);
    many (List.rev !out)
  | "byTagNameNS", [ root; ns; local ] ->
    (* "*": any; "" the null namespace *)
    let root = node t root in
    let out = ref [] in
    Dom.walk root ~leave:ignore ~enter:(fun n ->
        (match n.kind with
         | Element { ns = ens; name; _ } when n != root ->
           let ns_ok = ns = "*" || Dom.ns_uri ens = (if ns = "" then None else Some ns) in
           if ns_ok && (local = "*" || name = local) then out := n :: !out
         | _ -> ());
        true);
    many (List.rev !out)
  | "getAttrNode", [ n; q ] ->
    (match Nodes.find_attr (node t n) q with
     | Some a -> [ Option.value (Dom.attr_ns_uri a.ans) ~default:""; Option.value (Dom.attr_prefix a) ~default:""; Dom.attr_local a ]
     | None -> [])
  | "content", [ n ] -> opt (node t n).content
  (* ---- character data, by UTF-16 offsets (the ranges in it follow) ---- *)
  | "replaceData", [ n; offset; count; data ] ->
    Nodes.replace_data (node t n) (int_of_string offset) (int_of_string count) data; changed (); []
  | "setData", [ n; data ] ->
    let n = node t n in Nodes.replace_data n 0 (Nodes.length n) data; changed (); []
  | "splitText", [ n; offset ] -> let r = Nodes.split_text (node t n) (int_of_string offset) in changed (); h r
  (* ---- live ranges (§5): by number ---- *)
  | "rangeNew", [ d ] -> [ string_of_int (Nodes.range_new (node t d)) ]
  | "rangeGet", [ id ] ->
    let r = Nodes.range (int_of_string id) in
    h r.sc @ [ string_of_int r.so ] @ h r.ec @ [ string_of_int r.eo ]
  | "rangeSet", [ id; which; n; offset ] ->
    let off = match int_of_string_opt offset with Some o when o >= 0 -> o | _ -> max_int in
    Nodes.set_boundary (Nodes.range (int_of_string id)) ~start:(which = "start") (node t n) off; []
  | "rangeSetRel", [ id; which; n ] ->
    (* setStartBefore, setStartAfter, setEndBefore, setEndAfter *)
    let n = node t n and r = Nodes.range (int_of_string id) in
    let p = Nodes.parent_of n and i = Nodes.index n in
    (match which with
     | "startBefore" -> Nodes.set_boundary r ~start:true p i
     | "startAfter" -> Nodes.set_boundary r ~start:true p (i + 1)
     | "endBefore" -> Nodes.set_boundary r ~start:false p i
     | _ -> Nodes.set_boundary r ~start:false p (i + 1));
    []
  | "rangeCollapse", [ id; to_start ] ->
    let r = Nodes.range (int_of_string id) in
    if to_start = "1" then (r.ec <- r.sc; r.eo <- r.so) else (r.sc <- r.ec; r.so <- r.eo); []
  | "rangeSelect", [ id; n ] -> Nodes.select_node (Nodes.range (int_of_string id)) (node t n); []
  | "rangeSelectContents", [ id; n ] -> Nodes.select_contents (Nodes.range (int_of_string id)) (node t n); []
  | "rangeCompare", [ id; how; other ] ->
    let a = Nodes.range (int_of_string id) and b = Nodes.range (int_of_string other) in
    if Nodes.root a.sc != Nodes.root b.sc then raise (Nodes.Dom_error ("WrongDocumentError", "ranges in different trees"));
    let this_pt, other_pt = match how with
      | "0" -> ((a.sc, a.so), (b.sc, b.so)) | "1" -> ((a.ec, a.eo), (b.sc, b.so))
      | "2" -> ((a.ec, a.eo), (b.ec, b.eo)) | _ -> ((a.sc, a.so), (b.ec, b.eo)) in
    [ string_of_int (Nodes.bp_position this_pt other_pt) ]
  | "rangeComparePoint", [ id; n; offset ] ->
    let off = match int_of_string_opt offset with Some o when o >= 0 -> o | _ -> max_int in
    [ string_of_int (Nodes.compare_point (Nodes.range (int_of_string id)) (node t n) off) ]
  | "rangeIntersects", [ id; n ] -> [ (if Nodes.intersects (Nodes.range (int_of_string id)) (node t n) then "1" else "0") ]
  | "rangeCommon", [ id ] -> h (Nodes.common_ancestor (Nodes.range (int_of_string id)))
  | "rangeExtract", [ id ] -> let f = Nodes.contents ~keep:false (Nodes.range (int_of_string id)) in changed (); h f
  | "rangeClone", [ id ] -> h (Nodes.contents ~keep:true (Nodes.range (int_of_string id)))
  | "rangeDelete", [ id ] -> Nodes.delete_contents (Nodes.range (int_of_string id)); changed (); []
  | "rangeInsert", [ id; n ] -> Nodes.insert_node (Nodes.range (int_of_string id)) (node t n); changed (); []
  | "rangeSurround", [ id; n ] -> Nodes.surround (Nodes.range (int_of_string id)) (node t n); changed (); []
  | "rangeText", [ id ] -> [ Nodes.range_text (Nodes.range (int_of_string id)) ]
  | "rangeCopy", [ id ] ->
    let r = Nodes.range (int_of_string id) in
    let d = Option.value (Dom.node_document r.sc) ~default:r.sc in
    let c = Nodes.range_new d in
    let rc = Nodes.range c in
    rc.sc <- r.sc; rc.so <- r.so; rc.ec <- r.ec; rc.eo <- r.eo;
    [ string_of_int c ]
  (* ---- shadow trees: "1" true *)
  | "attachShadow", [ e; mode; df; sa; cl; se ] ->
    (* a change: the host's light children no longer drawn unless slotted *)
    let r = h (Nodes.attach_shadow (node t e) ~mode ~delegates_focus:(df = "1") ~slot_assignment:sa ~clonable:(cl = "1")
                 ~serializable:(se = "1")) in
    changed (); r
  | "shadowRootOf", [ e ] -> opt (node t e).shadow
  (* ---- the window's named properties (the HTML Standard's §7.2.2.3):
     ids, and embed's, form's, img's, object's names ---- *)
  (* the HTML Standard's named access on the Window object: the target
     names of the document's child navigables first (its iframes' and
     frames' names: Ariadne's target names, as a link's target finds
     them), then the names of embed, form, img, object, then ids *)
  (* (with "frames": first whether the subtree has an iframe, "1" or "0",
     for the window's indexed properties) *)
  | "namedProps", (d :: ([] | [ "frames" ] as frames)) ->
    let seen = Hashtbl.create 64 and out = ref [] and has_frame = ref false in
    let add v = if v <> "" && not (Hashtbl.mem seen v) then (Hashtbl.replace seen v (); out := v :: !out) in
    Dom.iter (fun n ->
        if is_element n && Dom.ns n = Some Dom.Html && List.mem (Dom.name n) [ "iframe"; "frame" ] then begin
          if Dom.name n = "iframe" then has_frame := true;
          Option.iter add (Dom.attr n "name")
        end) (node t d);
    Dom.iter (fun n ->
        if is_element n then begin
          (match Dom.ns n, Dom.attr n "name" with
           | Some Dom.Html, Some v when List.mem (Dom.name n) [ "embed"; "form"; "img"; "object" ] -> add v
           | _ -> ());
          Option.iter add (Dom.attr n "id")
        end) (node t d);
    (if frames = [] then [] else [ (if !has_frame then "1" else "0") ]) @ List.rev !out
  (* a named property that is a child navigable's target name: its
     iframe (or frame), the first in tree order; its window is the
     property's value (the prelude's contentWindow) *)
  | "namedFrame", [ d; name ] ->
    (match Dom.find (fun n -> is_element n && Dom.ns n = Some Dom.Html
                             && List.mem (Dom.name n) [ "iframe"; "frame" ] && Dom.attr n "name" = Some name) (node t d) with
     | Some n -> h n
     | None -> [])
  | "namedGet", [ d; name ] ->
    let out = ref [] in
    Dom.iter (fun n ->
        if is_element n
        && (Dom.attr n "id" = Some name
            || (Dom.ns n = Some Dom.Html && List.mem (Dom.name n) [ "embed"; "form"; "img"; "object" ]
                && Dom.attr n "name" = Some name)) then out := n :: !out) (node t d);
    many (List.rev !out)
  (* ---- custom elements' state ---- *)
  | "setIs", [ n; v ] -> Hashtbl.replace Nodes.is_values (node t n).id v; []
  | "isValue", [ n ] -> (match Hashtbl.find_opt Nodes.is_values (node t n).id with Some v -> [ v ] | None -> [])
  | "ceDefined", [ n ] -> Hashtbl.replace Nodes.ce_custom (node t n).id (); changed (); []
  | "ceDefined", [ n; fa ] ->
    let n = node t n in
    Hashtbl.replace Nodes.ce_custom n.id ();
    if fa = "1" then Hashtbl.replace Nodes.face n.id ();
    changed (); []
  | "shadowInfo", [ r ] ->
    (match Nodes.shadow_info (node t r) with
     | Some i -> [ i.mode; (if i.delegates_focus then "1" else ""); i.slot_assignment; (if i.clonable then "1" else "");
                   (if i.serializable then "1" else "") ]
     | None -> [])
  | "shadowHost", [ r ] -> opt (node t r).host
  | "assignedSlot", [ n ] -> opt (Nodes.find_slot ~open_only:true (node t n))
  | "assignedSlotAny", [ n ] -> opt (Nodes.find_slot (node t n))
  | "assignedNodes", [ s; flatten ] ->
    let s = node t s in
    many (if flatten = "1" then Nodes.flattened s else Nodes.find_slottables s)
  | "slotAssign", s :: nodes ->
    (* assign(): these nodes now this slot's, taken from any other's *)
    let s = node t s and nodes = List.map (node t) nodes in
    let keys = Hashtbl.fold (fun k _ acc -> k :: acc) Nodes.manual [] in
    List.iter (fun k ->
        let l = Hashtbl.find Nodes.manual k in
        Hashtbl.replace Nodes.manual k (List.filter (fun x -> not (List.exists (fun y -> y == x) nodes)) l)) keys;
    Hashtbl.replace Nodes.manual s.id nodes; Dom.mutated (); changed (); []
  | "replaceAll", [ p; c ] ->
    let p = node t p and c = node t c in
    Nodes.ensure_pre_insert_validity c p None [];
    Nodes.replace_all (Some c) p; changed (); []
  | "parseDocument", [ text; ctype ] ->
    (* DOMParser: HTML's parser, or XML's (not well-formed: a parsererror document) *)
    if ctype = "text/html" then h (Html.parse text)
    else h (try Xml.parse ~ctype text with Xml.Error (line, m) -> Xml.error_document ~ctype (line, m))
  (* ---- documents, nodes made (the DOM Standard's §4.5, §4.5.1) ---- *)
  | "newDocument", [ ctype ] -> h (Dom.document ~ctype ())
  | "docInfo", [ d ] ->
    let d = node t d in
    [ Dom.content_type d;
      (match d.kind with Document { quirks = Dom.Quirks; _ } -> "BackCompat" | _ -> "CSS1Compat") ]
  | "setQuirks", [ d; q ] ->
    Dom.set_quirks (node t d) (match q with "quirks" -> Dom.Quirks | "limited" -> Dom.Limited_quirks | _ -> Dom.No_quirks); []
  | "create", [ d; name ] -> h (Nodes.create_element_simple (node t d) name)
  | "createNS", [ d; ns; qname ] -> h (Nodes.create_element_ns (node t d) (Some ns) qname)
  | "createText", [ d; s ] -> h (Nodes.made (node t d) (Dom.text s))
  | "createCdata", [ d; s ] -> h (Nodes.made (node t d) (Dom.cdata s))
  | "createComment", [ d; s ] -> h (Nodes.made (node t d) (Dom.comment s))
  | "createFragment", [ d ] -> h (Nodes.made (node t d) (Dom.fragment ()))
  | "createPi", [ d; target; data ] ->
    if not (xml_name target) then raise (Nodes.Dom_error ("InvalidCharacterError", "'" ^ target ^ "' is not a name"));
    if contains data "?>" then raise (Nodes.Dom_error ("InvalidCharacterError", "the data has ?>"));
    h (Nodes.made (node t d) (Dom.pi target data))
  | "createDoctype", [ d; name; public_id; system_id ] ->
    if not (Nodes.valid_doctype_name name) then
      raise (Nodes.Dom_error ("InvalidCharacterError", "'" ^ name ^ "' is not a valid doctype name"));
    h (Nodes.made (node t d) (Dom.doctype ~public_id ~system_id name))
  | "doctypeInfo", [ n ] ->
    (match (node t n).kind with
     | Doctype { name; public_id; system_id } -> [ name; public_id; system_id ]
     | _ -> [])
  | "ownerDocument", [ n ] ->
    let n = node t n in
    (match n.kind with
     | Document _ -> []
     | _ -> h (Option.value (Dom.node_document n) ~default:t.doc))
  | "elementNs", [ n ] ->
    (match (node t n).kind with
     | Element { name; ns; prefix; _ } ->
       [ (match Dom.ns_uri ns with Some u -> "1" ^ u | None -> "0"); prefix; name ]
     | _ -> [])
  | "adopt", [ d; n ] -> Nodes.adopt (node t n) (node t d); changed (); []
  | "clone", [ n; deep ] -> h (Nodes.clone ~deep:(deep = "1") (node t n))
  | "import", [ d; n; deep ] -> h (Nodes.clone ~doc:(node t d) ~deep:(deep = "1") (node t n))
  | "isEqual", [ a; b ] -> [ (if Nodes.equals (node t a) (node t b) then "1" else "0") ]
  | "position", [ a; b ] -> [ string_of_int (Nodes.position (node t a) (node t b)) ]
  | "lookupNs", [ n; prefix ] ->
    (* prefix: "0" null, "1..." a string *)
    let prefix = if prefix = "0" then None else Some (String.sub prefix 1 (String.length prefix - 1)) in
    (match Nodes.locate_namespace (node t n) prefix with Some u -> [ u ] | None -> [])
  | "lookupPrefix", [ n; ns ] -> (match Nodes.lookup_prefix (node t n) ns with Some p -> [ p ] | None -> [])
  | "replaceChild", [ p; nw; old ] ->
    let r = Nodes.replace (node t old) (node t nw) (node t p) in changed (); h r
  | "removeChild", [ p; c ] -> let r = Nodes.pre_remove (node t c) (node t p) in changed (); h r
  | ("query" | "queryAll"), [ root; sel ] ->
    let run () =
      let r = node t root in
      many (Selector.with_scope r (fun () ->
          timed_query t.clock op r sel (fun () -> matcher_of sel) (fun m -> query ~first:(op = "query") r m))) in
    (* (a query asked again, nothing changed since: its answer kept.
       Repubblica's querySelector("base[href]"), no <base>, the whole
       document walked: 471 times a minute, 1.6 ms each) *)
    if String.contains sel ':' then run ()
    else begin
      let stamp = (Atomic.get Dom.mutations, Atomic.get Dom.attr_changes) in
      if t.qstamp <> stamp then (Hashtbl.reset t.qcache; t.qstamp <- stamp);
      let k = op ^ "\000" ^ root ^ "\000" ^ sel in
      match Hashtbl.find_opt t.qcache k with
      | Some r -> r
      | None -> let r = run () in if Hashtbl.length t.qcache < 512 then Hashtbl.replace t.qcache k r; r
    end
  (* (the shadow-including descendants that match, in shadow-including
     tree order: the custom element upgrades') *)
  | "queryAllDeep", [ root; sel ] -> many (query_deep (node t root) (matcher_of sel))
  | "byTag", [ root; tag ] ->
    let tag = String.lowercase_ascii tag in
    many (query (node t root) (matcher_of (if tag = "*" then "*" else tag)))
  | "byClass", [ root; cls ] ->
    let names = List.filter (fun c -> c <> "") (String.split_on_char ' ' cls) in
    let out = ref [] in
    Dom.walk (node t root) ~leave:ignore ~enter:(fun n ->
        if is_element n && n != node t root && List.for_all (fun c -> List.mem c (Dom.classes n)) names then
          out := n :: !out;
        true);
    many (List.rev !out)
  (* (the element itself the scoping root, :scope) *)
  | "matches", [ n; sel ] -> let n = node t n in [ if Selector.with_scope n (fun () -> matcher_of sel n) then "1" else "0" ]
  | "closest", [ n; sel ] ->
    let sels = selectors sel and n = node t n in
    let rec up (x : Dom.node) =
      if is_element x && Selector.any sels x then Some x
      else match x.parent with Some p -> up p | None -> None in
    opt (Selector.with_scope n (fun () -> up n))
  | "info", [ n ] -> let n = node t n in [ string_of_int (node_type n); node_name n ]
  | "parent", [ n ] -> opt (node t n).parent
  (* DOM 4.4, getRootNode: its tree's root, through shadow roots to their
     hosts' trees if composed; in one call (isConnected, at every check a
     call a level: 38 000 a 10 s on YouTube's watch page loading) *)
  | "root", [ n; composed ] ->
    let rec up (n : Dom.node) = match n.parent with
      | Some p -> up p
      | None when composed = "1" && Nodes.is_shadow_root n -> (match n.host with Some h -> up h | None -> n)
      | None -> n in
    h (up (node t n))
  | "children", [ n ] -> many (Dom.children (node t n))
  (* a node's first and last children (the prelude's firstChild,
     lastChild): all of its children, "a" first, when they are 500 or
     fewer (each one's parent and siblings known to the prelude, a walk's
     next steps); else the two, "e" first: a long list's first child after
     each change of the tree was all of it, 2000 handles made, 0.27 ms on
     x86-64 (mynos-3a9g.89.8) *)
  | "ends", [ n ] ->
    let n = node t n in
    let rec few k = function None -> true | Some (c : Dom.node) -> k < 500 && few (k + 1) c.next in
    if few 0 n.first_child then "a" :: many (Dom.children n) else "e" :: opt n.first_child @ opt n.last_child
  | "elements", [ n ] -> many (List.filter is_element (Dom.children (node t n)))
  | "next", [ n ] -> opt (node t n).next
  | "prev", [ n ] -> opt (node t n).prev
  (* ---- attributes (§4.9): ns "" is null ---- *)
  | "getAttr", [ n; k ] -> (match Nodes.find_attr (node t n) k with Some a -> [ a.value ] | None -> [])
  | "getAttrNS", [ n; ns; local ] ->
    (match Nodes.find_attr_ns (node t n) (Some ns) local with Some a -> [ a.value ] | None -> [])
  | "setAttr", [ n; k; v ] ->
    let e = node t n in
    (* (set to the value it has: no change the cascade or the layout can
       see, though the DOM's records it; an animation's script that sets
       its element's style each frame, unchanged, laid the page out again
       each time: madebyigor.com) *)
    let same = Dom.attr e k = Some v in
    (* (ARIADNE_DEBUG: a style attribute set anew, where the old and the
       new first differ, a few a run: what a script's style writes change) *)
    if debug_queries && not same && k = "style" && !style_diffs_told < 3000 then begin
      incr style_diffs_told;
      let o = Option.value (Dom.attr e k) ~default:"(none)" in
      let n = String.length o and m = String.length v in
      let rec first i = if i < n && i < m && o.[i] = v.[i] then first (i + 1) else i in
      let i = first 0 in
      let cut s = let a = max 0 (i - 20) in String.sub s a (min 70 (String.length s - a)) in
      !slow_query_log (Printf.sprintf "style set: %s.%s at %d of %d/%d: %S -> %S" (node_name e)
                         (Option.value (Dom.attr e "class") ~default:"") i n m (cut o) (cut v))
    end;
    Nodes.set_attribute e k v;
    if not same then changed ();
    (* an img's source: fetched even out of the document (the HTML
       Standard's "update the image data") *)
    let k = String.lowercase_ascii k in
    if (k = "src" || k = "srcset") && Dom.is_html e "img" then Hashtbl.replace t.images_watched e.id e;
    (* an iframe's: navigated again, even to the URL it has (srcdoc
       first: a src set under one changes nothing) *)
    let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
    if (k = "srcdoc" || (k = "src" && Dom.attr e "srcdoc" = None)) && Dom.is_html e "iframe"
       && (match (root e).kind with Dom.Document _ -> true | _ -> false) then begin
      Mutex.protect iframes_loaded_lock (fun () -> Hashtbl.replace iframes_src_set e.id ());
      if same then changed ()
    end;
    []
  (* (an img's state, its pixels: its document's page's, which fetched its
     picture, the asking realm's or another of its agent) *)
  | "imageState", [ n ] -> let n = node t n in (owner_of t n).image_state n
  | "imagePixels", [ n ] -> let n = node t n in (owner_of t n).image_pixels n
  | "decodePicture", [ data ] -> t.decode_picture (bytes_of data)
  (* an origin the user set as potentially trustworthy (Secure Contexts
     lets a user agent be told so): ARIADNE_TRUSTWORTHY, origins
     separated by commas *)
  | "csp", [] -> Mutex.protect doc_csp_lock (fun () -> Option.value (Hashtbl.find_opt doc_csp t.doc.Dom.id) ~default:[])
  (* WebSockets: the window's connections (Websocket's, set by Scripts) *)
  | ("wsOpen" | "wsSend" | "wsClose" | "wsPoll" | "wsDrop") as op, args -> t.websocket op args
  | "mediaShow", [ n; paused; time; duration; muted ] ->
    let e = node t n in
    let f s = Option.value (float_of_string_opt s) ~default:Float.nan in
    Mutex.protect canvas_lock (fun () ->
        Hashtbl.replace media_shown e.Dom.id { m_paused = paused = "1"; m_time = f time; m_duration = f duration; m_muted = muted = "1" };
        incr media_gen);
    []
  (* a video's cues to draw, nine strings each (the prelude's ttDisplay) *)
  | "videoCues", n :: items ->
    let e = node t n in
    let num s = float_of_string_opt s in
    let rec cues = function
      | text :: line :: snap :: la :: pos :: pa :: size :: align :: vertical :: rest ->
        { c_text = text; c_line = num line; c_snap = snap = "1"; c_line_align = la; c_position = num pos;
          c_position_align = pa; c_size = Option.value (num size) ~default:100.; c_align = align; c_vertical = vertical }
        :: cues rest
      | _ -> [] in
    let l = cues items in
    Mutex.protect canvas_lock (fun () ->
        if l = [] then Hashtbl.remove video_cues e.Dom.id else Hashtbl.replace video_cues e.Dom.id l;
        incr media_gen);
    []
  (* a video's resource: its node's, for the window *)
  | "mediaOpen", [ url; hint; cred; video; n ] ->
    let e = node t n in
    let r = t.media "mediaOpen" [ url; hint; cred; video ] in
    (match r with
     | [ id ] when id <> "" ->
       Mutex.protect canvas_lock (fun () -> Hashtbl.replace videos e.Dom.id { v_res = id; v_w = 0; v_h = 0 }; incr media_gen)
     | _ -> ());
    r
  (* the camera's pictures (a getUserMedia video track's session): its node's *)
  | "mediaOpenCam", [ n ] ->
    let e = node t n in
    let r = t.media "mediaOpenCam" [] in
    (match r with
     | [ id ] when id <> "" ->
       Mutex.protect canvas_lock (fun () -> Hashtbl.replace videos e.Dom.id { v_res = id; v_w = 0; v_h = 0 }; incr media_gen)
     | _ -> ());
    r
  (* a call's received video (a remote track's session): its node's *)
  | "mediaOpenRtc", [ token; n ] ->
    let e = node t n in
    let r = t.media "mediaOpenRtc" [ token ] in
    (match r with
     | [ id ] when id <> "" ->
       Mutex.protect canvas_lock (fun () -> Hashtbl.replace videos e.Dom.id { v_res = id; v_w = 0; v_h = 0 }; incr media_gen)
     | _ -> ());
    r
  (* a MediaSource's resource (V2): a video's, its node's *)
  | "mediaOpenMse", [ source; video; n ] ->
    let e = node t n in
    let r = t.media "mediaOpenMse" [ source; video ] in
    (match r with
     | [ id ] when id <> "" && video = "1" ->
       Mutex.protect canvas_lock (fun () -> Hashtbl.replace videos e.Dom.id { v_res = id; v_w = 0; v_h = 0 }; incr media_gen)
     | _ -> ());
    r
  (* a node's, or its window's, wheel listeners may stop the scroll *)
  | "wheelStops", [ n; on; may ] ->
    let k = ((node t n).Dom.id, on = "window") in
    Mutex.protect wheel_lock (fun () -> if may = "1" then Hashtbl.replace wheel_stops k () else Hashtbl.remove wheel_stops k);
    []
  (* its video's own size: the layout's *)
  | "mediaVideo", [ n; w; h ] ->
    let e = node t n in
    Mutex.protect canvas_lock (fun () ->
        match Hashtbl.find_opt videos e.Dom.id with
        | Some v -> v.v_w <- int_of_string w; v.v_h <- int_of_string h; incr media_gen
        | None -> ());
    changed (); []
  (* media elements' resources (Media_element's, set by Scripts) *)
  | ("mediaCanPlay" | "mediaOpen" | "mediaPlay" | "mediaPause" | "mediaVolume" | "mediaSeek" | "mediaPoll"
    | "mediaDrop" | "mediaHold" | "mediaAutoplay" | "mediaRoute" | "mediaQuality" | "mediaHwVideo") as op, args -> t.media op args
  (* the User-Agent (navigator.userAgent: the requests' own) and the
     processor (navigator.platform, oscpu) *)
  | "userAgent", [] -> let u, m = !user_agent in [ u; m ]
  | "pdfViewer", [] -> [ if !pdf_viewer () then "1" else "0" ]
  (* (with the document's entries: the current one, their number, how it
     changed: push, replace, traverse) *)
  | "urlChanged", u :: rest ->
    t.url_now <- Some u; t.url_here <- Some u;
    (match rest with
     | [ at; n; how ] ->
       (match int_of_string_opt at, int_of_string_opt n with
        | Some at, Some n -> t.history_at <- (at, n) | _ -> ());
       if how = "push" then t.history_pushed <- true
     | _ -> ());
    []
  (* window.stop(): a navigation asked for and not begun, dropped *)
  | "stopNavigation", [] -> t.navigation <- None; t.submit_request <- None; []
  (* (ARIADNE_PRESCRIPT: a file's script run in each page before its own,
     as a developer's: what to watch from the start) *)
  | "prescript", [] ->
    (match Sys.getenv_opt "ARIADNE_PRESCRIPT" with
     | Some f when f <> "" -> (try [ In_channel.with_open_bin f In_channel.input_all ] with _ -> [])
     | _ -> [])
  (* (ARIADNE_DEBUG: the scripts' own traces too, webrtc.js's) *)
  | "debugging", [] -> if Sys.getenv_opt "ARIADNE_DEBUG" <> None then [ "1" ] else []
  | "trustworthy", [ origin ] ->
    (match Sys.getenv_opt "ARIADNE_TRUSTWORTHY" with
     | Some l when List.mem origin (List.map String.trim (String.split_on_char ',' l)) -> [ "1" ]
     | _ -> [])
  (* a CSS colour (a canvas's styles): red, green, blue, alpha (0-255) *)
  | "cssColor", [ c ] ->
    (match Style.color ~current:0 (Css.parse_values c) with
     | Some c -> let v = Argb.rgb c in List.map string_of_int [ (v lsr 16) land 255; (v lsr 8) land 255; v land 255; Argb.alpha c ]
     | None -> [])
  | "canvasText", [ family; weight; italic; size; s; mask ] -> canvas_text t family weight italic size s mask
  (* Web Animations: an element's script animations, all of them, in
     their composite order (the prelude's encoding: animSet's) *)
  (* a CSS animation's and transition's state, for their Web Animations
     objects: "A", name, index, start, paused at ("": running; the epoch's
     ms), duration, delay (ms), iterations, direction, fill, timing,
     cancelled; "T", property, start (its delay's end), duration (ms) *)
  | "cssAnims", n :: pseudo ->
    let e = node t n in
    (* (a ::before's or ::after's: under its box's id) *)
    let key = match pseudo with [ ("before" | "after") as w ] -> Dom.generated_id e w | _ -> e.id in
    let rec doc_of (x : Dom.node) = match x.kind, x.parent, x.host with
      | Dom.Document _, _, _ -> x.id
      | _, Some p, _ -> doc_of p
      | _, None, Some h -> doc_of h
      | _ -> x.id in
    let doc_id = doc_of e in
    let ms f = Printf.sprintf "%.3f" (f *. 1000.) in
    Mutex.protect Style.anim_lock (fun () ->
        let starts = Option.value (Hashtbl.find_opt Style.anim_starts key) ~default:[] in
        let info = Option.value (Hashtbl.find_opt Style.anim_info key) ~default:[] in
        (* (CSS Animations 1: animation-name none, or a name no @keyframes
           rule of the document has, makes no animation; getAnimations()
           gave an object for each) *)
        let has_rule name = match Hashtbl.find_opt Style.doc_keyframes doc_id with
          | Some kt -> Hashtbl.mem kt name | None -> false in
        let anims = List.concat_map (fun (name, i, start, paused) ->
            match List.find_opt (fun (nm, j, _, _, _, _, _, _) -> nm = name && j = i) info with
            | _ when name = "none" || not (has_rule name) -> []
            | None -> []
            | Some (_, _, dur, delay, iters, dir, fill, timing) ->
              let cancelled = match Hashtbl.find_opt Style.css_holds (key, name, i) with Some h -> h.h_cancelled | None -> false in
              (* its keyframes: each offset, declarations' count, (property, value) pairs *)
              let frames = match Hashtbl.find_opt Style.doc_keyframes doc_id with
                | Some kt -> Option.value (Hashtbl.find_opt kt name) ~default:[]
                | None -> [] in
              let frames = List.concat_map (fun (offs, ds) -> List.map (fun o -> (o, ds)) offs) frames in
              let frames = List.stable_sort (fun (a, _) (b, _) -> compare a b) frames in
              [ "A"; name; string_of_int i; ms start; (match paused with Some p -> ms p | None -> ""); ms dur; ms delay;
                (if iters = infinity then "inf" else Printf.sprintf "%g" iters); dir; fill; timing; (* (ended, as the styles' last pass found it: "2") *)
                (if cancelled then "1" else if Hashtbl.find_opt Style.anim_phases (key, name, i) = Some max_int then "2" else "0");
                (* (its serial: the same animation's at another index) *)
                string_of_int (Option.value (Hashtbl.find_opt Style.anim_serials (key, name, i)) ~default:0);
                string_of_int (List.length frames) ]
              @ List.concat_map (fun (o, (ds : Css.decl list)) ->
                  Printf.sprintf "%g" o :: string_of_int (List.length ds)
                  :: List.concat_map (fun (d : Css.decl) -> [ d.name; String.trim (Css.to_string d.value) ]) ds) frames)
            starts in
        let trans = List.concat_map (fun (prop, _, _, start, dur, _) -> [ "T"; prop; ms start; ms dur ])
            (Option.value (Hashtbl.find_opt Style.trans_running key) ~default:[]) in
        trans @ anims)
  (* the elements of a subtree with CSS animations or transitions, in tree order *)
  | "cssAnimated", [ n ] ->
    let root = node t n in
    let ids = Mutex.protect Style.anim_lock (fun () ->
        let h = Hashtbl.create 8 in
        Hashtbl.iter (fun id _ -> Hashtbl.replace h id ()) Style.anim_starts;
        Hashtbl.iter (fun id _ -> Hashtbl.replace h id ()) Style.trans_running;
        h) in
    if Hashtbl.length ids = 0 then []
    else begin
      (* (its pseudo-elements' too, "handle::before": the owning elements'
         order of CSS Animations 2 as WPT's getAnimations tests have it, an
         element, its ::before, its ::after, then its descendants) *)
      let out = ref [] in
      let add (x : Dom.node) w = if Hashtbl.mem ids (Dom.generated_id x w) then out := (handle t x ^ "::" ^ w) :: !out in
      Dom.iter (fun (x : Dom.node) -> if Hashtbl.mem ids x.id then out := handle t x :: !out; add x "before"; add x "after") root;
      List.rev !out
    end
  (* a script's hold on a CSS animation: pause, play, cancel, or a new
     start ("seek", the epoch's ms; a paused one's paused time kept) *)
  | "cssAnimCtl", n :: name :: i :: what :: arg :: pseudo ->
    let e = node t n and i = int_of_string i in
    let key = match pseudo with [ ("before" | "after") as w ] -> Dom.generated_id e w | _ -> e.id in
    Mutex.protect Style.anim_lock (fun () ->
        let h = match Hashtbl.find_opt Style.css_holds (key, name, i) with
          | Some h -> h
          | None when i < 0 -> { Style.h_paused = None; h_cancelled = false }
          | None -> let h = { Style.h_paused = None; h_cancelled = false } in Hashtbl.replace Style.css_holds (key, name, i) h; h in
        (* (its state now, as the next style pass would make it: a
           script reads its playState at once, CSS Animations 2) *)
        let now = !Style.clock () in
        let turn f = match Hashtbl.find_opt Style.anim_starts key with
          | Some l -> Hashtbl.replace Style.anim_starts key
                        (List.map (fun ((nm, j, _, _) as x) -> if nm = name && j = i then f x else x) l)
          | None -> () in
        (match what with
         | "pause" -> h.h_paused <- Some true;
           turn (function (nm, j, st, None) -> (nm, j, st, Some now) | x -> x)
         | "play" -> h.h_paused <- Some false; h.h_cancelled <- false;
           turn (function (nm, j, st, Some at) -> (nm, j, st +. (now -. at), None) | x -> x)
         | "cancel" when i < 0 ->
           (* (a transition's, by its property: dropped, its value the
              element's own at once, transitioncancel told) *)
           (match Hashtbl.find_opt Style.trans_running key with
            | Some l ->
              let gone, keep = List.partition (fun (p, _, _, _, _, _) -> p = name) l in
              Style.cancel_transitions e gone ~now;
              if keep = [] then Hashtbl.remove Style.trans_running key else Hashtbl.replace Style.trans_running key keep
            | None -> ())
         | "cancel" -> h.h_cancelled <- true
         | "seek" when i < 0 ->
           (* (a transition's: its property for the name) *)
           let st = float_of_string arg /. 1000. in
           (match Hashtbl.find_opt Style.trans_running key with
            | Some l -> Hashtbl.replace Style.trans_running key
                          (List.map (fun ((p, f, tv, _, d, tf) as x) -> if p = name then (p, f, tv, st, d, tf) else x) l)
            | None -> ())
         | "seek" ->
           let st = float_of_string arg /. 1000. in
           (match Hashtbl.find_opt Style.anim_starts key with
            | Some l -> Hashtbl.replace Style.anim_starts key
                          (List.map (fun ((nm, j, _, p) as x) -> if nm = name && j = i then (nm, j, st, p) else x) l)
            | None -> ())
         | _ -> ()));
    changed (); []
  | "animSet", n :: rest ->
    let e = node t n in
    let anims = script_anims_of rest in
    Mutex.protect Style.anim_lock (fun () ->
        if anims = [] then Hashtbl.remove Style.script_anims e.id else Hashtbl.replace Style.script_anims e.id anims;
        Style.script_n := Hashtbl.length Style.script_anims);
    changed (); []
  (* a canvas's bitmap as its scripts drew it (RGBA, not premultiplied):
     the window draws it (none: 0 by 0) *)
  | "canvasPixels", [ n; w; h; data ] ->
    let n = node t n and w = int_of_string w and h = int_of_string h in
    let d = bytes_of data in
    if w <= 0 || h <= 0 || String.length d <> w * h * 4 then
      Mutex.protect canvas_lock (fun () -> Hashtbl.remove t.canvases n.id; incr canvas_gen)
    else begin
      (* (kept as RGBA: the window converts it, in C, as it scales it) *)
      Mutex.protect canvas_lock (fun () ->
          incr canvas_gen; Hashtbl.replace t.canvases n.id (w, h, d, !canvas_gen))
    end;
    []
  | "setAttrNS", [ n; ns; k; v ] -> Nodes.set_attribute_ns (node t n) (Some ns) k v; changed (); []
  | "removeAttr", [ n; k ] -> Nodes.remove_attribute (node t n) k; changed (); []
  | "removeAttrNS", [ n; ns; local ] -> Nodes.remove_attribute_ns (node t n) (Some ns) local; changed (); []
  | "attrNames", [ n ] -> List.map (fun (a : Dom.attr) -> a.name) (Dom.attrs (node t n))
  | "attrList", [ n ] ->
    (* each: its namespace ("" none), prefix ("" none), local name, value *)
    List.concat_map (fun (a : Dom.attr) ->
        [ Option.value (Dom.attr_ns_uri a.ans) ~default:""; Option.value (Dom.attr_prefix a) ~default:"";
          Dom.attr_local a; a.value ]) (Dom.attrs (node t n))
  | "text", [ n ] ->
    let n = node t n in
    (match n.kind with
     | Text { data } | Comment { data } | Pi { data; _ } -> [ data ]
     | Document _ | Doctype _ -> []
     | _ -> [ Dom.text_content n ])
  | "setText", [ n; s ] ->
    let n = node t n in
    (match n.kind with
     | Text _ -> Nodes.set_data n s; changed ()
     | Comment _ | Pi _ -> Nodes.set_data n s
     | Document _ | Doctype _ -> ()
     | _ ->
       let txt = if s = "" then None else Some (Nodes.made (Option.value (Dom.node_document n) ~default:t.doc) (Dom.text s)) in
       replace_children t n txt);
    []
  | "html", [ n ] -> [ inner_html (node t n) ]
  | "outerHtml", [ n ] -> [ outer_html (node t n) ]
  | "setHtml", [ n; s ] ->
    let n = node t n in
    (* a shadow root's: parsed in its host's context *)
    let context = if Nodes.is_shadow_root n then Option.value n.host ~default:n else n in
    let frag = Html.parse_fragment ~context s in
    (* a template's: into its contents *)
    replace_children t (Option.value n.content ~default:n) (Some frag); []
  | "insertHtml", [ n; where; s ] ->
    (* insertAdjacentHTML *)
    let n = node t n in
    let context = match where with "beforebegin" | "afterend" -> Option.value n.parent ~default:n | _ -> n in
    let frag = Html.parse_fragment ~context s in
    (* (the nodes it brings: their subtrees styled, as an insertion's) *)
    List.iter (fun (c : Dom.node) -> match c.kind with
        | Dom.Element _ -> dirt_add t c | _ -> ()) (Dom.children frag);
    let put p c = ignore (Nodes.insert frag p c) in
    (match String.lowercase_ascii where with
     | "beforebegin" -> Option.iter (fun p -> put p (Some n)) n.parent
     | "afterbegin" -> put n n.first_child
     | "beforeend" -> put n None
     | "afterend" -> Option.iter (fun p -> put p n.next) n.parent
     | w -> fail "SyntaxError: '%s' is not a position" w);
    changed (); []
  | "insert", [ p; c; before ] ->
    let before = if before = "" then None else Some (node t before) in
    ignore (Nodes.pre_insert (node t c) (node t p) before);
    changed (); []
  (* appendChild's, insertBefore's in one call (three were: a page's
     element insertions, YouTube's, made 3 round trips each): the scripts
     the node brings, asked before (the prelude's scriptsOf: an HTML
     script itself, else those in its subtree), their count first; then
     the names it adds to the window's, asked after (namedProps) *)
  | "insert", [ p; c; before; "s" ] ->
    let cn = node t c in
    let ty = node_type cn in
    let scripts = if ty = 1 && node_name cn = "SCRIPT" then h cn
      else if ty = 1 || ty = 11 then call_ t "queryAll" [ c; "script" ] else [] in
    ignore (call_ t "insert" [ p; c; before ]);
    let names = if ty = 1 || ty = 11 then call_ t "namedProps" [ c ] else [] in
    string_of_int (List.length scripts / 3) :: scripts @ names
  | "remove", [ n ] -> Nodes.remove (node t n); changed (); []
  | "iframeLoaded", [ n ] -> iframe_loaded (node t n).Dom.id; []
  (* ---- mutation observers (§4.3): options as flags (c a d s A D: childList,
     attributes, characterData, subtree, attributeOldValue,
     characterDataOldValue; x: shadow-including, the custom element
     reactions' own), the filter's names joined by spaces ("-": none) ---- *)
  | "moNew", [] -> [ string_of_int (Nodes.mo_new ()) ]
  | "moObserve", [ ob; n; flags; filter ] ->
    let has c = String.contains flags c in
    let options = { Nodes.child_list = has 'c'; attributes = has 'a'; character_data = has 'd'; subtree = has 's';
                    attribute_old_value = has 'A'; character_data_old_value = has 'D'; shadow_including = has 'x';
                    attribute_filter = (if filter = "-" then None
                                        else Some (List.filter (( <> ) "") (String.split_on_char ' ' filter))) } in
    Nodes.mo_observe (int_of_string ob) (node t n) options; []
  | "moDisconnect", [ ob ] -> Nodes.mo_disconnect (int_of_string ob); []
  | "moTake", [ ob ] -> records (Nodes.mo_take (int_of_string ob))
  | "moNotify", obs ->
    (* each observer's records, after its id and their count *)
    let t0 = t.clock () and tn = ref 0. and nr = ref 0 in
    let out = List.concat_map (fun ob ->
        let a = t.clock () in
        let r = Nodes.mo_notify (int_of_string ob) in
        tn := !tn +. (t.clock () -. a);
        nr := !nr + List.length r;
        if r = [] then [] else ob :: string_of_int (List.length r) :: records r) obs in
    let dt = t.clock () -. t0 in
    if !sheet_debug && dt > 0.01 then
      !slow_call_log (Printf.sprintf "moNotify: %.0f ms, %d observers, %d records, %d nodes watched; notify %.0f ms, records %.0f ms"
                        (dt *. 1000.) (List.length obs) !nr (Hashtbl.length Nodes.watched) (!tn *. 1000.) ((dt -. !tn) *. 1000.));
    out
  | "value", [ n ] -> [ Forms.value (node t n) ]
  (* (a text control's value changed: its cursor at the end, nothing
     selected, the HTML Standard's value setter) *)
  | "setValue", [ n; v ] ->
    let n = node t n in
    let old = Forms.value n in
    Forms.set_value n v;
    if Forms.value n <> old then Forms.collapse n (String.length (Forms.text n));
    []
  (* a text control's text as the user edits it (Forms.text: an input's
     typed text, its value sanitized from it), its selection
     (Nodes.field_sel, the window's too) in UTF-16 offsets of that text,
     the direction's word *)
  (* the HTML Standard's "report the problem": the window shows the message *)
  | "reportInvalid", [ n; m ] -> t.invalid_report <- Some (node t n, m); []
  (* ---- a file input's files (Nodes.chosen_files): the count of choices
     made (the scripts' FileList kept until it changes), then each file's
     name, type, size, time of change (ms); a file's bytes, on the wire;
     its picker, shown by the window if the user's act is recent (the HTML
     Standard's transient activation: 5 s, as browsers) ---- *)
  | "chosenFiles", [ n ] ->
    let fs = Option.value (Hashtbl.find_opt Nodes.chosen_files (node t n).id) ~default:[] in
    string_of_int !Nodes.chosen_gen
    :: List.concat_map (fun (f : Nodes.chosen) ->
        [ f.cname; Forms.mime_of_name f.cname; string_of_int f.csize; Printf.sprintf "%.0f" (f.cmtime *. 1000.) ]) fs
  | "fileBytes", [ n; i ] ->
    let fs = Option.value (Hashtbl.find_opt Nodes.chosen_files (node t n).id) ~default:[] in
    (match List.nth_opt fs (Option.value (int_of_string_opt i) ~default:(-1)) with
     | Some f -> (match t.read_file f.path with Some b -> [ wire_of_bytes b ] | None -> [])
     | None -> [])
  | "openPicker", [ n ] ->
    if t.clock () -. t.activation <= 5. then (t.picker_request <- Some (node t n); [ "1" ]) else [ "0" ]
  | "fieldText", [ n ] -> [ Forms.text (node t n) ]
  | "setFieldText", [ n; v ] -> Forms.set_text (node t n) v; []
  | "fieldSel", [ n ] ->
    let n = node t n in
    let v = Forms.text n and s, e, d = Forms.selection n in
    [ string_of_int (utf16_of_byte v s); string_of_int (utf16_of_byte v e);
      (match d with 1 -> "forward" | 2 -> "backward" | _ -> "none") ]
  (* (set: an end past the text at its end, a start past the end at the
     end; whether it changed, "1") *)
  | "setFieldSel", [ n; s; e; d ] ->
    let n = node t n in
    let v = Forms.text n in
    let b x = byte_of_utf16 v (Option.value (int_of_string_opt x) ~default:0) in
    let e = b e in
    let s = min (b s) e in
    let d = match d with "forward" -> 1 | "backward" -> 2 | _ -> 0 in
    let was = Forms.selection n in
    Forms.set_selection n s e d;
    [ if Forms.selection n <> was then "1" else "0" ]
  | "checked", [ n ] -> [ if Forms.checked (node t n) then "1" else "0" ]
  | "selected", [ o ] -> [ if Nodes.selectedness (node t o) then "1" else "0" ]
  (* ---- document.write, open, close (the HTML Standard's 8.4): the text
     at the parser's insertion point, parsed up to it; a script it wrote
     returned to the writer to run ("run": now; "later": as a script put
     in by a script), then "docResume"; "done"; "open": no insertion
     point, the document to be opened first ---- *)
  | "docWrite", [ d; text ] ->
    let d = node t d in
    (match Hashtbl.find_opt Treebuilder.active d.id with
     | Some p when Tokenizer.insertion p.tok <> None ->
       Tokenizer.insert p.tok text;
       changed ();
       if p.pending_script <> None then [ "done" ] else doc_continue p
     | Some _ -> [ "done" ]
     | None -> if t.ignore_writes > 0 then [ "done" ] else [ "open" ])
  | "docResume", [ d ] ->
    (match Hashtbl.find_opt Treebuilder.active (node t d).id with
     | Some p ->
       p.nesting <- p.nesting - 1;
       Treebuilder.restore_insertion p;
       changed ();
       (match p.pending_script with
        | Some _ when p.nesting > 0 -> [ "done" ]
        | Some sc ->
          (* the pending parsing-blocking script, its turn now *)
          p.pending_script <- None;
          Treebuilder.save_insertion p;
          Tokenizer.set_insertion p.tok (Some (Tokenizer.pos p.tok));
          p.nesting <- p.nesting + 1;
          "run" :: h sc
        | None -> doc_continue p)
     | None -> [ "done" ])
  | "ignoreWrites", [ k ] -> t.ignore_writes <- max 0 (t.ignore_writes + int_of_string k); []
  (* a blocked parser's pending script, fetched: its turn *)
  | "docUnblock", [ d ] ->
    (match Hashtbl.find_opt Treebuilder.active (node t d).id with
     | Some p when p.nesting = 0 ->
       (match p.pending_script with
        | Some sc ->
          p.pending_script <- None;
          Treebuilder.save_insertion p;
          Tokenizer.set_insertion p.tok (Some (Tokenizer.pos p.tok));
          p.nesting <- p.nesting + 1;
          "run" :: h sc
        | None -> doc_continue p)
     | _ -> [ "done" ])
  (* the form owner (the HTML Standard's), the form's listed elements, its
     names (name, then the element; listed ones', then imgs') *)
  | "formOwner", [ n ] -> opt (Forms.form_of (node t n))
  | "formElements", [ f ] -> many (Forms.listed_elements (node t f))
  | "formNames", [ f ] ->
    let f = node t f in
    let names (e : Dom.node) =
      List.concat_map (fun k -> match Dom.attr e k with Some v when v <> "" -> v :: h e | _ -> []) [ "id"; "name" ] in
    List.concat_map names (Forms.listed_elements f) @ [ "" ] @ List.concat_map names (Forms.form_imgs f)
  | "docParsing", [ d ] -> [ (if Hashtbl.mem Treebuilder.active (node t d).id then "1" else "0") ]
  | "docCanOpen", [ d ] ->
    (match Hashtbl.find_opt Treebuilder.active (node t d).id with
     | Some p when p.nesting > 0 -> [ "0" ]
     | _ -> [ "1" ])
  | "docOpen", [ d ] ->
    let d = node t d in
    (match Hashtbl.find_opt Treebuilder.active d.id with
     | Some p when p.nesting > 0 -> []
     | active ->
       (* the active parser aborted; the document emptied; a parser of the
          script's, its input open *)
       Option.iter (fun (p : Treebuilder.p) -> p.stopped <- true; p.aborted <- true) active;
       Nodes.replace_all None d;
       Dom.set_quirks d Dom.No_quirks;
       Hashtbl.replace Treebuilder.active d.id (Treebuilder.script_created d);
       changed (); [])
  | "docClose", [ d ] ->
    let d = node t d in
    (match Hashtbl.find_opt Treebuilder.active d.id with
     | Some p when p.script_created ->
       Tokenizer.close_input p.tok;
       changed ();
       if p.pending_script <> None then [ "done" ] else doc_continue p
     | _ -> [ "done" ])
  (* a document's focused element (a script's focus steps): "" none *)
  | "setFocus", [ d; n ] ->
    let d = node t d in
    if n = "" then (Hashtbl.remove Nodes.focused d.id; t.focus_request <- Some None)
    else (let n = node t n in Hashtbl.replace Nodes.focused d.id n; t.focus_request <- Some (Some n));
    changed (); []
  | "setSelected", [ o; v ] -> Forms.set_selected (node t o) (v = "1"); changed (); []
  | "formReset", [ f ] -> List.iter Forms.reset_control (Forms.controls (node t f)); changed (); []
  | "setChecked", [ n; v ] ->
    let n = node t n in
    if v = "1" && Forms.kind n = Forms.Radio then (Forms.toggle n) else Forms.set_checked n (v = "1"); []
  | "title", [ d ] ->
    (match Dom.find (fun n -> Dom.is_html n "title") (node t d) with
     | Some n -> [ String.trim (Text.collapse (Dom.text_content n)) ] | None -> [ "" ])
  | "setTitle", [ d; s ] ->
    let d = node t d in
    (match Dom.find (fun n -> Dom.is_html n "title") d with
     | Some n -> replace_children t n (Some (Nodes.made d (Dom.text s)))
     | None ->
       Option.iter (fun hd ->
           let ti = Nodes.create_element d Dom.Html "title" in
           Dom.append ti (Nodes.made d (Dom.text s)); Dom.append hd ti) (head_of d));
    []
  (* ---- CSSOM: declarations validated by the grammar, serialized ---- *)
  | "cssParseDecls", [ text ] ->
    (* a declaration block's text: each valid declaration's name, value,
       priority ("1": important); a shorthand's longhands (CSSOM) *)
    List.concat_map (fun (d : Css.decl) ->
        if Cssgrammar.valid d.name d.value then
          let imp = if d.important then "1" else "" in
          List.concat_map (fun (n, v) -> [ n; v; imp ]) (longhand_values d.name d.value)
        else []) (Css.parse_declarations text)
  | "cssParseValue", [ prop; text ] ->
    let v = Css.parse_values text in
    if Cssgrammar.valid prop v then [ Cssgrammar.serialize v ] else []
  (* a property's value set (setProperty): its longhands' names and values
     (a shorthand's), or its own; none if not valid *)
  | "cssParseProp", [ prop; text ] ->
    let v = Css.parse_values text in
    if Cssgrammar.valid prop v then List.concat_map (fun (n, v) -> [ n; v ]) (longhand_values prop v) else []
  | "cssShorthands", [] -> [ Shorthand.json () ]
  | "cssParseSheet", [ text ] -> [ sheet_json (Css.parse_stylesheet text) ]
  (* a media query list (CSSOM's mediaText, Media Queries 4): its queries,
     an invalid one as "not all"; none if the text is empty *)
  | "cssMediaList", [ text ] ->
    let v = Css.parse_values text in
    if v = [] then [] else List.map (fun q -> if Style.media_query_valid q then media_query_text q else "not all") (Style.split_commas v)
  | "cssParseRule", [ text ] ->
    (* insertRule's: one rule, nothing else *)
    (match Css.parse_stylesheet text with
     | [ r ] -> [ sheet_json [ r ] ]
     | _ -> raise (Nodes.Dom_error ("SyntaxError", "not one rule")))
  | "setSheetText", [ n; was; now ] ->
    let id = (node t n).id in
    Mutex.protect Style.overrides_lock (fun () ->
        Hashtbl.remove Style.override_rules id; Hashtbl.replace Style.overrides id (was, now));
    Dom.sheets_changed (); Dom.mutated (); changed (); []
  | "clearSheetText", [ n ] ->
    let id = (node t n).id in
    Mutex.protect Style.overrides_lock (fun () -> Hashtbl.remove Style.overrides id; Hashtbl.remove Style.override_rules id);
    Dom.sheets_changed (); Dom.mutated (); changed (); []
  (* a sheet's top-level rules' texts (the CSSOM's: its text theirs, one a
     line), then their insertions and deletions ("i", index, text; "d",
     index): its new rules alone parsed (Style.scripted_rules). "0": not
     applied (another text since, an index out of range): all of them sent *)
  | "sheetRules", n :: was :: rules ->
    let id = (node t n).id and a = Array.of_list rules in
    Mutex.protect Style.overrides_lock (fun () ->
        Hashtbl.replace Style.override_rules id a; Hashtbl.replace Style.overrides id (was, String.concat "\n" rules));
    Dom.sheets_changed (); Dom.mutated (); changed (); []
  | "sheetOps", n :: was :: ops ->
    let id = (node t n).id in
    let applied = Mutex.protect Style.overrides_lock (fun () ->
        match Hashtbl.find_opt Style.overrides id, Hashtbl.find_opt Style.override_rules id with
        | Some (w, _), Some a when w = was ->
          let rec go a = function
            | "i" :: i :: text :: rest ->
              let i = int_of_string i in
              if !sheet_debug then begin
                incr sheet_ins;
                if Array.exists (fun x -> x = text) a then begin
                  incr sheet_dup;
                  if !sheet_dup mod 500 = 1 then
                    !slow_call_log @@ Printf.sprintf "sheet ops: a rule inserted again (%d rules, at %d of them): %s"
                      (Array.length a) i (if String.length text > 160 then String.sub text 0 160 else text)
                end
              end;
              if i < 0 || i > Array.length a then None
              else go (Array.concat [ Array.sub a 0 i; [| text |]; Array.sub a i (Array.length a - i) ]) rest
            | "d" :: i :: rest ->
              let i = int_of_string i in
              if i < 0 || i >= Array.length a then None
              else go (Array.append (Array.sub a 0 i) (Array.sub a (i + 1) (Array.length a - i - 1))) rest
            | [] -> Some a
            | _ -> None in
          (match (try go a ops with Failure _ -> None) with
           | Some a ->
             Hashtbl.replace Style.override_rules id a;
             Hashtbl.replace Style.overrides id (was, String.concat "\n" (Array.to_list a));
             true
           | None -> false)
        | _ -> false) in
    if applied then (Dom.sheets_changed (); Dom.mutated (); changed (); [ "1" ]) else [ "0" ]
  (* a popover shown or hidden (the prelude's showPopover, hidePopover):
     the state :popover-open matches *)
  | "popoverOpen", [ n; v ] ->
    let e = node t n in
    if v = "1" then Hashtbl.replace Nodes.popover_open e.id () else Hashtbl.remove Nodes.popover_open e.id;
    changed (); []
  (* a dialog shown modal or closed (the prelude's showModal, close):
     the state :modal matches *)
  (* a document's autofocus candidates, in order, those still in it *)
  | "autofocusCandidates", [ d ] ->
    let doc = node t d in
    let rec connected (n : Dom.node) = match n.parent with Some p -> connected p | None -> n == doc in
    many (List.rev (List.filter connected
                      (Option.value (Hashtbl.find_opt Nodes.autofocus_candidates doc.id) ~default:[])))
  | "dialogModal", [ n; v ] ->
    let e = node t n in
    if v = "1" then Hashtbl.replace Nodes.dialog_modal e.id () else Hashtbl.remove Nodes.dialog_modal e.id;
    changed (); []
  (* an element fullscreen or not (the prelude's Fullscreen API) *)
  | "fullscreen", [ n; v ] ->
    let e = node t n in
    if v = "1" then Hashtbl.replace Nodes.fullscreen e.id e else Hashtbl.remove Nodes.fullscreen e.id;
    changed (); []
  (* WebVTT (the prelude's text tracks): a file's regions, style sheets
     and cues; a cue's text's tree (Webvtt) *)
  | "vttParse", [ text ] -> Webvtt.file_flat text
  | "vttCueText", [ text; lang ] -> Webvtt.cue_text_flat ~lang text
  (* the user's activation consumed (requestFullscreen) *)
  | "consumeActivation", [] -> t.activation <- neg_infinity; []
  (* WPT's testdriver (its click: the user's act), the runner's only *)
  | "testDriver", [] -> [ (if test_driver then "1" else "0") ]
  | "testMicPermission", [ state ] -> if test_driver then t.mic_test <- Some state; []
  | "testActivate", [] ->
    if test_driver then (t.activation <- t.clock (); t.ever_active <- true); []
  | "setAdopted", d :: texts ->
    Mutex.protect Style.overrides_lock (fun () -> Hashtbl.replace Style.adopted (node t d).id texts); Dom.sheets_changed (); Dom.mutated (); changed (); []
  | "sheetText", [ n ] -> (match t.sheet_text (node t n) with Some s -> [ s ] | None -> [])
  | "importText", [ u ] -> (match t.import_text u with Some s -> [ s ] | None -> [])
  (* an EventSource's connection (the HTML Standard's 9.2): its number;
     then what came, in order (esPoll): "open" status ok, "data" text
     (UTF-8 decoded as it comes, a first BOM dropped), "end" error ("": the
     server ended it) *)
  | "esOpen", [ url; creds; last_id ] ->
    let id = Hashtbl.length t.event_sources + 1 + Random.int 1_000_000 in
    let es = { es_lock = Mutex.create (); es_items = []; es_closed = false;
               es_dec = Encoding.decoder Encoding.Utf8; es_bom = false } in
    Hashtbl.replace t.event_sources id es;
    let push l = Mutex.protect es.es_lock (fun () -> es.es_items <- List.rev_append l es.es_items) in
    let closed () = Mutex.protect es.es_lock (fun () -> es.es_closed) in
    let decode ~flush bytes =
      let b = Buffer.create (String.length bytes) in
      Encoding.run es.es_dec ~flush b bytes;
      let out = Buffer.contents b in
      let out = if not es.es_bom && String.length out >= 3 && String.sub out 0 3 = "\xEF\xBB\xBF" then String.sub out 3 (String.length out - 3) else out in
      if out <> "" then es.es_bom <- true;
      out in
    t.spawn (fun () ->
        let ended = try
            t.event_stream url creds last_id
              ~head:(fun status ctype ->
                  let essence = String.lowercase_ascii (String.trim (List.hd (String.split_on_char ';' ctype))) in
                  let ok = status = 200 && essence = "text/event-stream" in
                  push [ "open"; string_of_int status; (if ok then "1" else "") ];
                  ok && not (closed ()))
              ~write:(fun bytes ->
                  if closed () then raise Exit;
                  let s = decode ~flush:false bytes in
                  if s <> "" then push [ "data"; s ]);
            (match decode ~flush:true "" with "" -> () | s -> push [ "data"; s ]);
            ""
          with Exit -> "" | Failure m -> m | e -> Printexc.to_string e in
        push [ "end"; ended ]);
    [ string_of_int id ]
  | "esPoll", [ id ] ->
    (match Hashtbl.find_opt t.event_sources (int_of_string id) with
     | Some es ->
       let items = Mutex.protect es.es_lock (fun () -> let l = es.es_items in es.es_items <- []; List.rev l) in
       (* (its end taken: forgotten) *)
       let rec ended = function [] -> false | [ "end"; _ ] -> true | _ :: r -> ended r in
       if ended items then Hashtbl.remove t.event_sources (int_of_string id);
       items
     | None -> [ "end"; "" ])
  | "esClose", [ id ] ->
    (match Hashtbl.find_opt t.event_sources (int_of_string id) with
     | Some es -> Mutex.protect es.es_lock (fun () -> es.es_closed <- true); Hashtbl.remove t.event_sources (int_of_string id)
     | None -> ());
    []
  | "cssSupports", [ cond ] -> [ (if Style.supports (Css.parse_values cond) then "1" else "0") ]
  | "cssSupports", [ prop; value ] ->
    [ (if Style.supports [ Css.Block ('(', Css.parse_values (prop ^ ": " ^ value)) ] then "1" else "0") ]
  | "decoderNew", [ label; fatal; ignore_bom ] ->
    (match Encoding.of_label label with
     | None | Some Encoding.Replacement -> []
     | Some enc ->
       incr text_decoder_next;
       Hashtbl.replace text_decoders !text_decoder_next
         { d = Encoding.decoder ~fatal:(fatal = "1") enc; enc; ignore_bom = ignore_bom = "1"; bom_seen = false };
       [ string_of_int !text_decoder_next; String.lowercase_ascii (Encoding.name enc) ])
  | "decode", [ id; bytes; stream ] ->
    (match Hashtbl.find_opt text_decoders (int_of_string id) with
     | None -> fail "TypeError: no such decoder"
     | Some td ->
       let b = Buffer.create 64 in
       (match Encoding.run td.d ~flush:(stream <> "1") b (bytes_of bytes) with
        | () -> ()
        | exception Encoding.Fatal ->
          Hashtbl.replace text_decoders (int_of_string id)
            { td with d = Encoding.decoder ~fatal:true td.enc; bom_seen = false };
          fail "TypeError: the data is not valid %s" (Encoding.name td.enc));
       let out = Buffer.contents b in
       (* the byte order mark: the first decoded U+FEFF, once (UTF-8, UTF-16) *)
       let out =
         if td.bom_seen || td.ignore_bom || out = ""
            || not (List.mem td.enc [ Encoding.Utf8; Encoding.Utf16le; Encoding.Utf16be ]) then out
         else (td.bom_seen <- true;
               if String.length out >= 3 && String.sub out 0 3 = "\xEF\xBB\xBF" then String.sub out 3 (String.length out - 3) else out) in
       if out <> "" then td.bom_seen <- true;
       (* a stream's end: a fresh decoder for the next *)
       if stream <> "1" then
         Hashtbl.replace text_decoders (int_of_string id) { td with d = Encoding.decoder ~fatal:td.d.fatal td.enc; bom_seen = false };
       [ out ])
  | "cssProperties", [] ->
    (* each property: its name, its CSSOM attributes' names (space-separated) *)
    List.concat_map (fun (n, _, _, _, names) -> [ n; String.concat " " names ]) Css_data.properties
  (* a request waited for (a synchronous XMLHttpRequest, a module): in a
     thread, waited for in slices; given up if the page is left meanwhile
     (jsd waits with it: no page's scripts would run) *)
  | "fetch", args ->
    let cell = ref None in
    t.spawn (fun () -> cell := Some (try let r = t.fetch args in note_fetch args r; Ok r
                                     with e -> note_fetch args [ "!"; Printexc.to_string e ]; Error e));
    (* (looked at after 1, 2, 4 ... ms, then each 20: an answer that is
       quick, one from the cache, waited for no more than it took) *)
    let slice = ref 0.001 in
    let rec wait () = match !cell with
      | Some (Ok r) -> r
      | Some (Error e) -> raise e
      | None -> if t.gone then failwith "no such page" else (t.sleep !slice; slice := Float.min 0.02 (!slice *. 2.); wait ()) in
    wait ()
  (* a request in a thread of its own (the page's scripts go on): its
     number; then its answer, once in ([] until then; "!" and the error) *)
  | "fetchStart", args ->
    let id = Hashtbl.length t.fetches + 1 + Random.int 1_000_000 in
    let cell = ref None in
    Hashtbl.replace t.fetches id cell;
    t.spawn (fun () ->
        let r = try t.fetch args with Failure m -> [ "!"; m ] | e -> [ "!"; Printexc.to_string e ] in
        note_fetch args r;
        cell := Some r;
        t.fetched id);
    [ string_of_int id ]
  | "fetchPoll", [ id ] ->
    (match Hashtbl.find_opt t.fetches (int_of_string id) with
     | Some { contents = Some r } -> Hashtbl.remove t.fetches (int_of_string id); r
     | Some _ -> []
     | None -> [ "!"; "no such request" ])
  (* the prelude's note of a media failure (note_log) *)
  | "mediaLog", [ m ] -> note ("media: " ^ m); []
  | "notesAll", [] -> [ if notes_all then "1" else "0" ]
  | "noteAll", [ m ] ->
    if notes_all && Atomic.fetch_and_add page_notes 1 < 2000 then
      !note_log ("page: " ^ (if String.length m > 400 then String.sub m 0 400 else m)); []
  | "box", [ n ] -> box_of t n
  (* several elements' boxes in one call, each its length first (an
     IntersectionObserver's targets: a round trip each was 2000 a second
     on YouTube's watch page) *)
  | "boxes", ns -> List.concat_map (fun n -> let b = box_of t n in string_of_int (List.length b) :: b) ns
  (* Intersection Observer (3.2.8), [root] (a handle, "" for the
     viewport) [scroll margin] [targets]: the root's rectangle (an
     element's; none for the viewport), then each target's box (as "boxes"'s) and the
     clip of its containing block chain up to the root: x0 y0 x1 y1, "a"
     for none, nothing for a root not in its chain; each list after its
     length *)
  | "ioRects", root :: margin :: ns ->
    let root = if root = "" then None else Some (node t root) in
    (* (the scroll margin: four values, "12" px or "12%") *)
    let margin = Array.of_list (List.map (fun v ->
        let pc = String.ends_with ~suffix:"%" v in
        (Option.value ~default:0. (float_of_string_opt (if pc then String.sub v 0 (String.length v - 1) else v)), pc))
        (String.split_on_char ' ' margin)) in
    let margin = if Array.length margin = 4 then margin else Array.make 4 (0., false) in
    let ints l = List.map string_of_int l in
    let counted l = string_of_int (List.length l) :: l in
    counted (match root with
        | Some r -> (match t.geometry.io_root r with Some (x, y, w, h) -> ints [ x; y; w; h ] | None -> [])
        | None -> [])
    @ List.concat (List.map2 (fun n clip ->
        counted (box_of t n)
        @ counted (match clip with
            | None -> []
            | Some None -> [ "a" ]
            | Some (Some (x0, y0, x1, y1)) -> ints [ x0; y0; x1; y1 ])) ns
        (t.geometry.io_clip root margin (List.map (node t) ns)))
  (* the ResizeObservers' targets, one call for all: each its content_box
     (zeros for none), then its depth (Resize Observer, 3.4.5: its
     ancestors in the flat tree), eight numbers with its writing mode (1:
     vertical) *)
  | "resizeBoxes", ns ->
    List.concat_map (fun h ->
        let n = node t h in
        let rec depth d (x : Dom.node) = match Nodes.flat_parent x with Some p -> depth (d + 1) p | None -> d in
        let b = match t.geometry.content_box n with [] -> [ 0; 0; 0; 0; 0; 0 ] | b -> b in
        let wm = t.geometry.computed None n "writing-mode" in
        let vertical = String.starts_with ~prefix:"vertical" wm || String.starts_with ~prefix:"sideways" wm in
        List.map string_of_int (b @ [ (if vertical then 1 else 0); depth 0 n ])) ns
  | "pageHeight", [] -> [ string_of_int (t.geometry.page_height ()) ]
  | "scrollInfo", [ n ] -> List.map string_of_int (t.geometry.scroll_info (node t n))
  | "setScroll", n :: x :: y :: kind ->
    scroll_kind := (match kind with [ "passing" ] -> `Passing | [ "by" ] -> `By | _ -> `To);
    Fun.protect ~finally:(fun () -> scroll_kind := `To) (fun () ->
        t.set_scroll (node t n) (Option.value (int_of_string_opt x) ~default:0) (Option.value (int_of_string_opt y) ~default:0)); []
  | "layoutStamp", [] -> [ t.layout_stamp () ]
  | "viewport", [] ->
    let sx, sy, w, h = t.geometry.viewport () in List.map string_of_int [ sx; sy; w; h ]
  (* (the scroll position read: scrolled, the tree laid out first, scroll
     anchoring's adjustment made: CSS Scroll Anchoring 1's suppression
     window ends before a read of it) *)
  | "viewport", [ "scroll" ] ->
    let _, sy, _, _ = t.geometry.viewport () in
    if sy > 0 then ignore (t.geometry.page_height ());
    let sx, sy, w, h = t.geometry.viewport () in List.map string_of_int [ sx; sy; w; h ]
  | "screenInfo", [] -> let sw, sh, ow, oh = Atomic.get window_info in List.map string_of_int [ sw; sh; ow; oh ]
  | "offsetParent", [ n ] -> opt (t.geometry.offset_parent (node t n))
  | "computed", n :: prop :: pseudo ->
    (* (a custom property's name as it is: they are case-sensitive) *)
    let pseudo = match pseudo with [ ("before" | "after") as w ] -> Some w | _ -> None in
    [ t.geometry.computed pseudo (node t n) (if String.starts_with ~prefix:"--" prop then prop else String.lowercase_ascii prop) ]
  | "scrollTo", [ x; y ] ->
    t.geometry.scroll_to (Option.value (int_of_string_opt x) ~default:0) (Option.value (int_of_string_opt y) ~default:0); []
  | "resourceTiming", [ url ] -> !resource_timing url
  | "navigate", [ url; replace ] -> t.navigation <- Some (url, replace = "1"); []
  | "navigateTarget", [ target; url ] -> if List.length t.target_navs < 20 then t.target_navs <- (target, url) :: t.target_navs; []
  (* the HTML Standard's "download the hyperlink": a URL, or a blob's bytes *)
  | ("download" | "saveDownload"), _ when List.mem "downloads" t.sandbox -> []
  | "download", [ url; name ] -> t.downloads_asked <- t.downloads_asked @ [ (url, name, None) ]; []
  | "saveDownload", [ url; name; data ] -> t.downloads_asked <- t.downloads_asked @ [ (url, name, Some (bytes_of data)) ]; []
  (* a tab opened: only within 5 s of the user's click, which it uses up
     (the HTML Standard's transient activation: popups' blocker) *)
  | "open", [ url ] ->
    (* (a sandboxed document: no auxiliary navigable, without allow-popups) *)
    if List.mem "auxiliary-navigation" t.sandbox then [ "0" ]
    else if t.clock () -. t.activation < 5. then (t.activation <- neg_infinity; t.opened <- url :: t.opened; [ "1" ])
    else [ "0" ]
  | "postMessage", [ target; data; origin ] ->
    if List.length t.outbox < 200 then t.outbox <- (target, data, origin) :: t.outbox; []
  | "prefetch", [ url ] -> t.prefetch url; []
  | "prefetchModule", [ url ] -> t.prefetch_module url; []
  | "worker", [ url; code ] -> [ t.start_worker url code ]
  | "workerEnd", [ id ] -> t.end_worker id; []
  | "portClaim", [ gid ] -> t.claim_port gid; []
  | "frameRealm", [ n ] -> t.frame_realm (node t n)
  | "frameWindow", [ n ] -> t.frame_window (node t n)
  | "frameViews", [] -> t.frame_views ()
  | "window", [ w; step ] -> t.window_step w step
  | "node", [ n ] -> h (node t n)
  | "frameRealmCx", [ sid; id ] -> t.set_realm_cx sid id; []
  | "preludeSource", [] -> t.prelude ()
  (* carets: a point's text position (CSSOM View's caretPositionFromPoint,
     a click in an editing host), a position's caret box; the DOM's offsets
     are UTF-16 code units, the layout's bytes *)
  | "caretAt", [ x; y ] ->
    (match t.geometry.caret_at (Option.value (int_of_string_opt x) ~default:0) (Option.value (int_of_string_opt y) ~default:0) with
     | Some (n, b) -> h n @ [ string_of_int (utf16_of_byte (text_data n) b) ]
     | None -> [])
  | "caretRect", [ n; off ] ->
    let n = node t n in
    let o = Option.value (int_of_string_opt off) ~default:0 in
    let b = match n.kind with Dom.Text _ -> byte_of_utf16 (text_data n) o | _ -> 0 in
    (match t.geometry.caret_rect n b with Some (x, y, hh) -> [ string_of_int x; string_of_int y; string_of_int hh ] | None -> [])
  (* a selection to highlight in an editing host: (text node, start, end)
     triples, UTF-16 offsets; none: cleared *)
  | "selection", segs ->
    let rec go = function
      | n :: a :: b :: rest ->
        (match node t n with
         | n ->
           let d = text_data n in
           (n, byte_of_utf16 d (Option.value (int_of_string_opt a) ~default:0), byte_of_utf16 d (Option.value (int_of_string_opt b) ~default:0)) :: go rest
         | exception _ -> go rest)
      | _ -> [] in
    t.sel_segments <- go segs; []
  (* the system's clipboard, for the Clipboard API's events (the user's
     copy, cut, paste) and navigator.clipboard *)
  | "clipboardRead", [] -> [ t.clipboard_read () ]
  (* the microphone (Media Capture and Streams): getUserMedia's ask, the
     window's to answer; a live track; whether there is one *)
  | "micAsk", [] -> t.mic_next <- t.mic_next + 1; t.mic_asks <- t.mic_asks @ [ t.mic_next ]; [ string_of_int t.mic_next ]
  (* (the camera, or both: getUserMedia's video) *)
  | "micAsk", [ what ] ->
    t.mic_next <- t.mic_next + 1; t.mic_asks <- t.mic_asks @ [ t.mic_next ];
    if what = "video" || what = "both" then t.ask_what <- (t.mic_next, what) :: t.ask_what;
    [ string_of_int t.mic_next ]
  | "camLive", [ on ] -> t.cam_live <- on = "1"; []
  | "camHas", [] -> [ (if t.cam_has () then "1" else "0") ]
  | "micLive", [ on ] -> t.mic_live <- on = "1"; []
  (* (webrtc.js: an RTCPeerConnection open, or the last one closed) *)
  | "rtcLive", [ on ] -> t.rtc_live <- on = "1"; []
  | "micHas", [] -> [ (if t.mic_has () then "1" else "0") ]
  | "clipboardWrite", [ s ] -> t.clipboard_write s; []
  (* the caret to draw (none: ""), as the selection is in an editing host *)
  | "caret", [] -> t.caret <- None; t.caret_range <- None; []
  (* the caret: a collapsed live range (the selection's), drawn where it is *)
  | "caretRange", [ id ] -> t.caret <- None; t.caret_range <- int_of_string_opt id; []
  | "caret", [ n; off ] ->
    let n = node t n in
    let o = Option.value (int_of_string_opt off) ~default:0 in
    t.caret_range <- None;
    t.caret <- Some (n, (match n.kind with Dom.Text _ -> byte_of_utf16 (text_data n) o | _ -> 0)); []
  | "elementAt", [ x; y ] ->
    opt (t.geometry.element_at (Option.value (int_of_string_opt x) ~default:0) (Option.value (int_of_string_opt y) ~default:0))
  | "matchMedia", [ q ] -> [ (if t.geometry.media q then "1" else "0") ]
  | "activation", [] ->
    [ (if t.ever_active then "1" else "0"); (if t.clock () -. t.activation < 5. then "1" else "0") ]
  | "storage", args -> t.storage args
  | "sessionStorage", args -> t.session_storage args
  | "domainSuffix", [ value; host ] -> [ if Request.registrable_suffix ~value ~host then "1" else "0" ]
  (* the HTML Standard's form submission, its navigation (the prelude did
     the rest): GET to the URL made, or POST of the body (bytes, as the
     wire's code points) *)
  | "sandboxFlags", [] -> t.sandbox
  | "submitNav", _ when List.mem "forms" t.sandbox -> []
  | "submitNav", [ f; submitter; meth; url; ctype; body ] ->
    let req = if meth = "post" then Forms.Post (url, (ctype, bytes_of body)) else Forms.Get url in
    t.submit_request <- Some (node t f, (if submitter = "" then None else Some (node t submitter)), req); []
  | "formSubmittable", [ f ] -> many (Forms.submittable_elements (node t f))
  | "ready", [ url ] -> [ (if t.ready url then "1" else "0") ]
  | "cookie", [] -> [ (fst t.cookies) () ]
  | "setCookie", [ c ] -> (snd t.cookies) c; []
  | op, args -> fail "no DOM operation %s/%d" op (List.length args)

(* what changed, for the cascade: an element's subtree and its later
   siblings' (their sibling selectors, :nth-child, :empty); anything else
   (form states, focus, shadow trees, sheets): all *)
let dirty t (n : Dom.node) =
  match n.kind with
  | Dom.Element _ ->
    dirt_add t n;
    let rec after (x : Dom.node option) = match x with
      | Some x -> dirt_add t x; after x.next
      | None -> () in
    after n.next
  | _ -> t.dirt_all <- true

(* a parent whose children changed: its style and its children's again
   (:empty, :nth-child, :last-child...), their subtrees kept if the same *)
let recheck_children t (p : Dom.node) =
  match p.kind with
  | Dom.Element _ ->
    Hashtbl.replace t.check p.id p;
    Hashtbl.replace t.reshaped p.id p;
    Hashtbl.replace t.kids_checked p.id ();
    List.iter (fun (c : Dom.node) -> match c.kind with Dom.Element _ -> Hashtbl.replace t.check c.id c | _ -> ())
      (Dom.children p)
  | Dom.Document _ | Dom.Fragment -> ()
  | _ -> t.dirt_all <- true

(* (ARIADNE_DEBUG) the operation that last made it all, for the trace *)
let all_by = ref ""

(* an element's focus state changed, as an attribute's change *)
let note_focus t (x : Dom.node) name =
  let prev = match Hashtbl.find_opt t.attr_changes x.id with Some (_, l) -> l | None -> [] in
  if not (List.mem_assoc name prev) then Hashtbl.replace t.attr_changes x.id (x, (name, Some "") :: prev)

(* an element whose children changed, its :empty perhaps with them: told
   as an attribute's change (the rules' :empty, as Selector.features has
   them, say what it restyles: the element, its subtree, its later
   siblings). [p]'s :empty may have changed if it has one child at most
   that is not empty now (an element, or a text with data); [many]: an
   operation that may have put in or taken out several at once. Its own
   style was rechecked already (recheck_children); a rule with :empty
   before a + or ~ or a descendant combinator was not: YouTube's menu
   button's margin, its previous siblings' :not(:empty) *)
let note_empty t ?(many = false) (p : Dom.node) =
  match p.kind with
  | Dom.Element _ ->
    let rec count n (c : Dom.node option) = match c with
      | None -> n
      | Some c ->
        let full = match c.kind with Dom.Element _ -> true | Dom.Text { data } -> data <> "" | _ -> false in
        let n = if full then n + 1 else n in
        if n > 1 then n else count n c.next in
    if many || count 0 p.first_child <= 1 then note_focus t p ":empty"
  | _ -> ()

let mark_dirt ?old ?old_focus ?old_parent t op args =
  let arg i = match List.nth_opt args i with Some a -> (try Some (node t a) with _ -> None) | None -> None in
  let elem (n : Dom.node) = match n.kind with Dom.Element _ -> true | _ -> false in
  (* a node in no document (connected to none): nothing rendered changed
     (the DOM Standard's "connected"); an insertion may have taken a node
     out of the document, though: those always count *)
  let rec connected (n : Dom.node) = match n.kind, n.parent with
    | Dom.Document _, _ -> true
    | _, Some p -> connected p
    | _, None -> (match n.host with Some h -> connected h | None -> false) in
  (* (a node's remove(): out of the document now, its parent before the
     call is what changed; it was skipped as detached, so a parent's
     :has(), :empty, :last-child... were not checked again) *)
  let detached = match op, arg 0 with
    | ("insert" | "replaceChild" | "replaceAll"), _ -> false
    | "remove", _ -> (match old_parent with Some p -> not (connected p) | None -> true)
    | _, Some n -> not (connected n)
    | _, None -> false in
  (* (another session's document: its dirt, its version, not this one's) *)
  let t = match (if op = "remove" then old_parent else arg 0) with
    | Some n -> let u = owner_of t n in if u != t then (u.changed <- true; u.version <- u.version + 1); u
    | None -> t in
  let was_all = t.dirt_all in
  if not detached then begin
  (match op, args with
  (* the style attribute: its element's subtree (below it, the elements
     whose style comes out the same keep theirs) *)
  | ("setAttr" | "removeAttr" | "toggleAttr"), _ :: "style" :: _ ->
    (match arg 0 with
     | Some n when elem n ->
       own_add t n;
       (* (and an attribute's change: the rules that read it, [style*=...],
          say what else it restyles) *)
       (match old with
        | Some o ->
          let prev = match Hashtbl.find_opt t.attr_changes n.id with Some (_, l) -> l | None -> [] in
          if not (List.mem_assoc "style" prev) then Hashtbl.replace t.attr_changes n.id (n, ("style", o) :: prev)
        | None -> ())
     | _ -> t.dirt_all <- true)
  (* a script's animations: its element's subtree, as its style attribute *)
  | ("animSet" | "cssAnimCtl"), _ ->
    (match arg 0 with Some n when elem n -> own_add t n | _ -> t.dirt_all <- true)
  (* a video's own size, known or forgotten: no selector's, its box's
     alone (the page was restyled and laid out whole twice a video) *)
  | "mediaVideo", _ ->
    (match arg 0 with Some n when elem n -> dirt_add t n | _ -> t.dirt_all <- true)
  (* an attribute: the cascade asks the rules what it changes *)
  | ("setAttr" | "removeAttr" | "toggleAttr"), _ :: name :: _ when old <> None ->
    (match arg 0 with
     | Some n when elem n ->
       let prev = match Hashtbl.find_opt t.attr_changes n.id with Some (_, l) -> l | None -> [] in
       (* the first old value counts (it is what the last cascade saw) *)
       if not (List.mem_assoc name prev) then
         Hashtbl.replace t.attr_changes n.id (n, (name, Option.get old) :: prev)
     | _ -> t.dirt_all <- true)
  | ("setAttr" | "setAttrNS" | "removeAttr" | "removeAttrNS" | "toggleAttr" | "setAttrNode" | "removeAttrNode"
    | "setAttrValue"), _ ->
    (match arg 0 with Some n -> dirty t n | None -> t.dirt_all <- true)
  (* a child in or out: the parent and its children rechecked; a node
     moved in, its subtree again *)
  | ("insert" | "replaceChild"), _ ->
    (match arg 0, arg 1 with
     (* (one node, now [p]'s child, into a parent whose children are all
        rechecked already: itself alone; a fragment's are not its) *)
     | Some p, Some c when Hashtbl.mem t.kids_checked p.id && (match c.parent with Some q -> q == p | None -> false) ->
       Hashtbl.replace t.reshaped p.id p;
       if elem c then (Hashtbl.replace t.check c.id c; dirt_add t c)
     | Some p, Some c -> recheck_children t p; if elem c then dirt_add t c
     | Some p, None -> recheck_children t p
     | _ -> t.dirt_all <- true);
    (match arg 0, arg 1 with
     | Some p, Some c -> note_empty t ~many:(op = "replaceChild" || (match c.kind with Dom.Fragment -> true | _ -> false)) p
     | Some p, None -> note_empty t ~many:true p
     | _ -> ())
  (* (a text's own data: its parent rechecked, as setData's; a <style>'s
     text changing its sheet is the restyle's to see, Style.sheet_targets) *)
  | "setText", _ when (match arg 0 with Some { kind = Dom.Text _ | Dom.Comment _ | Dom.Pi _; _ } -> true | _ -> false) ->
    (match arg 0 with Some { parent = Some p; _ } -> recheck_children t p; note_empty t p | _ -> ())
  (* document.title: its <title> again (and its parent's children, as the
     element may be new), not all *)
  | "setTitle", _ ->
    (match arg 0 with
     | Some d ->
       (match Dom.find (fun n -> Dom.is_html n "title") d with
        | Some ({ parent = Some p; _ } as ti) -> recheck_children t p; dirt_add t ti
        | _ -> ())
     | None -> t.dirt_all <- true)
  | "remove", _ -> Option.iter (fun p -> recheck_children t p; note_empty t p) old_parent
  | ("removeChild" | "setHtml" | "setText" | "replaceAll" | "normalize"), _ ->
    (match arg 0 with Some p -> recheck_children t p; note_empty t ~many:(op <> "removeChild") p | None -> t.dirt_all <- true)
  (* insertAdjacentHTML: its new nodes marked by the operation; the parent
     they went in, and its children, rechecked *)
  | "insertHtml", [ _; where; _ ] ->
    (match arg 0 with
     | Some n ->
       (match String.lowercase_ascii where, n.parent with
        | ("beforebegin" | "afterend"), Some p -> recheck_children t p; note_empty t ~many:true p
        | ("beforebegin" | "afterend"), None -> ()
        | _ -> recheck_children t n; note_empty t ~many:true n)
     | None -> t.dirt_all <- true)
  (* a custom element defined: :defined matches it now, its subtree and its
     later siblings (descendant and sibling combinators) again, not all (a
     page defining hundreds restyled all at each: YouTube, mynos-ea9s;
     :has() makes a cascade of all by itself) *)
  | "ceDefined", _ ->
    (match arg 0 with Some n -> dirty t n | None -> t.dirt_all <- true)
  (* a shadow root attached: the host's subtree again *)
  | "attachShadow", _ ->
    (match arg 0 with Some n -> dirt_add t n | None -> t.dirt_all <- true)
  | ("setData" | "replaceData" | "splitText" | "appendData"), _ ->
    (match arg 0 with Some { parent = Some p; _ } -> recheck_children t p; note_empty t p | _ -> t.dirt_all <- true)
  (* a sheet's text a script changed (CSSOM): no element's; the restyle
     compares the sheets (Style.sheet_targets), all restyled if it must *)
  | ("setSheetText" | "clearSheetText" | "sheetRules" | "sheetOps"), _ -> ()
  (* the focus moved: :focus and :focus-visible changed on the element it
     left and on the one it went to, :focus-within on their ancestors in
     the flat tree that are not both's; told as attribute changes, the
     rules saying what they restyle (Selector.features), none if no rule
     reads the focus. It was all of the page at each focus() and each
     click's focus, the same element's too (YouTube's search on a Pi 400:
     its click's focus run 290-430 ms) *)
  | "setFocus", [ _; _ ] when old_focus <> None ->
    let was = Option.join old_focus and now = arg 1 in
    let same = match was, now with Some a, Some b -> a == b | None, None -> true | _ -> false in
    (* (the same element: :focus-visible may have changed, a pointer's
       press after the keyboard's focus) *)
    (match was with Some x when same && elem x -> note_focus t x ":focus" | _ -> ());
    if not same then begin
      let chain = function
        | None -> []
        | Some (x : Dom.node) ->
          let rec up acc (x : Dom.node) =
            let acc = if elem x then x :: acc else acc in
            match x.parent, x.host with
            | Some p, _ -> up acc p
            | None, Some h when (match h.shadow with Some s -> s == x | None -> false) -> up acc h
            | _ -> acc in
          up [] x in
      let note name x = note_focus t x name in
      List.iter (fun x -> if elem x then note ":focus" x) (List.filter_map Fun.id [ was; now ]);
      let ca = chain was and cb = chain now in
      List.iter (fun x -> if not (List.memq x cb) then note ":focus-within" x) ca;
      List.iter (fun x -> if not (List.memq x ca) then note ":focus-within" x) cb
    end
  | _ -> t.dirt_all <- true);
  if t.dirt_all && not was_all then all_by := op
  end

(* a parser's insertion (Treebuilder.watch), as a script's: the node's
   subtree, its parent and siblings rechecked (a parent rechecked already:
   its new child alone, the others are) *)
let parsed_insert t (p : Dom.node) (c : Dom.node) =
  t.parsed <- t.parsed + 1;
  if Dom.is_html c "iframe" then t.parsed_iframes <- c :: t.parsed_iframes;
  (match p.kind with Dom.Element _ -> Hashtbl.replace t.reshaped p.id p | _ -> ());
  (match c.kind with Dom.Element _ -> dirt_add t c | _ -> ());
  if Hashtbl.mem t.check p.id then
    (match c.kind with Dom.Element _ -> Hashtbl.replace t.check c.id c | _ -> ())
  else recheck_children t p

(* the cascade's: the elements to restyle (None: all), now forgotten *)
(* changes not yet taken (take_dirt): the tree is not as last restyled *)
let has_dirt t = t.dirt_all || Hashtbl.length t.dirt > 0 || Hashtbl.length t.check > 0 || Hashtbl.length t.attr_changes > 0

(* the elements whose children changed since this was last taken *)
let take_reshaped t =
  let r = Hashtbl.copy t.reshaped in
  Hashtbl.reset t.reshaped; r

let take_dirt t =
  let r = if t.dirt_all then None else Some (Hashtbl.copy t.dirt, Hashtbl.copy t.check, Hashtbl.copy t.attr_changes) in
  Hashtbl.reset t.own_taken; if not t.dirt_all then Hashtbl.iter (Hashtbl.replace t.own_taken) t.own;
  Hashtbl.reset t.own; Hashtbl.reset t.dirt; Hashtbl.reset t.check; Hashtbl.reset t.kids_checked; Hashtbl.reset t.attr_changes; t.dirt_all <- false;
  r

(* of the last [take_dirt]'s roots, those there for their own declarations alone *)
let taken_own t = t.own_taken

(* the operations that changed trees since the trace last asked *)
let changes_by_op : (string, int) Hashtbl.t = Hashtbl.create 16
let changes_lock = Mutex.create ()
let take_changes () =
  Mutex.protect changes_lock (fun () ->
      let l = List.sort (fun (_, a) (_, b) -> compare b a) (List.of_seq (Hashtbl.to_seq changes_by_op)) in
      Hashtbl.reset changes_by_op;
      String.concat ", " (List.map (fun (k, v) -> Printf.sprintf "%s %d" k v) l))

(* the HTML Standard's relevant mutations of an img (4.8.4.3.5): those
   that run "update the image data" again (its load or error event
   again, the picture from the list of available images): its src,
   srcset or sizes set (to the same value too) or removed (its width
   not: WPT's relevant-mutations-lazy); its CORS settings or referrer
   policy attribute's state changed; inserted into or removed from a
   picture parent (moved within one too); adopted; its picture parent's
   source before it inserted or removed, or its srcset, sizes, media or
   type set or removed. Asked of the operation before it runs, done after
   it (None: none can be) *)
let image_mutations t op args =
  let node_opt n = try Some (node t n) with _ -> None in
  let restart (img : Dom.node) =
    if debug_queries then !slow_query_log (Printf.sprintf "img %d: update the image data again (%s)" img.Dom.id op);
    let u = owner_of t img in
    Hashtbl.replace u.images_restart img.id img; Hashtbl.replace u.images_watched img.id img in
  let in_picture (x : Dom.node) = match x.parent with Some p -> Dom.is_html p "picture" | None -> false in
  (* (a source's: the imgs after it in its picture parent) *)
  let imgs_after (x : Dom.node) =
    match x.parent with
    | Some p when Dom.is_html p "picture" ->
      let rec go = function [] -> [] | c :: rest -> if c == x then List.filter (fun y -> Dom.is_html y "img") rest else go rest in
      go (Dom.children p)
    | _ -> [] in
  let cors v = match v with None -> 0 | Some v when String.lowercase_ascii v = "use-credentials" -> 2 | Some _ -> 1 in
  match op, args with
  | ("setAttr" | "removeAttr" | "toggleAttr"), n :: k :: _ ->
    (match node_opt n with
     | Some e when Dom.is_html e "img" || Dom.is_html e "source" ->
       let k = String.lowercase_ascii k in
       let old = Dom.attr e k in
       Some (fun () ->
           let now = Dom.attr e k in
           let set = op = "setAttr" || now <> old in
           if Dom.is_html e "img" then begin
             if (set && List.mem k [ "src"; "srcset"; "sizes" ])
             || (k = "crossorigin" && cors old <> cors now)
             || (k = "referrerpolicy" && Request.policy_of_attr old <> Request.policy_of_attr now)
             then restart e
           end
           else if set && List.mem k [ "srcset"; "sizes"; "media"; "type" ] then List.iter restart (imgs_after e))
     | _ -> None)
  | "adopt", [ _; n ] ->
    (match node_opt n with Some e when Dom.is_html e "img" -> Some (fun () -> restart e) | _ -> None)
  | ("insert" | "replaceChild" | "removeChild" | "remove" | "replaceAll"), _ ->
    let ids = match op, args with
      | "insert", _ :: c :: _ -> [ c ]
      | "replaceChild", [ _; nw; old ] -> [ nw; old ]
      | ("removeChild" | "replaceAll"), [ _; c ] -> [ c ]
      | "remove", [ n ] -> [ n ]
      | _ -> [] in
    let nodes = List.filter_map node_opt ids in
    (* (a fragment's children: those moved; replaceAll's old children too) *)
    let nodes = List.concat_map (fun (x : Dom.node) ->
        match x.kind with Dom.Fragment -> Dom.children x | _ -> [ x ]) nodes
                @ (match op, args with
                    | "replaceAll", p :: _ -> (match node_opt p with Some p -> Dom.children p | None -> [])
                    | _ -> []) in
    let nodes = List.filter (fun (x : Dom.node) -> Dom.is_html x "img" || Dom.is_html x "source") nodes in
    if nodes = [] then None else begin
      let before = List.map (fun (x : Dom.node) -> (x, in_picture x, if Dom.is_html x "source" then imgs_after x else [])) nodes in
      Some (fun () ->
          List.iter (fun ((x : Dom.node), was, imgs) ->
              if Dom.is_html x "img" then (if was || in_picture x then restart x)
              else (List.iter restart imgs; List.iter restart (imgs_after x))) before)
    end
  | _ -> None

(* the DOM Standard's exceptions, as the script will throw them *)
let call_measured t op args =
  (* an input's type changed by an attribute change: its type change steps *)
  let input = match op, args with
    | ("setAttr" | "setAttrNS" | "removeAttr" | "removeAttrNS" | "toggleAttr" | "setAttrNode" | "removeAttrNode" | "setAttrValue"), n :: _ ->
      (match node t n with
       | e when Dom.is_html e "input" -> Some (e, Forms.type_of e, Forms.value_mode e, Forms.value e)
       | _ -> None
       | exception _ -> None)
    | _ -> None in
  try
    (* a form attribute set or removed: the parser's form association dropped *)
    (match op, args with
     | ("setAttr" | "removeAttr" | "toggleAttr"), n :: "form" :: _ ->
       (match node t n with e -> Hashtbl.remove Nodes.parser_form e.id | exception _ -> ())
     | _ -> ());
    let v0 = t.version in
    (* the focused element before (the cascade's invalidation) *)
    let old_focus = match op, args with
      | "setFocus", d :: _ -> (match node t d with d -> Some (Hashtbl.find_opt Nodes.focused d.id) | exception _ -> None)
      | _ -> None in
    (* the parent before a node's remove() (the cascade's invalidation) *)
    let old_parent = match op, args with
      | "remove", [ n ] -> (match node t n with e -> e.parent | exception _ -> None)
      | _ -> None in
    (* an attribute's value before (the cascade's invalidation) *)
    let old_attr = match op, args with
      | ("setAttr" | "removeAttr" | "toggleAttr"), n :: name :: _ ->
        (match node t n with e -> Some (Dom.attr e (String.lowercase_ascii name)) | exception _ -> None)
      | _ -> None in
    (* (the trace's key, made only for a change; an attribute's: whether
       its value was the same, as it was before the call) *)
    let same = match op, args with
      | "setAttr", [ n; k; v ] -> (match node t n with e -> Dom.attr e k = Some v | exception _ -> false)
      | _ -> false in
    let key () = match op, args with
      | "setAttr", [ n; k; _ ] ->
        (match node t n with
         | e -> Printf.sprintf "setAttr %s.%s%s" (node_name e) k (if same then " (same)" else "")
         | exception _ -> op)
      | "removeChild", [ _; c ] -> (match node t c with e -> "removeChild " ^ node_name e | exception _ -> op)
      | _ -> op in
    let images = image_mutations t op args in
    let r = call_ t op args in
    Option.iter (fun f -> f ()) images;
    if t.version <> v0 then mark_dirt ?old:old_attr ?old_focus ?old_parent t op args;
    (* (the operations that changed the tree, counted: the trace's) *)
    if t.version <> v0 then
      Mutex.protect changes_lock (fun () ->
          let key = key () in
          Hashtbl.replace changes_by_op key (1 + Option.value (Hashtbl.find_opt changes_by_op key) ~default:0));
    Option.iter (fun (e, ty, old_mode, old_value) ->
        if Forms.type_of e <> ty then Forms.type_changed e ~old_mode ~old_value) input;
    r
  with Nodes.Dom_error (name, m) -> failwith ("DOMException:" ^ name ^ ":" ^ m)

(* the calls a page's scripts make, by operation: how many, how long
   (ARIADNE_DEBUG: a slow script's trace says where its time went) *)
let profiling = Sys.getenv_opt "ARIADNE_DEBUG" <> None || Sys.getenv_opt "ARIADNE_STATS" <> None
let op_times : (string, int * float) Hashtbl.t = Hashtbl.create 64
(* the same, over all runs until taken (ARIADNE_DEBUG: every 10 s) *)
let op_totals : (string, int * float) Hashtbl.t = Hashtbl.create 64
(* (and the selector queries' by their selector: which ones cost) *)
let sel_totals : (string, int * float) Hashtbl.t = Hashtbl.create 64
let op_lock = Mutex.create ()
(* ARIADNE_SLOW_CALLS=MS: a call slower than MS ms told ([slow_call_log]),
   with each thread's processor time meanwhile, the most first: in this
   program of threads, which one worked while the call waited (mynos-9d65).
   [thread_times] reads them (the kernel's: tid, name, ms); a hook, the core
   being built on the host too. Lighter than ARIADNE_DEBUG: two readings a
   call, nothing else *)
let slow_calls_ms =
  match Sys.getenv_opt "ARIADNE_SLOW_CALLS" with
  | Some s -> Option.value (float_of_string_opt s) ~default:100.
  | None -> -1.
let call_timed t op args =
  let s0 = !thread_times () and t0 = t.clock () in
  Fun.protect (fun () -> call_measured t op args) ~finally:(fun () ->
      let ms = (t.clock () -. t0) *. 1000. in
      if ms >= slow_calls_ms then begin
        let before tid = match List.find_opt (fun (t', _, _) -> t' = tid) s0 with Some (_, _, c) -> c | None -> 0 in
        let d = List.filter_map (fun (tid, name, c) ->
            let d = c - before tid in if d > 0 then Some (d, name, tid) else None) (!thread_times ()) in
        let d = List.sort (fun (a, _, _) (b, _, _) -> compare b a) d in
        let arg = match args with _ :: a :: _ -> " " ^ (if String.length a > 60 then String.sub a 0 60 ^ "..." else a) | _ -> "" in
        !slow_call_log (Printf.sprintf "slow call %s%s: %.0f ms; threads' processor time meanwhile: %s" op arg ms
                          (if d = [] then "none"
                           else String.concat ", " (List.map (fun (d, n, tid) ->
                               Printf.sprintf "%s (%d) %d ms" (if n = "" then "?" else n) tid d)
                               (List.filteri (fun i _ -> i < 6) d))))
      end)

let call t op args =
  if not profiling then (if slow_calls_ms >= 0. then call_timed t op args else call_measured t op args)
  else begin
    (* (the clock alone, each call: ARIADNE_SLOW_CALLS has the threads'
       times; a call over 50 ms told) *)
    let t0 = t.clock () in
    Fun.protect (fun () -> call_measured t op args) ~finally:(fun () ->
        let d = t.clock () -. t0 in
        if d > 0.05 then
          !slow_query_log (Printf.sprintf "slow call %s: %.0f ms" op (d *. 1000.));
        Mutex.protect op_lock (fun () ->
            let n, s = Option.value (Hashtbl.find_opt op_times op) ~default:(0, 0.) in
            Hashtbl.replace op_times op (n + 1, s +. d);
            let n, s = Option.value (Hashtbl.find_opt op_totals op) ~default:(0, 0.) in
            Hashtbl.replace op_totals op (n + 1, s +. d);
            (match op, args with
             | ("query" | "queryAll" | "matches" | "closest"), _ :: sel :: _ when Hashtbl.length sel_totals < 2000 ->
               let k = op ^ " " ^ (if String.length sel > 80 then String.sub sel 0 80 else sel) in
               let n, s = Option.value (Hashtbl.find_opt sel_totals k) ~default:(0, 0.) in
               Hashtbl.replace sel_totals k (n + 1, s +. d)
             | _ -> ())))
  end
(* the totals since the last call, the costliest first *)
let take_sel_totals () =
  Mutex.protect op_lock (fun () ->
      let l = List.of_seq (Hashtbl.to_seq sel_totals) in
      Hashtbl.reset sel_totals;
      List.sort (fun (_, (_, a)) (_, (_, b)) -> compare b a) l)
let take_op_totals () =
  Mutex.protect op_lock (fun () ->
      let l = List.of_seq (Hashtbl.to_seq op_totals) in
      Hashtbl.reset op_totals;
      List.sort (fun (_, (_, a)) (_, (_, b)) -> compare b a) l)

(* the counts since the last call, the costliest first *)
let take_op_times () =
  Mutex.protect op_lock (fun () ->
      let l = List.of_seq (Hashtbl.to_seq op_times) in
      Hashtbl.reset op_times;
      List.sort (fun (_, (_, a)) (_, (_, b)) -> compare b a) l)


(* the caret to draw now: a live range's start (if collapsed), or the one
   told *)
let caret_now t =
  match t.caret_range with
  | Some id ->
    (match Nodes.range id with
     | r when r.Nodes.sc == r.ec && r.so = r.eo ->
       Some (r.sc, (match r.sc.Dom.kind with Dom.Text _ -> byte_of_utf16 (text_data r.sc) r.so | _ -> 0))
     | _ -> None
     | exception _ -> None)
  | None -> t.caret
