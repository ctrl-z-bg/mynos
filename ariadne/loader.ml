(* Loading a page: about:, file:, http: and https: (through Http, TLS in
   netd). The one module of the engine that does input and output, with
   the window (doc/decisions/browser.md, rule 5). *)

type response = {
  url : string;            (* after redirections, without the fragment *)
  status : string;         (* "200 OK", "a file", or what went wrong *)
  content_type : string;
  body : string;
}

(* the User-Agent: the same in each request and in navigator.userAgent
   (the HTML Standard's); "Mozilla/5.0 (" first, as every browser's *)
let user_agent = "Mozilla/5.0 (MyNOS) Ariadne/0.1"

let escape s =
  let b = Buffer.create (String.length s) in
  String.iter (function
      | '<' -> Buffer.add_string b "&lt;" | '>' -> Buffer.add_string b "&gt;"
      | '&' -> Buffer.add_string b "&amp;" | '"' -> Buffer.add_string b "&quot;"
      | c -> Buffer.add_char b c) s;
  Buffer.contents b

let message title text =
  Printf.sprintf "<title>%s</title><h1>%s</h1><p>%s</p>" (escape title) (escape title) (escape text)

let start_page = {|<title>Ariadne</title>
<h1>Ariadne</h1>
<p>MyNOS's new browser, in OCaml (doc/decisions/browser.md,
BROWSER-TODO.md). It parses pages with the HTML Standard's parser, applies
their CSS and lays them out: blocks and lines, floats, positioning,
flexbox, grid and tables. Pictures, real fonts and JavaScript are still to
come. Type an address above and press Enter.</p>
<h2>Try</h2>
<ul>
<li><a href="about:tests">about:tests</a>: the test pages, built into Ariadne</li>
<li><a href="file:/disk/">file:/disk/</a>: the disk</li>
<li><a href="https://en.wikipedia.org/wiki/Ariadne">https://en.wikipedia.org/wiki/Ariadne</a></li>
<li><a href="https://news.ycombinator.com/">https://news.ycombinator.com/</a></li>
</ul>|}

let tests_page () =
  "<title>Test pages</title><h1>Test pages</h1><ul>"
  ^ String.concat "" (List.map (fun (name, _) ->
      Printf.sprintf "<li><a href=\"about:test/%s\">about:test/%s</a></li>" name name) Pages.pages)
  ^ "</ul>"

let listing dir =
  let names = try Array.to_list (Sys.readdir dir) with Sys_error _ -> [] in
  let names = List.sort compare names in
  let slash = if String.ends_with ~suffix:"/" dir then "" else "/" in
  "<title>" ^ escape dir ^ "</title><h1>" ^ escape dir ^ "</h1><ul>"
  ^ String.concat "" (List.map (fun n ->
      let d = try Sys.is_directory (dir ^ slash ^ n) with Sys_error _ -> false in
      let n = escape n ^ if d then "/" else "" in
      Printf.sprintf "<li><a href=\"%s\">%s</a></li>" n n) names)
  ^ "</ul>"

let html ?(status = "") url body = { url; status; content_type = "text/html"; body }

