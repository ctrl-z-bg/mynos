(* A page's scripts (M6): run in jsd, the DOM reached through Ariadne's
   own service, dom/1, which answers jsd's __dom calls with Dom_api's
   operations on the page's tree. Scripts run once the page is parsed and
   its style sheets fetched, before the cascade: in document order, the
   inline ones and those fetched (src); then DOMContentLoaded, load, and
   the timers due within the first second. Nothing else touches the tree
   meanwhile (the page is not shown yet), so no lock is needed on it.
   ARIADNE_NOJS (set to anything) turns scripts off. *)

type _ request = Call : string * string list -> string list request

let call_args = Wire.(pair (field "op" string) (field "args" (list string)))

module Protocol = struct
  let id = "dom/1"
  let summary = "A page's DOM for its scripts (Ariadne's, for jsd's __dom): an operation and its arguments."
  let requests = Ipc.[
      request 0 "call" "A DOM operation (Dom_api: document, query, getAttr, insert...) and its arguments: \
                        its answer (nodes as handle, type, name triples)."
        call_args Wire.(list string) ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) =
    match r with Call (op, args) -> Wire.write w Wire.int 0; Wire.write w call_args (op, args)
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let op, args = Wire.read r call_args in Request (Call (op, args))
    | n -> raise (Wire.Error (Printf.sprintf "dom: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function Call _ -> Wire.(list string)
end

module S = Ipc.Make (Protocol)

let enabled = Sys.getenv_opt "ARIADNE_NOJS" = None

(* ARIADNE_SLOW_CALLS (Dom_api): the threads' processor time, in the
   kernel's log *)
let () =
  Style.prof_clock := Unix.gettimeofday;
  Layout.phase_clock := Unix.gettimeofday;
  Style.profiling := Dom_api.slow_calls_ms >= 0.;
  Dom_api.thread_times := (fun () ->
      try List.map (fun (x : Thread_info.t) -> (x.tid, x.name, x.cpu_ms)) (Thread_info.of_process (Mynos.getpid ()))
      with Mynos.Error _ -> []);
  Dom_api.slow_call_log := (fun m -> Mynos.log ("ariadne: " ^ m ^ "\n"))

let () = Dom_api.resource_timing := fun url ->
    match Loader.timing url with
    | Some t ->
      let n = Loader.now () in
      [ Printf.sprintf "%.3f" ((n -. t.t_start) *. 1000.); Printf.sprintf "%.3f" ((n -. t.t_end) *. 1000.);
        string_of_int t.t_status; string_of_int t.t_encoded; string_of_int t.t_decoded; t.t_ctype; t.t_coding ]
    | None -> []

(* the pages with scripts, by session (a page loading and the one shown
   both have one: the first argument of every call says whose); the
   service, started once *)
let sessions : (int, Dom_api.t) Hashtbl.t = Hashtbl.create 8
let lock = Mutex.create ()
(* each session's page progress (by its sid, under [lock]): its realms'
   and workers' requests counted with it *)
let progresses : (int, Loader.progress) Hashtbl.t = Hashtbl.create 8
let next_sid = ref 0

(* ---- the locks (mynos-3a9g.89.3.4) ----
   [dom_lock]: Ariadne's trees, and the tables every page shares (Nodes,
   Style, Dom_api's): whoever reads or changes them holds it; not while a
   script runs in jsd (eval lets it go, and takes it back): each of the
   script's calls to the DOM takes it. A tab's lock: its pages', frames'
   and workers' state for their scripts, held for a whole run (a page's
   thread, the window's frame): no one sees a page in the middle of one of
   its scripts. So two tabs' scripts run at the same time (jsd's threads),
   their calls to the DOM in turn. A tab's lock is always taken first *)
let dom_lock = Mutex.create ()
let dom_holder = Atomic.make (-1)
let me () = Thread.id (Thread.self ())
let holds_dom () = Atomic.get dom_holder = me ()
let lock_dom () = Mutex.lock dom_lock; Atomic.set dom_holder (me ())
let unlock_dom () = Atomic.set dom_holder (-1); Mutex.unlock dom_lock
let try_lock_dom () = Mutex.try_lock dom_lock && (Atomic.set dom_holder (me ()); true)
(* (held already by this thread: as it is) *)
let with_dom f = if holds_dom () then f () else (lock_dom (); Fun.protect ~finally:unlock_dom f)
(* each tab's lock (by its number; 0: pages of no tab), and who holds it *)
let tab_locks : (int, Mutex.t * int Atomic.t) Hashtbl.t = Hashtbl.create 8
let tab_lock tab = Mutex.protect lock (fun () ->
    match Hashtbl.find_opt tab_locks tab with
    | Some l -> l
    | None -> let l = (Mutex.create (), Atomic.make (-1)) in Hashtbl.replace tab_locks tab l; l)
let holds_tab tab = Atomic.get (snd (tab_lock tab)) = me ()
let lock_tab tab = let m, h = tab_lock tab in Mutex.lock m; Atomic.set h (me ())
let unlock_tab tab = let m, h = tab_lock tab in Atomic.set h (-1); Mutex.unlock m
(* a tab's page, then the trees: for a page's run, its window's frame. (A
   thread with the trees and not the tab lets them go first: the order) *)
let with_page tab f =
  if holds_tab tab then with_dom f
  else begin
    let had = holds_dom () in
    if had then unlock_dom ();
    lock_tab tab; lock_dom ();
    Fun.protect f ~finally:(fun () -> if not had then unlock_dom (); unlock_tab tab)
  end
(* both, if both are free now (the window's frame): true, to let go with
   unlock_page *)
let try_page tab =
  let m, h = tab_lock tab in
  if Mutex.try_lock m then begin
    Atomic.set h (me ());
    if try_lock_dom () then true else (unlock_tab tab; false)
  end else false
let unlock_page tab = unlock_dom (); unlock_tab tab

let service = lazy (
  let name = Printf.sprintf "ariadne-dom.%d" (Mynos.getpid ()) in
  let handler = { S.handle = fun (type a) _caller (r : a request) : a ->
      match r with
      | Call ("xRcBad", _ :: what :: _) ->
        (* (ARIADNE_X_RCHECK: a kept read's answer differed from the tree's) *)
        Mynos.log (Printf.sprintf "ariadne: a kept read differed: %s\n" what); []
      | Call (op, sid :: args) ->
        (match Mutex.protect lock (fun () -> Hashtbl.find_opt sessions (int_of_string sid)) with
         (* (the trees: each call takes them, the script that makes it
            does not hold them while it runs) *)
         (* (what it changes is the script's own: Dom.script_call) *)
         | Some t -> with_dom (fun () ->
             Atomic.set Dom.script_call true;
             Fun.protect ~finally:(fun () -> Atomic.set Dom.script_call false) (fun () -> Dom_api.call t op args))
         | None -> failwith "no such page"
         | exception Failure _ -> failwith "no such page")
      | Call (_, []) -> failwith "no page" } in
  (* jsd's calls come as a session (one channel, kept: mynos-85zk.4), its
     thread in a domain of their own: in the main domain, a call that came
     waited for OCaml's runtime lock while the window's, the fetches' and
     the parser's threads had it (YouTube's watch page on a Pi's processor:
     121 000 calls, 3.9 s; a call is 5 us of work there; mynos-skr1). The
     trees are dom_lock's, as before *)
  ignore (Domain.spawn (fun () -> Loader.name_thread "dom/1 listen";
      S.serve_sessions ~spawn:(Loader.spawn "dom/1 session") name handler));
  (* registered by the thread: a moment to be there *)
  Thread.delay 0.05;
  name)

(* ---- a script's requests (fetch, XMLHttpRequest) ---- *)

(* scheme, host and port: an origin ("null" for those without) *)
let origin u =
  match Url.scheme_of u with
  | Some ("http" | "https") ->
    (match Http.parse_url u with
     | tls, host, port, _ ->
       (if tls then "https" else "http") ^ "://" ^ String.lowercase_ascii host
       ^ (if (tls && port = 443) || ((not tls) && port = 80) then "" else ":" ^ string_of_int port)
     | exception Http.Error _ -> "null")
  | Some s -> s ^ ":"
  | None -> "null"

(* a page's request, as __dom("fetch", method, url, headers, has body,
   body): [status; reason; url; body; name; value...]. Another origin's:
   no cookies, its answer readable if it allows it (Access-Control-Allow-
   Origin), and only GET, HEAD, POST (there is no preflight) *)
(* scripts' srcs fetched ahead (from when a script put them in the page),
   by URL: taken by the script's own request *)
type ahead = { pre : (string, Loader.answer Loader.ahead) Hashtbl.t; pre_lock : Mutex.t;
               progress : Loader.progress option }   (* the page's (the window's bar) *)
let count ah f = match ah with Some { progress = Some p; _ } -> Loader.counted p f | _ -> f ()

(* a script's src: a GET in the script's mode (any origin, with cookies) *)
let script_request ?referrer url =
  Loader.fetch ~credentials:true ~dest:Loader.Script ?referrer ~mode:"no-cors" ~meth:"GET" ~headers:[] url

let prefetch_for ah ~page url =
  let u = Url.resolve page url in
  Mutex.protect ah.pre_lock (fun () ->
      if not (Hashtbl.mem ah.pre u) then
        Hashtbl.replace ah.pre u (Loader.ahead (match ah.progress with
            | Some p -> Loader.counted_later p (fun () -> script_request ~referrer:page u)
            | None -> fun () -> script_request ~referrer:page u)))

(* a module's static import: fetched ahead, as its loader will ask for it
   (the same CORS request: GET, its Origin if another origin's, cookies
   for this origin only), so that a module graph's files come in parallel
   rather than one after the other, each as QuickJS links its importer
   (GitHub's: 34 files, 20 s one by one) *)
let prefetch_module_for ah ~page url =
  let u = Url.resolve page url in
  match Url.scheme_of u with
  | Some ("http" | "https") ->
    let mine = origin page and theirs = origin u in
    let same = mine = theirs in
    let go () = Loader.fetch ~credentials:same ~dest:Loader.Script ~referrer:page ~mode:"cors" ~meth:"GET"
        ~headers:(if same then [] else [ "Origin", mine ]) u in
    Mutex.protect ah.pre_lock (fun () ->
        let key = "cors " ^ u in
        if not (Hashtbl.mem ah.pre key) then
          Hashtbl.replace ah.pre key (Loader.ahead (match ah.progress with
              | Some p -> Loader.counted_later p go
              | None -> go)))
  | _ -> ()

let ready_for ah ~page url =
  let u = Url.resolve page url in
  match Mutex.protect ah.pre_lock (fun () -> Hashtbl.find_opt ah.pre u) with
  | Some a -> Loader.ready a
  | None -> true

(* ---- the Fetch Standard's CORS protocol: safelisted methods and
   request headers; the preflight (OPTIONS) and its cache; the CORS check;
   the headers a cross-origin answer shows ---- *)
let lower = String.lowercase_ascii
let safelisted_method m = List.mem m [ "GET"; "HEAD"; "POST" ]
let cors_unsafe_byte c = (Char.code c < 0x20 && c <> '\t') || c = '\x7f' || String.contains "\"():<>?@[\\]{}" c
let safelisted_header (n, v) =
  String.length v <= 128
  && (match lower n with
      | "accept" -> not (String.exists cors_unsafe_byte v)
      | "accept-language" | "content-language" ->
        String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || String.contains " *,-.;=" c) v
      | "content-type" ->
        not (String.exists cors_unsafe_byte v)
        && List.mem (String.trim (lower (List.hd (String.split_on_char ';' v))))
             [ "application/x-www-form-urlencoded"; "multipart/form-data"; "text/plain" ]
      | "range" ->
        (* a simple range: bytes=N- or bytes=N-M *)
        let v = String.trim v in
        String.length v > 6 && String.sub v 0 6 = "bytes="
        && (match String.split_on_char '-' (String.sub v 6 (String.length v - 6)) with
            | [ a; b ] -> a <> "" && String.for_all (fun c -> c >= '0' && c <= '9') a && String.for_all (fun c -> c >= '0' && c <= '9') b
                          && (b = "" || int_of_string_opt a <= int_of_string_opt b)
            | _ -> false)
      | _ -> false)

(* a header's comma-separated values (a token list) *)
let header_list a name =
  List.concat_map (fun (k, v) -> if lower k = name then List.map String.trim (String.split_on_char ',' v) else []) a
  |> List.filter (fun x -> x <> "")

(* the CORS check: the answer lets [origin] read it (credentials: only a
   named origin, and Access-Control-Allow-Credentials: true) *)
let cors_check_headers ~origin ~with_creds headers =
  match List.assoc_opt "access-control-allow-origin" headers with
  | Some o ->
    let o = String.trim o in
    (o = "*" && not with_creds) || (o = origin && (not with_creds || List.assoc_opt "access-control-allow-credentials" headers = Some "true"))
  | None -> false
let cors_check ~origin ~with_creds (a : Loader.answer) = cors_check_headers ~origin ~with_creds a.a_headers

(* an EventSource's request (the HTML Standard's 9.2.2): cors mode, its
   credentials mode (include: withCredentials), Last-Event-ID when it
   reconnects; another origin's answer read only if the CORS check lets
   it (head: -1) *)
let event_stream_for ~(mine : string option) ~page ~log url creds last_id ~head ~write =
  (match Url.scheme_of url with
   | Some ("http" | "https" | "data") -> ()
   | Some s when Url.scheme_of page = Some s && (s = "about" || s = "file") -> ()
   | _ -> failwith ("not a URL a page may fetch: " ^ url));
  let mine = match mine with Some m -> m | None -> origin page and theirs = origin url in
  let same = mine = theirs || Url.scheme_of url = Some "data" in
  let with_creds = creds = "include" in
  let headers = (if same then [] else [ "Origin", mine ]) @ (if last_id = "" then [] else [ "Last-Event-ID", last_id ]) in
  log (Printf.sprintf "event stream %s%s" url (if last_id = "" then "" else " (Last-Event-ID " ^ last_id ^ ")"));
  try
    Loader.event_stream ~credentials:(same || with_creds) ~referrer:page ~headers url ~write
      ~head:(fun status hs ->
          if not same && not (cors_check_headers ~origin:mine ~with_creds hs) then begin
            log (Printf.sprintf "event stream %s: not allowed (Access-Control-Allow-Origin)" url);
            ignore (head (-1) ""); false
          end else head status (Option.value (List.assoc_opt "content-type" hs) ~default:""))
  with Loader.Stream_error m -> failwith m

(* the CORS-preflight cache: (origin, URL, credentials) -> its methods and
   header names, until when *)
let preflights : (string, float * string list * string list) Hashtbl.t = Hashtbl.create 16
let preflight_lock = Mutex.create ()

let safelisted_response = [ "cache-control"; "content-language"; "content-length"; "content-type"; "expires"; "last-modified"; "pragma" ]

let () = Dom_api.user_agent := (Loader.user_agent, Loader.machine)
let () = Dom_api.pdf_viewer := Loader.pdf_viewer

let rec fetch_for ?ah ?mine ~page ~log = function
  | [ meth; url; headers; has_body; body; mode ] -> fetch_for ?ah ?mine ~page ~log [ meth; url; headers; has_body; body; mode; "" ]
  (* raw: the body's bytes, each a code point 0-255 (the script decodes
     them: Fetch's UTF-8, XHR's charset, an ArrayBuffer's bytes) *)
  | [ meth; url; headers; has_body; body; mode; raw ] ->
    let meth = String.uppercase_ascii meth in
    let url = Url.resolve page url in
    let headers = List.filter_map (fun l ->
        match String.index_opt l ':' with
        | Some i -> Some (String.trim (String.sub l 0 i), String.trim (String.sub l (i + 1) (String.length l - i - 1)))
        | None -> None) (String.split_on_char '\n' headers) in
    (* the mode: cors, no-cors, same-origin, script; then the credentials
       mode (omit, same-origin, with_creds), then "preflight" (XHR's upload
       listeners: a preflight in any case) *)
    (* (and cache=MODE: the request's cache mode, the HTTP cache's;
       redirect=MODE, its redirect mode) *)
    let mode, creds, force_preflight, cache, redirect = match String.split_on_char '|' mode with
      | m :: c :: rest ->
        let option k = List.find_map (fun t -> if String.starts_with ~prefix:k t
                                       then Some (String.sub t (String.length k) (String.length t - String.length k)) else None) rest in
        (m, c, List.mem "preflight" rest, option "cache=", Option.value (option "redirect=") ~default:"follow")
      | [ m ] -> (m, "same-origin", false, None, "follow")
      | [] -> ("cors", "same-origin", false, None, "follow") in
    let with_creds = creds = "include" in
    (* (mine: the document's origin, an opaque one's "null": a sandboxed
       document's without allow-same-origin) *)
    let mine = match mine with Some m -> m | None -> origin page and theirs = origin url in
    (* the schemes a page's request may have: HTTP(S)'s, data:; a local
       page's (about:, file:) its own scheme's; any other a network error *)
    (match Url.scheme_of url, Url.scheme_of page with
     | Some ("http" | "https" | "data"), _ -> ()
     | Some s, Some p when s = p && (s = "about" || s = "file") -> ()
     | _ -> failwith ("NetworkError: " ^ url ^ ": not a URL a page may fetch"));
    (* a data: URL is anyone's (without cookies) *)
    let data = Url.scheme_of url = Some "data" in
    (* a script's src: any origin's (classic scripts are not CORS's), with cookies *)
    let same = mine = theirs || data || mode = "script" in
    if not same && mode = "same-origin" then failwith ("NetworkError: " ^ theirs ^ ": not this origin (a same-origin request)");
    if not same && mode = "no-cors" && not (safelisted_method meth) then
      failwith ("TypeError: " ^ meth ^ ": not a no-cors method");
    if not same && mode = "no-cors" && redirect <> "follow" then
      failwith ("NetworkError: " ^ url ^ ": a no-cors request that does not follow redirects");
    (* another origin's, in cors mode: a preflight first, unless the request
       is simple (its method and headers safelisted), or cached *)
    if not same && mode <> "no-cors" then begin
      let unsafe = List.sort_uniq compare (List.filter_map (fun (k, v) -> if safelisted_header (k, v) then None else Some (lower k)) headers) in
      if force_preflight || not (safelisted_method meth) || unsafe <> [] then begin
        let key = mine ^ " " ^ url ^ " " ^ creds in
        let cached = Mutex.protect preflight_lock (fun () -> Hashtbl.find_opt preflights key) in
        let covered = match cached with
          | Some (until, ms, hs) when Unix.gettimeofday () < until ->
            (safelisted_method meth || List.mem meth ms || (List.mem "*" ms && not with_creds))
            && List.for_all (fun h -> List.mem h hs || (List.mem "*" hs && not with_creds && h <> "authorization")) unsafe
            && not force_preflight
          | _ -> false in
        if not covered then begin
          let pre_headers = [ "Accept", "*/*"; "Access-Control-Request-Method", meth; "Origin", mine ]
                            @ (if unsafe = [] then [] else [ "Access-Control-Request-Headers", String.concat "," unsafe ]) in
          let p = count ah (fun () -> Loader.fetch ~credentials:false ~meth:"OPTIONS" ~headers:pre_headers url) in
          log (Printf.sprintf "preflight OPTIONS %s: %d %s" url p.Loader.a_status p.a_reason);
          let fail why = failwith ("NetworkError: the preflight for " ^ meth ^ " " ^ url ^ ": " ^ why) in
          if p.Loader.a_status < 200 || p.a_status > 299 then fail (string_of_int p.a_status);
          if not (cors_check ~origin:mine ~with_creds p) then fail "not allowed (Access-Control-Allow-Origin)";
          let ms = header_list p.a_headers "access-control-allow-methods" in
          let hs = List.map lower (header_list p.a_headers "access-control-allow-headers") in
          if not (safelisted_method meth || List.mem meth ms || (List.mem "*" ms && not with_creds)) then fail ("the method " ^ meth);
          List.iter (fun h -> if not (List.mem h hs || (List.mem "*" hs && not with_creds && h <> "authorization")) then fail ("the header " ^ h)) unsafe;
          let age = match List.assoc_opt "access-control-max-age" p.a_headers with
            | Some v -> (match int_of_string_opt (String.trim v) with Some n -> float (min n 7200) | None -> 5.)
            | None -> 5. in
          Mutex.protect preflight_lock (fun () -> Hashtbl.replace preflights key (Unix.gettimeofday () +. age, ms, hs))
        end
      end
    end;
    (* Origin: another origin's request, and any whose method is not GET or
       HEAD (Fetch's "append a request Origin header": a same-origin POST
       too; Google's signed-in calls check their SAPISIDHASH against it) *)
    let headers = if not same || (not data && mode <> "script" && meth <> "GET" && meth <> "HEAD")
      then ("Origin", mine) :: headers else headers in
    let fetched_ahead = match ah with
      | Some ah when mode = "script" && meth = "GET" ->
        Mutex.protect ah.pre_lock (fun () ->
            match Hashtbl.find_opt ah.pre url with
            | Some a -> Hashtbl.remove ah.pre url; Some a
            | None -> None)
      (* (a module's import, fetched ahead: the same request) *)
      | Some ah when mode = "cors" && meth = "GET" && has_body <> "1" && has_body <> "2" && creds = "same-origin"
                     && List.for_all (fun (k, _) -> k = "Origin") headers ->
        Mutex.protect ah.pre_lock (fun () ->
            let key = "cors " ^ url in
            match Hashtbl.find_opt ah.pre key with
            | Some a -> Hashtbl.remove ah.pre key; Some a
            | None -> None)
      | _ -> None in
    let t_wait = Unix.gettimeofday () in
    (* whether another origin was asked on the way (its redirect's too): the
       Fetch Standard's response tainting, no longer basic *)
    let foreign = ref (not same) in
    let a = match fetched_ahead with
      | Some a -> Loader.await a
      | None ->
        (* a body as text (UTF-8), or as bytes ("2": code points 0-255) *)
        let body = match has_body with "1" -> Some body | "2" -> Some (Dom_api.bytes_of body) | _ -> None in
        (* (Fetch Metadata's mode and destination: a script's src, or the
           page's fetch) *)
        let dest = if mode = "script" then Loader.Script else Loader.Empty in
        let fmode = match mode with "script" -> "no-cors" | m -> m in
        count ah (fun () -> Loader.fetch ~credentials:((same && creds <> "omit") || with_creds)
                     ~cookies_to:(fun u -> with_creds || mode = "script" || origin u = mine)
                     ~hop:(fun u -> if mode <> "script" && not data && origin u <> mine then foreign := true)
                     ~redirect ~dest ~referrer:page ~mode:fmode
                     ?cache ~meth ~headers ?body url) in
    log (Printf.sprintf "request %s %s%s: %d %s, %d bytes, %.0f ms waited%s" meth url
           (match has_body with "1" | "2" -> Printf.sprintf " (a body of %d)" (String.length body) | _ -> "")
           a.Loader.a_status a.a_reason (String.length a.a_body) ((Unix.gettimeofday () -. t_wait) *. 1000.)
           (if fetched_ahead <> None then " (fetched ahead)" else ""));
    if a.Loader.a_status = 0 then failwith ("NetworkError: " ^ a.a_reason);
    (* no-cors, another origin's: its answer opaque, nothing of it the
       page's to read, not even its status (the Fetch Standard's opaque
       filtered response: a status of 0, its type in the reason's place) *)
    if !foreign && mode = "no-cors" then [ "0"; "opaque"; ""; "" ]
    else begin
    (* (a redirect to another origin: that answer CORS's too) *)
    let cross = (not same || (mode <> "script" && not data && origin a.Loader.a_url <> mine)) && mode <> "no-cors" in
    if cross && not (cors_check ~origin:mine ~with_creds a) then
      failwith ("NetworkError: " ^ origin a.a_url ^ " does not let " ^ mine ^ " read its answer (CORS)");
    (* a cross-origin answer's headers: the safelisted ones, and those it
       exposes (Access-Control-Expose-Headers; * without credentials) *)
    let a = if not cross then a else begin
        let exposed = List.map lower (header_list a.a_headers "access-control-expose-headers") in
        let all = List.mem "*" exposed && not with_creds in
        { a with a_headers = List.filter (fun (k, _) ->
              let k = lower k in
              k <> "set-cookie" && k <> "set-cookie2" && (all || List.mem k safelisted_response || List.mem k exposed)) a.a_headers }
      end in
    (* a redirect not followed: an opaque-redirect filtered response *)
    if redirect = "manual" && List.mem a.a_status [ 301; 302; 303; 307; 308 ] then [ "0"; "opaqueredirect"; a.a_url; "" ]
    else
    let ct = Option.value (List.assoc_opt "content-type" a.a_headers) ~default:"" in
    let text =
      if raw = "1" then begin
        let b = Buffer.create (String.length a.a_body + 16) in
        String.iter (fun c -> Encoding.add_utf8 b (Char.code c)) a.a_body;
        Buffer.contents b
      end else snd (Encoding.to_utf8 ?transport:(Encoding.charset_of_content_type ct) a.a_body) in
    (* a cut body: one more item past the header pairs *)
    [ string_of_int a.a_status; a.a_reason; a.a_url; text ] @ List.concat_map (fun (k, v) -> [ k; v ]) a.a_headers
    @ (if a.a_truncated then [ "truncated" ] else [])
    end
  | _ -> failwith "fetch: its arguments"

(* JavaScript's types for <script> (and none: JavaScript) *)
let is_js = Dom_api.is_js

(* a script element's kind (the HTML Standard's "prepare the script
   element"): classic (not nomodule: this browser has modules), module,
   import map, none *)
let script_kind sc =
  if is_js sc then (if Dom.attr sc "nomodule" <> None then `None else `Classic)
  else match String.lowercase_ascii (String.trim (Option.value (Dom.attr sc "type") ~default:"")) with
    | "module" -> `Module
    | "importmap" -> `Importmap
    | _ -> `None

type report = { ran : int; failed : int; console : string; ms : float; changed : bool }

(* a page's scripts, kept while it is shown: their context, its tree *)
type session = {
  mutable cx : Js.context;
  mutable rc_on : bool;                   (* the prelude there: runs get the epoch (run_epoch) *)
  dom : Dom_api.t;
  sid : int;
  mutable pending : int;                   (* timers waiting *)
  mutable next_due : float;                (* when the next one is due (the epoch's seconds; infinity: none) *)
  mutable waker : Waker.t option;          (* its thread's wait (start), to cut short *)
  mutable asleep : float;                  (* until when its thread waits (neg_infinity: it does not) *)
  log : string -> unit;
  out : Buffer.t;                          (* console, errors *)
  mutable layout : unit -> Layout.page * Style.styles;   (* a layout of the page as it is now *)
  mutable styles : (unit -> Style.styles) option;        (* ... its styles alone (no layout): the window's *)
  mutable fresh : unit -> int;     (* what else a layout depends on, as a count (pictures in, fonts): the window's *)
  mutable laid_fresh : int;        (* ... when [laid] was made *)
  mutable laid_ins : int;          (* the parsers' insertions into documents then (Treebuilder's) *)
  mutable ready : bool;            (* its prelude run: its realm's private names there (asked for its timers) *)
  mutable laid : (int * Layout.page * Layout.index * Style.styles) option;   (* the last, and its version *)
  mutable run_start : float;               (* when its scripts' last run began *)
  mutable resample : Dom.node list -> unit;   (* these elements' animations computed again at the next style or layout asked *)
  mutable laid_scrolled : (Layout.page * Layout.index) option;   (* ... scrolled ({!Layout.scrolled}), its index *)
  mutable scroll : int * int;              (* the window's: x, y *)
  mutable view : int * int;                (* the viewport's width, height *)
  mutable want_scroll : (int * int) option;   (* asked by a script (scrollTo) *)
  mutable scroll_moved : bool;             (* ... its scroll position set at once: its scroll event to come *)
  mutable shown : bool;                    (* the window has told its scroll once (that is not a scroll) *)
  mutable closed : bool;
  workers : (string, session option) Hashtbl.t;   (* its workers, by id (None: starting) *)
  origin : string;                                (* its document's (BroadcastChannel's reach) *)
  tab : int;                                      (* its top-level traversable (Ariadne's tab): its sessionStorage's *)
  mutable owner : (session * string) option;     (* a worker's: its page's session, its id there *)
  mutable realm_of : int;   (* a same-origin frame's: its parent's context, whose runtime it shares; else -1 *)
  mutable posted : (unit -> unit) list;   (* the window's calls, the last first: run by its thread (post) *)
  mutable asyncs : ((unit -> bool) * (unit -> unit)) list;   (* the parser's async scripts not run yet, in order: fetched?, run (by its thread) *)
}


(* ---- what scripts learn of the layout ---- *)

(* (the tree changes by scripts, and by a parser: a script's read while its
   page loads, of what was parsed since its last, is of a new layout) *)
let laid_out s =
  let fresh = s.fresh () and ins = Atomic.get Treebuilder.document_insertions in
  match s.laid with
  | Some (v, page, idx, styles) when v = s.dom.version && s.laid_fresh = fresh && s.laid_ins = ins -> (page, idx, styles)
  | _ ->
    (* (laid out again: the tree changed, or a picture's size, a font arrived) *)
    let page, styles = Layout.timed "scripts' layout" s.layout in
    let idx = Layout.timed "index" (fun () -> Layout.index page) in
    s.laid <- Some (s.dom.version, page, idx, styles);
    s.laid_fresh <- fresh; s.laid_ins <- ins;
    (page, idx, styles)

(* ... as the viewport shows it, scrolled: its fixed boxes where they are
   seen (CSS 2 §9.6.1) *)
let laid_out s =
  let page, idx, styles = laid_out s in
  let sx, sy = s.scroll in
  let q = Layout.scrolled page ~sx ~sy in
  if q == page then (page, idx, styles)
  else match s.laid_scrolled with
    | Some (q', idx') when q' == q -> (q, idx', styles)
    | _ -> let idx' = Layout.index q in s.laid_scrolled <- Some (q, idx'); (q, idx', styles)

(* the styles as the tree is now, without a layout if the window can give
   them (a script's style reads among its writes: no layout each time) *)
let styled_now s =
  match s.laid, s.styles with
  | Some (v, _, _, styles), _ when v = s.dom.version && s.laid_ins = Atomic.get Treebuilder.document_insertions -> styles
  | _, Some f -> f ()
  | _, None -> let _, _, styles = laid_out s in styles

(* before a script reads [n]'s style or box: the animations it is under,
   at the time it is now, not the window's last tick's (a box's, which may
   need a layout, as often as the ticks are, and when one begins or ends) *)
let freshen s ~age n =
  match Style.stale_animations ~age ~run:s.run_start s.dom.doc n with
  | [] -> ()
  | l -> s.laid <- None; s.laid_scrolled <- None; s.resample l

let css_color c =
  let a = Argb.alpha c and c = Argb.rgb c in
  if a = 255 then
    Printf.sprintf "rgb(%d, %d, %d)" ((c lsr 16) land 255) ((c lsr 8) land 255) (c land 255)
  else Printf.sprintf "rgba(%d, %d, %d, %g)" ((c lsr 16) land 255) ((c lsr 8) land 255) (c land 255)
      (float a /. 255.)

let display_name = function
  | Style.None_ -> "none" | Contents -> "contents" | Block -> "block" | Inline -> "inline"
  | Inline_block -> "inline-block" | List_item -> "list-item" | Table -> "table" | Table_row -> "table-row"
  | Table_cell -> "table-cell" | Table_group -> "table-row-group" | Table_caption -> "table-caption"
  | Table_column -> "table-column" | Flex -> "flex" | Inline_flex -> "inline-flex" | Grid -> "grid"
  | Inline_grid -> "inline-grid"

let position_name = function
  | Style.Static -> "static" | Relative -> "relative" | Absolute -> "absolute" | Fixed -> "fixed" | Sticky -> "sticky"

let geometry_of s : Dom_api.geometry =
  let px f = Printf.sprintf "%gpx" f in
  (* (the width a percentage is of, laid out only if there is one) *)
  let len (l : Style.length) ~of_ = match l with
    | Style.Len (p, 0.) -> px p
    | Style.Len (p, q) -> px (p +. q *. float (Lazy.force of_) /. 100.) | Auto -> "auto" in
  (* (a computed value, not a resolved one: a percentage kept, as CSSOM
     has it for min-height and the others not in its list of resolved
     values; Meet's min-height: 100% read 878px, the view's width) *)
  let computed_len (l : Style.length) = match l with
    | Style.Len (p, 0.) -> px p
    | Style.Len (0., q) -> Printf.sprintf "%g%%" q
    | Style.Len (p, q) -> Printf.sprintf "calc(%g%% %s %s)" q (if p < 0. then "-" else "+") (px (Float.abs p))
    | Auto -> "auto" in
  let box n =
    freshen s ~age:0.05 n;
    let _, idx, styles = laid_out s in
    match Layout.timed "element_box" (fun () -> Layout.element_box idx n) with
    | Some r ->
      let b = match Style.get styles n with
        | Some st -> Array.map int_of_float st.border_width |> fun a ->
          Array.mapi (fun i w -> if st.border_style.(i) then w else 0) a
        | None -> [| 0; 0; 0; 0 |] in
      Some (r.rx, r.ry, r.rw, r.rh, b)
    | None -> None in
  (* the scroll and the window's size: no layout (innerHeight, scrollY);
     the page's height, which needs one, apart (scrollHeight) *)
  let viewport () = let sx, sy = s.scroll and w, h = s.view in (sx, sy, w, h) in
  let page_height () = let page, _, _ = laid_out s in page.height in
  (* a block box's scrolling area by a walk of its descendants: a small
     one's, the tables of the page's boxes not made for it; and to check
     the other way ({!Layout.extents}, ARIADNE_LAYOUT_CHECK) *)
  let scroll_area_walked idx styles (n : Dom.node) =
    let block id = Layout.laid_block idx id in
    match block n.id, Style.get styles n with
    | Some (r : Layout.rect), Some (st : Style.t) ->
      let bw i = if st.border_style.(i) then int_of_float st.border_width.(i) else 0 in
      let px0 = r.rx + bw 3 and py0 = r.ry + bw 0 in
      let pw = max 0 (r.rw - bw 1 - bw 3) and ph = max 0 (r.rh - bw 0 - bw 2) in
      let right = ref pw and bottom = ref ph in
      let pad i = Layout.px st.padding.(i) ~of_:pw in
      Nodes.flat_walk n ~leave:ignore ~enter:(fun (x : Dom.node) ->
          if x != n then
            (match Layout.element_box ~laid:true idx x with
             | Some b ->
               right := max !right (b.rx + b.rw - px0); bottom := max !bottom (b.ry + b.rh - py0);
               (* (an in-flow child: the end padding after it, its
                  negative margins counted, not its positive ones: those
                  may collapse through) *)
               (match x.parent, Style.get styles x with
                | Some p, Some cs when p == n && (cs.position = Static || cs.position = Relative) ->
                  let m i = min 0 (Layout.px cs.margin.(i) ~of_:pw) in
                  right := max !right (b.rx + b.rw + m 1 + pad 1 - px0);
                  bottom := max !bottom (b.ry + b.rh + m 2 + pad 2 - py0)
                | _ -> ())
             | None -> ());
          true);
      [ 0; 0; !right; !bottom; pw; ph ]
    | _ -> [] in
  (* a scroll container's; another block box's, its scrolling area (its
     padding box with its descendants' boxes: CSSOM View's scrollWidth and
     scrollHeight of a box that does not scroll), its offsets 0; [] for an
     inline box or none *)
  let scroll_info (n : Dom.node) =
    let page, idx, styles = laid_out s in
    match List.assoc_opt n.id page.Layout.scrollers with
    | Some sc -> [ sc.sleft; sc.stop; sc.sext_w; sc.sext_h; sc.spw; sc.sph ]
    | None ->
      (match Hashtbl.find_opt idx.Layout.sizes n.id with
       | Some l -> l
       | None ->
         let l =
           if not (Layout.tables_made idx) && Layout.few_below n then scroll_area_walked idx styles n
           else begin
             (* (as laid out: before transforms) *)
             match Layout.laid_block idx n.id, Style.get styles n with
             | Some r, Some st ->
               let bw i = if st.border_style.(i) then int_of_float st.border_width.(i) else 0 in
               let px0 = r.rx + bw 3 and py0 = r.ry + bw 0 in
               let pw = max 0 (r.rw - bw 1 - bw 3) and ph = max 0 (r.rh - bw 0 - bw 2) in
               let pad i = Layout.px st.padding.(i) ~of_:pw in
               let all = Layout.extents idx n in
               let right = ref (if all.cr = min_int then pw else max pw (all.cr - px0))
               and bottom = ref (if all.cb = min_int then ph else max ph (all.cb - py0)) in
               (* (an in-flow child: the end padding after it, its negative
                  margins counted, not its positive ones: those may collapse
                  through) *)
               let rec child = function
                 | None -> ()
                 | Some (x : Dom.node) ->
                   (match Hashtbl.find_opt idx.extents_ x.id, Style.get styles x with
                    | Some e, Some cs when e.er > min_int && (cs.position = Static || cs.position = Relative) ->
                      let m i = min 0 (Layout.px cs.margin.(i) ~of_:pw) in
                      right := max !right (e.er + m 1 + pad 1 - px0);
                      bottom := max !bottom (e.eb + m 2 + pad 2 - py0)
                    | _ -> ());
                   child x.next in
               child n.first_child;
               [ 0; 0; !right; !bottom; pw; ph ]
             | _ -> []
           end in
         if Layout.checking then begin
           let w = scroll_area_walked idx styles n in
           if w <> l then !Layout.on_check_fail (Printf.sprintf "the scrolling area of %s: %s, by a walk %s" (Dom.name n)
                                                   (String.concat " " (List.map string_of_int l)) (String.concat " " (List.map string_of_int w)))
         end;
         Hashtbl.replace idx.sizes n.id l;
         l) in
  let offset_parent (n : Dom.node) =
    let styles = styled_now s in
    match Style.get styles n with
    | Some st when st.position = Fixed -> None
    | None -> None
    | Some _ ->
      let rec up (x : Dom.node) =
        match x.parent with
        | None -> None
        | Some p when Dom.is_html p "body" -> Some p
        | Some p ->
          (match Style.get styles p with
           | Some ps when ps.position <> Static -> Some p
           | Some _ when Dom.is_html p "td" || Dom.is_html p "th" || Dom.is_html p "table" -> Some p
           | _ -> up p) in
      up n in
  (* Intersection Observer (3.2.8): an element's padding box, on the page
     (a scroll container's scrollport), or its border box when it does not
     clip its content (an element root's rectangle) *)
  let padding_box idx styles (n : Dom.node) ~clipping =
    match Style.get styles n with
    | Some st ->
      (* (clipping: in the axes whose overflow is not visible; the other
         unbounded. CSS Overflow 3: visible beside hidden, auto or scroll
         is auto; it stays visible beside visible or clip) *)
      let ox = st.Style.overflow_xy land 3 and oy = st.overflow_xy lsr 2 in
      let cx = not (ox = 0 && (oy = 0 || oy = 2)) and cy = not (oy = 0 && (ox = 0 || ox = 2)) in
      (match Layout.element_box idx n with
       | Some r when clipping && st.overflow_bfc && (cx || cy) ->
         let bw i = if st.border_style.(i) then int_of_float st.border_width.(i) else 0 in
         let x, y = r.rx + bw 3, r.ry + bw 0 and w, h = max 0 (r.rw - bw 1 - bw 3), max 0 (r.rh - bw 0 - bw 2) in
         let far = 1 lsl 30 in
         let x, w = if cx then x, w else (- far, 2 * far) and y, h = if cy then y, h else (- far, 2 * far) in
         Some (x, y, w, h)
       | Some r when not clipping -> Some (r.rx, r.ry, r.rw, r.rh)
       | _ -> None)
    | None -> None in
  let io_root n =
    let _, idx, styles = laid_out s in
    match padding_box idx styles n ~clipping:true with
    | Some r -> Some r
    | None -> padding_box idx styles n ~clipping:false in
  (* ... and what clips each target up to [root] (the viewport: None):
     the boxes of its containing block chain (a fixed box's: the viewport;
     an absolutely positioned one's: its nearest positioned ancestor) that
     clip their content, their padding boxes intersected (x0, y0, x1, y1;
     None: none clips); None: [root] not in that chain. (What a box's
     chain above it clips kept for the call: the targets share most of
     theirs, YouTube's some forty boxes deep) *)
  let io_clip root margin (ns : Dom.node list) =
    let _, idx, styles = laid_out s in
    (* (a scroll container's scrollport grown by the observer's
       scrollMargin: top, right, bottom, left, each px or % of its size) *)
    let grow (x, y, w, h) =
      let m i of_ = let v, pc = margin.(i) in int_of_float (Float.round (if pc then v *. float of_ /. 100. else v)) in
      let t = m 0 h and r = m 1 w and b = m 2 h and l = m 3 w in
      (x - l, y - t, w + l + r, h + t + b) in
    let inter a b = match a, b with
      | None, c | c, None -> c
      | Some (a0, b0, c0, d0), Some (a1, b1, c1, d1) -> Some (max a0 a1, max b0 b1, min c0 c1, min d0 d1) in
    let is_root (a : Dom.node) = match root with Some r -> r == a | None -> false in
    let pos_of (a : Dom.node) = match Style.get styles a with Some st -> st.Style.position | None -> Style.Static in
    let code = function Style.Fixed -> 0 | Absolute -> 1 | _ -> 2 in
    let memo = Hashtbl.create 64 in
    (* the clip of [a] and its chain above, for a box positioned [pos] under it *)
    let rec above (a : Dom.node option) pos =
      match a with
      | None -> if Option.is_none root then Some None else None
      | Some a when is_root a -> Some None
      | Some a ->
        let key = (a.id, code pos) in
        match Hashtbl.find_opt memo key with
        | Some r -> r
        | None ->
          let r = match Style.get styles a with
            | None -> above a.parent pos
            | Some st ->
              (* (not in the chain: under a fixed box, all; under an
                 absolute one, the boxes not positioned) *)
              if pos = Style.Fixed || (pos = Style.Absolute && st.position = Style.Static) then above a.parent pos
              else
                match above a.parent st.position with
                | None -> None
                | Some up ->
                  (* (the root element's and the body's overflow are the
                     viewport's) *)
                  let own =
                    if Dom.is_html a "html" || Dom.is_html a "body" then None
                    else Option.map (fun r -> let x, y, w, h = if st.scroll_x || st.scroll_y then grow r else r in (x, y, x + w, y + h))
                        (padding_box idx styles a ~clipping:true) in
                  Some (inter own up) in
          Hashtbl.replace memo key r; r in
    List.map (fun (n : Dom.node) -> above n.parent (pos_of n)) ns in
  let computed pseudo n prop =
    (* the styles alone, but for what the layout resolves (width, height,
       percentages of the containing block's width) *)
    freshen s ~age:0.016 n;
    let styles = styled_now s in
    (* (a ::before's or ::after's: its box's when it has one, else what it
       would inherit, its content none; its sizes auto) *)
    let box n = if pseudo <> None then None else let _, idx, _ = laid_out s in Layout.element_box ~laid:true idx n in
    let style = match pseudo with
      | None -> Style.get styles n
      | Some w ->
        (match Style.pseudo styles n w with
         | Some (st, _) -> Some st
         | None -> Option.map (fun p -> let st = Style.inherit_from p in st.Style.content <- None; st) (Style.get styles n)) in
    match style with
    | None -> ""
    | Some st ->
      let w_ = lazy (match box n with Some r -> r.rw | None -> 0) in
      (* its containing block's content box, x and width: its parent's (a
         pseudo-element's, its element's), for the margins and paddings *)
      let parent_content = lazy (
        match (if pseudo <> None then Some n else Nodes.parent_element n) with
        | None -> None
        | Some p ->
          let _, _, styles = laid_out s in
          let pbox = let _, idx, _ = laid_out s in Layout.element_box ~laid:true idx p in
          (match pbox, Style.get styles p with
           | Some r, Some pst ->
             let bw k = int_of_float (Style.border pst k) and pad k = Layout.px pst.Style.padding.(k) ~of_:r.rw in
             Some (r.rx + bw 3 + pad 3, max 0 (r.rw - bw 1 - bw 3 - pad 1 - pad 3), pst.Style.display)
           | _ -> None)) in
      let cb_w = lazy (match Lazy.force parent_content with Some (_, w, _) -> w | None -> Lazy.force w_) in
      let auto_margin (r : Layout.rect) p =
        let side = String.sub p 7 (String.length p - 7) in
        let inline_level = match st.display with
          | Style.Inline | Inline_block | Inline_flex | Inline_grid -> true | _ -> false in
        let out_of_flow = st.position = Style.Absolute || st.position = Style.Fixed || st.float_ <> "none" in
        if inline_level || out_of_flow || (side <> "left" && side <> "right") then 0
        else match Lazy.force parent_content with
          | Some (cx, cw, (Style.Block | List_item | Inline_block | Table_cell | Table_caption)) ->
            if side = "left" then r.rx - cx else cx + cw - (r.rx + r.rw)
          | _ -> 0 in
      let side i = [| "top"; "right"; "bottom"; "left" |].(i) in
      let find a name = let rec go i = if i = 4 then None else if name = side i then Some a.(i) else go (i + 1) in go 0 in
      match prop with
      (* (CSS Transforms 1, its resolved value: none, or the functions as one
         matrix, a translation's percentages of the border box; numbers to
         six significant digits, as browsers write them. It was the
         functions as written, an animation's too: translatex(50.2px),
         which libraries reading it as a matrix (new DOMMatrix(...)) could
         not use, mynos-3a9g.155) *)
      | "transform" | "-webkit-transform" ->
        (match st.tfm with
         | [] -> "none"
         | fs ->
           let bw, bh = match box n with Some r -> (r.rw, r.rh) | None -> (0, 0) in
           let len v of_ = match v with Style.Len (p, pc) -> p +. pc *. float of_ /. 100. | Style.Auto -> 0. in
           let m = List.fold_left (fun acc f ->
               Layout.mat_mul acc (match f with
                   | Style.Tf_translate (x, y) -> Layout.mat_translate (len x bw) (len y bh)
                   | f -> Layout.tf_matrix [ f ] ~bw ~bh)) [| 1.; 0.; 0.; 1.; 0.; 0. |] fs in
           let num x = if x = 0. then "0" else Printf.sprintf "%g" x in
           "matrix(" ^ String.concat ", " (Array.to_list (Array.map num m)) ^ ")")
      (* (CSS Display §2.7: an absolutely positioned or floated box blockified) *)
      | "display" ->
        let d = display_name st.display in
        if st.position = Style.Absolute || st.position = Style.Fixed || st.float_ <> "none" then
          (match d with
           | "inline" | "inline-block" | "run-in" -> "block"
           | "inline-flex" -> "flex" | "inline-grid" -> "grid" | "inline-table" -> "table"
           | d -> d)
        else d
      | "position" -> position_name st.position
      | "visibility" -> if st.visible then "visible" else "hidden"
      | "opacity" -> if st.transparent && st.own_opacity <= 0.01 then "0" else Printf.sprintf "%g" st.own_opacity
      (* CSS Animations 3, CSS Transitions 1: their lists as specified *)
      | "animation-name" -> if st.a_names = [] then "none" else String.concat ", " st.a_names
      | "animation-duration" -> String.concat ", " (List.map (Printf.sprintf "%gs") st.a_durs)
      | "animation-delay" -> String.concat ", " (List.map (Printf.sprintf "%gs") st.a_delays)
      | "animation-iteration-count" ->
        String.concat ", " (List.map (fun i -> if i = infinity then "infinite" else Printf.sprintf "%g" i) st.a_iters)
      | "animation-direction" -> String.concat ", " st.a_dirs
      | "animation-fill-mode" -> String.concat ", " st.a_fills
      | "animation-play-state" -> String.concat ", " (List.map (fun p -> if p then "paused" else "running") st.a_paused)
      | "animation-timing-function" -> String.concat ", " (List.map Css.to_string st.a_timings)
      | "transition-property" -> if st.t_props = [] then "none" else String.concat ", " st.t_props
      | "transition-duration" -> String.concat ", " (List.map (Printf.sprintf "%gs") st.t_durs)
      | "transition-delay" -> String.concat ", " (List.map (Printf.sprintf "%gs") st.t_delays)
      | "transition-timing-function" -> String.concat ", " (List.map Css.to_string st.t_timings)
      | "color" -> css_color (Argb.opaque st.color)
      | "background-color" -> css_color st.background
      | "font-size" -> px st.font_size
      | "font-weight" -> string_of_int st.font_weight
      | "font-style" -> if st.italic then "italic" else "normal"
      | "font-family" -> st.font_family
      | "float" -> st.float_
      | "clear" -> st.clear
      | "overflow" | "overflow-x" | "overflow-y" ->
        let one sc = if sc then "auto" else if st.overflow_clip then "hidden" else "visible" in
        (match prop with
         | "overflow-x" -> one st.scroll_x | "overflow-y" -> one st.scroll_y
         | _ -> let x = one st.scroll_x and y = one st.scroll_y in if x = y then x else x ^ " " ^ y)
      | "box-sizing" -> if st.border_box then "border-box" else "content-box"
      | "width" | "height" ->
        (match box n with
         | Some r -> px (float (if prop = "width" then r.rw else r.rh))
         | None -> "auto")
      (* CSSOM's resolved value of the margins and paddings: a rendered
         box's used value, a percentage of its containing block's width
         (its parent's content box; it was of its own width), an auto
         margin as laid out: a block-level box's in normal flow, the room
         between it and its parent's content edge; an inline-level box's,
         a float's, a block's top and bottom, 0 (CSS 2 10.3, 10.6). It was
         "auto": Gmail's formatting bar summed parseFloat of its margins,
         NaN, and kept all its buttons in a Compose too narrow for them,
         past its edge (mynos-6v9s). Flex and grid items, absolutely
         positioned boxes: 0 (their auto margins as laid out not yet). A
         box not rendered (display: none): the computed value, auto or a
         percentage kept (a length is its own used value: no layout for it) *)
      | p when String.length p > 7 && String.sub p 0 7 = "margin-" ->
        (match find st.margin (String.sub p 7 (String.length p - 7)) with
         | Some (Style.Len (q, 0.)) -> px q
         | Some l when pseudo = None && box n = None -> computed_len l
         | Some (Style.Len _ as l) -> len l ~of_:cb_w
         | Some Style.Auto -> (match box n with None -> "0px" | Some r -> px (float (auto_margin r p)))
         | None -> "")
      | p when String.length p > 8 && String.sub p 0 8 = "padding-" ->
        (match find st.padding (String.sub p 8 (String.length p - 8)) with
         | Some (Style.Len (q, 0.)) -> px q
         | Some l when pseudo = None && box n = None -> computed_len l
         | Some l -> len l ~of_:cb_w
         | None -> "")
      (* a border's width: 0 when its style is none or hidden (CSS
         Backgrounds 3); border-width, the four sides as CSSOM writes them
         (it was a String.sub of a negative length) *)
      | "border-width" ->
        let v = Array.init 4 (fun i -> px (Style.border st i)) in
        if v.(1) = v.(3) then
          if v.(0) = v.(2) then (if v.(0) = v.(1) then v.(0) else v.(0) ^ " " ^ v.(1))
          else String.concat " " [ v.(0); v.(1); v.(2) ]
        else String.concat " " (Array.to_list v)
      | p when String.length p > 13 && String.sub p 0 7 = "border-" && String.ends_with ~suffix:"-width" p ->
        (match String.sub p 7 (String.length p - 13) with
         | "top" -> px (Style.border st 0) | "right" -> px (Style.border st 1)
         | "bottom" -> px (Style.border st 2) | "left" -> px (Style.border st 3) | _ -> "")
      (* CSSOM's resolved value of the inset properties: a positioned box's
         used value (CSS Positioned Layout 3: a percentage of its containing
         block's width, left and right, or height, top and bottom; a
         relatively positioned box's auto, its opposite negated, both auto
         0); a static box's, its computed value *)
      | "top" | "right" | "bottom" | "left" ->
        let i = match prop with "top" -> 0 | "right" -> 1 | "bottom" -> 2 | _ -> 3 in
        let vertical = i mod 2 = 0 in
        (* the containing block's size: a relatively positioned box's, its
           parent's content box; an absolutely positioned one's, its nearest
           positioned ancestor's padding box, else (and a fixed one's) the
           viewport *)
        let cb = lazy (
          let _, _, styles = laid_out s in
          let inner ~content p = match box p, Style.get styles p with
            | Some r, Some pst ->
              let bw k = int_of_float (Style.border pst k) and pad k = Layout.px pst.Style.padding.(k) ~of_:r.rw in
              let w = r.rw - bw 1 - bw 3 - (if content then pad 1 + pad 3 else 0)
              and h = r.rh - bw 0 - bw 2 - (if content then pad 0 + pad 2 else 0) in
              Some (max 0 w, max 0 h)
            | _ -> None in
          let view = s.view in
          let sz = match st.position with
            | Style.Fixed -> Some view
            | Style.Absolute ->
              let rec up (x : Dom.node) = match Nodes.parent_element x with
                | None -> Some view
                | Some p -> (match Style.get styles p with
                    | Some pst when pst.Style.position <> Style.Static -> inner ~content:false p
                    | _ -> up p) in
              up n
            | _ -> Option.bind (Nodes.parent_element n) (inner ~content:true) in
          let w, h = Option.value sz ~default:view in
          if vertical then h else w) in
        let used k = match st.inset.(k) with
          | Style.Auto -> None
          | Style.Len (p, 0.) -> Some p
          | Style.Len (p, q) -> Some (p +. q *. float (Lazy.force cb) /. 100.) in
        (* (a layout only for a percentage: a length is its own used value) *)
        (match st.position with
         | Style.Static -> (match st.inset.(i) with
             | Style.Auto -> "auto"
             | Style.Len (p, 0.) -> px p
             | Style.Len (0., q) -> Printf.sprintf "%g%%" q
             | Style.Len (p, q) -> Printf.sprintf "calc(%g%% + %gpx)" q p)
         | _ when st.display = Style.None_ ->
           (match st.inset.(i) with Style.Auto -> "auto" | Style.Len (p, 0.) -> px p | Style.Len (p, q) -> Printf.sprintf "calc(%g%% + %gpx)" q p)
         | Style.Relative ->
           (match used i, used ((i + 2) mod 4) with
            | Some v, _ -> px v
            | None, Some o -> px (-. o)
            | None, None -> "0px")
         (* (sticky, absolute, fixed: auto stays auto) *)
         | _ -> (match used i with Some v -> px v | None -> "auto"))
      (* (as specified: an integer or auto, CSS 2 9.9.1) *)
      | "z-index" -> (match st.z_index with Some z -> string_of_int z | None -> "auto")
      (* flexbox's (CSS Flexible Box Layout, Box Alignment): as specified *)
      | "flex-direction" -> st.flex_direction
      | "flex-wrap" -> if st.wrap_reverse then "wrap-reverse" else if st.flex_wrap then "wrap" else "nowrap"
      | "justify-content" -> st.justify
      | "align-items" -> st.align_items
      | "align-self" -> st.align_self
      | "align-content" -> st.align_content
      | "flex-grow" -> Printf.sprintf "%g" st.flex_grow
      | "flex-shrink" -> Printf.sprintf "%g" st.flex_shrink
      | "flex-basis" -> if st.basis_content then "content" else (match st.flex_basis with Style.Auto -> "auto" | l -> len l ~of_:w_)
      | "order" -> string_of_int st.order
      (* grid's (CSS Grid Layout §7, §8): a grid container's tracks as
         laid out (resolved values), else as specified *)
      | "grid-template-columns" | "grid-template-rows" ->
        (match List.assoc_opt n.Dom.id (let page, _, _ = laid_out s in page).Layout.grids with
         | Some (c, r) when st.display = Style.Grid || st.display = Style.Inline_grid -> if prop = "grid-template-columns" then c else r
         | _ ->
           (match (if prop = "grid-template-columns" then st.grid_columns else st.grid_rows) with
            | [] -> "none" | v -> String.trim (Css.to_string v)))
      | "grid-template-areas" ->
        (match st.grid_areas with
         | [] -> "none"
         | rows -> String.concat " " (List.map (fun r -> "\"" ^ String.concat " " r ^ "\"") rows))
      | "grid-auto-flow" -> (if st.grid_flow_column then "column" else "row") ^ (if st.grid_dense then " dense" else "")
      | "grid-auto-columns" | "grid-auto-rows" ->
        (match (if prop = "grid-auto-columns" then st.grid_auto_columns else st.grid_auto_rows) with
         | [] -> "auto" | v -> String.trim (Css.to_string v))
      | "grid-row-start" | "grid-row-end" | "grid-column-start" | "grid-column-end" ->
        (match (match prop with
             | "grid-row-start" -> st.grid_row_start | "grid-row-end" -> st.grid_row_end
             | "grid-column-start" -> st.grid_col_start | _ -> st.grid_col_end) with
         | [] -> "auto" | v -> String.trim (Css.to_string v))
      | "justify-items" -> st.justify_items
      | "justify-self" -> st.justify_self
      | "row-gap" | "column-gap" ->
        (match (if prop = "row-gap" then st.row_gap else st.column_gap) with
         | Style.Len (0., 0.) -> "normal" | l -> len l ~of_:w_)
      | "min-width" | "min-height" ->
        (match (if prop = "min-width" then st.min_width else st.min_height) with Style.Auto -> "auto" | l -> computed_len l)
      | "max-width" | "max-height" ->
        (match (if prop = "max-width" then st.max_width else st.max_height) with Style.Auto -> "none" | l -> computed_len l)
      (* a custom property: its value, var()s substituted (one that cannot
         be: the guaranteed-invalid value, ""); none: "" (CSS Variables 1) *)
      | p when String.length p > 2 && String.sub p 0 2 = "--" ->
        (match Style.Smap.find_opt p st.custom with
         | Some v -> (match Style.substitute st.custom 0 v with Some v -> String.trim (Css.to_string v) | None -> "")
         | None -> "")
      (* (an element's: normal; a ::before's or ::after's without one: none) *)
      | "content" ->
        (match st.content with
         | Some v -> String.trim (Css.to_string v)
         | None -> if pseudo = None then "normal" else "none")
      (* the others: as cascaded (or animated), else the initial value *)
      | p ->
        (match List.assoc_opt p st.extra with
         | Some v -> String.trim (Css.to_string v)
         | None ->
           match Hashtbl.find_opt (Lazy.force Style.prop_info) p with
           | Some (init, _) when init <> "" -> init
           | _ -> "") in
  (* (CSSOM View's instant scroll: the position at once, within the page
     (scrollY reads it), the window's view and the scroll event after) *)
  let scroll_to x y =
    let page, _, _ = laid_out s in
    let _, vh = s.view in
    let x = max 0 x and y = max 0 (min y (page.Layout.height - vh)) in
    if s.scroll <> (x, y) then (s.scroll <- (x, y); s.scroll_moved <- true);
    s.want_scroll <- Some (x, y) in
  (* the element at a point of the viewport: the layout's hit test *)
  let element_at x y =
    let page, _, _ = laid_out s in
    let sx, sy = s.scroll in
    Layout.element_at () page ~x:(x + sx) ~y:(y + sy) in
  (* carets: a point's text position, a position's caret box (the
     viewport's coordinates) *)
  let caret_at x y =
    let page, _, _ = laid_out s in
    let sx, sy = s.scroll in
    Layout.caret_at page ~x:(x + sx) ~y:(y + sy) in
  let caret_rect n b =
    let page, _, _ = laid_out s in
    let sx, sy = s.scroll in
    Option.map (fun (x, y, h) -> (x - sx, y - sy, h)) (Layout.caret_rect page n b) in
  (* a media query as the viewport is: the cascade's own test *)
  let media q = let w, h = s.view in Style.media_ok ~width:w ~height:h (Css.parse_values q) in
  let laid_box n =
    let _, idx, _ = laid_out s in
    Option.map (fun (r : Layout.rect) -> (r.rx, r.ry, r.rw, r.rh)) (Layout.element_box ~laid:true idx n) in
  (* (a percentage padding is of the containing block's width, CSS 2 8.4:
     an absolutely positioned box's, its nearest positioned ancestor's
     padding box; a fixed one's, the viewport's; another's, its parent's
     content box) *)
  let rec content_width idx styles (n : Dom.node) =
    match Layout.element_box ~laid:true idx n, Style.get styles n with
    | Some (r : Layout.rect), Some st -> let _, p1, _, p3 = paddings idx styles n st in
      let bw i = int_of_float (Style.border st i) in max 0 (r.rw - bw 1 - bw 3 - p1 - p3)
    | _ -> fst s.view
  and paddings idx styles (n : Dom.node) (st : Style.t) =
    let cw = lazy (
      let rec positioned (x : Dom.node) = match Nodes.flat_parent x with
        | None -> fst s.view
        | Some p -> (match Style.get styles p, Layout.element_box ~laid:true idx p with
            | Some ps, Some (r : Layout.rect) when ps.Style.position <> Style.Static ->
              max 0 (r.rw - int_of_float (Style.border ps 1) - int_of_float (Style.border ps 3))
            | _ -> positioned p) in
      match st.Style.position with
      | Style.Fixed -> fst s.view
      | Style.Absolute -> positioned n
      | _ -> (match Nodes.flat_parent n with Some p -> content_width idx styles p | None -> fst s.view)) in
    let pad i = match st.Style.padding.(i) with
      | Style.Len (_, 0.) as l -> Layout.px l ~of_:0
      | l -> Layout.px l ~of_:(Lazy.force cw) in
    (pad 0, pad 1, pad 2, pad 3) in
  let content_box (n : Dom.node) =
    let _, idx, styles = laid_out s in
    match Layout.element_box ~laid:true idx n, Style.get styles n with
    | Some (r : Layout.rect), Some st ->
      let replaced = match Dom.name n with
        | "img" | "video" | "audio" | "canvas" | "iframe" | "svg" | "object" | "embed" | "input" | "textarea" | "select"
        | "button" | "meter" | "progress" -> true
        | _ -> false in
      if st.Style.display = Style.Inline && not replaced && Layout.laid_block idx n.id = None then []
      else
        let p0, p1, p2, p3 = paddings idx styles n st and bw i = int_of_float (Style.border st i) in
        [ max 0 (r.rw - bw 1 - bw 3 - p1 - p3); max 0 (r.rh - bw 0 - bw 2 - p0 - p2); p3; p0; r.rw; r.rh ]
    | _ -> [] in
  { box; laid_box; content_box; viewport; page_height; scroll_info; offset_parent; io_root; io_clip; computed; scroll_to; element_at; caret_at; caret_rect; media }

(* Web Storage (the HTML Standard's): localStorage an origin's, every page
   of it sees it while Ariadne runs; sessionStorage an origin's in a tab
   (its top-level traversable), its frames' and its pages' as it navigates;
   keys in the order they were set. A change (a value set to another, an
   item removed, a clear of a non-empty area) queued for the other windows
   of the area as a storage event (the changer's outbox: "storage:local"
   or "storage:session"; key, old value, new value, the changer's URL) *)
type area = (string, string) Hashtbl.t * string list ref
let storage_quota = 5 * 1024 * 1024
let local_areas : (string, area) Hashtbl.t = Hashtbl.create 8
let session_areas : (int * string, area) Hashtbl.t = Hashtbl.create 8

let storage_for (dom : Dom_api.t) ~kind (areas : ('k, area) Hashtbl.t) (key : 'k) args =
  let changed k old nw url =
    let j = function Some v -> Dom_api.json_string v | None -> "null" in
    if List.length dom.outbox < 200 then
      dom.outbox <- ("storage:" ^ kind, Printf.sprintf "[%s, %s, %s, %s]" (j k) (j old) (j nw) (Dom_api.json_string url), "") :: dom.outbox in
  Mutex.protect lock (fun () ->
      let tbl, order = match Hashtbl.find_opt areas key with
        | Some x -> x
        | None -> let x = (Hashtbl.create 16, ref []) in Hashtbl.replace areas key x; x in
      match args with
      | [ "get"; k ] -> (match Hashtbl.find_opt tbl k with Some v -> [ v ] | None -> [])
      | "set" :: k :: v :: url ->
        let old = Hashtbl.find_opt tbl k in
        (* (a quota of 5 MiB an area, its keys' and values' bytes: past it
           a QuotaExceededError, the area as it was) *)
        let used = Hashtbl.fold (fun k v a -> a + String.length k + String.length v) tbl 0
                   - (match old with Some o -> String.length k + String.length o | None -> 0) in
        if used + String.length k + String.length v > storage_quota then [ "quota" ]
        else begin
          if not (Hashtbl.mem tbl k) then order := !order @ [ k ];
          Hashtbl.replace tbl k v;
          if old <> Some v then changed (Some k) old (Some v) (String.concat "" url); []
        end
      | "remove" :: k :: url ->
        (match Hashtbl.find_opt tbl k with
         | Some old ->
           Hashtbl.remove tbl k; order := List.filter (( <> ) k) !order;
           changed (Some k) (Some old) None (String.concat "" url)
         | None -> ()); []
      | "clear" :: url ->
        if Hashtbl.length tbl > 0 then begin
          Hashtbl.reset tbl; order := [];
          changed None None None (String.concat "" url)
        end; []
      | [ "keys" ] -> !order
      | _ -> failwith "storage: its arguments")

(* (ARIADNE_DEBUG) the scripts' sources by name, for the code where an
   error was: the first frame of a stack whose source is known, its line
   and column, the text around it *)
let debugging = Sys.getenv_opt "ARIADNE_DEBUG" <> None
let sources : (string, string) Hashtbl.t = Hashtbl.create 64
let near_error text =
  (* each "URL:LINE:COL" in it: from a scheme (http, https) to the next
     space or parenthesis, its last two colons the line and column *)
  let n = String.length text in
  let frame_at i =
    let j = ref i in
    while !j < n && text.[!j] <> ' ' && text.[!j] <> ')' && text.[!j] <> '\n' && text.[!j] <> '(' do incr j done;
    let tok = String.sub text i (!j - i) in
    match String.rindex_opt tok ':' with
    | Some c2 when c2 > 0 ->
      (match String.rindex_from_opt tok (c2 - 1) ':' with
       | Some c1 ->
         (match int_of_string_opt (String.sub tok (c1 + 1) (c2 - c1 - 1)),
                int_of_string_opt (String.sub tok (c2 + 1) (String.length tok - c2 - 1)) with
          | Some line, Some col -> Some (String.sub tok 0 c1, line, col, !j)
          | _ -> None)
       | None -> None)
    | _ -> None in
  let rec find i =
    if i >= n - 4 then None
    else if String.sub text i 4 = "http" then
      match frame_at i with
      | Some (url, line, col, next) ->
        (match Mutex.protect lock (fun () -> Hashtbl.find_opt sources url) with
         | Some code ->
           (match List.nth_opt (String.split_on_char '\n' code) (line - 1) with
            | Some l ->
              let c = min (col - 1) (String.length l) in
              let a = max 0 (c - 100) and b = min (String.length l) (c + 60) in
              Some (Printf.sprintf "%s:%d:%d: ...%s<<HERE>>%s..." url line col (String.sub l a (c - a)) (String.sub l c (b - c)))
            | None -> find next)
         | None -> find next)
      | None -> find (i + 1)
    else find (i + 1) in
  find 0

(* the sessions alive, by id (BroadcastChannel's messages go to every other
   of the same origin) *)
let live : (int, session) Hashtbl.t = Hashtbl.create 8

(* the epoch a run starts at: a number that changes with anything a read
   of the page's tree, styles or layout may answer differently after
   (any page's tree, a restyle, a layout, a scroll, a view's size, the
   pictures and fonts in, the focus, the hover, a field's value), and at
   every run while an animation goes on. The prelude keeps its reads'
   answers while it is the same and the run makes no change (mynos-3a9g.123:
   Gmail's To asks the same ~3,200 reads a letter, unchanged) *)
let epoch_anim = Atomic.make 0
(* one more at each of the window's events (a key, the pointer, the wheel,
   the window's size) and each scroll Ariadne sets (Ariadne's set_scroll):
   the hover, the focus, a field typed in, a box scrolled, the zoom *)
let input_epoch = Atomic.make 0
let run_epoch () =
  let h = ref (Atomic.get Style.restyles * 7919 + Atomic.get Layout.layouts) in
  let mix x = h := (!h * 1000003) lxor x in
  mix (Atomic.get input_epoch); mix (Atomic.get Treebuilder.document_insertions);
  let anim = ref false in
  Mutex.protect lock (fun () ->
      Hashtbl.iter (fun sid s ->
          mix sid; mix s.dom.Dom_api.version; mix (s.fresh ());
          let x, y = s.scroll and w, ht = s.view in mix x; mix y; mix w; mix ht;
          if not !anim && Style.running_animations s.dom.Dom_api.doc <> [] then anim := true) live);
  Hashtbl.iter (fun k (n : Dom.node) -> mix k; mix n.id) Nodes.focused;
  List.iter (fun (k, (n : Dom.node)) -> mix k; mix n.id) (Atomic.get Nodes.hovered);
  mix (Hashtbl.length Nodes.dirty_value); mix (Hashtbl.length Nodes.dirty_checked);
  mix (Hashtbl.length Nodes.dirty_selected); mix (Hashtbl.length Nodes.field_text); mix !Nodes.chosen_gen;
  mix (Hashtbl.length Nodes.popover_open); mix (Hashtbl.length Nodes.dialog_modal); mix (Hashtbl.length Nodes.fullscreen);
  mix (!Nodes.visited_gen ());
  if !anim then mix (Atomic.fetch_and_add epoch_anim 1);
  !h land max_int
let x_rcheck = Sys.getenv_opt "ARIADNE_X_RCHECK" <> None

(* [entry]: the prelude's entry of that name called (Js.run), [code] its
   arguments' array; else [code] run as a script *)
let eval ?entry s ~name code =
  (* (a closed session's context is gone: nothing runs) *)
  if s.closed then None else begin
  if debugging && String.length code > 0 then Mutex.protect lock (fun () ->
      if Hashtbl.length sources > 300 then Hashtbl.reset sources;
      Hashtbl.replace sources name code);
  let t0 = Unix.gettimeofday () in
  s.run_start <- t0;
  if Dom_api.profiling then ignore (Dom_api.take_op_times ());
  (* (the trees let go while it runs, if this thread holds them: its calls
     to the DOM take them, and other tabs' scripts' calls meanwhile) *)
  (* (and the attributes' changes not made by scripts so far: the
     prelude's kept attributes forgotten when they moved, Dom.attr_outside) *)
  let ep = if s.rc_on && not s.closed then Some (with_dom (fun () -> (run_epoch (), Atomic.get Dom.attr_outside))) else None in
  let run () = match entry, ep with
    | Some e, Some (ep, ao) ->
      (* (through __run: the epoch, then the entry with its arguments) *)
      let inner = String.trim code in
      let inner = if String.length inner >= 2 then String.trim (String.sub inner 1 (String.length inner - 2)) else "" in
      Js.run s.cx "__run" (Printf.sprintf "[%d, %d, %S%s]" ep ao e (if inner = "" then "" else ", " ^ inner))
    | Some e, None -> Js.run s.cx e code
    | None, ep ->
      Option.iter (fun (ep, ao) -> ignore (Js.run s.cx "__epoch" (Printf.sprintf "[%d, %d]" ep ao))) ep;
      Js.eval ~name s.cx code in
  let run () = if holds_dom () then (unlock_dom (); Fun.protect run ~finally:lock_dom) else run () in
  match run () with
  | r ->
    (* a slow one (ARIADNE_DEBUG): its time, and its calls to the page's
       tree (the service's, every page's: those of others too) *)
    let ms = (Unix.gettimeofday () -. t0) *. 1000. in
    if Dom_api.profiling && ms > 1000. then begin
      let ops = Dom_api.take_op_times () in
      let calls = List.fold_left (fun a (_, (n, _)) -> a + n) 0 ops
      and in_calls = List.fold_left (fun a (_, (_, d)) -> a +. d) 0. ops in
      s.log (Printf.sprintf "slow script %s: %.0f ms; %d calls to the tree, %.0f ms in them: %s"
               (if String.length name > 120 then String.sub name 0 120 else name) ms calls (in_calls *. 1000.)
               (String.concat ", " (List.filteri (fun i _ -> i < 8) ops |> List.map (fun (op, (n, d)) ->
                    Printf.sprintf "%s %d (%.0f ms)" op n (d *. 1000.)))))
    end;
    Buffer.add_string s.out r.Js.console;
    (* (the prelude in: from now on each run gets the epoch; checked, with
       ARIADNE_X_RCHECK: each kept answer asked again and compared) *)
    if name = "prelude.js" && r.Js.ok then begin
      s.rc_on <- true;
      if x_rcheck then ignore (Js.run s.cx "__rcCheck" "[]")
    end;
    (* what the scripts printed, in the trace too (ARIADNE_DEBUG); not a
       page's left already (its last timers' "no such page"); 20 lines a
       run, 500 with ARIADNE_DEBUG (a busy page's tasks print more) *)
    List.iteri (fun i l ->
        if i < (if debugging then 500 else 20) && l <> "" && not s.closed then
          s.log (Printf.sprintf "console (%s): %s" name (if String.length l > 1000 then String.sub l 0 1000 else l)))
      (String.split_on_char '\n' r.Js.console);
    (* (an error's code, where its stack says it was) *)
    if debugging then begin
      let text = r.Js.console ^ (if r.ok then "" else "\n" ^ r.value) in
      let contains sub = let m = String.length sub and n = String.length text in
        let rec go i = i + m <= n && (String.sub text i m = sub || go (i + 1)) in go 0 in
      if String.length text > 0 && (not r.ok || contains "rror") then
        Option.iter (fun w -> s.log ("the code there: " ^ w)) (near_error text)
    end;
    if not r.ok then begin
      Buffer.add_string s.out ("error: " ^ r.value ^ "\n");
      (* (its message and its stack's first frames: where it failed) *)
      s.log (Printf.sprintf "script %s: %s" name
               (String.concat " | " (List.filteri (fun i l -> i < 4 && l <> "") (String.split_on_char '\n' r.value))))
    end;
    Some r
  | exception e -> s.log ("script " ^ name ^ ": " ^ Printexc.to_string e); None
  end

(* a JavaScript string literal (JSON's escapes; the code is UTF-8; U+2028
   and U+2029, line ends in older engines' strings, escaped) *)
let js_string s =
  let b = Buffer.create (String.length s + 2) and n = String.length s in
  Buffer.add_char b '"';
  let rec go i =
    if i < n then begin
      (match s.[i] with
       | '"' -> Buffer.add_string b "\\\""
       | '\\' -> Buffer.add_string b "\\\\"
       | '\n' -> Buffer.add_string b "\\n"
       | '\r' -> Buffer.add_string b "\\r"
       | c when Char.code c < 0x20 -> Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
       | '\xe2' when i + 2 < n && s.[i + 1] = '\x80' && (s.[i + 2] = '\xa8' || s.[i + 2] = '\xa9') ->
         Buffer.add_string b (if s.[i + 2] = '\xa8' then "\\u2028" else "\\u2029")
       | c -> Buffer.add_char b c);
      go (if s.[i] = '\xe2' && i + 2 < n && s.[i + 1] = '\x80' && (s.[i + 2] = '\xa8' || s.[i + 2] = '\xa9')
          then i + 3 else i + 1)
    end in
  go 0;
  Buffer.add_char b '"';
  Buffer.contents b

(* its timers pending (its page loop runs them while there are some); and
   those of the other windows of its agent (the HTML Standard's
   similar-origin window agent: same-origin frames, realms of one runtime,
   sharing its node table): they share one event loop, and a script here
   may queue a task there (a message on a port made in that window, a
   timer set through it), which that window's loop must see
   (mynos-3a9g.2) *)
let wake s = Option.iter Waker.wake s.waker
(* the window's call, made by the page's thread (start): the window
   never waits for jsd, which a frame's long script may hold *)
let post s f = Mutex.protect lock (fun () -> s.posted <- f :: s.posted); wake s
let take_posted s = Mutex.protect lock (fun () -> let l = List.rev s.posted in s.posted <- []; l)
(* what a page's script gives another context (a message, an event):
   there at once if it is in the same tab, whose lock this thread has;
   else by that page's own thread, which takes its tab's (none running: at
   once, as before) *)
let deliver s o f = if o.tab = s.tab || o.waker = None then f () else post o f
(* the prelude's word on them, "due waiting next": how many are due; its
   thread woken if the next one is due before it would wake *)
let timers_told s v =
  match String.split_on_char ' ' v with
  | [ due; waiting; next ] ->
    s.pending <- Option.value (int_of_string_opt waiting) ~default:0;
    s.next_due <- (match float_of_string_opt next with
        | Some ms when ms >= 0. -> Unix.gettimeofday () +. ms /. 1000.
        | _ -> infinity);
    if s.next_due < s.asleep || (s.dom.outbox <> [] && s.asleep > 0.) then wake s;
    int_of_string_opt due
  | _ -> None
(* (not a session whose prelude has not run yet: a frame's, made while
   another of its agent's runs, mynos-3a9g.117) *)
let pending_of s =
  if s.ready then
    match eval s ~name:"timers" ~entry:"__pendingTimers" "[]" with
    | Some r when r.ok -> ignore (timers_told s r.value)
    | _ -> ()
let refresh_agent s =
  let others = Mutex.protect lock (fun () ->
      Hashtbl.fold (fun _ o acc ->
          if o != s && not o.closed && o.dom.Dom_api.runtime_nodes == s.dom.Dom_api.runtime_nodes then o :: acc else acc)
        live []) in
  List.iter pending_of others
let refresh_pending s = pending_of s; refresh_agent s

(* the window's call into a session done: it, and the sessions sharing its
   agent (a page and its same-origin frames' realms), look at their timers
   again (refresh_pending does both: a handler run for a frame may have set
   its page's timer, a consent dialog's hiding itself after its submit) *)
let refresh_group s = refresh_pending s

(* the page laid out anew: its intersection observers look again *)
(* the user scrolled a scroll container: its scroll event *)
let element_scrolled ?(user = true) s (n : Dom.node) =
  ignore (eval s ~name:"scroll" ~entry:"__elementScrolled" (Printf.sprintf "[%S, %S, %S, %b]" (Dom_api.handle s.dom n)
                                   (Dom_api.type_tag n) (Dom_api.node_name n) user));
  refresh_pending s

let relaid s =
  ignore (eval s ~name:"relaid" ~entry:"__relaid" "[]");
  refresh_pending s

(* the window scrolled: the scripts' observers and scroll events *)
let scrolled_to s (x, y) =
  (* (the first time it is told is no scroll, but for a script's own,
     made while the page loaded) *)
  if not s.shown && not s.scroll_moved then (s.shown <- true; s.scroll <- (x, y))
  else if s.scroll <> (x, y) || s.scroll_moved then begin
    s.shown <- true; s.scroll <- (x, y); s.scroll_moved <- false;
    let t0 = Unix.gettimeofday () in
    ignore (eval s ~name:"scroll" ~entry:"__scrolled" "[]");
    refresh_pending s;
    s.log (Printf.sprintf "scroll to %d: its events in %.0f ms" y ((Unix.gettimeofday () -. t0) *. 1000.))
  end

(* an event at a node (click, input, submit, change): whether its default
   action is still to happen (no preventDefault) *)
(* a message another frame posted ([data]: JSON), as the message event;
   [source]: "parent", "top", or "frame:" ^ the iframe's handle here *)
let message s ~data ~origin ~source =
  ignore (eval s ~name:"message" ~entry:"__message" (Printf.sprintf "[%s, %s, %s]" (js_string data) (js_string origin) (js_string source)));
  refresh_pending s

(* the window's load event (the HTML Standard's "the end": once what delays
   it, its iframes, have loaded) *)
let window_load s =
  ignore (eval s ~name:"load" ~entry:"__windowLoad" "[]");
  refresh_pending s

(* a click's focus (the HTML Standard's: the clicked element's nearest
   focusable ancestor, else none), before the click's own events *)
let focus_to s (n : Dom.node option) =
  let h = match n with Some n -> Dom_api.handle s.dom n | None -> "" in
  ignore (eval s ~name:"focus" ~entry:"__focusTo" (Printf.sprintf "[%S]" h));
  refresh_group s

(* the user's submission (a submit button's activation, Enter in a field):
   the prelude's submission algorithm *)
let submit_form s (submitter : Dom.node) =
  ignore (eval s ~name:"submit" ~entry:"__submitFrom" (Printf.sprintf "[%S]" (Dom_api.handle s.dom submitter)));
  refresh_group s

let implicit_submit s (field : Dom.node) =
  ignore (eval s ~name:"submit" ~entry:"__implicitSubmit" (Printf.sprintf "[%S]" (Dom_api.handle s.dom field)));
  refresh_group s

(* elements whose resources are in, or failed (imgs' pictures, links'
   sheets): their load or error events, in one call *)
let loads_done s (l : (Dom.node * bool) list) =
  let item (n, ok) = Printf.sprintf "[%S,%S,%S,%b]" (Dom_api.handle s.dom n) (Dom_api.type_tag n) (Dom_api.node_name n) ok in
  ignore (eval s ~name:"loads" ~entry:"__loadsDone" ("[[" ^ String.concat "," (List.map item l) ^ "]]"));
  refresh_pending s

(* resources the page's sheets fetched (pictures, fonts): their Resource
   Timing entries ("css") *)
let css_loads s urls =
  ignore (eval s ~name:"css loads" ~entry:"__perfCss" ("[[" ^ String.concat "," (List.map Dom_api.json_string urls) ^ "]]"))

let event ?(at = (0, 0)) s (n : Dom.node) typ =
  let h = Dom_api.handle s.dom n in
  (* the user's act: what lets the page open a tab for a while *)
  if typ = "click" || typ = "submit" then (s.dom.activation <- Unix.gettimeofday (); s.dom.ever_active <- true);
  let allowed =
    match eval s ~name:typ ~entry:"__event" (Printf.sprintf "[%S, %S, %S, %S, %d, %d]" h (Dom_api.type_tag n) (Dom_api.node_name n) typ
                              (fst at) (snd at)) with
    | Some r when r.ok -> r.value <> "false"
    | _ -> true in
  (* a handler may have set a timer *)
  refresh_group s;
  allowed

(* the user's edit of a text control: its beforeinput ([before]: whether
   the page let it be made) or its input event *)
let input_event s (n : Dom.node) ~before ~input_type ~data =
  let allowed =
    match eval s ~name:(if before then "beforeinput" else "input")
            ~entry:"__inputEvent" (Printf.sprintf "[%S, %S, %S, %b, %S, %s]" (Dom_api.handle s.dom n) (Dom_api.type_tag n)
               (Dom_api.node_name n) before input_type (match data with Some d -> js_string d | None -> "null")) with
    | Some r when r.ok -> r.value <> "false"
    | _ -> true in
  refresh_group s;
  allowed

(* the user's pointer, wheel and keys as the page's events (the prelude's
   __pointer, __wheel, __key): whether the page prevented the default
   action. A press and a key are user activation (the HTML Standard's
   activation-triggering input events) *)
(* a pointer's event's defaults the page left (the last one's): m, the
   browser's menu (contextmenu not canceled); a, a middle click's
   (auxclick not canceled) *)
let pointer_defaults = ref ""
let input_eval ?entry s name js =
  pointer_defaults := "";
  let prevented = match eval ?entry s ~name js with
    | Some r when r.ok && String.length r.value > 1 && (r.value.[0] = '0' || r.value.[0] = '1') ->
      pointer_defaults := String.sub r.value 1 (String.length r.value - 1);
      r.value.[0] = '1'
    | Some r when r.ok -> r.value = "1"
    | Some r -> s.log (Printf.sprintf "%s: %s" name (List.hd (String.split_on_char '\n' r.value))); false
    | None -> s.log (name ^ ": no answer"); false in
  refresh_group s;
  prevented

(* an audio's native controls clicked: the element's own steps (the
   prelude's __mediaControl: play(), pause(), muted, currentTime); a
   timer they set (the play event's task, the polls) told, as a
   handler's is *)
let media_control s (n : Dom.node) action frac =
  ignore (eval s ~name:"controls"
            ~entry:"__mediaControl" (Printf.sprintf "[%s, %S, %g]" (js_string (Dom_api.handle s.dom n)) action frac));
  refresh_group s

(* the user's exit from full screen (Escape): the page's document fully
   exited (the prelude's Fullscreen API) *)
let fullscreen_exit s =
  ignore (eval s ~name:"fullscreen" ~entry:"__fsUserExit" "[]");
  refresh_group s

(* the user's Back (-1) or Forward (1) among the document's own session
   history entries (pushState's): a traversal, popstate *)
let user_traverse s n =
  ignore (eval s ~name:"traverse" ~entry:"__userTraverse" (Printf.sprintf "[%d]" n));
  refresh_group s

(* the viewport resized (the window, full screen): the resize steps *)
let resized s =
  ignore (eval s ~name:"resize" ~entry:"__resized" "[]");
  refresh_group s

let target_args s (n : Dom.node option) = match n with
  | Some n -> Printf.sprintf "%S, %S, %S" (Dom_api.handle s.dom n) (Dom_api.type_tag n) (Dom_api.node_name n)
  | None -> "\"\", \"\", \"\""

let pointer s ~kind n ~x ~y ~button ~buttons ~detail ~mods =
  if kind = "down" then (s.dom.activation <- Unix.gettimeofday (); s.dom.ever_active <- true);
  input_eval s ("pointer" ^ kind) ~entry:"__pointer" (Printf.sprintf "[%S, %s, %d, %d, %d, %d, %d, %S]" kind (target_args s n) x y button buttons detail mods)

(* [late]: the page scrolled already (its scripts were busy) *)
let wheel ?(late = false) s n ~x ~y ~dx ~dy ~mods =
  input_eval s "wheel" ~entry:"__wheel" (Printf.sprintf "[%s, %d, %d, %d, %d, %S, %b]" (target_args s n) x y dx dy mods late)

(* a key as the toolkit has it (its text: UTF-8, a control character, a
   VT100 sequence) as UI Events' key, code, keyCode and modifiers (s c a) *)
let dom_key k =
  let n = String.length k in
  let named = function
    | 'A' -> Some ("ArrowUp", "ArrowUp", 38) | 'B' -> Some ("ArrowDown", "ArrowDown", 40)
    | 'C' -> Some ("ArrowRight", "ArrowRight", 39) | 'D' -> Some ("ArrowLeft", "ArrowLeft", 37)
    | 'H' -> Some ("Home", "Home", 36) | 'F' -> Some ("End", "End", 35)
    | 'P' -> Some ("F1", "F1", 112) | 'Q' -> Some ("F2", "F2", 113) | 'R' -> Some ("F3", "F3", 114) | 'S' -> Some ("F4", "F4", 115)
    | _ -> None in
  let tilde = function
    | "1" | "7" -> Some ("Home", "Home", 36) | "4" | "8" -> Some ("End", "End", 35) | "2" -> Some ("Insert", "Insert", 45)
    | "3" -> Some ("Delete", "Delete", 46) | "5" -> Some ("PageUp", "PageUp", 33) | "6" -> Some ("PageDown", "PageDown", 34)
    | "11" -> Some ("F1", "F1", 112) | "12" -> Some ("F2", "F2", 113) | "13" -> Some ("F3", "F3", 114) | "14" -> Some ("F4", "F4", 115)
    | "15" -> Some ("F5", "F5", 116) | "17" -> Some ("F6", "F6", 117) | "18" -> Some ("F7", "F7", 118) | "19" -> Some ("F8", "F8", 119)
    | "20" -> Some ("F9", "F9", 120) | "21" -> Some ("F10", "F10", 121) | "23" -> Some ("F11", "F11", 122) | "24" -> Some ("F12", "F12", 123)
    | _ -> None in
  (* xterm's modifier parameter: 1 + shift 1, alt 2, ctrl 4 *)
  let mods_of p = match int_of_string_opt p with
    | Some m when m > 1 -> let b = m - 1 in (if b land 1 <> 0 then "s" else "") ^ (if b land 4 <> 0 then "c" else "") ^ (if b land 2 <> 0 then "a" else "")
    | _ -> "" in
  let char_key c mods =
    let lc = String.lowercase_ascii c in
    if String.length c = 1 && c.[0] >= 'a' && c.[0] <= 'z' then Some (c, "Key" ^ String.uppercase_ascii c, Char.code c.[0] - 32, mods)
    else if String.length c = 1 && c.[0] >= 'A' && c.[0] <= 'Z' then Some (c, "Key" ^ c, Char.code c.[0], "s" ^ mods)
    else if String.length c = 1 && c.[0] >= '0' && c.[0] <= '9' then Some (c, "Digit" ^ c, Char.code c.[0], mods)
    else if c = " " then Some (" ", "Space", 32, mods)
    else Some (c, "", (if lc = c then 0 else 0), mods) in
  match k with
  | "\r" | "\n" -> Some ("Enter", "Enter", 13, "")
  | "\t" -> Some ("Tab", "Tab", 9, "")
  | "\027[Z" -> Some ("Tab", "Tab", 9, "s")
  | "\027" -> Some ("Escape", "Escape", 27, "")
  | "\127" | "\b" -> Some ("Backspace", "Backspace", 8, "")
  | _ when n = 3 && k.[0] = '\027' && (k.[1] = '[' || k.[1] = 'O') ->
    Option.map (fun (a, b, c) -> (a, b, c, "")) (named k.[2])
  | _ when n >= 4 && k.[0] = '\027' && k.[1] = '[' && k.[n - 1] = '~' ->
    (match String.split_on_char ';' (String.sub k 2 (n - 3)) with
     | [ num ] -> Option.map (fun (a, b, c) -> (a, b, c, "")) (tilde num)
     | [ num; m ] -> Option.map (fun (a, b, c) -> (a, b, c, mods_of m)) (tilde num)
     | _ -> None)
  (* (a character with its modifiers, CSI u: Ctrl-+ ESC [ 43 ; 5 u) *)
  | _ when n >= 6 && k.[0] = '\027' && k.[1] = '[' && k.[n - 1] = 'u' ->
    (match String.split_on_char ';' (String.sub k 2 (n - 3)) with
     | [ code; m ] ->
       (match int_of_string_opt code with
        | Some c when c >= 32 && c < 127 ->
          Option.map (fun (a, b, kc, md) -> (a, b, kc, md ^ mods_of m)) (char_key (String.make 1 (Char.chr c)) "")
        | _ -> None)
     | _ -> None)
  | _ when n >= 6 && k.[0] = '\027' && k.[1] = '[' && String.contains k ';' ->
    (match String.split_on_char ';' (String.sub k 2 (n - 3)) with
     | [ _; m ] -> Option.map (fun (a, b, c) -> (a, b, c, mods_of m)) (named k.[n - 1])
     | _ -> None)
  | _ when n = 2 && k.[0] = '\027' -> char_key (String.make 1 k.[1]) "a"
  | _ when n = 1 && Char.code k.[0] >= 1 && Char.code k.[0] <= 26 ->
    let c = Char.chr (Char.code k.[0] + 96) in
    Some (String.make 1 c, "Key" ^ String.make 1 (Char.uppercase_ascii c), Char.code k.[0] + 64, "c")
  | _ when n >= 1 && Char.code k.[0] >= 32 && k.[0] <> '\127' -> char_key k ""
  | _ -> None

let key s ~kind k ~repeat =
  match dom_key k with
  | None -> false
  | Some (key, code, kc, mods) ->
    if kind = "down" && key <> "Escape" then (s.dom.activation <- Unix.gettimeofday (); s.dom.ever_active <- true);
    input_eval s ("key" ^ kind) ~entry:"__key" (Printf.sprintf "[%S, %s, %s, %d, %S, %b]" kind (Dom_api.json_string key) (Dom_api.json_string code) kc mods repeat)

(* a CSS animation's event (CSS Animations 3: animationstart, iteration,
   end) on its element *)
let animation_event ?pseudo s (n : Dom.node) typ name elapsed =
  let h = Dom_api.handle s.dom n in
  let pe = match pseudo with Some w -> "::" ^ w | None -> "" in
  ignore (eval s ~name:typ ~entry:"__animationEvent" (Printf.sprintf "[%S, %S, %S, %g, %S]" h typ name elapsed pe));
  refresh_pending s

(* the timers due within [ms] *)
(* the window, from the pages' threads: it is to look at the pages again,
   at its own pace (their changes to show, messages to carry), or at once
   ([now]: the tree it waited for is free, a layout is made). Set by it *)
let window_wake : (now:bool -> unit) ref = ref (fun ~now:_ -> ())
(* the window found the tree taken: the next to have it *)
let window_wants = Atomic.make false
(* how often it shows the pages' changes, seconds: the animation frames' *)
let frame_pace = ref 0.016

let tick s =
  (* a run's worth at a time (jsd limits each run), while some are due,
     for 200 ms at most: the tree is held meanwhile, and the window (its
     frames' sheets, the input) must have it too; those still due wait for
     the next tick (a 10 ms interval whose callback is slow is always due:
     CryptPad's require-css polling for a sheet that only the window,
     given the tree, fetches) *)
  let t0 = Unix.gettimeofday () in
  let rec go i =
    match eval s ~name:"timers" ~entry:"__runTimers" (Printf.sprintf "[%.1f]" (!frame_pace *. 1000.)) with
    | Some r when r.ok ->
      (match timers_told s r.value with
       | Some due ->
         if due > 0 && i < 100 && Unix.gettimeofday () -. t0 < (if Atomic.get window_wants then 0.02 else 0.2) then go (i + 1)
         (* (its agent's other windows: a timer may have queued tasks there) *)
         else refresh_agent s
       | _ -> refresh_pending s)
    | _ -> refresh_pending s in
  go 0

(* messages between a page and its workers (the tree held): the page's to
   each worker (kept while it starts), a worker's to its page (a message
   event on its Worker object) *)

(* MessagePorts that crossed contexts, by global id: their context now *)
(* (None: its context closed; what is sent to it is dropped, and the page
   not kept for it) *)
let ports : (string, session option) Hashtbl.t = Hashtbl.create 16

let claim_port s gid = Mutex.protect lock (fun () -> Hashtbl.replace ports gid (Some s))

let route s =
  (* storage events: to every other window of the area (localStorage: of
     the origin; sessionStorage: of the origin in the tab); none for an
     opaque origin's (no other is its origin) *)
  if List.exists (fun (t, _, _) -> String.starts_with ~prefix:"storage:" t) s.dom.outbox then begin
    let changes, rest = List.partition (fun (t, _, _) -> String.starts_with ~prefix:"storage:" t) s.dom.outbox in
    s.dom.outbox <- rest;
    if s.origin <> "null" then begin
      let others kind = Mutex.protect lock (fun () ->
          Hashtbl.fold (fun _ o acc ->
              if o != s && not o.closed && Option.is_none o.owner && o.origin = s.origin && (kind = "local" || o.tab = s.tab)
              then o :: acc else acc) live []) in
      List.iter (fun (t, data, _) ->
          let kind = String.sub t 8 (String.length t - 8) in
          List.iter (fun o -> deliver s o (fun () ->
              ignore (eval o ~name:"storage" ~entry:"__storageEvent" (Printf.sprintf "[%s, %s]" (js_string kind) data));
              refresh_pending o)) (others kind)) (List.rev changes)
    end
  end;
  (* BroadcastChannel: to every other context of the same origin *)
  if List.exists (fun (t, _, _) -> String.starts_with ~prefix:"bc:" t) s.dom.outbox then begin
    let bcs, rest = List.partition (fun (t, _, _) -> String.starts_with ~prefix:"bc:" t) s.dom.outbox in
    s.dom.outbox <- rest;
    let others = Mutex.protect lock (fun () ->
        Hashtbl.fold (fun _ o acc -> if o != s && not o.closed && o.origin = s.origin then o :: acc else acc) live []) in
    List.iter (fun (t, data, _) ->
        let name = String.sub t 3 (String.length t - 3) in
        List.iter (fun o -> deliver s o (fun () ->
            ignore (eval o ~name:"broadcast" ~entry:"__broadcast" (Printf.sprintf "[%s, %s, %s]" (js_string name) (js_string data) (js_string s.origin)));
            refresh_pending o)) others) (List.rev bcs)
  end;
  (* messages for ports: to their context (kept until one claims the port) *)
  if List.exists (fun (t, _, _) -> String.starts_with ~prefix:"port:" t) s.dom.outbox then begin
    let to_ports, rest = List.partition (fun (t, _, _) -> String.starts_with ~prefix:"port:" t) s.dom.outbox in
    let kept = ref [] in
    List.iter (fun ((t, data, _) as m) ->
        let gid = String.sub t 5 (String.length t - 5) in
        match Mutex.protect lock (fun () -> Hashtbl.find_opt ports gid) with
        | Some (Some o) when not o.closed ->
          deliver s o (fun () ->
              ignore (eval o ~name:"port" ~entry:"__portMessage" (Printf.sprintf "[%s, %s]" (js_string gid) (js_string data)));
              refresh_pending o)
        | Some _ -> ()
        | None -> kept := m :: !kept) (List.rev to_ports);
    s.dom.outbox <- List.rev !kept @ rest
  end;
  if s.dom.outbox <> [] then begin
    let to_workers, rest = List.partition (fun (t, _, _) -> String.starts_with ~prefix:"worker:" t) s.dom.outbox in
    let kept = ref [] in
    List.iter (fun ((t, data, _) as m) ->
        match Hashtbl.find_opt s.workers (String.sub t 7 (String.length t - 7)) with
        | Some (Some w) when not w.closed -> message w ~data ~origin:"" ~source:"parent"
        | Some None -> kept := m :: !kept
        | _ -> ()) (List.rev to_workers);
    let rest = !kept @ rest in
    match s.owner with
    | Some (o, id) when not o.closed ->
      let up, rest = List.partition (fun (t, _, _) -> t = "parent") rest in
      s.dom.outbox <- rest;
      List.iter (fun (_, data, _) ->
          ignore (eval o ~name:"worker" ~entry:"__workerMessage" (Printf.sprintf "[%s, %s]" (js_string id) (js_string data)));
          refresh_pending o) (List.rev up)
    | _ -> s.dom.outbox <- rest
  end

(* the window's call, made by the page's thread (start): the window
   never waits for jsd, which a frame's long script may hold *)

(* a request's answer in: its page's poll, at once *)
let answer_wakes s =
  s.dom.fetched <- (fun id ->
      if s.waker <> None then post s (fun () ->
          match eval s ~name:"fetched" ~entry:"__fetched" (Printf.sprintf "[%d]" id) with
          | Some r when r.ok -> ignore (timers_told s r.value)
          | _ -> ()))

(* the page's thread, while it is shown: it waits until its next timer is
   due, or it is woken (the window's call, a timer set meanwhile by an
   event's handler, a message, a request's answer), then does what there
   is, the tree held. (Woken once a second besides, whatever comes) *)
let start s =
  ignore (Thread.create (fun () -> Loader.name_thread "page loop";
      let w = Waker.create () in
      s.waker <- Some w;
      answer_wakes s;
      let due () = s.posted <> [] || s.dom.outbox <> [] || s.next_due <= Unix.gettimeofday () in
      while not s.closed do
        (* (asleep before it looks: what comes from then on wakes it. A
           message kept, its worker starting, its window not told yet: soon) *)
        s.asleep <- infinity;
        let now = Unix.gettimeofday () in
        let until = if s.posted <> [] then now else Float.min s.next_due (now +. if s.dom.outbox <> [] then 0.05 else 1.) in
        if until > now then (s.asleep <- until; ignore (Waker.wait w (until -. now)));
        s.asleep <- neg_infinity;
        if not s.closed && due () then begin
          with_page s.tab (fun () ->
              if not s.closed then begin
                List.iter (fun f -> try f () with e -> s.log ("posted: " ^ Printexc.to_string e)) (take_posted s);
                if s.next_due <= Unix.gettimeofday () then tick s;
                route s
              end);
          if Atomic.get window_wants then begin
            (* (the window waits for the tree: its turn first, scripts
               always due would keep it from it) *)
            !window_wake ~now:true;
            let t1 = Unix.gettimeofday () +. 0.03 in
            while Atomic.get window_wants && Unix.gettimeofday () < t1 do Thread.delay 0.002 done
          end
          else if s.dom.changed || s.dom.outbox <> [] || s.want_scroll <> None || s.dom.navigation <> None then !window_wake ~now:false
        end
      done;
      s.waker <- None;
      Waker.free w) ())

(* the scripts changed the tree since asked last *)
let changed s = let c = s.dom.changed in s.dom.changed <- false; c

(* contexts destroyed by a few threads, in turn, not each by a thread of
   its own: a closed page's twenty-odd frames, all at once, filled jsd's
   queue of connections (the kernel's ten) and kept it full, each asking
   again a tenth of a second later (Js.destroy, busy); the next page's
   Js.create found jsd busy for 3 s, and its load ended there, its tab
   loading for good (npr.org left: mynos-uhtt) *)
let destroying : Js.context Queue.t = Queue.create ()
let destroyers = ref 0
let max_destroyers = 4
let destroy_later cx =
  let more = Mutex.protect lock (fun () ->
      Queue.push cx destroying;
      !destroyers < max_destroyers && (incr destroyers; true)) in
  if more then Loader.spawn "js destroy" (fun () ->
      let rec next () =
        match Mutex.protect lock (fun () ->
            match Queue.take_opt destroying with
            | None -> decr destroyers; None
            | c -> c) with
        | Some c -> (try Js.destroy c with _ -> ()); next ()
        | None -> () in
      next ())

let rec close s =
  if not s.closed then begin
    s.closed <- true;
    wake s;
    (* its workers end with it *)
    Hashtbl.iter (fun _ w -> Option.iter close w) s.workers;
    Hashtbl.reset s.workers;
    (* out of the tables first: a call of its running script fails at once
       ("no such page": jsd then ends the run); its context destroyed by
       the destroyers' threads (destroy_later: jsd serves a runtime's calls
       in turn, it may be busy with this very context's run, which the
       caller must not wait for) *)
    s.dom.gone <- true;
    Dom_api.disown s.dom;
    s.dom.media_end ();
    Mutex.protect lock (fun () ->
        Hashtbl.filter_map_inplace (fun _ o -> match o with Some x when x == s -> Some None | _ -> Some o) ports);
    Mutex.protect lock (fun () -> Hashtbl.remove sessions s.sid; Hashtbl.remove live s.sid; Hashtbl.remove progresses s.sid);
    if s.cx.Js.id >= 0 then destroy_later s.cx
  end

(* a dedicated worker (the HTML Standard): its script (fetched, or given:
   a blob's) in a context of its own, its global a worker's (no window, no
   document), its timers in a thread of its own; its messages carried by
   [route]. Started in a thread: the page has its id at once *)
let workers_made = ref 0

(* the prelude's texts, which a parent's script runs in a new realm *)
let prelude_texts () = [ Js_prelude.url_polyfill; Js_prelude.source; Js_webaudio.source; Js_webrtc.source ]

(* a realm's context, told by its parent's script *)
let set_realm_cx (cx : Js.context) sid id =
  match Option.bind (int_of_string_opt sid) (fun i -> Mutex.protect lock (fun () -> Hashtbl.find_opt live i)),
        int_of_string_opt id with
  (* (its prelude ran before the parent's script told it: its runs get the
     epoch, as the parent's, whose kept reads it shares) *)
  | Some s, Some id -> s.cx <- { s.cx with Js.id }; s.ready <- true; s.rc_on <- true
  (* (closed meanwhile: nobody else knows the context; mynos-lqqb) *)
  | None, Some id -> destroy_later { cx with Js.id }
  | _ -> ()

let progress_of (s : session) = Mutex.protect lock (fun () -> Hashtbl.find_opt progresses s.sid)

(* a same-origin frame's about:blank document (the HTML Standard's initial
   one, there as soon as the iframe is): a session of its own, its realm
   in the parent's runtime (made by the parent's script, jsd's __realm),
   its context set when told *)
let realm_session ~(parent : session) ~url ~width ~height doc =
  let ah = { pre = Hashtbl.create 2; pre_lock = Mutex.create (); progress = progress_of parent } in
  let t = Dom_api.create ~cookies:parent.dom.cookies ~fetch:(fetch_for ~ah ~page:url ~log:parent.log)
      ~prefetch:(prefetch_for ah ~page:url) ~ready:(ready_for ah ~page:url) ~clock:Unix.gettimeofday doc in
  t.websocket <- Websocket.call ~origin:(origin url);
  Media_element.wire t ~page:url;
  t.prefetch_module <- prefetch_module_for ah ~page:url;
  (* a realm of its parent's runtime: their handles shared *)
  t.runtime_nodes <- parent.dom.runtime_nodes;
  let sid = Mutex.protect lock (fun () -> incr next_sid; Hashtbl.replace sessions !next_sid t;
                                     Option.iter (Hashtbl.replace progresses !next_sid) ah.progress; !next_sid) in
  let layout () =
    let styles = Style.compute ~width ~height [] doc in
    (Layout.layout ~width ~height styles doc, styles) in
  (* no context until the parent's script tells it: -1, never destroyed *)
  let s = { cx = { parent.cx with Js.id = -1 }; dom = t; sid; pending = 0; next_due = infinity; waker = None; asleep = neg_infinity; log = parent.log; out = Buffer.create 64; layout; laid = None; laid_scrolled = None; run_start = 0.; resample = ignore;
            scroll = (0, 0); view = (width, height); want_scroll = None; scroll_moved = false; shown = false; closed = false; rc_on = false;
            workers = Hashtbl.create 1; owner = None; origin = parent.origin; tab = parent.tab; realm_of = parent.cx.Js.id; posted = []; asyncs = []; styles = None; fresh = (fun () -> 0); laid_fresh = 0; laid_ins = -1; ready = false } in
  t.geometry <- geometry_of s;
  t.layout_stamp <- (fun () -> let x, y = s.scroll in Printf.sprintf "%d %d %d %d" t.version (s.fresh ()) x y);
  t.claim_port <- claim_port s;
  t.storage <- storage_for t ~kind:"local" local_areas parent.origin;
  t.session_storage <- storage_for t ~kind:"session" session_areas (parent.tab, parent.origin);
  t.spawn <- Loader.spawn "dom task"; t.sleep <- Thread.delay;
  t.event_stream <- event_stream_for ~mine:(Some parent.origin) ~page:url ~log:parent.log;
  t.set_realm_cx <- set_realm_cx parent.cx;
  t.prelude <- prelude_texts;
  Mutex.protect lock (fun () -> Hashtbl.replace live sid s);
  s

let rec spawn_worker owner url code =
  incr workers_made;
  let id = string_of_int !workers_made in
  Hashtbl.replace owner.workers id None;
  let fail why =
    with_page owner.tab (fun () ->
        Hashtbl.remove owner.workers id;
        if not owner.closed then
          ignore (eval owner ~name:"worker" ~entry:"__workerError" (Printf.sprintf "[%s, %s]" (js_string id) (js_string why)))) in
  ignore (Thread.create (fun () -> Loader.name_thread "web worker";
      let code = if code <> "" then Some code
        else match script_request url with
          | a when a.Loader.a_status >= 200 && a.a_status < 300 ->
            let ct = Option.value (List.assoc_opt "content-type" a.a_headers) ~default:"" in
            Some (snd (Encoding.to_utf8 ?transport:(Encoding.charset_of_content_type ct) a.a_body))
          | _ -> None
          | exception _ -> None in
      match code, (try Some (Js.connect ()) with _ -> None) with
      | None, _ -> fail ("the worker's script could not be fetched: " ^ url)
      | _, None -> fail "no jsd"
      | Some code, Some js ->
        let ah = { pre = Hashtbl.create 2; pre_lock = Mutex.create (); progress = progress_of owner } in
        let t = Dom_api.create ~fetch:(fetch_for ~ah ~page:url ~log:owner.log) ~prefetch:(prefetch_for ah ~page:url)
            ~ready:(ready_for ah ~page:url) ~clock:Unix.gettimeofday (Html.parse "") in
        t.spawn <- Loader.spawn "dom task"; t.sleep <- Thread.delay;
        t.event_stream <- event_stream_for ~mine:None ~page:url ~log:owner.log;
        t.websocket <- Websocket.call ~origin:(origin url);
        Media_element.wire t ~page:url;
        t.prefetch_module <- prefetch_module_for ah ~page:url;
        let sid = Mutex.protect lock (fun () -> incr next_sid; Hashtbl.replace sessions !next_sid t;
                                     Option.iter (Hashtbl.replace progresses !next_sid) ah.progress; !next_sid) in
        let cx = Js.create ~js ~dom:(Lazy.force service) () in
        let w = { cx; dom = t; sid; pending = 0; next_due = infinity; waker = None; asleep = neg_infinity; log = owner.log; out = Buffer.create 64; layout = owner.layout;
                  laid = None; laid_scrolled = None; run_start = 0.; resample = ignore; scroll = (0, 0); view = (0, 0); want_scroll = None; scroll_moved = false; shown = true; closed = false; rc_on = false;
                  workers = Hashtbl.create 1; owner = Some (owner, id); origin = origin url; tab = owner.tab; realm_of = -1; posted = []; asyncs = []; styles = None; fresh = (fun () -> 0); laid_fresh = 0; laid_ins = -1; ready = true } in
        t.start_worker <- spawn_worker w;
        t.end_worker <- end_worker w;
        t.claim_port <- claim_port w;
        with_page w.tab (fun () ->
            if owner.closed then close w
            else begin
              ignore (eval w ~name:"url.js" Js_prelude.url_polyfill);
              ignore (eval w ~name:"prelude.js" Js_prelude.source);
              ignore (eval w ~name:"init" ~entry:"__initWorker" (Printf.sprintf "[%s, %d]" (js_string url) sid));
              (* (live, for BroadcastChannel and ports, once it has its prelude) *)
              Mutex.protect lock (fun () -> Hashtbl.replace live sid w);
              (match eval w ~name:url code with
               | Some r when not r.ok ->
                 ignore (eval owner ~name:"worker" ~entry:"__workerError" (Printf.sprintf "[%s, %s]" (js_string id)
                                                      (js_string (List.hd (String.split_on_char '\n' r.value)))))
               | _ -> ());
              Hashtbl.replace owner.workers id (Some w);
              refresh_pending w
            end);
        if not w.closed then start w) ());
  id

(* terminate() (an id), or a worker's own close() ("self") *)
and end_worker s id =
  if id = "self" then begin
    (* the worker's own close(): asked by its running script, which goes
       on to its end; the worker ends after it (the tree held: no script
       of it runs then), its messages for its page delivered first *)
    match s.owner with
    | Some (o, i) ->
      close_later s ~first:(fun () -> (try route s with _ -> ()); Hashtbl.remove o.workers i)
    | None -> ()
  end
  else match Hashtbl.find_opt s.workers id with
    (* terminate(): the worker gets nothing more at once (out of its
       owner's table), its context destroyed once the calling script is
       done (jsd serves one script at a time: destroying it from inside a
       call of the page's script would wait for that script) *)
    | Some w -> Hashtbl.remove s.workers id; Option.iter (fun w -> close_later w ~first:ignore) w
    | None -> ()

(* a worker ended from inside a script's call: after it, the tree held *)
and close_later w ~first =
  Loader.spawn "worker close" (fun () -> with_page w.tab (fun () -> if not w.closed then (first (); close w)))

(* the page's scripts run; [fetch] gives a script's text by its URL *)
let run ?progress ?(framed = false) ?(tab = 0) ?parent ?(agent = fun _ -> None) ?(sandbox = []) ?(around = fun f -> f ()) ?(shown = fun () -> ()) ?(on_session = fun _ -> ())
    ?(scroll_of = fun _ -> (0, 0)) ?(anchor_scrolled = fun _ _ _ -> ())
    ?parser ?(parsed = fun () -> ()) ~(log : string -> unit) ~url ~base ~width ~height ~(fetch : string -> string option)
    ?async_source
    ?(cookies_get = fun _ -> "") ?(cookies_set = fun _ _ -> ()) ~(sheets : unit -> Style.sheet list) (doc : Dom.node) =
  let trace fmt = Printf.ksprintf log fmt in
  let t0 = Unix.gettimeofday () in
  let ran = ref 0 and failed = ref 0 in
  (* the session: made at the first script (none: no jsd, scripts off) *)
  let made = ref None and tried = ref false in
  (* (the session's runs without [around]: by its own thread, which holds
     the tree already, an async script's) *)
  let bare = ref None in
  let setup () =
    if !tried then !made
    else begin
      tried := true;
      (* (a sandboxed document without allow-scripts: scripting disabled) *)
      if not enabled || List.mem "scripts" sandbox then None
      else match Js.connect () with
    | exception _ -> trace "scripts: no jsd"; None
    | js ->
      let name = Lazy.force service in
      let ah = { pre = Hashtbl.create 8; pre_lock = Mutex.create (); progress } in
      (* a same-origin frame (its parent's origin, an about:blank's or a
         srcdoc's too): a realm in its parent's runtime, the HTML Standard's
         similar-origin window agent, so that each reaches the other's
         window; else a context of its own. A sandboxed document without
         allow-same-origin: an opaque origin, "null", no one's *)
      let my_origin = match parent with
        | _ when List.mem "origin" sandbox -> "null"
        | Some ((ps : session), _) when url = "about:blank" || url = "about:srcdoc" -> ps.origin
        | _ -> origin url in
      let t = Dom_api.create ~cookies:((fun () -> cookies_get url), cookies_set url) ~fetch:(fetch_for ~ah ~mine:my_origin ~page:url ~log)
          ~prefetch:(prefetch_for ah ~page:url) ~ready:(ready_for ah ~page:url) ~clock:Unix.gettimeofday doc in
      t.websocket <- Websocket.call ~origin:my_origin;
      Media_element.wire t ~page:url;
      t.prefetch_module <- prefetch_module_for ah ~page:url;
      Websocket.log := log;
      let sid = Mutex.protect lock (fun () -> incr next_sid; Hashtbl.replace sessions !next_sid t;
                                     Option.iter (Hashtbl.replace progresses !next_sid) ah.progress; !next_sid) in
      t.sandbox <- sandbox;
      let joins (ps : session) =
        (not ps.closed) && ps.cx.Js.id >= 0 && ps.origin = my_origin
        && (String.starts_with ~prefix:"http://" my_origin || String.starts_with ~prefix:"https://" my_origin) in
      let shared = match parent with Some (ps, _) -> joins ps | None -> false in
      (* a frame whose parent is another origin's: a realm in the runtime of
         a page of the tab of its own origin, if one runs (the agent of
         same-origin windows: Gmail's Chat frames, siblings, call each
         other), its parent's window a proxy still *)
      let agent = if shared || not framed then None else Option.bind (agent my_origin) (fun a -> if joins a then Some a else None) in
      let cx, realm_of, frame_h = match parent, agent with
        | Some (ps, el), _ when shared ->
          (match Js.realm ps.cx with
           | cx -> t.runtime_nodes <- ps.dom.runtime_nodes; (cx, ps.cx.Js.id, Dom_api.handle ps.dom el)
           | exception _ -> (Js.create ~js ~dom:name (), -1, ""))
        | _, Some a ->
          (match Js.realm a.cx with
           | cx -> t.runtime_nodes <- a.dom.runtime_nodes; trace "scripts: in the agent of %s" a.origin; (cx, -1, "")
           | exception _ -> (Js.create ~js ~dom:name (), -1, ""))
        | _ -> (Js.create ~js ~dom:name (), -1, "") in
      (* while loading: a layout of its own (no picture sizes yet); the
         window gives it its own when the page is shown. Incremental, as the
         window's (mynos-ea9s: a script's geometry or style read after a
         change cost a whole cascade and layout, 230-520 ms on YouTube):
         the scripts' changes alone restyled (Dom_api's dirt), the rest
         kept; all of it when the sheets changed, a parser inserted nodes
         into a document, or a change of all; no restyle when the tree did
         not change; the changed nodes kept until the next layout, whose
         cache lays out again only what they touch. Its own styles for a
         style read: no layout. *)
      let lcache = Layout.new_cache () in
      let styled = ref None in    (* (sheets, styles, version, parsers' insertions) *)
      let changed_since = ref (Some (Hashtbl.create 16)) in    (* since the layout; None: all *)
      let resampled = ref false in    (* (running animations to compute again: freshen) *)
      let restyle () =
        let sheets = sheets () in
        let ins = Atomic.get Treebuilder.document_insertions in
        let same_sheets sh = List.length sh = List.length sheets && List.for_all2 ( == ) sh sheets in
        match !styled with
        | Some (sh, st, v, i) when v = t.version && i = ins && same_sheets sh && not !resampled -> st
        | before ->
          resampled := false;
          let dirt = Dom_api.take_dirt t in
          t.loading_restyled <- true;
          let prev = match before, dirt with
            | Some (sh, ps, _, i), Some (roots, checks, changes) when i = ins && same_sheets sh ->
              (* (running CSS animations: theirs too, as the window's) *)
              List.iter (fun (n : Dom.node) -> Hashtbl.replace roots n.id n) (Style.running_animations doc);
              Some (ps, roots, checks, changes)
            | _ -> None in
          let c0 = Unix.gettimeofday () in
          let st = Style.compute ?prev ~width ~height sheets doc in
          (* (ARIADNE_SLOW_CALLS: how, and what it cost) *)
          if Dom_api.slow_calls_ms >= 0. then begin
            let why = match before, dirt with
              | None, _ -> "the first" | _, None -> "a change of all (" ^ !Dom_api.all_by ^ ")"
              | Some (sh, _, _, i), _ ->
                String.concat ", " (List.filter_map (fun (c, w) -> if c then Some w else None)
                  [ i <> ins, Printf.sprintf "a parser inserted %d nodes" (ins - i); not (same_sheets sh), "other sheets" ]) in
            let kept, computed = !Style.last_counts in
            !Dom_api.slow_call_log (Printf.sprintf "loading restyle %s: %.0f ms (%d kept, %d computed; %s)"
                                      (if prev <> None then "of the changes" else "of all: " ^ why)
                                      ((Unix.gettimeofday () -. c0) *. 1000.) kept computed !Style.last_profile)
          end;
          (match prev, !changed_since with
           | Some (_, roots, checks, changes), Some c ->
             List.iter (fun tb -> Hashtbl.iter (fun id _ -> Hashtbl.replace c id ()) tb) [ roots; checks ];
             Hashtbl.iter (fun id _ -> Hashtbl.replace c id ()) changes
           | _ -> changed_since := None);
          styled := Some (sheets, st, t.version, ins);
          st in
      (* (the session, once made: its freshness, the window's scrolls while
         loading; an element scrolled, all laid out again: the cache would
         replay its boxes where they were) *)
      let self = ref None and fresh_seen = ref 0 in
      let layout () =
        let styles = restyle () in
        let fresh = match !self with Some s -> s.fresh () | None -> 0 in
        let changed = if fresh <> !fresh_seen then None else !changed_since in
        fresh_seen := fresh;
        changed_since := Some (Hashtbl.create 16);
        let l0 = Unix.gettimeofday () in
        let page = Layout.layout ~cache:lcache ?changed ~scroll_of ~width ~height styles doc in
        (* (scroll anchoring while loading: the scripts' scroll, the window
           not drawing it yet; scroll containers' moved, laid out again
           there; Layout.anchor_adjust) *)
        let page = match !self with
          | Some s ->
            let sx, sy = s.scroll in
            let sy', moved = Layout.anchor_adjust ~doc page styles ~sx ~sy ~vw:width ~vh:height in
            if sy' <> sy then (s.scroll <- (sx, sy'); s.want_scroll <- Some (sx, sy'); s.scroll_moved <- true);
            if moved = [] then page
            else begin
              List.iter (fun ((n : Dom.node), x, y) ->
                  anchor_scrolled n x y;
                  post s (fun () -> element_scrolled ~user:false s n)) moved;
              let page = Layout.layout ~cache:lcache ~scroll_of ~width ~height styles doc in
              ignore (Layout.anchor_adjust ~doc page styles ~sx ~sy:sy' ~vw:width ~vh:height);
              page
            end
          | None -> page in
        if Dom_api.slow_calls_ms >= 0. then
          !Dom_api.slow_call_log (Printf.sprintf "loading layout (%s): %.0f ms"
                                    (match changed with Some c -> Printf.sprintf "%d nodes changed" (Hashtbl.length c) | None -> "all")
                                    ((Unix.gettimeofday () -. l0) *. 1000.));
        (page, styles) in
      let s = { cx; dom = t; sid; pending = 0; next_due = infinity; waker = None; asleep = neg_infinity; log; out = Buffer.create 256; layout; laid = None; laid_scrolled = None;
                run_start = 0.; resample = (fun _ -> resampled := true);
                scroll = (0, 0); view = (width, height); want_scroll = None; scroll_moved = false; shown = false; closed = false; rc_on = false;
                workers = Hashtbl.create 2; owner = None; origin = my_origin; tab; realm_of; posted = []; asyncs = []; styles = Some restyle;
                fresh = (fun () -> 0); laid_fresh = 0; laid_ins = -1; ready = false } in
      self := Some s;
      Mutex.protect lock (fun () -> Hashtbl.replace live sid s);
      t.start_worker <- spawn_worker s;
      t.end_worker <- end_worker s;
      t.claim_port <- claim_port s;
      t.storage <- storage_for t ~kind:"local" local_areas (origin url);
      t.session_storage <- storage_for t ~kind:"session" session_areas (tab, my_origin);
      t.spawn <- Loader.spawn "dom task"; t.sleep <- Thread.delay;
      t.event_stream <- event_stream_for ~mine:(Some my_origin) ~page:url ~log:log;
      t.set_realm_cx <- set_realm_cx cx;
      t.prelude <- prelude_texts;
      on_session s;
      t.geometry <- geometry_of s;
  t.layout_stamp <- (fun () -> let x, y = s.scroll in Printf.sprintf "%d %d %d %d" t.version (s.fresh ()) x y);
      (* each run [around]: the tree held, when the page is shown already *)
      let run_one ~name ?entry code =
        around (fun () -> match eval ?entry s ~name code with Some r when not r.ok -> incr failed | _ -> ()) in
      (* (a realm of another page's runtime, its parent's or its agent's:
         that page's node objects, one object a node in the agent, as
         realms made from a script have them) *)
      (let host = if realm_of >= 0 then realm_of else match agent with Some a -> a.cx.Js.id | None -> -1 in
       if host >= 0 then
         run_one ~name:"realm.js" (Printf.sprintf
           "(() => { const k = __private(\"__sharedObjects\"), w = globalThis[__private(\"__realmGlobal\")](%d);             if (w && w[k]) Object.defineProperty(globalThis, k, { value: w[k], configurable: true, writable: true, enumerable: false }); })()" host));
      run_one ~name:"url.js" Js_prelude.url_polyfill;
      run_one ~name:"prelude.js" Js_prelude.source;
      run_one ~name:"webaudio.js" Js_webaudio.source;
      run_one ~name:"webrtc.js" Js_webrtc.source;
      let quote x = "\"" ^ String.concat "\\\"" (String.split_on_char '"' x) ^ "\"" in
      (* (a frame's browsing context name: its iframe's name, as the HTML
         Standard creates its navigable; window.name gives it) *)
      let frame_name = match parent with Some (_, el) -> Option.value (Dom.attr el "name") ~default:"" | None -> "" in
      let agent_cx = match agent with Some a when realm_of < 0 -> a.cx.Js.id | _ -> -1 in
      run_one ~name:"init" ~entry:"__init" (Printf.sprintf "[%s, %d, %d, %d, %b, %d, %s, %s, %d]" (quote url) width height sid framed
                              realm_of (quote frame_h) (js_string frame_name) agent_cx);
      s.ready <- true;
      (* a developer's probe (ARIADNE_DEBUG): /home/user/ariadne-probe.js, run
         before the page's scripts (it may wrap the APIs they use) *)
      (if Sys.getenv_opt "ARIADNE_DEBUG" <> None then
         match In_channel.with_open_bin "/home/user/ariadne-probe.js" In_channel.input_all with
         | probe -> log "probe: /home/user/ariadne-probe.js"; run_one ~name:"probe" probe
         | exception Sys_error _ -> ());
      made := Some (s, run_one);
      bare := Some (s, fun ~name ?entry code -> match eval ?entry s ~name code with Some r when not r.ok -> incr failed | _ -> ());
      !made
    end in
  let deferred sc = Dom.attr sc "defer" <> None && Dom.attr sc "async" = None
                    && (match Dom.attr sc "src" with Some s -> String.trim s <> "" | None -> false) in
  let rec in_head (n : Dom.node) = match n.parent with
    | Some p -> Dom.is_html p "head" || in_head p
    | None -> false in
  let src_of sc = match Dom.attr sc "src" with Some v when String.trim v <> "" -> Some (String.trim v) | _ -> None in
  let count = ref 0 in
  (* a parser's script run: started, the current script; an ext one's
     writes ignored (the ignore-destructive-writes counter), its load or
     error event *)
  let has_media () =
    let found = ref false in
    Dom.iter (fun n -> if Dom.is_html n "audio" || Dom.is_html n "video" then found := true) doc;
    !found in
  let still_active (p : Treebuilder.p) = match Hashtbl.find_opt Treebuilder.active doc.id with Some q -> q == p | None -> false in
  let aborted () = match parser with Some (p : Treebuilder.p) -> p.aborted | None -> false in
  (* the iframes the parser inserted, their document the initial
     about:blank: their load event, which the HTML Standard fires at their
     insertion ("process the iframe attributes", initialInsertion), before
     the parser's next script runs or its end; the window's for those
     documents not fired again (mynos-3a9g.58) *)
  let parsed_iframes ((s : session), (run_one : name:string -> ?entry:string -> string -> unit)) =
    match s.dom.parsed_iframes with
    | [] -> ()
    | l ->
      s.dom.parsed_iframes <- [];
      List.iter (fun (n : Dom.node) ->
          let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
          if Dom_api.iframe_blank n && root n == doc then begin
            Dom_api.iframe_loaded n.Dom.id;
            run_one ~name:"load" ~entry:"__event"
              (Printf.sprintf "[%S, %S, %S, \"load\", 0, 0]" (Dom_api.handle s.dom n) (Dom_api.type_tag n) (Dom_api.node_name n))
          end) (List.rev l) in
  let execute ?source ((s : session), (run_one : name:string -> ?entry:string -> string -> unit) as sess) sc =
    parsed_iframes sess;
    incr count;
    let hd = js_string (Dom_api.handle s.dom sc) in
    if script_kind sc = `Module then begin
      incr ran;
      let u = match src_of sc with Some src -> js_string (Url.resolve base src) | None -> "null" in
      run_one ~name:"module" ~entry:"__runModuleScript" (Printf.sprintf "[%s, %s]" hd u)
    end else
    let code, name, ext = match src_of sc with
      | Some src -> let u = Url.resolve base src in ((match source with Some f -> f () | None -> fetch u), u, true)
      | None -> (Some (Dom.text_content sc), Printf.sprintf "%s#script%d" url !count, false) in
    match code with
    | Some code ->
      incr ran;
      run_one ~name:"begin" ~entry:"__beginScript" (Printf.sprintf "[%s]" hd);
      if ext then s.dom.ignore_writes <- s.dom.ignore_writes + 1;
      (* (the checkpoint's observers may have opened the document: the
         parser aborted, its script not run) *)
      if not (aborted ()) then run_one ~name code;
      if ext then s.dom.ignore_writes <- max 0 (s.dom.ignore_writes - 1);
      run_one ~name:"end" ~entry:"__endScript" (Printf.sprintf "[%s, %s]" hd (if ext then "\"load\"" else "null"))
    | None ->
      trace "script %s: not fetched" name;
      run_one ~name:"end" ~entry:"__endScript" (Printf.sprintf "[%s, \"error\"]" hd) in
  (* a script's src: whether its fetch is in, its text (Ariadne's fetch
     ahead; else fetched when asked) *)
  let source_of u = match async_source with
    | Some f -> f u
    | None -> ((fun () -> true), (fun () -> fetch u)) in
  (* the parser's async scripts so far (the HTML Standard's "list of
     scripts that will execute as soon as possible"), not run yet: a
     classic one's fetch started when the parser met it *)
  let soon : (Dom.node * (unit -> bool) * (unit -> string option) option) list ref = ref [] in
  let run_ready sess =
    let come, rest = List.partition (fun (_, ready, _) -> ready ()) !soon in
    soon := rest;
    List.iter (fun (sc, _, text) -> execute ?source:text sess sc) come in
  (* a script the parse or the defer list waits for: meanwhile, each async
     one whose fetch is in runs (an async script before a slow defer one) *)
  let wait_then sess ready f =
    while not (ready ()) do run_ready sess; Thread.delay 0.01 done;
    f () in
  let add_async sc = match script_kind sc, src_of sc with
    | `Classic, Some src -> let ready, text = source_of (Url.resolve base src) in soon := !soon @ [ (sc, ready, Some text) ]
    | _ -> soon := !soon @ [ (sc, (fun () -> true), None) ] in
  (match parser with
   | Some (p : Treebuilder.p) ->
     (* the HTML Standard's parser and its scripts (13.2.6.4.8): the parse
        returns at each script's end tag; an inline script runs then, the
        insertion point after it (what it writes parsed there); an ext
        one not async or defer blocks the parse until it ran; async ones run
        after the parse (in order), then the defer ones, in order. The page
        is shown before the first script out of the head (the head's ran
        first, as nothing is painted before them in browsers) *)
     Hashtbl.replace Treebuilder.active doc.id p;
     let defers = ref [] in
     let rec drive () =
       let r = ref Treebuilder.Finished in
       around (fun () -> r := Treebuilder.pump ~budget:4000 p);
       match !r with
       | Treebuilder.Finished | Treebuilder.Suspended -> ()
       | Treebuilder.Yielded -> parsed (); drive ()
       | Treebuilder.Script_end sc ->
         let kind = script_kind sc in
         (if kind = `Module || kind = `Importmap then
            match setup () with
            | Some (s, run_one) ->
              if kind = `Importmap then
                run_one ~name:"importmap" ~entry:"__importMapScript" (Printf.sprintf "[%s]" (js_string (Dom_api.handle s.dom sc)))
              else if Dom.attr sc "async" <> None then add_async sc
              else defers := (sc, (fun () -> true), None) :: !defers
            | None -> ()
          else if kind = `Classic then
            match setup () with
            | Some sess ->
              Treebuilder.save_insertion p;
              Tokenizer.set_insertion p.tok (Some (Tokenizer.pos p.tok));
              p.nesting <- p.nesting + 1;
              (match src_of sc with
               | None -> if not (in_head sc) then shown (); execute sess sc
               | Some _ when Dom.attr sc "async" <> None -> add_async sc
               | Some src when Dom.attr sc "defer" <> None ->
                 let ready, text = source_of (Url.resolve base src) in
                 defers := (sc, ready, Some text) :: !defers
               | Some _ -> p.pending_script <- Some sc);
              p.nesting <- p.nesting - 1;
              Treebuilder.restore_insertion p;
              (* the pending parsing-blocking script (this one, or one its
                 document.write wrote) *)
              while p.pending_script <> None do
                let ps = Option.get p.pending_script in
                p.pending_script <- None;
                if not (in_head ps) then shown ();
                Treebuilder.save_insertion p;
                Tokenizer.set_insertion p.tok (Some (Tokenizer.pos p.tok));
                p.nesting <- p.nesting + 1;
                (match src_of ps with
                 | Some src ->
                   let ready, text = source_of (Url.resolve base src) in
                   wait_then sess ready (fun () -> execute ~source:text sess ps)
                 | None -> execute sess ps);
                p.nesting <- p.nesting - 1;
                Treebuilder.restore_insertion p
              done
            | None -> ());
         parsed (); drive () in
     drive ();
     if still_active p then Hashtbl.remove Treebuilder.active doc.id;
     (* the parse done: the page shown before the defer ones run, as
        browsers paint while those are fetched (the HTML Standard's "the
        end": the event loop spun until each is ready). Without a script
        out of the head it was shown after them all: Bluesky's splash, in
        its HTML, 10 s late behind its three deferred bundles (AArch64) *)
     shown ();
     (* a page without scripts that has media elements: their steps (the
        prelude's) need the session all the same, as their controls do *)
     if !made = None && has_media () then ignore (setup ());
     (match !made with
      | Some ((_, run_one) as sess) ->
        parsed_iframes sess;
        run_one ~name:"parsed" ~entry:"__parseEnded" "[]";
        (* the async ones: run as soon as each is fetched, while the page
           renders (the HTML Standard's "list of scripts that will execute
           as soon as possible"), by its thread; the window posts each once
           its fetch is in (Ariadne's async_tick), the load event after
           them all. A module's fetches its loader's *)
        (* the defer ones, in order, each once fetched (async ones meanwhile) *)
        List.iter (fun (sc, ready, text) -> wait_then sess ready (fun () -> execute ?source:text sess sc)) (List.rev !defers);
        run_ready sess;
        (* (a render-blocking one, blocking=render: run before the page
           renders, as every async one was) *)
        let blocks (sc, _, _) =
          List.mem "render" (String.split_on_char ' ' (String.lowercase_ascii (Option.value (Dom.attr sc "blocking") ~default:""))) in
        let blocking, rest = List.partition blocks !soon in
        soon := rest;
        List.iter (fun (sc, ready, text) -> wait_then sess ready (fun () -> execute ?source:text sess sc)) blocking;
        let s, _ = sess in
        let bare_sess = Option.get !bare in
        s.asyncs <- List.map (fun (sc, ready, text) -> (ready, fun () -> execute ?source:text bare_sess sc)) !soon;
        soon := []
      | None -> ())
   | None ->
     let scripts = ref [] in
     Dom.iter (fun n -> if Dom.is_html n "script" && is_js n then scripts := n :: !scripts) doc;
     let scripts = List.rev !scripts in
     if scripts = [] && has_media () then
       (match setup () with Some (_, run_one) -> run_one ~name:"parsed" ~entry:"__parseEnded" "[]" | None -> ())
     else if scripts <> [] then
       match setup () with
       | Some sess ->
      (* the HTML Standard's order: the parser's scripts as they come (async
         ones in it too: any order is theirs), then the defer ones (a src,
         not async), in order *)
      (* the head's parser-blocking scripts (not async, not defer) come
         before any content: in browsers nothing is painted until they
         ran; then the page is [shown]; then the rest (async ones may run
         at any time: after it) *)
      let blocking sc = Dom.attr sc "async" = None && not (deferred sc) in
      let numbered = List.mapi (fun i sc -> (i, sc)) scripts in
      let head, rest = List.partition (fun (_, sc) -> in_head sc && blocking sc) numbered in
      let first, later = List.partition (fun (_, sc) -> not (deferred sc)) rest in
      let run_script (_, sc) = execute sess sc in
      List.iter run_script head;
      shown ();
      List.iter run_script (first @ later)
       | None -> ());
  match !made with
  | None -> None
  | Some (s, run_one) ->
      run_one ~name:"after" ~entry:"__afterScripts" (Printf.sprintf "[%d]" (List.length s.asyncs));
      (* the timers (and the scripts scripts added): the window's, once the
         page is shown, as browsers do: not before showing it *)
      let pending = ref None in
      around (fun () -> pending := eval s ~name:"timers" ~entry:"__pendingTimers" "[]");
      (match !pending with
       | Some r when r.ok -> ignore (timers_told s r.value)
       | _ -> ());
      (* with scripts on, noscript's content is not shown *)
      around (fun () ->
          let noscripts = ref [] in
          Dom.iter (fun n -> if Dom.is_html n "noscript" then noscripts := n :: !noscripts) doc;
          List.iter Dom.remove !noscripts);
      let ms = (Unix.gettimeofday () -. t0) *. 1000. in
      trace "scripts: %d run, %d failed, %.0f ms%s" !ran !failed ms (if s.dom.changed then ", the page changed" else "");
      let report = { ran = !ran; failed = !failed; console = Buffer.contents s.out; ms; changed = s.dom.changed } in
      s.dom.changed <- false;
      Some (report, s)
