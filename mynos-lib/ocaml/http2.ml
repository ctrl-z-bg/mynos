(* HTTP/2 (RFC 9113) over a TLS connection whose server chose it (ALPN
   h2: Net.Connect_h2, Net.Alpn): one connection per server, its requests
   streams side by side on it.

   No thread of its own (the library's programs need not link threads): a
   request waiting for its answer reads the connection itself, for all its
   streams, while the others wait; it gives the reading up after each read
   (at most a second: the socket's timeout), so that each waiting request
   sees its own deadline. Frames are written whole, one writer at a time,
   on a channel to netd of their own (the reader blocks on its own).

   Flow control (6.9): this side's windows large (a stream's 4 MB, the
   connection's 16 MB), opened again as data comes; the server's honoured
   for request bodies (a request waits for room). Server push off. A
   stream the server did not process (GOAWAY past it, REFUSED_STREAM, the
   connection ended before its answer began) raises Retry: the caller may
   send it again on another connection. *)

exception Error of string
exception Retry

let error fmt = Printf.ksprintf (fun s -> raise (Error s)) fmt

let lower = String.lowercase_ascii

(* frame types (6) and flags *)
let t_data = 0 and t_headers = 1 and t_rst = 3 and t_settings = 4 and t_push = 5
and t_ping = 6 and t_goaway = 7 and t_window = 8 and t_continuation = 9
let f_end_stream = 0x1 and f_ack = 0x1 and f_end_headers = 0x4 and f_padded = 0x8 and f_priority = 0x20

let our_stream_window = 4 * 1024 * 1024
let our_conn_window = 16 * 1024 * 1024

type stream = {
  id : int;
  mutable status : int;
  mutable headers : (string * string) list;
  mutable got_headers : bool;
  body : Buffer.t;                  (* come, not taken yet *)
  mutable ended : bool;             (* END_STREAM *)
  mutable reset : string option;    (* RST_STREAM's error, the connection's end *)
  mutable retry : bool;             (* not processed: may be sent again *)
  mutable send_window : int;
}

type conn = {
  rnet : Net.t;                     (* the reader's channel to netd *)
  wnet : Net.t;                     (* the writers' *)
  sock : int;
  m : Mutex.t;
  cond : Condition.t;
  wlock : Mutex.t;
  streams : (int, stream) Hashtbl.t;
  mutable next_id : int;
  mutable reading : bool;
  mutable closed : string option;
  mutable goaway : int option;      (* the last stream the server will process *)
  mutable send_window : int;
  mutable peer_initial_window : int;
  mutable peer_max_frame : int;
  mutable peer_max_streams : int;
  mutable active : int;
  mutable inbuf : string;
  dec : Hpack.decoder;
  mutable cont : (int * Buffer.t * bool) option;   (* a header block continued (stream, block, END_STREAM) *)
  mutable unacked_conn : int;
}

(* (ids under 2^30, not 2^31: on the i386 an int stops there, and 0x7fff0000
   was negative: no connection was ever usable) *)
let usable c = c.closed = None && c.goaway = None && c.next_id < 0x3fff0000

(* ---- frames out ---- *)
let be32 b v = Buffer.add_char b (Char.chr ((v lsr 24) land 255)); Buffer.add_char b (Char.chr ((v lsr 16) land 255));
  Buffer.add_char b (Char.chr ((v lsr 8) land 255)); Buffer.add_char b (Char.chr (v land 255))

let frame ty flags sid payload =
  let b = Buffer.create (9 + String.length payload) in
  let n = String.length payload in
  Buffer.add_char b (Char.chr ((n lsr 16) land 255)); Buffer.add_char b (Char.chr ((n lsr 8) land 255));
  Buffer.add_char b (Char.chr (n land 255));
  Buffer.add_char b (Char.chr ty); Buffer.add_char b (Char.chr flags);
  be32 b sid;
  Buffer.add_string b payload;
  Buffer.contents b

let u32 v = let b = Buffer.create 4 in be32 b v; Buffer.contents b

let send_raw c data =
  try ignore (Net.call c.wnet (Net.Send (c.sock, data)))
  with Ipc.Remote_error (_, m) -> raise (Error m)

(* frames written whole, in order (the caller does not hold [m]) *)
let write c frames = Mutex.protect c.wlock (fun () -> send_raw c (String.concat "" frames))

let fail_all c why =
  Mutex.protect c.m (fun () ->
      if c.closed = None then c.closed <- Some why;
      Hashtbl.iter (fun _ st ->
          if not st.ended && st.reset = None then begin
            (* (no answer begun: the server never saw it, or it may be sent again) *)
            if not st.got_headers then st.retry <- true;
            st.reset <- Some why
          end) c.streams;
      Condition.broadcast c.cond)

(* ---- frames in (under the reading role; [m] taken for the shared state) ---- *)
(* 32 bits; on the i386, whose ints have 31, a number from 2^30 is the largest
   int (a window, a limit of streams, GOAWAY's last one: "as many as you like") *)
let get32 s i =
  if Sys.int_size < 32 && Char.code s.[i] >= 0x40 then max_int
  else (Char.code s.[i] lsl 24) lor (Char.code s.[i + 1] lsl 16) lor (Char.code s.[i + 2] lsl 8) lor Char.code s.[i + 3]

(* 31 bits, the first one not looked at (a stream's id, a window's increment) *)
let get31 s i =
  if Sys.int_size < 32 && Char.code s.[i] land 0x7f >= 0x40 then max_int
  else ((Char.code s.[i] land 0x7f) lsl 24) lor (Char.code s.[i + 1] lsl 16) lor (Char.code s.[i + 2] lsl 8) lor Char.code s.[i + 3]

(* a window and what is added to it, not past the largest int *)
let add a b = if b > 0 && a > max_int - b then max_int else a + b

let header_block_done c sid block end_stream =
  let fields = try Hpack.decode c.dec block with Hpack.Error m -> fail_all c ("HTTP/2: " ^ m); [] in
  Mutex.protect c.m (fun () ->
      match Hashtbl.find_opt c.streams sid with
      | None -> ()
      | Some st ->
        let status = match List.assoc_opt ":status" fields with Some v -> int_of_string_opt v | None -> None in
        (match status with
         (* (an informational answer, 1xx: the final one follows) *)
         | Some s when s >= 100 && s < 200 -> ()
         | Some s when not st.got_headers ->
           st.status <- s; st.got_headers <- true;
           st.headers <- List.filter_map (fun (k, v) ->
               if String.length k > 0 && k.[0] = ':' then None else Some (lower k, v)) fields
         | _ -> ()  (* trailers *));
        if end_stream then st.ended <- true;
        Condition.broadcast c.cond)

let settings_in c payload =
  let n = String.length payload / 6 in
  Mutex.protect c.m (fun () ->
      for i = 0 to n - 1 do
        let id = (Char.code payload.[6 * i] lsl 8) lor Char.code payload.[6 * i + 1] in
        let v = get32 payload (6 * i + 2) in
        match id with
        | 0x3 -> c.peer_max_streams <- v
        | 0x4 ->
          (* (a new initial window: the open streams' moved by the difference, 6.9.2) *)
          let d = v - c.peer_initial_window in
          c.peer_initial_window <- v;
          Hashtbl.iter (fun _ (st : stream) -> st.send_window <- add st.send_window d) c.streams
        | 0x5 -> c.peer_max_frame <- v
        | _ -> ()
      done;
      Condition.broadcast c.cond)

let process_frame c ty flags sid payload =
  let acks = ref [] in
  if ty = t_data then begin
    let data =
      if flags land f_padded <> 0 && String.length payload > 0 then
        let pad = Char.code payload.[0] in String.sub payload 1 (max 0 (String.length payload - 1 - pad))
      else payload in
    let len = String.length payload in
    Mutex.protect c.m (fun () ->
        (match Hashtbl.find_opt c.streams sid with
         | Some st when st.reset = None ->
           Buffer.add_string st.body data;
           if flags land f_end_stream <> 0 then st.ended <- true;
           (* (the stream's window opened again as it fills: what comes is taken) *)
           if len > 0 && not st.ended then acks := frame t_window 0 sid (u32 len) :: !acks
         | _ -> ());
        c.unacked_conn <- c.unacked_conn + len;
        if c.unacked_conn >= our_conn_window / 4 then begin
          acks := frame t_window 0 0 (u32 c.unacked_conn) :: !acks; c.unacked_conn <- 0
        end;
        Condition.broadcast c.cond)
  end else if ty = t_headers then begin
    let p = ref 0 and stop = ref (String.length payload) in
    if flags land f_padded <> 0 && String.length payload > 0 then (stop := !stop - Char.code payload.[0]; p := 1);
    if flags land f_priority <> 0 then p := !p + 5;
    let frag = if !stop > !p then String.sub payload !p (!stop - !p) else "" in
    let end_stream = flags land f_end_stream <> 0 in
    if flags land f_end_headers <> 0 then header_block_done c sid frag end_stream
    else (let b = Buffer.create 1024 in Buffer.add_string b frag; c.cont <- Some (sid, b, end_stream))
  end else if ty = t_continuation then begin
    match c.cont with
    | Some (s, b, es) when s = sid ->
      Buffer.add_string b payload;
      if flags land f_end_headers <> 0 then (c.cont <- None; header_block_done c sid (Buffer.contents b) es)
    | _ -> fail_all c "HTTP/2: a CONTINUATION out of place"
  end else if ty = t_rst then begin
    let code = if String.length payload >= 4 then get32 payload 0 else 0 in
    Mutex.protect c.m (fun () ->
        (match Hashtbl.find_opt c.streams sid with
         | Some st when not st.ended ->
           (* (REFUSED_STREAM: not processed, 8.7) *)
           if code = 0x7 then st.retry <- true;
           st.reset <- Some (Printf.sprintf "HTTP/2: the stream reset (error %d)" code)
         | _ -> ());
        Condition.broadcast c.cond)
  end else if ty = t_settings then begin
    if flags land f_ack = 0 then (settings_in c payload; acks := frame t_settings f_ack 0 "" :: !acks)
  end else if ty = t_ping then begin
    if flags land f_ack = 0 then acks := frame t_ping f_ack 0 payload :: !acks
  end else if ty = t_goaway then begin
    let last = if String.length payload >= 4 then get31 payload 0 else 0 in
    Mutex.protect c.m (fun () ->
        c.goaway <- Some last;
        Hashtbl.iter (fun id st ->
            if id > last && not st.ended && st.reset = None then (st.retry <- true; st.reset <- Some "HTTP/2: GOAWAY")) c.streams;
        Condition.broadcast c.cond)
  end else if ty = t_window then begin
    let inc = if String.length payload >= 4 then get31 payload 0 else 0 in
    Mutex.protect c.m (fun () ->
        (if sid = 0 then c.send_window <- add c.send_window inc
         else match Hashtbl.find_opt c.streams sid with
           | Some st -> st.send_window <- add st.send_window inc
           | None -> ());
        Condition.broadcast c.cond)
  end else if ty = t_push then
    (* (push is off: a promise is a protocol error, 8.4) *)
    fail_all c "HTTP/2: a PUSH_PROMISE with push off";
  (* (PRIORITY and unknown types: ignored, 5.5) *)
  List.rev !acks

(* one read, its whole frames processed; [false] once the connection is gone *)
let read_once c =
  match Net.call c.rnet (Net.Recv (c.sock, 65536)) with
  | "" -> fail_all c "HTTP/2: the connection ended"; false
  | exception Ipc.Remote_error (_, "timeout") -> true
  | exception Ipc.Remote_error (_, m) -> fail_all c m; false
  | data ->
    let s = c.inbuf ^ data in
    let pos = ref 0 and acks = ref [] in
    let n = String.length s in
    while !pos + 9 <= n && (let len = (Char.code s.[!pos] lsl 16) lor (Char.code s.[!pos + 1] lsl 8) lor Char.code s.[!pos + 2] in
                             !pos + 9 + len <= n) do
      let len = (Char.code s.[!pos] lsl 16) lor (Char.code s.[!pos + 1] lsl 8) lor Char.code s.[!pos + 2] in
      let ty = Char.code s.[!pos + 3] and flags = Char.code s.[!pos + 4] in
      let sid = get31 s (!pos + 5) in
      let payload = String.sub s (!pos + 9) len in
      pos := !pos + 9 + len;
      acks := !acks @ process_frame c ty flags sid payload
    done;
    c.inbuf <- String.sub s !pos (n - !pos);
    if !acks <> [] then (try write c !acks with Error m -> fail_all c m);
    c.closed = None

(* wait until [ready ()] (under [m]), reading the connection in turn; the
   caller holds [m] and has it back after. [deadline]: past it, false *)
let await c ~deadline ready =
  let rec loop () =
    if ready () then true
    else if Mynos.uptime () > deadline then false
    else if not c.reading then begin
      c.reading <- true;
      Mutex.unlock c.m;
      let alive = (try read_once c with e -> Mutex.lock c.m; c.reading <- false; Condition.broadcast c.cond; raise e) in
      Mutex.lock c.m;
      c.reading <- false;
      Condition.broadcast c.cond;
      ignore alive;
      loop ()
    end else (Condition.wait c.cond c.m; loop ()) in
  loop ()

(* ---- the connection ---- *)
let preface = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"

let settings_payload =
  let b = Buffer.create 18 in
  let s id v = Buffer.add_char b (Char.chr (id lsr 8)); Buffer.add_char b (Char.chr (id land 255)); be32 b v in
  s 0x2 0;                       (* ENABLE_PUSH: off *)
  s 0x4 our_stream_window;       (* INITIAL_WINDOW_SIZE *)
  Buffer.contents b

(* a connection on [sock] (its TLS done, ALPN h2), [net] its channel *)
let connect net sock =
  let c = { rnet = net; wnet = Net.connect (); sock; m = Mutex.create (); cond = Condition.create (); wlock = Mutex.create ();
            streams = Hashtbl.create 16; next_id = 1; reading = false; closed = None; goaway = None;
            send_window = 65535; peer_initial_window = 65535; peer_max_frame = 16384; peer_max_streams = 100;
            active = 0; inbuf = ""; dec = Hpack.decoder (); cont = None; unacked_conn = 0 } in
  (try Net.call net (Net.Set_timeout (sock, 1000)) with Ipc.Remote_error (_, m) -> raise (Error m));
  write c [ preface; frame t_settings 0 0 settings_payload; frame t_window 0 0 (u32 (our_conn_window - 65535)) ];
  c

let close c =
  (try write c [ frame t_goaway 0 0 (u32 0 ^ u32 0) ] with _ -> ());
  fail_all c "HTTP/2: closed";
  (try Net.call c.rnet (Net.Close c.sock) with _ -> ())

(* the request's header fields (8.3): pseudo-headers first, names in
   lower case, the connection's own fields left out (8.2.2) *)
let request_fields ~meth ~scheme ~authority ~path headers =
  let skip = [ "connection"; "keep-alive"; "proxy-connection"; "transfer-encoding"; "upgrade"; "host" ] in
  let authority = match List.find_opt (fun (k, _) -> lower k = "host") headers with Some (_, v) -> v | None -> authority in
  [ (":method", meth); (":scheme", scheme); (":authority", authority); (":path", path) ]
  @ List.filter_map (fun (k, v) ->
      let k = lower k in
      if List.mem k skip || (k = "te" && lower (String.trim v) <> "trailers") then None else Some (k, v)) headers

(* a request on the connection: (status, headers, body, truncated).
   [timeout] (ms) bounds each wait for the server; [max_body]: past it,
   the stream cancelled, the answer truncated; [stream]: as Http's *)
let request c ~meth ~scheme ~authority ~path ~headers ?body ?(timeout = 30000) ?max_body ?stream () =
  let fields = request_fields ~meth ~scheme ~authority ~path headers in
  let block = Hpack.encode fields in
  let no_body = match body with None | Some "" -> true | Some _ -> false in
  let wait_s = float timeout /. 1000. in
  (* its id and its HEADERS sent in the order of the ids (5.1.1): under the writers' lock *)
  let st =
    Mutex.lock c.m;
    if not (await c ~deadline:(Mynos.uptime () +. wait_s) (fun () -> not (usable c) || c.active < c.peer_max_streams)) then
      (Mutex.unlock c.m; error "timeout");
    if not (usable c) then (Mutex.unlock c.m; raise Retry);
    c.active <- c.active + 1;
    Mutex.unlock c.m;
    Mutex.protect c.wlock (fun () ->
        let st = Mutex.protect c.m (fun () ->
            let st = { id = c.next_id; status = 0; headers = []; got_headers = false; body = Buffer.create 4096;
                       ended = false; reset = None; retry = false; send_window = c.peer_initial_window } in
            c.next_id <- c.next_id + 2;
            Hashtbl.replace c.streams st.id st;
            st) in
        let max = c.peer_max_frame in
        let rec frames pos first acc =
          let left = String.length block - pos in
          let n = min left max in
          let last = n = left in
          let flags = (if last then f_end_headers else 0) lor (if first && no_body then f_end_stream else 0) in
          let f = frame (if first then t_headers else t_continuation) flags st.id (String.sub block pos n) in
          if last then List.rev (f :: acc) else frames (pos + n) false (f :: acc) in
        (try send_raw c (String.concat "" (frames 0 true [])) with Error m -> fail_all c m);
        st) in
  let finish () = Mutex.protect c.m (fun () -> Hashtbl.remove c.streams st.id; c.active <- c.active - 1; Condition.broadcast c.cond) in
  let cancel () = (try write c [ frame t_rst 0 st.id (u32 0x8) ] with _ -> ()) in
  match
    (* the body, in DATA frames as the server's windows allow (6.9.1) *)
    (match body with
     | Some b when b <> "" ->
       let pos = ref 0 and n = String.length b in
       while !pos < n do
         Mutex.lock c.m;
         let room () = min c.send_window st.send_window in
         if not (await c ~deadline:(Mynos.uptime () +. wait_s) (fun () -> room () > 0 || st.reset <> None || c.closed <> None)) then
           (Mutex.unlock c.m; error "timeout");
         if st.reset <> None then (Mutex.unlock c.m; if st.retry then raise Retry else error "%s" (Option.get st.reset));
         let k = min (min (room ()) c.peer_max_frame) (n - !pos) in
         c.send_window <- c.send_window - k; st.send_window <- st.send_window - k;
         Mutex.unlock c.m;
         let last = !pos + k = n in
         write c [ frame t_data (if last then f_end_stream else 0) st.id (String.sub b !pos k) ];
         pos := !pos + k
       done
     | _ -> ());
    (* the answer: its head, then its body (taken as it comes) *)
    let writer = ref None and decided = ref false and cut = ref false in
    let out = Buffer.create 4096 in
    let rec loop () =
      Mutex.lock c.m;
      let progress () = st.ended || st.reset <> None || (st.got_headers && (not !decided || Buffer.length st.body > 0)) in
      if not (await c ~deadline:(Mynos.uptime () +. wait_s) progress) then (Mutex.unlock c.m; cancel (); error "timeout");
      let data = Buffer.contents st.body in
      Buffer.clear st.body;
      let ended = st.ended and reset = st.reset and retry = st.retry and got = st.got_headers in
      Mutex.unlock c.m;
      if got && not !decided then begin
        decided := true;
        match stream with
        | Some f -> writer := f st.status st.headers
        | None -> ()
      end;
      (match !writer with
       | Some w -> if data <> "" then w data
       | None -> Buffer.add_string out data);
      let over = match max_body, !writer with Some m, None -> Buffer.length out > m | _ -> false in
      if over then (cut := true; cancel ())
      else if ended then ()
      else match reset with
        | Some why ->
          if retry && not got then raise Retry
          else if got then cut := true
          else error "%s" why
        | None -> loop () in
    loop ();
    (st.status, st.headers, Buffer.contents out, !cut)
  with
  | r -> finish (); r
  | exception e -> finish (); raise e