(* an answer with content: HTTP's 2xx, a file, a data: URL *)
let ok r = String.length r.status > 0
           && (r.status.[0] = '2' || List.mem r.status [ "a file"; "a data URL"; "a test page" ])

(* data:[type][;base64],data (RFC 2397) *)
let base64 s =
  let v c = match c with
    | 'A' .. 'Z' -> Char.code c - 65 | 'a' .. 'z' -> Char.code c - 71 | '0' .. '9' -> Char.code c + 4
    | '+' | '-' -> 62 | '/' | '_' -> 63 | _ -> -1 in
  let b = Buffer.create (String.length s * 3 / 4) in
  let acc = ref 0 and bits = ref 0 in
  String.iter (fun c ->
      let d = v c in
      if d >= 0 then begin
        acc := (!acc lsl 6) lor d; bits := !bits + 6;
        if !bits >= 8 then begin
          bits := !bits - 8;
          Buffer.add_char b (Char.chr ((!acc lsr !bits) land 255))
        end
      end) s;
  Buffer.contents b

let percent_decode s =
  let b = Buffer.create (String.length s) and n = String.length s in
  let hex c = match c with
    | '0' .. '9' -> Char.code c - 48 | 'a' .. 'f' -> Char.code c - 87 | 'A' .. 'F' -> Char.code c - 55 | _ -> -1 in
  let i = ref 0 in
  while !i < n do
    if s.[!i] = '%' && !i + 2 < n && hex s.[!i + 1] >= 0 && hex s.[!i + 2] >= 0 then begin
      Buffer.add_char b (Char.chr (hex s.[!i + 1] * 16 + hex s.[!i + 2])); i := !i + 3
    end else (Buffer.add_char b s.[!i]; incr i)
  done;
  Buffer.contents b

let data_url url =
  let rest = String.sub url 5 (String.length url - 5) in
  match String.index_opt rest ',' with
  | None -> html ~status:"a bad data URL" url (message "Not shown" "A data: URL without a comma.")
  | Some i ->
    let meta = String.lowercase_ascii (String.sub rest 0 i) and data = String.sub rest (i + 1) (String.length rest - i - 1) in
    let is_b64 = String.ends_with ~suffix:";base64" meta in
    let ct = match String.index_opt meta ';' with Some j -> String.sub meta 0 j | None -> meta in
    let body = if is_b64 then base64 (percent_decode data) else percent_decode data in
    { url; status = "a data URL"; content_type = (if ct = "" then "text/plain" else ct); body }

(* ---- cookies: Ariadne's jar (Cookies), kept in a file across runs ---- *)

let cookie_file = match Sys.getenv_opt "ARIADNE_COOKIES" with
  | Some f -> Some f
  | None -> if Sys.file_exists "/disk" then Some "/disk/ariadne-cookies.txt" else None

let cookie_lock = Mutex.create ()
let jar = lazy (
  match cookie_file with
  | Some f when Sys.file_exists f ->
    (try Cookies.of_string (In_channel.with_open_bin f In_channel.input_all) with _ -> Cookies.create ())
  | _ -> Cookies.create ())

let now () = Unix.gettimeofday ()

let save_cookies () =
  match cookie_file with
  | Some f ->
    (try Out_channel.with_open_bin f (fun oc -> output_string oc (Cookies.to_string (Lazy.force jar) ~now:(now ())))
     with Sys_error _ -> ())
  | None -> ()

(* a URL's host, path (without the query), and whether it is https *)
let where url =
  match Http.parse_url url with
  | tls, host, _, path ->
    let path = match String.index_opt path '?' with Some i -> String.sub path 0 i | None -> path in
    Some (host, path, tls)
  | exception Http.Error _ -> None

let cookie_header ?script url =
  match where url with
  | Some (host, path, secure) ->
    Mutex.protect cookie_lock (fun () -> Cookies.header ?script (Lazy.force jar) ~now:(now ()) ~host ~path ~secure)
  | None -> None

let store_cookie url header =
  match where url with
  | Some (host, path, secure) ->
    Mutex.protect cookie_lock (fun () ->
        let j = Lazy.force jar in
        let before = Cookies.to_string j ~now:(now ()) in
        Cookies.set j ~now:(now ()) ~host ~path ~secure_origin:secure header;
        if Cookies.to_string j ~now:(now ()) <> before then save_cookies ())
  | None -> ()

(* document.cookie: the page's cookies (not HttpOnly); one set by a script *)
let script_cookies url = Option.value (cookie_header ~script:true url) ~default:""
let script_set_cookie url header = store_cookie url header

(* [post]: a form's content type and body, sent with POST; a redirect
   after it is followed with GET *)
(* a page's answer: read up to this, shown as far as it came *)
let page_limit = 64 * 1024 * 1024

let load ?post url =
  let rec go ?post url redirects =
    if Url.scheme_of url = Some "data" then data_url url else
    let url, _ = Url.strip_fragment url in
    match Url.scheme_of url with
    | Some "about" ->
      let what = String.sub url 6 (String.length url - 6) in
      (match what with
       | "start" -> html url start_page
       | "blank" -> html url ""
       | "tests" -> html url (tests_page ())
       | w when String.starts_with ~prefix:"test/" w ->
         let name = String.sub w 5 (String.length w - 5) in
         (* a query (a form sent to a test page) does not name another page *)
         let name = match String.index_opt name '?' with Some i -> String.sub name 0 i | None -> name in
         (match List.assoc_opt name Pages.pages with
          | Some p -> html ~status:"a test page" url p
          | None -> html ~status:"not found" url (message "Not found" ("There is no test page " ^ name ^ ".")))
       | _ -> html ~status:"not found" url (message "Not found" ("Ariadne has no page " ^ url ^ ".")))
    | Some "file" ->
      let path = String.sub url 5 (String.length url - 5) in
      let path = if String.starts_with ~prefix:"//" path then String.sub path 2 (String.length path - 2) else path in
      let path = if path = "" then "/" else path in
      if (try Sys.is_directory path with Sys_error _ -> false) then html ~status:"a folder" url (listing path)
      else (match In_channel.with_open_bin path In_channel.input_all with
          | body ->
            let ct = if Filename.check_suffix path ".html" || Filename.check_suffix path ".htm"
              then "text/html" else "text/plain" in
            { url; status = "a file"; content_type = ct; body }
          | exception Sys_error m -> html ~status:m url (message "Cannot open" m))
    | Some ("http" | "https") ->
      let headers = [ "User-Agent", user_agent; "Accept", "text/html,text/plain;q=0.9,*/*;q=0.5" ]
                    @ (match cookie_header url with Some c -> [ "Cookie", c ] | None -> []) in
      (* the cookies an answer sets: kept, a redirect's too *)
      let keep_cookies (r : Http.response) =
        List.iter (fun (k, v) -> if k = "set-cookie" then store_cookie url v) r.headers in
      (match (match post with
           | Some (ctype, body) ->
             Http.request ~meth:"POST" ~timeout:20000 ~max_body:page_limit ~headers:(("Content-Type", ctype) :: headers) ~body url
           | None -> Http.request ~timeout:20000 ~max_body:page_limit ~headers url) with
       | r when r.Http.status >= 300 && r.status < 400 && redirects < 8
                && Http.header "location" r <> None ->
         keep_cookies r;
         go (Url.resolve url (Option.get (Http.header "location" r))) (redirects + 1)
       | r ->
         keep_cookies r;
         { url; status = Printf.sprintf "%d %s" r.status r.reason;
           content_type = Option.value (Http.header "content-type" r) ~default:"";
           body = r.body }
       | exception Http.Error m -> html ~status:m url (message "Not reached" (url ^ ": " ^ m))
       | exception e -> html ~status:"error" url (message "Not reached" (Printexc.to_string e)))
    | Some s -> html ~status:"not shown" url (message "Not shown" ("Ariadne does not open " ^ s ^ ": addresses."))
    | None -> go ?post (Url.of_typed url) redirects in
  go ?post url 0

(* the response as HTML in UTF-8, and the encoding its bytes were in:
   HTML decoded by its byte order mark, the HTTP header's charset, a <meta>
   or a guess (Encoding); text the same way, as preformatted text; anything
   else said in words *)
let document r =
  let ct = String.lowercase_ascii r.content_type in
  let charset = Encoding.charset_of_content_type r.content_type in
  if ct = "" || String.starts_with ~prefix:"text/html" ct || String.starts_with ~prefix:"application/xhtml" ct
  then let e, text = Encoding.to_utf8 ?transport:charset r.body in (text, Encoding.name e)
  else if String.starts_with ~prefix:"text/" ct then
    let e, text = Encoding.to_utf8 ?transport:charset r.body in
    ("<pre>" ^ escape text ^ "</pre>", Encoding.name e)
  else (message "Not a page"
          (Printf.sprintf "This is %s, %d bytes: Ariadne shows only pages for now." r.content_type
             (String.length r.body)), "UTF-8")

(* ---- a script's request (fetch, XMLHttpRequest) ---- *)

(* what is read of a script's answer at most (an answer goes whole to the
   script: a larger one, say WPT's 8 GB, would take all the memory). The
   rest is not read: the body a network error past that *)
let body_limit = 32 * 1024 * 1024

type answer = {
  a_url : string;                        (* after redirections *)
  a_status : int;                        (* 0: no answer (a network error) *)
  a_reason : string;
  a_headers : (string * string) list;    (* names in lower case *)
  a_body : string;
  a_truncated : bool;                    (* the body cut at [body_limit] *)
}

(* any method, headers and body; redirects followed (a 303, or a 301/302
   after POST: then GET); cookies sent and kept when [credentials]. data:,
   about: and file: URLs answer as load does *)
let fetch ?(credentials = true) ~meth ~headers ?body url =
  let rec go meth body url redirects =
    match Url.scheme_of url with
    | Some ("http" | "https") ->
      let headers = headers @ [ "User-Agent", user_agent ]
                    @ (if credentials then match cookie_header url with Some c -> [ "Cookie", c ] | None -> [] else []) in
      (match Http.request ~meth ~headers ?body ~timeout:20000 ~max_body:body_limit url with
       | r ->
         if credentials then List.iter (fun (k, v) -> if k = "set-cookie" then store_cookie url v) r.Http.headers;
         (* the Fetch Standard's HTTP-redirect fetch: at most 20; a Location
            that is not a URL, or not HTTP(S)'s: a network error *)
         let net_error m = { a_url = url; a_status = 0; a_reason = m; a_headers = []; a_body = ""; a_truncated = false } in
         (match r.status, Http.header "location" r with
          | (301 | 302 | 303 | 307 | 308), Some _ when redirects >= 20 -> net_error "too many redirects"
          | (301 | 302 | 303 | 307 | 308), Some loc ->
            let target = Url.resolve url loc in
            (match Url.scheme_of target with
             | Some ("http" | "https") when (match Http.parse_url target with _ -> true | exception _ -> false) ->
               let to_get = r.status = 303 || ((r.status = 301 || r.status = 302) && meth = "POST") in
               go (if to_get then "GET" else meth) (if to_get then None else body) target (redirects + 1)
             | _ -> net_error ("a redirect to " ^ loc ^ ": not an HTTP(S) URL"))
          | _ ->
            { a_url = url; a_status = r.status; a_reason = r.reason; a_headers = r.headers; a_body = r.body;
              a_truncated = r.truncated })
       | exception (Http.Error m) -> { a_url = url; a_status = 0; a_reason = m; a_headers = []; a_body = ""; a_truncated = false }
       | exception e -> { a_url = url; a_status = 0; a_reason = Printexc.to_string e; a_headers = []; a_body = ""; a_truncated = false })
    | _ ->
      let r = load url in
      { a_url = r.url; a_status = (if ok r then 200 else 404); a_reason = r.status;
        a_headers = [ "content-type", r.content_type ]; a_body = r.body; a_truncated = false } in
  go meth body url 0

(* ---- fetching ahead: a request begun in a thread of its own (a page's
   sheets and scripts all at once, as browsers' preload scanners; a
   script's src from when a script puts it in the page), its answer taken
   when it is needed, in the order the standards ask ---- *)
type 'a ahead = { am : Mutex.t; ac : Condition.t; mutable av : ('a, exn) result option }

let ahead f =
  let a = { am = Mutex.create (); ac = Condition.create (); av = None } in
  ignore (Thread.create (fun () ->
      let r = match f () with v -> Ok v | exception e -> Error e in
      Mutex.protect a.am (fun () -> a.av <- Some r; Condition.broadcast a.ac)) ());
  a

let ready a = Mutex.protect a.am (fun () -> a.av <> None)

let await a =
  match Mutex.protect a.am (fun () ->
      while a.av = None do Condition.wait a.ac a.am done;
      Option.get a.av) with
  | Ok v -> v
  | Error e -> raise e

(* ---- a page's progress: the requests it has asked for, and those
   answered (the window's progress bar: got / asked, which goes back when
   the page asks for more) ---- *)
type progress = { mutable asked : int; mutable got : int; plock : Mutex.t }
let new_progress () = { asked = 0; got = 0; plock = Mutex.create () }
let ask p = Mutex.protect p.plock (fun () -> p.asked <- p.asked + 1)
let got p = Mutex.protect p.plock (fun () -> p.got <- p.got + 1)
let counts p = Mutex.protect p.plock (fun () -> (p.got, p.asked))
(* [f] counted: asked now, answered when it returns (or fails) *)
let counted p f = ask p; Fun.protect ~finally:(fun () -> got p) f
(* ... asked now, [f] run later (in a thread) *)
let counted_later p f = ask p; fun () -> Fun.protect ~finally:(fun () -> got p) f
