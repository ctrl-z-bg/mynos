(* Typed IPC: see ipc.mli. *)

exception Remote_error of string * string
exception Protocol_error of string

type caller = { pid : int; io : bool }

let nobody = { pid = -1; io = false }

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
          else Ok (match h.handle caller req with
              | v ->
                (try Wire.to_string (reply_codec req) (Ok v)
                 with e -> error ("cannot encode the reply: " ^ message e))
              | exception e -> error (message e))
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
         let caller =
           let pid = Mynos.channel_peer ch in
           match Mynos.process_info pid with
           | Some i -> { pid; io = i.Mynos.io }
           | None -> { pid; io = false } in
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
    let caller =
      match Mynos.channel_peer ch with
      | pid ->
        (match Mynos.process_info pid with
         | Some i -> { pid; io = i.Mynos.io }
         | None -> { pid; io = false })
      | exception Mynos.Error _ -> nobody in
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
