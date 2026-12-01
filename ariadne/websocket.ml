(* WebSockets: the WHATWG WebSockets Standard's connections, by RFC 6455
   (its opening handshake, its frames, its closing handshake), over the
   net service (netd: TCP, TLS for wss:). Each connection a thread of its
   own (its own IPC handle): it polls its socket, reads frames, writes
   what the page queued. Its events wait for the page's prelude, which
   polls them (Dom_api's wsPoll). *)

(* ---- SHA-1 (FIPS 180-4): the handshake's Sec-WebSocket-Accept ---- *)
let sha1 s =
  let ( +% ) a b = (a + b) land 0xFFFFFFFF in
  let rol x n = ((x lsl n) lor (x lsr (32 - n))) land 0xFFFFFFFF in
  let ml = String.length s in
  let padded = Buffer.create (ml + 72) in
  Buffer.add_string padded s;
  Buffer.add_char padded '\x80';
  while (Buffer.length padded + 8) mod 64 <> 0 do Buffer.add_char padded '\x00' done;
  let bits = ml * 8 in
  for i = 7 downto 0 do Buffer.add_char padded (Char.chr ((bits lsr (8 * i)) land 255)) done;
  let m = Buffer.contents padded in
  let h = [| 0x67452301; 0xEFCDAB89; 0x98BADCFE; 0x10325476; 0xC3D2E1F0 |] in
  let w = Array.make 80 0 in
  for blk = 0 to String.length m / 64 - 1 do
    for i = 0 to 15 do
      let o = blk * 64 + 4 * i in
      w.(i) <- (Char.code m.[o] lsl 24) lor (Char.code m.[o + 1] lsl 16) lor (Char.code m.[o + 2] lsl 8) lor Char.code m.[o + 3]
    done;
    for i = 16 to 79 do w.(i) <- rol (w.(i - 3) lxor w.(i - 8) lxor w.(i - 14) lxor w.(i - 16)) 1 done;
    let a = ref h.(0) and b = ref h.(1) and c = ref h.(2) and d = ref h.(3) and e = ref h.(4) in
    for i = 0 to 79 do
      let f, k =
        if i < 20 then ((!b land !c) lor ((lnot !b) land !d)) land 0xFFFFFFFF, 0x5A827999
        else if i < 40 then !b lxor !c lxor !d, 0x6ED9EBA1
        else if i < 60 then (!b land !c) lor (!b land !d) lor (!c land !d), 0x8F1BBCDC
        else !b lxor !c lxor !d, 0xCA62C1D6 in
      let t = rol !a 5 +% f +% !e +% k +% w.(i) in
      e := !d; d := !c; c := rol !b 30; b := !a; a := t
    done;
    h.(0) <- h.(0) +% !a; h.(1) <- h.(1) +% !b; h.(2) <- h.(2) +% !c; h.(3) <- h.(3) +% !d; h.(4) <- h.(4) +% !e
  done;
  String.init 20 (fun i -> Char.chr ((h.(i / 4) lsr (8 * (3 - i mod 4))) land 255))

(* ---- a connection ---- *)
type event =
  | Opened of string * string            (* the protocol, the extensions *)
  | Text of string
  | Binary of string
  | Sent of int                          (* bytes written: bufferedAmount's *)
  | Error_
  | Closed of int * string * bool        (* code, reason, clean *)

type conn = {
  m : Mutex.t;
  events : event Queue.t;
  out : (int * string) Queue.t;          (* opcode, payload *)
  mutable close_asked : (int * string) option;
  mutable dropped : bool;                (* the page gone: end at once *)
}

let conns : (int, conn) Hashtbl.t = Hashtbl.create 8
let conns_lock = Mutex.create ()
let next_id = ref 0
let log = ref (fun (_ : string) -> ())

let push c e = Mutex.protect c.m (fun () -> Queue.push e c.events)

(* a frame from the client: FIN, the opcode, masked (RFC 6455 5.3) *)
let frame op payload =
  let n = String.length payload in
  let b = Buffer.create (n + 14) in
  Buffer.add_char b (Char.chr (0x80 lor op));
  if n < 126 then Buffer.add_char b (Char.chr (0x80 lor n))
  else if n < 65536 then (Buffer.add_char b (Char.chr (0x80 lor 126)); Buffer.add_uint16_be b n)
  else (Buffer.add_char b (Char.chr (0x80 lor 127)); Buffer.add_int64_be b (Int64.of_int n));
  let key = String.init 4 (fun _ -> Char.chr (Random.int 256)) in
  Buffer.add_string b key;
  String.iteri (fun i ch -> Buffer.add_char b (Char.chr (Char.code ch lxor Char.code key.[i land 3]))) payload;
  Buffer.contents b

let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

let find_sub s sub =
  let n = String.length s and k = String.length sub in
  let rec go i = if i + k > n then None else if String.sub s i k = sub then Some i else go (i + 1) in
  go 0

let run c id url protocols origin =
  let fail ?(code = 1006) why =
    !log (Printf.sprintf "websocket %s: %s" url why);
    push c Error_; push c (Closed (code, "", false)) in
  match Url.scheme_of url with
  | Some ("ws" | "wss" as scheme) ->
    let tls = scheme = "wss" in
    let http_url = (if tls then "https" else "http") ^ String.sub url (String.length scheme) (String.length url - String.length scheme) in
    (match Http.parse_url http_url with
     | exception _ -> fail "not a URL"
     | (_, host, port, path) ->
       let net = Net.connect () in
       let call r = Net.call net r in
       (match (if tls then call (Net.Connect_tls (host, port)) else call (Net.Connect (call (Net.Resolve host), port))) with
        | exception e -> fail ("no connection: " ^ Printexc.to_string e)
        | s ->
          let send d = ignore (call (Net.Send (s, d))) in
          let closed = ref false in
          let finish () = if not !closed then (closed := true; (try call (Net.Close s) with _ -> ())) in
          (try
             (* the opening handshake (4.1) *)
             let key = Svg.base64 (String.init 16 (fun _ -> Char.chr (Random.int 256))) in
             let host_h = if (tls && port = 443) || (not tls && port = 80) then host else Printf.sprintf "%s:%d" host port in
             let b = Buffer.create 512 in
             Printf.bprintf b "GET %s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" path host_h;
             Printf.bprintf b "Sec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\nOrigin: %s\r\nUser-Agent: %s\r\n" key origin Loader.user_agent;
             if protocols <> [] then Printf.bprintf b "Sec-WebSocket-Protocol: %s\r\n" (String.concat ", " protocols);
             (match Loader.cookie_header http_url with Some ck -> Printf.bprintf b "Cookie: %s\r\n" ck | None -> ());
             Buffer.add_string b "Pragma: no-cache\r\nCache-Control: no-cache\r\n\r\n";
             call (Net.Set_timeout (s, 20000));
             send (Buffer.contents b);
             let inbuf = Buffer.create 4096 in
             let rec head () =
               let all = Buffer.contents inbuf in
               match find_sub all "\r\n\r\n" with
               | Some i -> (String.sub all 0 i, String.sub all (i + 4) (String.length all - i - 4))
               | None ->
                 (match call (Net.Recv (s, 16384)) with
                  | "" -> failwith "the server ended the connection"
                  | d -> Buffer.add_string inbuf d; if Buffer.length inbuf > 65536 then failwith "a head too long"; head ()) in
             let h, rest = head () in
             let lines = String.split_on_char '\n' h |> List.map String.trim in
             let status = match lines with l :: _ -> l | [] -> "" in
             let headers = List.filter_map (fun l -> match String.index_opt l ':' with
                 | Some i -> Some (String.lowercase_ascii (String.trim (String.sub l 0 i)), String.trim (String.sub l (i + 1) (String.length l - i - 1)))
                 | None -> None) (List.tl lines) in
             let hd k = List.assoc_opt k headers in
             List.iter (fun (k, v) -> if k = "set-cookie" then Loader.store_cookie http_url v) headers;
             let lc = Option.map String.lowercase_ascii in
             if not (String.length status >= 12 && String.sub status 9 3 = "101") then failwith ("the server answered " ^ status)
             else if lc (hd "upgrade") <> Some "websocket" then failwith "no Upgrade: websocket"
             else if not (match lc (hd "connection") with
                 | Some v -> List.exists (fun t -> String.trim t = "upgrade") (String.split_on_char ',' v) | None -> false)
             then failwith "no Connection: upgrade"
             else if hd "sec-websocket-accept" <> Some (Svg.base64 (sha1 (key ^ guid))) then failwith "a wrong Sec-WebSocket-Accept"
             else if (match hd "sec-websocket-extensions" with Some v -> String.trim v <> "" | None -> false) then failwith "extensions not asked for"
             else begin
               let proto = Option.value (hd "sec-websocket-protocol") ~default:"" in
               if proto <> "" && not (List.mem proto protocols) then failwith "a protocol not asked for";
               push c (Opened (proto, ""));
               (* the frames, both ways *)
               call (Net.Set_timeout (s, 0));
               let buf = Buffer.create 4096 in
               Buffer.add_string buf rest;
               let frag = Buffer.create 256 and frag_op = ref 0 in
               let sent_close = ref false and got_close = ref None in
               let close_deadline = ref infinity in
               let flush_out () =
                 let q = Mutex.protect c.m (fun () -> let l = List.of_seq (Queue.to_seq c.out) in Queue.clear c.out; l) in
                 List.iter (fun (op, p) -> if not !sent_close then begin
                       send (frame op p);
                       if op = 8 then (sent_close := true; close_deadline := Unix.gettimeofday () +. 5.)
                       else push c (Sent (String.length p))
                     end) q;
                 (match Mutex.protect c.m (fun () -> let a = c.close_asked in c.close_asked <- None; a) with
                  | Some (code, reason) when not !sent_close ->
                    let p = if code = 0 then "" else (let b = Buffer.create 2 in Buffer.add_uint16_be b code; Buffer.contents b ^ reason) in
                    send (frame 8 p); sent_close := true; close_deadline := Unix.gettimeofday () +. 5.
                  | _ -> ()) in
               (* one frame from [buf], if whole: (fin, opcode, payload) *)
               let take () =
                 let d = Buffer.contents buf in
                 let n = String.length d in
                 if n < 2 then None else
                   let b0 = Char.code d.[0] and b1 = Char.code d.[1] in
                   if b1 land 0x80 <> 0 then failwith "a masked frame from the server";
                   if b0 land 0x70 <> 0 then failwith "reserved bits set";
                   let len7 = b1 land 0x7f in
                   let hl, len =
                     if len7 < 126 then (2, len7)
                     else if len7 = 126 then (4, if n >= 4 then String.get_uint16_be d 2 else -1)
                     else (10, if n >= 10 then Int64.to_int (String.get_int64_be d 2) else -1) in
                   if len < 0 || n < hl + len then None
                   else begin
                     let p = String.sub d hl len in
                     Buffer.clear buf; Buffer.add_string buf (String.sub d (hl + len) (n - hl - len));
                     Some (b0 land 0x80 <> 0, b0 land 0x0f, p)
                   end in
               let rec frames () =
                 match take () with
                 | None -> ()
                 | Some (fin, op, p) ->
                   (match op with
                    | 0x0 ->
                      if !frag_op = 0 then failwith "a continuation with nothing to continue";
                      Buffer.add_string frag p;
                      if fin then begin
                        let data = Buffer.contents frag in
                        push c (if !frag_op = 1 then Text data else Binary data);
                        Buffer.clear frag; frag_op := 0
                      end
                    | 0x1 | 0x2 ->
                      if !frag_op <> 0 then failwith "a new message inside a fragmented one";
                      if fin then push c (if op = 1 then Text p else Binary p)
                      else (frag_op := op; Buffer.clear frag; Buffer.add_string frag p)
                    | 0x8 ->
                      let code = if String.length p >= 2 then String.get_uint16_be p 0 else 1005 in
                      let reason = if String.length p > 2 then String.sub p 2 (String.length p - 2) else "" in
                      got_close := Some (code, reason);
                      if not !sent_close then (send (frame 8 (if String.length p >= 2 then String.sub p 0 2 else "")); sent_close := true)
                    | 0x9 -> send (frame 0xA p)
                    | 0xA -> ()
                    | _ -> failwith "an unknown opcode");
                   if !got_close = None then frames () in
               let rec loop () =
                 if c.dropped then ()
                 else begin
                   flush_out ();
                   if !got_close <> None then ()
                   else if Unix.gettimeofday () > !close_deadline then ()
                   else begin
                     let flags = match call (Net.Poll ([ (s, 1) ], 40)) with f :: _ -> f | [] -> 0 in
                     if flags land 8 <> 0 then failwith "the connection failed"
                     else if flags land (1 lor 4) <> 0 then begin
                       match call (Net.Recv (s, 16384)) with
                       | "" -> ()
                       | d -> Buffer.add_string buf d; frames (); loop ()
                     end else loop ()
                   end
                 end in
               loop ();
               finish ();
               match !got_close with
               | Some (code, reason) -> push c (Closed (code, reason, true))
               | None -> if not c.dropped then push c (Closed (1006, "", false))
             end
           with e ->
             finish ();
             fail (match e with Failure m -> m | Ipc.Remote_error (_, m) -> m | e -> Printexc.to_string e)));
       ignore id)
  | _ -> fail "not a ws: or wss: URL"

(* the page's operations (Dom_api's): open, send, close, its events *)
let call ~origin op args =
  match op, args with
  | "wsOpen", url :: protocols ->
    let c = { m = Mutex.create (); events = Queue.create (); out = Queue.create (); close_asked = None; dropped = false } in
    let id = Mutex.protect conns_lock (fun () -> incr next_id; Hashtbl.replace conns !next_id c; !next_id) in
    ignore (Thread.create (fun () -> run c id url (List.filter (( <> ) "") protocols) origin) ());
    [ string_of_int id ]
  | "wsSend", [ id; kind; data ] ->
    (match Mutex.protect conns_lock (fun () -> Hashtbl.find_opt conns (int_of_string id)) with
     | Some c ->
       (* (binary: the prelude's wire bytes) *)
       Mutex.protect c.m (fun () -> Queue.push ((if kind = "t" then (1, data) else (2, Dom_api.bytes_of data))) c.out); []
     | None -> [])
  | "wsClose", [ id; code; reason ] ->
    (match Mutex.protect conns_lock (fun () -> Hashtbl.find_opt conns (int_of_string id)) with
     | Some c -> Mutex.protect c.m (fun () -> c.close_asked <- Some (int_of_string code, reason)); []
     | None -> [])
  | "wsDrop", [ id ] ->
    (match Mutex.protect conns_lock (fun () -> let c = Hashtbl.find_opt conns (int_of_string id) in Hashtbl.remove conns (int_of_string id); c) with
     | Some c -> c.dropped <- true; []
     | None -> [])
  | "wsPoll", [ id ] ->
    (match Mutex.protect conns_lock (fun () -> Hashtbl.find_opt conns (int_of_string id)) with
     | Some c ->
       let evs = Mutex.protect c.m (fun () -> let l = List.of_seq (Queue.to_seq c.events) in Queue.clear c.events; l) in
       List.concat_map (function
           | Opened (p, x) -> [ "open"; p; x ]
           | Text d -> [ "text"; d ]
           | Binary d -> [ "binary"; Dom_api.wire_of_bytes d ]
           | Sent n -> [ "sent"; string_of_int n ]
           | Error_ -> [ "error" ]
           | Closed (code, reason, clean) ->
             Mutex.protect conns_lock (fun () -> Hashtbl.remove conns (int_of_string id));
             [ "close"; string_of_int code; reason; (if clean then "1" else "0") ]) evs
     | None -> [])
  | _ -> failwith ("websocket: " ^ op)
