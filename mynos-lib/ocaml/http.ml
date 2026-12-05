(* HTTP/1.1 clients over Net: see http.mli. *)

type response = {
  status : int;
  reason : string;
  headers : (string * string) list;
  body : string;
  truncated : bool;
}

exception Error of string

let error fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

let parse_url url =
  let tls, rest =
    let starts p = String.length url >= String.length p
                   && String.lowercase_ascii (String.sub url 0 (String.length p)) = p in
    if starts "https://" then true, String.sub url 8 (String.length url - 8)
    else if starts "http://" then false, String.sub url 7 (String.length url - 7)
    else error "%s: not an http:// or https:// URL" url in
  (* the request target (RFC 9112's origin-form, RFC 9113's :path): the
     path and the query; the fragment is the client's alone (the Fetch
     Standard serializes a request's URL with exclude fragment). The
     authority ends at the first '/', '?' or '#' (the URL Standard) *)
  let rest = match String.index_opt rest '#' with Some i -> String.sub rest 0 i | None -> rest in
  let authority, path =
    let n = String.length rest in
    let rec stop i = if i >= n || rest.[i] = '/' || rest.[i] = '?' then i else stop (i + 1) in
    let i = stop 0 in
    let tail = String.sub rest i (n - i) in
    String.sub rest 0 i, (if tail = "" then "/" else if tail.[0] = '?' then "/" ^ tail else tail) in
  let host, port =
    match String.rindex_opt authority ':' with
    | Some i ->
      (match int_of_string_opt (String.sub authority (i + 1) (String.length authority - i - 1)) with
       | Some p when p > 0 && p < 65536 -> String.sub authority 0 i, p
       | _ -> error "%s: bad port" url)
    | None -> authority, if tls then 443 else 80 in
  if host = "" then error "%s: no host" url;
  tls, host, port, path

let lower = String.lowercase_ascii

let find_sub s sub from =
  let n = String.length s and m = String.length sub in
  let rec go i =
    if i + m > n then None
    else if String.sub s i m = sub then Some i
    else go (i + 1) in
  go from

(* "1a;ext\r\n" chunks, up to the "0" one ([partial]: the whole chunks
   of a cut answer) *)
let unchunk ?(partial = false) s =
  let b = Buffer.create (String.length s) in
  let rec go pos =
    match find_sub s "\r\n" pos with
    | None when partial -> Buffer.contents b
    | None -> error "HTTP: a chunk's size is missing"
    | Some eol ->
      let line = String.sub s pos (eol - pos) in
      let line = match String.index_opt line ';' with
        | Some i -> String.sub line 0 i | None -> line in
      match int_of_string_opt ("0x" ^ String.trim line) with
      | None -> error "HTTP: bad chunk size %S" line
      | Some 0 -> Buffer.contents b
      | Some n ->
        if eol + 2 + n <= String.length s then begin
          Buffer.add_string b (String.sub s (eol + 2) n);
          go (eol + 2 + n + 2)
        end else if partial then begin
          (* the cut chunk: what came of it *)
          Buffer.add_string b (String.sub s (eol + 2) (String.length s - eol - 2));
          Buffer.contents b
        end else error "HTTP: a chunk is cut" in
  go 0

let split_head s =
  match find_sub s "\r\n\r\n" 0 with
  | Some i -> Some (String.sub s 0 i, String.sub s (i + 4) (String.length s - i - 4))
  | None -> None

