(* Typed IPC: see ipc.mli. *)

exception Remote_error of string * string
exception Protocol_error of string

type remote = { machine : string; key : string; rpid : int; program : string }

type caller = { pid : int; io : bool; remote : remote option Lazy.t }

let nobody = { pid = -1; io = false; remote = lazy None }

let remote c = try Lazy.force c.remote with _ -> None

(* ---- a caller from another machine (mynos-3vfk.4): its calls come
   through the IPC bridge, ipcd, which knows, for each channel it opened
   to a service here, the machine (its key verified) and the program
   there. A service asks it, through the name "ipc-caller" (protocol
   caller/1, Caller_protocol below), when the kernel says the caller is
   the process that registered that name. Written by hand here: Make,
   below, uses it. ---- *)

let caller_protocol = "caller/1"

let remote_codec =
  Wire.(conv (fun r -> ((r.machine, r.key), (r.rpid, r.program)))
          (fun ((machine, key), (rpid, program)) -> { machine; key; rpid; program })
          (pair (pair (field "machine" string) (field "key" string))
             (pair (field "pid" int) (field "program" string))))

(* the bridge's pid, asked of the registry at most every 2 s *)
let bridge = Atomic.make (-1, neg_infinity)

let bridge_pid () =
  let pid, at = Atomic.get bridge in
  let now = Mynos.uptime () in
  if now -. at < 2. then pid
  else begin
    let pid = match List.find_opt (fun (n, _, _) -> n = "ipc-caller") (Mynos.registered ()) with
      | Some (_, _, owner) -> owner
      | None -> -1
      | exception _ -> -1 in
    Atomic.set bridge (pid, now);
    pid
  end

(* [ch]: the service's end of the caller's channel; the bridge's end is
   the next id (the kernel's: the listener's end even, the connector's
   odd, doc/decisions/identity-and-permissions.md) *)
let who ch =
  match Mynos.connect (Mynos.lookup "ipc-caller") with
  | exception Mynos.Error _ -> None
  | c ->
    Fun.protect ~finally:(fun () -> try Mynos.free_channel c with Mynos.Error _ -> ()) (fun () ->
        let w = Wire.writer () in
        Wire.write w Wire.string caller_protocol;
        Wire.write w Wire.int 0;
        Wire.write w Wire.int ch;
        Mynos.send c (Wire.contents w);
        let r = Wire.reader (Mynos.recv ~timeout:10.0 c) in
        match Wire.read r Wire.int with
        | 0 -> Wire.read r (Wire.option remote_codec)
        | _ -> None)

let bridged c = c.pid >= 0 && c.pid = bridge_pid ()

(* the bridge, or a program it started to make the calls of a user's
   (doc/decisions/remote-users.md): a child of its, a user's own, for which
   the bridge answers too *)
let of_bridge pid =
  let b = bridge_pid () in
  b >= 0 && (pid = b || (match List.find_opt (fun p -> p.Mynos.p_pid = pid) (Mynos.processes ()) with
      | Some p -> p.Mynos.parent = b
      | None -> false
      | exception _ -> false))

let caller_of_channel ch =
  match Mynos.channel_peer ch with
  | exception Mynos.Error _ -> nobody
  | pid ->
    let io = match Mynos.process_info pid with Some i -> i.Mynos.io | None -> false in
    { pid; io; remote = lazy (if pid >= 0 && of_bridge pid then who ch else None) }

type request_doc = {
  case : int;
  name : string;
  doc : string;
  args : Wire.shape;
  reply : Wire.shape;
  safe : bool;
}

let request ?(safe = false) case name doc args reply =
  { case; name; doc; args = Wire.shape args; reply = Wire.shape reply; safe }

type description = {
  protocol : string;
  summary : string;
  requests : request_doc list;
}

let request_doc_codec =
  Wire.(conv
          (fun r -> ((r.case, r.name, r.doc), (r.args, r.reply, r.safe)))
          (fun ((case, name, doc), (args, reply, safe)) ->
             { case; name; doc; args; reply; safe })
          (pair (triple int string string) (triple shape_codec shape_codec bool)))

let description_codec =
  Wire.(conv (fun d -> (d.protocol, d.summary, d.requests))
          (fun (protocol, summary, requests) -> { protocol; summary; requests })
          (triple string string (list request_doc_codec)))

(* the request "describe": a protocol of its own, with nothing after its
   id; the reply, Ok description *)
let describe_id = "describe"

let describe ?(timeout = 1.0) name =
  let ch = Mynos.connect (Mynos.lookup name) in
  let answer =
    Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ())
      (fun () ->
         Mynos.send ch (Wire.to_string Wire.string describe_id);
         Mynos.recv ~timeout ch) in
  match Wire.of_string (Wire.result description_codec Wire.string) answer with
  | Ok d -> d
  | Error m -> raise (Remote_error (name, m))
  | exception Wire.Error e -> raise (Protocol_error (Printf.sprintf "%s: %s" name e))

