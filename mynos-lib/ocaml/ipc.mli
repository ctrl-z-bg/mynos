(** Typed IPC: services whose requests and replies are OCaml types
    (doc/decisions/typed-ipc.md).

    A protocol is a GADT of requests, indexed by the type of their reply:

    {[
      type _ request =
        | Info  : int request
        | Read  : int * int -> string request
    ]}

    [Ipc.Make (P)] gives clients a [call] whose result has the type of the
    request, and services a [serve] loop that hands each request, with
    its {!caller}, to a function of type ['a. caller -> 'a P.request -> 'a]. Messages are encoded with
    {!Wire}: a request is the protocol's [id] then the request; a reply is
    [Ok value] or [Error message] (case 0 or 1). One connection per call,
    or, for a client that calls often, a session: several calls on one
    channel (the same messages; a service serves sessions with
    [serve_sessions]). *)

exception Remote_error of string * string
(** [(service, message)]: the service could not do the request (it raised
    an exception, or did not understand the message). *)

exception Protocol_error of string
(** The service's reply was malformed. *)

type remote = {
  machine : string;   (** its name, as this machine's peers file has it *)
  key : string;       (** the fingerprint of its key, verified by the bridge *)
  rpid : int;         (** the calling program's pid there *)
  program : string;   (** and its name *)
}
(** A caller on another machine, through the IPC bridge (ipcd;
    doc/decisions/remote-ipc.md, phase 3). *)

type caller = { pid : int; io : bool; remote : remote option Lazy.t }
(** Who sent a request: its pid (pids are not reused, so it names one
    process) and whether it has the [io] privilege
    (doc/decisions/identity-and-permissions.md). A request that came
    through the IPC bridge has the bridge's pid; [remote] says who is
    behind it: asked of the bridge when forced ({!remote}), so that a
    service that does not look pays nothing. [None]: a local caller, or a
    machine whose bridge proved no key (an older ipcd). *)

val nobody : caller
(** A caller for tests: pid -1, no privilege, local. *)

val remote : caller -> remote option
(** [Lazy.force c.remote], [None] if the bridge cannot be asked. *)

val bridged : caller -> bool
(** The request came through the IPC bridge: from another machine,
    whether or not it proved which ({!remote}). *)

val of_bridge : int -> bool
(** That process is the bridge, or one it started to make the calls of a
    user of another machine's (doc/decisions/remote-users.md). *)

val caller_of_channel : int -> caller
(** The caller at the other end of a service's channel, as {!Make}'s
    servers find it (for a service that receives its messages itself). *)


(** {2 Descriptions}

    A protocol describes itself (doc/decisions/llm.md): its requests, with
    their arguments and reply as {!Wire.shape}s. Every service made with
    {!Make} answers a request of protocol ["describe"] with its
    description, so a program can learn a service's protocol at run time,
    and call it without its OCaml types ({!Tools}: from JSON, for language
    models). *)

type request_doc = {
  case : int;              (** its number on the wire *)
  name : string;           (** ["read"] *)
  doc : string;            (** what it does, for people and models *)
  args : Wire.shape;       (** written after the number: a {!Wire.Tuple} of
                               {!Wire.Named} values, or [Unit] *)
  reply : Wire.shape;
  safe : bool;             (** it only reads: it changes nothing *)
}

val request :
  ?safe:bool -> int -> string -> string -> 'a Wire.t -> 'b Wire.t -> request_doc
(** [request case name doc args reply] ([safe]: false). *)

type description = {
  protocol : string;       (** ["block/1"] *)
  summary : string;
  requests : request_doc list;
}

val description_codec : description Wire.t

val describe : ?timeout:float -> string -> description
(** The description of the service registered under this name. Raises
    {!Mynos.Error} if there is none or it does not answer within
    [timeout] seconds (1), {!Remote_error} if it does not describe
    itself. Only typed services should be asked. *)

module type PROTOCOL = sig
  val id : string
  (** Name and version, such as ["block/1"]: a service refuses requests
      of another id. *)

  val summary : string
  (** What the service does, in a sentence or two. *)

  val requests : request_doc list
  (** Its requests: their numbers must be [write_request]'s. *)

  type 'a request
  type packed = Request : 'a request -> packed

  val write_request : Wire.writer -> 'a request -> unit
  val read_request : Wire.reader -> packed
  (** Raises {!Wire.Error} on a malformed request. *)

  val reply : 'a request -> 'a Wire.t
  (** The codec of the reply to each request. *)
end

module Make (P : PROTOCOL) : sig
  (** {2 Clients} *)

  type client

  val connect : string -> client
  (** The service registered under this name (raises {!Mynos.Error} if
      there is none). *)

  val service : client -> string

  val call : client -> 'a P.request -> 'a
  (** Raises {!Remote_error}, {!Protocol_error}, or {!Mynos.Error}. *)

  (** {2 Services} *)

  type handler = { handle : 'a. caller -> 'a P.request -> 'a }
  (** [handle caller request]. An exception raised by [handle] is the
      reply: the client raises {!Remote_error} with its message. *)

  val serve : string -> handler -> 'b
  (** Register the service under this name and answer requests, one at a
      time, forever. *)

  val serve_port : int -> handler -> 'b

  (** {2 Sessions}

      A client's calls on one channel, until it frees its end: no channel
      made and freed per call, and the caller asked of the kernel once
      (doc/decisions/typed-ipc.md, "Sessions"). The messages are those of
      [call], so a session's service answers [call]'s clients too (each a
      session of one call). *)

  val serve_sessions : spawn:((unit -> unit) -> unit) -> string -> handler -> 'b
  (** Register the service under this name and accept connections
      forever, each served by [spawn]'s thread ([fun f -> ignore
      (Thread.create f ())]: this library does not link threads), its
      requests one at a time until the client frees its end. *)

  val serve_sessions_port : spawn:((unit -> unit) -> unit) -> int -> handler -> 'b

  type session
  (** A client's channel to a service. One thread at a time calls on it. *)

  val open_session : client -> session
  (** The channel opens at the first call. *)

  val session_call : ?timeout:float -> session -> 'a P.request -> 'a
  (** As [call], on the session's channel; [timeout] (seconds) bounds the
      wait for the reply. A request is never sent twice: when the kernel
      refuses it (the service's end is gone, the request not delivered) it
      goes once on a new channel; after any other failure the channel is
      freed (a late reply is never read as the next call's), and the next
      call opens another. *)

  val close_session : session -> unit
  (** Free the channel (the service's session ends); a later call opens a
      new one. *)

  (** {2 Answering later}

      A service that keeps a request waiting (a read until a key comes)
      decodes it, keeps the channel, and sends the reply when it can. *)

  val decode : string -> (P.packed, string) result
  (** A request message: [Ok] the request; [Error] the reply to send at
      once (the protocol's description, or an error). *)

  val reply : 'a P.request -> 'a -> string
  (** The reply message: Ok and the value. *)

  val error_reply : string -> string
  (** The reply message: Error and this message. *)

  val answer_request : ?caller:caller -> handler -> 'a P.request -> string
  (** The reply message to a request decoded already: the handler's value,
      or its error. *)

  (** {2 Messages (for tests)} *)

  val request_message : 'a P.request -> string
  val answer : ?caller:caller -> handler -> string -> string
  (** The reply to a request message, as [serve] sends it ([caller]:
      {!nobody} by default). *)

  val read_reply : string -> 'a P.request -> 'a
  (** As [call] reads it; [Remote_error]'s service name is [""]. *)
end

type _ caller_request = Who : int -> remote option caller_request

module Caller_protocol : PROTOCOL with type 'a request = 'a caller_request
(** caller/1, which the bridge serves as ["ipc-caller"]: [Who ch], the
    caller behind the bridge's channel whose service end is [ch]. *)
