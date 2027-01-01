(* Ariadne, MyNOS's new browser (doc/decisions/browser.md, BROWSER-TODO.md).

     ariadne [URL]                  a window (the start page without a URL)
     ariadne --private [URL]        a private window: no cookies or history kept
     ariadne --dump URL             the page as text, and its links
     ariadne --layout URL [WIDTH]   the page's display list, laid out WIDTH wide
     ariadne --time URL             the time of each stage
     ariadne --check-images         imaged checked (tools/run-tests.sh)
     ariadne --check-js             jsd checked (tools/run-tests.sh)
     ariadne --check-media          media elements checked (tools/run-tests.sh)

   A page is loaded (Loader), decoded (Encoding), parsed by the HTML
   Standard's parser (Html, into Dom); its style sheets are fetched and
   parsed (Css, Selector), the cascade gives each element its style
   (Style), and layout (Layout) turns them into a display list, which the
   window paints. *)

(* Gfx's primitives as before the scale (mynos-69ff): Ariadne asks for none,
   and its pages draw much. Its toolbar is drawn at the user's scale
   (in_chrome), with the primitives that scale *)
module Scaled_gfx = Gfx
module Gfx = struct include Gfx include Gfx.Raw end

let usage () =
  prerr_endline "usage: ariadne [--private] [URL] | ariadne --dump URL | ariadne --layout URL [WIDTH] | ariadne --time URL | ariadne --version";
  exit 2

(* ---- pictures ---- *)

(* a picture of a page: its bytes, its own size (from imaged), and its
   pixels at the sizes it is drawn at (the last two) *)
(* [nw], [nh]: its concrete size by default (Layout.natural_concrete: an
   SVG's without natural dimensions, the default object size's); [nat]
   its natural dimensions *)
type pic = { data : string; nw : int; nh : int; nat : Layout.natural; mutable scaled : ((int * int) * Gfx.image) list;
             mutable asked : (int * int) list;
             readers : [ `All | `Origin of string ] (* whose scripts may read its pixels (a canvas's) *) }

(* a picture's natural dimensions: an SVG document's from its root
   element (Svg.natural_of_text; not NanoSVG's, whose viewBox stands for
   absent ones), else its own size *)
let looks_svg data =
  let n = min (String.length data) 4096 in
  let head = String.lowercase_ascii (String.sub data 0 n) in
  let has sub = let m = String.length sub in
    let rec go i = i + m <= n && (String.sub head i m = sub || go (i + 1)) in go 0 in
  has "<svg"
let natural_of data (w, h) =
  match (if looks_svg data then Svg.natural_of_text data else None) with
  | Some (nw, nh, r) ->
    Layout.{ natw = Option.value nw ~default:(-1); nath = Option.value nh ~default:(-1); natr = Option.value r ~default:0. }
  | None -> Layout.natural_of_size (w, h)

(* the pictures, by URL (None: not a picture, or not fetched); one lock
   for them all, the window's thread and the workers' *)
let pics_lock = Mutex.create ()
(* one more each time a picture arrives or is scaled (pics_lock): the
   window's kept painting is then stale *)
let pics_gen = ref 0

(* ---- a page and its style sheets ---- *)

(* a page's style sheets are those its document holds now (CSSOM's
   document.styleSheets): its <style>s, each parsed once per text, and its
   <link rel=stylesheet>s, fetched once; those a script adds are fetched in a
   thread of their own and apply when they arrive (they do not hold the page
   back, as in browsers) *)
type sheet_cache = {
  sheet_base : string;
  parsed : (string, Style.sheet list) Hashtbl.t;   (* a source's sheets (with its imports), under sheets_lock *)
  fetching : (string, unit) Hashtbl.t;             (* links being fetched (sheets_lock) *)
  mutable arrived : bool;                          (* a link's sheet arrived: style again (sheets_lock) *)
  (* the last call of current_sheets that had each source (sheets_lock):
     the sheets of texts gone (a sheet a script changed, each of its
     texts) forgotten; all kept, bsky.app's grew the heap by 200 MB *)
  used : (string, int) Hashtbl.t;
  mutable gen : int;
  (* one more at each change of [parsed]; current_sheets' last answer, its
     sources (the same list while the tree is: Style.sources) and [pgen]
     then, if every source's sheets were parsed: the same again, at once.
     A script's getComputedStyle asked for each property, the sheets' keys
     made and looked up each time: Repubblica's 10 000 a minute *)
  mutable pgen : int;
  mutable sheets_memo : (Style.source list * int * Style.sheet list) option;
}
let sheets_lock = Mutex.create ()

(* an img's request (the HTML Standard's "current request"): the URL it
   asked for, and whether its load or error event has been sent *)
(* [ienv]: asked for by a change of its environment (its viewport): a
   failure there changes nothing, fires nothing (the HTML Standard's
   "react to changes in the environment") *)
type img_req = { inode : Dom.node; iurl : string; mutable isettled : bool; ienv : bool }
(* a stylesheet link's: its sheet's key in the page's cache (source_key),
   its URL; None: its text given (CSSOM), loaded *)
type link_req = { lnode : Dom.node; lkey : string option; lurl : string; mutable lsettled : bool }

type loaded = {
  response : Loader.response;
  doc : Dom.node;
  base : string;                       (* what its links are resolved against *)
  sandbox : string list;               (* its active sandboxing flags (Dom_api.sandbox_flags): its iframe's, its CSP's *)
  mutable sheets : Style.sheet list;   (* as its document is now (css) *)
  css : sheet_cache;
  mutable title : string;
  mutable title_el : Dom.node option;              (* its title element, found last *)
  mutable title_version : int;                      (* the tree's version its title was read at *)
  mutable title_search : float;                     (* when its title element was looked for last *)
  mutable laid : (int * Layout.page) option;      (* for a width *)
  mutable last : Layout.page option;              (* the last laid out: painted while scripts have the tree *)
  mutable last_version : int;                     (* ... its scripts' tree's version then (-1: none) *)
  mutable styled : (int * Style.styles) option;   (* for a width *)
  pics : (string, pic option) Hashtbl.t;          (* under pics_lock *)
  started : (string, unit) Hashtbl.t;             (* fetches begun (pics_lock) *)
  ended : (string, unit) Hashtbl.t;               (* fetches over, a picture or not (pics_lock) *)
  imgs : (int, img_req) Hashtbl.t;                (* its imgs' requests, by element (the window's thread) *)
  svg_pics : (string, unit) Hashtbl.t;            (* of its pictures, those of inline svgs (Svg.data_url) *)
  lazy_imgs : (int, Dom.node * string) Hashtbl.t; (* loading=lazy imgs not yet near the viewport: their URLs *)
  mutable lazy_index : (Layout.page * Layout.index) option;   (* the last layout's index, for them *)
  mutable anim_shown : bool;                      (* CSS animations run in view (anim_tick) *)
  mutable view_index : (Layout.page * Layout.index) option;   (* ... as the viewport shows it, scrolled (in_view_index) *)
  mutable load_waits : string;
  mutable relaid : bool;                          (* laid out anew since its scripts were told (their observers) *)
  anim_dirt : (int, Dom.node) Hashtbl.t;          (* elements whose CSS animations run: restyled at the next frame *)
  hover_dirt : (int * string, Dom.node) Hashtbl.t; (* elements whose :hover changed (":hover"), whose :has() with :hover matches otherwise (":has-hover"): as attributes changed at the next restyle *)
  mutable anim_last : float;                      (* when they were last *)
  el_scroll : (int, int * int) Hashtbl.t;         (* its scroll containers' offsets (left, top), by element *)
  snapped : (int, int option * int option) Hashtbl.t;   (* ... the elements they are snapped to, across and down (CSS Scroll Snap) *)
  snap_passing : (int, int * int) Hashtbl.t;      (* ... those in a smooth scroll (from where): snapped at its end *)
  mutable snap_wheel : float;                     (* when the wheel last took one to its next snap position *)
  scrolled : (int, unit) Hashtbl.t;               (* ... changed since the last layout *)
  mutable scroll_gen : int;                       (* one more at each change of them *)                    (* what its load event waits for, last told (ARIADNE_DEBUG) *)
  links : (int, link_req) Hashtbl.t;              (* its sheet links', by element (the window's thread) *)
  mutable links_version : int;
  mutable links_ins : int;                         (* the parser's insertions then (Treebuilder's count) *)
  reported : (string, unit) Hashtbl.t;            (* resources its scripts have a timing entry of (css's) *)
  mutable imgs_version : int;                     (* its tree's version when its imgs were last looked at *)
  mutable imgs_ins : int;                         (* the parser's insertions then (Treebuilder's count) *)
  mutable imgs_view : int * int;                  (* the viewport its imgs chose their sources for *)
  hurried : (string, unit) Hashtbl.t;             (* fetches asked for first: on screen (pics_lock) *)
  policies : (string, string) Hashtbl.t;          (* an img's picture: the referrer policy it is fetched under, its referrerpolicy's (pics_lock) *)
  mutable sized : int;                            (* pictures whose size arrived (pics_lock) *)
  mutable laid_sized : int;                       (* ... when laid out *)
  mutable times : (string * float) list;  (* the stages' times, in ms *)
  mutable console : string;            (* what the page's scripts printed, their errors *)
  mutable session : Scripts.session option;  (* its scripts, kept while it is shown *)
  mutable js : Scripts.session option;       (* ... from the moment they start (its frames' realms are of it) *)
  mutable frames_version : int;              (* its tree's version when its iframes were last looked for *)
  mutable frames_scanned : bool;
  mutable load_sent : bool;                  (* a frame's page: its iframe's load event fired *)
  mutable window_loaded : bool;              (* its window's load event fired (its frames loaded) *)
  mutable scripts_done : bool;         (* its scripts have run (shown before, as browsers do) *)
  mutable attached : bool;             (* ... and the window has their session *)
  mutable closed : bool;
  frames : (int, frame) Hashtbl.t;     (* its iframes' documents, by element (the window's thread) *)
  mutable up : frame option;           (* a frame's page: the frame (its navigable); None: the tab's top *)
  tab : int;                           (* its tab's number (its top-level traversable: sessionStorage's) *)
  mutable t_relayout : float;          (* when laid out again for pictures' sizes *)
  mutable t_changed : float;           (* ... for its scripts' changes *)
  mutable font_gen : int;              (* the web fonts it was laid out with *)
  mutable lh : int;                    (* the view height [laid] and [styled] are for (vh) *)
  (* scroll anchoring (Layout.anchor_adjust): its viewport's scroll
     position as the window last drew it (unzoomed), and the adjustments
     made since that the window is to add to its own *)
  mutable view_y : int;
  mutable anchor_delta : int;
  mutable restyle : bool;              (* its scripts changed it: the changed parts' styles again *)
  (* restyles since the last layout (restyle_at, a script's style read
     among them): whether any, the nodes they changed (None: all), whether
     each changed nothing a layout reads *)
  mutable restyled_since : bool;
  mutable changed_since : (int, unit) Hashtbl.t option;
  mutable unchanged_since : bool;
  (* (the restyles since then all an animation's steps of layers'
     elements, their opacity and transform alone: those elements' styles,
     to patch the last layout with (Layout.patch_layers); and those patched
     since its last layout, laid out again by the next) *)
  mutable patch_ok : bool;
  patch_styles : (int, Style.t) Hashtbl.t;
  patched : (int, unit) Hashtbl.t;
  mutable relaying : bool;             (* a layout being made in the background *)
  mutable inval : int;                 (* the layout dropped without the DOM's lock (an element's wheel scroll): counted, a layout made meanwhile not kept *)
  mutable sharing : bool;              (* its scripts' layout the window's while it loads: their changes its restyle's *)
  lcache : Layout.cache;               (* its measurements, kept from one layout to the next *)
  progress : Loader.progress;          (* its requests (its frames' too): asked, answered *)
  mutable settled : bool;              (* loaded: its window's load fired, nothing it asked for pending (or stopped) *)
}

(* an iframe's browsing context: the page it holds, loaded in a thread of
   its own; navigated by its links and scripts *)
and frame = {
  nav : int;                           (* its navigable's number, for scripts' windows ("nav:" n): one for its life *)
  mutable newest : loaded option;      (* the page last made for it, shown or not yet (its head's scripts running) *)
  mutable asked : source;              (* what its attributes say: a change loads it again *)
  mutable current : source;            (* what it shows (navigated since) *)
  fbase : string;                      (* its parent's base: a srcdoc's *)
  mutable gen : int;                   (* its loads: only the last one's page is kept *)
  mutable child : loaded option;       (* under frames_lock *)
  mutable started : bool;              (* its scripts' timers and its pictures started *)
  mutable fscroll : int;
  mutable fw : int; mutable fh : int;  (* its size, as last drawn *)
  mutable fsized : Layout.page option; (* not drawn yet: the parent's layout its size was taken from *)
  fpage : loaded;                      (* the page whose iframe it is *)
  felement : Dom.node;                 (* the iframe *)
}
and source = Src of string | Srcdoc of string | Blank | Post of string * (string * string)   (* a form's POST: url, its content type and body *)

let frames_lock = Mutex.create ()

(* page zoom (Ctrl+, Ctrl-, Ctrl-0): by site (its origin), for the session,
   as browsers keep it; Chrome's steps *)
let zooms : (string, float) Hashtbl.t = Hashtbl.create 8
let zoom_steps = [| 0.25; 0.33; 0.5; 0.67; 0.75; 0.8; 0.9; 1.; 1.1; 1.25; 1.5; 1.75; 2.; 2.5; 3.; 4.; 5. |]
(* (a frame's: its tab's page's) *)
let rec page_zoom (l : loaded) = match l.up with
  | Some f -> page_zoom f.fpage
  | None -> Option.value (Hashtbl.find_opt zooms (Scripts.origin l.response.url)) ~default:1.
let zoom_step (l : loaded) d =
  let z = page_zoom l in
  let n = Array.length zoom_steps in
  let rec at i = if i >= n - 1 || zoom_steps.(i) >= z -. 0.001 then i else at (i + 1) in
  let i = at 0 in
  let i = if d > 0 then (if zoom_steps.(i) > z +. 0.001 then i else min (n - 1) (i + 1)) else if d < 0 then max 0 (i - 1) else 7 in
  let k = Scripts.origin l.response.url in
  if zoom_steps.(i) = 1. then Hashtbl.remove zooms k else Hashtbl.replace zooms k zoom_steps.(i)
(* the devicePixelRatio each page's scripts were told (by session) *)
let dpr_told : (int, float) Hashtbl.t = Hashtbl.create 8
(* a length in the screen's pixels as CSS pixels at zoom z *)
let unzoom z v = if z = 1. then v else int_of_float (Float.round (float v /. z))
let zoomv z v = if z = 1. then v else int_of_float (Float.round (float v *. z))

let navs = Atomic.make 0
let new_nav () = 1 + Atomic.fetch_and_add navs 1

let now = Unix.gettimeofday

(* ARIADNE_DEBUG: what takes time (the page's stages, the pictures, slow
   frames), in the kernel log, in ms since the start *)
let debug = Sys.getenv_opt "ARIADNE_DEBUG" <> None
let trace_class = Sys.getenv_opt "ARIADNE_TRACE_CLASS"
let contains s k =
  let n = String.length s and m = String.length k in
  let rec go i = i + m <= n && (String.sub s i m = k || go (i + 1)) in go 0
let t_start = now ()
(* a message's data: URLs, as their type and size (an inline svg's are long) *)
let short_data m =
  let b = Buffer.create (String.length m) and n = String.length m in
  let rec go i =
    if i >= n then ()
    else if i + 5 <= n && String.sub m i 5 = "data:" then begin
      (* the URL runs to a space, or to ": " (the trace's own) *)
      let rec stop j = if j >= n || m.[j] = ' ' || (m.[j] = ':' && j + 1 < n && m.[j + 1] = ' ') then j else stop (j + 1) in
      let j = stop i in
      if j - i <= 80 then Buffer.add_string b (String.sub m i (j - i))
      else begin
        let mime = match String.index_from_opt m i ';', String.index_from_opt m i ',' with
          | Some k, Some c when k < c -> String.sub m i (k - i)
          | _, Some c when c < j -> String.sub m i (c - i)
          | _ -> "data:" in
        Buffer.add_string b (Printf.sprintf "%s (%d bytes)" mime (j - i))
      end;
      go j
    end else (Buffer.add_char b m.[i]; go (i + 1)) in
  go 0;
  Buffer.contents b

(* ARIADNE_STATS: ARIADNE_DEBUG's summaries every 10 s alone (the calls to
   the tree, the layout's parts, the painting by kind, the window's frames,
   each thread's processor time), none of its traces: those cost ms each and
   made the figures they told (a Pi's Meet call: the main thread 78% of a
   processor under the trace and bytecode, 10% natively without) *)
let stats = debug || Sys.getenv_opt "ARIADNE_STATS" <> None
(* ARIADNE_NO_PATCH: an animation's steps laid out as before (to compare) *)
let no_patch = Sys.getenv_opt "ARIADNE_NO_PATCH" <> None
let trace_if on fmt = Printf.ksprintf (fun m ->
    if on then begin
      let m = short_data m in
      (* the kernel's log keeps lines of 190 bytes or so: longer ones in parts *)
      let t = (now () -. t_start) *. 1000. and part = 150 in
      let rec go i =
        if i < String.length m then begin
          Mynos.log (Printf.sprintf "ariadne %6.0f: %s%s\n" t (if i = 0 then "" else "... ")
                       (String.sub m i (min part (String.length m - i))));
          go (i + part)
        end in
      if m = "" then Mynos.log (Printf.sprintf "ariadne %6.0f:\n" t) else go 0
    end) fmt
let trace fmt = trace_if debug fmt
let strace fmt = trace_if stats fmt
let () = if debug then Loader.cookie_ignored := (fun host name why ->
    trace "cookie %s=... from %s ignored: %s" name host why)

(* the page's slow queries (ARIADNE_DEBUG) in the same log *)
let () = Media_element.log := (fun m -> trace "%s" m)

let () = Dom_api.slow_query_log := (fun m -> trace "%s" m)
let () = Dom_api.note_log := (fun m -> Mynos.log (Printf.sprintf "ariadne: %s\n" m))
let () = Loader.note_hook := (fun m -> Mynos.log (Printf.sprintf "ariadne: request %s\n" m))

(* a style sheet's text, fetched ([get]: the page's fetches begun ahead) *)
(* the sheets' texts, by URL (a <link>'s CSSOM sheet is made from it) *)
let css_texts : (string, string) Hashtbl.t = Hashtbl.create 32

let fetch_css ?(get = fun u -> Loader.load ~dest:Loader.Style u) url =
  match get url with
  | r when Loader.ok r ->
    let t = snd (Encoding.to_utf8 ?transport:(Encoding.charset_of_content_type r.content_type) r.body) in
    Mutex.protect sheets_lock (fun () -> Hashtbl.replace css_texts url t);
    Some t
  | _ -> None

(* a sheet, after the sheets it imports (three levels at most): those
   fetched together, used in their order *)
let rec with_imports ?get ?parsed ~base ~depth ?media text =
  (* (parsed already, with the page's other sheets: numbered now; its place
     in the cascade is its place in the page's list, after its imports) *)
  let sh = match parsed with
    | Some sh -> Style.number sh
    | None -> Style.parse_sheet ~base ?media text in
  let imported =
    if depth >= 3 then []
    else
      let fetching = List.map (fun (u, mq) ->
          let url = Url.resolve base u in
          (url, mq, Loader.ahead (fun () -> fetch_css ?get url))) sh.imports in
      List.concat_map (fun (url, mq, a) ->
          let media = match mq with [] -> media | q -> Some (Css.to_string q) in
          match Loader.await a with
          | Some t -> with_imports ?get ~base:url ~depth:(depth + 1) ?media t
          | None -> []) fetching in
  imported @ [ sh ]

(* (a long text by its digest, made once for the same string: a sheet
   a script changed, its whole text, 1.5 MB on bsky.app, was in its key,
   copied and hashed at each restyle: 20 ms. The same string: a <style>'s
   text node's own, Dom.text_content; 64 of them, a page's and its
   frames' sheets: Gmail's, more than 16 long ones, had each hashed again
   at each new collection of the sheets, 2.3 MB, 97 ms on a Pi 400) *)
let text_keys = Array.make 64 ("", "") and text_keys_next = ref 0 and text_keys_lock = Mutex.create ()
let text_key t =
  if String.length t < 4096 then t
  else Mutex.protect text_keys_lock (fun () ->
      match Array.find_opt (fun (x, _) -> x == t) text_keys with
      | Some (_, k) -> k
      | None ->
        let k = "#" ^ Digest.to_hex (Digest.string t) in
        text_keys.(!text_keys_next) <- (t, k);
        text_keys_next := (!text_keys_next + 1) mod Array.length text_keys;
        k)
let source_key = function
  | Style.Inline_sheet (t, m) -> "s" ^ Option.value m ~default:"" ^ "\000" ^ text_key t
  | Style.Linked (h, m) -> "l" ^ Option.value m ~default:"" ^ "\000" ^ h
  | Style.Linked_text (h, m, t) -> "t" ^ Option.value m ~default:"" ^ "\000" ^ h ^ "\000" ^ text_key t

(* a linked sheet fetched in the background (a link a script added), once *)
let start_sheet ?get c k href media =
  let u = Url.resolve c.sheet_base href in
  let start = Mutex.protect sheets_lock (fun () ->
      if Hashtbl.mem c.fetching k || Hashtbl.mem c.parsed k then false else (Hashtbl.replace c.fetching k (); true)) in
  if start then
    ignore (Thread.create (fun () -> Loader.name_thread "sheet";
        trace "sheet %s: added by a script, fetching" u;
        let s = match fetch_css ?get u with Some t -> with_imports ?get ~base:u ~depth:0 ?media t | None -> [] in
        trace "sheet %s: %d rules" u (List.fold_left (fun a (sh : Style.sheet) -> a + List.length sh.rules) 0 s);
        Mutex.protect sheets_lock (fun () -> Hashtbl.replace c.parsed k s; c.pgen <- c.pgen + 1; c.arrived <- true);
        !Scripts.window_wake ~now:false) ())

(* a <style>'s sheet parsed in the background, its imports fetched (a
   <style> a script added, its load event: links_tick), once *)
let start_style ?get c k text media =
  let start = Mutex.protect sheets_lock (fun () ->
      if Hashtbl.mem c.fetching k || Hashtbl.mem c.parsed k then false else (Hashtbl.replace c.fetching k (); true)) in
  if start then
    ignore (Thread.create (fun () -> Loader.name_thread "style";
        let s = with_imports ?get ~base:c.sheet_base ~depth:0 ?media text in
        Mutex.protect sheets_lock (fun () -> Hashtbl.replace c.parsed k s; c.pgen <- c.pgen + 1; c.arrived <- true);
        !Scripts.window_wake ~now:false) ())

(* the sheets of [doc] as it is now; [wait]: links fetched now (the page's
   own, when it loads), else in the background *)
let rec current_sheets ?(wait = false) ?(wait_for = fun _ -> false) ?get c doc =
  let sources = Style.sources doc in
  match Mutex.protect sheets_lock (fun () -> match c.sheets_memo with
      | Some (src, g, sheets) when src == sources && g = c.pgen -> Some sheets
      | _ -> None) with
  | Some sheets -> sheets
  | None ->
    let pending = ref false in
    let sheets = current_sheets_ ~wait ~wait_for ?get ~pending c sources in
    (* (complete: no link's sheet still on its way) *)
    Mutex.protect sheets_lock (fun () -> c.sheets_memo <- if !pending then None else Some (sources, c.pgen, sheets));
    sheets
and current_sheets_ ~wait ~wait_for ?get ~pending c sources =
  let parsed k = Mutex.protect sheets_lock (fun () -> Hashtbl.find_opt c.parsed k) in
  (* (each source's key, once) *)
  let keyed = List.map (fun src -> (src, source_key src)) sources in
  (* the sheets to parse now: their base, text (None: a fetch that failed)
     and media, by key *)
  let todo = List.filter_map (fun (src, k) ->
      if parsed k <> None then None
      else match src with
        | Style.Inline_sheet (t, media) -> Some (k, (c.sheet_base, Some t, media))
        | Style.Linked_text (href, media, t) -> Some (k, (Url.resolve c.sheet_base href, Some t, media))
        | Style.Linked (href, media) ->
          let u = Url.resolve c.sheet_base href in
          if wait || wait_for u then Some (k, (u, fetch_css ?get u, media)) else None) keyed in
  (* parsed together, in the worker domains (Par); numbered below, in order *)
  Style.prepare ();
  let tp = now () in
  let sheets = Par.map (fun (_, (base, t, media)) -> Option.map (Style.parse_sheet_unnumbered ~base ?media) t) todo in
  if todo <> [] then
    trace "sheets: %d parsed in %.0f ms (%d bytes; %d worker domains)" (List.length todo) ((now () -. tp) *. 1000.)
      (List.fold_left (fun a (_, (_, t, _)) -> a + Option.fold ~none:0 ~some:String.length t) 0 todo) (Par.workers ());
  let ready = List.combine (List.map fst todo) sheets in
  Mutex.protect sheets_lock (fun () ->
      c.gen <- c.gen + 1;
      List.iter (fun (_, k) -> Hashtbl.replace c.used k c.gen) keyed;
      if c.gen mod 8 = 0 then begin
        let old = Hashtbl.fold (fun k _ acc ->
            let text_keyed = k <> "" && (k.[0] = 's' || k.[0] = 't') in
            if text_keyed && Option.value (Hashtbl.find_opt c.used k) ~default:0 < c.gen - 4 then k :: acc else acc) c.parsed [] in
        List.iter (fun k -> Hashtbl.remove c.parsed k; Hashtbl.remove c.used k) old;
        if old <> [] then c.pgen <- c.pgen + 1
      end);
  List.concat_map (fun (src, k) ->
      match parsed k with
      | Some s -> s
      | None ->
        let store s = Mutex.protect sheets_lock (fun () -> Hashtbl.replace c.parsed k s; c.pgen <- c.pgen + 1) in
        match List.assoc_opt k ready, List.assoc_opt k todo with
        | Some (Some sh), Some (base, Some t, media) ->
          let s = with_imports ?get ~parsed:sh ~base ~depth:0 ?media t in store s; s
        | Some None, _ -> store []; []
        | _ ->
          match src with
          | Style.Linked (href, media) -> pending := true; start_sheet ?get c k href media; []
          (* (forgotten meanwhile, another call's: parsed now) *)
          | Style.Inline_sheet (t, media) ->
            let s = with_imports ?get ~base:c.sheet_base ~depth:0 ?media t in store s; s
          | Style.Linked_text (href, media, t) ->
            let s = with_imports ?get ~base:(Url.resolve c.sheet_base href) ~depth:0 ?media t in store s; s)
    keyed

(* realm_frame, defined below (it loads a page itself) *)
let realm_frame_ref : (loaded -> Scripts.session -> Dom.node -> string list) ref = ref (fun _ _ _ -> [])
(* an img's state for the page's scripts (image_state, below) *)
let image_state_ref : (loaded -> Dom.node -> string list) ref = ref (fun _ _ -> [ "1"; "0"; "0" ])
(* share_layout, defined below (the window's layout) *)
let share_layout_ref : (loaded -> Scripts.session -> size:(unit -> int * int) -> before:(unit -> unit) -> unit) ref =
  ref (fun _ _ ~size:_ ~before:_ -> ())
let image_pixels_ref : (loaded -> Dom.node -> string list) ref = ref (fun _ _ -> [])
let decode_picture_ref : (string -> string list) ref = ref (fun _ -> [])
let set_scroll_ref : (loaded -> Dom.node -> int -> int -> unit) ref = ref (fun _ _ _ _ -> ())
let frame_window_ref : (loaded -> Scripts.session -> Dom.node -> string list) ref = ref (fun _ _ _ -> [])
let frame_views_ref : (loaded -> Scripts.session -> unit -> string list) ref = ref (fun _ _ () -> [])
let window_step_ref : (loaded -> string -> string -> string list) ref = ref (fun _ _ _ -> [])
(* the scripts the keys go to: those of the page or frame the focus is in,
   as the user's presses and the scripts' focus() moved it (an editor in a
   frame: CryptPad's pad, two frames deep) *)
let key_session : Scripts.session option ref = ref None
(* whether there is a microphone (soundd's input: a virtio card's, a USB
   one's); [MIC-HAS] MyNOS 1.0's package build makes it false: 1.0's soundd
   records nothing, its mediad has no microphone node *)
let mic_has () = match Sound.input () with (rate, _, _) -> rate > 0 | exception _ -> false
(* the microphone's choices, by origin, for the session (Allow, Block); the
   ask shown: its page's session, its number, the origin *)
let mic_choice : (string, bool) Hashtbl.t = Hashtbl.create 4
let mic_bar : (Scripts.session * int * string) option ref = ref None
(* whether there is a camera (a driver registered "camera": testcam, a USB
   one's); the camera's choices, by origin, as the microphone's *)
let cam_has () = try Mynos.lookup "camera" >= 0 with _ -> false
let cam_choice : (string, bool) Hashtbl.t = Hashtbl.create 4
(* what an ask wants: "audio" (the microphone), "video" (the camera), "both" *)
let ask_what (s : Scripts.session) id = Option.value (List.assoc_opt id s.Scripts.dom.ask_what) ~default:"audio"

(* a page's session given the window's answers (its pictures' state, its
   scrolls, its frames' realms and windows, its sheets' texts): a loaded
   page's (load's on_session), and a frame realm's made at a script's ask
   (whose own iframes, CKEditor's editing frame, need them too) *)
let hook_session l (ss : Scripts.session) =
  ss.Scripts.dom.image_state <- image_state_ref.contents l;
  ss.Scripts.dom.image_pixels <- image_pixels_ref.contents l;
  ss.Scripts.dom.decode_picture <- !decode_picture_ref;
  ss.Scripts.dom.set_scroll <- set_scroll_ref.contents l;
  ss.Scripts.fresh <- (fun () -> 1_000_000 * l.scroll_gen);
  ss.Scripts.dom.frame_realm <- realm_frame_ref.contents l ss;
  ss.Scripts.dom.frame_window <- frame_window_ref.contents l ss;
  ss.Scripts.dom.frame_views <- frame_views_ref.contents l ss;
  ss.Scripts.dom.window_step <- window_step_ref.contents l;
  ss.Scripts.dom.sheet_text <- (fun n ->
      match Dom.attr n "href" with
      | Some h -> Mutex.protect sheets_lock (fun () -> Hashtbl.find_opt css_texts (Url.resolve l.css.sheet_base h))
      | None -> None);
  ss.Scripts.dom.import_text <- (fun u -> Mutex.protect sheets_lock (fun () -> Hashtbl.find_opt css_texts u));
  ss.Scripts.dom.clipboard_read <- (fun () -> try Clipboard.get () with _ -> "");
  ss.Scripts.dom.clipboard_write <- (fun s -> try Clipboard.set s with _ -> ());
  (* (a chosen file's bytes, the user's own: read when the page asks) *)
  ss.Scripts.dom.read_file <- (fun p -> try Some (In_channel.with_open_bin p In_channel.input_all) with _ -> None);
  ss.Scripts.dom.mic_has <- mic_has;
  ss.Scripts.dom.cam_has <- cam_has

(* the preload scanner (as browsers' speculative parsers): a document's
   text read ahead by its tokens alone, for what it will fetch: its <base>,
   its sheets, its scripts' srcs (a script's, a style's text skipped) *)
let preload_scan text =
  let tok = Tokenizer.create text in
  let base = ref None and urls = ref [] in
  let rec go k =
    if k > 0 then
      match Tokenizer.next tok with
      | Tokenizer.Eof -> ()
      | Tokenizer.Start_tag { name; attrs; self_closing } ->
        let a n = List.assoc_opt n attrs in
        (match name with
         | "base" -> if !base = None then base := a "href"
         | "link" ->
           (match a "rel", a "href" with
            | Some rel, Some h when List.mem "stylesheet" (String.split_on_char ' ' (String.lowercase_ascii rel))
                                    && not (List.mem "alternate" (String.split_on_char ' ' (String.lowercase_ascii rel))) ->
              urls := `Sheet h :: !urls
            | _ -> ())
         | "script" ->
           (match a "src", String.lowercase_ascii (String.trim (Option.value (a "type") ~default:"")) with
            | Some src, ("" | "text/javascript" | "application/javascript" | "application/ecmascript" | "text/ecmascript"
                        | "application/x-javascript" | "text/jscript") when String.trim src <> "" && a "nomodule" = None ->
              urls := `Script (String.trim src) :: !urls
            | _ -> ());
           if not self_closing then Tokenizer.set_state tok Tokenizer.Script_data
         | "style" | "xmp" | "iframe" | "noembed" | "noframes" -> Tokenizer.set_state tok Tokenizer.Rawtext
         | "title" | "textarea" -> Tokenizer.set_state tok Tokenizer.Rcdata
         | "plaintext" -> Tokenizer.set_state tok Tokenizer.Plaintext
         | _ -> ());
        go (k - 1)
      | _ -> go (k - 1) in
  go 200_000;
  (!base, List.rev !urls)

(* the window's viewport (its view's inside), as last drawn: the srcset
   candidate the layout will pick; a page's scripts' viewport until the
   window draws it (their resize steps: none for the first) *)
let fetch_width = ref 878
and fetch_height = ref 600

(* a frame's viewport: its iframe's content box as last drawn; before
   it is, as its parent's last layout lays it out (None: not laid out yet) *)
let frame_view (f : frame) =
  if f.started then Some (f.fw, f.fh)
  else match f.fpage.last with
    | None -> None
    | Some p ->
      (match f.fsized with
       | Some q when q == p -> ()
       | _ ->
         f.fsized <- Some p;
         (match Layout.frame_size p f.felement with Some (w, h) -> f.fw <- w; f.fh <- h | None -> ()));
      Some (f.fw, f.fh)

(* the viewport a page's imgs choose their sources for (srcset's,
   picture's media): its own; a frame's (frame_view), the window's *)
let img_view l = match l.up, l.session with
  | Some f, s ->
    (match frame_view f, s with
     | Some v, _ -> v
     | None, Some s when fst s.Scripts.view > 0 && snd s.view > 0 -> s.view
     | None, _ -> (f.fw, f.fh))
  | None, Some s when fst s.Scripts.view > 0 && snd s.view > 0 -> s.view
  | None, _ -> (!fetch_width, !fetch_height)

(* each document's base, for :visited (its links resolved as clicked;
   kept while the document lives) *)
module Doc_bases = Ephemeron.K1.Make (struct type t = Dom.node let equal = ( == ) let hash (n : Dom.node) = n.id end)
let doc_bases : string Doc_bases.t = Doc_bases.create 16
let doc_bases_lock = Mutex.create ()
let set_doc_base doc base = Mutex.protect doc_bases_lock (fun () -> Doc_bases.replace doc_bases doc base)
let () =
  Nodes.visited_gen := (fun () -> Atomic.get Places.visited_gen);
  (* (each link's answer kept while its href and the history are the same:
     a restyle of 3000 links resolved each again) *)
  let known = Doc_bases.create 64 and known_lock = Mutex.create () in
  Nodes.link_visited := (fun n ->
      match Dom.attr n "href" with
      | None -> false
      | Some h ->
        let g = Atomic.get Places.visited_gen in
        match Mutex.protect known_lock (fun () -> Doc_bases.find_opt known n) with
        | Some (h', g', v) when h' == h && g' = g -> v
        | _ ->
          let v = match Dom.node_document n with
            | Some d ->
              (match Mutex.protect doc_bases_lock (fun () -> Doc_bases.find_opt doc_bases d) with
               | Some b -> Places.visited (Url.resolve b (String.trim h))
               | None -> false)
            | None -> false in
          Mutex.protect known_lock (fun () -> Doc_bases.replace known n (h, g, v));
          v)

let load ?post ?html ?base_url ?framed ?frame ?(tab = 0) ?parent ?agent ?(sandbox = []) ?early ?committed ?(progress = Loader.new_progress ()) ?on_download ?referrer ?user url =
  let t0 = now () in
  (* [html]: a document given (an iframe's srcdoc, about:blank) *)
  let response = match html with
    | Some body -> { Loader.url; status = "200 OK"; content_type = "text/html; charset=utf-8"; body; headers = [] }
    | None ->
      let dest = if framed = Some true then Loader.Iframe else Loader.Document in
      Loader.counted progress (fun () -> Loader.load ?post ?on_download ~dest ?referrer ?user (Url.of_typed url)) in
  let t1 = now () in
  (* its active sandboxing flags: its iframe's (and its parent's), and its
     response's Content Security Policy's sandbox directive (an enforced
     policy's: CSP 3, the HTML Standard's) *)
  let sandbox = List.fold_left (fun acc (k, v) ->
      if k <> "content-security-policy" then acc
      else List.fold_left (fun acc policy ->
          List.fold_left (fun acc directive ->
              match String.split_on_char ' ' (String.trim directive) |> List.filter (( <> ) "") with
              | name :: rest when String.lowercase_ascii name = "sandbox" ->
                Dom_api.sandbox_union acc (Dom_api.sandbox_flags (String.concat " " rest))
              | _ -> acc) acc (String.split_on_char ';' policy)) acc (String.split_on_char ',' v))
      sandbox response.headers in
  let scripting = Scripts.enabled && not (List.mem "scripts" sandbox) in
  let text, _ = Loader.document response in
  let t2 = now () in
  (* an XHTML page: the XML parser's (a page that is not well-formed: its
     error, as browsers show it); else the HTML parser's, run by the
     scripts (Scripts.run: it returns to them at each script's end tag) *)
  let parser = ref None in
  let doc =
    let ct = String.lowercase_ascii (List.hd (String.split_on_char ';' response.content_type)) |> String.trim in
    if ct = "application/xhtml+xml" then
      (try Xml.parse ~ctype:ct text with Xml.Error (line, m) -> Xml.error_document ~ctype:ct (line, m))
    else if ct = "text/xml" || ct = "application/xml" || ct = "image/svg+xml" || String.ends_with ~suffix:"+xml" ct then
      (* an XML document: its tree (the HTML Standard's XML parser), from its text *)
      let raw = snd (Encoding.to_utf8 ?transport:(Encoding.charset_of_content_type response.content_type) response.body) in
      (try Xml.parse ~ctype:ct raw with Xml.Error (line, m) -> Xml.error_document ~ctype:ct (line, m))
    else (let p = Treebuilder.start ~scripting text in parser := Some p; p.doc) in
  let parser = !parser in
  (* its Content Security Policy headers (CSP 3), for its scripts' realm *)
  Dom_api.set_doc_csp doc (List.filter_map (fun (k, v) -> if k = "content-security-policy" then Some v else None) response.headers);
  let scanned_base, scanned = match parser with Some _ -> preload_scan text | None -> (None, []) in
  let t3 = now () in
  let doc_base = Option.value base_url ~default:response.url in
  let base = match parser with
    | Some _ -> (match scanned_base with Some h -> Url.resolve doc_base h | None -> doc_base)
    | None ->
      match Dom.find (fun n -> Dom.is_html n "base" && Dom.attr n "href" <> None) doc with
      | Some b -> Url.resolve doc_base (Option.get (Dom.attr b "href"))
      | None -> doc_base in
  (* fetched ahead, all at once (as browsers' preload scanners): the
     sheets, the scripts' srcs; each used in document order *)
  let ahead = Hashtbl.create 16 in
  (* (the page's subresources: their referrer the page) *)
  let page_url = response.Loader.url in
  let start ~dest u = if not (Hashtbl.mem ahead u) then
      Hashtbl.replace ahead u (Loader.ahead (Loader.counted_later progress (fun () -> Loader.load ~dest ~referrer:page_url u))) in
  (match parser with
   | Some _ ->
     List.iter (function
         | `Sheet h -> start ~dest:Loader.Style (Url.resolve base h)
         | `Script h -> if scripting then start ~dest:Loader.Script (Url.resolve base h)) scanned
   | None ->
     List.iter (function Style.Linked (h, _) -> start ~dest:Loader.Style (Url.resolve base h) | Style.Inline_sheet _ | Style.Linked_text _ -> ()) (Style.sources doc));
  let parser_sheets = Hashtbl.create 8 in
  (match parser with
   | Some _ -> List.iter (function `Sheet h -> Hashtbl.replace parser_sheets (Url.resolve base h) () | `Script _ -> ()) scanned
   | None -> ());
  let get u = match Hashtbl.find_opt ahead u with
    | Some a -> Hashtbl.remove ahead u; Loader.await a
    | None -> Loader.counted progress (fun () -> Loader.load ~dest:Loader.Style ~referrer:page_url u) in
  let css = { sheet_base = base; parsed = Hashtbl.create 16; fetching = Hashtbl.create 4; arrived = false;
              used = Hashtbl.create 16; gen = 0; pgen = 0; sheets_memo = None } in
  (* the sheets: the document's so far (all of it, unless its parse waits
     for its scripts: then the head's, when it is shown) *)
  let sheets = if parser = None then current_sheets ~wait:true ~get css doc else [] in
  set_doc_base doc base;
  let t4 = now () in
  let ms a b = (b -. a) *. 1000. in
  let title_of () = match Dom.find (fun n -> Dom.is_html n "title") doc with
    | Some t -> String.trim (Text.collapse (Dom.text_content t)) | None -> "" in
  let l = { response; doc; base; sandbox; sheets; css; title = title_of (); title_el = None; title_version = -2; title_search = 0.; laid = None; last = None; styled = None;
            pics = Hashtbl.create 16; started = Hashtbl.create 16; ended = Hashtbl.create 16; imgs = Hashtbl.create 16; svg_pics = Hashtbl.create 4; lazy_imgs = Hashtbl.create 4; lazy_index = None; view_index = None; anim_shown = false; load_waits = ""; relaid = false; anim_dirt = Hashtbl.create 8; hover_dirt = Hashtbl.create 8; anim_last = 0.; el_scroll = Hashtbl.create 4; snapped = Hashtbl.create 2; snap_passing = Hashtbl.create 1; snap_wheel = 0.; scrolled = Hashtbl.create 4; scroll_gen = 0; imgs_version = -1; imgs_ins = -1; imgs_view = (0, 0); links = Hashtbl.create 8; links_version = -1; links_ins = -1; reported = Hashtbl.create 16; hurried = Hashtbl.create 16; policies = Hashtbl.create 4;
            sized = 0; laid_sized = 0; console = ""; session = None; js = None; scripts_done = false; attached = false;
            frames_version = -1; frames_scanned = false; load_sent = false; window_loaded = false;
            closed = false; frames = Hashtbl.create 2; up = frame; tab; last_version = -1; t_relayout = 0.; t_changed = 0.; font_gen = 0; restyle = false; restyled_since = false; changed_since = None; unchanged_since = true; patch_ok = true; patch_styles = Hashtbl.create 4; patched = Hashtbl.create 4; relaying = false; inval = 0; sharing = false; lcache = Layout.new_cache (); progress; settled = false; lh = 0; view_y = 0; anchor_delta = 0;
            times = [ "load", ms t0 t1; "decode", ms t1 t2; "parse", ms t2 t3; "css", ms t3 t4 ] } in
  Option.iter (fun f -> f.newest <- Some l) frame;
  (* [early]: the page given to the window now, parsed and styled, before
     its scripts (browsers show what they have while scripts load and
     run); they then run with the tree held, a script at a time *)
  let shown = ref false in
  (* once shown (laid out by the window), one layout of the document, as
     browsers have: its scripts' geometry reads while it loads are of the
     window's layout, at the size it is shown at (not one of their own,
     made again by the window: Amazon's results, twice 3.4 s); the
     script-blocking sheets (the parser's) waited for and in it, the
     parser's insertions seen (the styles of all made again, as the
     scripts' own layout did) *)
  let shared = ref false and ins_seen = ref 0 and ins_shown = ref 0 in
  let share () =
    match l.js, l.laid with
    | Some ss, Some (w, _) when !shown && not !shared ->
      shared := true;
      let size = ref (w, l.lh) in
      ins_seen := Atomic.get Treebuilder.document_insertions;
      Scripts.with_page l.tab (fun () ->
          (* (made after it was shown: what the parser inserted meanwhile
             not among the changes, the styles made again) *)
          if !ins_seen <> !ins_shown then (l.styled <- None; l.laid <- None);
          l.sharing <- true;
          (* the parser's insertions from now on: changes, as the scripts' *)
          Treebuilder.watch doc (fun p c -> Dom_api.parsed_insert ss.Scripts.dom p c);
          !share_layout_ref l ss
            (* (the window's size now: its last layout's width, else its
               styles', and its view's height; the one when the layout
               stood was kept until it stood again, the window's layout
               and the scripts' then at two heights, each made anew from
               nothing after the other: bsky.app's 400 ms ones, mynos-3a9g.89) *)
            ~size:(fun () ->
                (match l.laid, l.styled with
                 | Some (w, _), _ | None, Some (w, _) -> size := (w, if l.lh <> 0 then l.lh else snd !size)
                 | None, None -> if l.lh <> 0 then size := (fst !size, l.lh));
                !size)
            ~before:(fun () ->
                let sh = current_sheets ~wait_for:(fun u -> Hashtbl.mem parser_sheets u) ~get css doc in
                (* (other sheets: restyled, the changes alone if they
                   are rules a script inserted or deleted: restyle_at,
                   Style.sheet_targets) *)
                if not (List.length sh = List.length l.sheets && List.for_all2 ( == ) sh l.sheets) then
                  (l.laid <- None; l.restyle <- true);
                let ins = Atomic.get Treebuilder.document_insertions in
                if ins <> !ins_seen then (ins_seen := ins; l.laid <- None; l.restyle <- true)))
    | _ -> () in
  let show () =
    if not !shown then begin
      if parser <> None then l.sheets <- current_sheets ~wait:true ~get css doc;
      shown := true;
      ins_shown := Atomic.get Treebuilder.document_insertions;
      match early with
      | Some f -> f l; trace "page %s: shown (its head's scripts run), at %.0f ms" url (ms t0 (now ())); share ()
      | None -> ()
    end in
  (* once shown, the window reads the tree too: a script runs holding it *)
  let around g = if !shown && early <> None then Scripts.with_page tab g else g () in
  (* the page's scripts (Scripts: jsd) *)
  let fetch_script u =
    match get u with
    | r when Loader.ok r -> Some (snd (Encoding.to_utf8 ?transport:(Encoding.charset_of_content_type r.content_type) r.body))
    | r -> trace "script %s: %s" u r.status; None in
  (* a parser's async script's source: fetched ahead (started now if the
     scanner had not), its fetch taken from the table here, on the load's
     thread; whether it is in yet, then its text (by the session's thread) *)
  let async_source u =
    start ~dest:Loader.Script u;
    match Hashtbl.find_opt ahead u with
    | Some a ->
      Hashtbl.remove ahead u;
      ((fun () -> Loader.ready a), (fun () ->
           match Loader.await a with
           | r when Loader.ok r -> Some (snd (Encoding.to_utf8 ?transport:(Encoding.charset_of_content_type r.content_type) r.body))
           | r -> trace "script %s: %s" u r.status; None))
    | None -> ((fun () -> true), (fun () -> fetch_script u)) in
  (* its frames' about:blank realms, from its first script on *)
  let on_session ss =
    l.js <- Some ss;
    (* (fresh: its own layout, while loading, made again when an element
       scrolled) *)
    hook_session l ss;
    share () in
  (* the parse, once the page is shown: laid out again as it grows (at
     most every half second) *)
  let t_parsed = ref 0. in
  let parsed () =
    if !shown && early <> None && now () -. !t_parsed > 0.5 then begin
      t_parsed := now ();
      (* (its styles shared with the scripts: the parser's insertions are
         among the changes, restyled alone) *)
      around (fun () ->
          l.laid <- None;
          if l.sharing then l.restyle <- true else l.styled <- None;
          l.title <- title_of ())
    end in
  let scroll_of id = Option.value (Hashtbl.find_opt l.el_scroll id) ~default:(0, 0) in
  (* [committed]: the navigation commits (its answer is a document, parsed
     so far), before the page's scripts *)
  Option.iter (fun f -> f ()) committed;
  (* the document's URL: the response's, with the request's fragment
     (Fetch: a response's URL has none; the HTML Standard's navigation
     keeps the one asked for): an iframe's location.hash, CryptPad's *)
  let doc_url = match Url.strip_fragment response.url, Url.strip_fragment (Url.of_typed url) with
    | (_, None), (_, Some f) when html = None -> response.url ^ "#" ^ f
    | _ -> response.url in
  (* (its viewport: a frame's own, its iframe's box in its parent's
     layout; its media queries, innerWidth, from the start) *)
  let view = match frame with
    | Some f -> (match frame_view f with Some v -> v | None -> (f.fw, f.fh))
    | None -> (!fetch_width, !fetch_height) in
  let scripts = Scripts.run ~progress ?framed ~tab ?parent ?agent ~sandbox ?parser ~parsed ~around ~shown:show ~on_session ~scroll_of
      ~anchor_scrolled:(fun (n : Dom.node) x y ->
          Hashtbl.replace l.el_scroll n.id (x, y); Hashtbl.replace l.scrolled n.id (); l.scroll_gen <- l.scroll_gen + 1)
      ~log:(fun m -> trace "%s" m) ~url:doc_url ~base ~width:(fst view) ~height:(snd view)
      ~fetch:fetch_script ~async_source ~cookies_get:Loader.script_cookies ~cookies_set:Loader.script_set_cookie
      (* (the parser's own sheets, the preload scanner's, waited for: the
         HTML Standard's script-blocking style sheets, a script seeing the
         styles of the sheets before it; those scripts add, not) *)
      ~sheets:(fun () -> current_sheets ~wait_for:(fun u -> Hashtbl.mem parser_sheets u) ~get css doc) doc in
  show ();   (* no scripts: shown now *)
  let t5 = now () in
  (* the sheets the rest of the document has (fetched ahead; not waited
     for with the tree held) *)
  let rest_sheets = if parser <> None then Some (current_sheets ~wait:true ~get css doc) else None in
  (* what the scripts made: style and layout again; their session for the
     window (closed at once if the page is gone meanwhile) *)
  around (fun () ->
      l.console <- (match scripts with Some (r, _) -> r.Scripts.console | None -> "");
      l.session <- Option.map snd scripts;

      l.title <- title_of ();
      (* (its layout shared with the scripts, and no node parsed since it
         last looked: the window's styles are the document's but for the
         scripts' changes since, which the restyle takes alone; other
         sheets, its own check sees) *)
      let current = !shared in
      Treebuilder.unwatch doc;
      l.sharing <- false;
      if not current then Option.iter (fun sh -> l.sheets <- sh) rest_sheets;
      l.times <- l.times @ [ "scripts", ms t4 t5 ];
      if scripts <> None then begin
        l.laid <- None;
        if current then l.restyle <- true else l.styled <- None
      end;
      l.scripts_done <- true;
      if l.closed then Option.iter Scripts.close l.session);
  (* memory (ARIADNE_DEBUG): its own heap, the system's free pages, the
     pages jsd and Ariadne have faulted in since they started (a running
     total: pages given back are still counted) *)
  if debug then begin
    let free = try (Mynos.stats ()).Mynos.free_pages * 4 / 1024 with _ -> -1 in
    let taken name = try
        match List.find_map (fun (n, _, o) -> if n = name then Some o else None) (Mynos.registered ()) with
        | Some pid -> fst (Mynos.faults pid) * 4 / 1024
        | None -> -1
      with _ -> -1 in
    let mine = try fst (Mynos.faults (Unix.getpid ())) * 4 / 1024 with _ -> -1 in
    trace "page %s: heap %d MB, free %d MB; faulted in since started (a running total, not held): jsd %d MB, ariadne %d MB" url
      ((Gc.quick_stat ()).Gc.heap_words * (Sys.word_size / 8) / 1_048_576) free (taken "js") mine
  end;
  trace "page %s: load %.0f, decode %.0f, parse %.0f, css %.0f ms (%d sheets), scripts %.0f ms" url
    (ms t0 t1) (ms t1 t2) (ms t2 t3) (ms t3 t4) (List.length sheets) (ms t4 t5);
  l

(* a picture's URL: a data: URL as it is (an inline svg's), else resolved;
   an img's key (Layout.pic_key: its CORS mode before its URL), its URL
   resolved after it *)
let resolve_pic l src =
  let resolve u = if String.starts_with ~prefix:"data:" u then u else Url.resolve l.base u in
  match Layout.pic_request src with
  | None, u -> resolve u
  | Some _, u -> String.sub src 0 2 ^ resolve u


(* a page's origin, serialized: its URL's ("https://host[:port]") for
   http(s); a srcdoc's or about:blank's, its parent's (its base); else
   opaque, "null" (the HTML Standard's) *)
let origin_of l =
  if List.mem "origin" l.sandbox then "null" else
  let u = if l.response.url = "about:srcdoc" || l.response.url = "about:blank" then l.base else l.response.url in
  match Url.scheme_of u with
  | Some ("http" | "https") -> fst (Url.split u)
  | _ -> "null"


(* a picture's own size, if it has arrived *)
let pic_size l src =
  let u = resolve_pic l src in
  Mutex.protect pics_lock (fun () -> match Hashtbl.find_opt l.pics u with
      | Some (Some p) -> Some (p.nw, p.nh) | _ -> None)

(* its natural dimensions, if it has arrived *)
let pic_natural l src =
  let u = resolve_pic l src in
  Mutex.protect pics_lock (fun () -> match Hashtbl.find_opt l.pics u with
      | Some (Some p) -> Some p.nat | _ -> None)

(* attributes no layout reads (once no style changed with them) *)
let layout_free name =
  let pre p = String.length name > String.length p && String.sub name 0 (String.length p) = p in
  pre "data-" || pre "aria-" || List.mem name [ "title"; "class"; "id"; "role"; "tabindex"; "href"; "target"; "rel" ]

(* another view height: styled and laid out again (vh's lengths) *)
let view_height l height =
  if l.lh <> height then begin
    if debug && l.lh <> 0 then trace "view height %d -> %d: styled and laid out anew" l.lh height;
    if l.lh <> 0 then (l.laid <- None; l.styled <- None);
    l.lh <- height
  end

(* the page's styles as its document is now (its scripts' changes: their
   parts restyled, the rest kept), without a layout: what a script's
   offsetParent or getComputedStyle needs; what changed kept for the
   next layout *)
(* the last layout's index to ask where [n] is in the page scrolled to
   (sx, sy): a fixed or a sticky box, and what is in it, go with the scroll
   (Layout.scrolled: laid out, a fixed one is where the page not scrolled
   shows it; a dialog over a page far down seemed screens away). The
   others are where they were laid out: their index kept as the page
   scrolls *)
let in_view_index l ~sx ~sy (n : Dom.node) =
  match l.last with
  | None -> None
  | Some p ->
    let pinned () = match l.styled with
      | None -> true
      | Some (_, styles) ->
        let rec up (x : Dom.node) =
          (match Style.get styles x with Some { Style.position = Fixed | Sticky; _ } -> true | _ -> false)
          || (match Nodes.flat_parent x with Some y -> up y | None -> false) in
        up n in
    let q = if sx = 0 && sy = 0 then p else if pinned () then Layout.scrolled p ~sx ~sy else p in
    let kept = if q == p then l.lazy_index else l.view_index in
    (match kept with
     | Some (r, idx) when r == q -> Some idx
     | _ ->
       let idx = Layout.index q in
       if q == p then l.lazy_index <- Some (q, idx) else l.view_index <- Some (q, idx);
       Some idx)

(* ---- how often the pages' changes are shown: by what showing one costs
   (its layout, the window's frame: seconds). In the second after the
   user's last act, as often as it can be, 60 times a second at most; else
   30 at most, a third of the time at most (a page that keeps changing, a
   video's progress, an ad, leaves the processor to the rest: a Pi's) ---- *)
let layout_cost = ref 0. and show_cost = ref 0.01 and last_input = ref neg_infinity
let show_pace () =
  if now () -. !last_input < 1. then Float.max 0.016 (Float.min 1. !show_cost)
  else Float.max 0.033 (Float.min 1. (3. *. !show_cost))
(* a change shown, at this cost: the next one paced by it alone (three
   times it, a third of the time, as above). It was an average, at once if
   more, a fifth of the way down if less: one costly showing, a page's
   first layout (1.5 s), kept the pace at a second for the next eight, by
   count: eight seconds of animation frames one a second (a script's
   scrolling, its animations) *)
let shown_at cost = show_cost := cost

(* CSS animations running on a page: their elements restyled (and the
   page laid out again) at that pace; whether some run in view *)
let anim_tick l ~left ~top ~view_h =
  match Style.running_animations l.doc with
  | [] -> l.anim_shown <- false
  | ns when now () -. l.anim_last >= show_pace () -. 0.002 ->
    l.anim_last <- now ();
    (* (those within a screen of the view, as browsers do: the others when
       it comes near; one not laid out yet, too) *)
    let shown (n : Dom.node) = match Option.bind (in_view_index l ~sx:left ~sy:top n) (fun i -> Layout.element_box i n) with
      | Some r -> r.ry + r.rh >= top - view_h && r.ry <= top + 2 * view_h
      | None -> true in
    let ns = List.filter shown ns in
    List.iter (fun (n : Dom.node) -> Hashtbl.replace l.anim_dirt n.id n) ns;
    l.anim_shown <- ns <> [];
    if ns <> [] then (l.restyle <- true; l.laid <- None)
  | _ -> ()

(* the element under the pointer, [n] (Selectors 4, :hover: it and its
   ancestors in the flat tree), in a page's document: if another, those
   whose :hover changed restyled as the sheets' rules with :hover say,
   each as an attribute changed (Selector.features: the element itself,
   the subtree's elements such a rule's subject may be, later siblings;
   only for rules whose :hover's compound the element may match). The
   topmost of each changed chain was restyled with its whole subtree: on
   a Pi 400, Gmail's pointer moved onto a button cost 0.26-0.32 s of
   restyle, a click pressed meanwhile waiting for it. A :has() with :hover
   in it (Gmail's .a:has(.b:hover) .c, 16 kinds): the elements it may be
   on, those of its compound's key among the changed elements' ancestors
   (their earlier siblings too for + and ~), matched before the change and
   after; those that match otherwise told as ":has-hover" (their subject's
   elements restyled as the rule says). Gmail had each move restyle
   2400-3600 elements for them, 0.3-0.5 s *)
let set_hover (l : loaded) (n : Dom.node option) =
  let old = Nodes.hovered_in l.doc in
  let same = match old, n with Some a, Some b -> a == b | None, None -> true | _ -> false in
  if not same then begin
    let ch = Style.hover_changes l.sheets ~old ~now:n (fun () -> Nodes.set_hovered l.doc n) in
    List.iter (fun ((x : Dom.node), name) -> Hashtbl.replace l.hover_dirt (x.id, name) x) ch;
    if ch <> [] then (l.restyle <- true; l.laid <- None)
  end

let style_check = Sys.getenv_opt "ARIADNE_STYLE_CHECK" <> None
(* (and the matched-properties cache's styles each computed again) *)
let () = Style.mpc_check := style_check

(* the screen's size, displayd's (Display.Info), once known *)
let screen_size : (int * int) option ref = ref None

let restyle_at l ~width ~height =
  view_height l height;
  let changed = ref None and unchanged = ref false in
  let l_patch_ok = ref true and l_patch_styles = Hashtbl.create 4 in
  match l.styled with
  | Some (w, s) when w = width && not l.restyle -> s
  | before ->
        let styles = begin
        (* the sheets as the document is now: scripts may have added some *)
        let ts0 = now () in
        let sheets = current_sheets l.css l.doc in
        let ts1 = now () in
        if debug then trace "cascade: the sheets in %.0f ms" ((now () -. ts0) *. 1000.);
        let same = List.length sheets = List.length l.sheets && List.for_all2 ( == ) sheets l.sheets in
        let dirt, reshaped = match l.session, l.js with
          | Some s, _ -> let d = Dom_api.take_dirt s.Scripts.dom in (d, Dom_api.take_reshaped s.Scripts.dom)
          | None, Some s when l.sharing -> let d = Dom_api.take_dirt s.Scripts.dom in (d, Dom_api.take_reshaped s.Scripts.dom)
          | None, _ -> (None, Hashtbl.create 1) in
        (* (of its roots, those for their own declarations alone) *)
        let own = match l.session, l.js with
          | Some s, _ -> Some (Dom_api.taken_own s.Scripts.dom)
          | None, Some s when l.sharing -> Some (Dom_api.taken_own s.Scripts.dom)
          | None, _ -> None in
        (* (the children of an element whose children changed, rechecked
           with it: only those a rule placed by their siblings may name, and
           those new since;
           Style.sibling_keys. All when there are shadow trees: their
           sheets are not among these) *)
        (match dirt with
         | Some (_, checks, _) when Hashtbl.length checks > 0 && Hashtbl.length reshaped > 0
                                    && Hashtbl.length Nodes.shadows = 0 ->
           (match Style.sibling_keys sheets with
            | None -> ()
            | Some keys ->
              let named_by = Style.named_by keys in
              Hashtbl.filter_map_inplace (fun id (n : Dom.node) ->
                  let sibling = match n.parent with Some p -> Hashtbl.mem reshaped p.id | None -> false in
                  (* (one new since: its style to make, whatever names it;
                     innerHTML's new children are rechecked, no more) *)
                  let fresh = match before with Some (_, ps) -> Style.get ps n = None | None -> true in
                  if not sibling || fresh || Hashtbl.mem reshaped id || named_by n then Some n else None) checks)
         | _ -> ());
        (* (the elements whose animations run: restyled, as the scripts'
           changes are; a page without scripts, they alone) *)
        (* (those only animated: Style.compute's ~animated) *)
        let animated = Hashtbl.create 8 in
        let dirt =
          if Hashtbl.length l.anim_dirt = 0 then dirt
          else begin
            (match dirt with
             | Some (roots, _, _) -> Hashtbl.iter (fun id n -> if not (Hashtbl.mem roots id) then Hashtbl.replace animated id n) l.anim_dirt
             | None -> Hashtbl.iter (fun id n -> Hashtbl.replace animated id n) l.anim_dirt);
            let add roots = Hashtbl.iter (fun id n -> Hashtbl.replace roots id n) l.anim_dirt in
            let d = match dirt with
              | Some (roots, checks, changes) -> add roots; Some (roots, checks, changes)
              | None when l.session = None && not l.sharing ->
                let roots = Hashtbl.create 8 in add roots; Some (roots, Hashtbl.create 1, Hashtbl.create 1)
              | None -> None in
            Hashtbl.reset l.anim_dirt; d
          end in
        (* (the elements whose :hover changed, whose :has() with :hover
           matches otherwise: as attributes ":hover", ":has-hover" changed,
           Style.compute's invalidation sets) *)
        let dirt =
          if Hashtbl.length l.hover_dirt = 0 then dirt
          else begin
            let add changes = Hashtbl.iter (fun (id, name) n ->
                let prev = match Hashtbl.find_opt changes id with Some (_, l) -> l | None -> [] in
                if not (List.mem_assoc name prev) then Hashtbl.replace changes id (n, (name, Some "") :: prev))
                l.hover_dirt in
            let d = match dirt with
              | Some (roots, checks, changes) -> add changes; Some (roots, checks, changes)
              | None when l.session = None && not l.sharing ->
                let changes = Hashtbl.create 8 in add changes; Some (Hashtbl.create 1, Hashtbl.create 1, changes)
              | None -> None in
            Hashtbl.reset l.hover_dirt; d
          end in
        (* (the scripts' changes, even when the styles were dropped for
           another reason, a sheet arrived) *)
        (* (the parser's insertions: the layout sees them, each node's
           shape kept from the last) *)
        (match dirt with
         | Some (roots, _checks, changes) ->
           (* (the rechecked elements whose children did not change: their
              style compared by the layout, not changed for it) *)
           let c = Hashtbl.create 64 in
           List.iter (fun t -> Hashtbl.iter (fun id _ -> Hashtbl.replace c id ()) t) [ roots; reshaped ];
           Hashtbl.iter (fun id _ -> Hashtbl.replace c id ()) changes;
           changed := Some c
         | _ -> ());
        let only_free = match dirt with
          | Some (roots, checks, changes) ->
            Hashtbl.length roots = 0 && Hashtbl.length checks = 0
            && Hashtbl.fold (fun _ (_, l) ok -> ok && List.for_all (fun (n, _) -> layout_free n) l) changes true
          | None -> false in
        (* a script's changes to the sheets (insertRule...): the elements
           their rules' subjects may be rechecked, not all restyled *)
        let targets = match before with
          | Some (w, ps) when not same && w = width && l.restyle && dirt <> None -> Style.sheet_targets ~styles:ps l.sheets sheets
          | _ -> None in
        if debug && not same && before <> None then
          trace "cascade: sheets changed: %s" (match targets with
              | Some t -> Printf.sprintf "%d keys rechecked" (Hashtbl.length t)
              | None -> "all of it (" ^ !Style.targets_why ^ ")");
        (* the scripts' changes alone: their parts restyled, the rest kept *)
        let prev = match before, dirt with
          | Some (w, ps), Some (roots, checks, changes) when w = width && (same || targets <> None) && l.restyle ->
            Some (ps, roots, checks, changes)
          | _ -> None in
        if debug && prev = None && before <> None then
          trace "cascade: all of it (%s)" (String.concat ", " (List.filter_map (fun (c, w) -> if c then Some w else None)
            [ (match before with Some (w, _) -> w <> width | None -> true), "another width"; not same && targets = None, "other sheets";
              dirt = None, "a change of all (" ^ !Dom_api.all_by ^ ")"; not l.restyle, "not the scripts'" ]));
        if debug && prev <> None then trace "cascade: %d elements' subtrees" (match dirt with Some (r, _, _) -> Hashtbl.length r | None -> 0);
        l.restyle <- false;
        l.sheets <- sheets;
        let tc0 = now () in
        (* (the tree's changes all among the scripts': theirs, and the
           parser's while they share its layout, Treebuilder.watch) *)
        let tracked = l.session <> None || l.sharing in
        (* (ARIADNE_STYLE_CHECK: both cascades at one instant, the
           animations' clock held: their values are of the moment, a
           later one's not comparable; restored after the check) *)
        let held = if style_check && prev <> None then begin
            let saved = !Style.clock and t = !Style.clock () in
            Style.clock := (fun () -> t); Some saved
          end else None in
        let s = Style.compute ?prev ~animated ?own ?targets ~tracked ~width ~height l.sheets l.doc in l.styled <- Some (width, s);
        let tc1 = now () in
        (* ARIADNE_STYLE_CHECK: a restyle of the changes alone checked
           against one of all (the elements whose styles differ, named) *)
        if style_check && prev <> None then begin
          let counts = !Style.last_counts in
          let restore = Style.snapshot_anim () in
          let all = Style.compute ~width ~height l.sheets l.doc in
          restore ();
          Style.last_counts := counts;
          let bad = ref [] and n = ref 0 and animated = ref 0 in
          (* (an element animated or in transition: its value is of the
             moment, this second cascade's a later one: not compared) *)
          let running = Hashtbl.create 8 in
          List.iter (fun (x : Dom.node) -> Hashtbl.replace running x.id ()) (Style.running_animations l.doc);
          Dom.iter (fun d -> match Style.get s d, Style.get all d with
              | a, b when (try a = b with Invalid_argument _ -> true) -> ()
              (* (or under one: what it inherits is of the moment too) *)
              | _ when Hashtbl.mem running d.id
                       || (let rec up (x : Dom.node) = match x.parent with
                           | Some p -> Hashtbl.mem running p.id || up p | None -> false in up d) -> incr animated
              | a, b ->
                incr n;
                if List.length !bad < 5 then begin
                  (* (the fields that differ, by their place in Style.t) *)
                  let fields = match a, b with
                    | Some a, Some b ->
                      let ra = Obj.repr a and rb = Obj.repr b in
                      List.filter_map (fun i -> if (try Obj.field ra i = Obj.field rb i with Invalid_argument _ -> true) then None
                                        else Some (string_of_int i)) (List.init (Obj.size ra) Fun.id)
                      |> String.concat " "
                    | None, _ -> "none incrementally" | _, None -> "none in all" in
                  let rec path (x : Dom.node) k = match x.parent with
                    | Some p when k > 0 -> path p (k - 1) ^ " > " ^ Layout.prof_key x
                    | _ -> Layout.prof_key x in
                  let ext = match a, b with
                    | Some a, Some b ->
                      let ins (st : Style.t) = String.concat " " (Array.to_list (Array.map (function
                          | Style.Auto -> "auto" | Style.Len (p, c) -> Printf.sprintf "%g+%g%%" p c) st.inset)) in
                      let names (st : Style.t) = String.concat "," (List.map fst st.extra) in
                      let anc_running = let rec up (x : Dom.node) = match x.parent with
                          | Some p -> Hashtbl.mem running p.id || up p | None -> false in up d in
                      Printf.sprintf "; inset %s vs %s; extra %s vs %s; bg %s vs %s; color %06x/%d vs %06x/%d; t_props %s; running %b, an ancestor %b; class %s"
                        (ins a) (ins b) (names a) (names b) (Argb.to_hex a.background) (Argb.to_hex b.background)
                        a.color a.color_a b.color b.color_a (String.concat "," a.t_props) (Hashtbl.mem running d.id) anc_running
                        (Option.value (Dom.attr d "class") ~default:"")
                      ^ (let seen = Option.value (Hashtbl.find_opt Style.trans_seen d.id) ~default:[]
                         and run = Option.value (Hashtbl.find_opt Style.trans_running d.id) ~default:[] in
                         Printf.sprintf "; now %.3f; seen bg %s; running %s"
                           (!Style.clock ())
                           (match List.assoc_opt "background-color" seen with Some v -> Css.to_string v | None -> "-")
                           (String.concat " | " (List.map (fun (p, f, t, st, du, _) ->
                                Printf.sprintf "%s %s->%s @%.3f %.2fs" p (Css.to_string f) (Css.to_string t) st du) run)))
                    | _ -> "" in
                  bad := Printf.sprintf "%s#%s [%s%s]" (path d 4) (Option.value (Dom.attr d "id") ~default:"") fields ext :: !bad
                end) l.doc;
          trace "style check: the matched-properties cache's styles: %d checked, %d differ" (Atomic.exchange Style.mpc_checked 0) (Atomic.exchange Style.mpc_differ 0);
          trace "style check: %s%s" (if !n = 0 then "the same" else Printf.sprintf "%d elements differ (%s)" !n (String.concat ", " (List.rev !bad)))
            (if !animated > 0 then Printf.sprintf " (%d animated, not compared)" !animated else "")
        end;
        Option.iter (fun saved -> Style.clock := saved) held;
        (* (ARIADNE_TRACE_CLASS=SUBSTRING: the elements of such a class at
           each restyle, their background before and after, whether the
           changes named them; a debugging aid) *)
        (match trace_class with
         | Some k ->
           Dom.iter (fun d ->
               match Dom.attr d "class" with
               | Some c when contains c k ->
                 let bg st = match Option.bind st (fun st -> Style.get st d) with
                   | Some (x : Style.t) -> Argb.to_hex x.background | None -> "-" in
                   let named = match dirt with
                     | Some (r, ch, chg) ->
                       String.concat "" [ (if Hashtbl.mem r d.id then "root " else ""); (if Hashtbl.mem ch d.id then "check " else "");
                                          (if Hashtbl.mem chg d.id then "attrs " else "") ]
                     | None -> "all" in
                   trace "trace class %s#%d: bg %s -> %s (%s) animated %b running %b clock %.3f" k d.id
                     (bg (Option.map snd before)) (bg (Some s)) named (Hashtbl.mem animated d.id)
                     (Hashtbl.mem Style.trans_running d.id) (!Style.clock ())
               | _ -> ()) l.doc
         | None -> ());
        if prev <> None && only_free && snd !Style.last_counts = 0 then unchanged := true;
        (* an animation's step alone, on layers' elements, their opacity
           and transform changed and nothing else: their styles, for the
           last layout patched (Layout.patch_layers), none laid out *)
        let paint_only = match prev, dirt, before with
          | Some _, Some (roots, checks, changes), Some (_, ps)
            when Hashtbl.length checks = 0 && Hashtbl.length changes = 0 && Hashtbl.length roots > 0
                 && Hashtbl.fold (fun id _ ok -> ok && Hashtbl.mem animated id) roots true ->
            let found = ref [] in
            let same (a : Style.t) b = a == b || (try a = b with Invalid_argument _ -> false) in
            let box id a b = match a, b with
              | None, None -> true
              (* (a box of animations of opacity and transform alone: what a
                 step changes, its style the same record or its new one
                 the same but for them) *)
              | Some (a : Style.t), Some (b : Style.t)
                when b.anim_layer && (a == b || (a.anim_layer && a.will_layer = b.will_layer && Style.paint_only_same a b)) ->
                found := (id, b) :: !found; true
              | Some (a : Style.t), Some (b : Style.t) when same a b -> true
              | a, b ->
                if debug then
                  trace "paint-only: box %d not (%s)" id (match a, b with
                      | Some (a : Style.t), Some (b : Style.t) ->
                        Printf.sprintf "layer %b/%b will %b/%b, the rest the same %b" a.anim_layer b.anim_layer a.will_layer b.will_layer (Style.paint_only_same a b)
                      | None, _ -> "none before" | _, None -> "none now");
                false in
            let ok = Hashtbl.fold (fun _ (n : Dom.node) ok ->
                ok && box n.id (Style.get ps n) (Style.get s n)
                && List.for_all (fun w -> box (Dom.generated_id n w) (Option.map fst (Style.pseudo ps n w)) (Option.map fst (Style.pseudo s n w))) [ "before"; "after" ]
                && (let rest = ref true in
                    Dom.iter (fun (d : Dom.node) ->
                        if !rest && d != n then
                          match Style.get ps d, Style.get s d with
                          | None, None -> ()
                          | Some a, Some b when same a b -> ()
                          | _ -> if debug then trace "paint-only: a descendant %d changed" d.id; rest := false) n;
                    !rest)) roots true in
            if ok then Some !found else None
          | _ ->
            if debug && Hashtbl.length animated > 0 then
              trace "paint-only: not an animation's step alone (%s)" (match prev, dirt, before with
                  | None, _, _ -> "a whole cascade"
                  | _, Some (roots, checks, changes), _ ->
                    Printf.sprintf "%d roots, %d animated, %d checks, %d changes" (Hashtbl.length roots) (Hashtbl.length animated)
                      (Hashtbl.length checks) (Hashtbl.length changes)
                  | _ -> "no dirt");
            None in
        (match paint_only with
         | Some l -> List.iter (fun (id, st) -> Hashtbl.replace l_patch_styles id st) l
         | None -> l_patch_ok := false);
        if debug then trace "cascade: computed in %.0f ms (%d kept, %d computed; %s)" ((now () -. tc0) *. 1000.)
            (fst !Style.last_counts) (snd !Style.last_counts) !Style.last_skip;
        (* (a large one: its roots, their subtrees' sizes, the rest's) *)
        if debug && snd !Style.last_counts > 300 then
          (match dirt with
           | Some (roots, checks, changes) ->
             let size (n : Dom.node) = let c = ref 0 in Dom.iter (fun _ -> incr c) n; !c in
             let name (n : Dom.node) = Dom.name n ^ "." ^ (match Dom.attr n "class" with Some c -> String.sub c 0 (min 30 (String.length c)) | None -> "") in
             trace "cascade: large: roots %s; %d checks, %d attribute changes (%s); animated %d; has %b; rechecked changed: %s"
               (String.concat ", " (Hashtbl.fold (fun _ n acc -> Printf.sprintf "%s [%d]" (name n) (size n) :: acc) roots []))
               (Hashtbl.length checks) (Hashtbl.length changes)
               (String.concat ", " (Hashtbl.fold (fun _ ((n : Dom.node), l) acc ->
                    Printf.sprintf "%s %s" (name n) (String.concat "," (List.map fst l)) :: acc) changes []))
               (Hashtbl.length animated) (Style.sheets_use_has (List.rev l.sheets)) (String.concat "; " !Style.last_recheck_diffs)
           | None -> ());
        if debug && !Style.profiling then trace "cascade profile: %s" !Style.last_profile;
        (* (a restyle of 3 ms or more: where its time went) *)
        if debug && now () -. ts0 >= 0.003 then
          trace "restyle phases: sheets %.1f, before %.1f, compute %.1f (%s), after %.1f ms"
            ((ts1 -. ts0) *. 1000.) ((tc0 -. ts1) *. 1000.) ((tc1 -. tc0) *. 1000.)
            (String.concat ", " (List.rev_map (fun (n, t) -> Printf.sprintf "%s %.1f" n t) !Style.phases))
            ((now () -. tc1) *. 1000.);
        s end in
        (* kept for the next layout *)
        if not l.restyled_since then begin
          l.patch_ok <- !l_patch_ok; Hashtbl.reset l.patch_styles;
          Hashtbl.iter (Hashtbl.replace l.patch_styles) l_patch_styles;
          l.restyled_since <- true; l.changed_since <- !changed; l.unchanged_since <- !unchanged
        end else begin
          l.patch_ok <- l.patch_ok && !l_patch_ok;
          Hashtbl.iter (Hashtbl.replace l.patch_styles) l_patch_styles;
          l.unchanged_since <- l.unchanged_since && !unchanged;
          l.changed_since <- (match l.changed_since, !changed with
              | Some a, Some b -> Hashtbl.iter (fun k () -> Hashtbl.replace a k ()) b; Some a
              | _ -> None)
        end;
        styles

(* its scripts' tree's version (-1: none): what a layout is of *)
let tree_version l = match l.session, l.js with Some s, _ | None, Some s -> s.Scripts.dom.version | None, None -> -1

(* a page's title as its scripts leave it (the HTML Standard's
   document.title: its first title element's text, white space stripped and
   collapsed), read again when its tree changed: from the title element
   found last while it is still in the document; else looked for, at most
   once a second (a page with none: no walk of its tree at each change) *)
let refresh_title l =
  let v = tree_version l in
  if v <> l.title_version then begin
    l.title_version <- v;
    let rec inside (n : Dom.node) = n == l.doc || (match n.parent with Some p -> inside p | None -> false) in
    let el = match l.title_el with
      | Some t when inside t -> Some t
      | _ when Unix.gettimeofday () -. l.title_search >= 1. ->
        l.title_search <- Unix.gettimeofday ();
        let t = Dom.find (fun n -> Dom.is_html n "title") l.doc in
        l.title_el <- t; t
      | _ -> None in
    match el with
    | Some t -> l.title <- String.trim (Text.collapse (Dom.text_content t))
    | None -> ()
  end

(* ---- CSS Scroll Snap: a scroll container's port and snap areas (Snap's),
   from a layout ---- *)

let snap_words st name = match List.assoc_opt name (st : Style.t).extra with
  | Some v -> List.filter_map (function Css.Tok (Css.Ident s) -> Some (String.lowercase_ascii s) | _ -> None) v
  | None -> []

(* scroll-snap-type: its strictness across and down (horizontal writing) *)
let snap_type st = match snap_words st "scroll-snap-type" with
  | [] | "none" :: _ -> (None, None)
  | axis :: rest ->
    let s = Some (if List.mem "mandatory" rest then Snap.Mandatory else Snap.Proximity) in
    (match axis with
     | "x" | "inline" -> (s, None) | "y" | "block" -> (None, s) | _ -> (s, s))

(* scroll-padding's or scroll-margin's four sides (top, right, bottom,
   left), in pixels, percentages of the scrollport: each side's last
   declaration, a longhand's or a shorthand's ([extra]: the last first) *)
let snap_sides (st : Style.t) prop ~w ~h =
  let sides = Array.make 4 None in
  let px i = function
    | Css.Tok (Css.Dimension (v, u)) ->
      Some (match String.lowercase_ascii u with
          | "em" -> v *. st.font_size | "rem" -> v *. 16. | "vw" -> v *. float w /. 100. | "vh" -> v *. float h /. 100. | _ -> v)
    | Css.Tok (Css.Percentage v) -> Some (v *. float (if i = 0 || i = 2 then h else w) /. 100.)
    | Css.Tok (Css.Number _) | Css.Tok (Css.Ident _) -> Some 0.      (* 0; auto *)
    | _ -> None in
  let set i v = if sides.(i) = None then sides.(i) <- px i v in
  let n = String.length prop in
  List.iter (fun (name, v) ->
      if String.starts_with ~prefix:prop name then
        match String.sub name n (String.length name - n), List.filter (fun c -> c <> Css.Tok Css.Whitespace) v with
        | "", [ a ] -> List.iter (fun i -> set i a) [ 0; 1; 2; 3 ]
        | "", [ a; b ] -> set 0 a; set 2 a; set 1 b; set 3 b
        | "", [ a; b; c ] -> set 0 a; set 1 b; set 3 b; set 2 c
        | "", [ a; b; c; d ] -> set 0 a; set 1 b; set 2 c; set 3 d
        | ("-top" | "-block-start"), [ a ] -> set 0 a
        | ("-right" | "-inline-end"), [ a ] -> set 1 a
        | ("-bottom" | "-block-end"), [ a ] -> set 2 a
        | ("-left" | "-inline-start"), [ a ] -> set 3 a
        | "-block", [ a ] -> set 0 a; set 2 a
        | "-block", [ a; b ] -> set 0 a; set 2 b
        | "-inline", [ a ] -> set 3 a; set 1 a
        | "-inline", [ a; b ] -> set 3 a; set 1 b
        | _ -> ()) st.extra;
  Array.map (fun v -> int_of_float (Float.round (Option.value v ~default:0.))) sides

(* where a scroll container ends, its offsets meant to be [x], [y]
   ([across], [down] the intents), and the elements it is snapped to; None:
   it does not snap *)
let snap_at l (page : Layout.page) (sc : Layout.scroller) ~how =
  match l.styled with
  | None -> None
  | Some (_, styles) ->
    match Option.map (fun st -> (st, snap_type st)) (Style.get styles sc.snode) with
    | None | Some (_, (None, None)) -> None
    | Some (st, (sx, sy)) ->
      let idx = match l.lazy_index with
        | Some (q, idx) when q == page -> idx
        | _ -> let idx = Layout.index page in l.lazy_index <- Some (page, idx); idx in
      let pad = snap_sides st "scroll-padding" ~w:sc.spw ~h:sc.sph in
      (* its snap areas: the boxes in it, not in another scroll container's *)
      let boxes = ref [] in
      Nodes.flat_walk sc.snode ~leave:ignore ~enter:(fun x ->
          x == sc.snode
          || (match Style.get styles x with
              | None -> true
              | Some s when s.position = Style.Fixed -> false
              | Some s ->
                (match snap_words s "scroll-snap-align" with
                 | [] | [ "none" ] | [ "none"; "none" ] -> ()
                 | words ->
                   match Layout.element_box idx x with
                   | None -> ()
                   | Some r ->
                     let m = snap_sides s "scroll-margin" ~w:sc.spw ~h:sc.sph in
                     let left = r.rx - sc.spx + sc.sleft - m.(3) and top = r.ry - sc.spy + sc.stop - m.(0) in
                     let align = function "start" -> Some Snap.Start | "end" -> Some Snap.End | "center" -> Some Snap.Center | _ -> None in
                     let block = align (List.hd words) and inline = align (List.nth words (List.length words - 1)) in
                     boxes := (x.Dom.id, (left, left + r.rw + m.(3) + m.(1)), (top, top + r.rh + m.(0) + m.(2)), inline, block,
                               List.mem "always" (snap_words s "scroll-snap-stop")) :: !boxes);
                not (s.scroll_x || s.scroll_y)));
      let boxes = List.rev !boxes in
      let axis ~vertical strictness ~other =
        let size, p0, p1, ext = if vertical then (sc.sph, pad.(0), pad.(2), sc.sext_h) else (sc.spw, pad.(3), pad.(1), sc.sext_w) in
        let osize, q0, q1 = if vertical then (sc.spw, pad.(3), pad.(1)) else (sc.sph, pad.(0), pad.(2)) in
        let port = { Snap.size; p0; p1; furthest = max 0 (ext - size); v0 = other + q0; v1 = other + osize - q1 } in
        let areas = List.filter_map (fun (id, h, v, inline, block, stop) ->
            let (a0, a1), (c0, c1) = if vertical then (v, h) else (h, v) in
            Option.map (fun align -> { Snap.id; a0; a1; c0; c1; align; stop }) (if vertical then block else inline)) boxes in
        how ~vertical strictness port areas in
      let x, ex = match sx with Some s when sc.sxs -> axis ~vertical:false s ~other:sc.stop | _ -> (None, None) in
      let y, ey = match sy with
        | Some s when sc.sys -> axis ~vertical:true s ~other:(Option.value x ~default:sc.sleft) | _ -> (None, None) in
      Some ((x, y), (ex, ey))

let snap_result (o, a) = (Some o, Option.map (fun (a : Snap.area) -> a.id) a)

(* a layout just made: its scroll containers that snap, kept on what they
   were snapped to, or put on one (css-scroll-snap-1, 6.3), with its scroll
   events (YouTube's Shorts set themselves up at the first); true: one moved *)
let resnap l (page : Layout.page) =
  List.fold_left (fun moved (id, (sc : Layout.scroller)) ->
      if Hashtbl.mem l.snap_passing id then moved else
      let at = Option.value (Hashtbl.find_opt l.snapped id) ~default:(None, None) in
      match snap_at l page sc ~how:(fun ~vertical strictness port areas ->
          snap_result (Snap.resettle strictness port areas ~at:(if vertical then sc.stop else sc.sleft)
                         ~snapped:(if vertical then snd at else fst at))) with
      | None -> Hashtbl.remove l.snapped id; moved
      | Some ((x, y), on) ->
        Hashtbl.replace l.snapped id on;
        let x = Option.value x ~default:sc.sleft and y = Option.value y ~default:sc.stop in
        if (x, y) = (sc.sleft, sc.stop) then moved
        else begin
          Hashtbl.replace l.el_scroll id (x, y);
          Hashtbl.replace l.scrolled id ();
          l.scroll_gen <- l.scroll_gen + 1;
          Option.iter (fun s -> Scripts.post s (fun () -> Scripts.element_scrolled ~user:false s sc.snode))
            (match l.session with Some _ as s -> s | None -> l.js);
          true
        end) false page.scrollers

(* an inline svg's versions (one animated, a chart its script draws again:
   each a picture of its own, its text, its pixels): those the page shows
   now are kept, and while one is not decoded, the last of its element's
   that is, shown meanwhile; the others dropped, after each layout. (They
   were kept, up to [max_pics], as long as the page: gigabytes, where a
   chart's are megabytes; and no version after those was shown) *)
let decoded l u = match Hashtbl.find_opt l.pics u with Some (Some p) -> p.scaled <> [] | _ -> false
let svgs_kept l =
  Mutex.protect pics_lock (fun () ->
      if Hashtbl.length l.svg_pics > 0 then begin
        let c = l.lcache in
        if Hashtbl.length c.Layout.c_nodes > 0 then
          Hashtbl.filter_map_inplace (fun id k -> if Hashtbl.mem c.Layout.c_nodes id then Some k else None) c.c_svgs;
        let keep = Hashtbl.create 16 and was = Hashtbl.create 16 in
        let rec back u k =
          if k > 0 && not (decoded l u) then
            match Hashtbl.find_opt c.c_svg_was u with
            | Some v when not (Hashtbl.mem keep v) ->
              (* (the versions between, not decoded, skipped) *)
              let rec last v k = if decoded l v || k = 0 then Some v else Option.bind (Hashtbl.find_opt c.c_svg_was v) (fun v -> last v (k - 1)) in
              (match last v k with Some v when decoded l v -> Hashtbl.replace keep v (); Hashtbl.replace was u v | _ -> ())
            | Some v -> Hashtbl.replace was u v
            | None -> () in
        Hashtbl.iter (fun _ (k : Layout.svg_kept) -> Hashtbl.replace keep k.s_url ()) c.c_svgs;
        Hashtbl.iter (fun _ (k : Layout.svg_kept) -> back k.s_url 100) c.c_svgs;
        Hashtbl.reset c.c_svg_was; Hashtbl.iter (Hashtbl.replace c.c_svg_was) was;
        Hashtbl.filter_map_inplace (fun u () ->
            (* (one being fetched: once it is in) *)
            if Hashtbl.mem keep u || (Hashtbl.mem l.started u && not (Hashtbl.mem l.ended u)) then Some ()
            else begin
              if not (Hashtbl.mem l.ended u) then Loader.got l.progress;
              Hashtbl.remove l.pics u; Hashtbl.remove l.started u; Hashtbl.remove l.ended u; Hashtbl.remove l.hurried u;
              Hashtbl.remove l.reported u;
              None
            end) l.svg_pics
      end)

(* what the shown page's layouts cost (cascade and layout), lately: one
   costlier at once, a cheaper one by halves. A cheap one (under 4 ms) is
   made in the window's frame, shown in it; a costlier one behind it
   (relayout_behind), the window showing the last meanwhile: then a change
   took two frames, the last layout's and the new one's, 6 ms each on a Pi
   (a CSS animation's step: a 1 ms layout, 12 ms of frames) *)
let cost_page : loaded option ref = ref None and cost_est = ref 0.
let note_cost l d =
  match !cost_page with
  | Some p when p == l -> cost_est := Float.max d (0.5 *. !cost_est +. 0.5 *. d)
  | _ -> cost_page := Some l; cost_est := d
let layout_cheap l = match !cost_page with Some p when p == l -> !cost_est < 0.004 | _ -> false

(* scroll anchoring after a new layout (CSS Scroll Anchoring 1): the
   viewport's scroll position, a script's if it set one the window has not
   drawn yet, else the window's; the anchor's shift to the scripts at once
   (their scrollY, a scroll event), to the window as a change to add to its
   own (a turn of the wheel meanwhile not lost) *)
let anchor_after l p styles ~width ~height =
  (* (its scripts': while it loads, those sharing its layout) *)
  let session = match l.session, l.js with Some s, _ -> Some s | None, Some s when l.sharing -> Some s | _ -> None in
  let script = match session with Some s when s.Scripts.want_scroll <> None -> Some s | _ -> None in
  let sx, sy = match script, session with
    | Some s, _ -> s.Scripts.scroll
    | None, Some s -> (fst s.Scripts.scroll, l.view_y)
    | None, None -> (0, l.view_y) in
  let t0 = if debug then now () else 0. in
  let sy', moved = Layout.anchor_adjust ~doc:l.doc p styles ~sx ~sy ~vw:width ~vh:height in
  if debug && (sy > 0 || moved <> []) then trace "scroll anchoring: %.2f ms (%d hits, %d frags)" ((now () -. t0) *. 1000.)
      (Array.length p.Layout.hits) (Array.length p.Layout.frags);
  if sy' <> sy then begin
    if debug then trace "scroll anchoring: %d -> %d" sy sy';
    match script, session with
    | Some s, _ -> s.scroll <- (sx, sy'); s.want_scroll <- Some (sx, sy'); s.scroll_moved <- true
    | None, Some s -> s.scroll <- (sx, sy'); s.scroll_moved <- true; l.anchor_delta <- l.anchor_delta + sy' - sy; l.view_y <- sy'
    | None, None -> l.anchor_delta <- l.anchor_delta + sy' - sy; l.view_y <- sy'
  end;
  (* (scroll containers: their offsets, laid out again there; their
     scroll events) *)
  List.iter (fun ((n : Dom.node), x, y) ->
      if debug then trace "scroll anchoring: %s scrolled to %d" (Dom.name n) y;
      Hashtbl.replace l.el_scroll n.id (x, y);
      Hashtbl.replace l.scrolled n.id ();
      l.scroll_gen <- l.scroll_gen + 1;
      Option.iter (fun s -> Scripts.post s (fun () -> Scripts.element_scrolled ~user:false s n)) session) moved;
  moved <> []

let rec layout_at ?(snapping = true) l ~width ~height =
  view_height l height;
  match l.laid with
  | Some (w, p) when w = width -> p
  | _ ->
    (* the scripts changed the tree since the last cascade (the window's
       restyle waits up to a second): restyled now, incrementally, so that
       the layout's kept measures and boxes know what changed *)
    (match l.session, l.js with
     | Some s, _ when Dom_api.has_dirt s.Scripts.dom -> l.restyle <- true
     | None, Some s when l.sharing && Dom_api.has_dirt s.Scripts.dom -> l.restyle <- true
     | _ -> ());
    let t0 = now () in
    (* (dropped meanwhile by the window's thread, without the lock: made
       but not kept, made again at its next frame) *)
    let inval0 = l.inval in
    let keep p = l.laid <- (if l.inval = inval0 then Some (width, p) else None) in
    let styles = Layout.timed "restyle" (fun () -> restyle_at l ~width ~height) in
    (* the scripts' changes restyled nothing, and touched no attribute a
       layout reads, nor the tree: the last layout stands; the nodes they
       changed (None: anything may have) *)
    let restyled = ref l.restyled_since in
    let changed = ref (if l.restyled_since then l.changed_since else None) in
    let unchanged = ref (l.restyled_since && l.unchanged_since) in
    (* (an animation's steps alone, of layers' elements: the last layout
       patched, their groups' alpha and matrix, nothing laid out) *)
    let patch = if l.restyled_since && l.patch_ok && Hashtbl.length l.patch_styles > 0
      then Some (Hashtbl.fold (fun id st acc -> (id, st) :: acc) l.patch_styles []) else None in
    Hashtbl.reset l.patch_styles; l.patch_ok <- true;
    l.restyled_since <- false; l.changed_since <- None; l.unchanged_since <- true;
    let t1 = now () in
    let patched = match !unchanged, l.last, patch with
      | false, Some p, Some ps when Mutex.protect pics_lock (fun () -> l.sized) = l.laid_sized && not no_patch ->
        (match Layout.patch_layers p ps with
         | Some q -> Some (q, ps)
         | None -> if debug then trace "paint-only: the layout not patched (%s)" !Layout.patch_why; None)
      | _ -> None in
    match !unchanged, l.last, patched with
    | true, Some p, _ ->
      if debug then trace "laid out: the last layout stands (changed by: %s)" (Dom_api.take_changes ());
      (* (the layout of the tree as it is now) *)
      l.last_version <- tree_version l;
      keep p; p
    | _, _, Some (q, ps) ->
      if debug then trace "laid out: %d layers' groups patched in %.1f ms, nothing laid out" (List.length ps) ((now () -. t1) *. 1000.);
      List.iter (fun (id, _) -> Hashtbl.replace l.patched id ()) ps;
      (let z = page_zoom l in if z <> 1. then ignore (Layout.zoom z q));
      keep q;
      (* (the boxes as they were, the groups' alpha and matrix alone
         patched: the last layout's index of them stands for this one
         (in_view_index: it was built anew at each step, an article's
         23 000 items, ~45 ms a frame on a Pi 400: Wikipedia's lazy
         pictures looked at against the view, images_tick)) *)
      (match l.last, l.lazy_index with
       | Some p, Some (r, idx) when r == p -> l.lazy_index <- Some (q, idx)
       | _ -> ());
      l.last <- Some q;
      l.last_version <- tree_version l;
      l.relaid <- true;
      Option.iter (fun s -> s.Scripts.laid <- None; s.Scripts.laid_scrolled <- None) l.session;
      q
    | _ ->
    (* (those patched since the last layout: laid out again, their
       subtrees' kept layouts of before the patches) *)
    (match !changed with
     | Some c -> Hashtbl.iter (fun id () -> Hashtbl.replace c id ()) l.patched
     | None -> ());
    Hashtbl.reset l.patched;
    l.laid_sized <- Mutex.protect pics_lock (fun () -> l.sized);
    (* the styles kept (pictures' sizes arrived, say): nothing the scripts
       changed (the cache looks at the pictures itself) *)
    if not !restyled && !changed = None then changed := Some (Hashtbl.create 1);
    (* scroll containers scrolled: changed, for the kept measures and boxes *)
    (match !changed with
     | Some c -> Hashtbl.iter (fun id () -> Hashtbl.replace c id ()) l.scrolled
     | None -> ());
    Hashtbl.reset l.scrolled;
    let scroll_of id = Option.value (Hashtbl.find_opt l.el_scroll id) ~default:(0, 0) in
    let cpu0 = if debug then Dom_api.process_cpu () else 0. in
    let p = Layout.timed "layout" (fun () ->
        (* (the tree's changes all in the list: the page parsed, a session's
           restyle made it; Layout.prepare_cache) *)
        Layout.layout ~cache:l.lcache ?changed:!changed ~tracked:(l.session <> None && !restyled) ~scroll_of ~image:(pic_size l) ~natural:(pic_natural l) ~width ~height styles l.doc) in
    let cpu = if debug then Dom_api.process_cpu () -. cpu0 else 0. in
    let real, dry, meas = Layout.take_stats () in
    let replayed = !Layout.stats_replayed and dry_replayed = !Layout.stats_dry_replayed in
    Layout.stats_replayed := 0; Layout.stats_dry_replayed := 0;
    if debug then begin
      let w = Layout.why_not in
      trace "replay: %d not self-contained, %d changed, %d new, %d laid out otherwise; dirty: %s" w.(0) w.(1) w.(2) w.(3)
        (Layout.take_dirty_why ());
      Array.fill w 0 4 0
    end;
    trace "laid out %d wide: cascade %.0f, layout %.0f ms (%d blocks, %d dry, %d measures, %d replayed, %d sizes kept; changed by: %s)" width
      ((t1 -. t0) *. 1000.) ((now () -. t1) *. 1000.) real dry meas replayed dry_replayed (if debug then Dom_api.take_changes () else "");
    if debug then begin
      (* (a layout of 10 ms or more: its phases, Layout.phases) *)
      if now () -. t1 >= 0.01 then
        trace "layout phases: %s" (String.concat ", " (List.rev_map (fun (n, t) -> Printf.sprintf "%s %.0f" n t) !Layout.phases));
      let prof = Layout.take_profile () in
      if now () -. t1 > 1.0 then
        trace "slow layout: %.0f ms, the process's CPU %.0f ms meanwhile; %s" ((now () -. t1) *. 1000.) (cpu *. 1000.) prof
    end;
    (* (zoomed: its copy for the window made here, before it is the last
       layout, in this thread: a layout behind the window's frames, the
       window not waiting for it) *)
    (let z = page_zoom l in if z <> 1. then ignore (Layout.zoom z p));
    keep p;
    l.last <- Some p;
    let anchored = anchor_after l p styles ~width ~height in
    svgs_kept l;
    l.last_version <- tree_version l;
    l.relaid <- true;
    (* (the scripts' copy is of the one before: an animation's step changes
       no version they would see) *)
    Option.iter (fun s -> s.Scripts.laid <- None; s.Scripts.laid_scrolled <- None) l.session;
    (* (a scroll container that snaps, moved by it: laid out there, once;
       not by a layout the window dropped meanwhile, a container scrolled:
       it has the place before, and would take it back there, the turn of
       the wheel lost; the next one's) *)
    if snapping && l.inval = inval0 && (let snapped = p.scrollers <> [] && resnap l p in anchored || snapped) then begin
      l.laid <- None;
      layout_at ~snapping:false l ~width ~height
    end else begin
      (* (a container anchoring moved in a layout not made again here: at
         the next) *)
      if anchored then l.laid <- None;
      p
    end

(* a new layout made in a thread of its own (the tree held), the window
   drawing and scrolling the last one meanwhile (as browsers do: scrolling
   never waits for layout) *)
and relayout_behind l ~width ~height =
  if not l.relaying then begin
    l.relaying <- true;
    ignore (Thread.create (fun () -> Loader.name_thread "relayout";
        let t0 = now () in
        Fun.protect ~finally:(fun () -> l.relaying <- false) (fun () ->
            Scripts.with_page l.tab (fun () ->
                if not l.closed then begin
                  let t1 = now () in
                  ignore (layout_at l ~width ~height);
                  note_cost l (now () -. t1)
                end));
        layout_cost := now () -. t0;
        !Scripts.window_wake ~now:true) ())
  end

(* the pictures' work, in threads of their own: fetching a page's
   pictures and asking imaged their size, then their pixels at the sizes
   they are drawn at *)
type job = Fetch of loaded * string | Scale of pic * int * int

let jobs : job Queue.t = Queue.create ()
let urgent : job Queue.t = Queue.create ()     (* pixels for the screen: first *)
let jobs_ready = Condition.create ()
let workers = ref false

let max_pics = 300

(* pictures fetched, across pages (Back, the same icons on the next page):
   by URL, the oldest dropped past [cache_budget] bytes of their data
   (under pics_lock) *)
let cache : (string, pic) Hashtbl.t = Hashtbl.create 64
let cache_order : string Queue.t = Queue.create ()
let cache_bytes = ref 0
let cache_budget = 24 * 1024 * 1024

let cache_add url p =
  if not (Hashtbl.mem cache url) then begin
    Hashtbl.replace cache url p; Queue.push url cache_order;
    cache_bytes := !cache_bytes + String.length p.data;
    while !cache_bytes > cache_budget && not (Queue.is_empty cache_order) do
      let u = Queue.pop cache_order in
      (match Hashtbl.find_opt cache u with
       | Some q -> cache_bytes := !cache_bytes - String.length q.data; Hashtbl.remove cache u
       | None -> ())
    done
  end

(* an img's referrer policy (its referrerpolicy attribute, the HTML
   Standard's; "" the default) for its picture's fetch, as it is when the
   img asks (a lazy one's, once near: the latest), under pics_lock *)
let img_policy l (node : Dom.node) key =
  match Request.policy_of_attr (Dom.attr node "referrerpolicy") with
  | "" -> Hashtbl.remove l.policies key
  | p -> Hashtbl.replace l.policies key p

(* whether a page's scripts may read a picture's pixels: its own origin's,
   or one whose answer let that origin (CORS) *)
let readable l p = match p.readers with `All -> true | `Origin o -> o = origin_of l

(* a page's picture met (under pics_lock): from the cache, or to fetch
   (true; one asked with CORS, kept for another origin: the check is each
   origin's own) *)
let register l u =
  if Hashtbl.mem l.pics u then false
  else match Hashtbl.find_opt cache u with
    | Some p when fst (Layout.pic_request u) = None || readable l p -> Hashtbl.replace l.pics u (Some p); Hashtbl.replace l.started u (); Hashtbl.replace l.ended u ();
      l.sized <- l.sized + 1; false
    | _ -> Hashtbl.replace l.pics u None; Loader.ask l.progress; true


let worker () =
  let images = lazy (try Some (Images.connect ()) with e -> trace "no imaged: %s" (Printexc.to_string e); None) in
  let rec loop () =
    let job = Mutex.protect pics_lock (fun () ->
        while Queue.is_empty jobs && Queue.is_empty urgent do Condition.wait jobs_ready pics_lock done;
        if Queue.is_empty urgent then Queue.pop jobs else Queue.pop urgent) in
    (match job, Lazy.force images with
     | Fetch (l, key), Some images
       when (not l.closed) && Mutex.protect pics_lock (fun () ->
           (* once: a picture on screen is asked for first, then met again in order *)
           (* (nor one dropped meanwhile: svgs_kept) *)
           if Hashtbl.mem l.started key || not (Hashtbl.mem l.pics key) then false else (Hashtbl.replace l.started key (); true)) ->
       let cors, url = Layout.pic_request key in
       let policy = Mutex.protect pics_lock (fun () -> Option.value (Hashtbl.find_opt l.policies key) ~default:"") in
       let body =
         try
           trace "fetch %s" key;
           match cors, Url.scheme_of url with
           (* the HTML Standard's img fetch in its CORS mode (crossorigin):
              another origin's answer a network error unless the CORS
              check lets the page's origin read it (2.5.5 "potential
              CORS request"); cookies to its own origin only, unless Use
              Credentials *)
           | Some creds, Some ("http" | "https") ->
             let mine = origin_of l in
             let same = Request.origin_of url = mine in
             let a = Loader.fetch ~credentials:(creds || same) ~dest:Loader.Image ~referrer:l.response.url ~policy
                 ~mode:"cors" ~meth:"GET" ~headers:(if same then [] else [ "Origin", mine ]) url in
             trace "fetched %s: %d, %d bytes" key a.Loader.a_status (String.length a.a_body);
             let cross = not same || Request.origin_of a.a_url <> mine in
             if a.a_status < 200 || a.a_status > 299 then None
             else if cross && not (Scripts.cors_check ~origin:mine ~with_creds:creds a) then
               (trace "%s: not allowed to %s (CORS)" url mine; None)
             else Some (a.a_body, `Origin mine)
           | _ ->
             let r = Loader.load ~dest:Loader.Image ~referrer:l.response.url ~policy url in
             trace "fetched %s: %s, %d bytes" url r.Loader.status (String.length r.body);
             (* (by its last URL, after the redirects; a data: URL's, a
                file's, anyone's) *)
             let readers = match Url.scheme_of r.url with
               | Some ("http" | "https") -> `Origin (Request.origin_of r.url)
               | _ -> `All in
             if Loader.ok r then Some (r.body, readers) else None
         with e -> trace "failed %s: %s" url (Printexc.to_string e); None in
       let url = key in
       let p = match body with
         | Some (data, readers) ->
           (try
              let nw, nh = Images.size ~images data in
              let nat = natural_of data (nw, nh) in
              (* (its concrete size by default: an SVG's from its natural
                 dimensions) *)
              let nw, nh = if nat.Layout.natw = nw && nat.nath = nh then (nw, nh) else Layout.natural_concrete nat in
              trace "size %s: %d x %d" url nw nh;
              Some { data; nw; nh; nat; scaled = []; asked = []; readers }
            with e -> trace "failed %s: %s" url (Printexc.to_string e); None)
         | None -> None in
       Loader.got l.progress;
       Mutex.protect pics_lock (fun () ->
           Hashtbl.replace l.pics url p; Hashtbl.replace l.ended url (); incr pics_gen;
           match p with
           | Some p -> l.sized <- l.sized + 1; if not (String.starts_with ~prefix:Svg.inline_prefix url) then cache_add url p
           | None -> ())
     | Scale (p, w, h), Some images ->
       let t0 = now () in
       (match Images.decode ~images ~width:w ~height:h p.data with
        | d ->
          trace "decoded %dx%d (from %dx%d, %d bytes) in %.0f ms" w h p.nw p.nh (String.length p.data)
            ((now () -. t0) *. 1000.);
          Mutex.protect pics_lock (fun () ->
            p.scaled <- ((w, h), d.image) :: (match p.scaled with x :: _ -> [ x ] | [] -> []); incr pics_gen)
        | exception e -> trace "decode failed: %s" (Printexc.to_string e))
     | Fetch _, Some _ -> ()
     (* no imaged: no pictures (their fetches over, failed) *)
     | Fetch (l, url), None ->
       Mutex.protect pics_lock (fun () ->
           if not (Hashtbl.mem l.ended url) then (Hashtbl.replace l.ended url (); Loader.got l.progress))
     | _, None -> ());
    (* (the window: the picture to draw, its load event) *)
    !Scripts.window_wake ~now:false;
    loop () in
  loop ()

let enqueue ?(first = false) job =
  Mutex.protect pics_lock (fun () ->
      Queue.push job (match job with Scale _ -> urgent | Fetch _ -> if first then urgent else jobs);
      Condition.signal jobs_ready);
  if not !workers then begin
    workers := true;
    trace "workers start";
    for _ = 1 to 3 do Loader.spawn "images" worker done
  end

(* a page's pictures, fetched: those of its img elements, in order; a
   loading=lazy one's not (scripts on: the HTML Standard's lazy loading,
   images_tick's once it comes near the viewport) *)
let fetch_pictures l =
  let n = ref 0 in
  let deferred node =
    (match l.js with Some s -> not (List.mem "scripts" s.Scripts.dom.sandbox) | None -> false)
    && (match Dom.attr node "loading" with Some v -> String.lowercase_ascii v = "lazy" | None -> false) in
  Dom.walk ~leave:ignore l.doc ~enter:(fun node ->
      (if Dom.is_html node "img" && !n < max_pics && not (deferred node) then
         match (let vw, vh = img_view l in Layout.img_source ~vw ~vh node) with
         | Some src ->
           let u = resolve_pic l src in
           let fresh = Mutex.protect pics_lock (fun () -> img_policy l node u; register l u) in
           if fresh then (incr n; enqueue (Fetch (l, u)))
         | _ -> ());
      true)

(* a background picture's own size, if it has arrived; met for the first
   time (on screen), fetched before the others *)
let pic_natural l src =
  let u = resolve_pic l src in
  let fetch = ref false in
  let r = Mutex.protect pics_lock (fun () ->
      match Hashtbl.find_opt l.pics u with
      | Some (Some p) -> Some (p.nw, p.nh)
      | Some None -> None
      | None ->
        if Hashtbl.length l.pics < max_pics && register l u then begin
          Hashtbl.replace l.hurried u (); fetch := true
        end;
        (match Hashtbl.find_opt l.pics u with Some (Some p) -> Some (p.nw, p.nh) | _ -> None)) in
  if !fetch then enqueue ~first:true (Fetch (l, u));
  r

(* a picture's pixels at w x h: drawn now if there, asked for if not *)
(* a canvas's bitmap (src "canvas:" and its node's id), as its scripts
   last drew it, at the size it is shown (nearest pixels): kept, by node,
   until it is drawn again *)
let canvas_shown : (int, int * int * int * Gfx.image) Hashtbl.t = Hashtbl.create 4
(* a picture (RGBA or BGRA) at another size, the nearest pixel of each, red
   and blue exchanged if asked: this tree's runtime's (gfx_stubs.c) *)
external scale_image : string -> int -> int -> int -> int -> bool -> string
  = "caml_gfx_scale_image_byte" "caml_gfx_scale_image"
let canvas_image l id w h =
  match l.js with
  | None -> None
  | Some s ->
    match Mutex.protect Dom_api.canvas_lock (fun () -> Hashtbl.find_opt s.Scripts.dom.canvases id) with
    | None -> None
    | Some (cw, ch, rgba, gen) ->
      match Hashtbl.find_opt canvas_shown id with
      | Some (g, sw, sh, img) when g = gen && sw = w && sh = h -> Some img
      | _ when w <= 0 || h <= 0 -> None
      | _ ->
        (* (RGBA to BGRA and the box's size, in C: rule 1) *)
        let img = { Gfx.image_width = w; image_height = h; bgra = scale_image rgba cw ch w h true } in
        if Hashtbl.length canvas_shown > 64 then Hashtbl.reset canvas_shown;
        Hashtbl.replace canvas_shown id (gen, w, h, img);
        Some img

(* a painting that left a picture out (not fetched, or not decoded at the
   size drawn, yet): its frame is not to be kept as it is (copied, or
   painted again only where it changed), the picture shows when it comes
   and the counters (pics_gen) may not tell in time (mynos-3a9g.83: a
   frame copied without bsky.app's modal picture) *)
let paint_incomplete = ref false

let pic_image l src w h =
  if String.starts_with ~prefix:"canvas:" src then
    canvas_image l (int_of_string (String.sub src 7 (String.length src - 7))) w h
  else
  let u = resolve_pic l src in
  let ask = ref None and first = ref false in
  let r = Mutex.protect pics_lock (fun () ->
      match Hashtbl.find_opt l.pics u with
      | Some (Some p) ->
        (match List.assoc_opt (w, h) p.scaled with
         | Some _ as i -> i
         | None ->
           if not (List.mem (w, h) p.asked) then begin
             p.asked <- (w, h) :: (match p.asked with x :: _ -> [ x ] | [] -> []);
             ask := Some p
           end;
           paint_incomplete := true;
           None)
      | Some None ->
        (* (not fetched yet; a fetch that failed leaves nothing out) *)
        if not (Hashtbl.mem l.ended u) then paint_incomplete := true;
        (* on screen and not fetched yet: before the others *)
        if not (Hashtbl.mem l.started u) && not (Hashtbl.mem l.hurried u) then begin
          Hashtbl.replace l.hurried u (); first := true
        end;
        None
      (* (a loading=lazy img's, not asked for yet: its lazy loading's to
         ask, not the painting's; images_tick) *)
      | None when Hashtbl.fold (fun _ (_, u') acc -> acc || u' = u) l.lazy_imgs false -> None
      | None ->
        (* not met before (an inline svg's): fetched first *)
        paint_incomplete := true;
        if Hashtbl.length l.pics < max_pics && register l u then begin
          Hashtbl.replace l.hurried u (); first := true;
          if String.starts_with ~prefix:Svg.inline_prefix u then Hashtbl.replace l.svg_pics u ()
        end;
        None) in
  (match !ask with Some p -> enqueue (Scale (p, w, h)) | None -> ());
  if !first then enqueue ~first:true (Fetch (l, u));
  (* (an inline svg's new version, not decoded yet: the one before) *)
  match r with
  | None when String.starts_with ~prefix:Svg.inline_prefix u ->
    Mutex.protect pics_lock (fun () ->
        Option.bind (Hashtbl.find_opt l.lcache.Layout.c_svg_was u) (fun v ->
            match Hashtbl.find_opt l.pics v with Some (Some p) -> List.assoc_opt (w, h) p.scaled | _ -> None))
  | r -> r

(* ---- --dump, --layout, --time ---- *)

let dump url =
  let response = Loader.load (Url.of_typed url) in
  let page = Text.of_dom (Html.parse (fst (Loader.document response))) in
  print_string (Text.to_text page);
  if page.links <> [] then begin
    print_string "links:\n";
    List.iteri (fun i h -> Printf.printf "%d. %s\n" (i + 1) (Url.resolve response.url h)) page.links
  end

let layout_dump url width =
  let l = load url in
  print_string (Layout.dump (layout_at l ~width ~height:600))

let time url =
  let l = load url in
  let t0 = now () in
  let styles = Style.compute ~width:880 ~height:600 l.sheets l.doc in
  let t1 = now () in
  let p = Layout.layout ~width:880 ~height:600 styles l.doc in
  let t2 = now () in
  Printf.printf "ariadne: %s (%s)\n" l.response.url l.response.status;
  let rules = List.fold_left (fun a (s : Style.sheet) -> a + List.length s.rules) 0 l.sheets in
  List.iter (fun (stage, ms) ->
      let detail = match stage with
        | "load" -> Printf.sprintf "%d bytes" (String.length l.response.body)
        | "parse" -> Printf.sprintf "%d nodes" (Dom.count l.doc)
        | "css" -> Printf.sprintf "%d sheets, %d rules (fetched and parsed)" (List.length l.sheets) rules
        | _ -> "" in
      Printf.printf "  %-8s %6.0f ms  %s\n" stage ms detail) l.times;
  Printf.printf "  %-8s %6.0f ms\n" "cascade" ((t1 -. t0) *. 1000.);
  Printf.printf "  %-8s %6.0f ms  %d items, %d links, %d px high\n" "layout" ((t2 -. t1) *. 1000.)
    (Array.length p.items) (Array.length p.links) p.height;
  let total = List.fold_left (fun a (_, ms) -> a +. ms) 0. l.times +. (t2 -. t0) *. 1000. in
  Printf.printf "  %-8s %6.0f ms\n" "total" total

(* ---- the window ---- *)

type st = {
  tab_id : int;                                      (* its number (its pages' sessionStorage) *)
  mutable shown : loaded;
  mutable address : string;
  mutable loading : (string * int) option;          (* a load running: its number *)
  mutable back : (string * int) list;                (* url, scroll *)
  mutable forward : (string * int) list;
  mutable want_scroll : int option;
  mutable arrival_scroll : int option;
  mutable fetching : Loader.progress;                (* the page coming's requests (the bar before it is shown) *)               (* the scroll of the page coming: given when it is shown (the page shown stays put meanwhile) *)
  mutable hover : string option;
  mutable focus : Dom.node option;                   (* a text control with the keys (its selection: Forms.selection) *)
  mutable popup : (Dom.node * int * int * int * Fonts.font) option;
  mutable bubble : (Dom.node * string * float) option;   (* a control's problem told (a form not sent): its message, shown until then *)
                                                     (* a select's options shown: x, y, w on the page *)
  mutable scroll : int;                              (* a tab not shown: where it was scrolled *)
  mutable hscroll : int;                             (* the page scrolled sideways (wider than the view) *)
  mutable sel : ((int * int) * (int * int)) option;  (* text selected: from, to (page coordinates, as dragged) *)
  mutable find : string option;                      (* find in page: its bar open, the text to find *)
  mutable find_cur : int;                            (* ... the match shown (its number) *)
  mutable shown_at : float;                          (* when it was last the tab shown *)
  mutable discarded : (string * int * string) option;
      (* its page closed while memory was short: its address, scroll and
         title, loaded again when it is shown *)
}

(* ---- history and bookmarks (Places): their files in the home, beside the
   cookie jar's; read once, at the first frame; a visit a line appended,
   the file rewritten as one line a page when it has grown past twice them
   (and a thousand); the bookmarks' file rewritten at each change. Written
   in threads of their own, one at a time: the window does not wait for
   the disk ---- *)
let places_file name = match Sys.getenv_opt "ARIADNE_PLACES" with
  | Some d -> Some (Filename.concat d name)
  | None -> if Sys.file_exists Url.home then Some (Filename.concat Url.home name) else None
let history_file = places_file "ariadne-history.txt"
let bookmarks_file = places_file "ariadne-bookmarks.txt"
let places_io = Mutex.create ()
let history_lines = ref 0
let read_file f = try Some (In_channel.with_open_bin f In_channel.input_all) with Sys_error _ -> None
let places_loaded = lazy (
  Option.iter (fun f -> Option.iter (fun t ->
      Places.load_history t;
      history_lines := List.length (String.split_on_char '\n' t)) (read_file f)) history_file;
  Option.iter (fun f -> Option.iter Places.load_bookmarks (read_file f)) bookmarks_file)
let in_background f = ignore (Thread.create (fun () -> Mutex.protect places_io (fun () -> try f () with _ -> ())) ())
let history_add line =
  (* (a private window's: none, mynos-v4g7) *)
  if not !Loader.private_mode then
  Option.iter (fun f -> in_background (fun () ->
      Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary; Open_wronly ] 0o644 f (fun oc -> output_string oc line);
      incr history_lines;
      if !history_lines > 2 * Places.history_size () + 1000 then begin
        let text = Places.history_text () in
        Out_channel.with_open_bin f (fun oc -> output_string oc text);
        history_lines := Places.history_size ()
      end)) history_file
let bookmarks_save () =
  Option.iter (fun f -> in_background (fun () ->
      let text = Places.bookmarks_text () in
      Out_channel.with_open_bin f (fun oc -> output_string oc text))) bookmarks_file
(* each tab's page last recorded: its address and title *)
let recorded : (int, string * string * float) Hashtbl.t = Hashtbl.create 8
(* the address bar's suggestions: for which text, them, the one picked
   (-1: none), the text Escape closed them for; where they are drawn *)
let suggest_for = ref "" and suggest_list : (string * string * bool) list ref = ref [] and suggest_sel = ref (-1)
let suggest_closed = ref "" and suggest_rect : (int * int * int * int) option ref = ref None
(* (and where, in the toolbar's pixels: x, y, width) *)
let suggest_at = ref (0, 0, 0)

(* the toolbar's scale (mynos-pl2x): the user's for programs' controls
   (Settings' Text and controls, Guiscale), read at the start and when the
   window gets the focus; the page's pixels are not touched by it *)
let chrome_pct = ref 100
let chrome_focused = ref false
let chrome_read () = chrome_pct := (try Guiscale.percent (Guiscale.read ()) with _ -> 100)
(* a length of the toolbar's in the window's pixels *)
let cs v = if !chrome_pct = 100 then v else Gfx.sc !chrome_pct v
(* f () drawing in the toolbar's pixels: the window's buffer at its scale,
   the pointer in them, Gui's widgets drawn at it; all as it was after (at
   100%, f () alone). Its drawing with Scaled_gfx's primitives *)
let in_chrome (ui : Gui.ui) f =
  let p = !chrome_pct in
  if p = 100 then f ()
  else begin
    let g = ui.Gui.g and mx = ui.Gui.mx and my = ui.Gui.my and press = ui.Gui.press in
    let lg v = if v < 0 then v else v * 100 / p in
    ui.Gui.mx <- lg mx; ui.Gui.my <- lg my; ui.Gui.press <- (lg (fst press), lg (snd press));
    Scaled_gfx.set_scale g p; Scaled_gfx.set_clip_scale p;
    Fun.protect f ~finally:(fun () ->
        ui.Gui.mx <- mx; ui.Gui.my <- my; ui.Gui.press <- press;
        Scaled_gfx.forget_scale g; Scaled_gfx.set_clip_scale 100)
  end

(* a private window (mynos-v4g7): another Ariadne, ariadne --private [URL],
   a process of its own (its jar, cache, storage its memory alone);
   waited for by a thread of its own *)
let open_private url =
  (* (this program, when its name says so: not the runtime running it) *)
  let ours f = String.starts_with ~prefix:"ariadne" (Filename.basename f) && Sys.file_exists f in
  let exe = List.find_opt ours [ Sys.executable_name; "/usr/local/bin/ariadne.opt"; "/usr/local/bin/ariadne.byte" ] in
  match exe with
  | None -> Mynos.log "ariadne: no program for a private window\n"
  | Some exe ->
    let elf = try In_channel.with_open_bin exe (fun ic -> really_input_string ic 4 = "\x7fELF") with _ -> false in
    let argv = (if elf then [ exe ] else [ "ocamlrun"; exe ]) @ [ "--private" ] @ (if url = "" then [] else [ url ]) in
    match Mynos.spawn (List.hd argv) (Array.of_list argv) with
    | pid -> ignore (Thread.create (fun () -> try ignore (Mynos.wait pid) with _ -> ()) ())
    | exception Mynos.Error (m, _) -> Mynos.log (Printf.sprintf "ariadne: a private window did not start: %s\n" m)

(* the toolbar's colours: a private window's purple *)
let strip_colour () = if !Loader.private_mode then 0x26173A else 0x10263A
let bar_colour () = if !Loader.private_mode then 0x3B2559 else 0x1B3A57
let tab_off_colour () = if !Loader.private_mode then 0x47306A else 0x22405C

(* the window's menu (the secondary button's): where it is, its entries
   (None: a line between), the one picked; asked by a page's pointer events
   (contextmenu not canceled) or, a page without scripts, by the press; a
   middle click's link opened in a tab behind (auxclick not canceled);
   Back, Forward, Reload asked from it, done by the bar's buttons *)
type menu_entry = { mlabel : string; mon : bool; mdo : unit -> unit }
let menu : (int * int * menu_entry option list) option ref = ref None
let menu_sel = ref (-1)
let menu_request : (int * int) option ref = ref None
let middle_request : (int * int) option ref = ref None
let pending_nav : [ `Back | `Forward | `Reload ] option ref = ref None
let take_nav n = if !pending_nav = Some n then (pending_nav := None; true) else false
let menu_row = 24 and menu_gap = 9
let menu_size entries =
  let w = List.fold_left (fun m e -> match e with Some e -> max m (Gfx.cells e.mlabel) | None -> m) 0 entries * Gfx.char_w + 40 in
  let h = List.fold_left (fun h e -> h + (match e with Some _ -> menu_row | None -> menu_gap)) 8 entries in
  (w, h)

(* ---- sequential focus navigation (the HTML Standard's, Tab and
   Shift-Tab): the elements that take the focus in a document, in order:
   those with a positive tabindex first, by it, then the others (tabindex 0,
   or none and focusable of themselves: links, buttons, form controls, a
   details' summary, frames, editing hosts, media with controls), in tree
   order; none disabled, none with a negative tabindex, only those [shown]
   (laid out with a box) ---- *)
let focus_order (doc : Dom.node) shown =
  let pos = ref [] and rest = ref [] and i = ref 0 in
  let native (n : Dom.node) =
    (Dom.is_html n "a" || Dom.is_html n "area") && Dom.attr n "href" <> None
    || Dom.is_html n "button" || Dom.is_html n "select" || Dom.is_html n "textarea" || Dom.is_html n "iframe"
    || (Dom.is_html n "input" && String.lowercase_ascii (Option.value (Dom.attr n "type") ~default:"") <> "hidden")
    || (Dom.is_html n "summary" && (match n.parent with
        | Some d when Dom.is_html d "details" ->
          (match List.find_opt (fun c -> Dom.is_html c "summary") (Dom.children d) with Some s -> s == n | None -> false)
        | _ -> false))
    || ((Dom.is_html n "audio" || Dom.is_html n "video") && Dom.attr n "controls" <> None)
    || (match Dom.attr n "contenteditable" with Some v -> let v = String.lowercase_ascii v in v = "" || v = "true" || v = "plaintext-only" | None -> false) in
  Dom.iter (fun n ->
      match n.Dom.kind with
      | Dom.Element _ ->
        incr i;
        let ti = Option.bind (Dom.attr n "tabindex") (fun v -> int_of_string_opt (String.trim v)) in
        let focusable = match ti with Some t -> t >= 0 | None -> native n in
        if focusable && not (Forms.disabled n) && shown n then
          (match ti with Some t when t > 0 -> pos := (t, !i, n) :: !pos | _ -> rest := n :: !rest)
      | _ -> ()) doc;
  List.map (fun (_, _, n) -> n) (List.sort (fun (a, i, _) (b, j, _) -> compare (a, i) (b, j)) !pos) @ List.rev !rest

(* the elements laid out with a box on a page (a frame's: as last laid out) *)
let shown_on (pg : Layout.page) =
  let ids = Hashtbl.create 256 in
  let mark (h : Layout.hit) = if h.hw > 0 && h.hh > 0 then Hashtbl.replace ids h.hnode.Dom.id () in
  Array.iter mark pg.Layout.hits; Array.iter mark pg.Layout.frags;
  fun (n : Dom.node) -> Hashtbl.mem ids n.Dom.id
(* the focus order of a page and its frames, flattened (the HTML
   Standard's sequential navigation search: an iframe's place in its
   document's order taken by its content document's order, at any depth;
   one with nothing to focus, or none laid out yet, left out): each
   element with the page whose document holds it *)
let rec focus_flat (l : loaded) shown =
  List.concat_map (fun (el : Dom.node) ->
      if Dom.is_html el "iframe" then
        match Hashtbl.find_opt l.frames el.Dom.id with
        | Some f ->
          (match Mutex.protect frames_lock (fun () -> f.child) with
           | Some c -> (match c.last with Some pg -> focus_flat c (shown_on pg) | None -> [])
           | None -> [])
        | None -> []
      else [ (l, el) ]) (focus_order l.doc shown)
(* the page among a page and its frames whose scripts are [s] *)
let rec page_of_session (l : loaded) (s : Scripts.session) =
  if (match l.session with Some x -> x == s | None -> false) then Some l
  else Hashtbl.fold (fun _ f acc -> match acc with
      | Some _ -> acc
      | None -> Option.bind (Mutex.protect frames_lock (fun () -> f.child)) (fun c -> page_of_session c s)) l.frames None
(* an element focused in a page's document: its scripts' focus steps, or
   (none) the document's focused element; None: the document's blurred *)
let focus_in (l : loaded) (el : Dom.node option) =
  match l.session, el with
  | Some s, _ -> Scripts.focus_to s el
  | None, Some e -> Hashtbl.replace Nodes.focused l.doc.Dom.id e
  | None, None -> Hashtbl.remove Nodes.focused l.doc.Dom.id

(* an element's box on a page: its boxes' and inline boxes' union *)
let node_box (pg : Layout.page) (el : Dom.node) =
  let acc = ref None in
  let add (h : Layout.hit) =
    if h.hnode == el && h.hw > 0 && h.hh > 0 then
      acc := Some (match !acc with
          | None -> (h.hx, h.hy, h.hx + h.hw, h.hy + h.hh)
          | Some (a, b, c, d) -> (min a h.hx, min b h.hy, max c (h.hx + h.hw), max d (h.hy + h.hh))) in
  Array.iter add pg.Layout.hits; Array.iter add pg.Layout.frags;
  Option.map (fun (a, b, c, d) -> (a, b, c - a, d - b)) !acc

(* the element the keyboard focused last (its ring drawn while it has the
   focus; a pointer's press puts it away) *)
let key_focus : Dom.node option ref = ref None
(* the frame without scripts the focus is in (a click, Tab): whose
   document's focused element the keys are for (a frame with scripts:
   key_session's) *)
let focus_page : loaded option ref = ref None

(* Chrome's accent for chosen check boxes and radio buttons *)
let accent = 0x1A73E8
let radio_ring = lazy { Gfx.mask_width = 13; mask_height = 13; grey = Forms.circle_mask 13 ~ring:true }
let radio_dot = lazy { Gfx.mask_width = 13; mask_height = 13; grey = Forms.circle_mask 13 ~ring:false }

(* text in a font, its baseline at y *)
let draw_string g x y s color (font : Fonts.font) =
  match font.ttf with
  | Some _ ->
    List.iter (fun (dx, dy, (b : Ttf.bitmap)) ->
        Gfx.draw_mask g (x + dx) (y + dy) { Gfx.mask_width = b.width; mask_height = b.height; grey = b.grey } color)
      (Fonts.glyphs font s)
  | None -> ignore (Gfx.text g x (y - font.ascent) s color)

(* ---- an audio's native controls: play or pause, the time and the
   duration, the bar of its time (a click seeks there), mute; from its
   state as the prelude tells it (Dom_api.media_shown) ---- *)
let media_time t =
  if Float.is_nan t || t = Float.infinity || t < 0. then "--:--"
  else let s = int_of_float t in
    if s >= 3600 then Printf.sprintf "%d:%02d:%02d" (s / 3600) (s / 60 mod 60) (s mod 60)
    else Printf.sprintf "%d:%02d" (s / 60) (s mod 60)

let media_state (node : Dom.node) =
  Mutex.protect Dom_api.canvas_lock (fun () -> Hashtbl.find_opt Dom_api.media_shown node.Dom.id)
  |> Option.value ~default:{ Dom_api.m_paused = true; m_time = 0.; m_duration = Float.nan; m_muted = false }

(* its parts' places, in its box: the button (0 to h), the time's text,
   the bar, the mute button (w - h to w; a video's: w - 2h, its full
   screen button after it, [extra] 1) *)
let media_parts ?(extra = 0) ~w ~h (font : Fonts.font) =
  let text_w = Fonts.width font "00:00 / 00:00" + 8 in
  let bar_x = h + text_w and bar_w = max 0 (w - (2 + extra) * h - text_w - 4) in
  (bar_x, bar_w)

let draw_media_controls ?(extra = 0) g sx sy w h (font : Fonts.font) color node =
  let m = media_state node in
  let cy = sy + h / 2 in
  (* play: a triangle; pause: two bars *)
  let bx = sx + h / 2 - 5 in
  if m.m_paused then
    for i = 0 to 9 do Gfx.fill g (bx + i) (cy - (10 - i) / 2) 1 (10 - i) color done
  else (Gfx.fill g bx (cy - 6) 3 12 color; Gfx.fill g (bx + 6) (cy - 6) 3 12 color);
  let txt = media_time m.m_time ^ " / " ^ media_time m.m_duration in
  draw_string g (sx + h) (sy + (h + font.ascent - font.descent) / 2) txt color font;
  let bar_x, bar_w = media_parts ~extra ~w ~h font in
  if bar_w > 0 then begin
    Gfx.fill g (sx + bar_x) (cy - 2) bar_w 4 0xC8CCD0;
    if Float.is_finite m.m_duration && m.m_duration > 0. then begin
      let done_w = int_of_float (float bar_w *. Float.min 1. (Float.max 0. (m.m_time /. m.m_duration))) in
      Gfx.fill g (sx + bar_x) (cy - 2) done_w 4 accent;
      Gfx.fill g (sx + bar_x + done_w - 2) (cy - 5) 5 10 accent
    end
  end;
  (* mute: a speaker, struck through when muted *)
  let mx = sx + w - (1 + extra) * h + h / 2 - 6 in
  Gfx.fill g mx (cy - 3) 3 6 color;
  for i = 0 to 4 do Gfx.fill g (mx + 3 + i) (cy - 3 - i) 1 (6 + 2 * i) color done;
  if m.m_muted then Gfx.line g (mx - 2) (cy + 7) (mx + 11) (cy - 7) 0xC5221F
  else (Gfx.fill g (mx + 10) (cy - 2) 1 4 color; Gfx.fill g (mx + 12) (cy - 4) 1 8 color)

(* UTF-8: the start of the character before, or after, byte i *)
let prev_char s i =
  let i = ref (i - 1) in
  while !i > 0 && Char.code s.[!i] land 0xC0 = 0x80 do decr i done;
  max 0 !i

let next_char s i =
  let n = String.length s in
  let i = ref (i + 1) in
  while !i < n && Char.code s.[!i] land 0xC0 = 0x80 do incr i done;
  min n !i

(* what a control shows before byte c of its value (a password's dots) *)
let shown_prefix node c =
  let v = Forms.text node in
  let before = String.sub v 0 (min c (String.length v)) in
  match Forms.kind node with
  | Forms.Field { password = true } -> String.concat "" (List.init (Forms.utf8_length before) (fun _ -> "\xe2\x80\xa2"))
  | _ -> before

(* the byte of a value's text nearest to x (pixels from its start; a
   password's by its dots) *)
let field_byte node (font : Fonts.font) v x =
  let rec go c = if c >= String.length v then String.length v
    else let n = next_char v c in
      let w0 = Fonts.width font (shown_prefix node c) and w1 = Fonts.width font (shown_prefix node n) in
      if x < (w0 + w1) / 2 then c else go n in
  go 0
(* ... in a row of a textarea's *)
let area_byte (font : Fonts.font) t x =
  let rec go c = if c >= String.length t then String.length t
    else let n = next_char t c in
      let w0 = Fonts.width font (String.sub t 0 c) and w1 = Fonts.width font (String.sub t 0 n) in
      if x < (w0 + w1) / 2 then c else go n in
  go 0
(* a text control's text as last painted, by node: its font, its rows'
   wrap and width (a textarea's), how far its text was moved to keep the
   caret in sight (a field's left, a textarea's up): where a click puts
   the caret, where Up and Down move it *)
let text_painted : (int, Fonts.font * bool * int * int) Hashtbl.t = Hashtbl.create 8
(* the selection's colour, under its text *)
let selection_bg = 0xB4D5FE
(* a frame's file input asked for its picker (its scripts' activation):
   the window opens it *)
let frame_picker_asked : (Dom.node * Scripts.session) option ref = ref None
(* a frame's script focused an element (None: blurred), told a control's
   problem (reportValidity()): the window's text control with the keys,
   its bubble *)
let frame_focus_asked : (Scripts.session * Dom.node option) option ref = ref None
let frame_invalid_asked : (Dom.node * string) option ref = ref None
(* a page's drag and drop (the prelude's): under way ("D" told back by a
   pointer's event), just ended by a release ("d"): the window's text
   selection and click left alone *)
let dnd_active = ref false and dnd_done = ref false
let dnd_told (_ : bool) =
  let d = !Scripts.pointer_defaults in
  if String.contains d 'D' then dnd_active := true;
  if String.contains d 'd' then (dnd_active := false; dnd_done := true)
(* a select's open list: the option marked (the pointer's, the keys') *)
let popup_mark = ref (-1) and popup_pointer = ref (-1, -1)
let option_index sel (o : Dom.node option) =
  match o with
  | Some o -> let r = ref (-1) in List.iteri (fun i x -> if x == o then r := i) (Forms.options sel); !r
  | None -> -1

(* ---- iframes ---- *)

(* a page gone: its scripts closed, and its frames' (their loads under way
   dropped) *)
let rec close_page l =
  l.closed <- true;
  Option.iter Scripts.close l.session;
  (match !key_session, l.session with Some k, Some s when k == s -> key_session := None | _ -> ());
  (* its nodes forgotten by the DOM's tables: under the tree's lock (the
     scripts' threads may be in them), in a thread of its own (the window
     may hold the lock as it closes the page) *)
  let doc = l.doc in
  Layout.anchor_forget doc;
  Loader.spawn "forget page" (fun () -> Scripts.with_dom (fun () -> Nodes.forget doc));
  let kids = Mutex.protect frames_lock (fun () ->
      Hashtbl.fold (fun _ f acc -> f.gen <- f.gen + 1; let c = f.child in f.child <- None; c :: acc) l.frames []) in
  List.iter (Option.iter close_page) kids

(* a page's scripts stopped (it is being left), and its frames': its
   document kept, drawn as it is *)
let rec stop_scripts l =
  (* (closed: its pictures not fetched any more either, as an unloaded
     document's fetches end) *)
  l.closed <- true;
  Option.iter Scripts.close l.session;
  let kids = Mutex.protect frames_lock (fun () -> Hashtbl.fold (fun _ f acc -> f.child :: acc) l.frames []) in
  List.iter (Option.iter stop_scripts) kids

(* what an iframe's attributes ask for: srcdoc first, then src *)
let frame_source l (node : Dom.node) =
  match Dom.attr node "srcdoc" with
  | Some h -> Srcdoc h
  | None ->
    match Dom.attr node "src" with
    | Some s when String.trim s <> "" && String.trim s <> "about:blank" -> Src (Url.resolve l.base (String.trim s))
    | _ -> Blank

(* the flags a frame's document is sandboxed with, as it navigates: its
   iframe's sandbox attribute's (now: a change applies at its next
   navigation), and its parent document's (the HTML Standard's creation
   sandboxing flags) *)
let frame_sandbox f =
  let own = match Dom.attr f.felement "sandbox" with Some v -> Dom_api.sandbox_flags v | None -> [] in
  Dom_api.sandbox_union own f.fpage.sandbox

(* the frame's current source loaded, in a thread of its own; the page it
   showed closed *)
let start_frame f =
  let old = Mutex.protect frames_lock (fun () ->
      f.gen <- f.gen + 1; let c = f.child in f.child <- None; c) in
  Option.iter close_page old;
  f.started <- false; f.fscroll <- 0;
  let gen = f.gen and src = f.current in
  ignore (Thread.create (fun () -> Loader.name_thread "frame";
      (* shown once parsed and styled, before its scripts *)
      let early c =
        let keep = Mutex.protect frames_lock (fun () ->
            (* (its page closed before this load began: nothing would close
               it, mynos-lqqb) *)
            if f.gen = gen && not f.fpage.closed then (f.child <- Some c; c.up <- Some f; true) else false) in
        if not keep then c.closed <- true in
      let parent = Option.map (fun ps -> (ps, f.felement)) f.fpage.js in
      (* (a running page of the tab of an origin: the agent a frame of it
         joins, its parent another origin's) *)
      let agent o =
        let rec top l = match l.up with Some u -> top u.fpage | None -> l in
        let rec find l =
          match l.js with
          | Some s when s.Scripts.origin = o && not s.closed && l.response.url <> "about:blank" -> Some s
          | _ ->
            Hashtbl.fold (fun _ g acc -> match acc with
                | Some _ -> acc
                | None when g == f -> None
                | None ->
                  match Mutex.protect frames_lock (fun () -> g.child), g.newest with
                  | Some c, _ | None, Some c -> find c
                  | None, None -> None) l.frames None in
        find (top f.fpage) in
      let sandbox = frame_sandbox f in
      let c = match src with
        | Src u -> load ~framed:true ~frame:f ~tab:f.fpage.tab ?parent ~agent ~sandbox ~early ~progress:f.fpage.progress ~referrer:f.fpage.response.url u
        | Srcdoc h -> load ~framed:true ~frame:f ~tab:f.fpage.tab ?parent ~agent ~sandbox ~early ~html:h ~base_url:f.fbase "about:srcdoc"
        | Blank -> load ~framed:true ~frame:f ~tab:f.fpage.tab ?parent ~agent ~sandbox ~early ~html:"" ~base_url:f.fbase "about:blank"
        | Post (u, body) -> load ~framed:true ~frame:f ~tab:f.fpage.tab ?parent ~agent ~sandbox ~early ~progress:f.fpage.progress ~post:body ~referrer:f.fpage.response.url u in
      if c.closed then Option.iter Scripts.close c.session) ())

(* an origin as the HTML Standard serializes it: a URL's scheme, host and
   port, the scheme's default port left out ("https://a.org:443" is
   "https://a.org") *)
let serialized_origin u =
  let o = fst (Url.split (String.trim u)) in
  let drop suffix = if String.ends_with ~suffix o then String.sub o 0 (String.length o - String.length suffix) else o in
  match Url.scheme_of o with
  | Some "https" -> drop ":443"
  | Some "http" -> drop ":80"
  | _ -> o

(* an iframe with no document asked for (no src, no srcdoc): its initial
   about:blank document, made at once when its parent's script reaches
   into it (contentWindow), its realm in the parent's runtime, so the two
   share their objects as same-origin frames do. The realm's session, URL
   and size for the script; nothing for another frame *)
(* the page whose document holds a node: [l]'s, or a frame's of it, at any
   depth (an iframe a page's script put in its same-origin frame's
   document: CKEditor's editing frame in CryptPad's sandbox) *)
let rec owner_page l (d : Dom.node) =
  if l.doc == d then Some l
  else Hashtbl.fold (fun _ f acc -> match acc with
      | Some _ -> acc
      | None -> Option.bind (Mutex.protect frames_lock (fun () -> f.child)) (fun c -> owner_page c d)) l.frames None
let page_of_node l (n : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  Option.value (owner_page l (root n)) ~default:l

let realm_frame l (ps : Scripts.session) (node : Dom.node) =
  let l0 = l in
  let l = page_of_node l node in
  if debug then trace "frameRealm: iframe %d, in %s (asked by %s), source %s" node.Dom.id l.response.url l0.response.url
      (match frame_source l node with Blank -> "blank" | Srcdoc _ -> "srcdoc" | Src u -> u | _ -> "other");
  match frame_source l node with
  (* (no src, but navigated: a form's target, its window's location set:
     its document no longer the initial one, and not to be replaced by it:
     Google's account menu, posted into its iframe, closed as the page's
     script looked at its contentWindow, mynos-3a9g.100) *)
  | Blank when (match Hashtbl.find_opt l.frames node.Dom.id with Some f -> f.current <> Blank | None -> false) -> []
  | Blank ->
    let f = match Hashtbl.find_opt l.frames node.Dom.id with
      | Some f -> f
      | None ->
        let f = { nav = new_nav (); newest = None; asked = Blank; current = Blank; fbase = l.base; gen = 0; child = None; started = false;
                  fscroll = 0; fw = 300; fh = 150; fsized = None; fpage = l; felement = node } in
        Hashtbl.replace l.frames node.Dom.id f; f in
    (* (sandboxed without allow-same-origin: an opaque origin's, not a
       realm of its parent's: none for its script) *)
    let sandbox = frame_sandbox f in
    if List.mem "origin" sandbox then [] else begin
    let old = Mutex.protect frames_lock (fun () -> f.gen <- f.gen + 1; let c = f.child in f.child <- None; c) in
    Option.iter close_page old;
    let c = load ~framed:true ~frame:f ~tab:l.tab ~sandbox ~html:"" ~base_url:l.base "about:blank" in
    (* (the same initial about:blank, its realm made: its iframe's load
       event not fired again if it was, mynos-3a9g.58) *)
    (match old with Some o -> c.load_sent <- o.load_sent | None -> ());
    let s = Scripts.realm_session ~parent:ps ~url:"about:blank" ~width:f.fw ~height:f.fh c.doc in
    s.Scripts.dom.sandbox <- sandbox;
    c.session <- Some s; c.js <- Some s;
    hook_session c s;
    Mutex.protect frames_lock (fun () -> f.child <- Some c; c.up <- Some f);
    (* (its page closed as its script asked: closed too, mynos-lqqb) *)
    if l.closed then close_page c;
    f.started <- false;
    [ string_of_int s.Scripts.sid; "about:blank"; string_of_int f.fw; string_of_int f.fh ]
    end
  | _ -> []

let () = realm_frame_ref := realm_frame

(* an iframe's window, for its parent's script: the context of its page,
   if a realm of the parent's runtime (a same-origin page's); else nothing
   (the script then has a proxy, which carries postMessage) *)
let frame_window l (ps : Scripts.session) (node : Dom.node) =
  let l = page_of_node l node in
  if debug then trace "frameWindow: iframe %d, in %s, known %b" node.Dom.id l.response.url (Hashtbl.mem l.frames node.Dom.id);
  match Hashtbl.find_opt l.frames node.Dom.id with
  | None -> []
  | Some f ->
    match Mutex.protect frames_lock (fun () -> f.child) with
    | Some { js = Some s; _ } when (not s.Scripts.closed) && s.realm_of >= 0 && s.cx.Js.id >= 0 ->
      [ "ctx"; string_of_int s.cx.Js.id ]
    | Some ({ js = None; scripts_done = true; _ } as c) when origin_of c = ps.Scripts.origin && ps.origin <> "null" ->
      (* a same-origin page with no scripts: its realm made now, in the
         parent's runtime (the parent's script runs the prelude in it), at
         its iframe's size in the parent's layout as it is now (an iframe
         its script just made and sized) *)
      let page, _ = ps.Scripts.layout () in
      (match Layout.frame_size page f.felement with
       | Some (w, h) when w > 0 && h > 0 -> f.fw <- w; f.fh <- h
       | _ -> ());
      let s = Scripts.realm_session ~parent:ps ~url:c.response.url ~width:f.fw ~height:f.fh c.doc in
      s.Scripts.dom.sandbox <- c.sandbox;
      c.session <- Some s; c.js <- Some s;
      hook_session c s;
      (* (attached already without it: again, its layout's hooks and its
         page loop, which runs its timers, its frames, its tasks) *)
      c.attached <- false;
      if l.closed || c.closed then Scripts.close s;
      [ "new"; string_of_int s.Scripts.sid; c.response.url; string_of_int f.fw; string_of_int f.fh ]
    | _ -> []

let () = frame_window_ref := frame_window

(* the HTML Standard's "update the rendering", for a page's frames (its
   scripts', before their animation frame callbacks): each frame's
   viewport its iframe's box in the page's layout as it is now; one that
   changed, its new size given, the contexts of those in the page's agent
   returned (the prelude runs their resize steps and their media queries'
   report now, as the same rendering update does); another agent's, its
   resize steps by its own thread. The page's last layout, not a new one:
   a layout forced in each animation frame of a page with frames cost up
   to 90 ms there (Gmail's Compose); a change by this frame's scripts is
   seen at the next one *)
let frame_views l (ss : Scripts.session) () =
  if Hashtbl.length l.frames = 0 then []
  else begin
    let page = match l.last with Some p -> p | None -> fst (ss.Scripts.layout ()) in
    Hashtbl.fold (fun _ f acc ->
        match Mutex.protect frames_lock (fun () -> f.child) with
        | Some { session = Some cs; _ } when not cs.Scripts.closed ->
          (match Layout.frame_size page f.felement with
           | Some (w, h) when w > 0 && h > 0 && (w, h) <> cs.Scripts.view ->
             if debug then trace "frame %s: its viewport %dx%d -> %dx%d (its parent's rendering)" (match f.child with Some c -> c.response.url | None -> "") (fst cs.view) (snd cs.view) w h;
             cs.view <- (w, h); f.fw <- w; f.fh <- h;
             if cs.realm_of >= 0 && cs.cx.Js.id >= 0 then string_of_int cs.cx.Js.id :: acc
             else (Scripts.post cs (fun () -> Scripts.resized cs); acc)
           | _ -> acc)
        | _ -> acc) l.frames []
  end

let () = frame_views_ref := frame_views

(* the HTML Standard's windows of a tab, for a page's scripts (a
   cross-origin window's proxy, a message's source): the top's, or a
   frame's (its navigable: its window stays one while it navigates) *)
type nav = Top_nav of loaded | Frame_nav of frame
let child_of f = Mutex.protect frames_lock (fun () -> f.child)
let rec top_page l = match l.up with Some f -> top_page f.fpage | None -> l
let nav_of_page l = match l.up with Some f -> Frame_nav f | None -> Top_nav l
(* (a frame's page: the one shown, else the one loading, its head's
   scripts running before the window was given it) *)
let page_of_nav = function
  | Top_nav l -> Some l
  | Frame_nav f ->
    match child_of f with
    | Some c -> Some c
    | None -> (match f.newest with Some c when not c.closed -> Some c | _ -> None)
let nav_id = function Top_nav _ -> "top" | Frame_nav f -> "nav:" ^ string_of_int f.nav
(* a frame of the tab, by its number, or by its iframe (a node's handle) *)
let rec find_frame l p =
  Hashtbl.fold (fun _ f acc -> match acc with
      | Some _ -> acc
      | None -> if p f then Some f else Option.bind (child_of f) (fun c -> find_frame c p)) l.frames None
(* a document's document-tree child navigables, in tree order: its
   iframes' (None: one not met yet, no navigable of Ariadne's) *)
let child_navs l =
  let out = ref [] in
  Dom.iter (fun n -> if Dom.is_html n "iframe" then out := Hashtbl.find_opt l.frames n.Dom.id :: !out) l.doc;
  List.rev !out

let pref p x = String.starts_with ~prefix:p x
let after p x = String.sub x (String.length p) (String.length x - String.length p)
(* a window, as a page's script names it: "self", "parent", "top", "frame:"
   an iframe's handle (its node's number), "nav:" a navigable's number *)
let resolve_window l w =
  let top = top_page l in
  match w with
  | "self" -> Some (nav_of_page l)
  | "top" -> Some (Top_nav top)
  | "parent" -> Some (match l.up with Some f -> nav_of_page f.fpage | None -> Top_nav l)
  | _ when pref "nav:" w ->
    Option.map (fun f -> Frame_nav f) (find_frame top (fun f -> string_of_int f.nav = after "nav:" w))
  | _ when pref "frame:" w ->
    Option.map (fun f -> Frame_nav f) (find_frame top (fun f -> string_of_int f.felement.Dom.id = after "frame:" w))
  | _ -> None
let window_target w = w = "parent" || w = "top" || pref "frame:" w || pref "nav:" w

let window_step l w step =
  let top = top_page l in
  let start = resolve_window l w in
  let answer n =
    let ctx = match page_of_nav n with
      | Some { js = Some s; _ } when not s.Scripts.closed && s.cx.Js.id >= 0 -> string_of_int s.cx.Js.id
      | _ -> "-1" in
    [ nav_id n; ctx ] in
  match start with
  | None -> []
  | Some n ->
    match step with
    | "" -> answer n
    | "top" -> answer (Top_nav top)
    | "parent" -> answer (match n with Frame_nav f -> nav_of_page f.fpage | Top_nav _ -> n)
    | "length" ->
      (match page_of_nav n with Some p -> [ string_of_int (List.length (child_navs p)) ] | None -> [ "0" ])
    | _ when pref "child:" step ->
      (match page_of_nav n, int_of_string_opt (after "child:" step) with
       | Some p, Some i when i >= 0 ->
         (match List.nth_opt (child_navs p) i with Some (Some f) -> answer (Frame_nav f) | _ -> [])
       | _ -> [])
    | _ when pref "name:" step ->
      (* the document-tree child navigable target name property set: the
         first child navigable of that target name (its iframe's name),
         only if its active document is same origin with this window's *)
      let name = after "name:" step in
      (match page_of_nav n with
       | Some p ->
         (match List.find_opt (function Some f -> Dom.attr f.felement "name" = Some name | None -> false) (child_navs p) with
          | Some (Some f) ->
            let same = match page_of_nav (Frame_nav f) with Some c -> origin_of c = origin_of p | None -> true in
            if same && origin_of p <> "null" then answer (Frame_nav f) else []
          | _ -> [])
       | None -> [])
    | _ -> []

let () = window_step_ref := window_step

(* messages between the windows of a tab (each page a context of its own,
   or a realm of its parent's): a page's to another window it named
   (resolve_window), delivered where its target origin allows; its source
   the sender's window (its navigable's id) *)
let route_windows top =
  let allowed target_origin receiver =
    let ok = target_origin = "*" || target_origin = "/" || serialized_origin target_origin = origin_of receiver in
    if not ok then trace "message dropped: for %s, the receiver is %s" target_origin (origin_of receiver);
    ok in
  let rec pages l acc = Hashtbl.fold (fun _ f acc -> match child_of f with Some c -> pages c acc | None -> acc) l.frames (l :: acc) in
  List.iter (fun l ->
      match l.session with
      | Some ss when List.exists (fun (t, _, _) -> window_target t) ss.Scripts.dom.outbox ->
        let mine, rest = List.partition (fun (t, _, _) -> window_target t) ss.dom.outbox in
        ss.dom.outbox <- rest;
        let source = nav_id (nav_of_page l) in
        List.iter (fun (t, data, o) ->
            match Option.bind (resolve_window l t) page_of_nav with
            | Some r when allowed o r ->
              (match r.session with
               | Some rs when not rs.Scripts.closed ->
                 trace "message from %s to %s: %s" l.response.url r.response.url data;
                 Scripts.message rs ~data ~origin:(origin_of l) ~source
               | _ -> ())
            | _ -> ()) (List.rev mine)
      | _ -> ()) (pages top [])

(* an iframe's frame (the tree held): made, and loaded, when first met;
   loaded again when its attributes ask for something else *)
let frame_of l (node : Dom.node) =
  let asked = frame_source l node in
  match Hashtbl.find_opt l.frames node.Dom.id with
  | Some f ->
    (* (navigated: its new document's load the window's to fire, an
       about:blank's too) *)
    let set = Dom_api.iframe_src_set_take node.Dom.id in
    if f.asked <> asked || (set && asked <> Blank) then
      (Dom_api.iframe_navigated node.Dom.id; f.asked <- asked; f.current <- asked; start_frame f)
    else if set then begin
      (* (about:blank asked again: its document kept, what a script wrote
         into it at once there, as browsers' about:blank navigation, which
         completes at once; its load event fired again, by the window) *)
      Dom_api.iframe_navigated node.Dom.id;
      Option.iter (fun c -> c.load_sent <- false) (Mutex.protect frames_lock (fun () -> f.child))
    end;
    f
  | None ->
    ignore (Dom_api.iframe_src_set_take node.Dom.id);
    let f = { nav = new_nav (); newest = None; asked; current = asked; fbase = l.base; gen = 0; child = None; started = false;
              fscroll = 0; fw = 300; fh = 150; fsized = None; fpage = l; felement = node } in
    Hashtbl.replace l.frames node.Dom.id f;
    start_frame f;
    f

(* the frame of a page (or of its frames') named [name] (its iframe's name
   attribute): a target's navigable (the HTML Standard's rules for
   choosing a navigable, among the tab's frames; the tree held); one whose
   iframe is still in its document (taken out, and another of its name put
   in, by one script: not yet forgotten by frames_tick). The one put in is
   not yet met either: found in the document, its frame made now (none
   found, the navigation opened a tab for it) *)
let rec frame_named l name =
  let rec connected (n : Dom.node) = n == l.doc || (match n.parent, n.host with
      | Some p, _ -> connected p
      | None, Some h -> connected h
      | None, None -> false) in
  let met = Hashtbl.fold (fun _ f acc ->
      match acc with
      | Some _ -> acc
      | None ->
        if not (connected f.felement) then None
        else if Dom.attr f.felement "name" = Some name then Some f
        else match Mutex.protect frames_lock (fun () -> f.child) with
          | Some c -> frame_named c name
          | None -> None) l.frames None in
  match met with
  | Some _ -> met
  | None -> Option.map (frame_of l) (Dom.find (fun n -> Dom.is_html n "iframe" && Dom.attr n "name" = Some name) l.doc)

(* a form's target: its submitter's formtarget, its own target, else the
   base element's *)
let form_target ?submitter (form : Dom.node) (doc : Dom.node) =
  let t = match Option.bind submitter (fun b -> Dom.attr b "formtarget"), Dom.attr form "target" with
    | Some t, _ | None, Some t -> Some t
    | None, None -> Option.bind (Dom.find (fun n -> Dom.is_html n "base" && Dom.attr n "target" <> None) doc) (fun b -> Dom.attr b "target") in
  String.trim (Option.value t ~default:"")

(* an element's width in the page's last layout (sizes=auto) *)
let laid_width l (n : Dom.node) =
  List.find_map (fun kept -> Option.bind kept (fun (_, idx) ->
      Option.map (fun (r : Layout.rect) () -> r.rw) (Layout.element_box ~laid:true idx n))) [ l.lazy_index; l.view_index ]

(* the HTML Standard's images: each img with a src (or srcset) fetches
   its picture whether it is drawn or not, in the document or not (one a
   script made: Dom_api's images_watched); once it is in, or failed, its
   load or error event; an img given another source asks again. Those of
   the document delay its window's load event (true: none waits). Past
   max_pics a page's pictures are not fetched, nor waited for. The tree
   held *)
let rec in_document l (n : Dom.node) = n == l.doc || (match n.parent with Some p -> in_document l p | None -> false)

(* (a document without scripts too: its load waits for its imgs as any
   document's does, which settle with no event to fire; a session made for
   it later, by another document's script, finds them settled: their
   events not fired late, after its parent's load) *)
let images_tick l =
  (* (a frame without scripts: its imgs once its size is known, its
     parent laid out, for its sources' choice) *)
  if l.session = None && (match l.up with Some f -> frame_view f = None | None -> false) then true else
    let session = l.session in
    (* an img's picture asked for *)
    let request ?(env = false) (node : Dom.node) url =
      Hashtbl.remove l.lazy_imgs node.id;
      (* (enqueue takes pics_lock itself: after it) *)
      let fresh = ref false in
      let fetched = url = "" || Mutex.protect pics_lock (fun () ->
          if Hashtbl.mem l.pics url then true
          else if Hashtbl.length l.pics >= max_pics then false
          else (img_policy l node url; fresh := register l url; true)) in
      if !fresh then enqueue (Fetch (l, url));
      if fetched then Hashtbl.replace l.imgs node.id { inode = node; iurl = url; isettled = false; ienv = env }
      else Hashtbl.remove l.imgs node.id in
    (* the HTML Standard's lazy loading: a loading=lazy img (scripts on),
       its picture asked for once its box comes within a margin of the
       viewport (1250 px, as Chrome's); one not rendered, never, nor one
       out of the document (a script's new Image(): it intersects
       nothing). Not waited for by the load event *)
    let is_lazy (node : Dom.node) =
      (match Dom.attr node "loading" with Some v -> String.lowercase_ascii v = "lazy" | None -> false)
      (* (scripting disabled: the Standard's "will lazy load", false; no
         scripts here, the picture fetched as the page's others) *)
      && (match session with Some s -> not (List.mem "scripts" s.Scripts.dom.sandbox) | None -> false) in
    (* the HTML Standard's list of available images (updating the image
       data, step 6, before lazy loading): a picture this document has, by
       URL and CORS mode (the key): the img has it at once, lazy or not
       (the pictures' cache, other pages', not: the list is the
       document's) *)
    let available url = Mutex.protect pics_lock (fun () ->
        match Hashtbl.find_opt l.pics url with Some (Some _) -> true | _ -> false) in
    (* (from the last layout the window made, and the scroll it gave: never
       a layout here, which the window's frame would wait for) *)
    let index node = match session with
      | Some s -> let sx, sy = s.Scripts.scroll in in_view_index l ~sx ~sy node
      | None -> None in
    (* (only from a layout of the tree as it is: the Standard decides at
       "update the rendering", after the scripts' changes, an img a script
       hid at once never rendered) *)
    let near (node : Dom.node) =
      match session with
      | None -> false
      | Some s ->
      l.last_version = s.Scripts.dom.version &&
      match Option.bind (index node) (fun idx -> Layout.element_box idx node) with
      | None -> false
      | Some r ->
        let x = r.rx and y = r.ry and w = r.rw and h = r.rh in
        let sx, sy = s.scroll and vw, vh = s.view in
        let m = 1250 in
        y + h >= sy - m && y <= sy + vh + m && x + w >= sx - m && x <= sx + vw + m
        (* (and within the clip of its scroll containers, the same margin
           around it: the Standard's lazy load scroll margin, the
           observer's scrollMargin; an img a negative margin takes out of
           an overflow: hidden box, never) *)
        && (match Option.bind (index node) (fun idx -> Layout.element_clip idx node) with
            | None -> true
            (* (a side open: max_int, min_int; no sum past them) *)
            | Some (x0, y0, x1, y1) -> y + h + m >= y0 && y - m <= y1 && x + w + m >= x0 && x - m <= x1) in
    (* (relevant mutations, Dom_api's: update the image data again, as if
       new; an attribute set to the value it had changes no version) *)
    let restart = match session with
      | Some s -> let r = Hashtbl.copy s.Scripts.dom.images_restart in Hashtbl.reset s.dom.images_restart; r
      | None -> Hashtbl.create 1 in
    let version = match session with Some s -> s.Scripts.dom.version | None -> -1 in
    let vw, vh = img_view l in
    (* (another viewport: the sources chosen again; one the img had shown,
       settled, replaced only by a picture that comes) *)
    let env_changed = (vw, vh) <> l.imgs_view && l.imgs_view <> (0, 0) in
    (* (looked at again when the scripts or the parser changed the tree,
       as links_tick: a frame's imgs the parser adds after its first look,
       else its load did not wait for them) *)
    let ins = Atomic.get Treebuilder.document_insertions in
    if version <> l.imgs_version || ins <> l.imgs_ins || Hashtbl.length restart > 0 || (vw, vh) <> l.imgs_view then begin
      l.imgs_version <- version; l.imgs_ins <- ins; l.imgs_view <- (vw, vh);
      let seen = Hashtbl.create 16 in
      let consider (node : Dom.node) =
        if Dom.is_html node "img" && not (Hashtbl.mem seen node.id) then begin
          Hashtbl.replace seen node.id ();
          let url = match Layout.img_source ~vw ~vh ?width:(laid_width l node) node with Some src -> resolve_pic l src | None -> "" in
          if Hashtbl.mem restart node.id then Hashtbl.remove l.imgs node.id;
          match Hashtbl.find_opt l.imgs node.id with
          | Some r when r.iurl = url -> ()
          | Some r when env_changed && r.isettled && url <> "" -> request ~env:true node url
          | _ when Dom.attr node "src" = None && Dom.attr node "srcset" = None ->
            Hashtbl.remove l.imgs node.id; Hashtbl.remove l.lazy_imgs node.id
          | _ when url <> "" && is_lazy node && not (available url) -> Hashtbl.replace l.lazy_imgs node.id (node, url)
          | _ -> request node url
        end in
      Dom.iter consider l.doc;
      Option.iter (fun (s : Scripts.session) -> Hashtbl.iter (fun _ n -> consider n) s.dom.images_watched) session;
      (* imgs gone (from the tree, unwatched): forgotten *)
      let gone = Hashtbl.fold (fun id _ acc -> if Hashtbl.mem seen id then acc else id :: acc) l.imgs [] in
      List.iter (Hashtbl.remove l.imgs) gone;
      let gone = Hashtbl.fold (fun id _ acc -> if Hashtbl.mem seen id then acc else id :: acc) l.lazy_imgs [] in
      List.iter (Hashtbl.remove l.lazy_imgs) gone
    end;
    (* lazy ones come near (a scroll, a layout) *)
    if Hashtbl.length l.lazy_imgs > 0 then begin
      (* (one moved to another document, by that document's scripts: its
         own lazy loading there, not this page's) *)
      let moved = Hashtbl.fold (fun id ((n : Dom.node), _) acc ->
          match Dom.node_document n with Some d when d != l.doc -> id :: acc | _ -> acc) l.lazy_imgs [] in
      List.iter (Hashtbl.remove l.lazy_imgs) moved;
      let come = Hashtbl.fold (fun _ (n, u) acc -> if near n then (n, u) :: acc else acc) l.lazy_imgs [] in
      List.iter (fun (n, u) -> request n u) come
    end;
    let settled = ref [] and waiting = ref false in
    Hashtbl.iter (fun _ r ->
        if not r.isettled then begin
          let over, ok = if r.iurl = "" then (true, false) else Mutex.protect pics_lock (fun () ->
              (Hashtbl.mem l.ended r.iurl, match Hashtbl.find_opt l.pics r.iurl with Some (Some _) -> true | _ -> false)) in
          if over then begin
            r.isettled <- true;
            if ok || not r.ienv then settled := (r.inode, ok) :: !settled
          end
          (* (a loading=lazy one never delays the load event, asked for or
             not: the HTML Standard's "delay load event", scripts on) *)
          else if in_document l r.inode && not (is_lazy r.inode) then waiting := true
        end) l.imgs;
    (* a watched img settled: no longer watched (asked again if its src changes) *)
    (match session with
     | Some s ->
       List.iter (fun ((n : Dom.node), _) -> Hashtbl.remove s.dom.images_watched n.id) !settled;
       let l' = List.rev !settled in if l' <> [] then Scripts.post s (fun () -> Scripts.loads_done s l')
     | None -> ());
    (* Resource Timing's "css" entries: the pictures no img asked for
       (backgrounds), the page's web fonts, once fetched *)
    let mine = Hashtbl.create 16 in
    Hashtbl.iter (fun _ r -> Hashtbl.replace mine r.iurl ()) l.imgs;
    let css = Mutex.protect pics_lock (fun () ->
        Hashtbl.fold (fun u () acc ->
            if String.starts_with ~prefix:"data:" u || Hashtbl.mem l.reported u || Hashtbl.mem mine u then acc else u :: acc) l.ended []) in
    let fonts = List.concat_map (fun (sh : Style.sheet) ->
        List.concat_map (fun (f : Style.font_face) -> List.map fst f.ff_src) sh.faces) l.sheets
                |> List.filter (fun u -> not (Hashtbl.mem l.reported u) && Loader.timing u <> None) in
    let css = List.sort_uniq compare (css @ fonts) in
    List.iter (fun u -> Hashtbl.replace l.reported u ()) css;
    Hashtbl.iter (fun u () -> Hashtbl.replace l.reported u ()) mine;
    (match session with Some s when css <> [] -> Scripts.post s (fun () -> Scripts.css_loads s css) | _ -> ());
    not !waiting

(* the HTML Standard's stylesheet links: once a link's sheet (and its
   imports) is in, its load event; not fetched (a network error, an error
   status), its error event; a link given another href asks again. A
   <style>'s too, once its sheet is parsed and its imports in (its text
   changed: a new sheet, another load event). Those being fetched delay
   the window's load event (true: none waits) *)
let links_tick l =
  match l.session with
  | None -> true
  | Some s ->
    (* (looked at again when the scripts or the parser changed the tree:
       the links the parser adds after the first look, while it parses) *)
    let ins = Atomic.get Treebuilder.document_insertions in
    if s.Scripts.dom.version <> l.links_version || ins <> l.links_ins then begin
      l.links_version <- s.dom.version; l.links_ins <- ins;
      let seen = Hashtbl.create 8 in
      Dom.iter (fun (n : Dom.node) ->
          if Dom.is_html n "link" || Dom.is_html n "style" then
            (* (a <style>'s own text: a new one, a new sheet and another load
               event; not the text its scripts' CSSOM changes made, which
               is the same sheet: by it, each insertRule gave another load
               event, a library's onload inserted its 70 @keyframes again,
               bsky.app's sheet grew to 3 MB, 20 000 rules in a minute;
               Chrome's has 411) *)
            let src = if Dom.is_html n "style" then Some (Style.Inline_sheet (Dom.text_content n, Dom.attr n "media"))
              else Option.map (function Style.Linked_text (h, m, _) -> Style.Linked (h, m) | x -> x)
                  (List.find_opt (fun _ -> true) (Style.sources_of_link n)) in
            match src with
            | None -> ()
            | Some src ->
              Hashtbl.replace seen n.id ();
              let key, url = match src with
                | Style.Linked (h, _) -> (Some (source_key src), Url.resolve l.css.sheet_base h)
                | Style.Linked_text (h, _, _) -> (None, Url.resolve l.css.sheet_base h)
                | Style.Inline_sheet _ -> (Some (source_key src), "") in
              match Hashtbl.find_opt l.links n.id with
              | Some r when r.lkey = key && r.lurl = url -> ()
              | _ -> Hashtbl.replace l.links n.id { lnode = n; lkey = key; lurl = url; lsettled = false }) l.doc;
      let gone = Hashtbl.fold (fun id _ acc -> if Hashtbl.mem seen id then acc else id :: acc) l.links [] in
      List.iter (Hashtbl.remove l.links) gone
    end;
    let settled = ref [] and waiting = ref false in
    Hashtbl.iter (fun _ r ->
        if not r.lsettled then
          match r.lkey with
          | None -> r.lsettled <- true; settled := (r.lnode, true) :: !settled
          (* (a <style> without @imports: no critical subresources, its
             sheet parsed at once as far as its scripts see: settled now,
             the cascade parsing it when it next looks) *)
          | Some _ when r.lurl = "" && (match Style.source_of_style r.lnode with
              | Style.Inline_sheet (t, _) -> not (Style.has_imports t) | _ -> true) ->
            r.lsettled <- true; settled := (r.lnode, true) :: !settled
          | Some k ->
            let over, fetching, ok = Mutex.protect sheets_lock (fun () ->
                (Hashtbl.mem l.css.parsed k, Hashtbl.mem l.css.fetching k, r.lurl = "" || Hashtbl.mem css_texts r.lurl)) in
            if over then (r.lsettled <- true; settled := (r.lnode, ok) :: !settled)
            else begin
              (* (fetched whether or not the page is drawn: a frame kept
                 hidden till its sheets are in, CryptPad's) *)
              if not fetching then
                (if Dom.is_html r.lnode "style" then
                   (match Style.source_of_style r.lnode with
                    | Style.Inline_sheet (t, media) -> start_style l.css k t media
                    | _ -> ())
                 else match Style.sources_of_link r.lnode with
                   | Style.Linked (h, media) :: _ -> start_sheet l.css k h media
                   | _ -> ());
              waiting := true
            end) l.links;
    (let l' = List.rev !settled in if l' <> [] then Scripts.post s (fun () -> Scripts.loads_done s l'));
    not !waiting

(* an img's state as its scripts see it: complete, its natural size *)
(* (a same-origin frame's scripts share its parent's: the page whose
   document the img is in, a frame's; one out of any, [l]) *)
let rec page_with l (d : Dom.node) =
  if l.doc == d then Some l
  else Hashtbl.fold (fun _ f acc -> match acc with
      | Some _ -> acc
      | None -> Option.bind (Mutex.protect frames_lock (fun () -> f.child)) (fun c -> page_with c d)) l.frames None

let image_state l (n : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let l = Option.value (page_with l (root n)) ~default:l in
  let vw, vh = img_view l in
  match Layout.img_choice ~vw ~vh ?width:(laid_width l n) n with
  | None -> [ "1"; "0"; "0"; "" ]   (* no source: complete, broken *)
  | Some (src, density) ->
    let u = resolve_pic l src in
    (* (currentSrc: the URL, not its CORS mode) *)
    let cur = snd (Layout.pic_request u) in
    (* a picture of no size of its own (an SVG without width, height):
       the default object size, 300 x 150; else its own, over the
       candidate's density *)
    let sized (p : pic) =
      (* (the density-corrected natural dimensions; those it lacks, the
         default sizing's: an SVG's viewBox alone, 300 wide) *)
      let w, h = Layout.natural_concrete (Layout.natural_corrected density p.nat) in
      [ "1"; string_of_int w; string_of_int h; cur ] in
    Mutex.protect pics_lock (fun () ->
        match Hashtbl.find_opt l.pics u with
        | Some (Some p) -> sized p
        | _ when Hashtbl.mem l.ended u -> [ "1"; "0"; "0"; cur ]
        | _ -> match Hashtbl.find_opt cache u with Some p -> sized p | None -> [ "0"; "0"; "0"; cur ])

(* a page shown (the window's, or a frame's): its scripts' layout is the
   window's, at the size it is shown; their timers; its pictures *)
(* the scripts' layout and styles: the window's, at [size] ([before]
   each time: what makes it stale besides the scripts' changes) *)
let share_layout l (s : Scripts.session) ~size ~before =
  (* the scripts' own layout before took their changes (Dom_api's dirt):
     the window's styles, made before, may not have seen them: made again
     (mynos-ea9s) *)
  if s.Scripts.dom.loading_restyled then begin
    s.dom.loading_restyled <- false; l.styled <- None; l.laid <- None
  end;
  s.laid <- None; s.laid_scrolled <- None;
  s.resample <- (fun ns ->
      List.iter (fun (n : Dom.node) -> Hashtbl.replace l.anim_dirt n.id n) ns;
      l.restyle <- true; l.laid <- None);
  let seen = ref s.Scripts.dom.version in
  (* the styles alone (offsetParent, most of getComputedStyle): no layout *)
  s.styles <- Some (fun () ->
      before ();
      if s.dom.version <> !seen then (seen := s.dom.version; l.laid <- None; l.restyle <- true);
      let width, height = size () in
      restyle_at l ~width ~height);
  (* the pictures arrived since (fonts: refresh): a script's layout is
     made again with them (its window's waits up to a second) *)
  s.fresh <- (fun () -> Mutex.protect pics_lock (fun () -> l.sized) + 1_000_000 * l.scroll_gen);
  s.layout <- (fun () ->
      Layout.timed "share before" before;
      if s.dom.version <> !seen then (seen := s.dom.version; l.laid <- None; l.restyle <- true);
      if Mutex.protect pics_lock (fun () -> l.sized) <> l.laid_sized then l.laid <- None;
      let width, height = size () in
      let page = layout_at l ~width ~height in
      (page, match l.styled with
        | Some (_, st) -> st
        | None -> Style.compute ~width ~height l.sheets l.doc))

let () = share_layout_ref := share_layout

let attach l ~width ~height =
  l.attached <- true;
  (match l.session with
   | Some s ->
     share_layout l s ~size:(fun () -> (width (), height ())) ~before:ignore;
     Scripts.start s
   | None -> ())

let () = image_state_ref := image_state

(* ariadne --check-media: media elements, from MyNOS (tools/run-tests.sh):
   an <audio> of a WAV the page makes (2 s, a data: URL), muted (allowed
   to play), its events in order, its metadata, a seek, its end; mediad
   plays it on the card, or silently without one *)
let media_check_page = {|<!doctype html><title>media</title><script>
const le = (v, n) => { let s = ""; for (let i = 0; i < n; i++) s += String.fromCharCode((v >>> (8 * i)) & 255); return s; };
const n = 16000;
let b = "RIFF" + le(36 + n, 4) + "WAVEfmt " + le(16, 4) + le(1, 2) + le(1, 2) + le(8000, 4) + le(8000, 4) + le(1, 2) + le(8, 2) + "data" + le(n, 4);
for (let i = 0; i < n; i++) b += String.fromCharCode(128 + Math.round(60 * Math.sin(2 * Math.PI * 440 * i / 8000)));
const log = [], a = new Audio();
const types = [a.canPlayType("audio/mpeg"), a.canPlayType("audio/ogg; codecs=opus"), a.canPlayType("video/x-nothing")];
for (const t of ["loadstart", "durationchange", "loadedmetadata", "loadeddata", "canplay", "canplaythrough", "play", "playing",
                 "pause", "seeking", "seeked", "ended", "error", "emptied", "abort", "waiting"])
  a.addEventListener(t, () => log.push(t));
let duration = null, seekedAt = null;
a.addEventListener("loadedmetadata", () => { duration = a.duration; });
a.addEventListener("seeked", () => { seekedAt = a.currentTime; });
a.addEventListener("playing", () => setTimeout(() => { a.currentTime = 1.5; }, 300), { once: true });
a.addEventListener("ended", () => {
  document.title = "done " + JSON.stringify({ types, log, duration, seeked: Math.abs(seekedAt - 1.5) < 0.25, time: a.currentTime, ended: a.ended, paused: a.paused,
    seekable: a.seekable.length ? a.seekable.end(0) : -1, error: a.error && a.error.message });
});
a.addEventListener("error", () => { document.title = "done " + JSON.stringify({ log, error: a.error.code + " " + a.error.message }); });
a.muted = true;
a.src = "data:audio/wav;base64," + btoa(b);
a.play().then(() => log.push("resolved"), e => log.push("rejected " + e.name));
</script>|}

(* and the Web Audio API: an offline graph rendered by mediad (a sine, a
   gain's ramp, a delay, a biquad, an analyser), a WAV the page makes
   decoded and resampled; each value against the formula *)
let webaudio_check_page = {|<!doctype html><title>webaudio</title><script>
const near = (a, b, e) => Math.abs(a - b) < (e || 1e-6);
(async () => {
  const r = {};
  try {
    let c = new OfflineAudioContext(1, 4800, 48000);
    const o = new OscillatorNode(c, { frequency: 440 }); o.connect(c.destination); o.start();
    let x = (await c.startRendering()).getChannelData(0);
    r.sine = near(x[100], Math.sin(2 * Math.PI * 440 * 100 / 48000));
    c = new OfflineAudioContext(1, 48000, 48000);
    const k = c.createConstantSource(), g = c.createGain();
    g.gain.setValueAtTime(0, 0); g.gain.linearRampToValueAtTime(1, 1);
    k.connect(g).connect(c.destination); k.start();
    x = (await c.startRendering()).getChannelData(0);
    r.ramp = near(x[24000], 0.5);
    c = new OfflineAudioContext(1, 4800, 48000);
    const d = new DelayNode(c, { delayTime: 0.01 }), k2 = c.createConstantSource();
    k2.connect(d).connect(c.destination); k2.start();
    x = (await c.startRendering()).getChannelData(0);
    r.delay = near(x[470], 0) && near(x[490], 1);
    c = new OfflineAudioContext(1, 256, 48000);
    const bq = new BiquadFilterNode(c, { frequency: 1000 }), imp = c.createBuffer(1, 1, 48000);
    imp.getChannelData(0)[0] = 1;
    const s = c.createBufferSource(); s.buffer = imp; s.connect(bq).connect(c.destination); s.start();
    x = (await c.startRendering()).getChannelData(0);
    { const th = Math.PI / 24, al = Math.sin(th) / (2 * Math.pow(10, 1 / 20)); r.biquad = near(x[0], (1 - Math.cos(th)) / 2 / (1 + al)); }
    c = new OfflineAudioContext(1, 8192, 48000);
    const ao = new OscillatorNode(c, { frequency: 3000 }), an = new AnalyserNode(c, { fftSize: 1024 });
    ao.connect(an); ao.start();
    await c.startRendering();
    const fd = new Float32Array(512); an.getFloatFrequencyData(fd);
    let pk = 0; for (let i = 1; i < 512; i++) if (fd[i] > fd[pk]) pk = i;
    r.analyser = pk === 64;
    const n = 8000, w = new DataView(new ArrayBuffer(44 + 2 * n)), str = (o, t) => { for (let i = 0; i < t.length; i++) w.setUint8(o + i, t.charCodeAt(i)); };
    str(0, "RIFF"); w.setUint32(4, 36 + 2 * n, true); str(8, "WAVEfmt "); w.setUint32(16, 16, true); w.setUint16(20, 1, true);
    w.setUint16(22, 1, true); w.setUint32(24, 8000, true); w.setUint32(28, 16000, true); w.setUint16(32, 2, true); w.setUint16(34, 16, true);
    str(36, "data"); w.setUint32(40, 2 * n, true);
    for (let i = 0; i < n; i++) w.setInt16(44 + 2 * i, Math.round(16000 * Math.sin(2 * Math.PI * 100 * i / 8000)), true);
    const db = await new OfflineAudioContext(1, 1, 16000).decodeAudioData(w.buffer);
    r.decode = db.numberOfChannels === 1 && db.length === 16000 && db.sampleRate === 16000 && near(db.getChannelData(0)[40], 16000 / 32768 * Math.sin(2 * Math.PI * 100 * 40 / 16000), 0.01);
    // a game's sounds, on the card (lane g records it: 1100 and 1500 Hz):
    // an effect decoded, played twice, then a beep
    // (suspended when made, running once its statechange comes: 1.2.1)
    const ac = new AudioContext();
    const made = ac.state;
    if (made === "suspended") await new Promise(res => { ac.onstatechange = res; setTimeout(res, 2000); });
    r.running = made === "suspended" && ac.state === "running";
    const m = 11025, fw = new DataView(new ArrayBuffer(44 + 2 * m)), fs = (o, t) => { for (let i = 0; i < t.length; i++) fw.setUint8(o + i, t.charCodeAt(i)); };
    fs(0, "RIFF"); fw.setUint32(4, 36 + 2 * m, true); fs(8, "WAVEfmt "); fw.setUint32(16, 16, true); fw.setUint16(20, 1, true);
    fw.setUint16(22, 1, true); fw.setUint32(24, 22050, true); fw.setUint32(28, 44100, true); fw.setUint16(32, 2, true); fw.setUint16(34, 16, true);
    fs(36, "data"); fw.setUint32(40, 2 * m, true);
    for (let i = 0; i < m; i++) fw.setInt16(44 + 2 * i, Math.round(16000 * Math.sin(2 * Math.PI * 1100 * i / 22050)), true);
    const fx = await ac.decodeAudioData(fw.buffer);
    let ends = 0;
    const t = ac.currentTime + 0.1;
    for (const at of [t, t + 0.7]) { const b = ac.createBufferSource(); b.buffer = fx; b.connect(ac.destination); b.onended = () => ends++; b.start(at); }
    const beep = new OscillatorNode(ac, { frequency: 1500 }), env = new GainNode(ac, { gain: 0.5 });
    beep.connect(env).connect(ac.destination); beep.onended = () => ends++; beep.start(t + 1.4); beep.stop(t + 1.9);
    for (let i = 0; i < 60 && ends < 3; i++) await new Promise(res => setTimeout(res, 100));
    r.effects = ends === 3;
    await ac.close();
  } catch (e) { r.error = String(e); }
  document.title = "done " + JSON.stringify(r);
})();
</script>|}

(* and a <video> (V1): lane g's test video (a quarter of a second each
   of red, green, blue and white, with a tone), as a data: URL, muted
   (allowed to play); its size and events; its pictures through a ring as
   the window's (Media_element.video_ring), each colour in its turn *)
let video_check_page url = {|<!doctype html><title>video</title><video id=v muted autoplay></video><script>
const v = document.getElementById("v"), log = [];
for (const t of ["loadedmetadata", "resize", "playing", "ended", "error"]) v.addEventListener(t, () => log.push(t));
let size = null;
v.addEventListener("loadedmetadata", () => { size = [v.videoWidth, v.videoHeight]; document.title = "meta"; });
v.addEventListener("ended", () => { document.title = "done " + JSON.stringify({ log, size, ended: v.ended, error: v.error && v.error.message }); });
v.addEventListener("error", () => { document.title = "done " + JSON.stringify({ log, error: v.error.code + " " + v.error.message }); });
v.src = "|} ^ url ^ {|";
</script>|}

let check_video () =
  match In_channel.with_open_bin (Url.home ^ "/media/video-vp9.webm") In_channel.input_all with
  | exception Sys_error _ -> None
  | bytes ->
    let l = load ~html:(video_check_page ("data:video/webm;base64," ^ Svg.base64 bytes)) "http://video.check/" in
    attach l ~width:(fun () -> 800) ~height:(fun () -> 600);
    let title () = match l.session with
      | Some s -> Scripts.with_page 0 (fun () ->
          match Scripts.eval s ~name:"check" "document.title" with Some r when r.ok -> r.value | _ -> "")
      | None -> "" in
    let rec wait p i = let t = title () in if p t || i = 0 then t else (Thread.delay 0.01; wait p (i - 1)) in
    ignore (wait (fun t -> t = "meta" || String.starts_with ~prefix:"done " t) 1000);
    (* the window's part: a ring at 64 x 48, its pictures read as shown *)
    let w = 64 and h = 48 in
    let res = Mutex.protect Dom_api.canvas_lock (fun () -> Hashtbl.fold (fun _ v _ -> Some v.Dom_api.v_res) Dom_api.videos None) in
    let ring = Option.bind res (fun r -> Media_element.video_ring r ~w ~h) in
    let runs = ref [] and last = ref 0 in
    let colour c = match c lsr 16, (c lsr 8) land 255, c land 255 with
      | r, g, b when r > 200 && g < 60 && b < 60 -> "red" | r, g, b when r < 60 && g > 200 && b < 60 -> "green"
      | r, g, b when r < 60 && g < 60 && b > 200 -> "blue" | r, g, b when r > 200 && g > 200 && b > 200 -> "white"
      | _ -> "other" in
    let t = wait (fun t ->
        (match ring with
         | Some g ->
           let seq, slot = Media_element.shown g in
           if seq <> !last && slot < Media_element.ring_slots then begin
             last := seq;
             let c = colour (Gfx.get g (w / 2) (Media.vring_rows w + slot * h + h / 2)) in
             match !runs with x :: _ when x = c -> () | _ -> runs := c :: !runs
           end
         | None -> ());
        String.starts_with ~prefix:"done " t) 1000 in
    (match l.session with Some s -> Scripts.close s | None -> ());
    let expected = {|done {"log":["loadedmetadata","playing","ended"],"size":[160,120],"ended":true,"error":null}|} in
    let ok = t = expected && List.rev !runs = [ "red"; "green"; "blue"; "white" ] in
    Printf.printf "ariadne: media: %-40s %s\n" "a <video>: its size, its pictures, end" (if ok then "ok" else "FAIL");
    if not ok then Printf.printf "ariadne: media: %s; pictures %s\n" t (String.concat " " (List.rev !runs));
    Some ok

let check_media () =
  let vok = check_video () in
  let l = load ~html:media_check_page "http://media.check/" in
  attach l ~width:(fun () -> 800) ~height:(fun () -> 600);
  let title () = match l.session with
    | Some s -> Scripts.with_page 0 (fun () ->
        match Scripts.eval s ~name:"check" "document.title" with Some r when r.ok -> r.value | _ -> "")
    | None -> "" in
  let rec wait i = let t = title () in
    if String.starts_with ~prefix:"done " t || i = 0 then t else (Thread.delay 0.1; wait (i - 1)) in
  let t = wait 300 in
  let expected = {|done {"types":["maybe","probably",""],"log":["play","waiting","loadstart","durationchange","loadedmetadata","loadeddata","canplay","playing","resolved","canplaythrough","seeking","seeked","pause","ended"],"duration":2,"seeked":true,"time":2,"ended":true,"paused":true,"seekable":2,"error":null}|} in
  let ok = t = expected in
  Printf.printf "ariadne: media: %-40s %s\n" "an <audio>: events, seek, end" (if ok then "ok" else "FAIL");
  if not ok then Printf.printf "ariadne: media: %s\n" t;
  (match l.session with Some s -> Scripts.close s | None -> ());
  (* the Web Audio API's offline graph *)
  let w = load ~html:webaudio_check_page "http://webaudio.check/" in
  attach w ~width:(fun () -> 800) ~height:(fun () -> 600);
  let wtitle () = match w.session with
    | Some s -> Scripts.with_page 0 (fun () ->
        match Scripts.eval s ~name:"check" "document.title" with Some r when r.ok -> r.value | _ -> "")
    | None -> "" in
  let rec wwait i = let t = wtitle () in
    if String.starts_with ~prefix:"done " t || i = 0 then t else (Thread.delay 0.1; wwait (i - 1)) in
  let wt = wwait 300 in
  let wexpected = {|done {"sine":true,"ramp":true,"delay":true,"biquad":true,"analyser":true,"decode":true,"running":true,"effects":true}|} in
  let wok = wt = wexpected in
  Printf.printf "ariadne: media: %-40s %s\n" "Web Audio: a graph, a decode, a game's sounds" (if wok then "ok" else "FAIL");
  if not wok then Printf.printf "ariadne: media: %s\n" wt;
  (match w.session with Some s -> Scripts.close s | None -> ());
  let ok = ok && vok <> Some false in
  print_endline (if ok && wok then "ariadne: media: all checks passed" else "ariadne: media: FAIL");
  exit (if ok && wok then 0 else 1)

(* an img's pixels for a canvas's drawImage (createPattern): at its own
   size, from a picture decoded at that size or decoded now (a
   connection to imaged of their own); width, height, RGBA bytes (as
   Dom_api.wire_of_bytes), "0" if the page may draw them and not read them
   back (HTML's origin-clean); [] if not in (or too large: 16 M pixels) *)
let canvas_images = lazy (try Some (Images.connect ()) with _ -> None)
let canvas_images_lock = Mutex.create ()
(* a picture's pixels for a script: width, height, RGBA (Dom_api.wire_of_bytes) *)
let wire_pixels (i : Gfx.image) =
  let w = i.image_width and h = i.image_height in
  let b = Buffer.create (w * h * 6) in
  let d = i.Gfx.bgra in
  for k = 0 to w * h - 1 do
    Encoding.add_utf8 b (Char.code d.[4 * k + 2]); Encoding.add_utf8 b (Char.code d.[4 * k + 1]);
    Encoding.add_utf8 b (Char.code d.[4 * k]); Encoding.add_utf8 b (Char.code d.[4 * k + 3])
  done;
  [ string_of_int w; string_of_int h; Buffer.contents b ]
(* a picture's bytes (a Blob's), decoded at its own size *)
let decode_picture data =
  Mutex.protect canvas_images_lock (fun () ->
      match Lazy.force canvas_images with
      | None -> []
      | Some images ->
        try
          let w, h = Images.size ~images data in
          if w <= 0 || h <= 0 || w * h > 16_000_000 then []
          else wire_pixels (Images.decode ~images ~width:w ~height:h data).image
        with _ -> [])
let image_pixels l (n : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let l = Option.value (page_with l (root n)) ~default:l in
  let vw, vh = img_view l in
  match Layout.img_choice ~vw ~vh ?width:(laid_width l n) n with
  | None -> []
  | Some (src, _) ->
    let u = resolve_pic l src in
    let p = Mutex.protect pics_lock (fun () ->
        match Hashtbl.find_opt l.pics u with
        | Some (Some p) -> Some p
        | _ -> Hashtbl.find_opt cache u) in
    match p with
    | None -> []
    | Some p ->
      let w, h = if p.nw <= 0 && p.nh <= 0 then (300, 150) else (p.nw, p.nh) in
      if w <= 0 || h <= 0 || w * h > 16_000_000 then []
      else
        let img = match Mutex.protect pics_lock (fun () -> List.assoc_opt (w, h) p.scaled) with
          | Some i -> Some i
          | None ->
            Mutex.protect canvas_images_lock (fun () ->
                match Lazy.force canvas_images with
                | Some images -> (try Some (Images.decode ~images ~width:w ~height:h p.data).image with _ -> None)
                | None -> None) in
        match img with
        | None -> []
        | Some i -> wire_pixels i @ [ if readable l p then "1" else "0" ]
let () = image_pixels_ref := image_pixels; decode_picture_ref := decode_picture
(* CSS animations run by the time of day *)
let () = Style.clock := Unix.gettimeofday

(* a scroll container's offsets set (a script's, the wheel's): clamped to
   its scrollable overflow as last laid out; a new layout then (true: they
   changed). One that snaps (CSS Scroll Snap) ends at a snap position: the
   nearest; [toward]: meant that way (the wheel, scrollBy), the next one there *)
let set_scroll ?(toward = false) l (n : Dom.node) x y =
  Atomic.incr Scripts.input_epoch;
  (* (the window's last layout; while loading, the scripts' own) *)
  let page = match l.last, l.js with
    | Some p, _ -> Some p
    | None, Some s -> (try let p, _, _ = Scripts.laid_out s in Some p with _ -> None)
    | None, None -> None in
  (* (a box of overflow: hidden no script scrolled yet: no scroll
     container in the layout, its scrolling area the scripts' measure of
     it; the next layout makes it one) *)
  let hidden_box () = match l.js with
    | None -> None
    | Some s ->
      (try
         let _, idx, styles = Scripts.laid_out s in
         match Style.get styles n, Layout.laid_block idx n.Dom.id with
         | Some st, Some r when st.Style.overflow_clip && (st.overflow_xy land 3 = 1 || (st.overflow_xy lsr 2) land 3 = 1) ->
           (match s.Scripts.dom.Dom_api.geometry.scroll_info n with
            | [ _; _; sw; sh; pw; ph ] ->
              let bw i = if st.border_style.(i) then int_of_float st.border_width.(i) else 0 in
              Some { Layout.snode = n; spx = r.rx + bw 3; spy = r.ry + bw 0; spw = pw; sph = ph; sext_w = sw; sext_h = sh;
                     sxs = st.scroll_x || st.overflow_xy land 3 = 1; sys = st.scroll_y || (st.overflow_xy lsr 2) land 3 = 1;
                     uxs = st.scroll_x; uys = st.scroll_y; sleft = 0; stop = 0; sbar = false }
            | _ -> None)
         | _ -> None
       with _ -> None) in
  match (match Option.bind page (fun p -> List.assoc_opt n.Dom.id p.Layout.scrollers) with
      | Some sc -> Some sc
      | None -> hidden_box ()) with
  | None -> false
  | Some sc ->
    let x = if sc.sxs then max 0 (min x (sc.sext_w - sc.spw)) else 0
    and y' = if sc.sys then max 0 (min y (sc.sext_h - sc.sph)) else 0 in
    let was = Option.value (Hashtbl.find_opt l.el_scroll n.id) ~default:(0, 0) in
    let passing = !Dom_api.scroll_kind = `Passing and toward = toward || !Dom_api.scroll_kind = `By in
    let start = match Hashtbl.find_opt l.snap_passing n.id with Some at when !Dom_api.scroll_kind <> `To -> at | _ -> was in
    if passing then Hashtbl.replace l.snap_passing n.id start else Hashtbl.remove l.snap_passing n.id;
    let x, y = match Option.bind (if passing then None else page) (fun p -> snap_at l p sc ~how:(fun ~vertical strictness port areas ->
        let from = if vertical then snd start else fst start and want = if vertical then y else x in
        if toward && want = from then
          (Some from, let a, b = Option.value (Hashtbl.find_opt l.snapped n.id) ~default:(None, None) in if vertical then b else a)
        else snap_result (Snap.settle strictness port areas ~from (if toward then Snap.Toward want else Snap.To want)))) with
      | Some ((sx, sy), on) ->
        Hashtbl.replace l.snapped n.id on;
        (Option.value sx ~default:x, Option.value sy ~default:y')
      | None -> (x, y') in
    if (x, y) = was then false
    else begin
      Hashtbl.replace l.el_scroll n.id (x, y);
      Hashtbl.replace l.scrolled n.id ();
      l.scroll_gen <- l.scroll_gen + 1;
      l.laid <- None; l.inval <- l.inval + 1;
      true
    end
let () = set_scroll_ref := (fun l n x y -> ignore (set_scroll l n x y))

(* the wheel over a scroll container. One that snaps goes a position at a
   time: its next turns, within a quarter of a second of one that did, are
   the same gesture's (a wheel's few notches would pass as many of YouTube's
   Shorts). Whether it took it, and moved. [x]: sideways (Shift and the
   wheel) *)
let wheel_can ?(x = false) (sc : Layout.scroller) d =
  if x then sc.uxs && (if d > 0 then sc.sleft < sc.sext_w - sc.spw else sc.sleft > 0)
  else sc.uys && (if d > 0 then sc.stop < sc.sext_h - sc.sph else sc.stop > 0)
let wheel_scroll ?(z = 1.) ?(x = false) l (sc : Layout.scroller) d =
  let on () = Hashtbl.find_opt l.snapped sc.snode.Dom.id in
  let before = on () in
  if before <> None && now () -. l.snap_wheel < 0.25 then `Taken
  else begin
    (* (zoomed: its offsets as laid out, CSS pixels, the wheel's too) *)
    let sc = if z = 1. then sc else match l.last with
        | Some p -> Option.value (List.assoc_opt sc.snode.Dom.id p.Layout.scrollers) ~default:sc
        | None -> sc in
    let moved = if x then set_scroll ~toward:true l sc.snode (sc.sleft + unzoom z d) sc.stop
      else set_scroll ~toward:true l sc.snode sc.sleft (sc.stop + unzoom z d) in
    if moved && on () <> before then l.snap_wheel <- now ();
    if moved then `Moved else `Left
  end

(* the HTML Standard's iframes: each connected one loads once it is in the
   document (not when drawn); a frame's page, once loaded, runs (its
   timers) and its iframe's load event fires in the parent's page; an
   iframe taken out, its page closed. The tree held *)
(* the page whose document is [doc]: this one or one of its frames' (at
   any depth) *)
let rec page_of_doc l (doc : Dom.node) =
  if l.doc == doc then Some l
  else Hashtbl.fold (fun _ f acc -> match acc with
      | Some _ -> acc
      | None -> Option.bind (Mutex.protect frames_lock (fun () -> f.child)) (fun c -> page_of_doc c doc)) l.frames None

let rec frames_tick ?top l =
  let top = Option.value top ~default:l in
  (* (messages between the tab's windows: whether their frames are drawn
     or not: display none, off the view, no size) *)
  if l == top then route_windows top;
  let v = match l.session with Some s -> s.Scripts.dom.version | None -> 0 in
  if v <> l.frames_version || not l.frames_scanned then begin
    l.frames_version <- v; l.frames_scanned <- true;
    let seen = Hashtbl.create 4 in
    Dom.iter (fun n -> if Dom.is_html n "iframe" then (Hashtbl.replace seen n.Dom.id (); ignore (frame_of l n))) l.doc;
    let gone = Hashtbl.fold (fun id f acc -> if Hashtbl.mem seen id then acc else (id, f) :: acc) l.frames [] in
    List.iter (fun (id, f) ->
        Hashtbl.remove l.frames id;
        Dom_api.iframe_navigated id;
        Option.iter close_page (Mutex.protect frames_lock (fun () -> f.gen <- f.gen + 1; let c = f.child in f.child <- None; c)))
      gone
  end;
  (* the page's scripts navigating a frame through its cross-origin
     window's location (a descendant: allowed); drawn or not *)
  (match l.session with
   | Some ps when ps.Scripts.dom.target_navs <> [] ->
     let navs = List.rev ps.dom.target_navs in
     let down t = pref "frame:" t || pref "nav:" t in
     ps.dom.target_navs <- List.filter (fun (t, _) -> not (down t)) ps.dom.target_navs;
     List.iter (fun (t, u) ->
         if down t then
           match find_frame l (fun f -> t = "frame:" ^ string_of_int f.felement.Dom.id || t = "nav:" ^ string_of_int f.nav) with
           | Some f -> f.current <- Src u; start_frame f
           | None -> ()) navs
   | _ -> ());
  let all_loaded = ref true in
  Hashtbl.iter (fun _ f ->
      match Mutex.protect frames_lock (fun () -> f.child) with
      | Some c ->
        (* (a script's focus() in the frame: the keys go there; a blur
           leaves them) *)
        (match c.session with
         | Some cs ->
           (match cs.Scripts.dom.focus_request with
            | Some (Some n) -> cs.dom.focus_request <- None; key_session := Some cs; focus_page := None; frame_focus_asked := Some (cs, Some n);
              if debug then trace "focus in a frame (%s): %s, the keys go there" c.response.url (Dom.name n)
            | Some None -> cs.dom.focus_request <- None; frame_focus_asked := Some (cs, None)
            | None -> ());
           (match cs.Scripts.dom.invalid_report with
            | Some (n, m) -> cs.dom.invalid_report <- None; if m <> "" then frame_invalid_asked := Some (n, m)
            | None -> ());
           (match cs.Scripts.dom.picker_request with
            | Some n -> cs.dom.picker_request <- None; frame_picker_asked := Some (n, cs)
            | None -> ())
         | None -> ());
        if c.scripts_done && not c.attached then attach c ~width:(fun () -> f.fw) ~height:(fun () -> f.fh);
        (* its CSS animations and transitions, run as the page's are (each
           document's animations update at its window's rendering: the
           HTML Standard's "update the rendering", for every document of
           the event loop) *)
        if c.attached then anim_tick c ~left:0 ~top:f.fscroll ~view_h:(max 1 f.fh);
        frames_tick ~top c;
        (* its window's load first, then its iframe's, in the parent's page *)
        if c.window_loaded && not c.load_sent then begin
          c.load_sent <- true;
          (* (an initial about:blank's, fired at its iframe's insertion by
             the script that inserted it: not again, mynos-3a9g.58) *)
          if not (f.current = Blank && Dom_api.iframe_loaded_at_insertion f.felement.Dom.id) then
            Option.iter (fun ps -> ignore (Scripts.event ps f.felement "load")) l.session
        end;
        if not c.load_sent then all_loaded := false
      | None -> all_loaded := false) l.frames;
  (* a new layout: the scripts' IntersectionObservers look again (the
     Standard's "update the rendering"; by the page's thread) *)
  if l.relaid then begin
    l.relaid <- false;
    Option.iter (fun s -> Scripts.post s (fun () -> Scripts.relaid s)) l.session
  end;
  (* the window's load, once its frames have loaded, and its pictures *)
  (* (a failure there logged: the browser stays) *)
  let guarded name f = try f l with e -> trace "%s: %s" name (Printexc.to_string e); true in
  (* (links' sheets fetched and their events fired while the page still
     parses too: a sheet a script adds loads whatever the parser does) *)
  let links_in = guarded "links" links_tick in
  let pictures_in = l.scripts_done && guarded "images" images_tick && links_in in
  (* the parser's async scripts: each given to its thread once its fetch is
     in (the page shown, laid out, its lazy images looked at meanwhile);
     the load event after them all (posted after them: run after them) *)
  let asyncs_in = match l.session with
    | Some s when l.scripts_done && s.Scripts.asyncs <> [] ->
      let come, rest = List.partition (fun (ready, _) -> ready ()) s.asyncs in
      s.asyncs <- rest;
      List.iter (fun (_, run) -> Scripts.post s run) come;
      rest = []
    | _ -> true in
  (* (ARIADNE_DEBUG: what the window's load waits for, when that changes) *)
  if debug && l.scripts_done && not l.window_loaded then begin
    let frames_waiting = Hashtbl.fold (fun _ f acc -> match Mutex.protect frames_lock (fun () -> f.child) with
        | Some c when c.load_sent -> acc | Some c -> c.response.url :: acc | None -> "(not loaded)" :: acc) l.frames [] in
    let pics = Hashtbl.fold (fun _ r acc -> if r.isettled || not (in_document l r.inode) then acc else r.iurl :: acc) l.imgs [] in
    let links = Hashtbl.fold (fun _ r acc -> if r.lsettled then acc else r.lurl :: acc) l.links [] in
    let asyncs = match l.session with Some s -> List.length s.Scripts.asyncs | None -> 0 in
    let why = Printf.sprintf "%d frames (%s), %d pictures (%s), %d sheets (%s)%s"
        (List.length frames_waiting) (String.concat " " frames_waiting) (List.length pics)
        (String.concat " " (List.filteri (fun i _ -> i < 3) pics)) (List.length links) (String.concat " " links)
        (if asyncs > 0 then Printf.sprintf ", %d async scripts" asyncs else "") in
    if why <> l.load_waits then (l.load_waits <- why; trace "page %s: its load waits for %s" l.response.url why)
  end;
  if l.scripts_done && not l.window_loaded && !all_loaded && pictures_in && asyncs_in then begin
    l.window_loaded <- true;
    (* (by its thread: after its elements' load events, the window not waiting) *)
    Option.iter (fun s -> Scripts.post s (fun () -> Scripts.window_load s)) l.session
  end

(* a shown page, each frame: laid out again when pictures' sizes it waited
   for arrived (at most every second), when a sheet a script asked for
   arrived, when its scripts changed it (at show_pace: scripts that keep
   changing it, ads...) *)
(* web fonts (@font-face): fetched when a page's text first asks for them;
   each arrival a generation more: the pages laid out again *)
let fonts_gen = ref 0
(* web fonts read and drawn by fontd (doc/decisions/fontd.md), where it
   runs: a font it refuses or fails on is not read here either (that is
   what the service is for); without fontd, Ariadne's own reader *)
let fontd_client = ref None
let () =
  Fonts.web_face := (fun data ->
      let client = match !fontd_client with
        | Some c -> Some c
        | None -> (match Fontd.connect () with c -> fontd_client := Some c; Some c | exception _ -> None) in
      match client with
      | None -> None
      | Some fontd ->
        match Fontd.load ~fontd data with
        | f ->
          let advance g = if g >= 0 && g < Array.length f.Fontd.advances then f.advances.(g) else 0 in
          (* a fontd started again has forgotten the face: loaded once more *)
          let face = ref f in
          let raster g size =
            let draw () = match Fontd.glyphs ~fontd !face ~size [ g ] with
              | [ b ] -> { Ttf.left = b.Fontd.left; top = b.top; width = b.width; height = b.height; grey = b.grey }
              | _ -> Ttf.empty in
            (* (fontd gone mid-call, or restarted: the face loaded again; failing again, nothing drawn) *)
            try draw () with Ipc.Remote_error _ | Mynos.Error _ ->
              (try face := Fontd.load ~fontd data; draw () with Ipc.Remote_error _ | Mynos.Error _ -> Ttf.empty) in
          trace "fontd: a face of %d glyphs" f.glyphs;
          let ligatures = Fontd.ligatures ~fontd f in
          if Array.length ligatures > 0 then trace "fontd: %d ligature lookups" (Array.length ligatures);
          Some (Some (Ttf.of_remote ~ligatures ~upem:f.upem ~ascent:f.ascent ~descent:f.descent ~line_gap:f.line_gap
                        ~glyphs:f.glyphs ~cmap:(Fontd.glyph_index f) ~kerning:f.kerning ~advance ~raster ()))
        | exception e -> trace "fontd: refused a font: %s" (Printexc.to_string e); Some None)

let fetch_fonts () =
  List.iter (fun url ->
      ignore (Thread.create (fun () -> Loader.name_thread "fonts";
          let r = Loader.load ~dest:Loader.Font url in
          trace "font %s: %s, %d bytes" url r.Loader.status (String.length r.body);
          let t0 = now () in
          Fonts.fetched url (if Loader.ok r then r.body else "");
          trace "font %s: decoded in %.0f ms" url ((now () -. t0) *. 1000.);
          (* (the window told: a settled one ticks seldom, Gui.run ~settle) *)
          !Scripts.window_wake ~now:false) ())) (Fonts.take_wanted ());
  if Fonts.took_arrival () then incr fonts_gen

(* (what changes the styles' inputs or drops the layout: with the DOM's
   lock alone, as the scripts' changes; a layout behind, relayout_behind,
   holds it, and would else keep a layout of before, or a cascade see
   half its inputs changed) *)
let refresh l ~locked =
  if locked && l.font_gen <> !fonts_gen then begin
    (* (laid out again; the cache sees which elements' font changed) *)
    l.font_gen <- !fonts_gen; l.laid <- None;
    Option.iter (fun s -> s.Scripts.laid <- None) l.session
  end;
  (match l.laid with
   | Some (_, p) when locked && p.unsized <> [] && now () -. l.t_relayout > 1.
                      && Mutex.protect pics_lock (fun () -> l.sized) <> l.laid_sized ->
     l.t_relayout <- now (); l.laid <- None
   | _ -> ());
  if locked && Mutex.protect sheets_lock (fun () -> let a = l.css.arrived in l.css.arrived <- false; a)
  then (l.laid <- None; l.styled <- None);
  match l.session with
  | Some s when locked && s.Scripts.dom.changed ->
    if now () -. l.t_changed >= show_pace () -. 0.002 then begin
      ignore (Scripts.changed s);
      l.t_changed <- now ();
      l.laid <- None; l.restyle <- true
    end
    (* (too soon after the last: at its time) *)
    else !Scripts.window_wake ~now:false
  | _ -> ()

(* a page loaded, and its frames' pages that are (one not made yet: none
   to wait for) *)
let rec all_settled l =
  l.settled && Hashtbl.fold (fun _ f acc -> acc && match Mutex.protect frames_lock (fun () -> f.child) with
      | Some c -> all_settled c | None -> true) l.frames true

(* the CSS animations in view of a page or of its frames' *)
let rec animating l =
  l.anim_shown || Hashtbl.fold (fun _ f acc -> acc || match Mutex.protect frames_lock (fun () -> f.child) with
      | Some c -> animating c | None -> false) l.frames false

(* the window's wait for its next event (Gui.next_event): asked of displayd
   by a thread of its own, one at a time, so that the pages' threads can
   cut the wait short (Scripts.window_wake): a frame at once, or when a
   change may be shown again (show_pace) *)
(* the system's free memory, in MB (-1: not known) *)
let free_mb () = try (Mynos.stats ()).Mynos.free_pages * 4 / 1024 with _ -> -1
(* memory short: the system's free memory under ARIADNE_DISCARD_MB (256
   MB), looked at every 3 s by a thread of its own; the window then gives
   its heap back, or discards a tab (its frame's maintain). And with no
   input for 15 s, the heap grown past what the last compaction left by
   150 MB or half, and the system's free memory less than the heap (no
   more than one a minute): given back then too. OCaml's heap keeps what it has
   used, and five heavy tabs' 70-90 MB of live data were 600-800 MB of it
   (mynos-3a9g.134, mynos-h2cp): Gc.compact hands the rest to the system
   (OCaml 5's pools, through the regions' munmap), 400-500 MB at a time *)
let memory_short = Atomic.make false
let compact_due = Atomic.make false
let heap_floor = ref 0          (* the heap's MB after the last compaction *)
let last_compact = ref 0.
let discard_mb = match Option.bind (Sys.getenv_opt "ARIADNE_DISCARD_MB") int_of_string_opt with Some n -> n | None -> 256
let heap_mb () = let st = Gc.quick_stat () in (st.Gc.heap_words * (Sys.word_size / 8)) lsr 20, (st.Gc.top_heap_words * (Sys.word_size / 8)) lsr 20
let memory_log = Sys.getenv_opt "ARIADNE_MEMLOG" <> None
let memory_watch = lazy (ignore (Thread.create (fun () -> Loader.name_thread "memory watch";
    let told = ref 0. in
    while true do
      Thread.delay 3.;
      if memory_log && now () -. !told >= 30. then begin
        told := now ();
        let h, top = heap_mb () in
        Mynos.log (Printf.sprintf "ariadne memory: heap %d MB (at most %d), free %d MB\n" h top (free_mb ()))
      end;
      let f = free_mb () in
      let short = f >= 0 && f < discard_mb in
      let h, _ = heap_mb () in
      (* (not while a video plays: the pause would show. And only when the
         system has less free memory than the heap: OCaml lets a heap grow
         to about twice what is live before its collector catches up, and
         a page that keeps working (Gmail: 235 MB live, back at 550 within
         a minute) was compacted again each minute it was not touched,
         every domain stopped 1.1 s on a Pi 400 with 1.8 GB free. With
         room for the heap twice over, nothing is gained; at most one a
         minute when there is not, memory short apart) *)
      let due = now () -. !last_input >= 15. && h > !heap_floor + max 150 (!heap_floor / 2)
                && (f < 0 || f < h) && now () -. !last_compact >= 60.
                && not (Media_element.videos_playing ()) in
      Atomic.set memory_short short;
      Atomic.set compact_due due;
      if short || due then !Scripts.window_wake ~now:true
    done) ()))
let look_now = Atomic.make false and look_soon = Atomic.make false and last_look = ref 0.
let event_lock = Mutex.create () and event_asked = Condition.create ()
let asked : Display.window option ref = ref None and waiting_event = ref false
let got_event : (Display.event, exn) result option ref = ref None
let window_events () =
  let w = Waker.create () in
  Scripts.window_wake := (fun ~now -> Atomic.set (if now then look_now else look_soon) true; Waker.wake w);
  ignore (Thread.create (fun () -> Loader.name_thread "window events";
      while true do
        let win = Mutex.protect event_lock (fun () ->
            while !asked = None do Condition.wait event_asked event_lock done;
            let win = Option.get !asked in asked := None; win) in
        let r = try Ok (Display.next_event win) with e -> Error e in
        Mutex.protect event_lock (fun () -> got_event := Some r; waiting_event := false);
        Waker.wake w
      done) ());
  Gui.next_event := (fun ~timeout win ->
      Mutex.protect event_lock (fun () ->
          if not !waiting_event && !got_event = None then begin
            asked := Some win; waiting_event := true; Condition.signal event_asked
          end);
      let last = now () +. timeout in
      let rec wait () =
        match Mutex.protect event_lock (fun () -> let r = !got_event in got_event := None; r) with
        | Some (Ok e) ->
          Atomic.incr Scripts.input_epoch;
          (match e with Display.Mouse _ | Key _ | Key_up _ | Wheel _ -> last_input := now () | _ -> ());
          e
        | Some (Error e) -> raise e
        | None ->
          let t = now () in
          let soon = if Atomic.get look_now then t else if Atomic.get look_soon then !last_look +. show_pace () else infinity in
          if soon <= t || last <= t then begin
            if soon <= t then (Atomic.set look_now false; Atomic.set look_soon false; last_look := t);
            Display.Tick
          end
          else (ignore (Waker.wait w (Float.min soon last -. t)); wait ()) in
      wait ())

let offset = ref 0          (* how far the page is scrolled, as last drawn *)
(* the pointer as the page's events: the buttons, the place and whether it
   was over the page in the last frame; whether the last press's events
   were prevented (then no focus change, no text selection) *)
let last_buttons = ref 0 and last_pointer = ref (-1, -1) and pointer_inside = ref false

(* ---- the scroll containers' bars (CSS Overflow 3: a scroll container
   has a scrollbar). Only the page's own bar was drawn: a box with
   overflow auto or scroll scrolled by the wheel alone, no bar shown nor
   any other way to move it (YouTube's consent box, its buttons below its
   edge: a pointer without a wheel never reached them). Now each one
   whose content overflows it has a bar inside its edge, drawn with the
   page (in its painting: a frame kept keeps them), where the box is seen
   (not under a dialog over it); dragged or pressed, the box scrolls ---- *)
type inner_bar = { ibx : int; iby : int; ibw : int; ibh : int; bnode : Dom.node; bvert : bool;
                   btpos : int; btlen : int; bsize : int; bext : int; bother : int }
let inner_bars : inner_bar list ref = ref []
(* the bar the pointer holds: its box, vertical or not, where in the thumb it took it *)
let bar_grab : (Dom.node * bool * int) option ref = ref None
(* the view's band, the window's rows the page is drawn in *)
let view_band = ref (0, 0)
let inner_bar_w = 8
(* (a bar's being seen, kept by its box and axis with the rectangle and
   time it was found for: a hit test walks all the page's boxes, and on a
   page animated beside two bars it doubled each frame's time, 22 -> 45 ms
   on a Pi 4's bytecode, ~6 ms a hit test. Found again when the bar moves,
   when the page's boxes are not as many as then (a dialog put over it),
   or after 5 s) *)
(* (ARIADNE_STATS: the bars' own parts timed, as the painting's kinds) *)
let bar_timed : (string -> (unit -> bool) -> bool) ref = ref (fun _ f -> f ())
let bar_seen : (int * bool, (int * int * int * int * int * int) * float * bool) Hashtbl.t = Hashtbl.create 8
let bars_of (page : Layout.page) ~ox ~oy ~vy0 ~vy1 =
  let within (target : Dom.node) n =
    let rec go (x : Dom.node) = x == target || (match x.parent with Some p -> go p | None -> false) in go n in
  if Hashtbl.length bar_seen > 200 then Hashtbl.reset bar_seen;
  let t = Unix.gettimeofday () in
  List.concat_map (fun (_, (sc : Layout.scroller)) ->
      (* (scrollbar-width: none, ::-webkit-scrollbar's display: none: no bar,
         the box scrolled as before: a carousel of chips) *)
      let ys = sc.sbar && sc.uys && sc.sext_h > sc.sph and xs = sc.sbar && sc.uxs && sc.sext_w > sc.spw in
      List.filter_map (fun vert ->
          let size, ext, pos, other = if vert then (sc.sph, sc.sext_h, sc.stop, sc.sleft) else (sc.spw, sc.sext_w, sc.sleft, sc.stop) in
          if not (if vert then ys else xs) || size < 30 then None
          else begin
            let corner = if ys && xs then inner_bar_w else 0 in
            let x, y, w, h =
              if vert then (ox + sc.spx + sc.spw - inner_bar_w - 1, oy + sc.spy + 1, inner_bar_w, sc.sph - 2 - corner)
              else (ox + sc.spx + 1, oy + sc.spy + sc.sph - inner_bar_w - 1, sc.spw - 2 - corner, inner_bar_w) in
            (* (seen: the box itself, or what it holds, the top one at the
               middle of the bar's part within the view: a box taller than
               the view, its bar's middle below it) *)
            let v0 = max y vy0 and v1 = min (y + h) vy1 in
            let cx = x + w / 2 and cy = (v0 + v1) / 2 in
            let seen () =
              let key = (sc.snode.Dom.id, vert)
              and rect = (x, v0, w, v1 - v0, Array.length page.Layout.hits, Array.length page.Layout.frags) in
              match Hashtbl.find_opt bar_seen key with
              | Some (r, at, yes) when r = rect && t -. at < 5. -> yes
              | _ ->
                let yes = !bar_timed "bar hit test" (fun () ->
                    match Layout.element_at () page ~x:(cx - ox) ~y:(cy - oy) with Some n -> within sc.snode n | None -> false) in
                Hashtbl.replace bar_seen key (rect, t, yes); yes in
            if w <= 0 || h <= 0 || v1 <= v0 || not (seen ()) then None
            else
              let len = if vert then h else w in
              let tlen = min len (max 20 (len * size / ext)) in
              let tpos = (len - tlen) * (max 0 (min pos (ext - size))) / max 1 (ext - size) in
              Some { ibx = x; iby = y; ibw = w; ibh = h; bnode = sc.snode; bvert = vert; btpos = tpos; btlen = tlen;
                     bsize = size; bext = ext; bother = other }
          end) [ true; false ]) page.Layout.scrollers
let draw_bars g bars =
  List.iter (fun b ->
      Gfx.fill g b.ibx b.iby b.ibw b.ibh 0xEDF1F4;
      if b.bvert then Gfx.fill g (b.ibx + 2) (b.iby + b.btpos) (b.ibw - 4) b.btlen 0xA9B4BE
      else Gfx.fill g (b.ibx + b.btpos) (b.iby + 2) b.btlen (b.ibh - 4) 0xA9B4BE) bars
(* the bars changed since the last drawn: their rectangles, old and new
   (a frame painted where it changed paints them again) *)
let bar_changes nw old =
  let same a b = a.bnode == b.bnode && a.bvert = b.bvert && a.ibx = b.ibx && a.iby = b.iby && a.ibw = b.ibw
                 && a.ibh = b.ibh && a.btpos = b.btpos && a.btlen = b.btlen in
  let r b = (b.ibx, b.iby, b.ibw, b.ibh) in
  List.filter_map (fun b -> if List.exists (same b) old then None else Some (r b)) nw
  @ List.filter_map (fun b -> if List.exists (same b) nw then None else Some (r b)) old
(* the frame whose scripts the pointer's last move went to, where in it *)
let pointer_frame : (Scripts.session * int * int) option ref = ref None
(* the page's iframe the pointer is over, as its scripts were told *)
let pointer_iframe : Dom.node option ref = ref None
let press_prevented = ref false
let held_click : ((int * int) * (int * int) * int) option ref = ref None

let input_queue : [ `Move of int * int * int | `Down of int * int * int * int * int | `Up of int * int * int * int * int
                  | `Key of string | `KeyUp of string | `Wheel of int * int * int ] list ref = ref []
(* the wheel's turns kept back, and since when: over a page whose scripts
   are busy, where a listener may stop the scroll *)
let held_wheel : (int * float) option ref = ref None
let push_input e = if List.length !input_queue < 400 then input_queue := !input_queue @ [ e ]

(* a mask that covers all of a w x h box (a translucent fill: drawn with
   its alpha as the opacity); the last few kept, 8 MB at most *)
let full_masks : ((int * int) * Gfx.mask) list ref = ref []
let full_mask w h =
  match List.assoc_opt (w, h) !full_masks with
  | Some m -> m
  | None ->
    (* (all ink: Gfx's masks have 0 the ink, 255 the paper) *)
    let m = { Gfx.mask_width = w; mask_height = h; grey = String.make (w * h) '\000' } in
    (* (8 MB of them at most: one of a picture painted aside, a transformed
       box's, is up to 8 MB alone; eight of those were kept) *)
    let rec keep room = function
      | ((_, m) as x) :: rest when room - String.length m.Gfx.grey >= 0 -> x :: keep (room - String.length m.Gfx.grey) rest
      | _ -> [] in
    full_masks := keep (8 * 1024 * 1024) (((w, h), m) :: List.filteri (fun i _ -> i < 7) !full_masks);
    m

(* a video's native controls (the HTML Standard's: the user agent's): a
   bar over the bottom of its box, translucent, an audio's parts and the
   full screen button; shown while it is paused, and for 3 s after the
   pointer moves; a click on the picture plays or pauses it *)
let last_pointer_move = ref 0.
let last_pointer_at = ref (-1, -1)
(* the window fullscreen (a page's element is: the Fullscreen API) *)
let full_on = ref false
(* (the user's full screen: F11 on and off, Escape off; a small screen's
   page the whole of it, Gmail's Compose on a 1024 x 600 panel) *)
let user_full = ref false
let video_bar_h ~h = min h 36
let video_controls_shown node =
  (media_state node).m_paused || now () -. !last_pointer_move < 3.

let draw_video_controls g sx sy w h font node =
  if video_controls_shown node && w > 2 && h > 2 then begin
    let bh = video_bar_h ~h in
    let by = sy + h - bh in
    let x0 = max sx 0 and y0 = max by 0 in
    let x1 = min (sx + w) g.Gfx.width and y1 = min (by + bh) g.Gfx.height in
    if x1 > x0 && y1 > y0 then Gfx.draw_mask ~opacity:150 g x0 y0 (full_mask (x1 - x0) (y1 - y0)) 0x000000;
    draw_media_controls ~extra:1 g sx by w bh font 0xFFFFFF node;
    (* full screen: four corners *)
    let cx = sx + w - bh / 2 and cy = by + bh / 2 in
    List.iter (fun (dx, dy) ->
        let x = cx + dx * 7 and y = cy + dy * 5 in
        Gfx.fill g (if dx < 0 then x else x - 3) y 4 1 0xFFFFFF;
        Gfx.fill g x (if dy < 0 then y else y - 3) 1 4 0xFFFFFF) [ (-1, -1); (1, -1); (-1, 1); (1, 1) ]
  end

(* a video's cues (WebVTT's rendering, simplified: horizontal cues): each
   a box of lines, white on translucent black, the font 5% of the
   picture's height; its box size% of the width, placed by its position
   and position alignment (auto: by its text alignment); by its line: auto
   stacked up from the bottom, a line number from the top (from the
   bottom if negative), a percentage of the height and its line
   alignment; kept inside the picture *)
let draw_video_cues g ~x ~y ~w ~h (cues : Dom_api.cue_shown list) =
  let size = max 10 (h * 5 / 100) in
  let font = Fonts.get ~family:Fonts.Sans ~bold:false ~italic:false ~size in
  let lh = font.line + 2 in
  let pad = max 2 (size / 4) in
  let bottom = ref (y + h - lh / 2) in
  List.iter (fun (c : Dom_api.cue_shown) ->
      if c.c_vertical = "" && w > 20 && h > 20 then begin
        let pos_align = match c.c_position_align with
          | "auto" -> (match c.c_align with "left" | "start" -> "line-left" | "right" | "end" -> "line-right" | _ -> "center")
          | a -> a in
        let pos = match c.c_position with
          | Some p -> p
          | None -> (match c.c_align with "left" | "start" -> 0. | "right" | "end" -> 100. | _ -> 50.) in
        let max_size = match pos_align with
          | "line-left" -> 100. -. pos | "line-right" -> pos | _ -> 2. *. Float.min pos (100. -. pos) in
        let csize = Float.min c.c_size max_size in
        let left = match pos_align with
          | "line-left" -> pos | "line-right" -> pos -. csize | _ -> pos -. csize /. 2. in
        let bx = x + int_of_float (float w *. left /. 100.) and bw = max 1 (int_of_float (float w *. csize /. 100.)) in
        (* its lines: the text's, each wrapped at word boundaries *)
        let room = max 1 (bw - 2 * pad) in
        let wrap para =
          let words = String.split_on_char ' ' para in
          let lines, cur = List.fold_left (fun (acc, cur) wd ->
              let cand = if cur = "" then wd else cur ^ " " ^ wd in
              if cur <> "" && Fonts.width font cand > room then (cur :: acc, wd) else (acc, cand)) ([], "") words in
          List.rev (cur :: lines) in
        let lines = List.concat_map wrap (String.split_on_char '
' c.c_text) in
        let bh = List.length lines * lh in
        let top = match c.c_line, c.c_snap with
          | None, _ -> let t = !bottom - bh in bottom := t; t
          | Some l, true ->
            let l = int_of_float l in
            if l >= 0 then y + l * lh else y + h + (l + 1) * lh - bh
          | Some l, false ->
            let at = y + int_of_float (float h *. l /. 100.) in
            (match c.c_line_align with "center" -> at - bh / 2 | "end" -> at - bh | _ -> at) in
        let top = max y (min top (y + h - bh)) in
        List.iteri (fun i l ->
            let tw = Fonts.width font l in
            let lx = match c.c_align with
              | "left" | "start" -> bx + pad
              | "right" | "end" -> bx + bw - pad - tw
              | _ -> bx + (bw - tw) / 2 in
            let ly = top + i * lh in
            let x0 = max 0 (lx - pad) and y0 = max 0 ly in
            let x1 = min g.Gfx.width (lx + tw + pad) and y1 = min g.Gfx.height (ly + lh) in
            if l <> "" && x1 > x0 && y1 > y0 then begin
              Gfx.draw_mask ~opacity:200 g x0 y0 (full_mask (x1 - x0) (y1 - y0)) 0x000000;
              draw_string g lx (ly + 1 + font.ascent) l 0xFFFFFF font
            end) lines
      end) cues

(* the page as last painted: its pixels in the window's page box, and what
   they were painted from (the layout, the scroll, the box, the pictures,
   the fonts, the tree's version, its frames'): the same again, copied
   instead of painted (an idle page's frames, ten a second, cost a copy;
   the window's thread, which the DOM service shares the runtime with,
   free for the scripts' calls) *)
let page_painted : (Gfx.t * Obj.t list) option ref = ref None
(* the page it painted (as scrolled), for {!Layout.damage}; and the frames
   painted again only where their page changed *)
let painted_page : Layout.page option ref = ref None
(* the frame kept left a picture out: not to be reused (paint_incomplete) *)
let kept_incomplete = ref false
let frames_damaged = ref 0
(* ARIADNE_DAMAGE_CHECK: each frame painted only where it changed
   compared with one painted whole, the pixels that differ told *)
let damage_check = Sys.getenv_opt "ARIADNE_DAMAGE_CHECK" <> None
(* the videos' boxes in the last page painted (the window's coordinates,
   cut to what was seen): a new picture alone repaints just them *)
let video_rects : (int * int * int * int) list ref = ref []

(* ---- the video domain (mynos-gyzz): a video drawn 1:1 in the window is
   shown by a domain of its own, each picture as mediad shows it,
   whatever the page's scripts and painting do meanwhile (a Short on a Pi
   was choppy: the window's loop drew the pictures between them). The
   page in the video's rectangle is painted twice, its box filled black
   (lb) and white (lwh): a picture v is then lb + (lwh - lb) * v / 255
   (video_compose, gfx_stubs.c), the page's items over it, its rounded corners
   and clips included (blending is linear in what is under it). The
   window is drawn in a buffer of its own (Gui.run ~back), copied to
   displayd's pixels under Gui.present_lock, where the domain composes,
   under the same lock, and tells displayd the rectangle.
   ARIADNE_VIDEO_DOMAIN=0: the window's loop draws them, as before. ---- *)
let far_display = Display.name () <> "display"
let video_domain =
  Sys.getenv_opt "ARIADNE_VIDEO_DOMAIN" <> Some "0"
  && (match Sys.getenv_opt "MYNOS_DISPLAY" with None | Some "" | Some "display" -> true | Some _ -> false)
(* ---- displayd's shared buffers and layers (display/1 38-44, mynos-b9xa):
   where Ariadne is linked with Display_buffers (the tree's, its package's
   bytecode: LAYERS, and its native builds: NATIVE_LINKS) and its displayd has them, the window's
   content and the page's layers are drawn in displayd's own memory (on
   the Pis the display controller's elements: no copy, a scroll the
   offset changed). Elsewhere (the 2.0 package, whose runtime lacks the
   primitive; a remote display; an older displayd) everything
   is drawn as before. ARIADNE_LAYERS=0: as before too (A/B). The answer
   found at the window's first frame (layers_probe), in display_layers. ---- *)
let layers_wanted =
  Sys.getenv_opt "ARIADNE_LAYERS" <> Some "0"
  && (match Sys.getenv_opt "MYNOS_DISPLAY" with None | Some "" | Some "display" -> true | Some _ -> false)
let shared_recv () = if layers_wanted then !Display.shared_recv else None
let display_layers = Atomic.make false
let layers_probed = ref false
(* ARIADNE_PROMISE_CHECK: the frames whose promise to Gui (the page's box
   unchanged but in its parts) was broken, logged (the scroll seam on a Pi) *)
let promise_note = ref ""
(* ARIADNE_FRAME_TIMES: each frame that had the wheel, its time to the
   screen, logged with how the page's box was drawn (mynos-b9xa.6) *)
let frame_way = ref "window"
(* (the band's code: when it began and ended, its videos' part's time, Mynos.uptime: a frame's split) *)
let band_marks = [| 0.; 0.; 0.; 0. |]
let () =
  if Sys.getenv_opt "ARIADNE_FRAME_TIMES" <> None then
    let n = ref 0 in
    Gui.frame_hook := Some (fun wheeled t0 t1 ->
        incr n;
        let split = if band_marks.(1) >= t0 && band_marks.(1) <= t1 then
            Printf.sprintf "; to the band %.1f, the band %.1f (videos %.1f), then to shown %.1f ms"
              ((band_marks.(0) -. t0) *. 1000.) ((band_marks.(1) -. band_marks.(0)) *. 1000.)
              (band_marks.(2) *. 1000.) ((t1 -. band_marks.(1)) *. 1000.)
            ^ (if band_marks.(3) >= band_marks.(1) && band_marks.(3) <= t1 then
                 Printf.sprintf " (entries sent at %.1f, answered %.1f later; the call %.1f ms, back %.1f before the frame's end)"
                   ((band_marks.(3) -. band_marks.(1)) *. 1000.) ((t1 -. band_marks.(3)) *. 1000.)
                   ((snd !Gui.present_called -. fst !Gui.present_called) *. 1000.) ((t1 -. snd !Gui.present_called) *. 1000.)
               else "") else "" in
        if wheeled then Mynos.log (Printf.sprintf "ariadne: wheel frame %.1f ms (%s%s) frames %d\n" ((t1 -. t0) *. 1000.) !frame_way split !n);
        frame_way := "window")
let () =
  if Sys.getenv_opt "ARIADNE_PROMISE_CHECK" <> None then
    Gui.promise_check := Some (fun y n -> Mynos.log (Printf.sprintf "ariadne: promise broken: rows %d+%d (%s)\n" y n !promise_note))
let layers_probe (win : Display.window) =
  let why, ok = match shared_recv () with
    | None -> (if layers_wanted then "this build has no shared buffers (the 2.0 runtime's)" else "turned off (ARIADNE_LAYERS=0)"), false
    | Some recv ->
      (match Display.layer ~recv ~count:1 win ~x:0 ~y:0 ~w:0 ~h:0 ~bw:1 ~bh:1 with
       | Some l -> (try Display.layer_drop l with Ipc.Remote_error _ | Mynos.Error _ -> ()); "yes", true
       | None -> "not this display's (remote)", false
       | exception (Ipc.Remote_error _ | Mynos.Error _ | Failure _) -> "this displayd has none", false) in
  Atomic.set display_layers ok;
  if debug then Printf.eprintf "ariadne: display layers: %s\n%!" why
(* the window's layers (mynos-b9xa: the page's scrolling band, its fixed
   and sticky boxes, animated elements): made, shown, placed, dropped
   through these; None or false where displayd refuses one (out of
   elements, memory, an older displayd): the caller then paints as
   without layers *)
module Wlayer = struct
  let make ?(count = 2) ?(alpha = false) win ~x ~y ~w ~h ~bw ~bh =
    match shared_recv () with
    | Some recv when Atomic.get display_layers ->
      let refused m =
        if debug then Printf.eprintf "ariadne: a layer %dx%d (%d buffers of %dx%d) refused: %s\n%!" w h count bw bh m;
        None in
      (try Display.layer ~recv ~count ~alpha win ~x ~y ~w ~h ~bw ~bh with
       | Ipc.Remote_error (_, m) | Failure m | Invalid_argument m -> refused m
       | Mynos.Error _ -> refused "the display service")
    | _ -> None
  (* (with the frame's own show, in one present: Gui.add_entry; a refusal
     told by Gui.entries_failed, read at the next frame) *)
  let show (l : Display.layer) k ~ox ~oy ?x ?y ?w ?h () =
    let changed = match x, y, w, h with Some x, Some y, Some w, Some h -> Some (x, y, w, h) | _ -> None in
    Gui.add_entry (Display.Show_layer (l, k, ox, oy, changed)); true
  let place (l : Display.layer) ~x ~y ~w ~h = Gui.add_entry (Display.Place_layer (l, x, y, w, h)); true
  let drop (l : Display.layer) = Gui.forget_layer l; try Display.layer_drop l with Ipc.Remote_error _ | Mynos.Error _ -> ()
  (* the biggest buffer displayd gives: 16 MB, rows padded to 16 pixels *)
  let max_rows w = (16 lsl 20) / (4 * ((w + 15) land lnot 15))
end

(* ---- the page's scrolling band (mynos-b9xa.3): where displayd has
   layers, the page's box is a layer of its own over the window, its
   buffers a band of the page taller than the view (up to three views); a
   scroll within the band is the layer's offset changed, nothing painted
   (the box was painted whole at each step of a scroll: 13+ ms on a Pi).
   A change of the page: its rectangles painted into the buffer not shown,
   then shown; the band moved or the page another: the band painted whole.
   The two buffers kept alike (bvalid: a buffer that holds what the shown
   one does). Its fixed and sticky boxes are left out of the band: each
   (overlapping ones as one) is a small layer over it, the page painted
   whole in its rectangle (what is under them too, so the order holds),
   again at each scroll. Not used (the layers hidden, the box painted in
   the window as before) while anything is drawn over the page (a menu,
   a list, find, a caret...), on pages with frames or videos (painted in
   the window's own pixels), or where fixed and sticky boxes cover much of
   the view. ---- *)
type band = { bl : Display.layer; bbw : int; bbh : int; mutable bk : int; bvalid : bool array;
              mutable bbase : int; mutable boy : int; mutable bkey : Obj.t list; mutable bpage : Layout.page option;
              mutable bplace : int * int * int * int; mutable bshown : bool }
let band : band option ref = ref None
(* (the view's size displayd refused a band for: not asked again until it changes) *)
let band_refused : (int * int) option ref = ref None
(* ARIADNE_BAND_ONE: one buffer for the band, as where two do not fit (to test it) *)
let band_one = Sys.getenv_opt "ARIADNE_BAND_ONE" <> None
(* (a page's videos: composed in the window's pixels, not a target's; its
   frames are drawn into the band, mynos-b9xa.7) *)
let rec has_window_items (items : Layout.item array) =
  Array.exists (fun (it : Layout.item) -> match it with
      | Image { src; _ } -> String.starts_with ~prefix:"video:" src
      | Group { items; _ } -> has_window_items items
      | _ -> false) items
(* the elements of a layer of their own (mynos-b9xa.4: will-change), the
   page's own items: tagged groups (Layout.Group.layer) at its top level
   that nothing painted after them overlaps (a layer lies over the band:
   what the page paints over the element would go under it), by index *)
(* (a group only moved: a translation) *)
let moved_only (m : float array) = m.(0) = 1. && m.(1) = 0. && m.(2) = 0. && m.(3) = 1.
let layered_of : (Layout.page * int array) option ref = ref None
let layered (bp : Layout.page) =
  match !layered_of with
  | Some (q, a) when q == bp -> a
  | _ ->
    let items = bp.Layout.items in
    let n = Array.length items in
    let bounds = Array.map (fun (it : Layout.item) ->
        let x, y, w, h = Layout.item_box it in (x, y, x + w, y + h)) items in
    let late_over i =
      let (x0, y0, x1, y1) = bounds.(i) in
      let rec go j = j < n && (let (a, b, c, d) = bounds.(j) in (c > a && d > b && a < x1 && x0 < c && b < y1 && y0 < d) || go (j + 1)) in
      go (i + 1) in
    let a = Array.of_list (List.filter (fun i -> match items.(i) with
        | Layout.Group { layer; _ } -> layer <> Layout.no_layer && not (Array.mem i bp.Layout.pins.pitems) && not (late_over i)
        | _ -> false) (List.init n Fun.id)) in
    layered_of := Some (bp, a); a
(* a page's videos for the band (mynos-b9xa.9): each (its id, its box in
   the page), those it paints straight (at the top level, or in groups
   only moved); None if one is not (through a transform, in a fixed or
   sticky box, a layer's element: the window draws them) *)
let band_videos_of : (Layout.page * (int * (int * int * int * int)) list option) option ref = ref None
let band_videos (bp : Layout.page) =
  match !band_videos_of with
  | Some (q, v) when q == bp -> v
  | _ ->
    let exception No in
    let acc = ref [] in
    let vid src = let rest = String.sub src 6 (String.length src - 6) in
      int_of_string_opt (match String.index_opt rest '\n' with Some i -> String.sub rest 0 i | None -> rest) in
    let rec walk ~ok dx dy (it : Layout.item) = match it with
      | Image { x; y; w; h; src; _ } when String.starts_with ~prefix:"video:" src ->
        (match ok, vid src with
         | true, Some id when w > 0 && h > 0 -> acc := (id, (x + dx, y + dy, w, h)) :: !acc
         | true, Some _ -> ()
         | _ -> raise No)
      | Group { m; items; sticky; _ } ->
        let ok = ok && sticky = None && moved_only m in
        let dx = dx + int_of_float (Float.round m.(4)) and dy = dy + int_of_float (Float.round m.(5)) in
        Array.iter (walk ~ok dx dy) items
      | _ -> () in
    let lay = layered bp in
    let v = match Array.iteri (fun i it ->
        walk ~ok:(not (Array.mem i bp.Layout.pins.pitems || Array.mem i lay)) 0 0 it) bp.Layout.items with
      | () -> Some (List.rev !acc)
      | exception No -> None in
    band_videos_of := Some (bp, v); v
(* the display controller shows videos itself (a Pi 5's video layers,
   mynos-lm9z.11.4: under the window's pixels, which the band would
   cover): a page with videos left to the window, as before. A displayd
   that does not say (older than its backend request, mynos-e704) may have
   them: the same *)
let hw_video_layers = lazy (
  Sys.getenv_opt "ARIADNE_VIDEO_LAYER" <> Some "0"
  && (match Display.backend () with
      | (_, can, _) -> List.mem "video layers" can
      | exception _ -> true))
(* ARIADNE_BAND_VIDEOS=0: a page with videos left to the window, as
   before (A/B) *)
let band_videos_wanted = Sys.getenv_opt "ARIADNE_BAND_VIDEOS" <> Some "0"
(* (a page whose videos' layers displayd refused: left to the window) *)
let bvideos_refused : Layout.page option ref = ref None
let band_checked : (Layout.page * bool) option ref = ref None
let band_paintable (p : Layout.page) =
  match !band_checked with
  | Some (q, ok) when q == p -> ok
  | _ ->
    let bp = Option.value p.Layout.base ~default:p in
    let ok = not (has_window_items p.Layout.items)
             || (video_domain && band_videos_wanted && band_videos bp <> None && not (Lazy.force hw_video_layers)
                 && (match !bvideos_refused with Some q -> q != bp | None -> true)) in
    band_checked := Some (p, ok); ok
(* the band's items: the page's but its fixed boxes and sticky ones (their
   layers' instead) *)
let band_items_of : (Layout.page * Layout.item array) option ref = ref None
let band_items (bp : Layout.page) =
  match !band_items_of with
  | Some (q, a) when q == bp -> a
  | _ ->
    let pins = Array.append bp.Layout.pins.pitems (layered bp) and sticks = bp.Layout.sticks.pitems in
    let rec strip (it : Layout.item) : Layout.item = match it with
      | Group ({ sticky = Some _; _ } as gr) -> Group { gr with items = [||]; mask = None }
      | Group gr when Layout.has_sticky it -> Group { gr with items = Array.map strip gr.items }
      | it -> it in
    let a = if pins = [||] && sticks = [||] then bp.Layout.items
      else Array.mapi (fun i it ->
          if Array.mem i pins then Layout.Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent }
          else if Array.mem i sticks then strip it else it) bp.Layout.items in
    band_items_of := Some (bp, a); a
(* what changed in the band between two pages: their layers' elements left
   out (a layer moved or faded: nothing of the band painted again) *)
let band_damage (old : Layout.page) (bp : Layout.page) =
  if layered old = [||] && layered bp = [||] then Layout.damage old bp
  else begin
    let a = band_items old in
    Layout.damage { old with items = a } { bp with items = band_items bp }
  end
(* an item's bounds in the page (x0, y0, x1, y1): a group's, its laid-out
   rectangle through its matrix *)
let item_bounds (it : Layout.item) = match it with
  | Fill { x; y; w; h; _ } | Image { x; y; w; h; _ } | Bg { x; y; w; h; _ } | Control { x; y; w; h; _ }
  | Gradient { x; y; w; h; _ } | Frame { x; y; w; h; _ } | Round { x; y; w; h; _ } -> (x, y, x + w, y + h)
  | Text { x; y; s; font; _ } -> (x, y - font.Fonts.ascent, x + Fonts.width font s, y + font.Fonts.descent)
  | Group { m; gx; gy; gw; gh; sticky; _ } ->
    let pt x y = (m.(0) *. float x +. m.(2) *. float y +. m.(4), m.(1) *. float x +. m.(3) *. float y +. m.(5)) in
    let ps = [ pt gx gy; pt (gx + gw) gy; pt gx (gy + gh); pt (gx + gw) (gy + gh) ] in
    let fx f = List.fold_left (fun a (x, _) -> f a x) (fst (List.hd ps)) ps
    and fy f = List.fold_left (fun a (_, y) -> f a y) (snd (List.hd ps)) ps in
    let x0 = int_of_float (Float.floor (fx Float.min)) and y0 = int_of_float (Float.floor (fy Float.min))
    and x1 = int_of_float (Float.ceil (fx Float.max)) and y1 = int_of_float (Float.ceil (fy Float.max)) in
    (match sticky with
     | Some k -> (min x0 k.Layout.kx, min y0 k.Layout.ky, max x1 (k.kx + k.kw), max y1 (k.ky + k.kh))
     | None -> (x0, y0, x1, y1))
(* the fixed and sticky boxes of a page as scrolled (sp): their bounds *)
let pinned_bounds (bp : Layout.page) (sp : Layout.page) =
  let fixed = Array.to_list (Array.map (fun i -> item_bounds sp.Layout.items.(i)) bp.Layout.pins.pitems) in
  let rec sticky (it : Layout.item) acc = match it with
    | Group { sticky = Some _; _ } -> item_bounds it :: acc
    | Group { items; _ } when Layout.has_sticky it -> Array.fold_right sticky items acc
    | _ -> acc in
  Array.fold_left (fun acc i -> sticky sp.Layout.items.(i) acc) fixed bp.Layout.sticks.pitems
(* the fixed and sticky boxes of a page as scrolled: each its items and
   bounds; those that meet as one (their items in that order) *)
let pinned_units (bp : Layout.page) (sp : Layout.page) =
  let fixed = Array.to_list (Array.map (fun i -> let it = sp.Layout.items.(i) in ([ it ], item_bounds it))
                              (Array.append bp.Layout.pins.pitems (layered bp))) in
  let rec sticky (it : Layout.item) acc = match it with
    | Group { sticky = Some _; _ } -> ([ it ], item_bounds it) :: acc
    | Group { items; _ } when Layout.has_sticky it -> Array.fold_right sticky items acc
    | _ -> acc in
  let all = Array.fold_left (fun acc i -> sticky sp.Layout.items.(i) acc) fixed bp.Layout.sticks.pitems in
  let rec merge = function
    | [] -> []
    | (its, (ax0, ay0, ax1, ay1)) :: rest ->
      let meets (_, (bx0, by0, bx1, by1)) = ax0 < bx1 && bx0 < ax1 && ay0 < by1 && by0 < ay1 in
      (match List.partition meets rest with
       | [], _ -> (its, (ax0, ay0, ax1, ay1)) :: merge rest
       | m, others ->
         let its = List.fold_left (fun a (i, _) -> a @ i) its m in
         let b = List.fold_left (fun (x0, y0, x1, y1) (_, (a, b, c, d)) -> (min x0 a, min y0 b, max x1 c, max y1 d)) (ax0, ay0, ax1, ay1) m in
         merge ((its, b) :: others)) in
  merge all
(* what the page paints after each fixed box and each sticky one (the
   band's, so drawn under their layers when it should be over them,
   mynos-b9xa.8): its items' bounds, by top (y0) with the lowest bottom
   so far (a search stops above them); by the fixed box's index, the
   sticky one's id. Groups moved alone (a translation) looked into, any
   other one taken whole; the layers' elements (b9xa.4) left out *)
type late = { lx0 : int array; ly0 : int array; lx1 : int array; ly1 : int array; lmax : int array }
let pins_late_of : (Layout.page * (int, late) Hashtbl.t * (int, late) Hashtbl.t) option ref = ref None
let pins_late (bp : Layout.page) =
  match !pins_late_of with
  | Some (q, f, s) when q == bp -> (f, s)
  | _ ->
    let fixed = Hashtbl.create 4 and sticky = Hashtbl.create 4 in
    let opened = ref [] in
    let start tbl key = let r = ref [] in opened := (tbl, key, r) :: !opened in
    let leaf (x0, y0, x1, y1) =
      if x1 > x0 && y1 > y0 then List.iter (fun (_, _, r) -> r := (x0, y0, x1, y1) :: !r) !opened in
    let rec walk dx dy (it : Layout.item) = match it with
      | Group { sticky = Some k; _ } -> start sticky k.Layout.kid
      | Group { m; items; _ } when moved_only m ->
        let dx = dx + int_of_float (Float.round m.(4)) and dy = dy + int_of_float (Float.round m.(5)) in
        Array.iter (walk dx dy) items
      | it -> let (x0, y0, x1, y1) = item_bounds it in leaf (x0 + dx, y0 + dy, x1 + dx, y1 + dy) in
    let lay = layered bp in
    Array.iteri (fun i it ->
        if Array.mem i bp.Layout.pins.pitems then start fixed i
        else if not (Array.mem i lay) then walk 0 0 it) bp.Layout.items;
    List.iter (fun (tbl, key, r) ->
        if !r <> [] then begin
          let a = Array.of_list !r in
          Array.sort (fun (_, y, _, _) (_, y', _, _) -> compare y y') a;
          let lmax = Array.make (Array.length a) min_int in
          Array.iteri (fun j (_, _, _, y1) -> lmax.(j) <- if j = 0 then y1 else max y1 lmax.(j - 1)) a;
          Hashtbl.replace tbl key { lx0 = Array.map (fun (x, _, _, _) -> x) a; ly0 = Array.map (fun (_, y, _, _) -> y) a;
                                    lx1 = Array.map (fun (_, _, x, _) -> x) a; ly1 = Array.map (fun (_, _, _, y) -> y) a; lmax }
        end) !opened;
    pins_late_of := Some (bp, fixed, sticky);
    (fixed, sticky)
(* something painted after a fixed or sticky box over it, as scrolled (sp),
   within (vx0, vy0, vx1, vy1) of the page: the band can't show it (its
   layer would cover what is over it) *)
let late_over_pins (bp : Layout.page) (sp : Layout.page) (vx0, vy0, vx1, vy1) =
  let fixed, sticky = pins_late bp in
  if Hashtbl.length fixed = 0 && Hashtbl.length sticky = 0 then false
  else begin
    let hits l (x0, y0, x1, y1) =
      let x0 = max x0 vx0 and y0 = max y0 vy0 and x1 = min x1 vx1 and y1 = min y1 vy1 in
      x1 > x0 && y1 > y0 &&
      (let rec bs lo hi = if lo >= hi then lo else (let mid = (lo + hi) / 2 in
                                                     if l.ly0.(mid) < y1 then bs (mid + 1) hi else bs lo mid) in
       let rec go j = j >= 0 && l.lmax.(j) > y0
                      && ((l.ly1.(j) > y0 && l.lx0.(j) < x1 && x0 < l.lx1.(j)) || go (j - 1)) in
       go (bs 0 (Array.length l.ly0) - 1)) in
    Array.exists (fun i -> match Hashtbl.find_opt fixed i with
        | Some l -> hits l (item_bounds sp.Layout.items.(i))
        | None -> false) bp.Layout.pins.pitems
    || (Hashtbl.length sticky > 0 &&
        let rec walk dx dy (it : Layout.item) = match it with
          | Group { sticky = Some k; _ } ->
            (match Hashtbl.find_opt sticky k.Layout.kid with
             | Some l -> let (x0, y0, x1, y1) = item_bounds it in hits l (x0 + dx, y0 + dy, x1 + dx, y1 + dy)
             | None -> false)
          | Group { m; items; _ } when moved_only m && Layout.has_sticky it ->
            let dx = dx + int_of_float (Float.round m.(4)) and dy = dy + int_of_float (Float.round m.(5)) in
            Array.exists (walk dx dy) items
          | _ -> false in
        Array.exists (fun i -> walk 0 0 sp.Layout.items.(i)) bp.Layout.sticks.pitems)
  end
(* rectangles that meet, as one *)
let rec merge_rects = function
  | [] -> []
  | (ax, ay, aw, ah) :: rest ->
    let meets (bx, by, bw, bh) = ax < bx + bw && bx < ax + aw && ay < by + bh && by < ay + ah in
    (match List.partition meets rest with
     | [], _ -> (ax, ay, aw, ah) :: merge_rects rest
     | m, others ->
       let x0 = List.fold_left (fun a (x, _, _, _) -> min a x) ax m and y0 = List.fold_left (fun a (_, y, _, _) -> min a y) ay m
       and x1 = List.fold_left (fun a (x, _, w, _) -> max a (x + w)) (ax + aw) m
       and y1 = List.fold_left (fun a (_, y, _, h) -> max a (y + h)) (ay + ah) m in
       merge_rects ((x0, y0, x1 - x0, y1 - y0) :: others))
(* the fixed and sticky boxes' layers, over the band (made after it) *)
type pin_layer = { pl : Display.layer; pw : int; ph : int; mutable pk : int; mutable prect : int * int * int * int;
                   mutable pkey : int * int * int;
                   (* (a layer's element, mynos-b9xa.4/.5: its id; its items as
                      painted, the layer's opacity as set; the display's
                      animation of it running: its key, its rest place) *)
                   mutable pid : int; mutable pitems : Layout.item array; mutable pfrac : float * float; mutable pop : int;
                   mutable prun : (string * int * int) option }
(* (one more at each change of the page's content: the pinned layers painted again) *)
let pins_gen = ref 0
let pin_layers : pin_layer list ref = ref []
(* two items' arrays the same painting, groups compared within (a
   layer's element laid out anew: its items new, their values the same) *)
let rec items_same (a : Layout.item array) (b : Layout.item array) =
  a == b || (Array.length a = Array.length b
             && (let ok = ref true and i = ref 0 in
                 while !ok && !i < Array.length a do ok := item_same_deep a.(!i) b.(!i); incr i done;
                 !ok))
and item_same_deep (x : Layout.item) (y : Layout.item) = match x, y with
  | Group g, Group h ->
    g.m = h.m && g.gx = h.gx && g.gy = h.gy && g.gw = h.gw && g.gh = h.gh && g.clip = h.clip && g.round = h.round
    && g.sticky == h.sticky && g.alpha = h.alpha && g.layer = h.layer && items_same g.items h.items
    && (match g.mask, h.mask with None, None -> true | Some a, Some b -> items_same a b | _ -> false)
  | _ -> Layout.item_same x y
(* CSS's timing functions as the display's *)
let kf_timing : Style.easing -> Display.timing = function
  | Style.Ease_linear -> Display.Linear
  | Ease_bezier (a, b, c, d) -> Cubic_bezier (a, b, c, d)
  | Ease_steps (n, p) -> Steps (n, match p with "start" | "jump-start" -> `Start | "jump-none" -> `None | "jump-both" -> `Both | _ -> `End)
(* a layer's element no longer run by the display: its animation stopped
   there (the layer where it is), its element restyled each frame again *)
let pin_unrun p =
  match p.prun with
  | Some (_, wx, wy) ->
    if debug then trace "layer %d: the display's animation stopped" p.pid;
    p.prun <- None;
    Style.set_display_run p.pid false;
    (* (at its rest place until placed again, at the next frame) *)
    (try Display.animate ~layer:p.pl ~ms:0 ~pos:(wx, wy) p.pl.Display.layer_window
     with Ipc.Remote_error _ | Mynos.Error _ -> ());
    p.prect <- (-1, -1, -1, -1); p.pop <- -1
  | None -> ()
let pins_drop () = List.iter (fun p -> pin_unrun p; Wlayer.drop p.pl) !pin_layers; pin_layers := []
let pins_hide () = List.iter (fun p -> pin_unrun p; ignore (Wlayer.place p.pl ~x:0 ~y:0 ~w:0 ~h:0); p.prect <- (0, 0, 0, 0)) !pin_layers
(* a layer's pixels from a painting over black and one over white (the
   same items): where they differ, the painting's alpha, its colour as it
   is over nothing (0xAARRGGBB, not premultiplied) *)
let alpha_from (bk : Gfx.t) (wh : Gfx.t) (t : Gfx.t) w h =
  let bp = bk.Gfx.pixels and wp = wh.Gfx.pixels and tp = t.Gfx.pixels and ts = t.Gfx.stride in
  let bs = bk.Gfx.stride and ws = wh.Gfx.stride in
  for y = 0 to h - 1 do
    for x = 0 to w - 1 do
      let b = Int32.to_int (Bigarray.Array1.unsafe_get bp (y * bs + x)) land 0xFFFFFF
      and c = Int32.to_int (Bigarray.Array1.unsafe_get wp (y * ws + x)) land 0xFFFFFF in
      let a = 255 - (((c lsr 8) land 255) - ((b lsr 8) land 255)) in
      let px =
        if a <= 0 then 0l
        else if a >= 255 then Int32.logor 0xFF000000l (Int32.of_int b)
        else
          let un sh = min 255 (((b lsr sh) land 255) * 255 / a) in
          Int32.logor (Int32.shift_left (Int32.of_int a) 24) (Int32.of_int ((un 16 lsl 16) lor (un 8 lsl 8) lor un 0)) in
      Bigarray.Array1.unsafe_set tp (y * ts + x) px
    done
  done
(* ---- the band's videos (mynos-b9xa.9): each video of a page in the band
   a layer of its own over it (under the fixed and sticky boxes' layers,
   made after them), its whole box: the page painted there with the box
   black (bv_lb) and white (bv_lwh), the video domain composing each
   picture into the layer's one buffer and showing it, as it does in the
   window's pixels; a scroll the layer moved and its offset changed (the
   part in view), nothing painted. bv_part: the part shown as the window's
   loop last set it (the buffer's x, y, w, h; 0 wide: hidden); bv_cur: as
   displayd has it, the frame's entries sent (Gui.entries_hook), which the
   domain's shows use. Made, dropped, composed under Gui.present_lock ---- *)
type bvideo = { bv_id : int; bv_layer : Display.layer; bv_ring : Gfx.t; bv_box : int * int * int * int;
                bv_lb : Gfx.t; bv_lwh : Gfx.t; mutable bv_seq : int;
                mutable bv_part : int * int * int * int; mutable bv_cur : int * int * int * int;
                mutable bv_shown : bool }
let bvideos : bvideo list Atomic.t = Atomic.make []
(* every video in the band's rows in a layer of its own, the domain showing
   its pictures: the window neither ticks for them nor draws again (it
   ticked every 20 ms, 50 frames a second for nothing, 0.7 points of a
   Pi 400 while a video played at rest) *)
let bvd_covering = ref false
let bvideos_drop () =
  bvd_covering := false;
  match Atomic.get bvideos with
  | [] -> ()
  | old -> Mutex.protect Gui.present_lock (fun () ->
      Atomic.set bvideos [];
      List.iter (fun v -> Wlayer.drop v.bv_layer) old)
let () = Gui.entries_hook := (fun () -> band_marks.(3) <- Mynos.uptime (); List.iter (fun v -> v.bv_cur <- v.bv_part) (Atomic.get bvideos))
(* ARIADNE_ENTRIES: each present's window show and layer entries, and each
   layer_show of the video domain, on stderr with the time (ms) and the
   thread: what displayd is sent (a measure, mynos-b9xa.9) *)
let entries_trace = Sys.getenv_opt "ARIADNE_ENTRIES" <> None
let () = if Sys.getenv_opt "ARIADNE_FRAME_TIMES" <> None || entries_trace then
    Gui.present_fell_back := (fun why -> Mynos.log (Printf.sprintf "ariadne: a present refused (%s): its entries one by one\n" why))
let rect_s = function Some (x, y, w, h) -> Printf.sprintf "%d,%d %dx%d" x y w h | None -> "none"
let () =
  if entries_trace then
    Gui.entries_seen := (fun show es ->
        Printf.eprintf "entries %.1f: show %s%s\n%!" (Mynos.uptime () *. 1000.)
          (match show with Some (k, r) -> Printf.sprintf "buffer %d rect %s" k (rect_s r) | None -> "none")
          (String.concat "" (List.map (fun (e : Display.present_entry) -> match e with
               | Show_layer (l, k, ox, oy, ch) -> Printf.sprintf "; Show_layer %d k %d off %d,%d changed %s" l.Display.layer_id k ox oy (rect_s ch)
               | Place_layer (l, x, y, w, h) -> Printf.sprintf "; Place_layer %d %d,%d %dx%d" l.Display.layer_id x y w h) es)))
let band_hide () =
  bvideos_drop ();
  match !band with
  | Some b when b.bshown -> b.bshown <- false; ignore (Wlayer.place b.bl ~x:0 ~y:0 ~w:0 ~h:0); pins_hide ()
  | _ -> ()
let band_drop () = pins_drop (); bvideos_drop (); Option.iter (fun b -> Wlayer.drop b.bl) !band; band := None
(* the window's top of the page when the band's frames' lives last ran;
   None after a frame painted otherwise (the band's frames then all drawn
   again) *)
let band_frames_top : int option ref = ref None
type vlayer = { lid : int; ring : Gfx.t; bx : int; by : int; bw : int; bh : int;
                lx : int; ly : int; lw : int; lh : int; lb : Gfx.t; lwh : Gfx.t; mutable seq : int }
let vlayers : vlayer list Atomic.t = Atomic.make []
(* ---- a video in a display layer (mynos-lm9z.11.4): where displayd has
   them (a Pi 5's HVS), a video the page draws nothing over, wholly seen,
   straight (not mirrored, not through a transform) is shown by the
   display controller: mediad gives it its pictures as decoded (media/1
   vlayer), scaled and turned into colours there, and the domain composes
   it no more (on a Pi 500, Orpheus's 720p: mediad's time halved). One a
   window (displayd's); the others, and anything over it (its controls, a
   caption, a list open): the domain, as before. ARIADNE_VIDEO_LAYER=0:
   never ---- *)
type hwlayer = { h_id : int; h_ring : Gfx.t; h_rect : int * int * int * int; h_session : Media.session }
let hw_layer : hwlayer option Atomic.t = Atomic.make None
(* (the display controller's while its layer has it and mediad put the
   last picture there: the ring's header word 9; 0, the layer failed or
   cannot take it: the picture is in the ring, the domain shows it) *)
let in_hw l =
  (match Atomic.get hw_layer with Some h -> h.h_ring == l.ring | None -> false)
  && Int32.to_int (Bigarray.Array1.get l.ring.Gfx.pixels 9) land 0xFFFFFF = 1
let vwindow : Display.window option Atomic.t = Atomic.make None
let video_shown_by_domain = Atomic.make 0
(* painting the layers: a video's box filled with this colour *)
let video_fill : int option ref = ref None
(* a video painted mirrored (1 left to right, 2 top to bottom): its
   pictures mirrored by mediad (its ring's header word 8), drawn straight *)
let video_mirror = ref 0
let mirror_told = ref ""
(* the videos the last painting drew: id, ring, box, the part drawn, and
   whether straight in the window (else on a transformed group's surface) *)
let videos_drawn : (int * Gfx.t * bool * (int * int * int * int) * (int * int * int * int)) list ref = ref []
(* the picture mediad shows now, composed into the window's pixels; its rectangle *)
(* (the runtime's, this tree's on: not in mynos.cma's Gfx, which packages
   built for MyNOS 1.0.1 link against its primitives) *)
external video_compose : Gfx.t -> int -> int -> Gfx.t -> Gfx.t -> Gfx.t -> int -> int -> int -> int -> unit
  = "caml_gfx_video_compose_byte" "caml_gfx_video_compose"
let compose_layer (win : Display.window) l =
  let seq, slot = Media_element.shown l.ring in
  if in_hw l then None                          (* (the display controller's) *)
  else if seq > 0 && slot >= 0 && slot < Media_element.ring_slots then begin
    video_compose (Gui.present_target win) l.lx l.ly l.lb l.lwh l.ring (l.lx - l.bx)
      (Media.vring_rows l.bw + slot * l.bh + (l.ly - l.by)) l.lw l.lh;
    l.seq <- seq;
    Some (l.lx, l.ly, l.lw, l.lh)
  end else None
(* a band's video (mynos-b9xa.9): the picture mediad shows now composed
   into its layer's buffer, all of its box (the page's paintings start at
   its top left; a scroll then shows another part, nothing composed),
   shown with the part in view as the window's loop last sent it; under
   Gui.present_lock *)
(* ARIADNE_VD_TIMES: the video domain's pictures timed, the window's
   and the band's: waiting for the lock, composing, showing; logged every
   100 (a measure, mynos-b9xa.9) *)
let vd_times = Sys.getenv_opt "ARIADNE_VD_TIMES" <> None
let vd_acc = Array.make 4 0.   (* (wait, compose, show, pictures) *)
let vd_note what f =
  if not vd_times then f ()
  else begin
    let t = Unix.gettimeofday () in
    let r = f () in
    let i = match what with `Wait -> 0 | `Compose -> 1 | `Show -> 2 in
    vd_acc.(i) <- vd_acc.(i) +. (Unix.gettimeofday () -. t); r
  end
let vd_count way =
  if vd_times then begin
    vd_acc.(3) <- vd_acc.(3) +. 1.;
    if vd_acc.(3) >= 100. then begin
      Mynos.log (Printf.sprintf "ariadne: video domain (%s), 100 pictures: lock waited %.0f ms, composing %.0f ms, showing %.0f ms\n"
                   way (vd_acc.(0) *. 1000.) (vd_acc.(1) *. 1000.) (vd_acc.(2) *. 1000.));
      Array.fill vd_acc 0 4 0.
    end
  end
let compose_bvideo v =
  let seq, slot = Media_element.shown v.bv_ring in
  let (px, py, pw, _) = v.bv_cur in
  if pw > 0 && seq > 0 && slot >= 0 && slot < Media_element.ring_slots then begin
    let (_, _, bw, bh) = v.bv_box in
    vd_note `Compose (fun () ->
        video_compose v.bv_layer.Display.layer_buffers.(0) 0 0 v.bv_lb v.bv_lwh v.bv_ring 0
          (Media.vring_rows bw + slot * bh) bw bh);
    vd_count "band";
    v.bv_seq <- seq;
    Atomic.incr video_shown_by_domain;
    (* (all of it told: displayd writes back what changed, the parts out
       of view too, which a scroll shows next) *)
    if entries_trace then
      Printf.eprintf "domain %.1f: layer_show %d k 0 off %d,%d changed 0,0 %dx%d\n%!" (Mynos.uptime () *. 1000.)
        v.bv_layer.Display.layer_id px py bw bh;
    vd_note `Show (fun () ->
        try Display.layer_show v.bv_layer 0 ~ox:px ~oy:py ~x:0 ~y:0 ~w:bw ~h:bh ()
        with Ipc.Remote_error _ | Mynos.Error _ -> ())
  end
(* every video the last painting drew has its layers: the domain shows
   their pictures, a new one paints nothing in the window's loop *)
let vd_covering = ref false
let video_domain_started = ref false
let start_video_domain () =
  if not !video_domain_started then begin
    video_domain_started := true;
    Gui.present_hook := (fun win -> List.iter (fun l -> ignore (compose_layer win l)) (Atomic.get vlayers));
    Mynos.log "ariadne: the video domain shows the videos' pictures\n";
    ignore (Domain.spawn (fun () ->
        let rec loop () =
          (match Atomic.get vwindow with
           | Some win ->
             let fresh = List.filter (fun l -> not (in_hw l) && fst (Media_element.shown l.ring) <> l.seq) (Atomic.get vlayers) in
             if fresh <> [] then begin
               (* (into what displayd shows: the window's pixels, or the
                  buffer of its own shown now, told under the lock, which
                  the frames' show takes too: mynos-b9xa.2) *)
               vd_note `Wait (fun () -> Mutex.lock Gui.present_lock);
               Fun.protect ~finally:(fun () -> Mutex.unlock Gui.present_lock) (fun () ->
                   List.iter (fun (x, y, w, h) ->
                       Atomic.incr video_shown_by_domain;
                       vd_count "window";
                       vd_note `Show (fun () ->
                           try Gui.present_damage win ~x ~y ~w ~h with Ipc.Remote_error _ | Mynos.Error _ -> ()))
                     (List.filter_map (fun l -> vd_note `Compose (fun () -> compose_layer win l)) fresh))
             end
           | None -> ());
          (* (the band's videos: in their layers) *)
          let fresh = List.filter (fun v -> let (_, _, pw, _) = v.bv_cur in
                                    pw > 0 && fst (Media_element.shown v.bv_ring) <> v.bv_seq) (Atomic.get bvideos) in
          if fresh <> [] then begin
            vd_note `Wait (fun () -> Mutex.lock Gui.present_lock);
            Fun.protect ~finally:(fun () -> Mutex.unlock Gui.present_lock) (fun () ->
                (* (those still the band's: one dropped meanwhile is gone) *)
                let now = Atomic.get bvideos in
                List.iter (fun v -> if List.memq v now then compose_bvideo v) fresh)
          end;
          Mynos.sleep 0.004;
          loop () in
        try loop () with e -> Mynos.log (Printf.sprintf "ariadne: the video domain stopped: %s\n" (Printexc.to_string e))))
  end

let hw_wanted = Sys.getenv_opt "ARIADNE_VIDEO_LAYER" <> Some "0"
(* (refused: no layers here, or none free, Orpheus's: asked again later) *)
let hw_retry = ref 0.
(* nothing of the page over the video: its box black in one painting,
   white in the other, every pixel *)
let bare l =
  let pb = l.lb.Gfx.pixels and pw = l.lwh.Gfx.pixels and n = l.lw * l.lh in
  let rec go i =
    i >= n || (Int32.logand (Bigarray.Array1.get pb i) 0xFFFFFFl = 0l
               && Int32.logand (Bigarray.Array1.get pw i) 0xFFFFFFl = 0xFFFFFFl && go (i + 1)) in
  Bigarray.Array1.dim pb >= n && Bigarray.Array1.dim pw >= n && go 0
let hw_session vid =
  match Option.bind (Dom_api.video_res vid) Media_element.find with
  | Some r -> Mutex.protect r.Media_element.m (fun () -> r.Media_element.session)
  | None -> None
let hw_release (win : Display.window) =
  match Atomic.get hw_layer with
  | None -> ()
  | Some h ->
    (* (mediad's ring first: its pictures there again, then the layer gone) *)
    (try Media.vlayer h.h_session 0 with _ -> ());
    Atomic.set hw_layer None;
    (try ignore (Display.video_layer win ~x:0 ~y:0 ~w:0 ~h:0) with _ -> ())
(* the domain's new layers: the first that can be the display controller's *)
let hw_choose (win : Display.window) ls =
  let fit l =
    (l.lx, l.ly, l.lw, l.lh) = (l.bx, l.by, l.bw, l.bh)
    && Int32.to_int (Bigarray.Array1.get l.ring.Gfx.pixels 8) land 3 = 0   (* (mirrored: mediad's ring) *)
    && bare l in
  let pick = if not hw_wanted || Unix.gettimeofday () < !hw_retry then None else List.find_opt fit ls in
  match pick, Atomic.get hw_layer with
  | None, None -> ()
  | None, Some _ -> hw_release win
  | Some l, Some h when h.h_ring == l.ring && h.h_rect = (l.lx, l.ly, l.lw, l.lh) -> ()
  | Some l, old ->
    match hw_session l.lid with
    | None -> hw_release win
    | Some s ->
      match Display.video_layer win ~x:l.lx ~y:l.ly ~w:l.lw ~h:l.lh with
      | None -> hw_release win; hw_retry := Unix.gettimeofday () +. 10.
      | Some token ->
        let h = { h_id = l.lid; h_ring = l.ring; h_rect = (l.lx, l.ly, l.lw, l.lh); h_session = s } in
        (match old with
         | Some o when o.h_session == s -> Atomic.set hw_layer (Some h)    (* (moved: the same token) *)
         | _ ->
           Option.iter (fun o -> try Media.vlayer o.h_session 0 with _ -> ()) old;
           match Media.vlayer s token with
           | () -> Atomic.set hw_layer (Some h);
             Mynos.log (Printf.sprintf "ariadne: video %d in a display layer, %dx%d\n" l.lid l.lw l.lh)
           | exception _ ->
             Atomic.set hw_layer None;
             (try ignore (Display.video_layer win ~x:0 ~y:0 ~w:0 ~h:0) with _ -> ());
             hw_retry := Unix.gettimeofday () +. 10.)

(* text selected on the page shown: from and to in reading order (page
   coordinates), what painting and copying read; a word is in it if it is
   on a line between them, on the first line from the first point on, on
   the last up to the second *)
let selection : ((int * int) * (int * int)) option ref = ref None
let in_selection ((ax, ay), (bx, by)) ~x ~w ~top ~bot =
  let on y = y >= top && y < bot in
  if on ay && on by then x + w > ax && x < bx
  else if on ay then x + w > ax
  else if on by then x < bx
  else top >= ay && bot <= by
let ordered (a, b) =
  let (ax, ay), (bx, by) = a, b in
  if ay < by || (ay = by && ax <= bx) then (a, b) else (b, a)
(* the words selected, as text: by line (their baselines), a space between
   words, a line break between lines *)
let selected_text (page : Layout.page) sel =
  let rec words dx dy acc items = Array.fold_left (fun acc it -> match it with
      | Layout.Text { x; y; s; font; _ } ->
        let x = x + dx and y = y + dy in
        let w = Fonts.width font s in
        if in_selection sel ~x ~w ~top:(y - font.Fonts.ascent) ~bot:(y + font.Fonts.descent) then (y, x, s) :: acc else acc
      (* (a line cut at a box's edge: in a group, only moved) *)
      | Layout.Group { m; items; _ } when m.(0) = 1. && m.(1) = 0. && m.(2) = 0. && m.(3) = 1. ->
        words (dx + int_of_float m.(4)) (dy + int_of_float m.(5)) acc items
      | _ -> acc) acc items in
  let words = words 0 0 [] page.Layout.items in
  let words = List.sort compare words in
  let b = Buffer.create 256 in
  ignore (List.fold_left (fun last (y, _, s) ->
      (match last with
       | Some ly when abs (y - ly) <= 3 -> Buffer.add_char b ' '
       | Some _ -> Buffer.add_char b '\n'
       | None -> ());
      Buffer.add_string b s; Some y) None words);
  Buffer.contents b

let find_field = 9   (* find in page: its text field's id (the address bar's is 1) *)
(* find in page, in the tab's page and its frames' (at any depth, as they
   are drawn: 4): a match's page (its layout's base: the same while it is
   scrolled), a frame's placed in its parent's where its iframe's Frame item
   is, less the frame's scroll *)
type find_src = { ql : loaded; qpage : Layout.page; qframe : frame option; qparent : find_src option; qat : int * int }
type find_hit = { msrc : find_src; mparts : (int * int * int) list }
type find_tree = { ft_src : find_src; ft_at : int; ft_kids : find_tree list }
(* (ft_at: a frame's place in its parent's text, the number of its
   iframe's frag there: the frags are in tree order) *)
let rec find_origin s = match s.qframe, s.qparent with
  | Some f, Some p -> let px, py = find_origin p and fx, fy = s.qat in (px + fx, py + fy - zoomv (page_zoom s.ql) f.fscroll)
  | _ -> (0, 0)
let find_sources (page : Layout.page) (l : loaded) =
  let base (p : Layout.page) = Option.value p.Layout.base ~default:p in
  let rec places acc dx dy (items : Layout.item array) = Array.fold_left (fun acc (it : Layout.item) -> match it with
      | Layout.Frame { x; y; node; _ } -> (node.Dom.id, (dx + x, dy + y)) :: acc
      | Layout.Group { m; items; _ } when m.(0) = 1. && m.(1) = 0. && m.(2) = 0. && m.(3) = 1. ->
        places acc (dx + int_of_float m.(4)) (dy + int_of_float m.(5)) items
      | _ -> acc) acc items in
  let rec go depth l pg fr parent at ft_at =
    let s = { ql = l; qpage = pg; qframe = fr; qparent = parent; qat = at } in
    let kids =
      if depth >= 4 || Hashtbl.length l.frames = 0 then []
      else
        let at_of = places [] 0 0 pg.Layout.items in
        Hashtbl.fold (fun id f acc -> match List.assoc_opt id at_of, Mutex.protect frames_lock (fun () -> f.child) with
            | Some at, Some c ->
              (match Option.map (Layout.zoom (page_zoom c)) c.last with
               | Some cp ->
                 let frags = pg.Layout.frags in
                 let rec place i = if i >= Array.length frags then max_int else if frags.(i).Layout.hnode == f.felement then i else place (i + 1) in
                 go (depth + 1) c (base cp) (Some f) (Some s) at (place 0) :: acc
               | None -> acc)
            | _ -> acc) l.frames [] in
    { ft_src = s; ft_at = ft_at; ft_kids = kids } in
  go 0 l (base page) None None (0, 0) 0
(* the matches in tree order, the scrolls' whatever they are: a page's,
   each frame's together where its iframe is *)
let rec find_ordered q t =
  let s = t.ft_src in
  let own = Array.to_list (Find.matches s.qpage q) |> List.map (fun parts ->
      let at = match parts with (fi, _, _) :: _ -> fi | [] -> 0 in
      (at, [ { msrc = s; mparts = parts } ])) in
  let blocks = List.map (fun k -> (k.ft_at, find_ordered q k)) t.ft_kids
               |> List.filter (fun (_, l) -> l <> []) |> List.stable_sort (fun (a, _) (b, _) -> compare a b) in
  let rec merge own blocks = match own, blocks with
    | _, [] -> List.concat_map snd own
    | [], bs -> List.concat_map snd bs
    | (y, m) :: rest, (by, b) :: bs -> if by < y then b @ merge own bs else m @ merge rest blocks in
  merge own blocks
let rec find_pages t = t.ft_src.qpage :: List.concat_map find_pages t.ft_kids
(* kept till another layout (of the page or a frame's) or text *)
let find_cache : (Layout.page list * string * find_hit array) option ref = ref None
let find_of page l q =
  let t = find_sources page l in
  let ps = find_pages t in
  match !find_cache with
  | Some (ps', q', m) when q' = q && List.length ps' = List.length ps && List.for_all2 ( == ) ps' ps -> m
  | _ ->
    let m = Array.of_list (List.filteri (fun i _ -> i < Find.limit) (find_ordered q t)) in
    find_cache := Some (ps, q, m); m
(* a match's box in the tab's page (its frames' scrolls as they are) *)
let find_box h = match List.filter_map (Find.rect h.msrc.qpage) h.mparts with
  | (x, y, w, hh) :: _ -> let ox, oy = find_origin h.msrc in Some (ox + x, oy + y, w, hh)
  | [] -> None
(* the innermost scroll container a node is in, on its page *)
let find_scroller (pg : Layout.page) (n : Dom.node) =
  let rec up (x : Dom.node option) = match x with
    | None -> None
    | Some x -> (match List.assoc_opt x.Dom.id pg.Layout.scrollers with
        | Some sc when sc.Layout.sys || sc.sxs -> Some sc
        | _ -> up x.parent) in
  up (Some n)
(* a match brought into view, a step a frame (a scroll container's scroll
   lays its page out again): its scroll container scrolled to it, a third
   in; then its frames', from the innermost out. True: only the tab's
   page's scroll is left (the caller's) *)
let find_inner_step h =
  let s = h.msrc in
  match h.mparts, List.filter_map (Find.rect s.qpage) h.mparts with
  | (fi, _, _) :: _, (x, y, w, hh) :: _ when fi < Array.length s.qpage.Layout.frags ->
    let fr = s.qpage.Layout.frags.(fi) in
    let moved = match find_scroller s.qpage fr.Layout.hnode with
      | Some sc ->
        let out_y = sc.sys && (y < sc.spy || y + hh > sc.spy + sc.sph)
        and out_x = sc.sxs && (x < sc.spx || x + w > sc.spx + sc.spw) in
        if out_y || out_x then begin
          let top = if out_y then sc.stop + y - sc.spy - sc.sph / 3 else sc.stop
          and left = if out_x then sc.sleft + x - sc.spx - sc.spw / 3 else sc.sleft in
          let z = page_zoom s.ql in
          let m = set_scroll s.ql sc.snode (max 0 (unzoom z left)) (max 0 (unzoom z top)) in
          if m then Option.iter (fun ss -> Scripts.post ss (fun () -> Scripts.element_scrolled ss sc.snode)) s.ql.session;
          m
        end else false
      | None -> false in
    if moved then false
    else begin
      let rec frames s (y, hh) = match s.qframe, s.qparent with
        | Some f, Some p ->
          let z = page_zoom s.ql in
          let fh = max 1 (zoomv z f.fh) and fs = zoomv z f.fscroll in
          if y < fs || y + hh > fs + fh then
            f.fscroll <- unzoom z (max 0 (min (s.qpage.Layout.height - fh) (y - fh / 3)));
          frames p (snd s.qat + y - zoomv z f.fscroll, hh)
        | _ -> () in
      frames s (y, hh); true
    end
  | _ -> true
let find_reveal = ref 0

(* the style whose overflow is the viewport's (CSS Overflow 3 §3.3): the
   root's, else the body's if the root's is visible *)
(* a fragment's place in the page (the page as drawn, zoomed by z): its
   element's top, less its scroll-margin-top and the root's
   scroll-padding-top (CSS Scroll Snap 1: a sticky header's room, as
   scrollIntoView has it) *)
let fragment_y ?(z = 1.) l (page : Layout.page) f ~view_h =
  match List.assoc_opt f page.Layout.anchors with
  | None -> None
  | Some y ->
    match l.styled with
    | None -> Some y
    | Some (_, styles) ->
      let top (n : Dom.node option) prop = match Option.bind n (Style.get styles) with
        | Some st when List.exists (fun (k, _) -> String.starts_with ~prefix:prop k) st.Style.extra ->
          (snap_sides st prop ~w:0 ~h:view_h).(0)
        | _ -> 0 in
      let pad = top (Nodes.document_element l.doc) "scroll-padding"
      and mg = top (Dom.find (fun n -> Dom.attr n "id" = Some f) l.doc) "scroll-margin" in
      Some (max 0 (y - zoomv z (pad + mg)))
let viewport_style l =
  match l.styled, Nodes.document_element l.doc with
  | Some (_, styles), Some root ->
    (match Style.get styles root with
     | Some st when st.Style.overflow_clip -> Some st
     | _ -> Option.bind (List.find_opt (fun c -> Dom.is_html c "body") (Dom.children root)) (Style.get styles))
  | _ -> None

(* a page that is not scrolled by hand, up or down: the viewport's
   overflow-y hidden (an application as high as the window, a page behind
   its dialog) *)
let page_still l = match viewport_style l with Some st -> st.Style.hides_y | None -> false

(* the page's width: its widest box's right edge (the last layout's,
   remembered with it) *)
let wide_of : (Layout.page * int) option ref = ref None
let page_wide l =
  match l.last with
  | None -> 0
  | Some p ->
    (match !wide_of with
     | Some (q, w) when q == p -> w
     | _ ->
       (* (hidden or clip sideways: no sideways scroll) *)
       let clipped = match viewport_style l with Some st -> st.Style.overflow_clip && not st.scroll_x | None -> false in
       (* (each box within its clip: content an overflow: hidden or clip
          ancestor cuts off is no part of the scrollable area, CSS
          Overflow 3; a slider's slides beside it made a page scroll
          sideways, bsk.edu) *)
       let right (h : Layout.hit) = match h.hclip with
         | Some (_, _, x1, _) -> min (h.hx + h.hw) x1
         | None -> h.hx + h.hw in
       let w = if clipped then 0 else Array.fold_left (fun m (h : Layout.hit) -> max m (right h)) 0 p.Layout.hits in
       wide_of := Some (p, w); w)
let no_paint_cache = Sys.getenv_opt "ARIADNE_NO_PAINT_CACHE" <> None
(* (ARIADNE_DEBUG: the page's top-level items' painting, by kind: count,
   wall-clock ms, a group's with what it holds; told every 10 s) *)
let paint_kinds : (string, int ref * float ref) Hashtbl.t = Hashtbl.create 16
(* (a transformed group's resampling: a channel's sum over a pixel's four
   neighbours, their weights k of 65536 in all) *)
let sum4 s k00 k10 k01 k11 p00 p10 p01 p11 =
  (k00 * ((p00 lsr s) land 255) + k10 * ((p10 lsr s) land 255)
   + k01 * ((p01 lsr s) land 255) + k11 * ((p11 lsr s) land 255)) lsr 16
(* (a transformed group's two surfaces, its items painted over black and
   over white, kept while they paint the same (Layout.item_same) at the
   same place: a spinner, a transition, only the matrix changing, painted
   once, resampled each frame (a Pi: 2.6 ms of a 60 x 60 ring's 7.4).
   Fills, texts, rounded boxes, gradients alone: an image may load or play
   meanwhile. A few, 4 M pixels at most) *)
let resample_kept : ((int * int * int * int) * Layout.item array * Gfx.t * Gfx.t) list ref = ref []
let resample_keepable (items : Layout.item array) =
  Array.length items > 0
  && Array.for_all (fun (it : Layout.item) -> match it with Fill _ | Text _ | Round _ | Gradient _ -> true | _ -> false) items
let resample_find key items =
  List.find_map (fun (k, its, b, w) ->
      if k = key && Array.length its = Array.length items && Array.for_all2 Layout.item_same its items then Some (b, w) else None)
    !resample_kept
let resample_keep key items b w =
  let rec take room = function
    | ((_, _, (b : Gfx.t), _) as e) :: rest when room >= 2 * b.Gfx.width * b.Gfx.height ->
      e :: take (room - 2 * b.Gfx.width * b.Gfx.height) rest
    | _ -> [] in
  resample_kept := take 4_000_000 ((key, items, b, w) :: List.filteri (fun i _ -> i < 7) !resample_kept)
let paint_timed depth k f =
  if not stats || depth > 0 then f ()
  else begin
    let t0 = Unix.gettimeofday () in
    Fun.protect f ~finally:(fun () ->
        let c, t = match Hashtbl.find_opt paint_kinds k with
          | Some p -> p | None -> let p = (ref 0, ref 0.) in Hashtbl.replace paint_kinds k p; p in
        incr c; t := !t +. (Unix.gettimeofday () -. t0))
  end
let () = bar_timed := (fun k f -> let r = ref false in paint_timed 0 k (fun () -> r := f ()); !r)
let same_key a b = List.length a = List.length b && List.for_all2 ( == ) a b
(* (ARIADNE_DEBUG: the window's frames, painted or copied, and its time in
   them, told every 10 s) *)
let painted_before = ref 0
let frames_painted = ref 0 and frames_kept = ref 0 and frames_time = ref 0. and frames_told = ref 0.
(* of which the page's items drawn (the frames painted, not copied) *)
let paint_time = ref 0.
(* the page's box in the window (its frame, its bar): the whole window,
   just past its edges, in full screen *)
(* (top: the toolbar's height, in the window's pixels) *)
let page_box ~full ~top width height =
  let x, y, h = if full then (-1, -1, height + 2) else (4, top, height - top - 24) in
  (x, y, (if full then width + 14 else width - 8), h)
(* the text control with the keys: its node, its selection, its text; a
   count that grows when one changes, in the painting's key: a page the
   same otherwise is not copied then *)
let focus_last : (Dom.node * (int * int * int) * string) option ref = ref None and focus_gen = ref 0
let focus_key (focus : Dom.node option) =
  let now = Option.map (fun n -> (n, Forms.selection n, Forms.text n)) focus in
  let same = match !focus_last, now with
    | None, None -> true
    | Some (n, c, v), Some (n', c', v') -> n == n' && c = c' && String.equal v v'
    | _ -> false in
  if not same then (focus_last := now; incr focus_gen);
  !focus_gen
(* what the form controls painted show (their text, mark, caret), by node:
   painted from their state, which a page's items do not tell (a value set by
   a script leaves its control's item as it was). [controls_drawn]: in this
   frame; [controls_kept]: in the frame kept, the text control with the keys
   then beside *)
let controls_drawn : (int, Forms.shown * (int * int * int) option * string) Hashtbl.t ref = ref (Hashtbl.create 16)
let controls_kept = ref (Hashtbl.create 16) and focus_kept : Dom.node option ref = ref None
let control_state focus (n : Dom.node) =
  (Forms.shown n, (match focus with Some f when f == n -> Some (Forms.selection n) | _ -> None),
   (* (a file input's files' names, after its button) *)
   if Forms.kind n = Forms.Chooser then Forms.chosen_label n else "")
(* where a page's controls show other than in the frame kept, in the page;
   None: not told so (one in a transformed group; [refocused]: the text
   control with the keys, or its caret, another, in a frame's page) *)
let controls_damage ~refocused ~focus ~(doc : Dom.node) (items : Layout.item array) =
  let rects = ref [] and whole = ref false and seen = Hashtbl.create 8 in
  let rec go grouped items = Array.iter (fun (it : Layout.item) -> match it with
      | Control { x; y; w; h; node; pt; pb; _ } ->
        Hashtbl.replace seen node.id ();
        (match Hashtbl.find_opt !controls_kept node.id with
         | Some was when was <> control_state focus node ->
           if grouped then whole := true else rects := (x - 1, y - pt - 1, w + 2, h + pt + pb + 2) :: !rects
         | _ -> ())
      | Group g -> go true g.items
      | _ -> ()) items in
  go false items;
  (* (one of another document's, the page's or a frame's: not this one's to
     paint) *)
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let here (n : Dom.node option) = match n with Some n -> Hashtbl.mem seen n.id || root n != doc | None -> true in
  if !whole || (refocused && not (here !focus_kept && here focus)) then None else Some !rects
(* (Gui.run ~clear:false, Gui.scroll ~fill:false: the window's frames
   draw all of it, the page's box but when kept. A frame that shows the
   page as the last did, nothing over it in either (a menu, a popup, the
   find's marks, a focus ring...), and the same window's pixels: its box
   left as it is, not filled, copied, nor compared (Gui.unchanged) --
   three passes of 2 MB, half of a frame's 6 ms on a Pi. last_clean: the
   last frame left the page alone in its box; last_g: its pixels) *)
let last_clean = ref false and last_g : Gfx.t option ref = ref None and box_skipped = ref false
(* (and where a frame that left its box drew in it: the page's changed rectangles) *)
let box_parts : (int * int * int * int) list ref = ref []
(* (ARIADNE_STATS: each thread's processor time at the last summary) *)
let stats_threads : (int * string * int) list ref = ref []
(* (and the collector's counters then) *)
let stats_gc = ref (Gc.quick_stat ())
(* (ARIADNE_DEBUG: a slow frame's phases, each from the one before) *)
let frame_marks : (string * float) list ref = ref []
let mark name = if debug then frame_marks := (name, Unix.gettimeofday ()) :: !frame_marks

(* a layout whose replayed boxes differ from the whole one (ARIADNE_LAYOUT_CHECK) *)
let () = Layout.on_check_fail := fun m -> Mynos.log (Printf.sprintf "ariadne: layout check failed: %s\n" m)

let () = if Sys.getenv_opt "ARIADNE_DUMP" <> None then Layout.keep_keys := true
let dump_at = ref (match Sys.getenv_opt "ARIADNE_DUMP" with
    | Some v -> (match String.rindex_opt v ':' with
        | Some i -> Option.map (fun t -> (String.sub v 0 i, now () +. t))
                      (float_of_string_opt (String.sub v (i + 1) (String.length v - i - 1)))
        | None -> None)
    | None -> None)

(* ARIADNE_EVAL=path:seconds (a debugging aid, as ARIADNE_DUMP): the
   script in path run in the shown page that long after the start, what
   it prints and its value in the trace (ARIADNE_DEBUG) *)
let eval_at = ref (match Sys.getenv_opt "ARIADNE_EVAL" with
    | Some v -> (match String.rindex_opt v ':' with
        | Some i -> Option.map (fun t -> (String.sub v 0 i, now () +. t))
                      (float_of_string_opt (String.sub v (i + 1) (String.length v - i - 1)))
        | None -> None)
    | None -> None)

(* the hyperlink a click activates (the HTML Standard's: the click
   event's target, or its nearest ancestor in the flat tree, an a or area
   element with an href): not the box drawn last there, so a link under
   another element (an overlay, a dialog) is not followed through it *)
(* a node's nearest inclusive ancestor in the flat tree (its slot, a
   shadow root's host) that [ok] takes *)
let rec flat_ancestor ok (n : Dom.node) =
  if ok n then Some n
  else match Nodes.find_slot n with
    | Some s -> flat_ancestor ok s
    | None ->
      match n.parent with
      | Some p when Nodes.is_shadow_root p -> (match p.host with Some h -> flat_ancestor ok h | None -> None)
      | Some p -> flat_ancestor ok p
      | None -> None

(* the window's last hit test: the page, the point, the element there *)
let hit_memo : (Layout.page * int * int * Dom.node option) option ref = ref None

let anchor_of = flat_ancestor (fun n -> (Dom.is_html n "a" || Dom.is_html n "area") && Dom.attr n "href" <> None)

(* a javascript: link followed: its script run by the page (its
   Location's navigation: the HTML Standard's javascript: URL); a page
   without scripts has no realm to run it in: nothing happens there *)
let run_javascript_url s url =
  ignore (Scripts.eval s ~name:"javascript: URL" (Printf.sprintf "window.location.href = %s" (Scripts.js_string url)));
  Scripts.refresh_pending s                    (* (its task: a timer) *)

let window first =
  (* (the history and bookmarks read before the first tab's page: the
     start page lists the bookmarks) *)
  Lazy.force places_loaded;
  Lazy.force memory_watch;
  let lock = Mutex.create () in
  (* pages loaded, each for the tab that asked (its load's number) *)
  let arrived : (int * loaded) list ref = ref [] in
  let loads = ref 0 in
  (* the window's first size: 900 x 640, or less on a smaller screen
     (the owner's 1024 x 600 panel: a 640 high window, its foot off the
     screen, the status line and a page's docked windows, Gmail's
     Compose, out of sight); room left for the top bar and the title *)
  let win_w, win_h =
    match (try let d = Display.connect () in Some (Display.call d Display.Info) with _ -> None) with
    | Some (sw, sh) when sw > 0 && sh > 0 -> (max 400 (min 900 (sw - 16)), max 300 (min 640 (sh - 56)))
    | _ -> (900, 640) in
  (* the page's width in the window's first size: the first page is laid
     out once, at the width it is shown *)
  let page_width = ref (win_w - 8 - 14) in
  let page_height = ref (win_h - 28 - 44 - 24) in
  let tab_count = ref 0 in    (* the view's (vh), as last drawn *)
  let new_tab () = { tab_id = (incr tab_count; !tab_count); shown = load "about:start"; address = ""; loading = None; back = []; forward = [];
                     want_scroll = None; arrival_scroll = None; fetching = Loader.new_progress (); hover = None; focus = None; popup = None; bubble = None; scroll = 0; hscroll = 0; sel = None; find = None; find_cur = 0;
                     shown_at = now (); discarded = None } in
  (* the tabs, in their order; the one shown *)
  (* navigations (their numbers) that ended without a page (lock): those
     that became downloads, and those that failed (logged) *)
  let no_page = ref [] in
  let st0 = new_tab () in
  st0.address <- first;
  let tabs = ref [ st0 ] and cur = ref st0 in
  let start ?post ?referrer ?user ?(tab = !cur) url =
    let st = tab in
    incr loads;
    let n = !loads in
    st.loading <- Some (url, n);
    st.address <- url;
    let progress = Loader.new_progress () in
    st.fetching <- progress;
    let width = !page_width and height = !page_height in
    let ended _ = Mutex.protect lock (fun () -> no_page := n :: !no_page) in
    ignore (Thread.create (fun () -> Loader.name_thread "page load";
        (* given to the window once parsed and styled (laid out here, for
           the width the window has now), before its scripts; an answer
           that is a download: saved, the page shown staying *)
        try
          ignore (load ?post ~tab:st.tab_id ~progress ~on_download:ended ?referrer ?user url
                    ~committed:(fun () ->
                        (* the navigation commits (the HTML Standard: the
                           old document unloaded): the page it leaves runs
                           no more scripts, its frames' neither (it stays
                           shown until this one is) *)
                        if (match st.loading with Some (_, m) -> m = n | None -> false) then begin
                          trace "navigation to %s: the scripts of %s stopped" url st.shown.response.url;
                          stop_scripts st.shown
                        end)
                    ~early:(fun l ->
              ignore (layout_at l ~width ~height);
              Mutex.protect lock (fun () -> arrived := (n, l) :: !arrived)))
        with
        | Loader.Downloaded _ -> ()
        (* (a failure: the navigation over, the page shown staying; not its
           tab loading for good, the thread gone) *)
        | e ->
          Mynos.log (Printf.sprintf "ariadne: the page %s not loaded: %s\n" url (Printexc.to_string e));
          ended ()) ()) in
  (* a hyperlink downloaded (its download attribute): bytes in hand (a
     blob's), a data: URL's, or fetched *)
  let download_link url name data =
    ignore (Thread.create (fun () -> Loader.name_thread "download";
        match data, Url.scheme_of url with
        | Some d, _ -> ignore (Loader.save_download ~url ~name:(Loader.name_for ~url ~suggested:(Some name) ~cd:None) d)
        | None, Some "data" ->
          let r = Loader.load url in
          ignore (Loader.save_download ~url ~name:(Loader.name_for ~url ~suggested:(Some name) ~cd:None) r.Loader.body)
        | None, _ ->
          (try ignore (Loader.load ~download:(if String.trim name = "" then None else Some name) url)
           with Loader.Downloaded _ -> ())) ()) in
  (* the page shown's URL as it is now (pushState's), as the tab's history
     keeps it *)
  let here_url st = match st.shown.session with
    | Some { Scripts.dom = { url_here = Some u; _ }; _ } -> u
    | _ -> st.shown.response.url in
  (* [referrer]: the page it was asked from (a link, a form, a script);
     [user]: the user's (an address typed, a click) *)
  let go ?post ?referrer ?user ?(tab = !cur) url =
    let st = tab in
    st.back <- (here_url st, (if st == !cur then !offset else st.scroll)) :: st.back;
    st.forward <- [];
    st.arrival_scroll <- Some 0;
    st.focus <- None; st.popup <- None;
    start ?post ?referrer ?user ~tab url in
  (* a tab: opened (after the one shown, and shown), shown, closed (the
     last one closed: a fresh one) *)
  let show t = if t != !cur then (!cur.scroll <- !offset; cur := t; t.want_scroll <- Some t.scroll) in
  let open_tab ?(shown = true) url =
    let t = new_tab () in
    let rec after = function
      | x :: r when x == !cur -> x :: t :: r
      | x :: r -> x :: after r
      | [] -> [ t ] in
    tabs := after !tabs;
    if url <> "about:start" then go ~tab:t url;
    if shown then show t;
    t in
  (* a navigation to a target (the HTML Standard's rules for choosing a
     navigable), from the tab's page or from a frame: "" or _self that
     page's, _top or _parent the tab's, _blank a new tab, a name the tab's
     frame of that name (none: a new tab). From a sandboxed frame, only
     what its flags allow (the HTML Standard's "allowed by sandboxing to
     navigate"): itself and its descendants; the top with
     allow-top-navigation (-by-user-activation, the user's); a new tab
     with allow-popups *)
  let navigate_to ?(tab = !cur) ?frame ?(user = true) target nav =
    let go_frame f =
      f.current <- (match nav with `Get u -> Src u | `Post (u, b) -> Post (u, b));
      start_frame f in
    let referrer = match frame with Some f -> f.fpage.response.url | None -> tab.shown.response.url in
    let go_tab () = match nav with
      | `Get u -> go ~referrer ~user:true ~tab u | `Post (u, b) -> go ~referrer ~user:true ~tab ~post:b u in
    let url = match nav with `Get u | `Post (u, _) -> u in
    let flags = match frame with
      | Some f -> (match Mutex.protect frames_lock (fun () -> f.child) with Some c -> c.sandbox | None -> frame_sandbox f)
      | None -> tab.shown.sandbox in
    let has x = List.mem x flags in
    let top_flag = if user then "top-navigation-user" else "top-navigation" in
    let blocked = flags <> [] && match String.lowercase_ascii target with
      | "" | "_self" -> false
      | "_top" -> frame <> None && has top_flag
      | "_parent" -> (match frame with
          | Some f -> if f.fpage == tab.shown then has top_flag else has "navigation"
          | None -> false)
      | "_blank" -> has "auxiliary-navigation"
      | name ->
        let own = match frame with
          | Some f -> Option.bind (Mutex.protect frames_lock (fun () -> f.child)) (fun c -> frame_named c name)
          | None -> frame_named tab.shown name in
        if own <> None then false
        else if frame_named tab.shown name <> None then has "navigation"
        else has "auxiliary-navigation" in
    if blocked then trace "navigation to %s (target %S) blocked: a sandboxed document's" url target
    else
    match String.lowercase_ascii target with
    | "" | "_self" -> (match frame with Some f -> go_frame f | None -> go_tab ())
    | "_top" | "_parent" -> go_tab ()
    | "_blank" -> ignore (open_tab url)
    | _ ->
      let own = match frame with
        | Some f -> Option.bind (Mutex.protect frames_lock (fun () -> f.child)) (fun c -> frame_named c target)
        | None -> None in
      (match (match own with Some g -> Some g | None -> frame_named tab.shown target) with
       | Some f -> go_frame f | None -> ignore (open_tab url)) in
  let nav_of = function Forms.Get u -> `Get u | Forms.Post (u, b) -> `Post (u, b) in
  let close_tab t =
    let rec others prev = function
      | x :: r when x == t -> (List.rev prev, r)
      | x :: r -> others (x :: prev) r
      | [] -> (List.rev prev, []) in
    let before, after = others [] !tabs in
    close_page t.shown;
    t.loading <- None;
    tabs := before @ after;
    if !tabs = [] then tabs := [ new_tab () ];
    if t == !cur then begin
      (* the one after it, else the one before *)
      cur := (match after, List.rev before with x :: _, _ -> x | [], x :: _ -> x | [], [] -> List.hd !tabs);
      !cur.want_scroll <- Some !cur.scroll
    end in
  (* memory short (memory_watch): the page of a tab not shown closed, the
     one shown least recently, its scripts' memory freed with it in jsd
     (five heavy tabs, 1.6 GB of QuickJS's heaps, filled a 4 GB machine
     with Ariadne's: the kernel ended jsd, the largest, and every tab's
     scripts with it; mynos-2o8l). Not a tab loading, nor one whose page
     or frames play media, hold the microphone or are in a call. One at a time, 20 s
     apart: the memory a closed page leaves comes back in a while *)
  let last_discard = ref 0. in
  let discard () =
    let rec busy (l : loaded) =
      (match l.session with
       | Some s -> s.Scripts.dom.Dom_api.mic_live || s.Scripts.dom.Dom_api.cam_live || s.Scripts.dom.Dom_api.rtc_live || s.Scripts.dom.Dom_api.media_playing ()
       | None -> false)
      || List.exists (function Some c -> busy c | None -> false)
        (Mutex.protect frames_lock (fun () -> Hashtbl.fold (fun _ f acc -> f.child :: acc) l.frames [])) in
    if now () -. !last_discard >= 20. then
      match List.filter (fun t -> t != !cur && t.discarded = None && t.loading = None && t.shown.session <> None
                                  && not (busy t.shown)) !tabs
            |> List.sort (fun a b -> compare a.shown_at b.shown_at) with
      | t :: _ ->
        last_discard := now ();
        let url = t.shown.response.url in
        Mynos.log (Printf.sprintf "ariadne: memory short (%d MB free): the tab of %s discarded, loaded again when shown\n"
                     (free_mb ()) (if String.length url > 80 then String.sub url 0 80 else url));
        t.discarded <- Some (url, t.scroll, t.shown.title);
        close_page t.shown;
        t.shown <- load "about:blank";
        (* (what it held given back at the next look: a compaction) *)
        last_compact := 0.
      | [] -> () in
  (* the heap given back (a compaction: every domain stops meanwhile, 0.4
     to 0.9 s on x86-64 for 700 MB); memory short: given back first, a tab
     discarded only if that was done in the last 30 s *)
  let compact why =
    let f0 = free_mb () and h0, _ = heap_mb () and t0 = now () in
    Gc.compact ();
    let h1, _ = heap_mb () in
    heap_floor := h1; last_compact := now (); Atomic.set memory_short false; Atomic.set compact_due false;
    Mynos.log (Printf.sprintf "ariadne: heap given back (%s) in %.0f ms: %d -> %d MB, the system's free %d -> %d MB\n"
                 why ((now () -. t0) *. 1000.) h0 h1 f0 (free_mb ())) in
  (* (the watcher's flag read again here: what a compaction gave back
     since it looked) *)
  let maintain () =
    if Atomic.get memory_short && (let f = free_mb () in f >= 0 && f < discard_mb) then
      (if now () -. !last_compact >= 30. then compact "memory short" else discard ())
    else if Atomic.get compact_due then (Atomic.set compact_due false; compact "idle") in
  (* a form sent: by a button, or by Enter in a field (with the form's
     first submit button) *)
  (* an event for the page's scripts: whether its default action stays *)
  (* (the page whose document holds it: the shown page's, or a frame's) *)
  let event ?at node typ =
    match (page_of_node !cur.shown node).session with Some s -> Scripts.event ?at s node typ | None -> true in
  (* the user changed a text control's selection (a drag, a double click,
     Shift with a move, Ctrl+A): the HTML Standard's "queue an element task
     to fire select" at it; a caret's move (collapsed), none, as browsers *)
  let user_selected (node : Dom.node) =
    let s, e, _ = Forms.selection node in
    if s < e then
      match (page_of_node !cur.shown node).session with
      | Some sn -> Scripts.post sn (fun () -> ignore (Scripts.event sn node "select"))
      | None -> () in
  (* ---- a file input's picker (Gui's file picker, a modal panel over the
     window): the input it is for and that page's scripts; its answer,
     given to the page in a frame that has its tree. The page has no
     pointer nor keys meanwhile ---- *)
  let chooser_id = 9101 in
  let chooser : (Dom.node * Scripts.session option) option ref = ref None in
  let chooser_answer : (Dom.node * Scripts.session option * Gui.picked) option ref = ref None in
  let open_chooser ?session (node : Dom.node) =
    if debug then trace "file picker: for %s (%s)" (Dom.name node) (if session = None then "no scripts" else "its scripts");
    if !chooser = None then begin
      chooser := Some (node, session);
      let dir = match Hashtbl.find_opt Nodes.chosen_files node.id with
        | Some (f :: _) -> f.Nodes.path | _ -> Url.home in
      Gui.open_file_picker ~title:"A file for the page" ~dir ~filter:(Forms.accepts node) chooser_id
    end in
  (* (chosen: the input's files, then input and change; cancelled:
     cancel. The HTML Standard's "update the file selection") *)
  let apply_choice (node : Dom.node) session answer =
    let files () = match answer with
      | Gui.Picked path ->
        let size, mtime = try let s = Unix.stat path in (s.Unix.st_size, s.Unix.st_mtime) with Unix.Unix_error _ -> (0, 0.) in
        Hashtbl.replace Nodes.chosen_files node.id [ { Nodes.path; cname = Filename.basename path; csize = size; cmtime = mtime } ];
        incr Nodes.chosen_gen
      | Gui.Cancelled -> () in
    match session with
    | Some s ->
      Scripts.post s (fun () ->
          files ();
          match answer with
          | Gui.Picked _ -> ignore (Scripts.event s node "fileInput"); ignore (Scripts.event s node "change")
          | Gui.Cancelled -> ignore (Scripts.event s node "cancel"))
    | None -> files () in
  let read_chosen path = try In_channel.with_open_bin path In_channel.input_all with Sys_error _ -> "" in
  (* (its form's page: the shown page, or a frame's, whose frame it then
     navigates, as the form's target says) *)
  let submit ?submitter node =
    let st = !cur in
    let l = page_of_node st.shown node in
    match l.session, Forms.form_of node with
    | Some s, Some _ ->
      (* the page's scripts: the HTML Standard's submission (its events, its
         entry list, its encodings); Enter in a field: implicit submission *)
      (match submitter with
       | Some b -> Scripts.submit_form s b
       | None -> Scripts.implicit_submit s node)
    | None, Some form ->
      let submitter = match submitter with Some s -> Some s | None -> Forms.default_button form in
      (* (validated, unless the form or its button says novalidate: the
         first control with a problem focused, its message shown; the
         form not sent) *)
      let validate = Dom.attr form "novalidate" = None
                     && (match submitter with Some b -> Dom.attr b "formnovalidate" = None | None -> true) in
      let first_problem = if not validate then None
        else List.find_map (fun n -> Option.map (fun m -> (n, m)) (Forms.problem n)) (Forms.submittable_elements form) in
      (match first_problem with
       | Some (n, m) ->
         (match Forms.kind n with
          | Forms.Field _ | Forms.Area -> st.focus <- Some n
          | _ -> st.focus <- None);
         st.bubble <- Some (n, m, Unix.gettimeofday () +. 6.)
       | None when List.mem "forms" l.sandbox -> trace "a form in a sandboxed document not sent (no allow-forms)"
       | None ->
         let boundary = "----AriadneFormBoundary" ^ String.init 16 (fun _ -> "0123456789abcdef".[Random.int 16]) in
         let nav = nav_of (Forms.submit ~base:l.base ?submitter ~read:read_chosen ~boundary form) in
         (match l.up with
          | Some f -> navigate_to ~frame:f (form_target ?submitter form l.doc) nav
          | None -> navigate_to ~tab:st (form_target ?submitter form l.doc) nav))
    | _, None -> () in
  let view_h = ref 600 in
  let held_keys = ref [] and held_released = ref [] in
  (* the frames drawn: their visible box, and their page's origin on the
     screen (the innermost first) *)
  let frames_drawn : (int * int * int * int * frame * loaded * Layout.page * int * int) list ref = ref [] in
  (* the frames' lives (made, loaded, refreshed, their messages, laid out)
     and their drawing, apart or together: a frame painted again only
     where it changed runs all frames' lives first (`Live), then draws
     what is needed from what they made (`Draw); else both (`All). Each
     frame drawn, by its element: its box, page, origins, its page as laid
     out and its scroll (what was drawn last time, to compare) *)
  let frame_mode = ref `All in
  let frames_prepared : (int, int * int * int * int * frame * loaded * Layout.page * int * int * Layout.page * int) Hashtbl.t =
    Hashtbl.create 8 in
  if first <> "about:start" then go first;
  (* a frame that fails (a service gone mid-call, a bug) logged and
     skipped: the browser and its tabs stay *)
  let guarded f ui st = try f ui st with
    | Gui.Quit -> raise Gui.Quit
    | e -> Mynos.log (Printf.sprintf "ariadne: a frame failed: %s\n" (Printexc.to_string e)); st in
  window_events ();
  (* (the young objects' space, 8 MB for 2: a layout's, a cascade's die in
     it. A quarter fewer reached the old space, whose collections are slow to
     come when pages change often: the heap's peak 423 MB for 679 on four
     heavy sites, the processor's time 6% less; mynos-h2cp) *)
  if Sys.word_size = 64 then Gc.set { (Gc.get ()) with Gc.minor_heap_size = 1 lsl 20 };
  (* (another machine's screen: its videos' pictures are seen later) *)
  if far_display then begin
    let before = !Gui.frame_hook in
    Gui.frame_hook := Some (fun wheeled t0 t1 -> Media.vrings_seen t1; Option.iter (fun f -> f wheeled t0 t1) before)
  end;
  chrome_read ();
  Gui.run ~scale:false ~title:(if !Loader.private_mode then "Ariadne (private)" else "Ariadne") ~tick:0.1 ~settle:1. ~clear:false ~resizable:(400, 300) ~back:video_domain ~direct:layers_wanted win_w win_h st0 @@ guarded (fun ui _ ->
      (* the page's tree, unless its scripts have it now: then the page as
         last laid out, and nothing done to the tree this frame *)
      (* (its tab's, then the trees') *)
      let locked_tab = !cur.shown.tab in
      let locked = Scripts.try_page locked_tab in
      Atomic.set Scripts.window_wants (not locked);
      Fun.protect ~finally:(fun () -> if locked then Scripts.unlock_page locked_tab) (fun () ->
      let t_frame = now () in
      (* (a file picker open: the page gets no pointer, keys nor wheel; the
         picker has them, at the frame's end) *)
      let picker_input =
        if !chooser = None then None
        else begin
          let saved = (ui.Gui.keys, ui.Gui.clicked, ui.Gui.wheel, ui.Gui.buttons, ui.Gui.released, ui.Gui.held) in
          ui.Gui.keys <- []; ui.Gui.clicked <- false; ui.Gui.wheel <- 0; ui.Gui.buttons <- 0;
          ui.Gui.released <- []; ui.Gui.held <- [];
          Some saved
        end in
      (match !frame_picker_asked with
       | Some (n, cs) -> frame_picker_asked := None; open_chooser ~session:cs n
       | None -> ());
      (* (the picker's answer, from the last frame: to the page, before
         this one paints it) *)
      (match !chooser_answer with
       | Some (node, session, answer) when session <> None || locked ->
         chooser_answer := None; apply_choice node session answer;
         (* (a page without scripts: nothing else tells its painting the
            control changed) *)
         if session = None then (page_painted := None; last_clean := false)
       | _ -> ());
      if debug then frame_marks := [ ("start", Unix.gettimeofday ()) ];
      (* ARIADNE_DUMP=path:seconds: the shown page's layout as last made,
         written to path that long after the start (a page as its timers
         left it, which --layout does not wait for) *)
      (match !eval_at with
       | Some (path, at) when t_frame >= at ->
         eval_at := None;
         (match !cur.shown.session, In_channel.with_open_bin path In_channel.input_all with
          | Some s, code ->
            Option.iter (fun r -> trace "ARIADNE_EVAL: %s" r.Js.value) (Scripts.eval s ~name:"ARIADNE_EVAL" code);
            Scripts.refresh_pending s
          | None, _ -> trace "ARIADNE_EVAL: the page has no scripts"
          | exception Sys_error m -> trace "ARIADNE_EVAL: %s" m)
       | _ -> ());
      (match !dump_at with
       | Some (path, at) when t_frame >= at ->
         dump_at := None;
         (match !cur.shown.last with
          | Some p ->
            (* and where the page's widths go past its own: the elements
               wider than the page whose parent is not (what makes it
               overflow), named, with their box *)
            let idx = Layout.index p in
            let name (n : Dom.node) =
              let a k = match Dom.attr n k with Some v -> Printf.sprintf " %s=%S" k (if String.length v > 80 then String.sub v 0 80 else v) | None -> "" in
              Dom.name n ^ a "id" ^ a "class" ^ a "width" ^ a "style" in
            let l_styles = Option.map snd !cur.shown.styled in
            let over = Buffer.create 256 in
            let pw = !page_width in
            let seen = ref 0 in
            Dom.walk ~leave:ignore !cur.shown.doc ~enter:(fun n ->
                (match Layout.element_box idx n with
                 | Some _ when (incr seen; false) -> ()
                 | Some r when r.rx + r.rw > pw + 1 ->
                   let parent_over = match n.parent with
                     | Some ({ kind = Dom.Element _; _ } as p) ->
                       (match Layout.element_box idx p with Some pr -> pr.rx + pr.rw > pw + 1 | None -> false)
                     | _ -> false in
                   if not parent_over then begin
                     let len (l : Style.length) = match l with
                       | Style.Auto -> "auto" | Style.Len (p, 0.) -> Printf.sprintf "%gpx" p
                       | Style.Len (p, q) -> Printf.sprintf "%gpx+%g%%" p q in
                     let css = match Option.bind l_styles (fun st -> Style.get st n) with
                       | Some st -> Printf.sprintf " (width %s, min %s, max %s, display %s)" (len st.width) (len st.min_width)
                                      (len st.max_width) (Scripts.display_name st.display)
                       | None -> "" in
                     Printf.bprintf over "# wider than the page: %s at %d,%d %dx%d%s\n" (name n) r.rx r.ry r.rw r.rh css
                   end
                 | _ -> ());
                true);
            Printf.bprintf over "# page %d wide, %d elements with a box\n" pw !seen;
            (* (and what makes it scroll sideways: the box farthest right,
               within its clip, as page_wide counts) *)
            (match Array.fold_left (fun acc (h : Layout.hit) ->
                 let r = match h.hclip with Some (_, _, x1, _) -> min (h.hx + h.hw) x1 | None -> h.hx + h.hw in
                 match acc with Some (r0, _) when r0 >= r -> acc | _ -> Some (r, h)) None p.Layout.hits with
             | Some (r, h) ->
               Printf.bprintf over "# sideways extent %d (page_wide %d): %s at %d,%d %dx%d, clip %s\n" r (page_wide !cur.shown)
                 (name h.hnode) h.hx h.hy h.hw h.hh
                 (match h.hclip with Some (a, b, c, d) -> Printf.sprintf "%d,%d-%d,%d" a b c d | None -> "none")
             | None -> ());
            (* then the tree: each element, its display and its box (none
               shown inside a display: none), shadow trees too *)
            let tree = Buffer.create 4096 in
            let short (n : Dom.node) =
              let a k = match Dom.attr n k with
                | Some v -> Printf.sprintf " %s=%S" k (if String.length v > 60 then String.sub v 0 60 else v) | None -> "" in
              Dom.name n ^ a "id" ^ a "class" ^ a "hidden" ^ a "style" in
            (* (frames: their pages, by iframe, at any depth: outlined under
               their iframe, with their own styles and boxes, which are the
               frame's own coordinates) *)
            let frame_pages = Hashtbl.create 8 in
            let rec gather (pg : loaded) =
              Hashtbl.iter (fun id f -> match Mutex.protect frames_lock (fun () -> f.child) with
                  | Some c -> Hashtbl.replace frame_pages id c; gather c
                  | None -> ()) pg.frames in
            gather !cur.shown;
            let rec outline ?(idx = idx) ?(l_styles = l_styles) root depth0 =
              let depth = ref depth0 in
              Dom.walk root
                ~leave:(fun _ -> decr depth)
                ~enter:(fun n ->
                    incr depth;
                    match n.kind with
                    | Dom.Element _ when Buffer.length tree < 600_000 ->
                      let sto = Option.bind l_styles (fun st -> Style.get st n) in
                      let disp = match sto with Some st -> Scripts.display_name st.display | None -> "-" in
                      let more = match sto with
                        | Some st ->
                          (match st.position with Style.Absolute -> " absolute" | Style.Fixed -> " fixed" | Style.Relative -> " relative"
                                                | Style.Sticky -> " sticky" | Style.Static -> "")
                          ^ (if st.clipped then " clipped" else "") ^ (if st.opacity < 1. then Printf.sprintf " opacity %g" st.opacity else "")
                          ^ (if st.overflow_clip || st.scroll_x || st.scroll_y then
                               Printf.sprintf " overflow%s%s" (if st.scroll_x then " scroll-x" else "") (if st.scroll_y then " scroll-y" else (if st.overflow_clip then " clip" else "")) else "")
                        | None -> "" in
                      let box = match Layout.element_box idx n with
                        | Some r -> Printf.sprintf "%d,%d %dx%d" r.rx r.ry r.rw r.rh | None -> "no box" in
                      Printf.bprintf tree "%s%s [%s%s] %s\n" (String.make (2 * (!depth - 1)) ' ') (short n) disp more box;
                      (match n.shadow with
                       | Some r when disp <> "none" ->
                         Printf.bprintf tree "%s#shadow-root\n" (String.make (2 * !depth) ' ');
                         outline ~idx ~l_styles r (!depth + 1)
                       | _ -> ());
                      (match Hashtbl.find_opt frame_pages n.Dom.id with
                       | Some c when disp <> "none" ->
                         Printf.bprintf tree "%s#frame %s\n" (String.make (2 * !depth) ' ') c.response.url;
                         (match c.last with
                          | Some cp -> outline ~idx:(Layout.index cp) ~l_styles:(Option.map snd c.styled) c.doc (!depth + 1)
                          | None -> Printf.bprintf tree "%s(not laid out)\n" (String.make (2 * (!depth + 1)) ' '))
                       | _ -> ());
                      disp <> "none"
                    | Dom.Element _ -> false
                    | _ -> true) in
            outline !cur.shown.doc 0;
            (try Out_channel.with_open_bin path (fun oc -> Buffer.output_buffer oc over; output_string oc (Layout.dump ~deep:true p);
                                                  output_string oc "# the tree\n"; Buffer.output_buffer oc tree)
             with Sys_error m -> trace "dump: %s" m);
            (* and its canvases' bitmaps: path-canvas-ID.ppm, over white *)
            (match !cur.shown.session with
             | Some s ->
               let all = Mutex.protect Dom_api.canvas_lock (fun () -> Hashtbl.fold (fun id v acc -> (id, v) :: acc) s.Scripts.dom.canvases []) in
               List.iter (fun (id, (w, h, bgra, _)) ->
                   if w > 0 && h > 0 && String.length bgra >= w * h * 4 then
                     try Out_channel.with_open_bin (Printf.sprintf "%s-canvas-%d.ppm" path id) (fun oc ->
                         Printf.fprintf oc "P6\n%d %d\n255\n" w h;
                         let row = Bytes.create (w * 3) in
                         for y = 0 to h - 1 do
                           for x = 0 to w - 1 do
                             let o = 4 * (y * w + x) in
                             let a = Char.code bgra.[o + 3] in
                             let mix c = (c * a + 255 * (255 - a)) / 255 in
                             Bytes.set row (3 * x) (Char.chr (mix (Char.code bgra.[o])));
                             Bytes.set row (3 * x + 1) (Char.chr (mix (Char.code bgra.[o + 1])));
                             Bytes.set row (3 * x + 2) (Char.chr (mix (Char.code bgra.[o + 2])))
                           done;
                           output_bytes oc row
                         done);
                       trace "dump: canvas %d (%s), %dx%d" id
                         (match Dom.find (fun (n : Dom.node) -> n.id = id) !cur.shown.doc with
                          | Some n -> Option.value (Dom.attr n "class") ~default:"" | None -> "not in the document") w h
                     with Sys_error m -> trace "dump: %s" m) all
             | None -> ())
          | None -> ())
       | _ -> ());
      let g = ui.Gui.g and width = Gui.width ui and height = Gui.height ui in
      (* the screen's size (asked once) and the window's, for the pages
         (CSSOM View's screen and outer sizes) *)
      (let sw, sh = match !screen_size with
          | Some s -> s
          | None -> let s = (try Display.call ui.Gui.window.Display.display Display.Info with _ -> (0, 0)) in screen_size := Some s; s in
       Atomic.set Dom_api.window_info (sw, sh, width, height));
      (* a page arrived: shown, if it is the one asked for last *)
      (* navigations that ended without a page (downloads, failures): over
         (the page shown stays) *)
      (let over = Mutex.protect lock (fun () -> let b = !no_page in no_page := []; b) in
       List.iter (fun t -> match t.loading with
           | Some (_, m) when List.mem m over ->
             t.loading <- None; t.arrival_scroll <- None;
             if not (t == !cur && ui.Gui.field = 1) then t.address <- t.shown.response.url
           | _ -> ()) !tabs);
      (* getUserMedia's asks of the tab shown's page: answered at once (no
         microphone; the origin's choice made already), else asked in the
         status line (Allow, Block); those of tabs not shown wait *)
      (* (WPT's testdriver's set_permission, the runner's only: the
         origin's choice made, before its asks are answered) *)
      (match !cur.shown.session with
       | Some s when locked && s.Scripts.dom.mic_test <> None ->
         let origin = Scripts.origin !cur.shown.response.url in
         (match s.dom.mic_test with
          | Some "granted" -> Hashtbl.replace mic_choice origin true
          | Some "denied" -> Hashtbl.replace mic_choice origin false
          | _ -> Hashtbl.remove mic_choice origin);
         s.dom.mic_test <- None
       | _ -> ());
      (match !cur.shown.session with
       | Some s when locked && s.Scripts.dom.mic_asks <> [] && (match !mic_bar with Some (b, _, _) -> b != s | None -> true) ->
         let answer id a = ignore (Scripts.eval s ~name:"microphone" ~entry:"__micAnswer" (Printf.sprintf "[%d, %S]" id a)) in
         let origin = Scripts.origin !cur.shown.response.url in
         (match s.dom.mic_asks with
          | id :: rest ->
            s.dom.mic_asks <- rest;
            let what = ask_what s id in
            let audio = what <> "video" and video = what <> "audio" in
            (* (each device's choice; both asked: allowed if both are) *)
            let choice = match (if audio then Hashtbl.find_opt mic_choice origin else Some true),
                               (if video then Hashtbl.find_opt cam_choice origin else Some true) with
              | Some false, _ | _, Some false -> Some false
              | Some true, Some true -> Some true
              | _ -> None in
            if (audio && not (mic_has ())) || (video && not (cam_has ())) then answer id "none"
            else (match choice with
                | Some true -> answer id "granted"
                | Some false -> answer id "denied"
                (* (WPT's runner: no one to ask, the asks allowed, as the
                   other browsers' runners set them: Chrome's
                   --use-fake-ui-for-media-stream) *)
                | None when Dom_api.test_driver -> answer id "granted"
                | None -> mic_bar := Some (s, id, origin))
          | [] -> ())
       | _ -> ());
      (* the tabs' titles, as their pages' scripts set them *)
      if locked then List.iter (fun t -> refresh_title t.shown) !tabs;
      (* history: each tab's page (the web's, a file), once a page is shown
         and answered: a visit when its address changes (a page, a script's
         pushState), its title when it learns it *)
      List.iter (fun t ->
          let l = t.shown in
          if t.loading = None && Loader.ok l.response then begin
            let url = fst (Url.strip_fragment l.response.url) and title = l.title in
            (* (a title that keeps changing, a chat's count, a clock:
               written at most once a minute) *)
            match Hashtbl.find_opt recorded t.tab_id with
            | Some (u, ti, at) when u = url ->
              if ti <> title && title <> "" && now () -. at >= 60. then begin
                Hashtbl.replace recorded t.tab_id (url, title, now ());
                Option.iter history_add (Places.visit ~count:false ~now:(now ()) url title)
              end
            | _ ->
              Hashtbl.replace recorded t.tab_id (url, title, (if title = "" then 0. else now ()));
              Option.iter history_add (Places.visit ~now:(now ()) url title)
          end) !tabs;
      (* pages arrived: each shown in the tab that asked for it last (one
         no tab waits for any more: closed) *)
      if locked then
        List.iter (fun (n, l) ->
            match List.find_opt (fun t -> match t.loading with Some (_, m) -> m = n | None -> false) !tabs with
            | Some t ->
              let asked = match t.loading with Some (u, _) -> u | None -> l.response.url in
              (* an address the user is typing stays (a page arriving
                 meanwhile, a redirect, does not overwrite it) *)
              let typing = t == !cur && ui.Gui.field = 1
                           && fst (Url.strip_fragment t.address) <> fst (Url.strip_fragment t.shown.response.url) in
              close_page t.shown;
              t.shown <- l; t.loading <- None; t.hscroll <- 0; t.sel <- None;
              fetch_pictures l;
              if not typing then
                t.address <- l.response.url ^ (match snd (Url.strip_fragment asked) with
                    | Some f -> "#" ^ f | None -> "");
              (* the scroll the navigation asked for, now (the top) *)
              t.want_scroll <- Some (Option.value t.arrival_scroll ~default:0);
              t.arrival_scroll <- None
            | None -> close_page l)
          (List.rev (Mutex.protect lock (fun () -> let a = !arrived in arrived := []; a)));
      (* pages whose scripts have run since they were shown: the window's
         their session *)
      if locked then
        List.iter (fun t -> if t.shown.scripts_done && not t.shown.attached then
                      attach t.shown ~width:(fun () -> !page_width) ~height:(fun () -> !view_h)) !tabs;
      (* the whole screen while the page's document has a fullscreen
         element (the Fullscreen API's): the window's, the page all of it,
         no tabs, bar or status line (their clicks and keys held from
         them); Escape leaves it (the page's fully exited) *)
      if List.mem "\027[23~" ui.Gui.keys then begin
        ui.Gui.keys <- List.filter (fun k -> k <> "\027[23~") ui.Gui.keys;
        user_full := not !user_full
      end;
      let full =
        if not locked then !full_on
        else !user_full ||
          let doc = (!cur).shown.doc in
          let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
          Hashtbl.fold (fun _ n acc -> acc || root n == doc) Nodes.fullscreen false in
      if full <> !full_on then begin
        full_on := full;
        (try Display.fullscreen ui.Gui.window full with Ipc.Remote_error _ | Mynos.Error _ -> ());
        if full then ui.Gui.field <- 0
      end;
      (* (Escape: a page's full screen left; the user's, F11's, the page
         keeps it, as browsers do: Gmail's Compose closed by it) *)
      if full && not !user_full && List.mem "\027" ui.Gui.keys then begin
        ui.Gui.keys <- List.filter (fun k -> k <> "\027") ui.Gui.keys;
        match (!cur).shown.session with
        | Some s -> Scripts.fullscreen_exit s
        | None -> ()
      end;
      (let p = (ui.Gui.mx, ui.Gui.my) in
       if p <> !last_pointer_at then (last_pointer_at := p; last_pointer_move := now ()));
      let chrome_input = (ui.Gui.clicked, ui.Gui.keys) in
      if full then (ui.Gui.clicked <- false; ui.Gui.keys <- []);
      (* the tabs: a strip of their titles, each closed by its x; + opens
         one; Ctrl-T opens one (its address to type), Ctrl-W closes this *)
      (* (the toolbar's scale, the user's: read again when the window gets
         the focus, as Gui.run reads its programs') *)
      if ui.Gui.focused && not !chrome_focused then chrome_read ();
      chrome_focused := ui.Gui.focused;
      let strip_h = 28 in
      let top = cs (strip_h + 44) in
      (* the window's background (Gui.run ~clear:false), but in the page's box *)
      (let bx, by, bw, bh = page_box ~full ~top width height in
       Gfx.fill g 0 0 width (max 0 by) Gui.background;
       Gfx.fill g 0 (by + bh) width (height - by - bh) Gui.background;
       Gfx.fill g 0 by (max 0 bx) bh Gui.background;
       Gfx.fill g (bx + bw) by (width - bx - bw) bh Gui.background);
      (* (the strip's and the bar's grounds in the window's pixels: to its
         edge whatever the scale's rounding) *)
      Gfx.fill g 0 0 width (cs strip_h) (strip_colour ());
      Gfx.fill g 0 (cs strip_h) width (cs (strip_h + 40) - cs strip_h) (bar_colour ());
      in_chrome ui (fun () ->
      let module Gfx = Scaled_gfx in
      let width = Gfx.width_of g in
      let n = List.length !tabs in
      (* (a private window's word at the strip's end) *)
      let badge = if !Loader.private_mode then 72 else 0 in
      if badge > 0 then ignore (Gfx.text ~bold:true g (width - badge + 4) 9 "Private" 0xE2D3F7);
      let tab_w = max 60 (min 220 ((width - 44 - badge) / max 1 n)) in
      List.iteri (fun i t ->
          let tx = 4 + i * tab_w in
          if tx + tab_w <= width - 36 - badge then begin
            let shown = t == !cur in
            Gfx.fill g tx 4 (tab_w - 2) (strip_h - 4) (if shown then bar_colour () else tab_off_colour ());
            let title = match t.loading with
              | Some (u, _) -> "loading " ^ u
              | None -> match t.discarded with
                | Some (_, _, title) when title <> "" -> title
                | _ -> if t.shown.title <> "" then t.shown.title else if t.address <> "" then t.address else "New tab" in
            let live = match t.shown.session with Some s -> s.Scripts.dom.mic_live || s.dom.cam_live | None -> false in
            if live then Gfx.fill g (tx + 7) 12 8 8 0xE53935;
            let title_x = if live then tx + 12 else tx in
            ignore (Gfx.text ~max:(max 1 ((tab_w - 30 - (if live then 12 else 0)) / Gfx.char_w)) g (title_x + 8) 9 title
                      (if shown then 0xFFFFFF else 0xB8C7D6));
            let cx = tx + tab_w - 20 in
            let over_x = Gui.hovered ui cx 6 16 18 in
            ignore (Gfx.text g (cx + 4) 9 "x" (if over_x then 0xFFFFFF else 0x8FA3B8));
            if ui.Gui.clicked then begin
              let px, py = ui.Gui.press in
              if px >= cx && px < cx + 16 && py >= 4 && py < strip_h then close_tab t
              else if px >= tx && px < tx + tab_w - 2 && py >= 4 && py < strip_h then show t
            end
          end) !tabs;
      let plus_x = min (4 + n * tab_w + 4) (width - 32 - badge) in
      if Gui.button ~h:20 ui plus_x 4 26 "+" then (ignore (open_tab "about:start"); ui.Gui.field <- 1));
      if List.mem "\020" ui.Gui.keys then (ignore (open_tab "about:start"); ui.Gui.field <- 1);
      if List.mem "\023" ui.Gui.keys then close_tab !cur;
      (* Ctrl-Shift-N: a private window. (The keymap's Shift comes before
         its Ctrl: the key is "N", Ctrl held, Gui's modifiers say) *)
      if List.mem "N" ui.Gui.keys && snd (Gui.modifiers ui) then begin
        ui.Gui.keys <- List.filter (fun k -> k <> "N") ui.Gui.keys;
        open_private ""
      end;
      (* a tab discarded, shown again: loaded again, where it was scrolled *)
      (match !cur.discarded with
       | Some (u, sc, _) -> !cur.discarded <- None; !cur.arrival_scroll <- Some sc; start ~tab:!cur u
       | None -> ());
      !cur.shown_at <- now ();
      if Atomic.get memory_short || Atomic.get compact_due then maintain ();
      let st = !cur in
      (* (the page's zoom: its CSS pixel's size in the window's) *)
      let z = page_zoom st.shown in
      (* the bar: Back, Forward, Reload or Stop, the address, Go *)
      (* the window's menu open: its keys and clicks (none the page's) *)
      (match !menu with
       | Some (mx0, my0, entries) ->
         let (mw, mh) = menu_size entries in
         let rows = List.filter_map Fun.id entries in
         let n = List.length rows in
         let run i = let e = List.nth rows i in menu := None; if e.mon then e.mdo () in
         List.iter (fun k -> match k with
             | "\027[B" -> menu_sel := (if !menu_sel + 1 >= n then 0 else !menu_sel + 1)
             | "\027[A" -> menu_sel := (if !menu_sel <= 0 then n - 1 else !menu_sel - 1)
             | "\r" | "\n" -> if !menu_sel >= 0 && !menu_sel < n then run !menu_sel else menu := None
             | "\027" -> menu := None
             | _ -> ()) ui.Gui.keys;
         ui.Gui.keys <- [];
         (* (the row at a point: its entry's number among the rows) *)
         let row_at x y =
           if x < mx0 || x >= mx0 + mw || y < my0 + 4 || y >= my0 + mh - 4 then None
           else
             let rec go i yy = function
               | [] -> None
               | Some _ :: rest -> if y < yy + menu_row then Some i else go (i + 1) (yy + menu_row) rest
               | None :: rest -> if y < yy + menu_gap then None else go i (yy + menu_gap) rest in
             go 0 (my0 + 4) entries in
         (match row_at ui.Gui.mx ui.Gui.my with Some i -> menu_sel := i | None -> ());
         if ui.Gui.clicked then begin
           let px, py = ui.Gui.press in
           ui.Gui.clicked <- false;
           match row_at px py with Some i -> run i | None -> menu := None
         end
       | None -> ());
      let busy = in_chrome ui (fun () ->
      let module Gfx = Scaled_gfx in
      let width = Gfx.width_of g in
      let back = Gui.button ui 6 (strip_h + 7) 34 "<" || take_nav `Back
      and fwd = Gui.button ui 44 (strip_h + 7) 34 ">" || take_nav `Forward in
      (* loading (the page coming, or the one shown until it settles): a
         spinner in the button, which stops it *)
      let page_settles l =
        if not l.settled && l.window_loaded then begin
          let got, asked = Loader.counts l.progress in
          if got >= asked then (l.settled <- true; trace "page %s: settled (%d of %d requests)" l.response.url got asked)
        end in
      if st.loading = None then page_settles st.shown;
      let busy = st.loading <> None || not st.shown.settled in
      let reload = Gui.button ui 82 (strip_h + 7) 70 (if busy then "" else "Reload") || take_nav `Reload in
      if busy then begin
        (* eight dots in a ring, the lit one going round; "Stop" beside *)
        let cx = 82 + 18 and cy = strip_h + 7 + 12 in
        let lit = int_of_float (now () *. 10.) mod 8 in
        for i = 0 to 7 do
          let a = float_of_int i *. Float.pi /. 4. in
          let x = cx + int_of_float (Float.round (5. *. cos a)) and y = cy + int_of_float (Float.round (5. *. sin a)) in
          let age = (lit - i + 8) mod 8 in
          Gfx.fill g (x - 1) (y - 1) 3 3 (Gfx.mix 0xFFFFFF 0x3A7DB8 (float_of_int age /. 8.))
        done;
        ignore (Gfx.text ~bold:true g (82 + 32) (strip_h + 7 + (26 - Gfx.char_h) / 2) "Stop" 0xFFFFFF)
      end;
      Lazy.force places_loaded;
      let zoom_w = if z = 1. then 0 else 56 in
      let star_w = 30 in
      let field_w = width - 158 - 64 - zoom_w - star_w in
      (* the bookmark star: filled, the page is bookmarked; a click, or
         Ctrl-D (not prevented by the page), bookmarks it or no more *)
      (let sx = 158 + field_w + 2 and sy = strip_h + 7 in
       let here = st.shown.response.url in
       let marked = Places.bookmarked here in
       let over = Gui.hovered ui sx sy (star_w - 4) 26 in
       Gfx.fill g sx sy (star_w - 4) 26 (if over then 0x3A7DB8 else bar_colour ());
       (* (Ariadne's own glyphs, in the window's pixels) *)
       let font = Fonts.get ~family:Fonts.Sans ~bold:false ~italic:false ~size:(cs 18) in
       draw_string g (cs (sx + 4)) (cs (sy + 20)) (if marked then "\xe2\x98\x85" else "\xe2\x98\x86") (if marked then 0xFFD24A else 0xDCE6F0) font;
       let px, py = ui.Gui.press in
       let clicked = ui.Gui.clicked && px >= sx && px < sx + star_w - 4 && py >= sy && py < sy + 26 in
       if (clicked || List.mem "\004" ui.Gui.keys) && Places.kept here then begin
         if marked then Places.unbookmark here else Places.bookmark ~now:(now ()) here st.shown.title;
         bookmarks_save ()
       end);
      if z <> 1. && Gui.button ui (158 + field_w + 4) (strip_h + 7) (zoom_w - 4) (Printf.sprintf "%d%%" (int_of_float (Float.round (z *. 100.))))
      then zoom_step st.shown 0;
      st.address <- Gui.text_field ~select_on_focus:true ui 1 158 (strip_h + 9) field_w st.address;
      let enter = ui.Gui.field = 1 && List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys in
      (* the address bar's suggestions: while it has the keys and what is
         in it was typed (not the page's address), the pages of the history
         and the bookmarks it matches, under it; Up and Down pick one,
         Enter or a click goes there, Escape closes them *)
      suggest_rect := None;
      (let typed = st.address in
       let typing = ui.Gui.field = 1 && String.trim typed <> "" && typed <> st.shown.response.url && typed <> !suggest_closed in
       if not typing then (suggest_for := ""; suggest_list := []; suggest_sel := -1)
       else begin
         if typed <> !suggest_for then begin
           suggest_for := typed; suggest_sel := -1;
           suggest_list := Places.suggest ~now:(now ()) typed
         end;
         let n = List.length !suggest_list in
         List.iter (fun k -> match k with
             | "\027[B" when n > 0 -> suggest_sel := min (n - 1) (!suggest_sel + 1)
             | "\027[A" when n > 0 -> suggest_sel := max (-1) (!suggest_sel - 1)
             | "\027" -> suggest_closed := typed; suggest_list := []
             | _ -> ()) ui.Gui.keys;
         let n = List.length !suggest_list in
         if n > 0 then begin
           let x0 = 158 and y0 = strip_h + 9 + 23 and row = 24 in
           suggest_rect := Some (cs x0, cs y0, cs (x0 + field_w) - cs x0, cs (y0 + n * row) - cs y0);
           suggest_at := (x0, y0, field_w);
           (* (a row under the pointer: picked; a click there: gone to) *)
           let mx, my = (ui.Gui.mx, ui.Gui.my) and px, py = ui.Gui.press in
           let row_at x y = if x >= x0 && x < x0 + field_w && y >= y0 && y < y0 + n * row then Some ((y - y0) / row) else None in
           (match row_at mx my with Some i when ui.Gui.buttons = 0 -> suggest_sel := i | _ -> ());
           let chosen = match row_at px py with
             | Some i when ui.Gui.clicked -> ui.Gui.clicked <- false; Some i
             | _ -> if enter && !suggest_sel >= 0 then Some !suggest_sel else None in
           match chosen with
           | Some i ->
             let u, _, _ = List.nth !suggest_list i in
             st.address <- u; suggest_list := []; suggest_for := "";
             ui.Gui.field <- 0; go ~user:true u
           | None -> ()
         end
       end);
      let gob = Gui.button ui (width - 58) (strip_h + 7) 52 "Go" in
      if (enter || gob) && ui.Gui.field = 1 && String.trim st.address <> "" then begin
        ui.Gui.field <- 0; go ~user:true (Url.of_typed st.address)
      end
      else if gob && String.trim st.address <> "" then go ~user:true (Url.of_typed st.address);
      (* the page's own entries first (pushState's: a list's post shown in
         place), a traversal in the page; then the tab's pages *)
      let in_page n = match st.loading, st.shown.session with
        | None, Some s when not s.Scripts.closed ->
          let at, len = s.Scripts.dom.history_at in
          if at + n >= 0 && at + n < len then (Scripts.post s (fun () -> Scripts.user_traverse s n); true) else false
        | _ -> false in
      if back && not (in_page (-1)) then (match st.back with
          | (u, off) :: rest ->
            st.forward <- (here_url st, !offset) :: st.forward; st.back <- rest;
            st.arrival_scroll <- Some off; start u
          | [] -> ());
      if fwd && not (in_page 1) then (match st.forward with
          | (u, off) :: rest ->
            st.back <- (here_url st, !offset) :: st.back; st.forward <- rest;
            st.arrival_scroll <- Some off; start u
          | [] -> ());
      if reload then begin
        if st.loading <> None then (st.loading <- None; st.arrival_scroll <- None; st.address <- st.shown.response.url)
        else if busy then begin
          (* the page shown stops loading: its pictures not fetched yet are
             not (those already asked for may still come) *)
          let l = st.shown in
          l.settled <- true;
          Mutex.protect pics_lock (fun () ->
              let keep q = let k = Queue.create () in
                Queue.iter (function Fetch (l', _) when l' == l -> () | j -> Queue.push j k) q;
                Queue.clear q; Queue.transfer k q in
              keep jobs; keep urgent)
        end
        else (st.arrival_scroll <- Some !offset; start st.shown.response.url)
      end;
      busy) in
      if full then (ui.Gui.clicked <- fst chrome_input; ui.Gui.keys <- snd chrome_input);
      (* the page, laid out for the width it has (full screen: the
         window's, the view's frame and scroll bar just past its edges) *)
      let box_x, box_y, box_w, box_h = page_box ~full ~top width height in
      (* the page wider than the view (a site's fixed desktop width): its
         sideways scroll, kept within it; the page drawn from page_x *)
      let page_w = zoomv z (page_wide st.shown) in
      let view_w = (if full then width + 14 else width - 8) - 14 in   (* (box_w - 14) *)
      let max_h = max 0 (page_w - view_w) in
      st.hscroll <- max 0 (min max_h st.hscroll);
      let page_x = box_x - st.hscroll in
      page_width := unzoom z (box_w - 14);
      fetch_width := !page_width;
      (* (the viewport: the view's inside, its frame's 2 pixels not) *)
      fetch_height := unzoom z (box_h - 2);
      fetch_fonts ();
      mark "before anim";
      (* (with the lock: a layout behind restyles, refresh) *)
      if locked then anim_tick st.shown ~left:(unzoom z st.hscroll) ~top:(unzoom z !offset) ~view_h:(unzoom z box_h);
      (* (a video playing: its pictures drawn as mediad shows them) *)
      Gui.set_tick (if Media_element.videos_playing () && not !vd_covering && not !bvd_covering then Some 0.02
                    else if animating st.shown then Some (show_pace ())
                    else match Style.next_turn st.shown.doc with
                      | Some t -> Some (Float.max 0.004 (t -. !Style.clock ()))
                      | None -> None);
      Scripts.frame_pace := show_pace ();
      if video_domain then Atomic.set vwindow (Some ui.Gui.window);
      if not !layers_probed then (layers_probed := true; layers_probe ui.Gui.window);
      mark "anim";
      refresh st.shown ~locked;
      mark "refresh";
      (* every tab's frames (a tab not shown loads, and gets its load events, too) *)
      if locked then List.iter (fun t -> frames_tick t.shown) !tabs;
      mark "frames_tick";
      view_h := unzoom z (box_h - 2); page_height := !view_h;
      (* (laid out at the view's height, inside the box's border, as the
         page's scripts and its first layout are: at the box's, the
         window's layout and a script's alternated between two heights,
         each made anew from nothing, cascade and all, after the other:
         bsky.app's 400 ms layouts, a hundred a minute, mynos-3a9g.89) *)
      let page =
        let l = st.shown in
        match l.laid, l.last with
        | Some (w, p), _ when w = !page_width && locked -> p
        | _, Some _ when locked && not l.relaying && layout_cheap l ->
          let t1 = now () in
          let p = layout_at l ~width:!page_width ~height:!view_h in
          note_cost l (now () -. t1);
          (* (its cost in this frame's, shown_at's) *)
          layout_cost := 0.;
          p
        | _, Some last when locked -> relayout_behind l ~width:!page_width ~height:!view_h; last
        | _ ->
        if locked then begin
          let t1 = now () in
          let p = layout_at st.shown ~width:!page_width ~height:!view_h in
          note_cost st.shown (now () -. t1); p
        end
        else match st.shown.last with
          | Some p -> p
          | None -> Layout.layout ~width:!page_width ~height:!view_h (Style.compute ~width:1 ~height:1 [] (Dom.document ()))
                      (Dom.document ()) in
      (* (zoomed: as the window draws it, its coordinates the screen's) *)
      let page = Layout.zoom z page in
      (* (scroll anchoring's adjustments since the last frame: added to
         its scroll, before a scroll asked for, which is where it says) *)
      (let l = st.shown in
       if locked && l.anchor_delta <> 0 then begin
         Gui.scroll_to ~content:page.height ui 2 (max 0 (!offset + zoomv z l.anchor_delta));
         l.anchor_delta <- 0
       end);
      (match st.want_scroll with
       | Some s ->
         let s = match snd (Url.strip_fragment st.address) with
           | Some f when s = 0 -> Option.value (fragment_y ~z st.shown page f ~view_h:!view_h) ~default:s
           | _ -> s in
         Gui.scroll_to ~content:page.height ui 2 s; st.want_scroll <- None;
         st.shown.view_y <- unzoom z s
       | None -> ());
      (* a script's scroll (its window knows it already: Scripts' scroll):
         drawn there from this frame on (one past the page as last laid
         out: once it is laid out as it is now) *)
      (match st.shown.session with
       | Some ({ Scripts.want_scroll = Some (_, y); _ } as s) when locked ->
         let y = zoomv z y in
         let most = max 0 (page.height - box_h) in
         if y <= most || (st.shown.laid <> None && st.shown.last_version = tree_version st.shown) then begin
           s.want_scroll <- None; Gui.scroll_to ~content:page.height ui 2 (min y most);
           st.shown.view_y <- unzoom z (min y most)
         end
       | _ -> ());
      (* (its fixed boxes where the viewport, as scrolled, shows them) *)
      let page = Layout.scrolled page ~sx:st.hscroll ~sy:!offset in
      mark "layout";
      (* the frames drawn last frame: the one under the pointer (the
         innermost); the link there in its page *)
      let frame_at mx my =
        List.find_opt (fun (x0, y0, x1, y1, _, _, _, _, _) -> mx >= x0 && mx < x1 && my >= y0 && my < y1) !frames_drawn in
      (* an element's box on the screen, the page's or a frame's (where its
         frame, as drawn last, shows it), and the box it is seen in *)
      let screen_box (n : Dom.node) =
        let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
        let r = root n in
        match List.find_opt (fun (_, _, _, _, _, c, _, _, _) -> c.doc == r) !frames_drawn with
        | Some (x0, y0, x1, y1, _, _, cp, cox, coy) ->
          Option.map (fun (x, y, w, h) -> (cox + x, coy + y, w, h, (x0, y0, x1, y1))) (node_box cp n)
        | None ->
          Option.map (fun (x, y, w, h) -> (page_x + x, box_y + 1 - !offset + y, w, h, (box_x, box_y, box_x + box_w - 14, box_y + box_h)))
            (node_box (Layout.scrolled page ~sx:st.hscroll ~sy:!offset) n) in
      (* a form control as drawn, the page's or a frame's: placed as
         control_at's are (from page_x and the top) *)
      let control_geo (el : Dom.node) =
        let rec find (items : Layout.item array) i = if i >= Array.length items then None
          else match items.(i) with
            | Control { node; x; y; w; h; font; _ } when node == el -> Some (x, y, w, h, font)
            | Group { items = inner; _ } -> (match find inner 0 with Some r -> Some r | None -> find items (i + 1))
            | _ -> find items (i + 1) in
        match find page.items 0 with
        | Some r -> Some r
        | None ->
          match Option.bind page.Layout.base (fun b -> find b.items 0) with
          | Some r -> Some r
          | None ->
            List.find_map (fun (_, _, _, _, _, _, (cp : Layout.page), cox, coy) ->
                Option.map (fun (x, y, w, h, font) -> (x + cox - page_x, y + coy - (box_y + 1 - !offset), w, h, font)) (find cp.items 0))
              !frames_drawn in
      (* the element with the focus, for the keys: the text control's, the
         keyboard's, else the focused element of the document the keys are
         for (a frame without scripts clicked or tabbed into; the scripts'
         the keys go to; the page's) *)
      let focused_now () =
        match st.focus with
        | Some n -> Some n
        | None ->
          match !key_focus with
          | Some n when Nodes.is_focused n -> Some n
          | _ ->
            let p = match !focus_page with
              | Some p when owner_page st.shown p.doc <> None -> p
              | _ ->
                match !key_session with
                | Some ks when not ks.Scripts.closed -> Option.value (page_of_session st.shown ks) ~default:st.shown
                | _ -> st.shown in
            Hashtbl.find_opt Nodes.focused p.doc.Dom.id in
      (* the pointer as the page's events (Pointer Events, UI Events): what
         it did, queued each frame in order (a move, a button pressed or let
         go: the toolkit's bits 1 main, 2 secondary, 4 middle, as the
         DOM's buttons; button 0, 2, 1), given to the page in a frame that
         has the tree (the scripts busy meanwhile: none lost, as browsers
         queue them; moves in a row with the same buttons one); the wheel
         before it scrolls (none if prevented); over a frame or a popup,
         not the page's *)
      (let mx = ui.Gui.mx and my = ui.Gui.my and b = ui.Gui.buttons and b0 = !last_buttons in
       (* (over the address bar's suggestions: theirs, not the page's) *)
       let over_suggest (x, y) = match !suggest_rect with
         | Some (sx, sy, sw, sh) -> x >= sx && x < sx + sw && y >= sy && y < sy + sh
         | None -> false in
       let push e = match e with
         | `Down (x, y, _, _, _) | `Up (x, y, _, _, _) | `Move (x, y, _) when over_suggest (x, y) -> ()
         | e -> push_input e in
       let over_suggest p = !menu <> None || over_suggest p in
       let push e = match e with
         | `Down (x, y, _, _, _) | `Up (x, y, _, _, _) | `Move (x, y, _) when over_suggest (x, y) -> ()
         | e -> push e in
       if over_suggest (mx, my) then ui.Gui.wheel <- 0;
       (* (a page without scripts: the secondary button's press, the menu;
          the middle one let go, its link) *)
       if st.shown.session = None && !menu = None then begin
         if b land 2 <> 0 && b0 land 2 = 0 then menu_request := Some (mx, my);
         if b land 4 = 0 && b0 land 4 <> 0 then middle_request := Some (mx, my)
       end;
       let move_to x y bs = if (x, y) <> !last_pointer then (push (`Move (x, y, bs)); last_pointer := (x, y)) in
       (* (a press on a scroll container's bar: the bar's, its moves and
          release too, not the page's; dragged, the box follows: the thumb
          where the pointer took it, or its middle at the pointer) *)
       (if b land 1 <> 0 && b0 land 1 = 0 && !bar_grab = None then
          let px, py = ui.Gui.press in
          match List.find_opt (fun r -> px >= r.ibx && px < r.ibx + r.ibw && py >= r.iby && py < r.iby + r.ibh) !inner_bars with
          | Some r ->
            let along = if r.bvert then py - r.iby else px - r.ibx in
            bar_grab := Some (r.bnode, r.bvert, if along >= r.btpos && along < r.btpos + r.btlen then along - r.btpos else r.btlen / 2)
          | None -> ());
       (match !bar_grab with
        | Some (n, vert, grab) ->
          ui.Gui.clicked <- false;
          (match List.find_opt (fun r -> r.bnode == n && r.bvert = vert) !inner_bars with
           | Some r when b land 1 <> 0 ->
             let len = if vert then r.ibh else r.ibw in
             let room = max 1 (len - r.btlen) in
             let along = (if vert then my - r.iby else mx - r.ibx) - grab in
             let want = unzoom z (max 0 (min room along) * (r.bext - r.bsize) / room) and other = unzoom z r.bother in
             let x, y = if vert then (other, want) else (want, other) in
             if set_scroll st.shown n x y then
               Option.iter (fun s -> Scripts.post s (fun () -> Scripts.element_scrolled s n)) st.shown.session
           | _ -> ());
          if b land 1 = 0 then bar_grab := None;
          last_pointer := (mx, my)
        | None ->
          if b <> b0 then
            List.iter (fun (bit, button) ->
                if b land bit <> 0 && b0 land bit = 0 then begin
                  let px, py = if bit = 1 then ui.Gui.press else (mx, my) in
                  move_to px py b0;
                  push (`Down (px, py, button, b0 lor bit, max 1 ui.Gui.clicks))
                end else if b land bit = 0 && b0 land bit <> 0 then begin
                  move_to mx my b0;
                  push (`Up (mx, my, button, b0 land (lnot bit), max 1 ui.Gui.clicks))
                end) [ (1, 0); (2, 2); (4, 1) ];
          move_to mx my b);
       last_buttons := b);
      (* the keys as the page's events first (keydown, keypress at its
         focused element, keyup): one it prevented is not typed, nor
         scrolls. A page with scripts: the keys in the input queue, in
         order with the pointer's events, given to its scripts (or a
         frame's: the focus's) when the frame has the tree; what they did
         not prevent typed then. A page without: typed, as they come *)
      if ui.Gui.field = 1 || ui.Gui.field = find_field then st.focus <- None;
      if ui.Gui.keys <> [] then st.bubble <- None;
      let page_keys = ui.Gui.field <> 1 && ui.Gui.field <> find_field && st.popup = None && (st.shown.session <> None || st.focus <> None) in
      let queued_keys = page_keys && st.shown.session <> None in
      if queued_keys then begin
        List.iter (fun k -> push_input (`Key k)) (!held_keys @ ui.Gui.keys);
        List.iter (fun k -> push_input (`KeyUp k)) (!held_released @ ui.Gui.released);
        held_keys := []; held_released := []; ui.Gui.keys <- []
      end;
      (* Shift and Ctrl held (Gui's, from displayd's scan codes): the
         mouse's and the wheel's events carry them (UI Events' modifier
         keys); Shift turns the wheel sideways (its deltaX, as browsers
         do), Ctrl's zooms unless the page cancels its event *)
      let shift_held, ctrl_held = Gui.modifiers ui in
      let pmods = (if shift_held then "s" else "") ^ (if ctrl_held then "c" else "") in
      let wheel_x = shift_held && not ctrl_held in
      let wheel_dx d = if wheel_x then d * 100 else 0 and wheel_dy d = if wheel_x then 0 else d * 100 in
      let typed_now = ref [] in
      (match (if locked && st.popup = None then st.shown.session else None) with
       | Some s ->
         let in_box x y = x >= box_x && x < box_x + box_w - 14 && y >= box_y && y < box_y + box_h - 10 in
         let inside x y = in_box x y && frame_at x y = None in
         let target x y = if inside x y then Layout.element_at () page ~x:(x - page_x) ~y:(y - box_y - 1 + !offset) else None in
         (* where a point's events go: the page's scripts, or a frame's
            (its page's element there, its viewport's coordinates: a
            consent dialog in an iframe listens for mousedown, w3schools') *)
         let route x y =
           if inside x y then Some (s, target x y, unzoom z (x - box_x), unzoom z (y - box_y))
           else if not (in_box x y) then None
           else match frame_at x y with
             | Some (_, _, _, _, f, c, cp, cox, coy) ->
               (match c.session with
                | Some fs -> Some (fs, Layout.element_at () cp ~x:(x - cox) ~y:(y - coy), unzoom z (x - cox), unzoom z (y - coy) - f.fscroll)
                | None -> None)
             | None -> None in
         (* (the keys' scripts: the page's or frame's the focus is in) *)
         let rec holds l ks = (match l.session with Some x -> x == ks | None -> false)
             || Hashtbl.fold (fun _ f acc -> acc || match Mutex.protect frames_lock (fun () -> f.child) with
                 | Some c -> holds c ks | None -> false) l.frames false in
         let key_scripts () = match !key_session with
           | Some ks when not ks.Scripts.closed && ks != s && holds st.shown ks -> ks
           | _ -> s in
         (* (moves in a row with the same buttons: the last) *)
         let rec coalesce = function
           | `Move (_, _, bs) :: (`Move (_, _, bs') :: _ as rest) when bs = bs' -> coalesce rest
           | e :: rest -> e :: coalesce rest
           | [] -> [] in
         (* (in order, up to a press and release that make a click: its
            click is made below, before what came after it, which waits
            for the next frame) *)
         let rec split acc = function
           | (`Up (_, _, 0, _, _) as e) :: rest when rest <> [] && (ui.Gui.clicked || !held_click <> None) -> (List.rev (e :: acc), rest)
           | e :: rest -> split (e :: acc) rest
           | [] -> (List.rev acc, []) in
         let now_q, later = split [] (coalesce !input_queue) in
         input_queue := later;
         List.iter (function
             | `Key k ->
               let ks = key_scripts () in
               if debug then trace "key %S to the scripts of %s (session %d)" k ks.Scripts.origin ks.Scripts.sid;
               if not (Scripts.key ks ~kind:"down" k ~repeat:false) then typed_now := !typed_now @ [ k ]
             | `KeyUp k -> ignore (Scripts.key (key_scripts ()) ~kind:"up" k ~repeat:false)
             | `Wheel (x, y, d) ->
               Option.iter (fun (rs, t, cx, cy) -> ignore (Scripts.wheel ~late:true rs t ~x:cx ~y:cy ~dx:(wheel_dx d) ~dy:(wheel_dy d) ~mods:pmods))
                 (route x y)
             | `Move (x, y, bs) ->
               (* (in the page's box, its frames included: over a frame
                  the pointer has not left the page; it had, and the page
                  heard its iframe left at once: Gmail's contact card, a
                  frame, closed as the pointer went onto it,
                  mynos-3a9g.143) *)
               let ins = in_box x y in
               let r = route x y in
               (* (out of a frame it was in: that frame's last move, at no
                  element, its hover gone with mouseout and mouseleave, as
                  the page's when it leaves the page; UI Events. A frame's
                  hover card stayed open: mynos-3a9g.143) *)
               (match !pointer_frame, r with
                | Some (fs, _, _), Some (rs, _, _, _) when fs == rs -> ()
                | Some (fs, lx, ly), _ ->
                  pointer_frame := None;
                  if not fs.Scripts.closed then
                    dnd_told (Scripts.pointer fs ~kind:"move" None ~x:lx ~y:ly ~button:(-1) ~buttons:bs ~detail:0 ~mods:pmods)
                | None, _ -> ());
               (* (into one of the page's frames, with scripts or none: the
                  page's hover on its iframe, the element it was over
                  left; told once as it enters) *)
               let iframe = if ins && not (inside x y) then
                   (match frame_at x y with
                    | Some (_, _, _, _, f, _, _, _, _) when f.fpage == st.shown -> Some f.felement
                    | _ -> None)
                 else None in
               (match iframe, !pointer_iframe with
                | Some e, Some e' when e == e' -> ()
                | Some e, _ ->
                  dnd_told (Scripts.pointer s ~kind:"move" (Some e) ~x:(unzoom z (x - box_x)) ~y:(unzoom z (y - box_y))
                              ~button:(-1) ~buttons:bs ~detail:0 ~mods:pmods)
                | None, _ -> ());
               pointer_iframe := iframe;
               (match r with
                | Some (rs, t, cx, cy) ->
                  if rs != s then pointer_frame := Some (rs, cx, cy);
                  dnd_told (Scripts.pointer rs ~kind:"move" t ~x:cx ~y:cy ~button:(-1) ~buttons:bs ~detail:0 ~mods:pmods)
                | None -> ());
               (* (out of the page now: its last move there, at no element) *)
               if !pointer_inside && not ins then
                 dnd_told (Scripts.pointer s ~kind:"move" None ~x:(unzoom z (x - box_x)) ~y:(unzoom z (y - box_y)) ~button:(-1) ~buttons:bs ~detail:0 ~mods:pmods);
               pointer_inside := ins
             | `Down (x, y, button, bs, detail) ->
               (match route x y with
                | Some (rs, t, cx, cy) ->
                  if debug then trace "press at %d,%d%s: %s" cx cy (if rs == s then "" else " (a frame)") (match t with
                      | Some n -> Dom.name n ^ (match Dom.attr n "id" with Some i -> "#" ^ i | None -> "")
                                  ^ (match Dom.attr n "class" with Some c -> "." ^ c | None -> "")
                      | None -> "nothing");
                  Nodes.focus_by_key := false; key_focus := None; focus_page := None;
                  let p = Scripts.pointer rs ~kind:"down" t ~x:cx ~y:cy ~button ~buttons:bs ~detail ~mods:pmods in
                  (* (contextmenu not canceled: the window's menu) *)
                  if button = 2 && String.contains !Scripts.pointer_defaults 'm' then menu_request := Some (x, y);
                  (* (the keys follow the focus: a press whose mousedown was
                     canceled moves neither, an editor's toolbar button) *)
                  if not p then key_session := Some rs;
                  (* (the focus moves at the press, as its default action) *)
                  if button = 0 then (press_prevented := p; if not p then Scripts.focus_to rs t)
                | None -> if button = 0 then press_prevented := false)
             | `Up (x, y, button, bs, detail) ->
               (match route x y with
                | Some (rs, t, cx, cy) ->
                  dnd_told (Scripts.pointer rs ~kind:"up" t ~x:cx ~y:cy ~button ~buttons:bs ~detail ~mods:pmods);
                  (* (auxclick not canceled: a middle click's link, in a tab) *)
                  if button = 1 && String.contains !Scripts.pointer_defaults 'a' then middle_request := Some (x, y)
                | None ->
                  if !pointer_inside then
                    dnd_told (Scripts.pointer s ~kind:"up" None ~x:(unzoom z (x - box_x)) ~y:(unzoom z (y - box_y)) ~button ~buttons:bs ~detail ~mods:pmods)))
           now_q;
         let mx = ui.Gui.mx and my = ui.Gui.my in
         (* (the wheel's event: to the page's or the frame's scripts under
            the pointer; prevented, nothing scrolls) *)
         Option.iter (fun (d, _) -> held_wheel := None; ui.Gui.wheel <- ui.Gui.wheel + d) !held_wheel;
         if ui.Gui.wheel <> 0 then
           (match route mx my with
            | Some (rs, t, cx, cy) ->
              if Scripts.wheel rs t ~x:cx ~y:cy ~dx:(wheel_dx ui.Gui.wheel) ~dy:(wheel_dy ui.Gui.wheel) ~mods:pmods then ui.Gui.wheel <- 0
            | None -> ())
       | None when st.shown.session = None || st.popup <> None -> input_queue := []; held_wheel := None
       (* (the scripts busy: the wheel scrolls at once, its event queued as
          the others are, not cancelable then; where a listener may stop the
          scroll, it waits for them, 0.4 s at most, as Firefox does) *)
       | None ->
         let held, since = Option.value !held_wheel ~default:(0, now ()) in
         let d = ui.Gui.wheel + held and mx = ui.Gui.mx and my = ui.Gui.my in
         if d <> 0 && mx >= box_x && mx < box_x + box_w - 14 && my >= box_y && my < box_y + box_h - 10 then begin
           let under = match frame_at mx my with
             | Some (_, _, _, _, _, _, cp, cox, coy) -> Layout.element_at () cp ~x:(mx - cox) ~y:(my - coy)
             | None -> Layout.element_at () page ~x:(mx - page_x) ~y:(my - box_y - 1 + !offset) in
           if now () -. since < 0.4 && (match under with Some n -> Dom_api.wheel_may_stop n | None -> false)
           then (held_wheel := Some (d, since); ui.Gui.wheel <- 0)
           else (held_wheel := None; ui.Gui.wheel <- d; push_input (`Wheel (mx, my, d)))
         end else held_wheel := None);
      let typed =
        if queued_keys then (ui.Gui.keys <- !typed_now; !typed_now)
        else if not page_keys then (held_keys := []; held_released := []; ui.Gui.keys)
        else if not locked then begin
          held_keys := List.filteri (fun i _ -> i < 200) (!held_keys @ ui.Gui.keys);
          ui.Gui.keys <- [];
          []
        end else begin
          let keys = !held_keys @ ui.Gui.keys in
          held_keys := []; held_released := [];
          ui.Gui.keys <- keys;
          keys
        end in
      (match (if locked then st.focus else None) with
       | Some node ->
         (* the keys the page's scripts left (all of a page without
            scripts; with, those of a type their editor does not take, a
            date's, and Up and Down in a textarea): as their editor does
            (the prelude's controlKey), at the selection *)
         let v = ref (Forms.text node) in
         let a = ref (Forms.anchor node) and c = ref (Forms.caret node) in
         let lo () = min !a !c and hi () = max !a !c in
         let keep () = Forms.select_range node ~anchor:!a ~caret:!c in
         let read_only = Dom.attr node "readonly" <> None in
         let secret = (match Forms.kind node with Forms.Field { password } -> password | _ -> false) in
         let area = Forms.kind node = Forms.Area in
         (* (a listener that set the value: its value kept, the caret at
            its end; one that moved the selection: there) *)
         let reread () =
           let now = Forms.text node in
           if now <> !v then (v := now; c := String.length now; a := !c; keep ())
           else (a := Forms.anchor node; c := Forms.caret node) in
         (* each edit as the user's (Input Events 2): beforeinput, which
            may cancel it; the value changed; input *)
         let edit input_type data f =
           let session = (page_of_node !cur.shown node).session in
           let ask before = match session with
             | Some s -> Scripts.input_event s node ~before ~input_type ~data | None -> true in
           if not read_only then begin
             keep ();
             if ask true then begin
               reread ();
               f ();
               Forms.set_text node !v;
               let now = Forms.text node in
               if now <> !v then (v := now; c := min !c (String.length now));
               a := !c; keep ();
               ignore (ask false);
               reread ()
             end else reread ()
           end in
         let cut () = v := String.sub !v 0 (lo ()) ^ String.sub !v (hi ()) (String.length !v - hi ()); c := lo (); a := !c in
         let insert input_type data t = edit input_type data (fun () ->
             cut (); v := String.sub !v 0 !c ^ t ^ String.sub !v !c (String.length !v - !c); c := !c + String.length t; a := !c) in
         let delete input_type range = edit input_type None (fun () ->
             if lo () < hi () then cut ()
             else let f, t = range !c in
               if t > f then (v := String.sub !v 0 f ^ String.sub !v t (String.length !v - t); c := f; a := f)) in
         let word_char i = let ch = !v.[i] in ch = '_' || Char.code ch >= 0x80
                                               || (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') in
         let word_back i = let i = ref i in
           while !i > 0 && not (word_char (!i - 1)) do decr i done;
           while !i > 0 && word_char (!i - 1) do decr i done;
           Forms.char_start !v !i in
         let word_on i = let i = ref i and n = String.length !v in
           while !i < n && not (word_char !i) do incr i done;
           while !i < n && word_char !i do incr i done;
           !i in
         (* (a textarea's rows as last painted: Up, Down, Home, End by them) *)
         let rows () = match Hashtbl.find_opt text_painted node.id with
           | Some (font, wrap, width, _) when area -> Some (font, Array.of_list (Forms.area_rows font ~wrap ~width !v))
           | _ -> None in
         let row_of rows b = let r = ref 0 in Array.iteri (fun i (o, _) -> if o <= b then r := i) rows; !r in
         let line_start b = match rows () with
           | Some (_, rows) -> fst rows.(row_of rows b)
           | None -> if area then (match String.rindex_from_opt !v (max 0 (b - 1)) '\n' with
               | Some i when b > 0 -> i + 1 | _ -> 0) else 0 in
         let line_end b = match rows () with
           | Some (_, rows) -> let o, t = rows.(row_of rows b) in o + String.length t
           | None -> if area then (match String.index_from_opt !v b '\n' with Some i -> i | None -> String.length !v)
             else String.length !v in
         let vertical b d = match rows () with
           | Some (font, rows) ->
             let r = row_of rows b in
             let o, t = rows.(r) in
             let x = Fonts.width font (String.sub t 0 (min (String.length t) (b - o))) in
             if r + d < 0 then 0 else if r + d >= Array.length rows then String.length !v
             else let o', t' = rows.(r + d) in o' + area_byte font t' x
           | None -> if d < 0 then 0 else String.length !v in
         (* (a selection the user changed: select, at the control) *)
         let reselected before = if (lo (), hi ()) <> before then (keep (); user_selected node) in
         let move ~shift t =
           let before = (lo (), hi ()) in
           c := t; if not shift then a := t;
           if shift then reselected before in
         List.iter (fun k ->
             let shift = String.length k > 4 && String.sub k 0 4 = "\027[1;" && (k.[4] = '2' || k.[4] = '6') in
             match k with
             | "\r" | "\n" -> if area then insert "insertLineBreak" None "\n" else submit node
             | "\127" | "\b" -> delete "deleteContentBackward" (fun c -> (prev_char !v c, c))
             | "\027[3~" -> delete "deleteContentForward" (fun c -> (c, next_char !v c))
             | "\027[D" -> move ~shift:false (if lo () < hi () then lo () else prev_char !v !c)
             | "\027[C" -> move ~shift:false (if lo () < hi () then hi () else next_char !v !c)
             | "\027[1;2D" -> move ~shift (prev_char !v !c)
             | "\027[1;2C" -> move ~shift (next_char !v !c)
             | "\027[1;5D" | "\027[1;6D" -> move ~shift (word_back !c)
             | "\027[1;5C" | "\027[1;6C" -> move ~shift (word_on !c)
             | "\027[H" | "\027[1~" | "\027[1;2H" -> move ~shift (line_start !c)
             | "\027[F" | "\027[4~" | "\005" | "\027[1;2F" -> move ~shift (line_end !c)
             | "\027[1;5H" | "\027[1;6H" -> move ~shift 0
             | "\027[1;5F" | "\027[1;6F" -> move ~shift (String.length !v)
             (* (a number's Up and Down: a step, input and change) *)
             | "\027[A" | "\027[B" when Forms.type_of node = "number" && Dom.is_html node "input" ->
               (match Forms.stepped node ~up:(k = "\027[A") with
                | Some t when t <> !v ->
                  edit "insertReplacementText" None (fun () -> v := t; c := String.length t; a := !c);
                  ignore (event node "change")
                | _ -> ())
             | "\027[A" | "\027[1;2A" -> move ~shift (vertical !c (-1))
             | "\027[B" | "\027[1;2B" -> move ~shift (vertical !c 1)
             (* Ctrl+A, C, X, V: all selected, the clipboard (a password's
                text not copied) *)
             | "\001" -> let before = (lo (), hi ()) in a := 0; c := String.length !v; reselected before
             | "\003" -> if lo () < hi () && not secret then Clipboard.set (String.sub !v (lo ()) (hi () - lo ()))
             | "\024" -> if lo () < hi () && not secret && not read_only then begin
                 Clipboard.set (String.sub !v (lo ()) (hi () - lo ()));
                 delete "deleteByCut" (fun c -> (c, c))
               end
             | "\022" ->
               let t = try Clipboard.get () with _ -> "" in
               let t = if area then t else String.concat " " (List.filter (( <> ) "") (String.split_on_char '\n' (String.concat "" (String.split_on_char '\r' t)))) in
               if t <> "" then insert "insertFromPaste" (Some t) t
             | "\027" -> st.focus <- None
             | k when String.length k > 0 && k.[0] <> '\027' && Char.code k.[0] >= 32 -> insert "insertText" (Some k) k
             | _ -> ()) typed;
         keep ()
       | None -> ());
      let still = page_still st.shown in
      if ui.Gui.field <> 1 && ui.Gui.field <> find_field && st.focus = None then
        List.iter (fun k ->
            (* (a scroll container first, before the page: the focus's,
               else the innermost under the pointer, one that can move
               that way; the wheel's step and events) *)
            let inner_by ?(x = false) d =
              match st.shown.last with
              | None -> false
              | Some lp ->
                let can sc = wheel_can ~x sc d in
                let rec focus_box (n : Dom.node) =
                  match List.assoc_opt n.Dom.id lp.Layout.scrollers with
                  | Some sc when can sc -> Some sc
                  | _ -> (match n.parent with Some p -> focus_box p | None -> None) in
                let px = ui.Gui.mx - page_x and py = ui.Gui.my - box_y - 1 + !offset in
                let under () =
                  List.filter (fun (_, (sc : Layout.scroller)) ->
                      can sc && px >= sc.spx && px < sc.spx + sc.spw && py >= sc.spy && py < sc.spy + sc.sph) lp.Layout.scrollers
                  |> List.sort (fun (_, (a : Layout.scroller)) (_, (b : Layout.scroller)) -> compare (a.spw * a.sph) (b.spw * b.sph))
                  |> function (_, sc) :: _ -> Some sc | [] -> None in
                match (match Option.bind !key_focus focus_box with Some sc -> Some sc | None -> under ()) with
                | None -> false
                | Some sc ->
                  (match wheel_scroll ~z ~x st.shown sc d with
                   | `Moved -> Option.iter (fun s -> Scripts.post s (fun () -> Scripts.element_scrolled s sc.snode)) st.shown.session; true
                   | `Taken -> true
                   | `Left -> false) in
            let by d = if not (inner_by d) && not still then Gui.scroll_to ui 2 (max 0 (min (page.height - box_h) (!offset + d))) in
            (* (a select with the focus: its keys, below) *)
            let on_select = match focused_now () with
              | Some n -> Dom.is_html n "select" | None -> false in
            match k with
            | "\027[6~" -> by (box_h - 40)
            (* (Space: a button's, a check box's the keyboard focused: below) *)
            | " " -> if not (on_select || match !key_focus with
                | Some n -> Nodes.is_focused n && (Dom.is_html n "button" || Dom.is_html n "summary" || Dom.is_html n "input")
                | None -> false) then by (box_h - 40)
            | "\027[5~" -> by (-(box_h - 40))
            | "\027[B" -> if not on_select then by 48
            | "\027[A" -> if not on_select then by (-48)
            | "\027[H" | "\027[1~" -> if not still && not on_select then Gui.scroll_to ui 2 0
            | "\027[F" | "\027[4~" -> if not still && not on_select then Gui.scroll_to_end ui 2
            (* Ctrl-A: all the page's text selected *)
            | "\001" -> st.sel <- Some ((0, 0), (max_int / 2, page.height + 1))
            (* Ctrl-C: the selected text, to the clipboard *)
            | "\003" -> (match st.sel with
                | Some sel -> (let t = selected_text page (ordered sel) in if t <> "" then Clipboard.set t)
                | None -> ())
            (* sideways: the arrows, a page wider than the view *)
            (* (a scroll container first: the focus's, else under the pointer) *)
            | "\027[C" -> if not (inner_by ~x:true 48) then st.hscroll <- min max_h (st.hscroll + 48)
            | "\027[D" -> if not (inner_by ~x:true (-48)) then st.hscroll <- max 0 (st.hscroll - 48)
            | _ -> ()) ui.Gui.keys;
      (* find in page: Ctrl-F (not prevented by the page) opens its bar, in
         the status line's place, its text selected (to type over); Enter
         (in it), Ctrl-G or F3 the next match, Prev or Shift-F3 the one
         before (Shift does not change Enter); Escape (in it) or x closes
         it; a click on the page gives the keys back to it *)
      if not full then begin
        let has k = List.mem k ui.Gui.keys in
        let opened = has "\006" in
        if opened then begin
          if st.find = None then (st.find <- Some ""; st.find_cur <- 0);
          ui.Gui.field <- find_field; find_reveal := 4
        end;
        match st.find with
        | None -> ()
        | Some q ->
          let y0 = height - 24 in
          Gfx.fill g 0 y0 width 24 0xE8EDF2;
          ignore (Gfx.text g 8 (y0 + 6) "Find" Gui.muted);
          let fw = max 120 (min 320 (width / 3)) in
          let mine = ui.Gui.field = find_field in
          let enter = mine && List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys in
          (* (its text all selected: End, then Shift-Home, its keys) *)
          let keys = ui.Gui.keys in
          if opened then ui.Gui.keys <- keys @ [ "\027[F"; "\027[1;2H" ];
          let q' = Gui.text_field ui find_field 48 (y0 + 1) fw q in
          ui.Gui.keys <- keys;
          st.find <- Some q';
          let m = find_of page st.shown q' in
          let n = Array.length m in
          let bx = 48 + fw + 8 in
          let prev = Gui.button ~h:20 ui bx (y0 + 2) 50 "Prev" in
          let next = Gui.button ~h:20 ui (bx + 54) (y0 + 2) 50 "Next" in
          let close = Gui.button ~h:20 ui (width - 30) (y0 + 2) 24 "x" in
          if q' <> q then begin
            (* another text: from the first match in view or after it *)
            let rec first i = if i >= n then 0 else match find_box m.(i) with
                | Some (_, y, _, _) when y >= !offset -> i
                | _ -> first (i + 1) in
            st.find_cur <- first 0; find_reveal := 4
          end;
          let step d = if n > 0 then (st.find_cur <- ((st.find_cur + d) mod n + n) mod n; find_reveal := 4) in
          if enter || next || has "\007" || has "\027[13~" then step 1;
          if prev || has "\027[13;2~" then step (-1);
          st.find_cur <- (if n = 0 then 0 else min st.find_cur (n - 1));
          let told =
            if Find.query q' = "" || Find.query q' = " " then ""
            else if n = 0 then "No matches"
            else Printf.sprintf "%d of %d%s" (st.find_cur + 1) n (if n >= Find.limit then "+" else "") in
          ignore (Gfx.text g (bx + 116) (y0 + 6) told (if n = 0 && told <> "" then 0xB3261E else Gui.muted));
          (* the match shown: brought into view (its scroll container, its
             frames, then the page), a third down *)
          if !find_reveal > 0 && n > 0 then begin
            decr find_reveal;
            let h = m.(st.find_cur) in
            if find_inner_step h then begin
              find_reveal := 0;
              match find_box h with
              | Some (x, y, w, h) ->
                let view = box_h - 2 in
                if not still && (y < !offset || y + h > !offset + view) then
                  Gui.scroll_to ui 2 (max 0 (min (page.height - box_h) (y - view / 3)));
                if x < st.hscroll || x + w > st.hscroll + view_w then st.hscroll <- max 0 (min max_h (x - view_w / 3))
              | None -> ()
            end
          end;
          let px, py = ui.Gui.press in
          if mine && ui.Gui.clicked && px >= box_x && px < box_x + box_w && py >= box_y && py < box_y + box_h then ui.Gui.field <- 0;
          if close || (mine && has "\027") then (st.find <- None; ui.Gui.field <- 0)
      end;
      (* Tab and Shift-Tab (not prevented by the page): the focus to the
         next or previous element of the focus order (the address bar's
         Tab: the page's first); a text control's, the keys; scrolled to it,
         its ring drawn. Enter on a focused link or button, Space on a
         button, a check box, a radio, a summary: a click on it (replayed
         in a frame that has the tree), as browsers activate them *)
      (if not full && st.popup = None && ui.Gui.field <> find_field && !menu = None then begin
         let l = st.shown in
         let base = Option.value page.Layout.base ~default:page in
         let moves = List.filter (fun k -> k = "\t" || k = "\027[Z") ui.Gui.keys in
         if moves <> [] then begin
           (* (the page's order and its frames', flattened) *)
           let order = Array.of_list (focus_flat l (shown_on base)) in
           let n = Array.length order in
           if n > 0 then begin
             let was = focused_now () in
             let rec find i = if i >= n then None else if (match was with Some c -> c == snd order.(i) | None -> false) then Some i else find (i + 1) in
             let idx = ref (find 0) in
             if ui.Gui.field = 1 then (idx := None; ui.Gui.field <- 0);
             List.iter (fun k ->
                 let back = k = "\027[Z" in
                 idx := Some (match !idx with
                     | Some i -> if back then (i - 1 + n) mod n else (i + 1) mod n
                     | None -> if back then n - 1 else 0)) moves;
             match !idx with
             | Some i ->
               let p, el = order.(i) in
               Nodes.focus_by_key := true;
               key_focus := Some el;
               (* (the document it leaves blurred; in each document up to
                  the page's, the iframe it is in focused (the HTML
                  Standard's focus chain); then it, in its own) *)
               let p0 = match was with Some c -> page_of_node l c | None -> l in
               if p0 != p then focus_in p0 None;
               let rec up (c : loaded) = match c.up with
                 | Some f when c != l -> focus_in f.fpage (Some f.felement); up f.fpage
                 | _ -> () in
               up p;
               focus_in p (Some el);
               (* (the keys: to its scripts, a frame's; a frame without: its document's) *)
               key_session := (if p == l then None else p.session);
               focus_page := (if p != l && p.session = None then Some p else None);
               (* (a text control: its text all selected, as browsers do) *)
               st.focus <- (match Forms.kind el with
                   | Forms.Field _ | Forms.Area ->
                     Forms.select_range el ~anchor:0 ~caret:(String.length (Forms.text el)); Some el
                   | _ -> None);
               (* (in sight: each frame it is in scrolled to it, then the
                  page to its outermost iframe) *)
               let rec outer (c : loaded) (el : Dom.node) =
                 match c.up with
                 | Some f when c != l ->
                   (match Option.bind c.last (fun pg -> node_box pg el) with
                    | Some (_, y, _, h) -> if y < f.fscroll || y + h > f.fscroll + f.fh then f.fscroll <- max 0 (y - f.fh / 3)
                    | None -> ());
                   outer f.fpage f.felement
                 | _ -> el in
               (match node_box base (outer p el) with
                | Some (x, y, w, h) ->
                  let view = box_h - 2 in
                  if not still && (y < !offset || y + h > !offset + view) then
                    Gui.scroll_to ui 2 (max 0 (min (base.height - box_h) (y - view / 3)));
                  if x < st.hscroll || x + w > st.hscroll + view_w then st.hscroll <- max 0 (min max_h (x - view_w / 3))
                | None -> ())
             | None -> ()
           end
         end;
         (* a select with the focus, its list closed (one choice, not a
            list box): Up, Down, Home, End choose the option before, after,
            first, last (input, change); a letter, the next whose label
            starts with it; Space or Alt+Down open its list *)
         (* (the page's or a frame's) *)
         (match (if ui.Gui.keys = [] then None else focused_now ()) with
          | Some el when Dom.is_html el "select" && st.focus = None && ui.Gui.field <> 1 && not (Forms.disabled el)
                         && Dom.attr el "multiple" = None ->
            let opts = Array.of_list (Forms.options el) in
            let n = Array.length opts in
            let cur () = option_index el (Forms.selected el) in
            let choose i =
              if i >= 0 && i < n && i <> cur () && not (Forms.disabled opts.(i)) then begin
                Forms.select el opts.(i);
                ignore (event el "input"); ignore (event el "change")
              end in
            let rec step i d = if i < 0 || i >= n then cur () else if Forms.disabled opts.(i) then step (i + d) d else i in
            List.iter (fun k -> match k with
                | "\027[A" -> choose (step (cur () - 1) (-1))
                | "\027[B" -> choose (step (cur () + 1) 1)
                | "\027[H" | "\027[1~" -> choose (step 0 1)
                | "\027[F" | "\027[4~" -> choose (step (n - 1) (-1))
                | " " | "\027[1;3B" ->
                  (match control_geo el with
                   | Some (x, y, w, h, font) ->
                     st.popup <- Some (el, x, y + h, w, font);
                     popup_mark := cur (); popup_pointer := (ui.Gui.mx, ui.Gui.my)
                   | None -> ())
                | k when String.length k = 1 && k.[0] > ' ' ->
                  let c = String.lowercase_ascii k in
                  let starts i = let l = String.lowercase_ascii (Forms.option_label opts.(i)) in
                    String.length l > 0 && String.sub l 0 1 = c && not (Forms.disabled opts.(i)) in
                  let rec look j = if j >= n then () else let i = (cur () + 1 + j) mod n in if starts i then choose i else look (j + 1) in
                  look 0
                | _ -> ()) ui.Gui.keys;
            (* (its list opened: the key that opened it taken) *)
            if st.popup <> None then ui.Gui.keys <- []
          | _ -> ());
         (* Enter, Space on the element the keyboard focused *)
         (match !key_focus with
          | Some el when Nodes.is_focused el && st.focus = None && ui.Gui.field <> 1 ->
            let typ = String.lowercase_ascii (Option.value (Dom.attr el "type") ~default:"") in
            let enter = List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys and space = List.mem " " ui.Gui.keys in
            let by_enter = ((Dom.is_html el "a" || Dom.is_html el "area") && Dom.attr el "href" <> None)
                           || Dom.is_html el "button" || (Dom.is_html el "input" && List.mem typ [ "submit"; "reset"; "button"; "image" ]) in
            let by_space = Dom.is_html el "button" || Dom.is_html el "summary"
                           || (Dom.is_html el "input" && List.mem typ [ "submit"; "reset"; "button"; "image"; "checkbox"; "radio" ]) in
            if (enter && by_enter) || (space && by_space) then
              (* (where it is on the screen: a frame's, in its frame) *)
              (match screen_box el with
               | Some (x, y, w, h, _) ->
                 let cx = x + w / 2 and cy = y + h / 2 in
                 held_click := Some ((cx, cy), (cx, cy), 1)
               | None -> ())
          | _ -> ())
       end);
      (* page zoom: Ctrl-+ (or =), Ctrl--, Ctrl-0 (as the console sends them:
         CSI u; Ctrl-- also as Ctrl-_), not prevented by the page *)
      List.iter (fun k ->
          match k with
          | "\027[43;5u" | "\027[43;6u" | "\027[61;5u" | "\027[61;6u" -> zoom_step st.shown 1
          | "\027[45;5u" | "\027[45;6u" | "\031" -> zoom_step st.shown (-1)
          | "\027[48;5u" -> zoom_step st.shown 0
          | _ -> ()) ui.Gui.keys;
      let link_in (cp : Layout.page) x y =
        Array.fold_left (fun found (k : Layout.link) ->
            if x >= k.lx && x < k.lx + k.lw && y >= k.ly && y < k.ly + k.lh then Some k else found) None cp.links in
      (* Ctrl and the wheel over the page (its event not canceled): the
         zoom, a step a notch *)
      let over_page = ui.Gui.mx >= box_x && ui.Gui.mx < box_x + box_w && ui.Gui.my >= box_y && ui.Gui.my < box_y + box_h in
      (if ui.Gui.wheel <> 0 && ctrl_held && over_page then begin
         for _ = 1 to abs ui.Gui.wheel do zoom_step st.shown (if ui.Gui.wheel < 0 then 1 else -1) done;
         ui.Gui.wheel <- 0
       end);
      (* the wheel over a scroll container in a frame's page (the innermost
         that can move that way): it scrolls, before the frame's page *)
      (if ui.Gui.wheel <> 0 then
         match frame_at ui.Gui.mx ui.Gui.my with
         | Some (_, _, _, _, _, c, cp, cox, coy) ->
           let px = ui.Gui.mx - cox and py = ui.Gui.my - coy in
           let d = ui.Gui.wheel * 48 in
           let under = List.filter (fun (_, (sc : Layout.scroller)) ->
               px >= sc.spx && px < sc.spx + sc.spw && py >= sc.spy && py < sc.spy + sc.sph
               && wheel_can ~x:wheel_x sc d) cp.Layout.scrollers in
           (match List.sort (fun (_, (a : Layout.scroller)) (_, (b : Layout.scroller)) -> compare (a.spw * a.sph) (b.spw * b.sph)) under with
            | (_, sc) :: _ ->
              (match wheel_scroll ~z ~x:wheel_x c sc d with
               | `Moved ->
                 ui.Gui.wheel <- 0;
                 Option.iter (fun s -> Scripts.post s (fun () -> Scripts.element_scrolled s sc.snode)) c.session
               | `Taken -> ui.Gui.wheel <- 0
               | `Left -> ())
            | [] -> ())
         | None -> ());
      (* the wheel over a frame whose page is taller: that page scrolls;
         one at its end that way, or scrolling="no" (an ad's), leaves it
         to the page (as browsers chain scrolls) *)
      (if ui.Gui.wheel <> 0 then
         match frame_at ui.Gui.mx ui.Gui.my with
         | Some (_, _, _, _, f, c, cp, _, _)
           when not wheel_x && cp.height > zoomv z f.fh && not (page_still c)
                && (match Dom.attr f.felement "scrolling" with
                    | Some v -> String.lowercase_ascii (String.trim v) <> "no" | None -> true) ->
           let target = max 0 (min (unzoom z cp.height - f.fh) (f.fscroll + unzoom z (ui.Gui.wheel * 48))) in
           if target <> f.fscroll then (f.fscroll <- target; ui.Gui.wheel <- 0)
         | _ -> ());
      (* the wheel over a scroll container (overflow auto, scroll): the
         innermost that can move that way scrolls; else the page (chained) *)
      (if ui.Gui.wheel <> 0 then
         match st.shown.last with
         | Some lp ->
           let px = ui.Gui.mx - page_x and py = ui.Gui.my - box_y - 1 + !offset in
           let d = ui.Gui.wheel * 48 in
           let under = List.filter (fun (_, (sc : Layout.scroller)) ->
               px >= sc.spx && px < sc.spx + sc.spw && py >= sc.spy && py < sc.spy + sc.sph
               && wheel_can ~x:wheel_x sc d) lp.Layout.scrollers in
           (match List.sort (fun (_, (a : Layout.scroller)) (_, (b : Layout.scroller)) -> compare (a.spw * a.sph) (b.spw * b.sph)) under with
            | (_, sc) :: _ ->
              (match wheel_scroll ~z ~x:wheel_x st.shown sc d with
               | `Moved ->
                 ui.Gui.wheel <- 0;
                 Option.iter (fun s -> Scripts.post s (fun () -> Scripts.element_scrolled s sc.snode)) st.shown.session
               | `Taken -> ui.Gui.wheel <- 0
               | `Left -> ())
            | [] -> ())
         | None -> ());
      (* (sideways, no box that moves: the page, if it is wider than the
         view; never down) *)
      (if ui.Gui.wheel <> 0 && wheel_x && over_page then begin
         st.hscroll <- max 0 (min max_h (st.hscroll + ui.Gui.wheel * 48));
         ui.Gui.wheel <- 0
       end);
      (* (nor a page that is still: it has no more to scroll than where it is) *)
      if still && ui.Gui.mx >= box_x && ui.Gui.mx < box_x + box_w && ui.Gui.my >= box_y && ui.Gui.my < box_y + box_h then ui.Gui.wheel <- 0;
      let top_ref = ref box_y in
      let t_paint = now () and drawn = ref 0 in
      (* a page's items, its origin on the screen at (ox, oy), drawn where
         they are within the band vy0..vy1; an iframe's document drawn in
         its box (a page of its own: paint_frame) *)
      let window_g = g in
      let rec paint_items ?target ?items l (page : Layout.page) ~ox ~oy ~vy0 ~vy1 ~depth =
      (* (on another surface: a transformed group's, drawn first as laid out) *)
      let g = Option.value target ~default:g in
      (* (ARIADNE_DEBUG: each kind's painting timed, the layout parts' trace) *)
      let kind : Layout.item -> string = function
        | Fill _ -> "paint fill" | Text _ -> "paint text" | Image _ -> "paint image" | Bg _ -> "paint bg"
        | Control _ -> "paint control" | Gradient _ -> "paint gradient" | Frame _ -> "paint frame"
        | Group { mask = Some _; _ } -> "paint masked" | Group _ -> "paint group" | Round _ -> "paint round" in
      Array.iter (fun (it : Layout.item) -> paint_timed depth (kind it) @@ fun () ->
          match it with
          | Group { items; gx; gy; gw; gh; alpha; m; _ } when alpha < 255 ->
            (* (a layer's element: its translation on the group) *)
            let tx = int_of_float (Float.round m.(4)) and ty = int_of_float (Float.round m.(5)) in
            paint_faded l page ~dst:g ~items ~gx ~gy ~gw ~gh ~alpha ~ox:(ox + tx) ~oy:(oy + ty) ~vy0 ~vy1 ~depth
          | Group { m; items; gx; gy; gw; gh; clip; mask = Some texts; _ }
            when m.(0) = 1. && m.(1) = 0. && m.(2) = 0. && m.(3) = 1. ->
            paint_masked l page ~dst:g ~items ~texts ~tx:(ox + int_of_float m.(4)) ~ty:(oy + int_of_float m.(5))
              ~gx ~gy ~gw ~gh ~clip ~ox ~oy ~vy0 ~vy1 ~depth
          | Group { m; items; gx; gy; gw; gh; clip; round; _ } ->
            paint_group l page ~dst:g m items ~gx ~gy ~gw ~gh ~clip ~round ~ox ~oy ~vy0 ~vy1 ~depth
          | Round { x; y; w; h; r; hole; color; sides; clip } ->
            incr drawn;
            paint_round g ~ox ~oy ~vy0 ~vy1 { Layout.rx = x; ry = y; rw = w; rh = h; rr = r } hole color sides clip
          | Frame { x; y; w; h; node; clip } ->
            let clip = Option.map (fun (a, b, c, d) -> (ox + a, oy + b, ox + c, oy + d)) clip in
            paint_frame ?target l node ~sx:(ox + x) ~sy:(oy + y) ~w ~h ~clip ~vy0 ~vy1 ~depth
          | Fill { x; y; w; h; color } ->
            let yy = oy + y in
            if yy + h > vy0 && yy < vy1 && w > 0 && h > 0 then begin
              incr drawn;
              let a = Argb.alpha color in
              if a = 0 || a = 255 then Gfx.fill g (ox + x) yy w h (Argb.rgb color)
              else begin
                (* translucent: blended, over what it covers on the screen *)
                let x0 = max (ox + x) 0 and x1 = min (ox + x + w) g.Gfx.width
                and y0 = max yy (max vy0 0) and y1 = min (yy + h) (min vy1 g.Gfx.height) in
                if x1 > x0 && y1 > y0 then
                  Gfx.draw_mask ~opacity:a g x0 y0 (full_mask (x1 - x0) (y1 - y0)) (Argb.rgb color)
              end
            end
          | Text { x; y; s; color; font } ->
            (* y is the baseline: each glyph's mask, from the fonts *)
            let yy = oy + y in
            if yy + font.descent > vy0 && yy - font.ascent < vy1 then begin
              incr drawn;
              (* (selected: on a highlight) *)
              (match !selection with
               | Some sel when depth = 0 ->
                 let w = Fonts.width font s in
                 if in_selection sel ~x ~w ~top:(y - font.ascent) ~bot:(y + font.descent) then
                   Gfx.fill g (ox + x) (yy - font.ascent) (w + Fonts.width font " ") (font.ascent + font.descent) 0xB3D7FF
               | _ -> ());
              (* (a translucent one's alpha in its top byte: opacity) *)
              let a = Argb.alpha color and color = Argb.rgb color in
              let opacity = if a = 0 then 255 else a in
              (* (an alpha of 1: a transparent text's, not drawn) *)
              if a <> 1 then
              match font.ttf with
              | Some _ ->
                List.iter (fun (dx, dy, (b : Ttf.bitmap)) ->
                    Gfx.draw_mask ~opacity g (ox + x + dx) (yy + dy)
                      { Gfx.mask_width = b.width; mask_height = b.height; grey = b.grey } color)
                  (Fonts.glyphs font s)
              | None -> ignore (Gfx.text g (ox + x) (yy - font.ascent) s color)
            end
          | Image { x; y; w; h; src; clip; op } when String.starts_with ~prefix:"video:" src ->
            (* a video's picture shown (V1): the slot of its ring mediad
               shows, at the box's size; nothing before its first *)
            let yy = oy + y in
            if yy + h > vy0 && yy < vy1 && op > 0 && w > 0 && h > 0 then begin
              incr drawn;
              let drawn_part =
                let x0 = ox + x and y0 = max yy vy0 and x1 = ox + x + w and y1 = min (yy + h) vy1 in
                let x0, y0, x1, y1 = match Gfx.clip () with
                  | Some (cx, cy, cw, ch) -> (max x0 cx, max y0 cy, min x1 (cx + cw), min y1 (cy + ch))
                  | None -> (x0, y0, x1, y1) in
                let x0 = max x0 0 and y0 = max y0 0 and x1 = min x1 g.Gfx.width and y1 = min y1 g.Gfx.height in
                if x1 > x0 && y1 > y0 then Some (x0, y0, x1 - x0, y1 - y0) else None in
              Option.iter (fun r -> video_rects := r :: !video_rects) drawn_part;
              let rest = String.sub src 6 (String.length src - 6) in
              let id, poster = match String.index_opt rest '\n' with
                | Some i -> (String.sub rest 0 i, Some (String.sub rest (i + 1) (String.length rest - i - 1)))
                | None -> (rest, None) in
              let clipped draw = match clip with
                | Some (x0, y0, x1, y1) ->
                  let x0 = max x0 x and y0 = max y0 y and x1 = min x1 (x + w) and y1 = min y1 (y + h) in
                  if x1 > x0 && y1 > y0 then Gfx.with_clip (ox + x0) (oy + y0) (x1 - x0) (y1 - y0) draw
                | None -> draw () in
              let ring = Option.bind (Option.bind (int_of_string_opt id) Dom_api.video_res) (fun res -> Media_element.video_ring res ~w ~h) in
              (* (mirrored or not, as painted: mediad's next pictures so) *)
              Option.iter (fun (r : Gfx.t) ->
                  if !video_fill = None && Int32.to_int (Bigarray.Array1.get r.Gfx.pixels 8) land 3 <> !video_mirror then begin
                    if debug then trace "video %s: its pictures %s" id (if !video_mirror = 0 then "as they are" else "mirrored");
                    Bigarray.Array1.set r.Gfx.pixels 8 (Int32.of_int !video_mirror)
                  end) ring;
              (match !video_fill, ring, int_of_string_opt id, drawn_part with
               | None, Some r, Some vid, Some part ->
                 videos_drawn := (vid, r, g == window_g, (ox + x, yy, w, h), part) :: !videos_drawn
               | _ -> ());
              let shown = match !video_fill, ring with
                | Some c, _ -> clipped (fun () -> Gfx.fill g (ox + x) yy w h c); true
                | None, Some ring ->
                  let seq, slot = Media_element.shown ring in
                  if seq > 0 && slot >= 0 && slot < Media_element.ring_slots then begin
                    if far_display && g == window_g then Media.vring_drawn ring;
                    clipped (fun () -> Gfx.blit ring 0 (Media.vring_rows w + slot * h) g (ox + x) yy w h);
                    true
                  end else false
                | None, None -> false in
              (* (its poster until its first picture) *)
              (match poster with
               | Some p when not shown ->
                 (match pic_image l p w h with
                  | Some img -> clipped (fun () -> Picture.draw ~opacity:op g (ox + x) yy img)
                  | None -> ())
               | _ -> ());
              (* its captions and subtitles over it *)
              (match Option.bind (int_of_string_opt id) (fun i ->
                   Mutex.protect Dom_api.canvas_lock (fun () -> Hashtbl.find_opt Dom_api.video_cues i)) with
               | Some cues -> clipped (fun () -> draw_video_cues g ~x:(ox + x) ~y:yy ~w ~h cues)
               | None -> ())
            end
          | Image { x; y; w; h; src; clip; op } ->
            let yy = oy + y in
            if yy + h > vy0 && yy < vy1 && op > 0 then
              (match pic_image l src w h with
              | Some img ->
                (match clip with
                 | Some (x0, y0, x1, y1) ->
                   (* (within its own box: a clip open on a side is
                      max_int wide, too wide to add to) *)
                   let x0 = max x0 x and y0 = max y0 y and x1 = min x1 (x + w) and y1 = min y1 (y + h) in
                   if x1 > x0 && y1 > y0 then
                     Gfx.with_clip (ox + x0) (oy + y0) (x1 - x0) (y1 - y0)
                       (fun () -> Picture.draw ~opacity:op g (ox + x) yy img)
                 | None -> Picture.draw ~opacity:op g (ox + x) yy img)
              | None -> ())
          | Control { x; y; w; h; node; font; color; paint; pt; pb; wrap } ->
            let sx = ox + x and sy = oy + y in
            if paint && sy + h > vy0 && sy < vy1 && w > 2 && h > 2 && Dom.is_html node "audio" then begin
              incr drawn;
              draw_media_controls g sx sy w h font color node
            end else
            if sy + h > vy0 && sy < vy1 && Dom.is_html node "video" then begin
              incr drawn;
              draw_video_controls g sx sy w h font node
            end else
            if paint && sy + h + pb > vy0 && sy - pt < vy1 && w > 2 && h + pt + pb > 2 then begin
              incr drawn;
              let sh = Forms.shown node in
              Hashtbl.replace !controls_drawn node.id (control_state st.focus node);
              (match Forms.kind node, sh.mark with
               | Forms.Check, `Check ->
                 Gfx.fill g sx sy w h accent;
                 for t = 0 to 1 do
                   Gfx.line g (sx + 3) (sy + 6 + t) (sx + 5) (sy + 8 + t) 0xFFFFFF;
                   Gfx.line g (sx + 5) (sy + 8 + t) (sx + 9) (sy + 3 + t) 0xFFFFFF
                 done
               | Forms.Radio, mark ->
                 let on = mark = `Dot in
                 Gfx.draw_mask g sx sy (Lazy.force radio_ring) (if on then accent else 0x767676);
                 if on then Gfx.draw_mask g sx sy (Lazy.force radio_dot) accent
               (* a file input: its button, then its files' names *)
               | Forms.Chooser, _ ->
                 let bw = Fonts.width font sh.text + 16 in
                 let base = sy + (h + font.ascent - font.descent) / 2 in
                 Gfx.fill g sx sy bw h 0xEFEFEF;
                 Gfx.rect g sx sy bw h 0x767676;
                 draw_string g (sx + 8) base sh.text color font;
                 Gfx.with_clip (sx + bw + 8) sy (max 0 (w - bw - 8)) h (fun () ->
                     draw_string g (sx + bw + 8) base (Forms.chosen_label node) color font)
               | Forms.Select, _ ->
                 let rx = sx + w - 13 and cy = sy + h / 2 - 2 in
                 for i = 0 to 3 do Gfx.fill g (rx + i) (cy + i) (7 - 2 * i) 1 color done
               | _ -> ());
              let focused = (match st.focus with Some n -> n == node | None -> false) in
              let caret, sel_lo, sel_hi =
                if focused then let lo, hi, d = Forms.selection node in (Some (if d = 2 then lo else hi), lo, hi)
                else (None, 0, 0) in
              if Forms.kind node <> Forms.Chooser && (sh.text <> "" || caret <> None) then
                (* (its text centred in its content box, seen in its
                   padding box: a field shorter than its font, its padding
                   around, shows it whole) *)
                let cy0 = if pt > 0 then sy - pt else sy + 1 and cy1 = if pb > 0 then sy + h + pb else sy + h - 1 in
                Gfx.with_clip (sx + 1) cy0 (w - (if Forms.kind node = Forms.Select then 16 else 2)) (cy1 - cy0) (fun () ->
                    let colour = if sh.placeholder then 0x757575 else color in
                    let selected = sel_lo < sel_hi && not sh.placeholder in
                    match Forms.kind node with
                    | Forms.Area ->
                      (* its rows from the top, wrapped at its width
                         (mynos-3a9g.47); the caret at its row's place (at
                         a soft wrap: the next row's start, as browsers),
                         that row kept in sight; the selection under its
                         text, row by row *)
                      let rows = Forms.area_rows font ~wrap ~width:(w - 8) sh.text in
                      let x_in (o, text) b = Fonts.width font (String.sub text 0 (max 0 (min (String.length text) (b - o)))) in
                      let row_of b = List.fold_left (fun (r, st) (i, (o, _)) -> if o <= b then (i, o) else (r, st))
                          (0, 0) (List.mapi (fun i r -> (i, r)) rows) in
                      let caret_at = match caret with
                        | Some c when not sh.placeholder ->
                          let row, _ = row_of c in
                          Some (row, x_in (List.nth rows row) c)
                        | Some _ -> Some (0, 0)
                        | None -> None in
                      let shift = match caret_at with
                        | Some (row, _) -> max 0 ((row + 1) * font.line - (h - 4))
                        | None -> 0 in
                      Hashtbl.replace text_painted node.id (font, wrap, w - 8, shift);
                      if selected then
                        List.iteri (fun i ((o, text) as r) ->
                            let e = o + String.length text in
                            if sel_lo <= e && sel_hi > o then begin
                              let x0 = x_in r (max o sel_lo) and x1 = x_in r (min e sel_hi) in
                              (* (a row's end selected, its newline: a space's width) *)
                              let x1 = if sel_hi > e then x1 + Fonts.width font " " else x1 in
                              if x1 > x0 then Gfx.fill g (sx + 4 + x0) (sy + 2 - shift + i * font.line) (x1 - x0) font.line selection_bg
                            end) rows;
                      List.iteri (fun i (_, l) ->
                          draw_string g (sx + 4) (sy + 2 - shift + font.ascent + i * font.line) l colour font) rows;
                      (match caret_at with
                       | Some (row, cx) ->
                         Gfx.fill g (sx + 4 + cx) (sy + 2 - shift + row * font.line) 1 (font.ascent + font.descent) color
                       | None -> ())
                    | _ ->
                      let base = sy + (h + font.ascent - font.descent) / 2 in
                      let tw = Fonts.width font sh.text in
                      let at b = Fonts.width font (shown_prefix node b) in
                      let caret_px = match caret with
                        | Some c when not sh.placeholder -> at c
                        | _ -> 0 in
                      (* the text moved left, to keep the caret in sight *)
                      let shift = max 0 (caret_px - (w - 10)) in
                      Hashtbl.replace text_painted node.id (font, false, w - 8, shift);
                      let tx = if sh.centred then sx + (w - tw) / 2 else sx + 4 - shift in
                      if selected && not sh.centred then begin
                        let x0 = at sel_lo and x1 = at sel_hi in
                        Gfx.fill g (tx + x0) (base - font.ascent) (x1 - x0) (font.ascent + font.descent) selection_bg
                      end;
                      draw_string g tx base sh.text colour font;
                      if caret <> None then
                        Gfx.fill g (sx + 4 - shift + caret_px) (base - font.ascent) 1
                          (font.ascent + font.descent) color)
            end
          | Gradient { x; y; w; h; g = gr; clip; op } ->
            let yy = oy + y in
            if yy + h > vy0 && yy < vy1 && w > 0 && h > 0 then begin
              incr drawn;
              let cx0, cy0, cx1, cy1 = Option.value clip ~default:(min_int, min_int, max_int, max_int) in
              List.iter (fun (bx, by, bw, bh, c) ->
                  let x0 = max bx cx0 and y0 = max by cy0 in
                  let x1 = min (bx + bw) cx1 and y1 = min (by + bh) cy1 in
                  if x1 > x0 && y1 > y0 && Argb.alpha c <> 0 then begin
                    (* a stop's alpha times the box's opacity *)
                    let a = Argb.alpha c * op / 255 in
                    if a >= 255 then Gfx.fill g (ox + x0) (oy + y0) (x1 - x0) (y1 - y0) (Argb.rgb c)
                    else if a > 0 then begin
                      let sx0 = max (ox + x0) 0 and sx1 = min (ox + x1) g.Gfx.width
                      and sy0 = max (oy + y0) (max vy0 0) and sy1 = min (oy + y1) (min vy1 g.Gfx.height) in
                      if sx1 > sx0 && sy1 > sy0 then
                        Gfx.draw_mask ~opacity:a g sx0 sy0 (full_mask (sx1 - sx0) (sy1 - sy0)) (Argb.rgb c)
                    end
                  end)
                (Layout.bands ~zoom:z ~x ~y ~w ~h gr)
            end
          | Bg { x; y; w; h; layer; tint; clip; op } ->
            let yy = oy + y in
            (match layer.image with
             | Some src when yy + h > vy0 && yy < vy1 && w > 0 && h > 0 ->
               (match pic_natural l src with
                | Some natural ->
                  (* the box, within its clip *)
                  let x0, y0, x1, y1 = match clip with
                    | Some (a, b, c, d) -> (max a x, max b y, min c (x + w), min d (y + h))
                    | None -> (x, y, x + w, y + h) in
                  if x1 > x0 && y1 > y0 then
                    Gfx.with_clip (ox + x0) (oy + y0) (x1 - x0) (y1 - y0) (fun () ->
                        List.iter (fun (tx, ty, tw, th) ->
                            if oy + ty + th > vy0 && oy + ty < vy1 then
                              match pic_image l src tw th with
                              | Some img -> Picture.draw ~opacity:op ?tint g (ox + tx) (oy + ty) img
                              | None -> ())
                          (Layout.tiles ~zoom:z ~x ~y ~w ~h layer ~natural))
                | None -> ())
             | _ -> ())) (Option.value items ~default:page.items);
      (* (the page's own painting, not a frame's nor a group's: its scroll
         containers' bars over it) *)
      if depth = 0 && target = None && items = None && l == st.shown then begin
        paint_timed 0 "bars" (fun () ->
            let bars = bars_of page ~ox ~oy ~vy0:(fst !view_band) ~vy1:(snd !view_band) in
            draw_bars g bars;
            inner_bars := bars)
      end
      (* a transformed element (CSS Transforms): its items drawn as laid
         out on two surfaces of their own, over black and over white (what
         the view needs of them: the destination's box taken back through
         the transform), which give each pixel's colour and coverage; then
         each pixel of the destination sampled back through the transform
         (bilinear), blended over what is there *)
      (* a group seen through its mask (background-clip: text): what is
         under it kept, its items painted over, then what was under put
         back where the mask's text is not (blended at the glyphs' edges) *)
      and paint_masked l page ~dst ~items ~texts ~tx ~ty ~gx ~gy ~gw ~gh ~clip ~ox ~oy ~vy0 ~vy1 ~depth =
        let x0 = ref (max (tx + gx) 0) and y0 = ref (max (ty + gy) (max vy0 0))
        and x1 = ref (min (tx + gx + gw) dst.Gfx.width) and y1 = ref (min (ty + gy + gh) (min vy1 dst.Gfx.height)) in
        let cut (a, b, c, d) = x0 := max !x0 a; y0 := max !y0 b; x1 := min !x1 c; y1 := min !y1 d in
        Option.iter (fun (a, b, c, d) -> cut (ox + a, oy + b, ox + c, oy + d)) clip;
        Option.iter (fun (cx, cy, cw, ch) -> cut (cx, cy, cx + cw, cy + ch)) (Gfx.clip ());
        let x0 = !x0 and y0 = !y0 and w = !x1 - !x0 and h = !y1 - !y0 in
        if w > 0 && h > 0 && w * h <= 8_000_000 then begin
          incr drawn;
          let under = Gfx.create w h and mk = Gfx.create w h in
          Gfx.without_clip (fun () ->
              Gfx.blit dst x0 y0 under 0 0 w h;
              Gfx.fill mk 0 0 w h 0;
              paint_items ~target:mk ~items:texts l page ~ox:(tx - x0) ~oy:(ty - y0) ~vy0:0 ~vy1:h ~depth:(depth + 1));
          Gfx.with_clip x0 y0 w h (fun () ->
              paint_items ~target:dst ~items l page ~ox:tx ~oy:ty ~vy0:y0 ~vy1:(y0 + h) ~depth:(depth + 1));
          let dp = dst.Gfx.pixels and dw = dst.Gfx.stride and up = under.Gfx.pixels and mp = mk.Gfx.pixels in
          for j = 0 to h - 1 do
            for i = 0 to w - 1 do
              let k = j * w + i in
              let cov = Int32.to_int (Bigarray.Array1.unsafe_get mp k) land 0xFF in
              if cov < 255 then begin
                let d = (y0 + j) * dw + x0 + i in
                let u = Int32.to_int (Bigarray.Array1.unsafe_get up k) in
                if cov = 0 then Bigarray.Array1.unsafe_set dp d (Int32.of_int u)
                else begin
                  let p = Int32.to_int (Bigarray.Array1.unsafe_get dp d) in
                  let mix sh = let a = (u lsr sh) land 255 and b = (p lsr sh) land 255 in
                    ((a * (255 - cov) + b * cov) / 255) lsl sh in
                  Bigarray.Array1.unsafe_set dp d (Int32.of_int (mix 16 lor mix 8 lor mix 0))
                end
              end
            done
          done
        end
      (* a translucent element's content as one group (CSS Color 4: its
         background and content composited together, then blended once):
         its items drawn opaque over what is there, then each pixel put back
         between what was there and what was drawn, by the opacity *)
      and paint_faded l page ~dst ~items ~gx ~gy ~gw ~gh ~alpha ~ox ~oy ~vy0 ~vy1 ~depth =
        let x0 = ref (max (ox + gx) 0) and y0 = ref (max (oy + gy) (max vy0 0))
        and x1 = ref (min (ox + gx + gw) dst.Gfx.width) and y1 = ref (min (oy + gy + gh) (min vy1 dst.Gfx.height)) in
        Option.iter (fun (cx, cy, cw, ch) ->
            x0 := max !x0 cx; y0 := max !y0 cy; x1 := min !x1 (cx + cw); y1 := min !y1 (cy + ch)) (Gfx.clip ());
        let ax = !x0 and ay = !y0 and bx = !x1 and by = !y1 in
        if bx > ax && by > ay && alpha > 0 then begin
          let w = bx - ax and h = by - ay in
          let dp = dst.Gfx.pixels in
          let saved = Array.make (w * h) 0l in
          for j = 0 to h - 1 do
            let row = Gfx.index dst ax (ay + j) in
            for i = 0 to w - 1 do saved.(j * w + i) <- Bigarray.Array1.unsafe_get dp (row + i) done
          done;
          Gfx.with_clip ax ay w h (fun () ->
              paint_items ~target:dst ~items l page ~ox ~oy ~vy0:ay ~vy1:by ~depth:(depth + 1));
          let k = alpha + (alpha lsr 7) in   (* 0..255 as 0..256 *)
          for j = 0 to h - 1 do
            let row = Gfx.index dst ax (ay + j) in
            for i = 0 to w - 1 do
              let di = row + i in
              let o = Int32.to_int saved.(j * w + i) land 0xFFFFFF in
              let n = Int32.to_int (Bigarray.Array1.unsafe_get dp di) land 0xFFFFFF in
              if n <> o then begin
                let mix sh = ((((n lsr sh) land 255) * k + ((o lsr sh) land 255) * (256 - k)) lsr 8) lsl sh in
                Bigarray.Array1.unsafe_set dp di (Int32.of_int (mix 16 lor mix 8 lor mix 0))
              end
            done
          done
        end
      and paint_group l page ~dst m items ~gx ~gy ~gw ~gh ~clip ~round ~ox ~oy ~vy0 ~vy1 ~depth =
        let sm = [| m.(0); m.(1); m.(2); m.(3); m.(4) +. float ox; m.(5) +. float oy |] in
        match Layout.mat_invert sm with
        | None -> ()
        | Some inv ->
          let bx, by, bw, bh = Layout.map_rect sm gx gy gw gh in
          let x0 = ref (max bx 0) and y0 = ref (max by (max vy0 0))
          and x1 = ref (min (bx + bw) dst.Gfx.width) and y1 = ref (min (by + bh) (min vy1 dst.Gfx.height)) in
          let cut (a, b, c, d) = x0 := max !x0 a; y0 := max !y0 b; x1 := min !x1 c; y1 := min !y1 d in
          Option.iter (fun (a, b, c, d) -> cut (ox + a, oy + b, ox + c, oy + d)) clip;
          Option.iter (fun (cx, cy, cw, ch) -> cut (cx, cy, cx + cw, cy + ch)) (Gfx.clip ());
          let x0 = !x0 and y0 = !y0 and x1 = !x1 and y1 = !y1 in
          let resample = resample_group l page ~dst ~inv ~items ~gx ~gy ~gw ~gh ~round ~depth in
          if x1 > x0 && y1 > y0 then begin
            let whole = Float.is_integer m.(4) && Float.is_integer m.(5) && m.(0) = 1. && m.(1) = 0. && m.(2) = 0. && m.(3) = 1. in
            match round with
            | Some rr when whole ->
              (* cut to a rounded box, untransformed: its inside drawn
                 straight on the page, its corners' rectangles resampled *)
              let tx = ox + int_of_float m.(4) and ty = oy + int_of_float m.(5) in
              let a = rr.Layout.rr and ci v = int_of_float (Float.ceil v) in
              let top = max (ci a.(1)) (ci a.(3)) and bot = max (ci a.(5)) (ci a.(7)) in
              let sx = rr.rx + tx and sy = rr.ry + ty in
              let within (rx, ry, rw, rh) f =
                let ax = max rx x0 and ay = max ry y0 and bx' = min (rx + rw) x1 and by' = min (ry + rh) y1 in
                if bx' > ax && by' > ay then f ax ay bx' by' in
              List.iter (fun rect -> within rect (fun ax ay bx' by' ->
                  Gfx.with_clip ax ay (bx' - ax) (by' - ay) (fun () ->
                      paint_items ~target:dst ~items l page ~ox:tx ~oy:ty ~vy0:ay ~vy1:by' ~depth:(depth + 1))))
                [ (sx + ci a.(0), sy, rr.rw - ci a.(0) - ci a.(2), top);
                  (sx, sy + top, rr.rw, rr.rh - top - bot);
                  (sx + ci a.(6), sy + rr.rh - bot, rr.rw - ci a.(6) - ci a.(4), bot) ];
              (* its corners: drawn straight too, then each pixel put
                 back between what was there and what was drawn, by how
                 much of it the rounded box covers (what the resampling
                 gave, untransformed: the colour times the coverage over
                 the rest; two surfaces, the items drawn twice, a corner
                 took 1 ms: YouTube's player's buttons, 2 s in 10) *)
              let corner ax ay bx' by' =
                let w = bx' - ax and h = by' - ay in
                let dp = dst.Gfx.pixels and dw = dst.Gfx.stride in
                let saved = Array.make (w * h) 0l in
                for j = 0 to h - 1 do
                  for i = 0 to w - 1 do saved.(j * w + i) <- Bigarray.Array1.unsafe_get dp ((ay + j) * dw + ax + i) done
                done;
                Gfx.with_clip ax ay w h (fun () ->
                    paint_items ~target:dst ~items l page ~ox:tx ~oy:ty ~vy0:ay ~vy1:by' ~depth:(depth + 1));
                for j = 0 to h - 1 do
                  for i = 0 to w - 1 do
                    let k = int_of_float (256. *. Layout.rr_cover rr (float (ax + i - tx) +. 0.5) (float (ay + j - ty) +. 0.5)) in
                    if k < 256 then begin
                      let di = (ay + j) * dw + ax + i in
                      let o = Int32.to_int saved.(j * w + i) land 0xFFFFFF in
                      if k <= 0 then Bigarray.Array1.unsafe_set dp di (Int32.of_int o)
                      else begin
                        let n = Int32.to_int (Bigarray.Array1.unsafe_get dp di) land 0xFFFFFF in
                        let mix sh = ((((n lsr sh) land 255) * k + ((o lsr sh) land 255) * (256 - k)) lsr 8) lsl sh in
                        Bigarray.Array1.unsafe_set dp di (Int32.of_int (mix 16 lor mix 8 lor mix 0))
                      end
                    end
                  done
                done in
              List.iter (fun rect -> within rect corner)
                [ (sx, sy, ci a.(0), top); (sx + rr.rw - ci a.(2), sy, ci a.(2), top);
                  (sx, sy + rr.rh - bot, ci a.(6), bot); (sx + rr.rw - ci a.(4), sy + rr.rh - bot, ci a.(4), bot) ]
            | None when whole ->
              (* a move by whole pixels (translate(), an identity
                 matrix: a scroll-driven page's wrapper, madebyigor.com's,
                 945 x 11288): its items drawn straight on the page, cut
                 to the group's visible part; resampled, each frame took
                 400 ms *)
              let tx = ox + int_of_float m.(4) and ty = oy + int_of_float m.(5) in
              Gfx.with_clip x0 y0 (x1 - x0) (y1 - y0) (fun () ->
                  paint_items ~target:dst ~items l page ~ox:tx ~oy:ty ~vy0:y0 ~vy1:y1 ~depth:(depth + 1))
            | None when mirror sm && mirrored_video sm items ~ox ~oy <> None ->
              (* a video alone mirrored (Meet's own camera): drawn
                 straight where the mirror puts it, its pictures mirrored
                 by mediad, so that the video domain shows them: nothing
                 painted at each picture *)
              let items = Option.get (mirrored_video sm items ~ox ~oy) in
              video_mirror := (if sm.(0) < 0. then 1 else 0) lor (if sm.(3) < 0. then 2 else 0);
              Fun.protect ~finally:(fun () -> video_mirror := 0) (fun () ->
                  Gfx.with_clip x0 y0 (x1 - x0) (y1 - y0) (fun () ->
                      paint_items ~target:dst ~items l page ~ox ~oy ~vy0:y0 ~vy1:y1 ~depth:(depth + 1)))
            | _ when mirror sm -> mirror_group l page ~dst ~sm ~items ~round ~depth x0 y0 x1 y1
            | _ -> resample x0 y0 x1 y1
          end
      (* a mirror (scale(-1, 1), scale(1, -1) or both) moved by whole
         pixels: Meet's own camera, shown mirrored. Pixels map to pixels:
         what is under copied mirrored onto a surface, the items painted
         there as laid out, the surface copied back mirrored; a rounded
         box's outside put back by its coverage. Resampled (the items
         painted twice, each pixel from four), Meet's 690x390 picture took
         220 ms a frame *)
      and mirror sm =
        let near v t = Float.abs (v -. t) < 1e-6 in
        let unit v = near v 1. || near v (-1.) in
        unit sm.(0) && unit sm.(3) && near sm.(1) 0. && near sm.(2) 0.
        && near sm.(4) (Float.round sm.(4)) && near sm.(5) (Float.round sm.(5))
      (* (a group of videos' pictures and fills alone: each drawn straight
         where the mirror puts its box, the pictures mirrored; else None) *)
      and mirrored_video sm items ~ox ~oy =
        let at x y w h = let bx, by, _, _ = Layout.map_rect sm x y w h in (bx - ox, by - oy) in
        let clip_at = Option.map (fun (a, b, c, d) ->
            let bx, by, bw, bh = Layout.map_rect sm a b (c - a) (d - b) in (bx - ox, by - oy, bx - ox + bw, by - oy + bh)) in
        if not (Array.exists (function Layout.Image { src; _ } -> String.starts_with ~prefix:"video:" src | _ -> false) items) then None
        else
          let moved = Array.map (fun (it : Layout.item) -> match it with
              | Image ({ x; y; w; h; src; clip; _ } as r) when String.starts_with ~prefix:"video:" src ->
                let x, y = at x y w h in Some (Layout.Image { r with x; y; clip = clip_at clip })
              | Fill ({ x; y; w; h; _ } as r) -> let x, y = at x y w h in Some (Layout.Fill { r with x; y })
              | _ -> None) items in
          if Array.for_all Option.is_some moved then Some (Array.map Option.get moved) else None
      and mirror_group l page ~dst ~sm ~items ~round ~depth x0 y0 x1 y1 =
        if debug then begin
          let d = Printf.sprintf "mirror (resampled none, drawn on a surface): %d items (%s)%s" (Array.length items)
              (String.concat " " (Array.to_list (Array.map (fun (it : Layout.item) -> match it with
                   | Image { src; _ } when String.starts_with ~prefix:"video:" src -> "video" | Image _ -> "image"
                   | Fill _ -> "fill" | Text _ -> "text" | Bg _ -> "bg" | Round _ -> "round" | Group _ -> "group"
                   | Gradient _ -> "gradient" | Frame _ -> "frame" | Control _ -> "control") items)))
              (if round <> None then ", rounded" else "") in
          if d <> !mirror_told then (mirror_told := d; trace "%s" d)
        end;
        paint_timed 0 "mirror" @@ fun () ->
        let w = x1 - x0 and h = y1 - y0 in
        if w * h <= 8_000_000 then begin
          let ax = sm.(0) < 0. and ay = sm.(3) < 0. in
          let e = int_of_float (Float.round sm.(4)) and f = int_of_float (Float.round sm.(5)) in
          (* (the items' pixel under the destination's x: x - e, or, mirrored, e - x - 1) *)
          let sx0 = if ax then e - x1 else x0 - e and sy0 = if ay then f - y1 else y0 - f in
          let dx i = if ax then x1 - 1 - i else x0 + i and dy j = if ay then y1 - 1 - j else y0 + j in
          let tmp = Gfx.create w h in
          let dp = dst.Gfx.pixels and dw = dst.Gfx.stride and tp = tmp.Gfx.pixels in
          let across f = for j = 0 to h - 1 do let row = dy j * dw in for i = 0 to w - 1 do f (j * w + i) (row + dx i) done done in
          across (fun t d -> Bigarray.Array1.unsafe_set tp t (Bigarray.Array1.unsafe_get dp d));
          let under = match round with
            | Some _ -> let c = Bigarray.Array1.create Bigarray.int32 Bigarray.c_layout (w * h) in Bigarray.Array1.blit tp c; Some c
            | None -> None in
          Gfx.without_clip (fun () ->
              paint_items ~target:tmp ~items l page ~ox:(- sx0) ~oy:(- sy0) ~vy0:0 ~vy1:h ~depth:(depth + 1));
          (match round, under with
           | Some rr, Some up ->
             (* (the rounded box: its corners' pixels by their coverage,
                outside it what was under) *)
             let a = rr.Layout.rr and ci v = int_of_float (Float.ceil v) in
             let top = max (ci a.(1)) (ci a.(3)) and bot = max (ci a.(5)) (ci a.(7))
             and left = max (ci a.(0)) (ci a.(6)) and right = max (ci a.(2)) (ci a.(4)) in
             for j = 0 to h - 1 do
               let py = sy0 + j in
               for i = 0 to w - 1 do
                 let px = sx0 + i in
                 let k =
                   if px < rr.rx || px >= rr.rx + rr.rw || py < rr.ry || py >= rr.ry + rr.rh then 0
                   else if (px >= rr.rx + left && px < rr.rx + rr.rw - right) || (py >= rr.ry + top && py < rr.ry + rr.rh - bot) then 256
                   else int_of_float (256. *. Layout.rr_cover rr (float px +. 0.5) (float py +. 0.5)) in
                 if k < 256 then begin
                   let t = j * w + i in
                   let o = Int32.to_int (Bigarray.Array1.unsafe_get up t) land 0xFFFFFF in
                   if k <= 0 then Bigarray.Array1.unsafe_set tp t (Int32.of_int o)
                   else begin
                     let n = Int32.to_int (Bigarray.Array1.unsafe_get tp t) land 0xFFFFFF in
                     let mix sh = ((((n lsr sh) land 255) * k + ((o lsr sh) land 255) * (256 - k)) lsr 8) lsl sh in
                     Bigarray.Array1.unsafe_set tp t (Int32.of_int (mix 16 lor mix 8 lor mix 0))
                   end
                 end
               done
             done
           | _ -> ());
          across (fun t d -> Bigarray.Array1.unsafe_set dp d (Bigarray.Array1.unsafe_get tp t))
        end
      (* a group's destination rectangle x0, y0 .. x1, y1 drawn: its
         items on two surfaces of their own, then each pixel sampled back
         through the transform; cut to its rounded box, if any *)
      and resample_group l page ~dst ~inv ~items ~gx ~gy ~gw ~gh ~round ~depth x0 y0 x1 y1 =
        paint_timed 0 (Printf.sprintf "resample %s%s" (if round <> None then "round " else "")
                         (if (x1 - x0) * (y1 - y0) < 1000 then "small" else if (x1 - x0) * (y1 - y0) < 20000 then "medium" else "large")) @@ fun () ->
        let x0 = ref x0 and y0 = ref y0 and x1 = ref x1 and y1 = ref y1 in
        begin
            (* the source wanted, a pixel around it for the filter *)
            let sx, sy, sw, sh = Layout.map_rect inv !x0 !y0 (!x1 - !x0) (!y1 - !y0) in
            let sx0 = max gx (sx - 1) and sy0 = max gy (sy - 1)
            and sx1 = min (gx + gw) (sx + sw + 1) and sy1 = min (gy + gh) (sy + sh + 1) in
            let w = sx1 - sx0 and h = sy1 - sy0 in
            if w > 0 && h > 0 && w * h <= 8_000_000 then begin
              let key = (sx0, sy0, w, h) and keepable = !selection = None && resample_keepable items in
              let black, white = match if keepable then resample_find key items else None with
                | Some bw -> bw
                | None ->
                  let black = Gfx.create w h and white = Gfx.create w h in
                  Gfx.without_clip (fun () ->
                      Gfx.fill black 0 0 w h 0; Gfx.fill white 0 0 w h 0xFFFFFF;
                      paint_items ~target:black ~items l page ~ox:(- sx0) ~oy:(- sy0) ~vy0:0 ~vy1:h ~depth:(depth + 1);
                      paint_items ~target:white ~items l page ~ox:(- sx0) ~oy:(- sy0) ~vy0:0 ~vy1:h ~depth:(depth + 1));
                  if keepable then resample_keep key items black white;
                  (black, white) in
              let bp = black.Gfx.pixels and wp = white.Gfx.pixels and dp = dst.Gfx.pixels and dw = dst.Gfx.stride in
              (* (the array's type given: unknown, a read was a call to C and an
                 int32 allocated, eight a pixel) *)
              let px (a : (int32, Bigarray.int32_elt, Bigarray.c_layout) Bigarray.Array1.t) i =
                Int32.to_int (Bigarray.Array1.unsafe_get a i) land 0xFFFFFF in
              (* (the surface's pixels: u, v from the destination's x, y) *)
              let ua = inv.(0) and uc = inv.(2) and ue = inv.(4) -. float sx0 -. 0.5
              and vb = inv.(1) and vd = inv.(3) and vf = inv.(5) -. float sy0 -. 0.5 in
              (* sums over a pixel's four neighbours (weights of 65536 in
                 all): black's r, g, b, white's r, g, b; outside the
                 surface, nothing there (black over black, white over
                 white). (Ints alone, nothing allocated: with px's array of
                 no known type and a closure, a tuple and an array per
                 neighbour, 0.66 us a pixel on a Pi, a spinner's 85 x 85
                 4.8 ms a frame; now 0.2 us) *)
              let pb cx cy = if cx >= 0 && cx < w && cy >= 0 && cy < h then px bp (cy * w + cx) else 0 in
              let pw cx cy = if cx >= 0 && cx < w && cy >= 0 && cy < h then px wp (cy * w + cx) else 0xFFFFFF in
              for y = !y0 to !y1 - 1 do
                let fy = float y +. 0.5 in
                for x = !x0 to !x1 - 1 do
                  let fx = float x +. 0.5 in
                  let u = ua *. fx +. uc *. fy +. ue and v = vb *. fx +. vd *. fy +. vf in
                  let iu = int_of_float (Float.floor u) and iv = int_of_float (Float.floor v) in
                  if iu >= -1 && iu < w && iv >= -1 && iv < h then begin
                    let wu = int_of_float ((u -. float iu) *. 256.) and wv = int_of_float ((v -. float iv) *. 256.) in
                    let k00 = (256 - wu) * (256 - wv) and k10 = wu * (256 - wv)
                    and k01 = (256 - wu) * wv and k11 = wu * wv in
                    let b00 = pb iu iv and b10 = pb (iu + 1) iv and b01 = pb iu (iv + 1) and b11 = pb (iu + 1) (iv + 1) in
                    let w00 = pw iu iv and w10 = pw (iu + 1) iv and w01 = pw iu (iv + 1) and w11 = pw (iu + 1) (iv + 1) in
                    let br = sum4 16 k00 k10 k01 k11 b00 b10 b01 b11 and bg = sum4 8 k00 k10 k01 k11 b00 b10 b01 b11
                    and bb = sum4 0 k00 k10 k01 k11 b00 b10 b01 b11 in
                    (* coverage: what white lets through less than black *)
                    let a = 255 - ((sum4 16 k00 k10 k01 k11 w00 w10 w01 w11 - br) + (sum4 8 k00 k10 k01 k11 w00 w10 w01 w11 - bg)
                                   + (sum4 0 k00 k10 k01 k11 w00 w10 w01 w11 - bb)) / 3 in
                    (* (cut to the rounded box: its coverage there) *)
                    let k = match round with
                      | Some rr -> int_of_float (256. *. Layout.rr_cover rr (u +. float sx0 +. 0.5) (v +. float sy0 +. 0.5))
                      | None -> 256 in
                    let br = br * k lsr 8 and bg = bg * k lsr 8 and bb = bb * k lsr 8 and a = a * k lsr 8 in
                    if a > 0 then begin
                      let di = y * dw + x in
                      let d = px dp di and na = 255 - min 255 a in
                      (* (over black: the colour already times its coverage) *)
                      let r = min 255 (br + (d lsr 16) * na / 255)
                      and gg = min 255 (bg + ((d lsr 8) land 255) * na / 255)
                      and b = min 255 (bb + (d land 255) * na / 255) in
                      Bigarray.Array1.unsafe_set dp di (Int32.of_int ((r lsl 16) lor (gg lsl 8) lor b))
                    end
                  end
                done
              done
            end
        end
      (* a rounded box (border-radius), filled or a ring: its straight
         parts filled, its corners' rectangles pixel by pixel, by how much
         of each the shape covers (the outer less the hole) *)
      and paint_round g ~ox ~oy ~vy0 ~vy1 (rr : Layout.rrect) hole color sides clip =
        (* a colour's alpha (0 in its top byte: opaque) and rgb; a side's *)
        let alpha_of c = if Argb.is_none c then 0 else let a = Argb.alpha c in if a = 0 then 255 else a in
        let side i = match sides with Some a -> a.(i) | None -> color in
        let x0 = ref (max (ox + rr.rx) 0) and y0 = ref (max (oy + rr.ry) (max vy0 0))
        and x1 = ref (min (ox + rr.rx + rr.rw) g.Gfx.width) and y1 = ref (min (oy + rr.ry + rr.rh) (min vy1 g.Gfx.height)) in
        let cut (a, b, c, d) = x0 := max !x0 a; y0 := max !y0 b; x1 := min !x1 c; y1 := min !y1 d in
        Option.iter (fun (a, b, c, d) -> cut (ox + a, oy + b, ox + c, oy + d)) clip;
        Option.iter (fun (cx, cy, cw, ch) -> cut (cx, cy, cx + cw, cy + ch)) (Gfx.clip ());
        let x0 = !x0 and y0 = !y0 and x1 = !x1 and y1 = !y1 in
        if x1 > x0 && y1 > y0 then begin
          let fill ?(c = color) ax ay bx' by' =
            let ax = max ax x0 and ay = max ay y0 and bx' = min bx' x1 and by' = min by' y1 in
            let alpha = alpha_of c and rgb = Argb.rgb c in
            if bx' > ax && by' > ay && alpha > 0 then
              if alpha >= 255 then Gfx.fill g ax ay (bx' - ax) (by' - ay) rgb
              else Gfx.draw_mask ~opacity:alpha g ax ay (full_mask (bx' - ax) (by' - ay)) rgb in
          let a = rr.rr and ci v = int_of_float (Float.ceil v) in
          let sx = ox + rr.rx and sy = oy + rr.ry in
          let top = max (ci a.(1)) (ci a.(3)) and bot = max (ci a.(5)) (ci a.(7)) in
          (* the straight parts: three bands, less the hole's rectangle *)
          let hole_s = Option.map (fun (h : Layout.rrect) -> (ox + h.rx, oy + h.ry, ox + h.rx + h.rw, oy + h.ry + h.rh)) hole in
          let solid (ax, ay, bx', by') =
            match hole_s with
            | Some (hx0, hy0, hx1, hy1) when hx1 > hx0 && hy1 > hy0 ->
              fill ~c:(side 0) ax ay bx' (min by' hy0);                          (* above it: the top *)
              fill ~c:(side 2) ax (max ay hy1) bx' by';                          (* below: the bottom *)
              fill ~c:(side 3) ax (max ay hy0) (min bx' hx0) (min by' hy1);      (* beside it *)
              fill ~c:(side 1) (max ax hx1) (max ay hy0) bx' (min by' hy1)
            | _ -> fill ax ay bx' by' in
          solid (sx + ci a.(0), sy, sx + rr.rw - ci a.(2), sy + top);
          solid (sx, sy + top, sx + rr.rw, sy + rr.rh - bot);
          solid (sx + ci a.(6), sy + rr.rh - bot, sx + rr.rw - ci a.(4), sy + rr.rh);
          (* the corners *)
          let page_rr = { rr with rx = sx; ry = sy } in
          let page_hole = Option.map (fun (h : Layout.rrect) -> { h with rx = ox + h.rx; ry = oy + h.ry }) hole in
          let dp = g.Gfx.pixels and dw = g.Gfx.stride in
          (* a corner's pixel's side (a ring's): split on the line from
             the outer corner to the hole's (the border widths') *)
          let bt, br_, bb, bl = match page_hole with
            | Some h -> (float (h.ry - sy), float (sx + rr.rw - h.rx - h.rw), float (sy + rr.rh - h.ry - h.rh), float (h.rx - sx))
            | None -> (0., 0., 0., 0.) in
          let side_at q fx fy =
            let px = fx -. float sx and py = fy -. float sy in
            let qx = float sx +. float rr.rw -. fx and qy = float sy +. float rr.rh -. fy in
            match q with
            | 0 -> if py *. bl < px *. bt then 0 else 3     (* top left: top or left *)
            | 1 -> if py *. br_ < qx *. bt then 0 else 1    (* top right *)
            | 2 -> if qy *. br_ < qx *. bb then 2 else 1    (* bottom right *)
            | _ -> if qy *. bl < px *. bb then 2 else 3 in  (* bottom left *)
          let corner (q, (cx, cy, cw, ch)) =
            for y = max cy y0 to min (cy + ch) y1 - 1 do
              for x = max cx x0 to min (cx + cw) x1 - 1 do
                let fx = float x +. 0.5 and fy = float y +. 0.5 in
                let c = Layout.rr_cover page_rr fx fy
                        -. (match page_hole with Some h -> Layout.rr_cover h fx fy | None -> 0.) in
                let col = if sides = None then color else side (side_at q fx fy) in
                let alpha = alpha_of col and rgb = Argb.rgb col in
                let k = int_of_float (c *. float alpha) in
                if k > 0 then begin
                  let i = y * dw + x in
                  let d = Int32.to_int (Bigarray.Array1.unsafe_get dp i) land 0xFFFFFF in
                  let mix s d = (s * k + d * (255 - k)) / 255 in
                  let r = mix (rgb lsr 16) (d lsr 16) and gg = mix ((rgb lsr 8) land 255) ((d lsr 8) land 255)
                  and b = mix (rgb land 255) (d land 255) in
                  Bigarray.Array1.unsafe_set dp i (Int32.of_int ((r lsl 16) lor (gg lsl 8) lor b))
                end
              done
            done in
          List.iter corner [ (0, (sx, sy, ci a.(0), top)); (1, (sx + rr.rw - ci a.(2), sy, ci a.(2), top));
                             (3, (sx, sy + rr.rh - bot, ci a.(6), bot)); (2, (sx + rr.rw - ci a.(4), sy + rr.rh - bot, ci a.(4), bot)) ]
        end
      and paint_frame ?target l node ~sx ~sy ~w ~h ~clip ~vy0 ~vy1 ~depth =
        if !frame_mode = `Draw then begin
          (* drawn from what its life made this frame, where asked: its
             life's place (the window's) moved to where this painting puts
             it (the same but on another surface: the page's band, a fixed
             box's layer, mynos-b9xa.7) *)
          match Hashtbl.find_opt frames_prepared node.Dom.id with
          | Some (x0, y0, x1, y1, _, c, cp, cox, coy, _, sc) ->
            let dx = sx - cox and dy = sy - (coy + zoomv z sc) in
            let x0 = x0 + dx and x1 = x1 + dx and y0 = y0 + dy and y1 = y1 + dy in
            let y0 = max y0 vy0 and y1 = min y1 vy1 in
            if x1 > x0 && y1 > y0 then
              Gfx.with_clip x0 y0 (x1 - x0) (y1 - y0) (fun () ->
                  Option.iter (Gfx.fill (Option.value target ~default:g) x0 y0 (x1 - x0) (y1 - y0)) cp.canvas;
                  paint_items ?target c cp ~ox:(cox + dx) ~oy:(coy + dy) ~vy0:y0 ~vy1:y1 ~depth:(depth + 1))
          | None -> ()
        end else
        let x0, y0, x1, y1 = match clip with
          | Some (a, b, c, d) -> (max sx a, max sy b, min (sx + w) c, min (sy + h) d)
          | None -> (sx, sy, sx + w, sy + h) in
        let y0 = max y0 vy0 and y1 = min y1 vy1 in
        (* made, or loaded again, only with the tree held *)
        let f = if locked then Some (frame_of l node) else Hashtbl.find_opt l.frames node.Dom.id in
        match f with
        | Some f when depth < 4 ->
          f.fw <- unzoom z w; f.fh <- unzoom z h;
          (match Mutex.protect frames_lock (fun () -> f.child) with
           | Some c ->
             if locked && not f.started then (f.started <- true; fetch_pictures c);
             refresh c ~locked;
             (* the frame's scripts navigating its parent or the top
                through their cross-origin window's location (as its
                sandboxing allows; its parent's navigating it: frames_tick) *)
             (match c.session with
              | Some cs when locked && cs.Scripts.dom.target_navs <> [] ->
                let navs = List.rev cs.dom.target_navs in
                cs.dom.target_navs <- List.filter (fun (t, _) -> t <> "top" && t <> "parent") cs.dom.target_navs;
                let user = cs.dom.clock () -. cs.dom.activation < 5. in
                List.iter (fun (t, u) -> match t with
                    | "top" -> navigate_to ~frame:f ~user "_top" (`Get u)
                    | "parent" -> navigate_to ~frame:f ~user "_parent" (`Get u)
                    | _ -> ()) navs
              | _ -> ());
             (match c.session with
              | Some s when locked && s.Scripts.dom.navigation <> None ->
                (* its scripts navigated: the frame goes there *)
                let u, _ = Option.get s.dom.navigation in
                s.dom.navigation <- None;
                f.current <- Src u; start_frame f
              | Some ({ Scripts.dom = { submit_request = Some (form, submitter, req); _ }; _ } as s) when locked ->
                (* a form of the frame's sent: to its target, else the frame *)
                s.dom.submit_request <- None;
                navigate_to ~frame:f ~user:(s.dom.clock () -. s.dom.activation < 5.) (form_target ?submitter form c.doc) (nav_of req)
              | _ ->
                let cp = if locked then Some (layout_at c ~width:f.fw ~height:f.fh) else c.last in
                let cp = Option.map (Layout.zoom z) cp in
                match cp with
                | Some cp when x1 > x0 && y1 > y0 ->
                  (* (its scripts' scroll: scrollTo, scrollIntoView) *)
                  (match c.session with
                   | Some s when locked ->
                     (match s.Scripts.want_scroll with Some (_, y) -> s.want_scroll <- None; f.fscroll <- y | None -> ())
                   | _ -> ());
                  f.fscroll <- max 0 (min f.fscroll (unzoom z cp.height - f.fh));
                  (match c.session with
                   | Some s when locked ->
                     (* (its iframe resized: its window's resize steps, as the
                        window's, media queries looked at again) *)
                     let before = s.Scripts.view in
                     s.Scripts.view <- (f.fw, f.fh);
                     if debug && before <> (f.fw, f.fh) then trace "frame %s: its viewport %dx%d -> %dx%d" c.response.url (fst before) (snd before) f.fw f.fh;
                     if before <> (0, 0) && before <> (f.fw, f.fh) then Scripts.resized s;
                     Scripts.scrolled_to s (0, f.fscroll)
                   | _ -> ());
                  let cox = sx and coy = sy - zoomv z f.fscroll in
                  let cp0 = cp in
                  let cp = Layout.scrolled cp ~sx:0 ~sy:(zoomv z f.fscroll) in
                  frames_drawn := (x0, y0, x1, y1, f, c, cp, cox, coy) :: !frames_drawn;
                  Hashtbl.replace frames_prepared node.Dom.id (x0, y0, x1, y1, f, c, cp, cox, coy, cp0, f.fscroll);
                  if !frame_mode = `Live then run_frames c cp ~ox:cox ~oy:coy ~vy0:y0 ~vy1:y1 ~depth:(depth + 1)
                  else
                  Gfx.with_clip x0 y0 (x1 - x0) (y1 - y0) (fun () ->
                      Option.iter (Gfx.fill g x0 y0 (x1 - x0) (y1 - y0)) cp.canvas;
                      paint_items c cp ~ox:cox ~oy:coy ~vy0:y0 ~vy1:y1 ~depth:(depth + 1))
                | _ -> ())
           | None -> ())
        | _ -> ()
      (* a page's frames' lives, as its painting runs them (`Live), nothing drawn *)
      and run_frames l (page : Layout.page) ~ox ~oy ~vy0 ~vy1 ~depth =
        let rec go (items : Layout.item array) =
          Array.iter (fun (it : Layout.item) -> match it with
              | Frame { x; y; w; h; node; clip } ->
                let clip = Option.map (fun (a, b, c, d) -> (ox + a, oy + b, ox + c, oy + d)) clip in
                paint_frame l node ~sx:(ox + x) ~sy:(oy + y) ~w ~h ~clip ~vy0 ~vy1 ~depth
              | Group { items; _ } -> go items
              | _ -> ()) items in
        go page.items in
      let to_keep = ref None and to_keep_page = ref None in
      selection := Option.map ordered st.sel;
      paint_incomplete := false;
      (* what is drawn over the page in its box after it (the same tests as
         where they are drawn below): then the box is not the page alone *)
      let over_page () =
        st.popup <> None || st.find <> None || st.bubble <> None || !chooser <> None || max_h > 0 || !menu <> None || !suggest_rect <> None
        || (match !key_focus with Some el -> Nodes.is_focused el && not full | None -> false)
        || (match (match !key_session with Some ks when not ks.Scripts.closed -> Some ks | _ -> st.shown.session) with
            | Some ks -> ks.Scripts.dom.caret <> None || ks.Scripts.dom.caret_range <> None || ks.Scripts.dom.sel_segments <> []
            | None -> false) in
      (* (the box's frame and its bar's place, which the content's clip
         leaves out: filled as Gui.scroll did; its inside where the page is
         drawn, below) *)
      let inner = (box_x + 1, box_y + 1, box_w - 2 - Gui.bar_w, box_h - 2) in
      Gfx.fill g box_x box_y box_w 1 page.background;
      Gfx.fill g box_x (box_y + box_h - 1) box_w 1 page.background;
      Gfx.fill g box_x box_y 1 box_h page.background;
      Gfx.fill g (box_x + box_w - 1 - Gui.bar_w) box_y (Gui.bar_w + 1) box_h page.background;
      box_skipped := false;
      (* (one drawn at its time: then or at the frame's end, its state
         changed meanwhile, an Escape closing a popup drawn) *)
      let over_start = over_page () in
      Gui.scroll ~colour:page.background ~fill:false ui 2 box_x box_y box_w box_h (fun top ->
          top_ref := top;
          (* (the scroll: the toolkit's offset; the content starts a
             pixel in, inside the box's frame: box_y - top was one less,
             scrollY -1 at the top, a script's scrollTo(y) read back y - 1) *)
          offset := box_y + 1 - top;
          st.shown.view_y <- unzoom z !offset;
          let page = Layout.scrolled page ~sx:st.hscroll ~sy:!offset in
          let l = st.shown in
          let version (p : loaded) = match p.session with Some s -> s.Scripts.dom.version | None -> 0 in
          let frames = Hashtbl.fold (fun _ f acc ->
              let c = Mutex.protect frames_lock (fun () -> f.child) in
              Obj.repr (Option.map (fun c -> c.last) c) :: Obj.repr f.fscroll :: Obj.repr f.fw :: Obj.repr f.fh
              :: Obj.repr (match c with Some c -> version c | None -> -1) :: acc) l.frames [] in
          let key = Obj.repr page :: Obj.repr top :: Obj.repr page_x :: Obj.repr box_y :: Obj.repr box_w :: Obj.repr box_h
                    :: Obj.repr !selection
                    :: Obj.repr (Mutex.protect pics_lock (fun () -> !pics_gen)) :: Obj.repr !fonts_gen
                    (* (two ints, not a tuple: a new tuple at each frame was
                       never the same object, no frame was ever kept) *)
                    :: Obj.repr (Mutex.protect Dom_api.canvas_lock (fun () -> !Dom_api.canvas_gen))
                    :: Obj.repr (Mutex.protect Dom_api.canvas_lock (fun () -> !Dom_api.media_gen))
                    :: Obj.repr (version l) :: Obj.repr (st.popup = None)
                    :: Obj.repr (focus_key st.focus) :: frames in
          (* (the videos' pictures apart: a new one alone, only their boxes
             painted again, over the page kept) *)
          let key = Obj.repr (if !vd_covering || !bvd_covering then 0 else Media_element.video_seq ()) :: key in
          (* (a focused field's caret and text: in the key (focus_key), its box
             painted again when they change (controls_damage). It was a whole
             painting at each frame while a field had the focus: Gmail's
             suggestions ask for a frame again and again, 17 whole paintings
             a second, half a Pi's main thread, mynos-3a9g.156.
             The frames' lives need the painting while the tree is held,
             for a copy of the last frame) *)
          let keepable = st.popup = None && not no_paint_cache in
          let copyable = keepable && not (locked && Hashtbl.length l.frames > 0) in
          (* only the page and its frames changed (the same view, pictures,
             fonts...; the tree's version apart): the frames' lives run
             (nothing drawn), then painted again over the last frame where
             the page's painting differs and where a frame's page, place or
             scroll changed, if that is a small part of it; else all of it,
             drawn from what the frames' lives made (each life once a frame;
             radio24's ads made every frame a whole painting, 13 ms,
             mynos-3a9g.83). A frame in a transformed group: painted whole *)
          let nbase = List.length key - List.length frames in
          let base_same k =
            let rec go i a b = i >= nbase || (match a, b with
                (* (the page, 1, and the tree's version, 12, apart: what the
                   tree's changes change is in the page compared; the
                   focused control, 14: in the controls compared) *)
                | x :: xs, y :: ys -> (i = 1 || i = 12 || i = 14 || x == y) && go (i + 1) xs ys
                | _ -> false) in
            List.length k = List.length key && go 0 k key in
          (* a frame within a group that moves what it holds (a transform, a
             translation: run_frames takes the frames' places as laid out);
             one in a group that only cuts or fades it (rounded corners, a
             clip, an opacity) is where it is laid out, its damage the
             page's (mynos-9skz: Gmail's iframe in a rounded box made every
             frame a whole painting, ~25 ms, up to 170 in 10 s idle) *)
          let rec frame_in_group ?(moved = false) (items : Layout.item array) = Array.exists (fun (it : Layout.item) -> match it with
              | Group { items; m; _ } ->
                let moved = moved || not (m.(0) = 1. && m.(1) = 0. && m.(2) = 0. && m.(3) = 1. && m.(4) = 0. && m.(5) = 0.) in
                frame_in_group ~moved items
              | Frame _ -> moved
              | _ -> false) items in
          let clip_box (x, y, w, h) =
            let ax = max box_x x and ay = max box_y y and bx = min (box_x + box_w) (x + w) and by = min (box_y + box_h) (y + h) in
            if bx > ax && by > ay then Some (ax, ay, bx - ax, by - ay) else None in
          let vd_paint : [ `Kept | `Whole | `Part of (int * int * int * int) list ] ref = ref `Kept in
          view_band := (box_y, box_y + box_h);
          let draw_whole () =
            vd_paint := `Whole; videos_drawn := [];
            Hashtbl.reset !controls_drawn;
            Gfx.fill g box_x box_y box_w box_h page.background;
            frame_mode := `Draw;
            Fun.protect ~finally:(fun () -> frame_mode := `All) (fun () ->
                paint_items l page ~ox:page_x ~oy:top ~vy0:box_y ~vy1:(box_y + box_h) ~depth:0) in
          (* the box left as the last frame left it: the same page, nothing
             over it then nor now, the same pixels; else filled (the clip:
             its inside) and drawn *)
          (* the page's scrolling band (mynos-b9xa.3): the box a layer of
             its own; else the layer hidden and the box painted here whole *)
          let iw = box_w - 2 - Gui.bar_w and ih = box_h - 2 in
          let band_ok = Atomic.get display_layers && keepable && not over_start
                        && iw > 0 && ih > 0 && band_paintable page && not (frame_in_group page.items) in
          if debug && not band_ok && !band <> None then
            trace "band: not used (layers %b, keepable %b, over %b, paintable %b)" (Atomic.get display_layers) keepable over_start
              (band_paintable page);
          let frames_top0 = !band_frames_top in
          band_frames_top := None;
          if not band_ok && (match !band with Some b -> b.bshown | None -> false) then begin
            band_hide (); page_painted := None; last_clean := false
          end;
          if !Gui.entries_failed then begin
            Gui.entries_failed := false;
            if !band <> None then (band_drop (); band_refused := Some (iw, ih); page_painted := None; last_clean := false)
          end;
          let band_frame () =
            band_marks.(0) <- Mynos.uptime (); band_marks.(2) <- 0.;
            let win = ui.Gui.window in
            let rows = min (3 * ih) (Wlayer.max_rows iw - 1) in
            let b = match !band with
              | Some b when b.bbw = iw && b.bbh <= rows && b.bbh >= 3 * ih / 2 -> Some b
              | _ ->
                band_drop ();
                (* (displayd's memory for it: three views, else two, else a
                   view and a half) *)
                (* (two buffers, else one: drawn in where it shows, then shown;
                   a Pi's contiguous memory may not hold two, mynos-glat) *)
                let rec try_rows = function
                  | [] -> None
                  | (count, r) :: rest ->
                    (match Wlayer.make ~count win ~x:(box_x + 1) ~y:(box_y + 1) ~w:iw ~h:ih ~bw:iw ~bh:r with
                     | Some bl when Array.length bl.Display.layer_buffers = count ->
                       let b = { bl; bbw = iw; bbh = r; bk = 0; bvalid = [| false; false |]; bbase = 0; boy = -1;
                                 bkey = []; bpage = None; bplace = (0, 0, 0, 0); bshown = false } in
                       band := Some b; Some b
                     | Some bl -> Wlayer.drop bl; try_rows rest
                     | None -> try_rows rest) in
                let sizes = List.sort_uniq (fun a c -> compare c a) [ rows; min rows (2 * ih); min rows (3 * ih / 2) ] in
                if !band_refused = Some (iw, ih) then None
                else match try_rows ((if band_one then [] else List.map (fun r -> (2, r)) sizes) @ List.map (fun r -> (1, r)) sizes) with
                  | None -> band_refused := Some (iw, ih); None
                  | b -> b in
            (* (the page as laid out: the band's, the same at each scroll) *)
            let bp = Option.value page.Layout.base ~default:page in
            let py = !offset and ox = page_x - (box_x + 1) in
            (* the fixed and sticky boxes in the view: their layers' rectangles *)
            (* (each: its items; its rectangle in the view, clipped; where
               the clip starts in it) *)
            let pins = List.filter_map (fun (its, (x0, y0, x1, y1)) ->
                let ax = max 0 (x0 + ox) and ay = max 0 (y0 - py) and bx = min iw (x1 + ox) and by = min ih (y1 - py) in
                if bx > ax && by > ay then Some (Array.of_list its, (ax, ay, bx - ax, by - ay), (ax - (x0 + ox), ay - (y0 - py)))
                else None) (pinned_units bp page) in
            let pinned_area = List.fold_left (fun a (_, (_, _, w, h), _) -> a + w * h) 0 pins in
            match b with
            | None -> false
            | Some b when pinned_area > iw * ih / 3 || List.length pins > 4
                           || (pins <> [] && late_over_pins bp page (-ox, py, iw - ox, py + ih)) ->
              if b.bshown then (band_hide (); page_painted := None; last_clean := false);
              false
            | Some b ->
              let ph = bp.Layout.height in
              let fits base = py >= base && (py + ih <= base + b.bbh || base + b.bbh >= ph) in
              let new_base () = max 0 (min (py - (b.bbh - ih) / 2) (max 0 (ph - b.bbh))) in
              (* (the keys alike but for the videos' pictures (0: their
                 layers show them, mynos-b9xa.9), the page (1), the scroll
                 (2) and, damage telling what they changed, the tree's
                 version (12) and the focused control (14)) *)
              (* (the frames' parts of the key apart: their damage below) *)
              let alike skip a c =
                let rec go i a c = match a, c with
                  | x :: xs, y :: ys -> (List.mem i skip || i >= nbase || x == y) && go (i + 1) xs ys
                  | [], [] -> true
                  | _ -> false in
                go 0 a c in
              let paint_into k base rects =
                let t = b.bl.Display.layer_buffers.(k) in
                frame_mode := `Draw;
                Fun.protect ~finally:(fun () -> frame_mode := `All) (fun () ->
                    Gfx.without_clip (fun () ->
                        List.iter (fun (rx, ry, rw, rh) ->
                            Gfx.with_clip rx ry rw rh (fun () ->
                                Gfx.fill t rx ry rw rh page.background;
                                paint_items ~target:t ~items:(band_items bp) l bp ~ox ~oy:(-base) ~vy0:ry ~vy1:(ry + rh) ~depth:0;
                                draw_bars t (bars_of bp ~ox ~oy:(-base) ~vy0:ry ~vy1:(ry + rh)))) rects)) in
              let copy a c rects =
                let ta = b.bl.Display.layer_buffers.(a) and tc = b.bl.Display.layer_buffers.(c) in
                Gfx.without_clip (fun () -> List.iter (fun (x, y, w, h) -> Gfx.blit ta x y tc x y w h) rects) in
              let whole = [ (0, 0, b.bbw, b.bbh) ] in
              let place = (box_x + 1, box_y + 1, iw, ih) in
              if not b.bshown || b.bplace <> place then begin
                let (x, y, w, h) = place in
                ignore (Wlayer.place b.bl ~x ~y ~w ~h);
                b.bplace <- place
              end;
              let tp0 = now () in
              (* the frames' lives (mynos-b9xa.7), run over all the band
                 may show (its rows now and after a new base), in the
                 window's coordinates; what they drew differently: the
                 page's rectangles of the frames whose page, place in it,
                 scroll or controls changed, and of those gone *)
              let fdamage =
                if Hashtbl.length l.frames = 0 && Hashtbl.length frames_prepared = 0 then []
                else begin
                  let before = Hashtbl.copy frames_prepared in
                  Hashtbl.reset frames_prepared;
                  frames_drawn := [];
                  let nb = new_base () in
                  frame_mode := `Live;
                  Fun.protect ~finally:(fun () -> frame_mode := `All) (fun () ->
                      run_frames l page ~ox:page_x ~oy:top ~vy0:(top + min b.bbase nb) ~vy1:(top + max b.bbase nb + b.bbh) ~depth:0);
                  band_frames_top := Some top;
                  (* (where the pointer finds them: in the view) *)
                  frames_drawn := List.filter_map (fun (x0, y0, x1, y1, f, c, cp, cox, coy) ->
                      let ax = max x0 (box_x + 1) and ay = max y0 (box_y + 1)
                      and bx = min x1 (box_x + 1 + iw) and by = min y1 (box_y + 1 + ih) in
                      if bx > ax && by > ay then Some (ax, ay, bx, by, f, c, cp, cox, coy) else None) !frames_drawn;
                  let at t (x0, y0, x1, y1) = (x0 - page_x, y0 - t, x1 - x0, y1 - y0) in
                  let refocused = match b.bkey with [] -> true | k -> List.nth k 14 != List.nth key 14 in
                  match frames_top0 with
                  | None -> Hashtbl.fold (fun _ (x0, y0, x1, y1, _, _, _, _, _, _, _) acc -> at top (x0, y0, x1, y1) :: acc) frames_prepared []
                  | Some t0 ->
                    let changed = Hashtbl.fold (fun id (x0, y0, x1, y1, _, _, _, cox, coy, cp0, sc) acc ->
                        match Hashtbl.find_opt before id with
                        | Some (a0, b0, a1, b1, _, c, _, ox', oy', p0, sc') when a0 = x0 && a1 = x1 && ox' = cox
                                                                             && b0 - t0 = y0 - top && b1 - t0 = y1 - top && oy' - t0 = coy - top
                                                                             && p0 == cp0 && sc' = sc
                                                                             && controls_damage ~refocused ~focus:st.focus ~doc:c.doc cp0.items = Some [] -> acc
                        | Some (a0, b0, a1, b1, _, _, _, _, _, _, _) ->
                          let now_r = at top (x0, y0, x1, y1) and was = at t0 (a0, b0, a1, b1) in
                          if now_r = was then now_r :: acc else now_r :: was :: acc
                        | None -> at top (x0, y0, x1, y1) :: acc) frames_prepared [] in
                    Hashtbl.fold (fun id (x0, y0, x1, y1, _, _, _, _, _, _, _) acc ->
                        if Hashtbl.mem frames_prepared id then acc else at t0 (x0, y0, x1, y1) :: acc) before changed
                end in
              let unchanged = b.bvalid.(b.bk) && (match b.bpage with Some p -> p == bp | None -> false) && alike [ 0; 1; 2 ] b.bkey key
                              && fdamage = [] in
              let damage = match b.bpage with
                | Some old when b.bvalid.(b.bk) && fits b.bbase && alike [ 0; 1; 2; 12; 14 ] b.bkey key ->
                  (match band_damage old bp,
                         controls_damage ~refocused:(List.nth b.bkey 14 != List.nth key 14) ~focus:st.focus ~doc:l.doc page.items with
                   | Some r, Some c ->
                     let clip (x, y, w, h) =
                       let ax = max 0 (x + ox) and ay = max 0 (y - b.bbase)
                       and bx = min b.bbw (x + ox + w) and by = min b.bbh (y - b.bbase + h) in
                       if bx > ax && by > ay then Some (ax, ay, bx - ax, by - ay) else None in
                     let bars r = bars_of r ~ox ~oy:(-b.bbase) ~vy0:0 ~vy1:b.bbh in
                     let rs = List.filter_map clip (r @ c @ fdamage) @ bar_changes (bars bp) (bars old) in
                     let area = List.fold_left (fun a (_, _, w, h) -> a + w * h) 0 rs in
                     if area <= b.bbw * b.bbh / 4 then Some rs else None
                   | _ -> None)
                | _ -> None in
              (* (a box of the page the band paints anew now: its video's
                 layer painted anew too, mynos-b9xa.9) *)
              let stale_box =
                if unchanged && fits b.bbase then (fun _ -> false)
                else match damage with
                  | Some rs ->
                    let base = b.bbase in
                    (fun (x, y, w, h) -> List.exists (fun (rx, ry, rw, rh) ->
                         rx < x + ox + w && x + ox < rx + rw && ry < y - base + h && y - base < ry + rh) rs)
                  | None ->
                    if (match b.bpage with Some p -> p == bp | None -> false) && alike [ 0; 1; 2 ] b.bkey key && fdamage = []
                    then (fun _ -> false) else (fun _ -> true) in
              let shown = ref true in
              if unchanged && fits b.bbase then begin
                (* a scroll alone: the offset *)
                if py <> b.boy || not b.bshown then shown := Wlayer.show b.bl b.bk ~ox:0 ~oy:(py - b.bbase) ()
              end else begin
                let two = Array.length b.bl.Display.layer_buffers = 2 in
                let k = if two then 1 - b.bk else b.bk in
                (match damage with
                 | Some [] ->
                   if py <> b.boy || not b.bshown then shown := Wlayer.show b.bl b.bk ~ox:0 ~oy:(py - b.bbase) ()
                 | Some rs ->
                   incr frames_damaged;
                   if two && not b.bvalid.(k) then (copy b.bk k whole; b.bvalid.(k) <- true);
                   paint_into k b.bbase rs;
                   let x0 = List.fold_left (fun a (x, _, _, _) -> min a x) max_int rs
                   and y0 = List.fold_left (fun a (_, y, _, _) -> min a y) max_int rs
                   and x1 = List.fold_left (fun a (x, _, w, _) -> max a (x + w)) 0 rs
                   and y1 = List.fold_left (fun a (_, y, _, h) -> max a (y + h)) 0 rs in
                   shown := Wlayer.show b.bl k ~ox:0 ~oy:(py - b.bbase) ~x:x0 ~y:y0 ~w:(x1 - x0) ~h:(y1 - y0) ();
                   if two then copy k b.bk rs;
                   b.bk <- k
                 | None ->
                   incr frames_painted;
                   Hashtbl.reset !controls_drawn; videos_drawn := [];
                   let base = new_base () in
                   paint_into k base whole;
                   (* (all of it changed: told, for displayd writes back
                      from the caches only what changed) *)
                   shown := Wlayer.show b.bl k ~ox:0 ~oy:(py - base) ~x:0 ~y:0 ~w:b.bbw ~h:b.bbh ();
                   b.bvalid.(k) <- true; if two then b.bvalid.(1 - k) <- false;
                   b.bbase <- base; b.bk <- k);
                b.bpage <- Some bp; b.bkey <- key;
                controls_kept := !controls_drawn; focus_kept := st.focus;
                paint_time := !paint_time +. (now () -. tp0)
              end;
              (* the page's videos (mynos-b9xa.9): each in the band's rows
                 a layer over it, made (the page painted in its box black,
                 white, and as it is) when new or when the band painted
                 over it, placed at its part in view; the domain shows
                 their pictures. Refused: the page left to the window *)
              videos_drawn := []; video_rects := [];
              let tv0 = Mynos.uptime () in
              (match band_videos bp with
               | None | Some [] -> bvideos_drop ()
               | Some vs ->
                 if Atomic.get vlayers <> [] then (Atomic.set vlayers []; Gui.present_whole ());
                 let old = Atomic.get bvideos in
                 let made = ref [] and failed = ref false in
                 let vs = List.filter (fun (_, (_, y, _, h)) -> y + h > b.bbase && y < b.bbase + b.bbh) vs in
                 let next = List.filter_map (fun (vid, ((bx, by, bw, bh) as box)) ->
                     match Option.bind (Dom_api.video_res vid) (fun res -> Media_element.video_ring res ~w:bw ~h:bh) with
                     | None -> None    (* (no pictures yet: the band shows what it painted) *)
                     | Some ring ->
                       match List.find_opt (fun v -> v.bv_id = vid && v.bv_ring == ring && v.bv_box = box) old with
                       | Some v when not (stale_box box) -> Some v
                       | _ when !failed || bh > Wlayer.max_rows bw -> failed := true; None
                       | _ ->
                         match Wlayer.make ~count:1 win ~x:0 ~y:0 ~w:0 ~h:0 ~bw ~bh with
                         | Some vl when Array.length vl.Display.layer_buffers = 1 ->
                           let surf fill =
                             let sf = Gfx.create bw bh in
                             video_fill := fill;
                             frame_mode := `Draw;
                             Fun.protect ~finally:(fun () -> video_fill := None; frame_mode := `All) (fun () ->
                                 Gfx.without_clip (fun () -> Gfx.with_clip 0 0 bw bh (fun () ->
                                     Gfx.fill sf 0 0 bw bh page.background;
                                     paint_items ~target:sf ~items:(band_items bp) l bp ~ox:(-bx) ~oy:(-by) ~vy0:0 ~vy1:bh ~depth:0)));
                             sf in
                           let lb = surf (Some 0x000000) and lwh = surf (Some 0xFFFFFF) and own = surf None in
                           Gfx.without_clip (fun () -> Gfx.blit own 0 0 vl.Display.layer_buffers.(0) 0 0 bw bh);
                           let v = { bv_id = vid; bv_layer = vl; bv_ring = ring; bv_box = box; bv_lb = lb; bv_lwh = lwh;
                                     bv_seq = -1; bv_part = (0, 0, 0, 0); bv_cur = (0, 0, 0, 0); bv_shown = false } in
                           made := v :: !made;
                           Some v
                         | Some vl -> Wlayer.drop vl; failed := true; None
                         | None -> failed := true; None) vs in
                 videos_drawn := []; video_rects := [];
                 if !failed then begin
                   if debug then trace "band: a video's layer refused: the page left to the window";
                   List.iter (fun v -> Wlayer.drop v.bv_layer) !made;
                   bvideos_drop ();
                   bvideos_refused := Some bp; band_checked := None;
                   shown := false
                 end else begin
                   bvd_covering := next <> [] && List.length next = List.length vs;
                   let dropped = List.filter (fun v -> not (List.memq v next)) old in
                   if dropped <> [] || !made <> [] then
                     Mutex.protect Gui.present_lock (fun () ->
                         Atomic.set bvideos next;
                         List.iter (fun v -> Wlayer.drop v.bv_layer) dropped);
                   (* (the fixed and sticky boxes' layers made again, over them) *)
                   if !made <> [] then pins_drop ();
                   List.iter (fun v ->
                       let (bx, by, bw, bh) = v.bv_box in
                       let sx = bx + ox and sy = by - py in
                       let ax = max 0 sx and ay = max 0 sy and cx = min iw (sx + bw) and cy = min ih (sy + bh) in
                       let part = if cx > ax && cy > ay then (ax - sx, ay - sy, cx - ax, cy - ay) else (0, 0, 0, 0) in
                       let (_, _, pw, _) = part and (_, _, w0, _) = v.bv_part in
                       if not (pw = 0 && w0 = 0) && (part <> v.bv_part || not v.bv_shown) then begin
                         let (px, py', pw, ph) = part and (ox0, oy0, _, _) = v.bv_part in
                         (* (displayd checks each entry in turn: its rectangle
                            from its offset within its buffer. A new offset:
                            hidden, shown from it, then placed, in the same
                            present; else a part growing upwards, placed
                            before its offset changed, ran past the buffer and
                            was refused, which left the band) *)
                         let moved = pw > 0 && (not v.bv_shown || (px, py') <> (ox0, oy0)) in
                         let (_, _, w0, h0) = v.bv_part in
                         let show () =
                           (* (the first: all of it told, written back) *)
                           if v.bv_shown then ignore (Wlayer.show v.bv_layer 0 ~ox:px ~oy:py' ())
                           else (ignore (Wlayer.show v.bv_layer 0 ~ox:px ~oy:py' ~x:0 ~y:0 ~w:bw ~h:bh ()); v.bv_shown <- true) in
                         let place () = ignore (Wlayer.place v.bv_layer ~x:(box_x + 1 + ax) ~y:(box_y + 1 + ay) ~w:pw ~h:ph) in
                         let fits ox oy w h = ox + w <= bw && oy + h <= bh in
                         if not moved then place ()
                         else if fits ox0 oy0 pw ph then (place (); show ())       (* (placed from the old offset, then moved) *)
                         else if fits px py' w0 h0 then (show (); place ())        (* (moved with the old size, then placed) *)
                         else begin
                           ignore (Wlayer.place v.bv_layer ~x:0 ~y:0 ~w:0 ~h:0); show (); place ()
                         end;
                         v.bv_part <- (if pw > 0 then part else (ox0, oy0, 0, 0))
                       end) next;
                   if debug && (!made <> [] || dropped <> []) then
                     trace "band: %d videos' layers (%d made)%s" (List.length next) (List.length !made)
                       (String.concat "" (List.map (fun v -> let (x, y, w, h) = v.bv_box in Printf.sprintf " [#%d %d,%d %dx%d]" v.bv_id x y w h) next));
                   if next <> [] then start_video_domain ()
                 end);
              band_marks.(2) <- Mynos.uptime () -. tv0;
              (* the fixed and sticky boxes: layers of their own pixels
                 (alpha), over the band; painted again only when the page
                 changes or their clip does, moved as sticky ones move;
                 remade when their sizes change *)
              if not unchanged then incr pins_gen;
              let sizes = List.map (fun (_, (_, _, w, h), _) -> (w, h)) pins in
              if List.map (fun p -> (p.pw, p.ph)) !pin_layers <> sizes then begin
                pins_drop ();
                pin_layers := List.filter_map (fun (_, (x, y, w, h), _) ->
                    Option.map (fun pl -> { pl; pw = w; ph = h; pk = 0; prect = (0, 0, 0, 0); pkey = (-1, -1, -1);
                                            pid = -1; pitems = [||]; pfrac = (0., 0.); pop = 255; prun = None })
                      (Wlayer.make ~count:1 ~alpha:true win ~x:(box_x + 1 + x) ~y:(box_y + 1 + y) ~w ~h ~bw:w ~bh:h)) pins;
                if List.length !pin_layers <> List.length pins then (pins_drop (); shown := false; band_refused := Some (iw, ih))
              end;
              if !shown then
                List.iter2 (fun p (items, (x, y, w, h), (cx, cy)) ->
                    (* a layer's element (mynos-b9xa.4) alone in its layer, all
                       of it in the view: painted at full opacity, its items
                       compared, not the page's generation; moved and faded
                       as its group says, or by the display running its
                       animation (mynos-b9xa.5) *)
                    let moving = match items with
                      | [| Layout.Group ({ layer; m; items = gi; alpha; _ } as g) as it |] when layer <> Layout.no_layer && cx = 0 && cy = 0 ->
                        let (x0, y0, x1, y1) = item_bounds it in
                        if x1 - x0 = w && y1 - y0 = h then Some (layer, m, gi, alpha, Layout.Group { g with alpha = 255 }) else None
                      | _ -> None in
                    let set_op v =
                      if p.pop <> v then begin
                        (try Display.animate ~layer:p.pl ~ms:0 ~opacity:v win with Ipc.Remote_error _ | Mynos.Error _ -> ());
                        p.pop <- v
                      end in
                    (match moving with
                     | Some (lid, _, _, _, _) when lid = p.pid -> ()
                     | _ -> pin_unrun p; p.pitems <- [||]; set_op 255);
                    p.pid <- (match moving with Some (lid, _, _, _, _) -> lid | None -> -1);
                    let frac v = v -. Float.round v in
                    let items, repaint = match moving with
                      | Some (_, gm, gi, _, opaque) ->
                        [| opaque |],
                        p.pitems == [||] || not (items_same gi p.pitems) || p.pfrac <> (frac gm.(4), frac gm.(5))
                      | None -> items, p.pkey <> (!pins_gen, cx, cy) in
                    let k = match moving with Some _ -> (-1, -1, -1) | None -> (!pins_gen, cx, cy) in
                    if repaint then begin
                      if debug then trace "pin layer %d: painted %dx%d at %d,%d (%s)" p.pid w h x y
                          (match moving with Some (_, gm, _, ga, _) -> Printf.sprintf "moving, alpha %d, m %g,%g" ga gm.(4) gm.(5) | None -> "pinned");
                      let surf c =
                        let sf = Gfx.create w h in
                        frame_mode := `Draw;
                        Fun.protect ~finally:(fun () -> frame_mode := `All) (fun () ->
                            Gfx.without_clip (fun () -> Gfx.with_clip 0 0 w h (fun () ->
                                Gfx.fill sf 0 0 w h c;
                                paint_items ~target:sf ~items l page ~ox:(ox - x) ~oy:(-py - y) ~vy0:0 ~vy1:h ~depth:0)));
                        sf in
                      alpha_from (surf 0x000000) (surf 0xFFFFFF) p.pl.Display.layer_buffers.(0) w h;
                      (* (its one buffer repainted in place: all of it told
                         as changed, or displayd, seeing an offset alone,
                         would not write the new pixels back from the caches
                         and the controller could show the old ones) *)
                      if not (Wlayer.show p.pl 0 ~ox:0 ~oy:0 ~x:0 ~y:0 ~w ~h ()) then shown := false;
                      p.pkey <- k;
                      (match moving with
                       | Some (_, gm, gi, _, _) -> p.pitems <- gi; p.pfrac <- (frac gm.(4), frac gm.(5))
                       | None -> ())
                    end;
                    (* (the display running its animation: its key, its place at rest) *)
                    let run = match moving with
                      | None -> None
                      | Some (lid, gm, _, ga, _) ->
                        let rwx = box_x + 1 + x - int_of_float (Float.round gm.(4))
                        and rwy = box_y + 1 + y - int_of_float (Float.round gm.(5)) in
                        match Style.display_anim lid with
                        | Some da when (match p.prun with Some (k, a, b) -> k = da.da_key && a = rwx && b = rwy | None -> false) -> Some `Running
                        | Some ({ da_box = Some (bw, bh); _ } as da) ->
                          (match da.da_plan ~w:bw ~h:bh with
                           | Some plan when plan.Style.kf_iterations > 0. && List.length plan.kf_segs <= 16 ->
                             let zf v = int_of_float (Float.round (v *. z)) in
                             let pos a b = match a, b with Some a, Some b -> Some (rwx + zf a, rwy + zf b) | _ -> None in
                             let opa = Option.map (fun o -> int_of_float (Float.round (Float.min 1. (Float.max 0. o) *. 255.))) in
                             (* (every place of it in the page's box, no curve
                                overshooting one: the layer stays within the view) *)
                             let places = List.filter_map (fun (a, b) -> pos a b)
                                 ((plan.kf_from_x, plan.kf_from_y) :: List.map (fun (sg : Style.kf_seg) -> (sg.kf_x, sg.kf_y)) plan.kf_segs) in
                             let inside = List.for_all (fun (px, py) ->
                                 px >= box_x + 1 && py >= box_y + 1 && px + w <= box_x + 1 + iw && py + h <= box_y + 1 + ih) places in
                             let tame = List.for_all (fun (sg : Style.kf_seg) -> sg.kf_x = None || match sg.kf_easing with
                                 | Style.Ease_bezier (_, y1, _, y2) -> y1 >= 0. && y1 <= 1. && y2 >= 0. && y2 <= 1.
                                 | _ -> true) plan.kf_segs in
                             if not (inside && tame) then None
                             else begin
                               set_op ga;
                               let elapsed = (!Style.clock () -. da.da_start) *. 1000. in
                               let segs = List.map (fun (sg : Style.kf_seg) ->
                                   { Display.ms = int_of_float (Float.round sg.kf_ms); pos = pos sg.kf_x sg.kf_y;
                                     opacity = opa sg.kf_opacity; timing = kf_timing sg.kf_easing }) plan.kf_segs in
                               match Display.keyframes ~layer:p.pl ~delay:(int_of_float (Float.round (plan.kf_delay -. elapsed)))
                                       ~iterations:plan.kf_iterations
                                       ~direction:(match plan.kf_direction with
                                           | "reverse" -> `Reverse | "alternate" -> `Alternate
                                           | "alternate-reverse" -> `Alternate_reverse | _ -> `Normal)
                                       ~fill:(match plan.kf_fill with
                                           | "forwards" -> `Forwards | "backwards" -> `Backwards | "both" -> `Both | _ -> `None)
                                       ?from_pos:(pos plan.kf_from_x plan.kf_from_y) ?from_opacity:(opa plan.kf_from_opacity) win segs with
                               | () ->
                                 if debug then trace "layer %d: the display runs its animation (%s) from %d,%d" lid da.da_key rwx rwy;
                                 p.prun <- Some (da.da_key, rwx, rwy); p.pop <- -1;
                                 Style.set_display_run lid true;
                                 Some `Running
                               | exception (Ipc.Remote_error _ | Mynos.Error _ | Failure _) -> None
                             end
                           | _ -> None)
                        | _ -> None in
                    (match run, moving with
                     | Some `Running, _ -> ()
                     | None, Some (_, _, _, ga, _) ->
                       pin_unrun p;
                       set_op ga;
                       if p.prect <> (x, y, w, h) then begin
                         ignore (Wlayer.place p.pl ~x:(box_x + 1 + x) ~y:(box_y + 1 + y) ~w ~h);
                         p.prect <- (x, y, w, h)
                       end
                     | None, None ->
                       if p.prect <> (x, y, w, h) then begin
                         ignore (Wlayer.place p.pl ~x:(box_x + 1 + x) ~y:(box_y + 1 + y) ~w ~h);
                         p.prect <- (x, y, w, h)
                       end)) !pin_layers pins;
              frame_way := (if unchanged && fits b.bbase then "band: the offset" else match damage with
                  | Some [] -> "band: nothing" | Some _ -> "band: rectangles" | None -> "band: whole");
              if debug then
                trace "band: py %d base %d rows %d; %s; pins %d; shown %b" py b.bbase b.bbh
                  (if unchanged && fits b.bbase then "the offset" else match damage with
                    | Some [] -> "nothing" | Some rs -> Printf.sprintf "%d rectangles" (List.length rs) | None -> "whole")
                  (List.length pins) !shown;
              b.boy <- py; b.bshown <- true; band_marks.(1) <- Mynos.uptime ();
              (* (the box in the window under the layer: left as it is, and
                 promised so to Gui, which compares none of it; its kept
                 painting no longer the page's) *)
              page_painted := None;
              if !shown then (box_skipped := true; box_parts := []);
              inner_bars := bars_of page ~ox:page_x ~oy:top ~vy0:box_y ~vy1:(box_y + box_h);
              if not !shown then (band_drop (); page_painted := None; last_clean := false);
              !shown in
          let reuse = !last_clean && (match !last_g with Some g' -> g' == g | None -> false) && not over_start in
          box_parts := [];
          controls_drawn := Hashtbl.copy !controls_kept;
          (match !page_painted, !painted_page with
           | _ when band_ok && band_frame () -> ()
           | Some (buf, k), _ when copyable && not !kept_incomplete && same_key k key ->
             incr frames_kept;
             if reuse then box_skipped := true else Gfx.blit buf 0 0 g box_x box_y box_w box_h
           | Some (buf, k), Some old when keepable && not !kept_incomplete && (!video_rects = [] || !vd_covering) && base_same k
                                         && not (frame_in_group page.items) ->
             let tp0 = now () in
             (* the frames' lives, all, as a painting runs them *)
             let before = Hashtbl.copy frames_prepared in
             Hashtbl.reset frames_prepared;
             frames_drawn := [];
             frame_mode := `Live;
             Fun.protect ~finally:(fun () -> frame_mode := `All) (fun () ->
                 run_frames l page ~ox:page_x ~oy:top ~vy0:box_y ~vy1:(box_y + box_h) ~depth:0);
             (* what changed: the page's items; the frames whose page,
                place or scroll did, the frames gone *)
             let rects = match Layout.damage old page,
                               controls_damage ~refocused:(List.nth k 14 != List.nth key 14) ~focus:st.focus ~doc:l.doc page.items with
               | None, _ | _, None -> None
               | Some r, Some controls ->
                 let r = r @ controls in
                 let r = List.filter_map (fun (x, y, w, h) -> clip_box (x + page_x, y + top, w, h)) r in
                 (* (the scroll containers' bars that moved, came or went) *)
                 let r = r @ List.filter_map clip_box
                           (bar_changes (bars_of page ~ox:page_x ~oy:top ~vy0:box_y ~vy1:(box_y + box_h)) !inner_bars) in
                 (* (and those whose controls show other: a field typed in,
                    its caret moved, the tree as it was) *)
                 let refocused = List.nth k 14 != List.nth key 14 in
                 let fr = Hashtbl.fold (fun id (x0, y0, x1, y1, _, _, _, cox, coy, cp0, sc) acc ->
                     match Hashtbl.find_opt before id with
                     | Some (a0, b0, a1, b1, _, c, _, ox', oy', p0, sc') when a0 = x0 && b0 = y0 && a1 = x1 && b1 = y1
                                                                          && ox' = cox && oy' = coy && p0 == cp0 && sc' = sc
                                                                          && controls_damage ~refocused ~focus:st.focus ~doc:c.doc cp0.items = Some [] -> acc
                     | _ -> (match clip_box (x0, y0, x1 - x0, y1 - y0) with Some b -> b :: acc | None -> acc)) frames_prepared [] in
                 let gone = Hashtbl.fold (fun id (x0, y0, x1, y1, _, _, _, _, _, _, _) acc ->
                     if Hashtbl.mem frames_prepared id then acc
                     else match clip_box (x0, y0, x1 - x0, y1 - y0) with Some b -> b :: acc | None -> acc) before [] in
                 Some (r @ fr @ gone) in
             let area = match rects with Some r -> List.fold_left (fun a (_, _, w, h) -> a + w * h) 0 r | None -> max_int in
             (match rects with
              | Some rects when area <= box_w * box_h / 4 ->
                incr frames_damaged;
                vd_paint := `Part rects; videos_drawn := [];
                (* (the box as the last frame left it: the rectangles alone) *)
                if reuse then (box_skipped := true; box_parts := rects)
                else Gfx.blit buf 0 0 g box_x box_y box_w box_h;
                frame_mode := `Draw;
                Fun.protect ~finally:(fun () -> frame_mode := `All) (fun () ->
                    List.iter (fun (rx, ry, rw, rh) ->
                        Gfx.with_clip rx ry rw rh (fun () ->
                            Gfx.fill g rx ry rw rh page.background;
                            paint_items l page ~ox:page_x ~oy:top ~vy0:ry ~vy1:(ry + rh) ~depth:0)) rects);
                if damage_check then begin
                  let part = Gfx.create (max 1 box_w) (max 1 box_h) and whole = Gfx.create (max 1 box_w) (max 1 box_h) in
                  Gfx.blit g box_x box_y part 0 0 box_w box_h;
                  Gfx.fill g box_x box_y box_w box_h page.background;
                  draw_whole ();
                  Gfx.blit g box_x box_y whole 0 0 box_w box_h;
                  let n = ref 0 in
                  for i = 0 to Bigarray.Array1.dim part.Gfx.pixels - 1 do
                    if Bigarray.Array1.unsafe_get part.Gfx.pixels i <> Bigarray.Array1.unsafe_get whole.Gfx.pixels i then incr n
                  done;
                  trace "damage check: %s" (if !n = 0 then "the same" else Printf.sprintf "%d pixels differ (painted again: %s)" !n
                      (String.concat " " (List.map (fun (x, y, w, h) -> Printf.sprintf "%d,%d %dx%d" x y w h) rects)))
                end
              | _ ->
                (* (the frames' lives ran: drawn from them) *)
incr frames_painted;
                draw_whole ());
             paint_time := !paint_time +. (now () -. tp0);
             to_keep := Some key; to_keep_page := Some page
           | Some (buf, _ :: k), _ when copyable && not !kept_incomplete && !video_rects <> [] && same_key k (List.tl key) ->
             incr frames_kept;
             Gfx.blit buf 0 0 g box_x box_y box_w box_h;
             let rects = !video_rects in
             video_rects := [];
             List.iter (fun (rx, ry, rw, rh) ->
                 Gfx.with_clip rx ry rw rh (fun () ->
                     paint_items l page ~ox:page_x ~oy:top ~vy0:ry ~vy1:(ry + rh) ~depth:0)) rects;
             (* (the same boxes again: a video's rect recorded where it was
                drawn, only those cut by the clips above) *)
             if !video_rects = [] then video_rects := rects;
             to_keep := Some key; to_keep_page := Some page
           | _ ->
incr frames_painted;
             vd_paint := `Whole; videos_drawn := [];
             Hashtbl.reset !controls_drawn;
             Gfx.fill g box_x box_y box_w box_h page.background;
             frames_drawn := [];
             Hashtbl.reset frames_prepared;
             video_rects := [];
             mark "before paint";
             let tp0 = now () in
             paint_items l page ~ox:page_x ~oy:top ~vy0:box_y ~vy1:(box_y + box_h) ~depth:0;
             paint_time := !paint_time +. (now () -. tp0);
             mark "paint";
             (* kept once Gui.scroll has returned: its clip (the window's
                coordinates) would cut the copy (the buffer's) *)
             to_keep := Some key; to_keep_page := Some page);
          (* the video domain's layers: made again for the videos a whole
             painting drew, or those a partial one touched (one moved, or
             one drawn only through a transform: none, the loop draws them) *)
          if video_domain then begin
            let make (vid, ring, (bx, by, bw, bh), (lx, ly, lw, lh)) =
              let paint c =
                video_fill := Some c;
                Fun.protect ~finally:(fun () -> video_fill := None; frame_mode := `All) (fun () ->
                    frame_mode := `Draw;
                    Gfx.with_clip lx ly lw lh (fun () ->
                        Gfx.fill g lx ly lw lh page.background;
                        paint_items l page ~ox:page_x ~oy:top ~vy0:ly ~vy1:(ly + lh) ~depth:0));
                let b = Gfx.create lw lh in
                (* (unclipped: a blit cuts its destination to the clip in
                   force, the page's box's, in the window's coordinates) *)
                Gfx.without_clip (fun () -> Gfx.blit g lx ly b 0 0 lw lh);
                b in
              (* (the frame's own painting there kept: the poster, before a picture) *)
              let own = Gfx.create lw lh in
              Gfx.without_clip (fun () -> Gfx.blit g lx ly own 0 0 lw lh);
              let lb = paint 0x000000 in
              let lwh = paint 0xFFFFFF in
              Gfx.without_clip (fun () -> Gfx.blit own 0 0 g lx ly lw lh);
              { lid = vid; ring; bx; by; bw; bh; lx; ly; lw; lh; lb; lwh; seq = -1 } in
            (* each video once: its box, the bounds of its parts drawn straight *)
            let videos () =
              let ids = List.sort_uniq compare (List.map (fun (v, _, _, _, _) -> v) !videos_drawn) in
              List.map (fun vid ->
                  let mine = List.filter (fun (v, _, _, _, _) -> v = vid) !videos_drawn in
                  let straight = List.filter (fun (_, _, d, _, _) -> d) mine in
                  match straight with
                  | [] -> Error vid
                  | (_, ring, _, box, _) :: _ ->
                    let x0 = List.fold_left (fun a (_, _, _, _, (x, _, _, _)) -> min a x) max_int straight
                    and y0 = List.fold_left (fun a (_, _, _, _, (_, y, _, _)) -> min a y) max_int straight
                    and x1 = List.fold_left (fun a (_, _, _, _, (x, _, w, _)) -> max a (x + w)) min_int straight
                    and y1 = List.fold_left (fun a (_, _, _, _, (_, y, _, h)) -> max a (y + h)) min_int straight in
                    let bx, by, bw, bh = box in
                    let x0 = max x0 bx and y0 = max y0 by and x1 = min x1 (bx + bw) and y1 = min y1 (by + bh) in
                    if x1 > x0 && y1 > y0 then Ok (vid, ring, box, (x0, y0, x1 - x0, y1 - y0)) else Error vid) ids in
            let set ls covering =
              if debug then
                trace "video domain: %d layers%s; drawn %s%s" (List.length ls)
                  (String.concat "" (List.map (fun l -> Printf.sprintf " [%d,%d %dx%d]" l.lx l.ly l.lw l.lh) ls))
                  (match !videos_drawn with
                   | [] -> "none"
                   | d -> String.concat " " (List.map (fun (v, _, straight, (bx, by, bw, bh), (x, y, w, h)) ->
                       Printf.sprintf "#%d%s box %d,%d %dx%d part %d,%d %dx%d" v (if straight then "" else " (through a transform)")
                         bx by bw bh x y w h) d))
                  (if st.popup <> None then "; a list open" else "");
              (* (one gone, or elsewhere: its last picture is the domain's,
                 in the window's pixels, not in this frame's buffer) *)
              let places = List.map (fun l -> (l.lid, l.lx, l.ly, l.lw, l.lh)) in
              if places ls <> places (Atomic.get vlayers) then Gui.present_whole ();
              Atomic.set vlayers ls;
              Option.iter (fun win -> hw_choose win ls) (Atomic.get vwindow);
              vd_covering := covering && ls <> [];
              if ls <> [] then start_video_domain () in
            (match !vd_paint with
             | _ when st.popup <> None -> set [] false   (* (a list open over the page: the loop draws) *)
             | `Kept -> ()
             | `Whole ->
               let vs = videos () in
               if List.exists Result.is_error vs then set [] false
               else set (List.map make (List.filter_map Result.to_option vs)) true
             | `Part rects ->
               let old = Atomic.get vlayers in
               let vs = videos () in
               let fits = function
                 | Ok (vid, ring, (bx, by, bw, bh), _) ->
                   List.exists (fun lr -> lr.lid = vid && lr.ring == ring && lr.bx = bx && lr.by = by && lr.bw = bw && lr.bh = bh) old
                 | Error _ -> false in
               if not (List.for_all fits vs) then begin
                 (* (a video moved, or another: a whole painting next) *)
                 set [] false;
                 to_keep := None
               end else begin
                 let touches lr = List.exists (fun (x, y, w, h) ->
                     x < lr.lx + lr.lw && lr.lx < x + w && y < lr.ly + lr.lh && lr.ly < y + h) rects in
                 set (List.map (fun lr -> if touches lr then make (lr.lid, lr.ring, (lr.bx, lr.by, lr.bw, lr.bh), (lr.lx, lr.ly, lr.lw, lr.lh)) else lr) old) true
               end)
          end;
          (* the caret of the editing host the keys go to (its page's or
             frame's layout's box for the selection's position), over the
             page, cut to the page's or the frame's box *)
          (let ks = match !key_session with
             | Some ks when not ks.Scripts.closed -> Some ks
             | _ -> l.session in
           match ks with
           | Some ks when ks.Scripts.dom.caret <> None || ks.Scripts.dom.caret_range <> None || ks.Scripts.dom.sel_segments <> [] ->
             let place =
               if (match l.session with Some x -> x == ks | None -> false) then
                 Some (page, page_x, top, box_x, box_y, box_x + box_w, box_y + box_h)
               else List.find_map (fun (x0, y0, x1, y1, _, c, cp, cox, coy) ->
                   match c.session with Some x when x == ks -> Some (cp, cox, coy, x0, y0, x1, y1) | _ -> None) !frames_drawn in
             (match place with
              | Some (pg, ox, oy, x0, y0, x1, y1) ->
                (* (a selection: its highlight, translucent, over the text) *)
                List.iter (fun (tn, s0, e0) ->
                    List.iter (fun (hx, hy, hw, hh) ->
                        let ax = max x0 (ox + hx) and ay = max y0 (oy + hy)
                        and bx = min x1 (ox + hx + hw) and by = min y1 (oy + hy + hh) in
                        if bx > ax && by > ay then
                          Gfx.draw_mask ~opacity:90 g ax ay (full_mask (bx - ax) (by - ay)) 0x3390FF)
                      (Layout.text_spans pg tn s0 e0)) ks.Scripts.dom.sel_segments;
                (match Dom_api.caret_now ks.Scripts.dom with
                 | Some (n, b) ->
                   (match Layout.caret_rect pg n b with
                    | Some (cx, cy, ch) ->
                      let sx = ox + cx and sy = oy + cy in
                      if sx >= x0 && sx < x1 && sy + ch > y0 && sy < y1 then begin
                        let ya = max sy y0 and yb = min (sy + ch) y1 in
                        Gfx.fill g sx ya 1 (yb - ya) 0x000000
                      end
                    | None -> ())
                 | None -> ())
              | None -> ())
           | _ -> ());
          (* a select's options, over the page *)
          (match st.popup with
           | Some (sel, px, py, pw, font) ->
             let opts = Forms.options sel in
             let rowh = font.line + 4 in
             let ow = List.fold_left (fun m o -> max m (Fonts.width font (Forms.option_label o) + 16)) pw opts in
             let sx = page_x + px and sy = top + py in
             Gfx.fill g sx sy ow (rowh * List.length opts + 2) 0xFFFFFF;
             Gfx.rect g sx sy ow (rowh * List.length opts + 2) 0x767676;
             let chosen = Forms.selected sel in
             List.iteri (fun i o ->
                 let ry = sy + 1 + i * rowh in
                 let pointed = ui.Gui.mx >= sx && ui.Gui.mx < sx + ow && ui.Gui.my >= ry && ui.Gui.my < ry + rowh in
                 if pointed && (ui.Gui.mx, ui.Gui.my) <> !popup_pointer then (popup_mark := i; popup_pointer := (ui.Gui.mx, ui.Gui.my));
                 let over = i = !popup_mark in
                 if over then Gfx.fill g (sx + 1) ry (ow - 2) rowh 0x1A73E8
                 else if (match chosen with Some c -> c == o | None -> false) then Gfx.fill g (sx + 1) ry (ow - 2) rowh 0xE8EEF7;
                 draw_string g (sx + 8) (ry + 2 + font.ascent) (Forms.option_label o) (if over then 0xFFFFFF else 0x202122) font)
               opts
           | None -> ());
          if still then !offset + box_h - 2 else page.height);
      (match !to_keep with
       | Some key ->
         let buf = match !page_painted with
           | Some (b, _) when b.Gfx.width = box_w && b.Gfx.height = box_h -> b
           | _ -> Gfx.create (max 1 box_w) (max 1 box_h) in
         (* (a box the frame left: its buffer, the last page, but where it
            drew) *)
         (match !page_painted with
          | Some (b, _) when b == buf && !box_skipped ->
            List.iter (fun (x, y, w, h) -> Gfx.blit g x y buf (x - box_x) (y - box_y) w h) !box_parts
          | _ -> Gfx.blit g box_x box_y buf 0 0 box_w box_h);
         page_painted := Some (buf, key);
         painted_page := !to_keep_page;
         controls_kept := !controls_drawn; focus_kept := st.focus;
         kept_incomplete := !paint_incomplete
       | None -> ());
      (* find in page: its matches, translucent over the text; the one
         shown stronger. The page's in its view; a frame's where it was
         drawn, within its box *)
      (match st.find with
       | Some q when not full ->
         let m = find_of page st.shown q in
         if Array.length m > 0 then begin
           let sp = Layout.scrolled page ~sx:st.hscroll ~sy:!offset and top = !top_ref in
           let bx0 = box_x and by0 = box_y and bx1 = box_x + box_w - 14 and by1 = box_y + box_h in
           let place (s : find_src) = match s.qframe with
             | None -> Some (sp, page_x, top, (bx0, by0, bx1, by1))
             | Some f ->
               List.find_map (fun (x0, y0, x1, y1, f', _, cp, cox, coy) ->
                   if f' == f then Some (cp, cox, coy, (max x0 bx0, max y0 by0, min x1 bx1, min y1 by1)) else None)
                 !frames_drawn in
           Array.iteri (fun i hit ->
               match place hit.msrc with
               | None -> ()
               | Some (pg, ox, oy, (x0, y0, x1, y1)) ->
                 List.iter (fun ((fi, _, _) as part) ->
                     if fi < Array.length pg.Layout.frags then begin
                       let fr = pg.Layout.frags.(fi) in
                       if oy + fr.hy + fr.hh > y0 && oy + fr.hy < y1 then
                         (* (cut, as its text is, by the overflow clip it is in) *)
                         let cx0, cy0, cx1, cy1 = match fr.hclip with
                           | Some (a, b, c, d) -> (ox + a, oy + b, ox + c, oy + d)
                           | None -> (min_int, min_int, max_int, max_int) in
                         match Find.rect pg part with
                         | Some (x, y, w, h) ->
                           let ax = max (max x0 cx0) (ox + x) and ay = max (max y0 cy0) (oy + y)
                           and bx = min (min x1 cx1) (ox + x + w) and by = min (min y1 cy1) (oy + y + h) in
                           if bx > ax && by > ay then
                             if i = st.find_cur then Gfx.draw_mask ~opacity:150 g ax ay (full_mask (bx - ax) (by - ay)) 0xFF8C00
                             else Gfx.draw_mask ~opacity:110 g ax ay (full_mask (bx - ax) (by - ay)) 0xFFD400
                         | None -> ()
                     end) hit.mparts) m
         end
       | _ -> ());
      (* the sideways bar, at the view's foot: dragged, the page follows *)
      if max_h > 0 then begin
        let bar_x = box_x + 1 and bar_y = box_y + box_h - 9 and bar_w = view_w and bar_h = 8 in
        let thumb = max 24 (bar_w * view_w / max 1 page_w) in
        let room = max 1 (bar_w - thumb) in
        let px, py = ui.Gui.press in
        if ui.Gui.buttons land 1 <> 0 && px >= bar_x && px < bar_x + bar_w && py >= bar_y && py < bar_y + bar_h then
          st.hscroll <- max 0 (min max_h ((ui.Gui.mx - bar_x - thumb / 2) * max_h / room));
        let tx = bar_x + (room * st.hscroll / max_h) in
        Gfx.fill g bar_x bar_y bar_w bar_h 0xEDF1F4;
        Gfx.fill g tx (bar_y + 2) thumb (bar_h - 4) 0xA9B4BE
      end;
      (* the element under the pointer, as a click finds it (painted last
         there: CSS 2.1 Appendix E's order; pointer-events: none passed
         through), kept while the pointer and the page stay *)
      let hit_at mx my =
        if my < box_y || my >= box_y + box_h then None
        else
          let px = mx - page_x and py = my - !top_ref in
          match !hit_memo with
          | Some (p, x, y, r) when p == page && x = px && y = py -> r
          | _ -> let r = Layout.element_at () page ~x:px ~y:py in hit_memo := Some (page, px, py, r); r in
      (* a link under the pointer, shown below: the hyperlink a click there
         would follow (mynos-3a9g.41) *)
      let link_at mx my =
        Option.bind (hit_at mx my) (fun n -> Option.bind (anchor_of n) (fun a -> Dom.attr a "href")) in
      (* the form control under the pointer: the element there or its
         nearest ancestor drawn as a control there (an overlay over a
         control: not it) *)
      let control_in (page : Layout.page) hit px py =
        match hit with
        | None -> None
        | Some n ->
          (* (within a group, a transformed or rounded box's: the point
             where its matrix's inverse puts it) *)
          let rec controls items fx fy acc = Array.fold_left (fun acc (it : Layout.item) ->
              match it with
              | Control { x; y; w; h; node; font; _ }
                when fx >= float x && fx < float (x + w) && fy >= float y && fy < float (y + h) ->
                (node, (node, x, y, w, h, font)) :: acc
              | Group { m; items; _ } ->
                let det = m.(0) *. m.(3) -. m.(1) *. m.(2) in
                if det = 0. then acc
                else
                  let dx = fx -. m.(4) and dy = fy -. m.(5) in
                  controls items ((m.(3) *. dx -. m.(2) *. dy) /. det) ((m.(0) *. dy -. m.(1) *. dx) /. det) acc
              | _ -> acc) acc items in
          let here = controls page.items (float px) (float py) [] in
          if here = [] then None
          else Option.map (fun c -> List.assq c here) (flat_ancestor (fun a -> List.mem_assq a here) n) in
      (* (over a frame: its page's control, placed as the page's are, from
         page_x and the top: a field's caret, a select's list, where they
         are on the screen) *)
      let control_at mx my =
        match frame_at mx my with
        | Some (_, _, _, _, _, _, cp, cox, coy) ->
          let x = mx - cox and y = my - coy in
          Option.map (fun (node, cx, cy, w, h, font) -> (node, cx + cox - page_x, cy + coy - !top_ref, w, h, font))
            (control_in cp (Layout.element_at () cp ~x ~y) x y)
        | None -> control_in page (hit_at mx my) (mx - page_x) (my - !top_ref) in
      (* the byte of a text control's value at a point of the window (out
         of it: the nearest), by its text as last painted *)
      let text_pos (node : Dom.node) (_, x, y, _, _, (font : Fonts.font)) mx my =
        let v = Forms.text node in
        match Forms.kind node, Hashtbl.find_opt text_painted node.id with
        | Forms.Area, Some (font, wrap, width, shift) ->
          let rows = Array.of_list (Forms.area_rows font ~wrap ~width v) in
          if Array.length rows = 0 then 0
          else
            let r = max 0 (min (Array.length rows - 1) ((my - (!top_ref + y + 2) + shift) / max 1 font.line)) in
            let o, t = rows.(r) in
            o + area_byte font t (mx - (page_x + x + 4))
        | _, painted ->
          let shift = match painted with Some (_, _, _, sh) -> sh | None -> 0 in
          field_byte node font v (mx - (page_x + x + 4) + shift) in
      let is_text n = match Forms.kind n with Forms.Field _ | Forms.Area -> not (Forms.disabled n) | _ -> false in
      (* the open select's option under the pointer *)
      let popup_at mx my =
        match st.popup with
        | Some (sel, px, py, pw, font) ->
          let opts = Forms.options sel in
          let rowh = font.line + 4 in
          let ow = List.fold_left (fun m o -> max m (Fonts.width font (Forms.option_label o) + 16)) pw opts in
          let sx = page_x + px and sy = !top_ref + py + 1 in
          if mx >= sx && mx < sx + ow && my >= sy && my < sy + rowh * List.length opts then
            List.nth_opt opts ((my - sy) / rowh)
          else None
        | None -> None in
      st.hover <- Option.map (Url.resolve st.shown.base) (link_at ui.Gui.mx ui.Gui.my);
      (match frame_at ui.Gui.mx ui.Gui.my with
       | Some (_, _, _, _, _, c, cp, cox, coy) ->
         st.hover <- Option.map (fun (k : Layout.link) -> Url.resolve c.base k.href)
             (link_in cp (ui.Gui.mx - cox) (ui.Gui.my - coy))
       | None -> ());
      (* the pointer (CSS UI 4, 8.1): the cursor of the element under it
         (inherited); pointer, the hand; text, the I-beam; any other the
         arrow (the only shapes the display has); auto, the user agent's:
         over a link the hand, over a text field the I-beam *)
      (* :hover (Selectors 4): the element under the pointer, the page's
         and, over a frame, the frame's (the others': none); no popup open *)
      (* (with the DOM's lock: a layout behind, relayout_behind, restyles
         with it, and would else see it change midway, the elements it
         marked dropped, mynos-3a9g.73, .85; the next frame's then) *)
      if locked then (let over = if st.popup = None then hit_at ui.Gui.mx ui.Gui.my else None in
       set_hover st.shown over;
       let under = match frame_at ui.Gui.mx ui.Gui.my with
         | Some (_, _, _, _, _, c, cp, cox, coy) when over <> None ->
           set_hover c (Layout.element_at () cp ~x:(ui.Gui.mx - cox) ~y:(ui.Gui.my - coy)); Some c
         | _ -> None in
       List.iter (fun (_, _, _, _, _, c, _, _, _) -> if (match under with Some u -> u != c | None -> true) then set_hover c None) !frames_drawn);
      (* (over a frame: the element under it in the frame's document, by
         that document's styles: consent dialogs in frames, Google's) *)
      let cursor_of styles n = Option.fold ~none:"auto" ~some:(fun (s : Style.t) -> s.cursor) (Style.get styles n) in
      let cursor =
        if st.popup <> None then "auto"
        else match frame_at ui.Gui.mx ui.Gui.my with
          | Some (_, _, _, _, _, c, cp, cox, coy) ->
            (match Layout.element_at () cp ~x:(ui.Gui.mx - cox) ~y:(ui.Gui.my - coy), c.styled with
             | Some n, Some (_, styles) -> cursor_of styles n
             | _ -> "auto")
          | None ->
            (match hit_at ui.Gui.mx ui.Gui.my, st.shown.styled with
             | Some n, Some (_, styles) -> cursor_of styles n
             | _ -> "auto") in
      (match cursor with
       | "pointer" -> ui.Gui.pointer <- Display.Hand
       | "text" | "vertical-text" -> ui.Gui.pointer <- Display.Text
       | "auto" ->
         if st.hover <> None then ui.Gui.pointer <- Display.Hand;
         (match control_at ui.Gui.mx ui.Gui.my with
          | Some (node, _, _, _, _, _) when st.popup = None ->
            (match Forms.kind node with
             | Forms.Field _ | Forms.Area -> ui.Gui.pointer <- Display.Text
             | _ -> ())
          | _ -> ())
       | _ -> ui.Gui.pointer <- Display.Arrow);
      (* a select's list open: Up, Down, Home, End mark an option; Enter
         or Space chooses it (input, change); Escape or Tab closes it *)
      (match st.popup with
       | Some (sel, _, _, _, _) ->
         let opts = Array.of_list (Forms.options sel) in
         let n = Array.length opts in
         List.iter (fun k -> if st.popup <> None then match k with
             | "\027[A" -> popup_mark := max 0 (!popup_mark - 1)
             | "\027[B" -> popup_mark := min (n - 1) (!popup_mark + 1)
             | "\027[H" | "\027[1~" -> popup_mark := 0
             | "\027[F" | "\027[4~" -> popup_mark := n - 1
             | "\r" | "\n" | " " ->
               if !popup_mark >= 0 && !popup_mark < n && not (Forms.disabled opts.(!popup_mark)) then begin
                 let o = opts.(!popup_mark) in
                 let was = Forms.selected sel in
                 Forms.select sel o;
                 if (match was with Some w -> w != o | None -> true) then (ignore (event sel "input"); ignore (event sel "change"))
               end;
               st.popup <- None
             | "\027" | "\t" -> st.popup <- None
             | _ -> ()) ui.Gui.keys;
         ui.Gui.keys <- []
       | None -> ());
      (* a click: an event for the scripts at what is under it (the
         innermost element with a box there: Layout.element_at); its
         default action unless they prevent it *)
      (* a click while the scripts have the tree: kept, and made in the
         frame that has it (its press, its release, its count), after the
         pointer's queued events; none lost (w3schools' consent dialog,
         whose page and frame keep their scripts busy, lost most) *)
      let replayed = ref None in
      if ui.Gui.clicked && not locked && st.popup = None then begin
        held_click := Some (ui.Gui.press, (ui.Gui.mx, ui.Gui.my), ui.Gui.clicks);
        ui.Gui.clicked <- false
      end else if locked && not ui.Gui.clicked then
        (match !held_click with
         | Some (p, (rx, ry), n) ->
           held_click := None;
           replayed := Some (ui.Gui.press, ui.Gui.mx, ui.Gui.my, ui.Gui.clicks);
           ui.Gui.clicked <- true; ui.Gui.press <- p; ui.Gui.mx <- rx; ui.Gui.my <- ry; ui.Gui.clicks <- n
         | None -> ());
      (* a click in a frame: its scripts' event, its link (the frame goes
         there; the window, for _top, _parent, _blank) *)
      (* (a release that ended a drag: no click) *)
      let drag_released = !dnd_done in
      dnd_done := false;
      if drag_released then st.sel <- None;
      let frame_clicked =
        ui.Gui.clicked && not drag_released && st.popup = None && (let px, py = ui.Gui.press in frame_at px py <> None) in
      (* (a submit button's activation, the element clicked's or its
         ancestor's; whether the frame's click event left its default) *)
      let rec submit_button (n : Dom.node) = match Forms.kind n with
        | Forms.Button { submit = true; _ } when not (Forms.disabled n) -> Some n
        | _ -> (match n.parent with Some p -> submit_button p | None -> None) in
      let frame_allowed = ref true in
      (if frame_clicked && locked then
         let px, py = ui.Gui.press in
         match frame_at px py with
         | Some (_, _, _, _, f, c, cp, cox, coy) ->
           st.focus <- None;
           (* (a frame without scripts: its document the keys' (its
              select's), the page's focus on its iframe) *)
           if c.session = None then begin
             Nodes.focus_by_key := false; key_focus := None; key_session := None; focus_page := Some c;
             focus_in f.fpage (Some f.felement)
           end;
           let x = px - cox and y = py - coy in
           let allowed = match c.session with
             | Some s -> (match Layout.element_at () cp ~x ~y with
                 | Some n ->
                   let ok = Scripts.event ~at:(unzoom z x, unzoom z y - f.fscroll) s n "click" in
                   if debug then trace "click in a frame at %d,%d: %s%s" x y (Dom.name n)
                       (match Dom.attr n "class" with Some c -> "." ^ c | None -> "");
                   (* its default action: a submit button's activation (the
                      HTML Standard's), its form submitted by the frame's
                      scripts (the submit event first: a consent dialog's
                      Decline and Accept, w3schools') *)
                   (if ok then Option.iter (fun b -> submit ~submitter:b b) (submit_button n));
                   ok
                 | None -> if debug then trace "click in a frame at %d,%d: nothing" x y; true)
             | None ->
               (* (no scripts: a submit button's activation, the frame's form
                  validated and sent, unless sandboxed without allow-forms) *)
               Option.iter (fun b -> submit ~submitter:b b) (Option.bind (Layout.element_at () cp ~x ~y) submit_button);
               true in
           frame_allowed := allowed;
           let anchor x y = Option.bind (Layout.element_at () cp ~x ~y) anchor_of in
           (match anchor x y, anchor (ui.Gui.mx - cox) (ui.Gui.my - coy) with
            | Some a, Some a2 when allowed && a == a2 ->
              let url = Url.resolve c.base (Option.value (Dom.attr a "href") ~default:"") in
              let target = match Dom.attr a "target" with Some t -> String.trim t | None -> "" in
              (match Url.scheme_of url, c.session with
               | Some "javascript", Some s -> run_javascript_url s url
               | Some ("mailto" | "javascript" | "tel"), _ -> ()
               | _ -> navigate_to ~frame:f target (`Get url))
            | _ -> ())
         | None -> ());
      (* selecting text: a drag on the page from where it was pressed (more
         than 4 px: not a click); a click elsewhere drops the selection *)
      let px0, py0 = ui.Gui.press in
      let in_page x y = x >= box_x && x < box_x + box_w - 14 && y >= box_y && y < box_y + box_h - 10 in
      let dragged = abs (ui.Gui.mx - px0) + abs (ui.Gui.my - py0) > 4 in
      if ui.Gui.buttons land 1 <> 0 && in_page px0 py0 && dragged && st.popup = None && frame_at px0 py0 = None && !bar_grab = None
         && control_at px0 py0 = None && not !press_prevented && not !dnd_active && not drag_released then
        st.sel <- Some ((px0 - page_x, py0 - !top_ref), (ui.Gui.mx - page_x, ui.Gui.my - !top_ref));
      if ui.Gui.clicked && not dragged && in_page px0 py0 then st.sel <- None;
      let page_clicked = ui.Gui.clicked && not drag_released && not frame_clicked && not (dragged && st.sel <> None) in
      let click_target mx my =
        if my < box_y || my >= box_y + box_h then None
        else Layout.element_at () page ~x:(mx - page_x) ~y:(my - !top_ref) in
      (* the click's activation target (the DOM Standard's: its nearest
         inclusive ancestor with an activation behavior) when that is a
         submit button: its form submitted once the click is not canceled,
         drawn or not (an invisible input over a styled label, Amazon's
         Continue) *)
      let activation_submit = ref None in
      let allowed =
        if page_clicked && locked && st.popup = None && st.shown.session <> None then
          let px, py = ui.Gui.press in
          let target = click_target px py in
          (* (the focus moved at the press: the pointer's events) the
             click, and a second's dblclick *)
          match target with
          | Some n ->
            let ok = event ~at:(unzoom z (px - box_x), unzoom z (py - box_y)) n "click" in
            if debug && not ok then trace "click at %d,%d: canceled by the page's scripts" px py;
            if ui.Gui.clicks = 2 then ignore (event ~at:(unzoom z (px - box_x), unzoom z (py - box_y)) n "dblclick");
            (if ok then
               let rec activation (n : Dom.node) =
                 match Forms.kind n with
                 | Forms.Button { submit = true; _ } -> if Forms.disabled n then None else Some n
                 | Forms.Not_control when not (Dom.is_html n "label" || Dom.is_html n "summary"
                                               || ((Dom.is_html n "a" || Dom.is_html n "area") && Dom.attr n "href" <> None)) ->
                   (match n.parent with Some p -> activation p | None -> None)
                 | _ -> None in
               match activation n with
               | Some b when Forms.form_of b <> None -> activation_submit := Some b
               | _ -> ());
            ok
          | None -> true
        else true in
      (* a press in a text control, the button held: the caret there, the
         text from there to the pointer selected as it moves *)
      (if ui.Gui.buttons land 1 <> 0 && locked && st.popup = None && not !press_prevented && not !dnd_active then
         let px, py = ui.Gui.press in
         match control_at px py with
         | Some ((n, _, _, _, _, _) as geo) when is_text n && Hashtbl.mem text_painted n.id ->
           st.focus <- Some n;
           Forms.select_range n ~anchor:(text_pos n geo px py) ~caret:(text_pos n geo ui.Gui.mx ui.Gui.my)
         | _ -> ());
      (* (a control in a frame's page: as the page's, its events to the
         frame's scripts; a submit button's activation, the frame's above) *)
      let control_clicked =
        (page_clicked || frame_clicked) && locked && (st.popup <> None
                           || (let px, py = ui.Gui.press in control_at px py <> None)) in
      (if control_clicked && (if frame_clicked then !frame_allowed else allowed) then begin
         let px, py = ui.Gui.press in
         (* (the page the control is in: its scripts, its document) *)
         let owner n = page_of_node st.shown n in
         match st.popup with
         | Some (sel, _, _, _, _) ->
           (match popup_at px py with
            | Some o when not (Forms.disabled o) ->
              let was = Forms.selected sel in
              Forms.select sel o;
              if (match was with Some w -> w != o | None -> true) then (ignore (event sel "input"); ignore (event sel "change"))
            | _ -> ());
           st.popup <- None
         | None ->
           match control_at px py, control_at ui.Gui.mx ui.Gui.my with
           (* an audio's controls: the part clicked, the element's own
              steps (its play(), pause(), muted, currentTime) *)
           | Some (node, x, _, w, h, font), Some (n2, _, _, _, _, _) when node == n2 && Dom.is_html node "audio" ->
             let rx = px - (page_x + x) in
             let bar_x, bar_w = media_parts ~w ~h font in
             let action, frac =
               if rx < h then ("toggle", 0.)
               else if rx >= w - h then ("mute", 0.)
               else if bar_w > 0 && rx >= bar_x - 4 && rx < bar_x + bar_w + 4 then
                 ("seek", Float.min 1. (Float.max 0. (float (rx - bar_x) /. float bar_w)))
               else ("", 0.) in
             (match (owner node).session with
              | Some s when action <> "" -> Scripts.media_control s node action frac
              | _ -> ());
             st.focus <- None
           (* a video's: its bar's parts (and full screen), else the
              picture: play or pause *)
           | Some (node, x, y, w, h, font), Some (n2, _, _, _, _, _) when node == n2 && Dom.is_html node "video" ->
             let rx = px - (page_x + x) and ry = py - !top_ref - y in
             let bh = video_bar_h ~h in
             let action, frac =
               if ry < h - bh then ("toggle", 0.)
               else begin
                 let bar_x, bar_w = media_parts ~extra:1 ~w ~h:bh font in
                 if rx < bh then ("toggle", 0.)
                 else if rx >= w - bh then ("fullscreen", 0.)
                 else if rx >= w - 2 * bh then ("mute", 0.)
                 else if bar_w > 0 && rx >= bar_x - 4 && rx < bar_x + bar_w + 4 then
                   ("seek", Float.min 1. (Float.max 0. (float (rx - bar_x) /. float bar_w)))
                 else ("", 0.)
               end in
             (match (owner node).session with
              | Some s when action <> "" -> Scripts.media_control s node action frac
              | _ -> ());
             st.focus <- None
           (* a text control: the caret where pressed, the text to where
              released selected (released out of it: to its nearest);
              a double click, a word (as browsers: the HTML Standard leaves
              it to the platform) *)
           | Some ((node, _, _, _, _, _) as geo), _ when is_text node ->
             let a0 = text_pos node geo px py and c0 = text_pos node geo ui.Gui.mx ui.Gui.my in
             st.focus <- Some node;
             (* (a page without scripts: the document's focus here too, where
                Tab goes on from) *)
             (let l = owner node in if l.session = None then Hashtbl.replace Nodes.focused l.doc.Dom.id node);
             (if ui.Gui.clicks >= 2 && a0 = c0 then begin
                let v = Forms.text node in
                let word i = i >= 0 && i < String.length v && (let ch = v.[i] in ch = '_' || Char.code ch >= 0x80
                                                                 || (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) in
                let b = ref a0 and e = ref a0 in
                while word (!b - 1) do decr b done;
                while word !e do incr e done;
                Forms.select_range node ~anchor:(Forms.char_start v !b) ~caret:!e
              end else Forms.select_range node ~anchor:a0 ~caret:c0);
             user_selected node;
             ui.Gui.field <- -1
           | Some (node, x, y, w, h, font), Some (n2, _, _, _, _, _) when node == n2 && not (Forms.disabled node) ->
             (match Forms.kind node with
              (* (a page with scripts: ticked in the click's dispatch, its
                 activation behavior, before its listeners, the DOM Standard's
                 order; without, here) *)
              | Forms.Check | Forms.Radio ->
                if (owner node).session = None then (Forms.toggle node; ignore (event node "change"));
                st.focus <- None
              | Forms.Button { submit = true; _ } -> st.focus <- None; if not frame_clicked then submit ~submitter:node node
              (* a reset button, a page without scripts (with: the
                 prelude's activation): its form's controls reset *)
              (* a file input, a page without scripts (with: its activation,
                 the prelude's): its picker *)
              | Forms.Chooser when (owner node).session = None -> st.focus <- None; open_chooser node
              | Forms.Button { reset = true; _ } when (owner node).session = None ->
                st.focus <- None;
                Option.iter (fun f -> List.iter Forms.reset_control (Forms.controls f)) (Forms.form_of node)
              | Forms.Select ->
                (let l = owner node in if l.session = None then Hashtbl.replace Nodes.focused l.doc.Dom.id node);
                st.focus <- None; st.popup <- Some (node, x, y + h, w, font);
                popup_mark := option_index node (Forms.selected node); popup_pointer := (ui.Gui.mx, ui.Gui.my)
              | _ -> ())
           | _ -> ()
       end
       else if page_clicked && st.shown.session = None then st.focus <- None);
      (* (a submit button not drawn as a control, or not where the press
         was: its activation here; one drawn and clicked was submitted
         above) *)
      (match !activation_submit with
       | Some b ->
         let px, py = ui.Gui.press in
         let drawn = control_clicked && (match control_at px py with Some (c, _, _, _, _, _) -> c == b | None -> false) in
         if not drawn then begin
           if debug then trace "click: the activation of %s, its form submitted" (Dom.name b);
           st.focus <- None; submit ~submitter:b b
         end
       | None -> ());
      (if page_clicked && not control_clicked && allowed then
         let px, py = ui.Gui.press in
         let anchor x y = Option.bind (click_target x y) anchor_of in
         match anchor px py, anchor ui.Gui.mx ui.Gui.my with
         | Some a, Some a2 when a == a2 ->
           let h = Option.value (Dom.attr a "href") ~default:"" in
           let named = match Dom.attr a "target" with
             | Some t -> String.trim t
             | None -> (match Dom.find (fun n -> Dom.is_html n "base" && Dom.attr n "target" <> None) st.shown.doc with
                 | Some b -> String.trim (Option.value (Dom.attr b "target") ~default:"") | None -> "") in
           let target = Url.resolve st.shown.base h in
           let here, _ = Url.strip_fragment st.shown.response.url in
           (* (this page's own browsing context, its scripts there: the
              HTML Standard's navigate algorithm theirs, its navigate
              event first: the Navigation API's, an SPA's router) *)
           let own_context = (named = "" || String.lowercase_ascii named = "_self") && Dom.attr a "download" = None
                             && (match Url.scheme_of target with Some ("javascript" | "mailto" | "tel") -> false | _ -> true) in
           (match Url.strip_fragment target, st.shown.session with
            | _, Some s when own_context ->
              ignore (Scripts.eval s ~name:"follow" ~entry:"__followHyperlink" (Printf.sprintf "[%s, %S]" (Scripts.js_string target) (Dom_api.handle s.dom a)));
              Scripts.refresh_pending s
            | (t, Some f), _ when t = here ->
              st.address <- target;
              (match fragment_y ~z st.shown page f ~view_h:!view_h with
               | Some y -> Gui.scroll_to ui 2 y | None -> ())
            | _, _ ->
              (* a download attribute: the hyperlink downloaded (same
                 origin, data: and blob: URLs; another origin's followed) *)
              let origin u = match Url.scheme_of u with
                | Some ("http" | "https") -> (match Http.parse_url u with tls, h, port, _ -> Some (tls, h, port) | exception _ -> None)
                | _ -> None in
              let download = match Dom.attr a "download" with
                | Some name ->
                  (match Url.scheme_of target with
                   | Some "blob" ->
                     (match st.shown.session with
                      | Some s ->
                        ignore (Scripts.eval s ~name:"download"
                                  ~entry:"__downloadHyperlink" (Printf.sprintf "[%s, %s]" (Scripts.js_string target) (Scripts.js_string name)));
                        true
                      | None -> false)
                   | Some "data" -> download_link target name None; true
                   | _ when origin target <> None && origin target = origin st.shown.response.url ->
                     download_link target name None; true
                   | _ -> false)
                | None -> false in
              if not download then
              match Url.scheme_of target, st.shown.session with
              | Some "javascript", Some s -> run_javascript_url s target
              | Some ("mailto" | "javascript" | "tel"), _ -> ()
              | _ -> navigate_to named (`Get target))
         | Some a, a2 ->
           if debug then trace "link %s not followed: the release at %d,%d is over %s" (Option.value (Dom.attr a "href") ~default:"")
               ui.Gui.mx ui.Gui.my (match a2 with Some a2 -> Option.value (Dom.attr a2 "href") ~default:"" | None -> "no link")
         | _ -> ());
      (* (the pointer where it is now, after a replayed click) *)
      (match !replayed with
       | Some (p, x, y, n) -> ui.Gui.press <- p; ui.Gui.mx <- x; ui.Gui.my <- y; ui.Gui.clicks <- n
       | None -> ());
      let t_painted = now () in
      (* the scripts: the viewport as it is now (their observers, scroll
         events), and a scroll they asked for *)
      (* a script asked to go elsewhere (location.href = ..., assign,
         replace, reload): once its run is over, as browsers do *)
      if locked then
        List.iter (fun t ->
            match t.shown.session with
            | Some s ->
              (match s.Scripts.dom.downloads_asked with
               | [] -> ()
               | l -> s.dom.downloads_asked <- []; List.iter (fun (u, name, data) -> download_link u name data) l);
              (* (its URL changed in place: pushState, a fragment) *)
              (match s.Scripts.dom.url_now with
               | Some u -> s.dom.url_now <- None; t.address <- u
               | None -> ());
              (* (an entry pushed: the pages after it gone, as browsers do) *)
              if s.dom.history_pushed then (s.dom.history_pushed <- false; t.forward <- []);
              (match s.Scripts.dom.navigation with
               | Some (url, replace) ->
                 s.dom.navigation <- None;
                 let referrer = t.shown.response.url in
                 if replace then (t.arrival_scroll <- Some 0; t.focus <- None; t.popup <- None; start ~referrer ~tab:t url)
                 else go ~referrer ~tab:t url
               | None -> ());
              (* a script's focus(): the keys go to the text control it focused *)
              (match s.dom.focus_request with
               | Some req ->
                 s.dom.focus_request <- None;
                 (* (an iframe focused: the focus gone into its document,
                    the window's Tab or a click there; its keys as they are) *)
                 let into_frame = match req with Some n -> Dom.is_html n "iframe" | None -> false in
                 let req = if into_frame then None else Some req in
                 Option.iter (fun req ->
                 if t == st && req <> None then (key_session := Some s; focus_page := None);
                 if t == st then
                   (match req with
                    | Some n when (match Forms.kind n with Forms.Field _ | Forms.Area -> true | _ -> false) ->
                      (* (its selection as it was: the HTML Standard's focusing
                         steps leave it) *)
                      t.focus <- Some n
                    | Some _ | None -> t.focus <- None)) req
               | None -> ());
              (* a control's problem to tell (the HTML Standard's
                 interactive validation, reportValidity()) *)
              (* a file input's picker asked (its activation, showPicker()) *)
              (match s.dom.picker_request with
               | Some n -> s.dom.picker_request <- None; if t == st then open_chooser ~session:s n
               | None -> ());
              (match s.dom.invalid_report with
               | Some (n, m) ->
                 s.dom.invalid_report <- None;
                 if m <> "" then t.bubble <- Some (n, m, Unix.gettimeofday () +. 6.)
               | None -> ());
              (* (the shown page's frames': a text control focused there is
                 the window's, its problem told under it) *)
              if t == st then begin
                (match !frame_focus_asked with
                 | Some (fs, req) ->
                   frame_focus_asked := None;
                   let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
                   (match req, st.focus with
                    | Some n, _ when Dom.is_html n "iframe" -> ()
                    | Some n, _ when owner_page st.shown (root n) <> None ->
                      st.focus <- (match Forms.kind n with Forms.Field _ | Forms.Area -> Some n | _ -> None)
                    | None, Some f when (match (page_of_node st.shown f).session with Some x -> x == fs | None -> false) ->
                      st.focus <- None
                    | _ -> ())
                 | None -> ());
                (match !frame_invalid_asked with
                 | Some (n, m) -> frame_invalid_asked := None; st.bubble <- Some (n, m, Unix.gettimeofday () +. 6.)
                 | None -> ())
              end;
              (* form.submit() (no submit event), requestSubmit() (one, which
                 may cancel it): the form sent, as a click on its button *)
              (match s.dom.submit_request with
               | Some (form, submitter, req) ->
                 s.dom.submit_request <- None;
                 navigate_to ~tab:t (form_target ?submitter form t.shown.doc) (nav_of req)
               | None -> ());
              (* window.open: a tab (only after the user's click: the
                 popups' blocker) *)
              let opened = List.rev s.dom.opened in
              s.dom.opened <- [];
              List.iter (fun u -> ignore (open_tab u)) opened
            | None -> ()) !tabs;
      (match st.shown.session with
       | Some s when locked ->
         (* (a new size: the page's resize steps) *)
         let before = s.Scripts.view in
         s.Scripts.view <- (!page_width, !view_h);
         (* (zoomed: its devicePixelRatio, the screen's pixels in a CSS pixel) *)
         if Hashtbl.find_opt dpr_told s.Scripts.sid <> Some z then begin
           Hashtbl.replace dpr_told s.Scripts.sid z;
           if z <> 1. || before <> (0, 0) then
             Scripts.post s (fun () -> ignore (Scripts.eval s ~name:"zoom" (Printf.sprintf "globalThis.devicePixelRatio = %g" z)))
         end;
         if before <> (0, 0) && before <> s.Scripts.view then Scripts.resized s;
         (* (not while a script's own scroll waits to be drawn: it would be
            told the place before it, and a scroll event for it) *)
         if s.want_scroll = None then Scripts.scrolled_to s (unzoom z st.hscroll, unzoom z !offset) else !Scripts.window_wake ~now:true;
         (* the CSS animations' events met by the restyles since: each to
            its document's page (the page's own, or a frame's) *)
         List.iter (fun ((n : Dom.node), typ, name, t, pseudo) ->
             let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
             (* (one removed: its document's still, its cancel events) *)
             let d = match root n with
               | { kind = Dom.Document _; _ } as r -> r
               | r -> Option.value (Dom.node_document n) ~default:r in
             if d == st.shown.doc then Scripts.animation_event ?pseudo s n typ name t
             else match page_of_doc st.shown d with
               | Some { session = Some fs; _ } -> Scripts.animation_event ?pseudo fs n typ name t
               | _ -> ()) (Style.take_anim_events ())
       | _ -> ());
      (* what a point shows: the page (its own or a frame's) and the
         element there; its link's and picture's addresses, resolved *)
      let context_at x y =
        let l, el = match frame_at x y with
          | Some (_, _, _, _, _, c, cp, cox, coy) -> (c, Layout.element_at () cp ~x:(x - cox) ~y:(y - coy))
          | None -> (st.shown, click_target x y) in
        let link = Option.bind (Option.bind el anchor_of) (fun a -> Option.map (Url.resolve l.base) (Dom.attr a "href")) in
        let img = match el with
          | Some n when Dom.is_html n "img" -> Option.map (Url.resolve l.base) (Dom.attr n "src")
          | _ -> None in
        (link, img) in
      (match !middle_request with
       | Some (x, y) ->
         middle_request := None;
         (match context_at x y with
          | Some u, _ when (match Url.scheme_of u with Some ("javascript" | "mailto" | "tel") -> false | _ -> true) ->
            ignore (open_tab ~shown:false u)
          | _ -> ())
       | None -> ());
      (match !menu_request with
       | Some (x, y) ->
         menu_request := None; menu_sel := -1;
         let link, img = context_at x y in
         let text = match st.sel with Some sel -> selected_text page (ordered sel) | None -> "" in
         let e mlabel mon mdo = Some { mlabel; mon; mdo } in
         let here = st.shown.response.url in
         let navigable u = match Url.scheme_of u with Some ("javascript" | "mailto" | "tel") -> false | _ -> true in
         let entries =
           (match link with
            | Some u -> [ e "Open link in new tab" (navigable u) (fun () -> ignore (open_tab ~shown:false u));
                          e "Copy link address" true (fun () -> Clipboard.set u); None ]
            | None -> [])
           @ (match img with
               | Some u -> [ e "Open image in new tab" true (fun () -> ignore (open_tab ~shown:false u));
                             e "Copy image address" true (fun () -> Clipboard.set u);
                             e "Save image" true (fun () -> download_link u "" None); None ]
               | None -> [])
           @ (if text <> "" then [ e "Copy" true (fun () -> Clipboard.set text); None ] else [])
           @ (let at, len = match st.shown.session with Some s -> s.Scripts.dom.history_at | None -> (0, 1) in
              [ e "Back" (st.back <> [] || at > 0) (fun () -> pending_nav := Some `Back);
               e "Forward" (st.forward <> [] || at < len - 1) (fun () -> pending_nav := Some `Forward)])
           @ [ e "Reload" true (fun () -> pending_nav := Some `Reload);
               e "New private window" true (fun () -> open_private "");
               None;
               e (if Places.bookmarked here then "Remove bookmark" else "Bookmark this page") (Places.kept here) (fun () ->
                   if Places.bookmarked here then Places.unbookmark here else Places.bookmark ~now:(now ()) here st.shown.title;
                   bookmarks_save ());
               e "Find in page" (not full) (fun () ->
                   if st.find = None then (st.find <- Some ""; st.find_cur <- 0);
                   ui.Gui.field <- find_field) ] in
         let w, h = menu_size entries in
         let x = max 0 (min x (width - w)) and y = if y + h > height then max 0 (y - h) else y in
         menu := Some (x, y, entries)
       | None -> ());
      (* a control's problem, its form not sent (the HTML Standard's
         interactive validation): its message in a bubble under it, until
         a key, a press, or 6 s *)
      (match st.bubble with
       | Some (n, msg, until) when not full ->
         if Unix.gettimeofday () > until then st.bubble <- None
         else begin
           (* (a frame's control: where its frame shows it) *)
           match screen_box n with
           | Some (x, y, _, h, _) ->
             let bx = max box_x x and by = y + h + 6 in
             let bw = String.length msg * Gfx.char_w + 40 and bh = Gfx.char_h + 14 in
             let bx = min bx (box_x + box_w - 14 - bw) in
             Gfx.fill g (bx + 2) (by + 2) bw bh 0x8090A0;
             Gfx.fill g bx by bw bh 0xFFFFFF;
             Gfx.rect g bx by bw bh 0x8FA3B8;
             for i = 0 to 5 do Gfx.fill g (bx + 14 - i) (by - 6 + i) (2 * i + 1) 1 (if i = 5 then 0xFFFFFF else 0x8FA3B8) done;
             for i = 1 to 4 do Gfx.fill g (bx + 14 - i + 1) (by - 6 + i) (2 * i - 1) 1 0xFFFFFF done;
             Gfx.fill g (bx + 8) (by + 7) 16 16 0xE8710A;
             ignore (Gfx.text ~bold:true g (bx + 12) (by + 7) "!" 0xFFFFFF);
             ignore (Gfx.text g (bx + 30) (by + 7) msg 0x1B2B3A)
           | None -> st.bubble <- None
         end
       | _ -> ());
      (match !menu with
       | Some (x0, y0, entries) ->
         let w, h = menu_size entries in
         Gfx.fill g (x0 + 3) (y0 + 3) w h 0x8090A0;
         Gfx.fill g x0 y0 w h 0xFFFFFF;
         Gfx.rect g x0 y0 w h 0x8FA3B8;
         ignore (List.fold_left (fun (yy, i) en -> match en with
             | Some en ->
               if i = !menu_sel && en.mon then Gfx.fill g (x0 + 1) yy (w - 2) menu_row 0xD6E6F7;
               ignore (Gfx.text g (x0 + 16) (yy + (menu_row - Gfx.char_h) / 2) en.mlabel (if en.mon then 0x1B2B3A else 0xA0AAB4));
               (yy + menu_row, i + 1)
             | None -> Gfx.fill g (x0 + 8) (yy + menu_gap / 2) (w - 16) 1 0xE3E8EE; (yy + menu_gap, i)) (y0 + 4, 0) entries)
       | None -> ());
      (* the keyboard's focus: its ring (Chrome's blue, two pixels round
         its box), within the page's view *)
      (match !key_focus with
       | Some el when Nodes.is_focused el && not full ->
         (* (within the view it is seen in: the page's, its frame's) *)
         (match screen_box el with
          | Some (x, y, w, h, (x0, y0, x1, y1)) ->
            let x = x - 3 and y = y - 3 and w = w + 6 and h = h + 6 in
            let band bx by bw bh =
              let ax = max x0 bx and ay = max y0 by and bx' = min x1 (bx + bw) and by' = min y1 (by + bh) in
              if bx' > ax && by' > ay then Gfx.fill g ax ay (bx' - ax) (by' - ay) 0x1A73E8 in
            band x y w 2; band x (y + h - 2) w 2; band x y 2 h; band (x + w - 2) y 2 h
          | None -> ())
       | _ -> ());
      (* the address bar's suggestions, over the page: each its title and
         address, a star for a bookmark; the one picked lit *)
      (* (the toolbar's: at its scale) *)
      (match !suggest_rect with
       | Some _ ->
         in_chrome ui @@ fun () ->
         let module Gfx = Scaled_gfx in
         let x0, y0, w = !suggest_at in
         let font = Fonts.get ~family:Fonts.Sans ~bold:false ~italic:false ~size:(cs 15) in
         List.iteri (fun i (u, t, star) ->
             let y = y0 + i * 24 in
             Gfx.fill g x0 y w 24 (if i = !suggest_sel then 0xD6E6F7 else 0xFFFFFF);
             Gfx.fill g x0 (y + 23) w 1 0xE3E8EE;
             let cols = (w - 16) / Gfx.char_w in
             let title = if t = "" then u else t in
             let tw = Gfx.cells title in
             let shown = Gfx.text ~max:(cols - 2) g (x0 + 22) (y + 4) title 0x1B2B3A in
             ignore shown;
             if tw + 4 < cols - 2 then
               ignore (Gfx.text ~max:(cols - 2 - tw - 3) g (x0 + 22 + (tw + 3) * Gfx.char_w) (y + 4) u 0x5B7083);
             if star then draw_string g (cs (x0 + 4)) (cs (y + 18)) "\xe2\x98\x85" 0xE0A800 font) !suggest_list;
         Gfx.rect g (x0 - 1) (y0 - 1) (w + 2) (List.length !suggest_list * 24 + 2) 0x8FA3B8
       | None -> ());
      (* the status line (none in full screen, nor under the find bar) *)
      if not full && st.find = None then begin
        Gfx.fill g 0 (height - 22) width 22 0xE8EDF2;
        let status = match st.loading, st.hover with
          | Some (u, _), _ -> "loading " ^ u ^ "..."
          | None, Some h -> h
          | None, None ->
            (if st.shown.title <> "" then st.shown.title ^ "  \xc2\xb7  " else "") ^ st.shown.response.status
            ^ (if not locked then "  \xc2\xb7  scripts running..." else "") in
        (* a download: under way (its progress), or done in the last 10 s *)
        let dl = Mutex.protect Loader.downloads_lock (fun () ->
            List.find_opt (fun d -> not d.Loader.d_done || now () -. d.d_ended < 10.) !Loader.downloads
            |> Option.map (fun (d : Loader.download) -> (d, d.d_got, d.d_done, d.d_error))) in
        let mb b = Printf.sprintf "%.1f MB" (float b /. 1048576.) in
        let dl_text = match dl with
          | Some (d, got, false, _) ->
            "Downloading " ^ d.Loader.d_name ^ ": " ^ mb got ^ (match d.d_total with Some t -> " of " ^ mb t | None -> "")
          | Some (d, got, true, None) -> "Saved " ^ d.Loader.d_path ^ " (" ^ mb got ^ ")"
          | Some (d, _, true, Some e) -> "Download of " ^ d.Loader.d_name ^ " failed: " ^ e
          | None -> "" in
        (* the download on the right, the rest on the left *)
        let cols = (width - 16) / Gfx.char_w in
        let dl_cols = min (cols / 2) (Gfx.cells dl_text) in
        ignore (Gfx.text ~max:(if dl_text = "" then cols else cols - dl_cols - 2) g 8 (height - 19) status Gui.muted);
        if dl_text <> "" then
          ignore (Gfx.text ~max:dl_cols g (width - 8 - dl_cols * Gfx.char_w) (height - 19) dl_text 0x1F6F3F);
        (match dl with
         | Some (d, got, false, _) when not busy ->
           (match d.Loader.d_total with
            | Some t when t > 0 ->
              Gfx.fill g 0 (height - 22) width 3 0xC9D3DD;
              Gfx.fill g 0 (height - 22) (width * min got t / t) 3 0x3A9D5B
            | _ -> ())
         | _ -> ());
        (* the progress bar: the requests answered over those asked for (it
           goes back when the page asks for more) *)
        if busy then begin
          let got, asked = Loader.counts (if st.loading <> None then st.fetching else st.shown.progress) in
          let w = if asked = 0 then 0 else width * min got asked / asked in
          Gfx.fill g 0 (height - 22) width 3 0xC9D3DD;
          Gfx.fill g 0 (height - 22) w 3 0x3A7DB8
        end
      end;
      (* the microphone's ask: the status line's place, orange, Allow and
         Block (the origin's choice kept for the session); the sign while
         a page's microphone is live *)
      (match !mic_bar with
       | Some (s, id, origin) when not full ->
         if s.Scripts.closed || (match st.shown.session with Some x -> x != s | None -> true) then ()
         else begin
           let y0 = height - 24 in
           Gfx.fill g 0 y0 width 24 0xFFE0B2;
           let what = ask_what s id in
           let text = Printf.sprintf "%s wants to use your %s" origin
               (match what with "video" -> "camera" | "both" -> "camera and microphone" | _ -> "microphone") in
           let cols = (width - 200) / Gfx.char_w in
           ignore (Gfx.text ~max:cols g 8 (y0 + 4) text 0x5D3A00);
           let allow = Gui.button ~h:20 ui (width - 176) (y0 + 2) 80 "Allow" in
           let block = Gui.button ~h:20 ui (width - 90) (y0 + 2) 80 "Block" in
           if (allow || block) && locked then begin
             mic_bar := None;
             if what <> "video" then Hashtbl.replace mic_choice origin allow;
             if what <> "audio" then Hashtbl.replace cam_choice origin allow;
             s.dom.ask_what <- List.remove_assoc id s.dom.ask_what;
             ignore (Scripts.eval s ~name:"microphone" ~entry:"__micAnswer" (Printf.sprintf "[%d, %S]" id (if allow then "granted" else "denied")))
           end
         end
       | _ ->
         (match st.shown.session with
          | Some s when (s.Scripts.dom.mic_live || s.dom.cam_live) && not full && st.find = None ->
            let y0 = height - 22 in
            let text = match s.dom.mic_live, s.dom.cam_live with
              | true, true -> "Camera and microphone in use" | false, _ -> "Camera in use" | _ -> "Microphone in use" in
            let w = 22 + String.length text * Gfx.char_w + 8 in
            Gfx.fill g (width - w) y0 w 22 0xFDECEA;
            Gfx.fill g (width - w + 8) (y0 + 7) 8 8 0xE53935;
            ignore (Gfx.text g (width - w + 22) (y0 + 3) text 0x8E1B16)
          | _ -> ()));
      (* settled: nothing loading in any tab (nor in its frames), no
         download, no menu, no button held, the tree had this frame: what
         the window shows then changes only through an event (input, a
         page's change, a picture, a sheet or a font arrived waking it),
         and Gui spaces its idle ticks (ten frames a second of a page read,
         6 ms each on a Pi, 6-9% of a processor) *)
      (* the box as promised to Gui: left alone, nothing drawn over it *)
      (let over = over_start || over_page () || picker_input <> None in
       Gui.unchanged := (if !box_skipped && not over then Some (inner, !box_parts) else None);
       if !Gui.promise_check <> None then
         promise_note := Printf.sprintf "inner %d,%d %dx%d; parts %d; kept %d damaged %d painted %d; offset %d"
             (let (x, _, _, _) = inner in x) (let (_, y, _, _) = inner in y) (let (_, _, w, _) = inner in w) (let (_, _, _, h) = inner in h)
             (List.length !box_parts) !frames_kept !frames_damaged !frames_painted !offset;
       last_clean := not over;
       last_g := Some g);
      Gui.settled := locked && st.popup = None && !menu = None && ui.Gui.buttons = 0 && !held_wheel = None
                     && !input_queue = [] && st.find = None
                     && List.for_all (fun t -> t.loading = None && all_settled t.shown) !tabs
                     && not (Mutex.protect Loader.downloads_lock (fun () ->
                         List.exists (fun d -> not d.Loader.d_done || now () -. d.d_ended < 10.) !Loader.downloads));
      frames_time := !frames_time +. (now () -. t_frame);
      (* (a frame that painted: what showing a change costs; a layout made
         behind, its cost in this one alone, the frame that showed it. It
         was in every frame after, till the window laid the page out
         itself: a page's first layout, 1.4 s on a Pi, kept a script's
         scrolling and animations at one frame a second for good) *)
      let painted = !frames_painted + !frames_damaged in
      if painted <> !painted_before then (shown_at (!layout_cost +. now () -. t_frame); layout_cost := 0.);
      painted_before := painted;
      mark "end";
      if debug && now () -. t_frame > 0.15 then begin
        let l = List.rev !frame_marks in
        let rec steps = function
          | (_, t0) :: ((n, t1) :: _ as rest) -> Printf.sprintf "%s %.0f" n ((t1 -. t0) *. 1000.) :: steps rest
          | _ -> [] in
        trace "slow frame %.0f ms: %s" ((now () -. t_frame) *. 1000.) (String.concat ", " (steps l))
      end;
      if stats && now () -. !frames_told >= 10. then begin
        (* (and the memory: Ariadne's heap, the system's free pages; an
           hour's radio shows them flat) *)
        (* (and the scripts' calls to the tree meanwhile, the costliest) *)
        (match Dom_api.take_op_totals () with
         | [] -> ()
         | ops ->
           let calls = List.fold_left (fun a (_, (n, _)) -> a + n) 0 ops and t = List.fold_left (fun a (_, (_, d)) -> a +. d) 0. ops in
           strace "tree calls: %d, %.0f ms: %s" calls (t *. 1000.)
             (String.concat ", " (List.filteri (fun i _ -> i < 12) ops |> List.map (fun (op, (n, d)) ->
                  Printf.sprintf "%s %d (%.0f ms)" op n (d *. 1000.)))));
        (match Layout.take_window_profile () with
         | "" -> ()
         | p -> strace "layout parts: %s" p);
        if Hashtbl.length paint_kinds > 0 then begin
          let l = Hashtbl.fold (fun k (c, t) acc -> (k, !c, !t) :: acc) paint_kinds [] in
          Hashtbl.reset paint_kinds;
          strace "painting by kind: %s" (String.concat ", " (List.map (fun (k, c, t) -> Printf.sprintf "%s %d (%.0f ms)" k c (t *. 1000.))
                                                                (List.sort (fun (_, _, a) (_, _, b) -> compare b a) l)))
        end;
        (match Dom_api.take_sel_totals () with
         | [] -> ()
         | l ->
           let show l = String.concat " | " (List.filteri (fun i _ -> i < 6) l |> List.map (fun (k, (n, d)) ->
               Printf.sprintf "%s: %d (%.0f ms)" k n (d *. 1000.))) in
           strace "selector calls: %d selectors; the costliest: %s; the most asked: %s" (List.length l) (show l)
             (show (List.sort (fun (_, (a, _)) (_, (b, _)) -> compare b a) l)));
        strace "window: %d frames painted, %d painted where they changed, %d copied, %.0f ms in frames over %.0f s; painting %.0f ms; heap %d MB, free %d MB"
          !frames_painted !frames_damaged !frames_kept (!frames_time *. 1000.) (now () -. !frames_told) (!paint_time *. 1000.)
          ((Gc.quick_stat ()).Gc.heap_words * (Sys.word_size / 8) / 1_048_576)
          (try (Mynos.stats ()).Mynos.free_pages * 4 / 1024 with _ -> -1);
        (* (and the collector's work meanwhile: what the program made, what
           reached the old space, its collections; mynos-ra82) *)
        (let g = Gc.quick_stat () and b = !stats_gc in
         let mb w = int_of_float (w *. float (Sys.word_size / 8) /. 1_048_576.) in
         strace "collector: %d minor and %d major collections, %d compactions; %d MB made, %d MB kept old, %d MB made old"
           (g.Gc.minor_collections - b.Gc.minor_collections) (g.Gc.major_collections - b.Gc.major_collections)
           (g.Gc.compactions - b.Gc.compactions) (mb (g.Gc.minor_words -. b.Gc.minor_words))
           (mb (g.Gc.promoted_words -. b.Gc.promoted_words))
           (mb (g.Gc.major_words -. b.Gc.major_words -. (g.Gc.promoted_words -. b.Gc.promoted_words)));
         stats_gc := g);
        (let cur = !Dom_api.thread_times () in
         let before tid = match List.find_opt (fun (t', _, _) -> t' = tid) !stats_threads with Some (_, _, c) -> c | None -> 0 in
         let d = List.filter_map (fun (tid, name, c) -> let d = c - before tid in if d > 0 then Some (d, name, tid) else None) cur in
         let d = List.sort (fun (a, _, _) (b, _, _) -> compare b a) d in
         stats_threads := cur;
         strace "threads: %s" (String.concat ", " (List.map (fun (d, n, tid) -> Printf.sprintf "%s(%d) %d ms" (if n = "" then "?" else n) tid d)
                                                    (List.filteri (fun i _ -> i < 8) d))));
        paint_time := 0.;
        frames_painted := 0; frames_damaged := 0; frames_kept := 0; frames_time := 0.; frames_told := now (); painted_before := 0
      end;
      (* the file picker, over all (open since the frame began); its answer
         to the page *)
      (match picker_input, !chooser with
       | Some (k, c, w, b, r, h), Some (node, session) ->
         ui.Gui.keys <- k; ui.Gui.clicked <- c; ui.Gui.wheel <- w; ui.Gui.buttons <- b; ui.Gui.released <- r; ui.Gui.held <- h;
         (match Gui.file_picker ui chooser_id with
          | Some answer -> chooser := None; chooser_answer := Some (node, session, answer)
          | None -> ())
       | _ -> ());
      if now () -. t_frame > 0.05 then
        trace "frame %.0f ms: before the page %.0f, the page %.0f (%d items drawn of %d)"
          ((now () -. t_frame) *. 1000.) ((t_paint -. t_frame) *. 1000.) ((t_painted -. t_paint) *. 1000.)
          !drawn (Array.length page.items);
      st))

(* the window's end by an exception: told in the system's log (where a
   window's program has no terminal to read), with where it was raised *)
let windowed f =
  Printexc.record_backtrace true;
  try f () with e ->
    let bt = Printexc.get_backtrace () in
    Mynos.log (Printf.sprintf "ariadne: ended by %s\n%s" (Printexc.to_string e) bt);
    prerr_endline ("ariadne: " ^ Printexc.to_string e);
    exit 2

let () =
  Loader.name_thread "ariadne";
  match List.tl (Array.to_list Sys.argv) with
  | [ "--dump"; url ] -> dump url
  | [ "--version" ] -> print_endline ("Ariadne " ^ Loader.version)
  | [ "--layout"; url ] -> layout_dump url 800
  | [ "--layout"; url; w ] -> layout_dump url (Option.value (int_of_string_opt w) ~default:800)
  | [ "--time"; url ] -> time url
  | [ "--check-images" ] -> Check_images.run ()
  | [ "--check-js" ] -> Check_js.run ()
  | [ "--check-media" ] -> check_media ()
  | [ url ] when url <> "" && url.[0] <> '-' -> windowed (fun () -> window (Url.of_typed url))
  | [] -> windowed (fun () -> window "about:start")
  (* a private window (mynos-v4g7): set before anything is loaded *)
  | [ "--private" ] -> Loader.private_mode := true; windowed (fun () -> window "about:start")
  | [ "--private"; url ] when url <> "" && url.[0] <> '-' ->
    Loader.private_mode := true; windowed (fun () -> window (Url.of_typed url))
  | _ -> usage ()