module type PROTOCOL = sig
  val id : string
  val summary : string
  val requests : request_doc list
  type 'a request
  type packed = Request : 'a request -> packed
  val write_request : Wire.writer -> 'a request -> unit
  val read_request : Wire.reader -> packed
  val reply : 'a request -> 'a Wire.t
end

module Make (P : PROTOCOL) = struct
  type client = { name : string; mutable port : int }

  let connect name = { name; port = Mynos.lookup name }
  let service c = c.name

  let request_message req =
    let w = Wire.writer () in
    Wire.write w Wire.string P.id;
    P.write_request w req;
    Wire.contents w

  (* every reply: Ok value or Error message *)
  let reply_codec req = Wire.result (P.reply req) Wire.string

  let read_reply_of name msg req =
    match Wire.of_string (reply_codec req) msg with
    | Ok v -> v
    | Error m -> raise (Remote_error (name, m))
    | exception Wire.Error e ->
      raise (Protocol_error (Printf.sprintf "%s: %s" name e))

  let read_reply msg req = read_reply_of "" msg req

  (* a channel to the service: if its port is gone (the service ended), the
     service is looked up again by its name (init may be restarting it:
     up to 3 s) and connected once more. A request is never sent twice. *)
  let channel c =
    match Mynos.connect c.port with
    | ch -> ch
    | exception (Mynos.Error _ as e) ->
      let rec again tries =
        match Mynos.lookup c.name with
        | p when p <> c.port -> c.port <- p; Mynos.connect p
        | _ | exception Mynos.Error _ ->
          if tries = 0 then raise e else (Mynos.sleep 0.1; again (tries - 1)) in
      again 30

  let call c req =
    let msg = request_message req in
    let ch = channel c in
    let answer =
      Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ())
        (fun () -> Mynos.send ch msg; Mynos.recv ch) in
    read_reply_of c.name answer req

  type handler = { handle : 'a. caller -> 'a P.request -> 'a }

  let error m = Wire.to_string (Wire.result Wire.unit Wire.string) (Error m)

  let message = function
    | Failure m | Invalid_argument m | Sys_error m -> m
    | e -> Printexc.to_string e

  let answer_request (type a) ?(caller = nobody) h (req : a P.request) =
    match h.handle caller req with
    | v ->
      (try Wire.to_string (reply_codec req) (Ok v)
       with e -> error ("cannot encode the reply: " ^ message e))
    | exception e -> error (message e)

  let answer ?(caller = nobody) h msg =
    match
      let r = Wire.reader msg in
      let id = Wire.read r Wire.string in
      if id = describe_id && Wire.at_end r then
        Ok (Wire.to_string (Wire.result description_codec Wire.string)
              (Ok { protocol = P.id; summary = P.summary; requests = P.requests }))
      else if id <> P.id then Error (Printf.sprintf "protocol %S, expected %S" id P.id)
      else match P.read_request r with
        | P.Request req ->
          if not (Wire.at_end r) then Error "bytes left over in the request"
          else Ok (answer_request ~caller h req)
    with
    | Ok reply -> reply
    | Error m -> error m
    | exception Wire.Error m -> error ("malformed request: " ^ m)

  (* answering later: the request, or the reply to send at once *)
  let decode msg =
    match
      let r = Wire.reader msg in
      let id = Wire.read r Wire.string in
      if id = describe_id && Wire.at_end r then
        Error (Wire.to_string (Wire.result description_codec Wire.string)
                 (Ok { protocol = P.id; summary = P.summary; requests = P.requests }))
      else if id <> P.id then Error (error (Printf.sprintf "protocol %S, expected %S" id P.id))
      else match P.read_request r with
        | P.Request _ as p ->
          if Wire.at_end r then Ok p else Error (error "bytes left over in the request")
    with
    | x -> x
    | exception Wire.Error m -> Error (error ("malformed request: " ^ m))

  let reply req v = Wire.to_string (reply_codec req) (Ok v)
  let error_reply m = error m

  let serve_port port h =
    while true do
      let ch = Mynos.listen port in
      (try
         (* a client that connects and sends nothing must not stop us *)
         let msg = Mynos.recv ~timeout:1.0 ch in
         let caller = caller_of_channel ch in
         Mynos.send ch (answer ~caller h msg)
       with Mynos.Error (fn, code) ->
         Mynos.log (Printf.sprintf "%s: %s: %s" P.id fn (Mynos.error_name code)));
      (try Mynos.free_channel ch with Mynos.Error _ -> ())
    done;
    assert false

  let serve name h = serve_port (Mynos.register name) h

  (* ---- sessions (doc/decisions/typed-ipc.md, "Sessions"): a client's
     calls on one channel, until it frees its end ---- *)

  let broken = function
    | Mynos.Error (_, code) -> Mynos.error_name code = "broken"
    | _ -> false

  (* a session's channel: who calls, asked once (the kernel's channelPeer:
     the same client until the channel goes); then request, reply, until
     the client frees its end. A client that makes one call and frees, as
     [call] does, is a session of one call. *)
  let session h ch =
    let caller = caller_of_channel ch in
    let rec loop () =
      match Mynos.recv ch with
      | msg ->
        (match Mynos.send ch (answer ~caller h msg) with
         | () -> loop ()
         | exception (Mynos.Error _ as e) when broken e -> ())   (* gone meanwhile *)
      | exception (Mynos.Error _ as e) when broken e -> ()        (* the client's end freed *)
    in
    (try loop () with Mynos.Error (fn, code) ->
       Mynos.log (Printf.sprintf "%s: session: %s: %s" P.id fn (Mynos.error_name code)));
    (try Mynos.free_channel ch with Mynos.Error _ -> ())

  let serve_sessions_port ~spawn port h =
    while true do
      match Mynos.listen port with
      | ch ->
        (try spawn (fun () -> session h ch)
         with e ->
           Mynos.log (Printf.sprintf "%s: no session: %s" P.id (message e));
           (try Mynos.free_channel ch with Mynos.Error _ -> ()))
      | exception Mynos.Error (fn, code) ->
        Mynos.log (Printf.sprintf "%s: %s: %s" P.id fn (Mynos.error_name code))
    done;
    assert false

  let serve_sessions ~spawn name h = serve_sessions_port ~spawn (Mynos.register name) h

  (* the client's side: one channel, opened at the first call and again
     after one that failed. A request is never sent twice: only one the
     kernel refused (the service's end already gone: not delivered) goes
     again, on a new channel. *)
  type session = { s_client : client; mutable s_ch : int }   (* -1: none open *)

  let open_session c = { s_client = c; s_ch = -1 }

  let close_session s =
    if s.s_ch >= 0 then begin
      (try Mynos.free_channel s.s_ch with Mynos.Error _ -> ());
      s.s_ch <- -1
    end

  let session_call ?timeout s req =
    let msg = request_message req in
    if s.s_ch < 0 then s.s_ch <- channel s.s_client;
    (match Mynos.send s.s_ch msg with
     | () -> ()
     | exception (Mynos.Error _ as e) when broken e ->
       close_session s;
       s.s_ch <- channel s.s_client;
       (try Mynos.send s.s_ch msg with e -> close_session s; raise e)
     | exception e -> close_session s; raise e);
    match Mynos.recv ?timeout s.s_ch with
    | answer -> read_reply_of s.s_client.name answer req
    | exception e ->
      (* (no reply, or not in time: the channel goes, so that a late reply
         is never read as the next call's) *)
      close_session s; raise e
end

(* caller/1, as the bridge serves it (ipcd, the name "ipc-caller"); its
   bytes are those [who] writes by hand above *)
type _ caller_request = Who : int -> remote option caller_request

module Caller_protocol = struct
  let id = caller_protocol
  let summary = "The IPC bridge (ipcd): who, on another machine, is behind a channel it \
                 opened to a service here."
  let requests = [
    request ~safe:true 0 "who"
      "The caller behind the bridge's channel whose other end is this one (the \
       service's): its machine, the machine's key (verified), its pid and program there."
      Wire.(field "channel" int) (Wire.option remote_codec) ]
  type 'a request = 'a caller_request
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) =
    match r with Who ch -> Wire.write w Wire.int 0; Wire.write w Wire.int ch
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Who (Wire.read r Wire.int))
    | n -> raise (Wire.Error (Printf.sprintf "caller: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function Who _ -> Wire.option remote_codec
end
