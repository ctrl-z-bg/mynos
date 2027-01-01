(* Loading a page: about:, file:, http: and https: (through Http, TLS in
   netd). The one module of the engine that does input and output, with
   the window (doc/decisions/browser.md, rule 5). *)

type response = {
  url : string;            (* after redirections, without the fragment *)
  status : string;         (* "200 OK", "a file", or what went wrong *)
  content_type : string;
  body : string;
  headers : (string * string) list;   (* an HTTP answer's (names in lower case) *)
}

(* the User-Agent: the same in each request and in navigator.userAgent
   (the HTML Standard's: the prelude asks for it, userAgent); the owner's
   choice. "Mozilla/5.0 (" first, as every browser's; an "rv:" version
   (2026-12-01: so that CKEditor 4 runs, which takes a browser whose
   navigator.product is "Gecko", as every browser's is, and which has no
   AppleWebKit/ token, for a Gecko, its version from rv:, none being 0:
   too old; CryptPad's pad); Firefox's compatibility tokens, Ariadne/VERSION
   (its version, the owner's: 2026-12-07)
   last (2026-12-03: Google's sign-in refused the browser from its
   request alone, before any script: as Edge carries Chrome's tokens and
   Chrome Safari's). The processor: the system's (uname's) *)
let machine = try Machine.name () with _ -> "x86_64"

(* Ariadne's version: its package's (packages/ariadne/spec, VERSION), on
   its start page, from ariadne --version and in the User-Agent *)
let version = "0.20"
(* (no X11 among its system's tokens, the owner's, 2026-12-07: Google
   named the system of a sign-in Linux from it) *)
let user_agent = Printf.sprintf "Mozilla/5.0 (MyNOS %s; rv:128.0) Gecko/20100101 Firefox/128.0 Ariadne/%s" machine version

(* a request's headers, as the Fetch Standard sets them: Request's *)
type dest = Request.dest = Document | Iframe | Image | Style | Script | Font | Audio | Video | Empty
let fetch_headers = Request.fetch_headers
let origin_of = Request.origin_of

let escape s =
  let b = Buffer.create (String.length s) in
  String.iter (function
      | '<' -> Buffer.add_string b "&lt;" | '>' -> Buffer.add_string b "&gt;"
      | '&' -> Buffer.add_string b "&amp;" | '"' -> Buffer.add_string b "&quot;"
      | c -> Buffer.add_char b c) s;
  Buffer.contents b

let message title text =
  Printf.sprintf "<title>%s</title><h1>%s</h1><p>%s</p>" (escape title) (escape title) (escape text)

let start_page = Printf.sprintf {|<title>Ariadne %s</title>
<h1>Ariadne %s</h1>
<p>MyNOS's web browser, in OCaml (doc/decisions/browser.md,
BROWSER-TODO.md). It parses pages with the HTML Standard's parser, runs
their JavaScript (QuickJS, in jsd), applies their CSS, web fonts too, and
lays them out: blocks and lines, floats, positioning, flexbox, grid and
tables, with their pictures, audio and video. Type an address above and
press Enter.</p>
<h2>Try</h2>
<ul>
<li><a href="about:tests">about:tests</a>: the test pages, built into Ariadne</li>
<li><a href="file:%s/">file:%s/</a>: your files</li>
<li><a href="https://en.wikipedia.org/wiki/Ariadne">https://en.wikipedia.org/wiki/Ariadne</a></li>
<li><a href="https://news.ycombinator.com/">https://news.ycombinator.com/</a></li>
</ul>|} version version Url.home Url.home

(* a private window (ariadne --private, mynos-v4g7): set before anything
   is loaded; its jar starts empty and is never written, its visits are
   not added to the history; its cache and its pages' storage are this
   process's memory, as every window's *)
let private_mode = ref false

(* what a private window keeps and does not, on its start page *)
let private_note () =
  if not !private_mode then ""
  else "<div style=\"background:#EFE7FA;border:1px solid #B9A3DA;padding:4px 12px;margin:8px 0\">"
       ^ "<h2>A private window</h2>"
       ^ "<p>The pages you visit here are not added to the history. The cookies sites set here, "
       ^ "the logins they keep with them, and what they store are forgotten when this window closes; "
       ^ "the sites do not see those of your other windows here.</p>"
       ^ "<p>Your bookmarks, and the files you download, are kept. The sites you visit, and your "
       ^ "network, can still see that you visit them.</p></div>"

(* the start page: the bookmarks first (the last added first, 30 at most),
   then the version's words and the pages to try *)
let start_page () =
  let marks = Places.all_bookmarks () in
  let li u t = Printf.sprintf "<li><a href=\"%s\">%s</a></li>" (escape u) (escape (if t = "" then u else t)) in
  let marks_html =
    if marks = [] then ""
    else "<h2>Bookmarks</h2><ul>" ^ String.concat "" (List.filteri (fun i _ -> i < 30) marks |> List.map (fun b -> li b.Places.burl b.btitle))
         ^ "</ul><p><a href=\"about:bookmarks\">All bookmarks</a> \u{b7} <a href=\"about:history\">History</a></p>" in
  (* (the static page, its title and h1 first) *)
  match String.index_opt start_page '\n' with
  | Some i ->
    let j = try String.index_from start_page (i + 1) '\n' with Not_found -> i in
    String.sub start_page 0 (j + 1) ^ private_note () ^ marks_html ^ String.sub start_page (j + 1) (String.length start_page - j - 1)
    ^ (if marks = [] then "<p><a href=\"about:bookmarks\">Bookmarks</a> \u{b7} <a href=\"about:history\">History</a> (Ctrl-D bookmarks the page shown)</p>" else "")
    ^ (if !private_mode then "" else "<p>Ctrl-Shift-N opens a private window.</p>")
  | None -> marks_html ^ start_page

(* a time as the history shows it: its day, its hour *)
let day_of t = let tm = Unix.localtime t in Printf.sprintf "%04d-%02d-%02d" (tm.Unix.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday
let hour_of t = let tm = Unix.localtime t in Printf.sprintf "%02d:%02d" tm.Unix.tm_hour tm.tm_min

(* the history: the pages visited lately (300), by day, the last first;
   each its title, address, visits *)
let history_page () =
  let l = Places.recent 300 in
  let b = Buffer.create 4096 in
  Buffer.add_string b "<title>History</title><h1>History</h1>";
  if l = [] then Buffer.add_string b "<p>No pages visited yet.</p>"
  else begin
    let day = ref "" in
    List.iter (fun (v : Places.visit) ->
        let d = day_of v.last in
        if d <> !day then (if !day <> "" then Buffer.add_string b "</ul>"; day := d; Buffer.add_string b ("<h2>" ^ d ^ "</h2><ul>"));
        Buffer.add_string b (Printf.sprintf "<li>%s <a href=\"%s\">%s</a> <small>%s%s</small></li>" (hour_of v.last) (escape v.url)
                               (escape (if v.title = "" then v.url else v.title)) (escape v.url)
                               (if v.visits > 1 then Printf.sprintf ", %d visits" v.visits else ""))) l;
    Buffer.add_string b "</ul>"
  end;
  Buffer.add_string b (Printf.sprintf "<p>%d pages kept (in %s/ariadne-history.txt). <a href=\"about:bookmarks\">Bookmarks</a></p>" (Places.history_size ()) Url.home);
  Buffer.contents b

(* the bookmarks: all, the last added first *)
let bookmarks_page () =
  let l = Places.all_bookmarks () in
  "<title>Bookmarks</title><h1>Bookmarks</h1>"
  ^ (if l = [] then "<p>No bookmarks yet: Ctrl-D, or the star by the address, bookmarks the page shown.</p>"
     else "<ul>" ^ String.concat "" (List.map (fun (k : Places.bookmark) ->
         Printf.sprintf "<li><a href=\"%s\">%s</a> <small>%s, %s</small></li>" (escape k.burl)
           (escape (if k.btitle = "" then k.burl else k.btitle)) (escape k.burl) (day_of k.added)) l) ^ "</ul>")
  ^ "<p><a href=\"about:history\">History</a></p>"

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

let html ?(status = "") url body = { url; status; content_type = "text/html"; body; headers = [] }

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

(* a file: URL's path: its query and fragment not part of it (a page's
   pushState may have added a query, Back loads it again), percent-decoded *)
let file_path url =
  let path = String.sub url 5 (String.length url - 5) in
  let path = if String.starts_with ~prefix:"//" path then String.sub path 2 (String.length path - 2) else path in
  let path = match String.index_from_opt path 0 '?', String.index_from_opt path 0 '#' with
    | Some i, Some j -> String.sub path 0 (min i j)
    | Some i, None | None, Some i -> String.sub path 0 i
    | None, None -> path in
  percent_decode path

let data_url url =
  let rest = String.sub url 5 (String.length url - 5) in
  match String.index_opt rest ',' with
  | None -> html ~status:"a bad data URL" url (message "Not shown" "A data: URL without a comma.")
  | Some i ->
    let meta = String.lowercase_ascii (String.sub rest 0 i) and data = String.sub rest (i + 1) (String.length rest - i - 1) in
    let is_b64 = String.ends_with ~suffix:";base64" meta in
    let ct = match String.index_opt meta ';' with Some j -> String.sub meta 0 j | None -> meta in
    let body = if is_b64 then base64 (percent_decode data) else percent_decode data in
    { url; status = "a data URL"; content_type = (if ct = "" then "text/plain" else ct); body; headers = [] }

(* ---- cookies: Ariadne's jar (Cookies), kept in a file across runs ---- *)

let cookie_file () =
  if !private_mode then None
  else match Sys.getenv_opt "ARIADNE_COOKIES" with
    | Some f -> Some f
    | None -> if Sys.file_exists Url.home then Some (Url.home ^ "/ariadne-cookies.txt") else None

let cookie_lock = Mutex.create ()
let jar = lazy (
  match cookie_file () with
  | Some f when Sys.file_exists f ->
    (try Cookies.of_string (In_channel.with_open_bin f In_channel.input_all) with _ -> Cookies.create ())
  | _ -> Cookies.create ())

let now () = Unix.gettimeofday ()

(* ---- the requests' times (Resource Timing): by the URL asked for, its
   start and end (this clock's), status, sizes (as sent, decoded) and
   type; a page's scripts read those of its elements' loads ---- *)
type timing = { t_start : float; t_end : float; t_status : int; t_encoded : int; t_decoded : int; t_ctype : string;
                t_coding : string }
let timings : (string, timing) Hashtbl.t = Hashtbl.create 64
let timings_lock = Mutex.create ()
let note_timing url t =
  Mutex.protect timings_lock (fun () ->
      if Hashtbl.length timings > 4000 then Hashtbl.reset timings;
      Hashtbl.replace timings (fst (Url.strip_fragment url)) t)
let timing url = Mutex.protect timings_lock (fun () -> Hashtbl.find_opt timings (fst (Url.strip_fragment url)))

(* (written whole to a file beside it, then renamed over it: fatfs swaps
   them in one request. Written in place, Ariadne killed between the
   file's truncation and its writing left it empty or cut, and the next
   run's jar empty: signed out of every site, mynos-irm9) *)
let save_cookies () =
  match cookie_file () with
  | Some f ->
    let tmp = f ^ ".new" and text = Cookies.to_string (Lazy.force jar) ~now:(now ()) in
    let write f = Out_channel.with_open_bin f (fun oc -> output_string oc text) in
    (try write tmp; Sys.rename tmp f
     with Sys_error _ ->
       (* (refused: written in place, as before; a system whose fatfs kept
          a killed run's descriptor of the jar refused the rename) *)
       (try Sys.remove tmp with Sys_error _ -> ());
       try write f with Sys_error _ -> ())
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

(* (the jar written at most once a second, in the background, and as
   Ariadne ends: each script's document.cookie write made the jar's text
   twice to compare and wrote the file, 2.5 ms; Repubblica's 400 a
   minute. A server's Set-Cookie within 0.1 s: a site's session cookies,
   renewed while its page is open (Google's), were lost to a kill in the
   second after, the old ones kept, the site's session ended, mynos-irm9;
   a kill runs no at_exit) *)
let save_pending = ref false and fast_pending = ref false
let save_soon ~fast =
  let wait = if fast && not !fast_pending then (fast_pending := true; Some 0.1)
    else if not !save_pending then Some 1.0 else None in
  save_pending := true;
  Option.iter (fun d ->
      ignore (Thread.create (fun () ->
          Thread.delay d;
          Mutex.protect cookie_lock (fun () ->
              if d < 1.0 then fast_pending := false;
              if !save_pending then (save_pending := false; save_cookies ()))) ())) wait
let () = at_exit (fun () -> Mutex.protect cookie_lock (fun () -> if !save_pending then (save_pending := false; save_cookies ())))

(* (a cookie ignored, RFC 6265bis's rules: the window's trace, with
   ARIADNE_DEBUG; the cookie's name and the rule) *)
let cookie_ignored : (string -> string -> string -> unit) ref = ref (fun _ _ _ -> ())

let store_cookie ?http url header =
  match where url with
  | Some (host, path, secure) ->
    Mutex.protect cookie_lock (fun () ->
        let j = Lazy.force jar in
        let before = j.Cookies.cookies in
        let name = match String.index_opt header '=' with Some i -> String.trim (String.sub header 0 i) | None -> "" in
        Cookies.set ?http ~why:(fun r -> !cookie_ignored host name r) j ~now:(now ()) ~host ~path ~secure_origin:secure header;
        if (try j.cookies <> before with Invalid_argument _ -> true) then save_soon ~fast:(http <> Some false))
  | None -> ()

(* document.cookie: the page's cookies (not HttpOnly); one set by a script *)
let script_cookies url = Option.value (cookie_header ~script:true url) ~default:""
let script_set_cookie url header = store_cookie ~http:false url header

(* [post]: a form's content type and body, sent with POST; a redirect
   after it is followed with GET *)
(* a page's answer: read up to this, shown as far as it came *)
let page_limit = 64 * 1024 * 1024

(* ---- content codings (HTTP's Content-Encoding): gzip, deflate (zlib,
   or bare), br (Brotli); asked for by every request, as browsers do ---- *)
let accept_encoding = ("Accept-Encoding", "gzip, deflate, br")

(* what a coded body may expand to (a compression bomb: a few KB that
   would fill the memory) *)
let decoded_limit = 64 * 1024 * 1024

let gunzip d =
  let n = String.length d in
  if n < 18 || d.[0] <> '\x1f' || d.[1] <> '\x8b' || d.[2] <> '\x08' then failwith "not gzip";
  let flags = Char.code d.[3] in
  let pos = ref 10 in
  if flags land 4 <> 0 then pos := !pos + 2 + Char.code d.[!pos] + 256 * Char.code d.[!pos + 1];
  let skip_z () = while !pos < n && d.[!pos] <> '\000' do incr pos done; incr pos in
  if flags land 8 <> 0 then skip_z ();
  if flags land 16 <> 0 then skip_z ();
  if flags land 2 <> 0 then pos := !pos + 2;
  Inflate.inflate ~pos:!pos ~limit:decoded_limit d

(* compd answers (until it is found missing once) *)
let comp_there = ref true

let decode_content (headers : (string * string) list) body =
  match List.assoc_opt "content-encoding" headers with
  | None -> body
  | Some e ->
    (* codings in the order applied: undone last first *)
    let codings = List.rev (List.filter (fun c -> c <> "" && c <> "identity")
                              (List.map (fun c -> String.lowercase_ascii (String.trim c)) (String.split_on_char ',' e))) in
    (try
       List.fold_left (fun b c ->
           (* compd's, in C (doc/decisions/compd.md); Ariadne's own
              decoders if it is not there *)
           match (if !comp_there then
                    try Some (Comp.decode ~limit:decoded_limit ~coding:c b)
                    with Mynos.Error _ -> comp_there := false; None
                  else None) with
           | Some d -> d
           | None ->
             match c with
             | "br" -> Brotli.decompress ~limit:decoded_limit b
             | "gzip" | "x-gzip" -> gunzip b
             | "deflate" -> (try Inflate.zlib ~limit:decoded_limit b with _ -> Inflate.inflate ~limit:decoded_limit b)
             | _ -> b) body codings
     with _ -> body)

(* ---- downloads (the HTML Standard's: a hyperlink's download attribute;
   an answer to show as a download: Content-Disposition's attachment, a
   type Ariadne does not show), saved in /home/user/Downloads as they come ---- *)
type download = {
  d_url : string;
  d_name : string;                       (* the file's name *)
  d_path : string;
  mutable d_got : int;
  d_total : int option;                  (* Content-Length's *)
  mutable d_done : bool;
  mutable d_error : string option;
  d_started : float;
  mutable d_ended : float;
}
let downloads : download list ref = ref []          (* the latest first (downloads_lock) *)
let downloads_lock = Mutex.create ()
let downloads_dir = Url.home ^ "/Downloads"
exception Downloaded of download

(* Content-Disposition: its type, and its filename (filename*'s first) *)
let disposition v =
  let parts = List.map String.trim (String.split_on_char ';' v) in
  let kind = match parts with k :: _ -> String.lowercase_ascii k | [] -> "" in
  let param name = List.find_map (fun p ->
      match String.index_opt p '=' with
      | Some i when String.lowercase_ascii (String.trim (String.sub p 0 i)) = name ->
        let v = String.trim (String.sub p (i + 1) (String.length p - i - 1)) in
        let v = if String.length v >= 2 && v.[0] = '"' && v.[String.length v - 1] = '"' then String.sub v 1 (String.length v - 2) else v in
        Some v
      | _ -> None) parts in
  let star = match param "filename*" with
    | Some v ->
      (* charset'lang'percent-encoded *)
      (match String.split_on_char '\'' v with
       | [ _; _; enc ] -> Some (percent_decode enc)
       | _ -> None)
    | None -> None in
  (kind, match star with Some n -> Some n | None -> param "filename")

(* a file name from a suggestion: no folders, no characters FAT refuses *)
let safe_name n =
  let n = match String.rindex_opt n '/' with Some i -> String.sub n (i + 1) (String.length n - i - 1) | None -> n in
  let n = match String.rindex_opt n '\\' with Some i -> String.sub n (i + 1) (String.length n - i - 1) | None -> n in
  let n = String.map (fun c -> if Char.code c < 32 || String.contains ":*?\"<>|" c then '_' else c) n in
  let n = String.trim n in
  let n = if String.length n > 0 && n.[0] = '.' then "_" ^ n else n in
  let n = if String.length n > 180 then String.sub n 0 180 else n in
  if n = "" then "download" else n

let name_for ~url ~suggested ~cd =
  match suggested, cd with
  | Some s, _ when String.trim s <> "" -> safe_name s
  | _, Some f when String.trim f <> "" -> safe_name f
  | _ ->
    let path, _ = Url.strip_fragment url in
    let path = match String.index_opt path '?' with Some i -> String.sub path 0 i | None -> path in
    let last = match String.rindex_opt path '/' with Some i -> String.sub path (i + 1) (String.length path - i - 1) | None -> "" in
    safe_name (percent_decode last)

(* a path in the downloads folder, not taken: name (1).ext ... *)
let free_path name =
  (try if not (Sys.file_exists downloads_dir) then Sys.mkdir downloads_dir 0o755 with Sys_error _ -> ());
  let base, ext = match String.rindex_opt name '.' with
    | Some i when i > 0 -> (String.sub name 0 i, String.sub name i (String.length name - i))
    | _ -> (name, "") in
  let rec go k =
    let p = Filename.concat downloads_dir (if k = 0 then name else Printf.sprintf "%s (%d)%s" base k ext) in
    if Sys.file_exists p && k < 1000 then go (k + 1) else p in
  go 0

let begin_download ~url ~name ~total =
  let path = free_path name in
  let d = { d_url = url; d_name = Filename.basename path; d_path = path; d_got = 0; d_total = total; d_done = false;
            d_error = None; d_started = Unix.gettimeofday (); d_ended = 0. } in
  Mutex.protect downloads_lock (fun () -> downloads := d :: !downloads);
  d

let end_download d ?error () =
  Mutex.protect downloads_lock (fun () -> d.d_done <- true; d.d_error <- error; d.d_ended <- Unix.gettimeofday ())

(* bytes in hand (a blob's, a data: URL's) saved as a download *)
let save_download ~url ~name data =
  let d = begin_download ~url ~name ~total:(Some (String.length data)) in
  (match Out_channel.with_open_bin d.d_path (fun oc -> Out_channel.output_string oc data) with
   | () -> Mutex.protect downloads_lock (fun () -> d.d_got <- String.length data); end_download d ()
   | exception Sys_error m -> end_download d ~error:m ());
  d

(* ---- PDF documents: shown by the PDF reader (the package pdf, from 0.2)
   when it is installed, the HTML Standard's "PDF viewer supported"; else
   downloaded. The viewer is a page of Ariadne's (pdf_page): each of the
   document's pages a picture, ariadne-pdf:TOKEN/N, drawn when it comes near
   the view (loading=lazy) by the reader in a process of its own (pdf
   --render), the links over them. The document is kept in /tmp/ariadne-pdf
   while Ariadne runs; its pictures only for the viewer's page (the
   referrer), the token unguessable ---- *)

let pdf_dir = "/tmp/ariadne-pdf"
let pdf_scale = 96. /. 72.          (* CSS pixels a point, as browsers show PDFs at 100% *)

let version_at_least v (a, b) =
  match List.map int_of_string_opt (String.split_on_char '.' (String.trim v)) with
  | Some x :: Some y :: _ -> x > a || (x = a && y >= b)
  | [ Some x ] -> x > a
  | _ -> false

(* the reader's command: as Files finds a package's (gui/kinds.ml) *)
let pdf_reader = lazy (
  match In_channel.with_open_bin "/usr/local/pkg/pdf/installed" In_channel.input_line with
  | Some v when version_at_least v (0, 2) ->
    (match List.find_opt Sys.file_exists [ "/usr/local/bin/pdf.opt"; "/usr/local/bin/pdf.byte" ] with
     | Some p -> Some (p, [])
     | None ->
       match In_channel.with_open_bin "/usr/local/bin/pdf" In_channel.input_line with
       | Some l when String.length l > 3 && String.sub l 0 3 = "#!!" ->
         (match List.filter (( <> ) "") (String.split_on_char ' ' (String.trim (String.sub l 3 (String.length l - 3)))) with
          | program :: args when Sys.file_exists program -> Some (program, args)
          | _ -> None)
       | _ | exception Sys_error _ -> None)
  | _ | exception Sys_error _ -> None)

let pdf_viewer () = Lazy.force pdf_reader <> None

(* the reader run with [args], its output to [out]: Ok, or its error *)
let pdf_run args ~out =
  match Lazy.force pdf_reader with
  | None -> Error "no PDF reader"
  | Some (program, before) ->
    let err = out ^ ".err" in
    let env = Mynos.environment () |> Array.to_list
              |> List.filter (fun e -> not (String.starts_with ~prefix:"MYNOS_STD" e)) in
    let env = Array.of_list (env @ [ "MYNOS_STDOUT=" ^ out; "MYNOS_STDERR=" ^ err ]) in
    let elf = try In_channel.with_open_bin program (fun ic -> really_input_string ic 4 = "\x7fELF") with _ -> false in
    let argv = (if elf then [ program ] else [ "ocamlrun"; program ]) @ before @ args in
    let said () =
      let m = try String.trim (In_channel.with_open_bin err In_channel.input_all) with Sys_error _ -> "" in
      (try Sys.remove err with Sys_error _ -> ());
      m in
    match Mynos.spawn ~env (List.hd argv) (Array.of_list argv) with
    | pid ->
      (match Mynos.wait pid with
       | Mynos.Exited 0 -> ignore (said ()); Ok ()
       | Mynos.Exited _ -> Error (match said () with "" -> "the PDF reader failed" | m -> m)
       | Mynos.Signaled n -> ignore (said ()); Error (Printf.sprintf "the PDF reader ended (signal %d)" n)
       | exception Mynos.Error (m, _) -> Error m)
    | exception Mynos.Error (m, _) -> Error ("the PDF reader did not start: " ^ m)

(* the documents shown: token -> (file, the viewer's URL) *)
let pdf_docs : (string, string * string) Hashtbl.t = Hashtbl.create 4
let pdf_lock = Mutex.create ()
let pdf_random = lazy (Random.State.make_self_init ())

let pdf_cleanup () =
  Mutex.protect pdf_lock (fun () ->
      Hashtbl.iter (fun _ (f, _) -> try Sys.remove f with Sys_error _ -> ()) pdf_docs;
      Hashtbl.reset pdf_docs)
let () = at_exit pdf_cleanup

let pdf_token body =
  let r = Lazy.force pdf_random in
  let noise = String.init 16 (fun _ -> Char.chr (Random.State.int r 256)) in
  Digest.to_hex (Digest.string (noise ^ string_of_float (Unix.gettimeofday ()) ^ string_of_int (String.length body)
                                ^ Digest.string body))

type pdf_link = { l_page : int; lx : float; ly : float; lw : float; lh : float; target : string }

(* the reader's --info: title, pages' sizes, links *)
let pdf_info text =
  let title = ref None and pages = ref [] and links = ref [] in
  List.iter (fun line ->
      match String.split_on_char '\t' line with
      | [ "title"; t ] -> title := Some t
      | [ "page"; w; h ] ->
        (match float_of_string_opt w, float_of_string_opt h with
         | Some w, Some h -> pages := (w, h) :: !pages
         | _ -> ())
      | "link" :: p :: x :: y :: w :: h :: rest ->
        (match int_of_string_opt p, float_of_string_opt x, float_of_string_opt y, float_of_string_opt w, float_of_string_opt h, rest with
         | Some p, Some lx, Some ly, Some lw, Some lh, [ "uri"; u ] ->
           links := { l_page = p; lx; ly; lw; lh; target = u } :: !links
         | Some p, Some lx, Some ly, Some lw, Some lh, "page" :: n :: _ ->
           links := { l_page = p; lx; ly; lw; lh; target = "#page" ^ n } :: !links
         | _ -> ())
      | _ -> ()) (String.split_on_char '\n' text);
  (!title, Array.of_list (List.rev !pages), List.rev !links)

(* the viewer's page for a PDF document's answer *)
let pdf_page r =
  let name = let path, _ = Url.strip_fragment r.url in
    let path = match String.index_opt path '?' with Some i -> String.sub path 0 i | None -> path in
    match String.rindex_opt path '/' with
    | Some i when i + 1 < String.length path -> percent_decode (String.sub path (i + 1) (String.length path - i - 1))
    | _ -> "document.pdf" in
  let fail m = message name ("This PDF document cannot be shown: " ^ m ^ ".") in
  let token = pdf_token r.body in
  let file = Filename.concat pdf_dir (token ^ ".pdf") and info = Filename.concat pdf_dir (token ^ ".info") in
  match
    (try if not (Sys.file_exists pdf_dir) then Sys.mkdir pdf_dir 0o700 with Sys_error _ -> ());
    Out_channel.with_open_bin file (fun oc -> Out_channel.output_string oc r.body)
  with
  | exception Sys_error m -> fail m
  | () ->
    match pdf_run [ "--info"; file ] ~out:info with
    | Error m -> (try Sys.remove file with Sys_error _ -> ()); (try Sys.remove info with Sys_error _ -> ()); fail m
    | Ok () ->
      let text = try In_channel.with_open_bin info In_channel.input_all with Sys_error _ -> "" in
      (try Sys.remove info with Sys_error _ -> ());
      let title, pages, links = pdf_info text in
      if pages = [||] then ((try Sys.remove file with Sys_error _ -> ()); fail "it has no pages")
      else begin
        let page_url, _ = Url.strip_fragment r.url in
        Mutex.protect pdf_lock (fun () -> Hashtbl.replace pdf_docs token (file, page_url));
        let title = match title with Some t when String.trim t <> "" -> t | _ -> name in
        let b = Buffer.create 4096 in
        let px v = Float.round (v *. pdf_scale) in
        Printf.bprintf b {|<!DOCTYPE html><html><head><meta charset="utf-8"><title>%s</title>
<style>
html{background:#525659}
body{margin:0;padding:0 0 8px}
.bar{display:flex;gap:24px;align-items:center;padding:8px 16px;margin-bottom:8px;background:#323639;color:#f1f1f1;font:14px sans-serif}
.bar .t{flex:1;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.bar a{color:#f1f1f1}
.p{position:relative;margin:0 auto 8px;background:#fff;max-width:calc(100%% - 16px);box-shadow:0 1px 4px rgba(0,0,0,.5)}
.p img{display:block;width:100%%;height:100%%}
.p a{position:absolute;display:block}
</style></head><body>
<div class="bar"><span class="t">%s</span><span>%d %s</span>%s</div>
|} (escape title) (escape title) (Array.length pages) (if Array.length pages = 1 then "page" else "pages")
          (if Url.scheme_of r.url = Some "file" then ""
           else Printf.sprintf {|<a href="%s" download="%s">Download</a>|} (escape page_url) (escape name));
        Array.iteri (fun i (w, h) ->
            let n = i + 1 in
            Printf.bprintf b {|<div class="p" id="page%d" style="width:%.0fpx;aspect-ratio:%.0f/%.0f"><img src="ariadne-pdf:%s/%d" alt="Page %d" loading="%s" width="%.0f" height="%.0f">|}
              n (px w) (px w) (px h) token n n (if i < 2 then "eager" else "lazy") (px w) (px h);
            List.iter (fun l ->
                if l.l_page = n && w > 0. && h > 0. then
                  Printf.bprintf b {|<a href="%s" style="left:%.3f%%;top:%.3f%%;width:%.3f%%;height:%.3f%%"></a>|}
                    (escape l.target) (100. *. l.lx /. w) (100. *. l.ly /. h) (100. *. l.lw /. w) (100. *. l.lh /. h)) links;
            Buffer.add_string b "</div>\n") pages;
        Buffer.add_string b "</body></html>\n";
        Buffer.contents b
      end

(* ariadne-pdf:TOKEN/N: page N drawn, as a BMP picture; only for the
   viewer's own page *)
let pdf_picture ?referrer url =
  let what = String.sub url 12 (String.length url - 12) in
  let fail m = { url; status = ""; content_type = "text/plain"; body = m; headers = [] } in
  match String.split_on_char '/' what with
  | [ token; n ] ->
    (match Mutex.protect pdf_lock (fun () -> Hashtbl.find_opt pdf_docs token), int_of_string_opt n, referrer with
     | Some (file, page_url), Some n, Some rf when fst (Url.strip_fragment rf) = page_url ->
       let out = Filename.concat pdf_dir (Printf.sprintf "%s-%d.bmp" token n) in
       (match pdf_run [ "--render"; file; string_of_int n; Printf.sprintf "%.6f" pdf_scale; out ] ~out:(out ^ ".log") with
        | Ok () ->
          let body = try Some (In_channel.with_open_bin out In_channel.input_all) with Sys_error _ -> None in
          List.iter (fun f -> try Sys.remove f with Sys_error _ -> ()) [ out; out ^ ".log" ];
          (match body with
           | Some body -> { url; status = "a file"; content_type = "image/bmp"; body; headers = [] }
           | None -> fail "not drawn")
        | Error m -> (try Sys.remove (out ^ ".log") with Sys_error _ -> ()); fail m)
     | _ -> fail "not found")
  | _ -> fail "not found"

(* types Ariadne shows as pages (else: a download) *)
let shown_type ct =
  let ct = String.lowercase_ascii (String.trim (List.hd (String.split_on_char ';' ct))) in
  ct = "" || String.starts_with ~prefix:"text/" ct || ct = "application/xhtml+xml" || ct = "application/xml"
  || String.ends_with ~suffix:"+xml" ct || String.ends_with ~suffix:"/xml" ct
  || ct = "application/json" || ct = "application/javascript" || ct = "application/x-javascript"
  || (String.starts_with ~prefix:"image/" ct)
  || (ct = "application/pdf" && pdf_viewer ())

(* the writer for an answer that is a download (None: shown); [forced]: a
   download attribute's (its suggested name) *)
let download_stream ~url ~forced ~(on_download : download -> unit) (cell : (download * out_channel) option ref) st hs =
  let h n = List.assoc_opt n hs in
  let kind, cd_name = match h "content-disposition" with Some v -> disposition v | None -> ("", None) in
  let ct = Option.value (h "content-type") ~default:"" in
  if st / 100 = 2 && (forced <> None || kind = "attachment" || not (shown_type ct)) then begin
    let suggested = match forced with Some (Some s) -> Some s | _ -> None in
    let total = Option.bind (h "content-length") (fun v -> int_of_string_opt (String.trim v)) in
    let d = begin_download ~url ~name:(name_for ~url ~suggested ~cd:cd_name) ~total in
    match open_out_bin d.d_path with
    | oc ->
      cell := Some (d, oc);
      on_download d;
      Some (fun data ->
          output_string oc data;
          Mutex.protect downloads_lock (fun () -> d.d_got <- d.d_got + String.length data))
    | exception Sys_error m -> end_download d ~error:m (); on_download d; None
  end else None

(* ARIADNE_SAVE=dir (a debugging aid): each document, style sheet and
   script fetched kept there, dir/N.html, .css, .js, and its URL in
   dir/index.txt ("N URL") *)
let save_dir = Sys.getenv_opt "ARIADNE_SAVE"
let saved = ref 0 and save_lock = Mutex.create ()
let save_script ?(ext = "js") url body = match save_dir with
  | Some dir ->
    Mutex.protect save_lock (fun () ->
        incr saved;
        (try
           let w f s = let oc = open_out_gen [ Open_wronly; Open_creat; Open_append; Open_binary ] 0o644 f in
             output_string oc s; close_out oc in
           w (Printf.sprintf "%s/%d.%s" dir !saved ext) body;
           w (dir ^ "/index.txt") (Printf.sprintf "%d %s\n" !saved url)
         with _ -> ()))
  | _ -> ()

(* the HTTP cache (Httpcache, RFC 9111) around a request to the network:
   GET answers kept and given again while fresh, revalidated once stale;
   a cut answer (past the body limit) neither kept nor given from it *)
exception Truncated of Http.response
let with_cache ?cache ~meth ~headers url (go : (string * string) list -> Http.response) : Http.response =
  let req = List.map (fun (k, v) -> (String.lowercase_ascii k, v)) headers in
  let call extra =
    let r = go extra in
    if r.Http.truncated then raise (Truncated r);
    { Httpcache.status = r.status; reason = r.reason; headers = r.headers; body = r.body } in
  match Httpcache.request ?mode:cache ~meth ~url ~req ~now:Unix.gettimeofday ~call () with
  | a -> { Http.status = a.Httpcache.status; reason = a.reason; headers = a.headers; body = a.body; truncated = false }
  | exception Truncated r -> r
  | exception Httpcache.Not_cached -> raise (Http.Error "only-if-cached: not in the cache")

let load_ ?post ?download ?on_download ?(dest = Document) ?referrer ?policy ?user url =
  let asked = url and t0 = now () in
  let rec go ?post url redirects =
    if Url.scheme_of url = Some "data" then data_url url else
    let url, _ = Url.strip_fragment url in
    match Url.scheme_of url with
    | Some "about" ->
      let what = String.sub url 6 (String.length url - 6) in
      (match what with
       | "start" -> html url (start_page ())
       | "history" -> html url (history_page ())
       | "bookmarks" -> html url (bookmarks_page ())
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
    | Some "ariadne-pdf" -> pdf_picture ?referrer url
    | Some "file" ->
      let path = file_path url in
      let path = if path = "" then "/" else path in
      if (try Sys.is_directory path with Sys_error _ -> false) then html ~status:"a folder" url (listing path)
      else (match In_channel.with_open_bin path In_channel.input_all with
          | body ->
            let ct = if Filename.check_suffix path ".html" || Filename.check_suffix path ".htm"
              then "text/html"
              else if String.lowercase_ascii (Filename.extension path) = ".pdf" && pdf_viewer () then "application/pdf"
              else "text/plain" in
            { url; status = "a file"; content_type = ct; body; headers = [] }
          | exception Sys_error m -> html ~status:m url (message "Cannot open" m))
    | Some ("http" | "https") ->
      let headers = [ "User-Agent", user_agent ] @ fetch_headers ~dest ?referrer ?policy ?user url @ [ accept_encoding ]
                    @ (match post, referrer with Some _, Some r -> [ "Origin", origin_of r ] | _ -> [])
                    @ (match cookie_header url with Some c -> [ "Cookie", c ] | None -> []) in
      (* the cookies an answer sets: kept, a redirect's too *)
      let keep_cookies (r : Http.response) =
        List.iter (fun (k, v) -> if k = "set-cookie" then store_cookie url v) r.headers in
      let cell = ref None in
      (* downloads: a navigation's answer (on_download), or a download
         attribute's; never a page's sheets, pictures, fonts *)
      let stream = match on_download, download with
        | None, None -> None
        | _ -> Some (download_stream ~url ~forced:download ~on_download:(Option.value on_download ~default:ignore) cell) in
      let finish () = match !cell with
        | Some (d, oc) -> cell := None; close_out_noerr oc; Some d
        | None -> None in
      (match (match post with
           | Some (ctype, body) ->
             Http.request ~redirects:0 ~meth:"POST" ~timeout:20000 ~max_body:page_limit ?stream ~headers:(("Content-Type", ctype) :: headers) ~body url
           | None when stream = None ->
             with_cache ~meth:"GET" ~headers url (fun extra ->
                 Http.request ~redirects:0 ~timeout:20000 ~max_body:page_limit ~headers:(headers @ extra) url)
           | None -> Http.request ~redirects:0 ~timeout:20000 ~max_body:page_limit ?stream ~headers url) with
       | r when (match finish () with
           | Some d ->
             (* a coded download: decoded once whole *)
             (if List.mem_assoc "content-encoding" r.Http.headers && not r.truncated then
                try
                  let raw = In_channel.with_open_bin d.d_path In_channel.input_all in
                  let dec = decode_content r.headers raw in
                  if dec != raw then begin
                    Out_channel.with_open_bin d.d_path (fun oc -> output_string oc dec);
                    Mutex.protect downloads_lock (fun () -> d.d_got <- String.length dec)
                  end
                with Sys_error _ -> ());
             end_download d ?error:(if r.Http.truncated then Some "the connection ended early" else None) ();
             keep_cookies r; raise (Downloaded d)
           | None -> false) -> assert false
       | r when r.Http.status >= 300 && r.status < 400 && redirects < 8
                && Http.header "location" r <> None ->
         keep_cookies r;
         go (Url.resolve url (Option.get (Http.header "location" r))) (redirects + 1)
       | r ->
         keep_cookies r;
         let content_type = Option.value (Http.header "content-type" r) ~default:"" in
         let body = decode_content r.headers r.body in
         note_timing asked { t_start = t0; t_end = now (); t_status = r.status; t_encoded = String.length r.body;
                             t_decoded = String.length body; t_ctype = content_type;
                             t_coding = Option.value (Http.header "content-encoding" r) ~default:"" };
         { url; status = Printf.sprintf "%d %s" r.status r.reason; content_type; body; headers = r.headers }
       | exception (Downloaded _ as e) -> raise e
       | exception Http.Error m ->
         (match finish () with Some d -> end_download d ~error:m (); raise (Downloaded d) | None -> ());
         html ~status:m url (message "Not reached" (url ^ ": " ^ m))
       | exception e ->
         (match finish () with Some d -> end_download d ~error:(Printexc.to_string e) (); raise (Downloaded d) | None -> ());
         html ~status:"error" url (message "Not reached" (Printexc.to_string e)))
    | Some s -> html ~status:"not shown" url (message "Not shown" ("Ariadne does not open " ^ s ^ ": addresses."))
    | None -> go ?post (Url.of_typed url) redirects in
  go ?post url 0

let load ?post ?download ?on_download ?(dest = Document) ?referrer ?policy ?user url =
  let r = load_ ?post ?download ?on_download ~dest ?referrer ?policy ?user url in
  (match dest with
   | (Script | Style | Document | Iframe) when save_dir <> None ->
     save_script ~ext:(match dest with Script -> "js" | Style -> "css" | _ -> "html") r.url r.body
   | _ -> ());
  r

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
  else if String.starts_with ~prefix:"application/pdf" ct && pdf_viewer () then (pdf_page r, "UTF-8")
  else if String.starts_with ~prefix:"image/" ct then
    (* a picture alone: shown on a dark page, as browsers do *)
    ("<!doctype html><title>" ^ escape (Filename.basename (fst (Url.strip_fragment r.url))) ^ "</title>"
     ^ "<body style=\"margin:0;background:#1e1e1e;display:flex;align-items:center;justify-content:center;min-height:100vh\">"
     ^ "<img src=\"" ^ escape r.url ^ "\" style=\"max-width:100%\"></body>", "UTF-8")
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

(* (Http follows redirects itself unless told not to: ~redirects:0 here,
   the Fetch Standard's own steps below, each hop's cookies, methods,
   CORS) *)
(* any method, headers and body; redirects followed (a 303, or a 301/302
   after POST: then GET); cookies sent and kept when [credentials], at the
   URLs [cookies_to] lets have them (each hop's asked). [redirect]: the
   request's redirect mode, "follow"; "manual", the redirect itself is the
   answer; "error", a network error. [hop]: told each URL asked. data:,
   about: and file: URLs answer as load does *)
(* ARIADNE_NOTES=all (a debugging aid): every request told, one line
   each (at most 3000 a program), its method, URL, status, size and time:
   what a page asked, and was answered, when it gave up (mynos-ra82). The
   query's values cut at 24 bytes, an "ip" one left out; [note_hook] the
   window's (the system's log) *)
let notes_all = Sys.getenv_opt "ARIADNE_NOTES" = Some "all"
let note_hook : (string -> unit) ref = ref prerr_endline
let noted = Atomic.make 0
let note_url u =
  match String.index_opt u '?' with
  | None -> u
  | Some i ->
    let q = String.sub u (i + 1) (String.length u - i - 1) in
    let q = match String.index_opt q '#' with Some j -> String.sub q 0 j | None -> q in
    String.sub u 0 i ^ "?" ^ String.concat "&" (List.map (fun kv ->
        match String.index_opt kv '=' with
        | Some j when String.sub kv 0 j = "ip" -> "ip=-"
        | Some j when String.length kv - j - 1 > 24 -> String.sub kv 0 (j + 25) ^ "~"
        | _ -> kv) (String.split_on_char '&' q))
let fetch ?(credentials = true) ?(cookies_to = fun _ -> true) ?(redirect = "follow") ?(hop = ignore)
    ?(dest = Empty) ?referrer ?policy ?mode ?cache ~meth ~headers ?body url =
  let asked = url and t0 = now () in
  let rec go meth body url redirects =
    hop url;
    let credentials = credentials && cookies_to url in
    match Url.scheme_of url with
    | Some ("http" | "https") ->
      (* (the Fetch Standard's: those the page did not set) *)
      let has k = List.exists (fun (k', _) -> String.lowercase_ascii k' = String.lowercase_ascii k) headers in
      let headers = headers @ [ "User-Agent", user_agent; accept_encoding ]
                    @ List.filter (fun (k, _) -> not (has k)) (fetch_headers ~dest ?referrer ?policy ?mode url)
                    @ (if credentials then match cookie_header url with Some c -> [ "Cookie", c ] | None -> [] else []) in
      (match with_cache ?cache ~meth ~headers url (fun extra ->
           Http.request ~redirects:0 ~meth ~headers:(headers @ extra) ?body ~timeout:20000 ~max_body:body_limit url) with
       | r ->
         if credentials then List.iter (fun (k, v) -> if k = "set-cookie" then store_cookie url v) r.Http.headers;
         (* the Fetch Standard's HTTP-redirect fetch: at most 20; a Location
            that is not a URL, or not HTTP(S)'s: a network error *)
         let net_error m = { a_url = url; a_status = 0; a_reason = m; a_headers = []; a_body = ""; a_truncated = false } in
         (match r.status, Http.header "location" r with
          | (301 | 302 | 303 | 307 | 308), _ when redirect = "error" -> net_error "a redirect, which the request refuses"
          | (301 | 302 | 303 | 307 | 308), _ when redirect = "manual" ->
            { a_url = url; a_status = r.status; a_reason = r.reason; a_headers = r.headers; a_body = ""; a_truncated = false }
          | (301 | 302 | 303 | 307 | 308), Some _ when redirects >= 20 -> net_error "too many redirects"
          | (301 | 302 | 303 | 307 | 308), Some loc ->
            let target = Url.resolve url loc in
            (match Url.scheme_of target with
             | Some ("http" | "https") when (match Http.parse_url target with _ -> true | exception _ -> false) ->
               let to_get = r.status = 303 || ((r.status = 301 || r.status = 302) && meth = "POST") in
               go (if to_get then "GET" else meth) (if to_get then None else body) target (redirects + 1)
             | _ -> net_error ("a redirect to " ^ loc ^ ": not an HTTP(S) URL"))
          | _ ->
            let a_body = if r.truncated then r.body else decode_content r.headers r.body in
            note_timing asked { t_start = t0; t_end = now (); t_status = r.status; t_encoded = String.length r.body;
                                t_decoded = String.length a_body;
                                t_ctype = Option.value (Http.header "content-type" r) ~default:"";
                                t_coding = Option.value (Http.header "content-encoding" r) ~default:"" };
            { a_url = url; a_status = r.status; a_reason = r.reason; a_headers = r.headers; a_body;
              a_truncated = r.truncated })
       | exception (Http.Error m) -> { a_url = url; a_status = 0; a_reason = m; a_headers = []; a_body = ""; a_truncated = false }
       | exception e -> { a_url = url; a_status = 0; a_reason = Printexc.to_string e; a_headers = []; a_body = ""; a_truncated = false })
    | _ ->
      let r = load url in
      { a_url = r.url; a_status = (if ok r then 200 else 404); a_reason = r.status;
        a_headers = [ "content-type", r.content_type ]; a_body = r.body; a_truncated = false } in
  let a = go meth body url 0 in
  if notes_all && Atomic.fetch_and_add noted 1 < 3000 then begin
    (* (the answer first: the system's log keeps 254 bytes of a line; the
       rest in lines of their own, each marked with +) *)
    let l = Printf.sprintf "%d%s, %d bytes, %.0f ms: %s %s" a.a_status
        (if a.a_status = 0 then " " ^ a.a_reason else "") (String.length a.a_body) ((now () -. t0) *. 1000.) meth (note_url url) in
    let l = if String.length l > 1600 then String.sub l 0 1600 else l in
    (* (a small answer to a POST: its bytes, the first 160 in hex, a
       streaming protocol's short messages: what the server said) *)
    (* (and a POST's own body, its first 400 bytes, the printable ones) *)
    let l = match body with
      | Some b when meth = "POST" && b <> "" ->
        l ^ " | sent " ^ string_of_int (String.length b) ^ ": "
        ^ String.map (fun c -> if c >= ' ' && c < '\127' then c else '.') (String.sub b 0 (min 400 (String.length b)))
      | _ -> l in
    let l = if meth = "POST" && String.length a.a_body > 0 && String.length a.a_body <= 400 then
        l ^ " | " ^ String.concat "" (List.init (min 160 (String.length a.a_body)) (fun i -> Printf.sprintf "%02x" (Char.code a.a_body.[i])))
      else l in
    let rec parts i = if i < String.length l then begin
        !note_hook ((if i = 0 then "" else "+ ") ^ String.sub l i (min 200 (String.length l - i)));
        parts (i + 200) end in
    parts 0
  end;
  (* (and module scripts: fetched as a page's, their type JavaScript's) *)
  let js = match List.assoc_opt "content-type" a.a_headers with
    | Some ct -> let ct = String.lowercase_ascii ct in
      let has t = let n = String.length t in
        let rec go i = i + n <= String.length ct && (String.sub ct i n = t || go (i + 1)) in go 0 in
      has "javascript" || has "ecmascript"
    | None -> false in
  if (dest = Script || js) && a.a_status = 200 && save_dir <> None then save_script a.a_url a.a_body;
  a

(* ---- a media resource's bytes, as they come (the HTML Standard's media
   element fetch, 4.8.11.5: a request whose destination is audio or video,
   from byte [from] with a Range header (bytes=0- at first: a 206 says the
   server takes ranges, as browsers ask), its encoding identity as the
   Fetch Standard asks of ranges). Redirects followed, cookies sent when
   [credentials]. [head status headers range_ok total] once the head is
   in: the status (206 or 200), whether the bytes are from [from] (a 200
   to a range starts at 0), the resource's length if said; then [write]
   each piece. A network error, or an answer that is not 200 or 206:
   Failure. file: read from [from]; data: whole ---- *)
exception Stream_error of string

let stream ?(credentials = true) ?referrer ?mode ~dest ~from ~head ~write url =
  let rec go url redirects =
    match Url.scheme_of url with
    | Some ("http" | "https") ->
      let headers = [ "User-Agent", user_agent; "Accept-Encoding", "identity";
                      "Range", Printf.sprintf "bytes=%d-" from ]
                    @ fetch_headers ~dest ?referrer ?mode url
                    @ (if credentials then match cookie_header url with Some c -> [ "Cookie", c ] | None -> [] else []) in
      let redirect = ref None in
      let r = try
          Http.request ~redirects:0 ~headers ~timeout:20000 ~max_body:body_limit url
            ~stream:(fun status hs ->
                if credentials then List.iter (fun (k, v) -> if k = "set-cookie" then store_cookie url v) hs;
                match status, List.assoc_opt "location" hs with
                | (301 | 302 | 303 | 307 | 308), Some loc -> redirect := Some loc; None
                | (200 | 206), _ ->
                  (* (206: from where Content-Range says, its length after
                     the slash; 200: the whole, from 0) *)
                  let total, start =
                    if status = 206 then
                      match List.assoc_opt "content-range" hs with
                      | Some cr ->
                        (match String.index_opt cr ' ', String.index_opt cr '-', String.index_opt cr '/' with
                         | Some sp, Some dash, Some sl when sp < dash && dash < sl ->
                           int_of_string_opt (String.trim (String.sub cr (sl + 1) (String.length cr - sl - 1))),
                           Option.value (int_of_string_opt (String.trim (String.sub cr (sp + 1) (dash - sp - 1)))) ~default:(-1)
                         | _ -> None, -1)
                      | None -> None, -1
                    else
                      (match List.assoc_opt "content-length" hs with
                       | Some l -> int_of_string_opt (String.trim l) | None -> None), 0 in
                  if status = 206 && start <> from then raise (Stream_error "a range not the one asked");
                  head status hs (start = from) total;
                  Some write
                | _ -> None)
        with Http.Error m -> raise (Stream_error m) in
      (match !redirect, r.Http.status with
       | Some _, _ when redirects >= 20 -> raise (Stream_error "too many redirects")
       | Some loc, _ -> go (Url.resolve url loc) (redirects + 1)
       | None, (200 | 206) ->
         if r.truncated then raise (Stream_error "the connection ended before the media did")
       | None, st -> raise (Stream_error (Printf.sprintf "%d %s" st r.reason)))
    | Some "file" ->
      let path = file_path url in
      (match In_channel.open_bin path with
       | exception Sys_error m -> raise (Stream_error m)
       | ic ->
         Fun.protect ~finally:(fun () -> In_channel.close ic) (fun () ->
             let len = Int64.to_int (In_channel.length ic) in
             In_channel.seek ic (Int64.of_int from);
             head 200 [] true (Some len);
             let buf = Bytes.create 65536 in
             let rec read () =
               let n = In_channel.input ic buf 0 65536 in
               if n > 0 then (write (Bytes.sub_string buf 0 n); read ()) in
             read ()))
    | _ ->
      let r = load url in
      if not (ok r) then raise (Stream_error r.status);
      let n = String.length r.body in
      head 200 [ "content-type", r.content_type ] true (Some n);
      if from < n then write (String.sub r.body from (n - from)) in
  go url 0

(* ---- an event stream (the HTML Standard's server-sent events, 9.2):
   a GET of text/event-stream, not from the cache (Cache-Control:
   no-cache), redirects followed, cookies when [credentials]; [head
   status headers] once the head is in (false: its body not read), then
   [write] each piece as it comes (an exception from it ends the
   request). The connection waits 5 minutes at most for a piece (the
   page then reconnects). A network error: Stream_error ---- *)
let event_stream ?(credentials = true) ?referrer ~headers ~head ~write url =
  let rec go url redirects =
    match Url.scheme_of url with
    | Some ("http" | "https") ->
      let hs = [ "User-Agent", user_agent; "Accept", "text/event-stream"; "Cache-Control", "no-cache";
                 "Accept-Encoding", "identity" ]
               @ headers @ List.filter (fun (k, _) -> k <> "Accept") (fetch_headers ~dest:Empty ?referrer ~mode:"cors" url)
               @ (if credentials then match cookie_header url with Some c -> [ "Cookie", c ] | None -> [] else []) in
      let redirect = ref None in
      let r = try
          Http.request ~redirects:0 ~headers:hs ~timeout:300000 url
            ~stream:(fun status rhs ->
                if credentials then List.iter (fun (k, v) -> if k = "set-cookie" then store_cookie url v) rhs;
                match status, List.assoc_opt "location" rhs with
                | (301 | 302 | 303 | 307 | 308), Some loc -> redirect := Some loc; None
                | _ -> if head status rhs then Some write else None)
        with Http.Error m -> raise (Stream_error m) in
      (match !redirect with
       | Some _ when redirects >= 20 -> raise (Stream_error "too many redirects")
       | Some loc -> go (Url.resolve url loc) (redirects + 1)
       | None -> if r.Http.truncated then raise (Stream_error "the connection ended"))
    | _ ->
      (* data:, file: whole *)
      let r = load url in
      if not (ok r) then raise (Stream_error r.status);
      if head 200 [ "content-type", r.content_type ] then write r.body in
  go url 0

(* ---- fetching ahead: a request begun in a thread of its own (a page's
   sheets and scripts all at once, as browsers' preload scanners; a
   script's src from when a script puts it in the page), its answer taken
   when it is needed, in the order the standards ask ---- *)
type 'a ahead = { am : Mutex.t; ac : Condition.t; mutable av : ('a, exn) result option }

(* a thread that names itself first, as ps -t and Thread_info show it (in
   a program of several threads: which one works, mynos-85zk.5) *)
let name_thread name = try Thread_info.set_name name with _ -> ()
let spawn name f = ignore (Thread.create (fun () -> name_thread name; f ()) ())

let ahead f =
  let a = { am = Mutex.create (); ac = Condition.create (); av = None } in
  spawn "fetch ahead" (fun () ->
      let r = match f () with v -> Ok v | exception e -> Error e in
      Mutex.protect a.am (fun () -> a.av <- Some r; Condition.broadcast a.ac));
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