let parse_head head =
  match String.split_on_char '\n' head |> List.map String.trim with
  | [] -> error "HTTP: an empty answer"
  | status_line :: lines ->
    let status, reason =
      match String.split_on_char ' ' status_line with
      (* (ICY: SHOUTcast's internet radio, read as HTTP/1.0, as browsers do) *)
      | v :: code :: reason when (String.length v >= 5 && String.sub v 0 5 = "HTTP/") || v = "ICY" ->
        (match int_of_string_opt code with
         | Some c -> c, String.concat " " reason
         | None -> error "HTTP: bad status line %S" status_line)
      | _ -> error "HTTP: not an HTTP answer (%S)" status_line in
    let headers = List.filter_map (fun l ->
        match String.index_opt l ':' with
        | Some i -> Some (lower (String.trim (String.sub l 0 i)),
                          String.trim (String.sub l (i + 1) (String.length l - i - 1)))
        | None -> None) lines in
    status, reason, headers

let parse_response ?(truncated = false) s =
  match split_head s with
  | None -> error "HTTP: the answer has no end of headers"
  | Some (head, rest) ->
    let status, reason, headers = parse_head head in
    let body =
      match List.assoc_opt "transfer-encoding" headers, List.assoc_opt "content-length" headers with
      | Some te, _ when lower te = "chunked" -> unchunk ~partial:truncated rest
      | _, Some cl ->
        (match int_of_string_opt (String.trim cl) with
         | Some n when n <= String.length rest -> String.sub rest 0 n
         | _ -> rest)
      | _ -> rest in
    { status; reason; headers; body; truncated }

let header name r = List.assoc_opt (lower name) r.headers

(* the answer is whole: Content-Length bytes, or the last chunk (else the
   end of the connection says so) *)
let complete s =
  match split_head s with
  | None -> false
  | Some (head, rest) ->
    match parse_head head with
    | exception Error _ -> false
    | _, _, headers ->
      match List.assoc_opt "transfer-encoding" headers, List.assoc_opt "content-length" headers with
      | Some te, _ when lower te = "chunked" ->
        (match unchunk rest with _ -> true | exception Error _ -> false)
      | _, Some cl ->
        (match int_of_string_opt (String.trim cl) with
         | Some n -> String.length rest >= n
         | None -> false)
      | _ -> false

(* what the head says about the body's end, once the head has come: its
   total length (head included), chunks, or nothing (until the close) *)
let body_end s =
  match split_head s with
  | None -> None
  | Some (head, rest) ->
    match parse_head head with
    | exception Error _ -> Some `Close
    | _, _, headers ->
      match List.assoc_opt "transfer-encoding" headers, List.assoc_opt "content-length" headers with
      | Some te, _ when lower te = "chunked" -> Some `Chunked
      | _, Some cl ->
        (match int_of_string_opt (String.trim cl) with
         | Some n -> Some (`Length (String.length s - String.length rest + n))
         | None -> Some `Close)
      | _ -> Some `Close

(* connections kept open after an answer whose end was known, for the
   next request to the same server. Per server at most [per_server]
   connections (6: what browsers open for HTTP/1.1), opened at once if
   asked at once (netd carries them together: their handshakes overlap):
   a request without a free connection opens one if it may, else waits
   for one. A program's threads share them; netd closes those of a
   program that has ended *)
type key = bool * string * int
type kept = { kn : Net.t; ks : int; key : key }
type server = { mutable count : int }   (* open (or opening) connections *)

let pool : kept list ref = ref []         (* idle, the most recent first *)
let servers : (key, server) Hashtbl.t = Hashtbl.create 8
let pool_lock = Mutex.create ()
let changed = Condition.create ()
let max_kept = 16
let per_server = 6

let server key = match Hashtbl.find_opt servers key with
  | Some sv -> sv
  | None -> let sv = { count = 0 } in Hashtbl.replace servers key sv; sv

(* a connection gone (under pool_lock) *)
let gone key = let sv = server key in sv.count <- max 0 (sv.count - 1); Condition.broadcast changed

let close_kept k =
  (try Net.call k.kn (Net.Close k.ks) with _ -> ());
  Mutex.protect pool_lock (fun () -> gone k.key)

(* an idle connection to the server, or the right to open one *)
let acquire key =
  Mutex.protect pool_lock (fun () ->
      let rec loop () =
        match List.partition (fun k -> k.key = key) !pool with
        | k :: others, rest -> pool := others @ rest; `Idle k
        | [], _ ->
          let sv = server key in
          if sv.count < per_server then (sv.count <- sv.count + 1; `Open)
          else (Condition.wait changed pool_lock; loop ()) in
      loop ())

let opened key ~ok =
  Mutex.protect pool_lock (fun () ->
      let sv = server key in
      if not ok then sv.count <- max 0 (sv.count - 1);
      Condition.broadcast changed)

let give_back k =
  let dropped = Mutex.protect pool_lock (fun () ->
      let l = k :: !pool in
      let drop = if List.length l > max_kept then List.filteri (fun i _ -> i >= max_kept) l else [] in
      pool := List.filteri (fun i _ -> i < max_kept) l;
      Condition.broadcast changed;
      drop) in
  List.iter close_kept dropped

(* a reused connection the server had closed: tried again on a new one *)
exception Stale

let request_http1 ?net ?meth ?(headers = []) ?body ?(timeout = 30000) ?max_body ?stream url =
  let tls, host, port, path = parse_url url in
  let meth = match meth, body with
    | Some m, _ -> m | None, Some _ -> "POST" | None, None -> "GET" in
  let has h = List.exists (fun (k, _) -> lower k = h) headers in
  (* the head and the body: a large body (a picture for a model) copied
     once, not again at each doubling *)
  let b = Buffer.create (1024 + match body with Some d -> String.length d | None -> 0) in
  Printf.bprintf b "%s %s HTTP/1.1\r\n" meth path;
  let default = (if tls && port = 443 || not tls && port = 80 then host
                 else Printf.sprintf "%s:%d" host port) in
  if not (has "host") then Printf.bprintf b "Host: %s\r\n" default;
  if not (has "user-agent") then Buffer.add_string b "User-Agent: MyNOS\r\n";
  (match body with
   | Some d when not (has "content-length") ->
     Printf.bprintf b "Content-Length: %d\r\n" (String.length d)
   (* (the Fetch Standard's: a POST or PUT with no body says it has none) *)
   | None when (meth = "POST" || meth = "PUT") && not (has "content-length") ->
     Buffer.add_string b "Content-Length: 0\r\n"
   | _ -> ());
  List.iter (fun (k, v) -> Printf.bprintf b "%s: %s\r\n" k v) headers;
  Buffer.add_string b "\r\n";
  Option.iter (Buffer.add_string b) body;
  let asked_close = List.exists (fun (k, v) -> lower k = "connection" && lower (String.trim v) = "close") headers in
  let key = (tls, host, port) in
  (* a new connection, its place among the server's already taken *)
  let fresh () =
    match
      let n = match net with Some n -> n | None -> Net.connect () in
      let call r = try Net.call n r with Ipc.Remote_error (_, m) -> raise (Error m) in
      let s =
        if tls then call (Net.Connect_tls (host, port))
        else call (Net.Connect (call (Net.Resolve host), port)) in
      { kn = n; ks = s; key }
    with
    | k -> opened key ~ok:true; k
    | exception e -> opened key ~ok:false; raise e in
  (* one exchange on a connection: the answer, and whether the connection
     may serve again *)
  let exchange k ~reused =
    let call r = try Net.call k.kn r with Ipc.Remote_error (_, m) -> raise (Error m) in
    let answer = Buffer.create 4096 in
    let recv () =
      match call (Net.Recv (k.ks, 16384)) with
      | "" when reused && Buffer.length answer = 0 -> raise Stale
      | d -> d
      | exception Error _ when reused && Buffer.length answer = 0 -> raise Stale in
    (match call (Net.Set_timeout (k.ks, timeout)); call (Net.Send (k.ks, Buffer.contents b)) with
     | _ -> ()
     | exception Error _ when reused -> raise Stale);
    (* the body's end, worked out once the head is in: not the whole
       answer parsed again after every piece (quadratic on large ones) *)
    let ending = ref None in
    let cut = ref false in
    (* a body streamed ([stream]'s writer, once the head is in): Content-
       Length's bytes, chunks decoded as they come, or all to the close *)
    let streaming = ref None and decided = ref (stream = None) in
    let left = ref (-1) and chunked = ref false and cbuf = Buffer.create 64 and cstate = ref `Size and fed_all = ref false in
    let feed w data =
      if !chunked then begin
        Buffer.add_string cbuf data;
        let s = Buffer.contents cbuf in
        let pos = ref 0 and stop = ref false in
        while not !stop && not !fed_all do
          match !cstate with
          | `Size ->
            (match find_sub s "\r\n" !pos with
             | None -> stop := true
             | Some eol ->
               let line = String.sub s !pos (eol - !pos) in
               let line = match String.index_opt line ';' with Some i -> String.sub line 0 i | None -> line in
               (match int_of_string_opt ("0x" ^ String.trim line) with
                | Some 0 -> fed_all := true
                | Some k -> cstate := `Data k; pos := eol + 2
                | None -> error "HTTP: bad chunk size %S" line))
          | `Data k ->
            let avail = String.length s - !pos in
            if avail = 0 then stop := true
            else begin
              let t = min k avail in
              w (String.sub s !pos t); pos := !pos + t;
              cstate := if t = k then `Crlf else `Data (k - t)
            end
          | `Crlf -> if String.length s - !pos >= 2 then (pos := !pos + 2; cstate := `Size) else stop := true
        done;
        let rest = String.sub s !pos (String.length s - !pos) in
        Buffer.clear cbuf; Buffer.add_string cbuf rest
      end else if !left >= 0 then begin
        let t = min !left (String.length data) in
        if t > 0 then w (String.sub data 0 t);
        left := !left - t;
        if !left = 0 then fed_all := true
      end else w data in
    let rec read () =
      match recv () with
      | "" -> ()
      | data when !streaming <> None ->
        feed (Option.get !streaming) data;
        if not !fed_all then read ()
      | data ->
        Buffer.add_string answer data;
        if !ending = None then
          ending := (match body_end (Buffer.contents answer) with
              | Some (`Length _ | `Chunked | `Close) as e ->
                (* no body: a HEAD, 204, 304 *)
                let s = Buffer.contents answer in
                (match split_head s with
                 | Some (head, _) ->
                   (match parse_head head with
                    | st, _, _ when meth = "HEAD" || st = 204 || st = 304 ->
                      Some (`Length (String.length head + 4))
                    | _ -> e
                    | exception Error _ -> e)
                 | None -> e)
              | None -> None);
        (* the head in: streamed, if [stream] takes the body *)
        if not !decided && !ending <> None then begin
          decided := true;
          match split_head (Buffer.contents answer), stream with
          | Some (head, rest), Some f ->
            (match parse_head head with
             | st, _, hs ->
               (match f st hs with
                | Some w ->
                  streaming := Some w;
                  (match !ending with
                   | Some (`Length total) -> left := total - String.length head - 4
                   | Some `Chunked -> chunked := true
                   | _ -> ());
                  Buffer.clear answer; Buffer.add_string answer (head ^ "\r\n\r\n");
                  if !left = 0 then fed_all := true else feed w rest
                | None -> ())
             | exception Error _ -> ())
          | _ -> ()
        end;
        if !streaming <> None then (if not !fed_all then read ())
        else begin
          let n = Buffer.length answer in
          let finished = match !ending with
            | None | Some `Close -> false
            | Some (`Length total) -> n >= total
            | Some `Chunked ->
              n >= 5 && Buffer.sub answer (n - 5) 5 = "0\r\n\r\n"
              && complete (Buffer.contents answer) in
          (* past [max_body]: no more read (the connection not kept) *)
          let over = match max_body with Some m -> n > m | None -> false in
          if over then cut := true
          else if not finished then read ()
        end in
    read ();
    let streamed = !streaming <> None in
    let r = parse_response ~truncated:(!cut || streamed) (Buffer.contents answer) in
    (* a streamed body: cut if it ended before its end *)
    let r = if streamed then { r with truncated = not !fed_all && (!left > 0 || !chunked) } else r in
    let again = (match !ending with Some (`Length _ | `Chunked) -> true | _ -> false)
                && not !cut && not streamed && not asked_close
                && (match header "connection" r with Some c -> lower (String.trim c) <> "close" | None -> true) in
    (r, again) in
  let run k ~reused =
    match exchange k ~reused with
    | r, again -> if again then give_back k else close_kept k; r
    | exception e -> close_kept k; raise e in
  let rec go () =
    match acquire key with
    | `Idle k -> (try run k ~reused:true with Stale -> go ())
    | `Open -> run (fresh ()) ~reused:false in
  go ()

(* HTTP/2 (Http2, RFC 9113): one connection per server that chose it in
   its TLS handshake (ALPN, Net.Connect_h2), its requests side by side on
   it. A server that chose HTTP/1.1 (or none), and a netd without
   Connect_h2 (an older system), remembered: HTTP/1.1's connections for
   them. MYNOS_HTTP2=0: HTTP/1.1 alone *)
type h2_state = H2 of Http2.conn * float ref | H2_opening | H2_no   (* (its last use) *)
let h2_table : (string * int, h2_state) Hashtbl.t = Hashtbl.create 8
(* at most this many idle ones kept (netd has room for 128 TCP
   connections in all; one in use is never closed): before another is
   opened, the least recently used idle ones closed, and any idle for
   [h2_idle] s *)
let h2_max = 32
let h2_idle = 30.

(* (under h2_lock) the connections to close now *)
let h2_evict () =
  let now = Mynos.uptime () in
  let open_ = Hashtbl.fold (fun k st acc -> match st with H2 (c, t) -> (k, c, !t) :: acc | _ -> acc) h2_table [] in
  let idle = List.filter (fun (_, (c : Http2.conn), _) -> c.Http2.active = 0) open_ in
  let idle = List.sort (fun (_, _, a) (_, _, b) -> compare a b) idle in
  let excess = ref (List.length open_ - (h2_max - 1)) in
  List.filter_map (fun (k, c, t) ->
      if !excess > 0 || now -. t > h2_idle || not (Http2.usable c) then begin
        decr excess; Hashtbl.remove h2_table k; Some c
      end else None) idle
let h2_lock = Mutex.create ()
let h2_changed = Condition.create ()
let h2_off = ref (Sys.getenv_opt "MYNOS_HTTP2" = Some "0")

let h2_drop key c =
  Mutex.protect h2_lock (fun () ->
      (match Hashtbl.find_opt h2_table key with
       | Some (H2 (c', _)) when c' == c -> Hashtbl.remove h2_table key
       | _ -> ());
      Condition.broadcast h2_changed);
  Http2.close c

(* the server's HTTP/2 connection (opened if none, the others waiting for
   it), or None: HTTP/1.1 *)
let rec h2_conn host port =
  if !h2_off then None
  else begin
    let key = (lower host, port) in
    Mutex.lock h2_lock;
    match Hashtbl.find_opt h2_table key with
    | Some (H2 (c, t)) when Http2.usable c -> t := Mynos.uptime (); Mutex.unlock h2_lock; Some c
    | Some H2_no -> Mutex.unlock h2_lock; None
    | Some H2_opening -> Condition.wait h2_changed h2_lock; Mutex.unlock h2_lock; h2_conn host port
    | Some (H2 _) | None ->
      Hashtbl.replace h2_table key H2_opening;
      let old = h2_evict () in
      Mutex.unlock h2_lock;
      List.iter Http2.close old;
      let settle st = Mutex.protect h2_lock (fun () ->
          (match st with Some st -> Hashtbl.replace h2_table key st | None -> Hashtbl.remove h2_table key);
          Condition.broadcast h2_changed) in
      match
        let n = Net.connect () in
        let s = Net.call n (Net.Connect_h2 (host, port)) in
        let alpn = try Net.call n (Net.Alpn s) with Ipc.Remote_error _ -> "" in
        if alpn = "h2" then H2 (Http2.connect n s, ref (Mynos.uptime ()))
        else ((try Net.call n (Net.Close s) with _ -> ()); H2_no)
      with
      | st -> settle (Some st); (match st with H2 (c, _) -> Some c | _ -> None)
      | exception Ipc.Remote_error (_, "unknown request") -> h2_off := true; settle (Some H2_no); None
      | exception Ipc.Remote_error (_, m) -> settle None; raise (Error m)
      | exception Http2.Error m -> settle None; raise (Error m)
      | exception e -> settle None; raise e
  end

let request_once ?net ?meth ?(headers = []) ?body ?(timeout = 30000) ?max_body ?stream url =
  let tls, host, port, path = parse_url url in
  let via_h2 () =
    match h2_conn host port with
    | None -> None
    | Some c ->
      let meth = match meth, body with
        | Some m, _ -> m | None, Some _ -> "POST" | None, None -> "GET" in
      let has h = List.exists (fun (k, _) -> lower k = h) headers in
      let headers = headers
                    @ (if has "user-agent" then [] else [ ("user-agent", "MyNOS") ])
                    @ (match body with
                        | Some d when not (has "content-length") -> [ ("content-length", string_of_int (String.length d)) ]
                        | None when (meth = "POST" || meth = "PUT") && not (has "content-length") -> [ ("content-length", "0") ]
                        | _ -> []) in
      let authority = if port = 443 then host else Printf.sprintf "%s:%d" host port in
      let go c = Http2.request c ~meth ~scheme:"https" ~authority ~path ~headers ?body ~timeout ?max_body ?stream () in
      let answer (status, hs, b, cut) = { status; reason = ""; headers = hs; body = b; truncated = cut } in
      (* (a stream the server did not process: once more, on a new connection) *)
      match go c with
      | r -> Some (answer r)
      | exception Http2.Retry ->
        h2_drop (lower host, port) c;
        (match h2_conn host port with
         | Some c2 -> (try Some (answer (go c2)) with Http2.Retry -> raise (Error "HTTP/2: the request was refused") | Http2.Error m -> raise (Error m))
         | None -> None)
      | exception Http2.Error m -> raise (Error m) in
  match if tls then via_h2 () else None with
  | Some r -> r
  | None -> request_http1 ?net ?meth ~headers ?body ~timeout ?max_body ?stream url

let resolve url location =
  let l = String.trim location in
  let has p = String.length l >= String.length p
              && lower (String.sub l 0 (String.length p)) = p in
  if has "http://" || has "https://" then l
  else
    let tls, host, port, path = parse_url url in
    let scheme = if tls then "https" else "http" in
    let authority = if tls && port = 443 || not tls && port = 80 then host
      else Printf.sprintf "%s:%d" host port in
    if String.length l >= 2 && String.sub l 0 2 = "//" then scheme ^ ":" ^ l
    else if l <> "" && l.[0] = '/' then Printf.sprintf "%s://%s%s" scheme authority l
    else
      let path = match String.index_opt path '?' with
        | Some i -> String.sub path 0 i | None -> path in
      let dir = String.sub path 0 (String.rindex path '/' + 1) in
      Printf.sprintf "%s://%s%s%s" scheme authority dir l

(* the headers that carry a credential: not sent to another host *)
let credential (k, _) =
  List.mem (lower k) [ "authorization"; "proxy-authorization"; "cookie"; "x-api-key" ]

let host_of url = let _, h, p, _ = parse_url url in (lower h, p)

(* redirects (301, 302, 303, 307, 308) followed, at most [redirects] (0:
   the redirect is the answer; a browser follows them itself, by the
   Fetch Standard's steps: Ariadne) *)
let request ?net ?meth ?(headers = []) ?body ?timeout ?max_body ?stream ?(redirects = 5) url =
  let rec go url meth headers body left =
    let r = request_once ?net ?meth ?body ~headers ?timeout ?max_body ?stream url in
    match r.status, header "location" r with
    | (301 | 302 | 303 | 307 | 308), Some loc when left > 0 ->
      let next = resolve url loc in
      (* 303, and 301 or 302 after another method than GET or HEAD
         (what browsers do): a GET without a body; 307 and 308 repeat
         the request as it was *)
      let meth, body =
        match r.status, meth with
        | (307 | 308), _ -> meth, body
        | 303, Some "HEAD" -> meth, None
        | 303, _ -> Some "GET", None
        | _, (None | Some "GET" | Some "HEAD") -> meth, None
        | _, Some _ -> Some "GET", None in
      let headers =
        List.filter (fun (k, _) -> body <> None || lower k <> "content-length") headers in
      let headers =
        if host_of next = host_of url then headers
        else List.filter (fun h -> not (credential h)) headers in
      go next meth headers body (left - 1)
    | (301 | 302 | 303 | 307 | 308), Some _ when redirects > 0 -> error "%s: too many redirects" url
    | _ -> r in
  go url meth headers body redirects

let get ?net ?headers ?timeout ?redirects url =
  request ?net ?headers ?timeout ?redirects url

let post ?net ?headers ?timeout ?redirects ~body url =
  request ?net ?meth:(Some "POST") ?headers ~body ?timeout ?redirects url
