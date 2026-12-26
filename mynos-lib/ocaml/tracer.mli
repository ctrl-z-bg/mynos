(** The event recorder and its player (doc/decisions/tracer.md).

    While a recording is on, the kernel records every interaction between
    processes: spawns and exits, IPC connections, messages (with their
    first 56 bytes) and channels freed. This module starts and stops it,
    saves and loads recordings, and shows them: as events, as calls (a
    request and its reply, with the calls made meanwhile nested), and in
    the Chrome trace event format that Perfetto (ui.perfetto.dev) shows.

    {[
      Tracer.start ();
      ignore (Sys.readdir "/home/user");
      let r = Tracer.stop_and_get () in
      Tracer.print_calls stdout r
    ]} *)

type kind =
  | Process   (** a process alive when the recording started *)
  | Spawn     (** [pid] started [peer] *)
  | Exit      (** [pid] ended, with status [arg] *)
  | Connect   (** [pid] (the client) connected to [peer] on [channel] *)
  | Send      (** [pid] sent [size] bytes to [peer] on [channel] *)
  | Recv      (** [pid] received [size] bytes from [peer] on [channel] *)
  | Free      (** [pid] freed its end of [channel] *)
  | Irq       (** interrupt [arg] for the driver [pid], interrupting [peer] *)
  | Mark      (** [pid] labelled this moment: [data] ({!mark}) *)
  | Other of int

type event = {
  seq : int;
  time : float;          (** milliseconds since the recording started *)
  kind : kind;
  pid : int;
  tid : int;
  peer : int;
  channel : int;
  size : int;
  arg : int;
  data : string;         (** the first bytes of a message; a name *)
}

type recording = {
  events : event array;
  dropped : int;         (** events lost because the buffer was full *)
  names : (int, (int * string) list) Hashtbl.t;
      (** pid -> its programs, newest first, with the [seq] from which it
          ran each (pids are reused) *)
}

(** {2 Recording} *)

exception Busy

val start : unit -> unit
(** Start a recording (the kernel's buffer: 8192 events). One recording
    at a time: it belongs to the process that started it, which alone
    stops, reads and frees it, until it ends. An administrator records
    everybody; another user the events of its own programs, and that
    recording ends when an administrator begins one: {!stop} and {!read} then
    raise [Mynos.Error] (["deny"]), as every call does in a fence
    (doc/decisions/users.md).
    @raise Busy if another process is recording. *)

val start_for : int -> unit
(** That user's programs only: for the system's programs (traced). *)

val stop : unit -> unit

val free : unit -> unit
(** Free the kernel's buffer, and the recorder for others. *)

val mark : string -> unit
(** A label in the recording, if one is on (an event [Mark] of this
    process, its first 56 bytes): a program's phases ("model call 2"). *)

val read : unit -> string
(** The events recorded since the last [read], raw (96 bytes each): read
    often during long recordings, so that the buffer does not fill. *)

type info = { recording : bool; pending : int; dropped_now : int; khz : float }
val info : unit -> info
(** [khz]: the time-stamp counter's rate, measured since [start]. *)

val save : string -> raw:string -> info -> unit
(** A recording file: the raw events, the clock rate, the dropped count. *)

val load : string -> recording
val of_raw : raw:string -> info -> recording
val stop_and_get : unit -> recording
(** Stop, read what is left, and free the kernel's buffer. *)

val stop_and_save : string -> recording
(** The same, and the recording saved in this file too (a [recording]
    alone cannot be saved: {!save} needs the raw events).
    @raise Sys_error if the file cannot be written. *)

(** {2 Playing} *)

val name : recording -> ?seq:int -> int -> string
(** ["fatfs(7)"]: the program [pid] was running at event [seq] (the
    last one by default) *)

val program : recording -> ?seq:int -> int -> string
(** The same, without the pid: ["fatfs"]. *)

val describe : recording -> event -> string
(** A message in words: ["block/1 Read (2061, 1)"], ["fs OPEN \"a.txt\""],
    ["Ok (512 bytes)"]... *)

val print_events : out_channel -> recording -> unit

type call = {
  client : int;
  server : int;
  start : float;
  finish : float;          (** [nan] if the reply is not in the recording *)
  request : string;
  reply : string;
  depth : int;             (** nesting: calls made by a server meanwhile *)
  client_tid : int;
  server_tid : int;
  server_start : float;    (** when the server received the request *)
  server_finish : float;   (** when it sent the reply *)
  request_bytes : string;  (** the first bytes of the request, and of the reply *)
  reply_bytes : string;
  request_size : int;      (** their sizes *)
  reply_size : int;
}

val calls : recording -> call list
val print_calls : out_channel -> recording -> unit

val to_json : recording -> string
(** The Chrome trace event format (Perfetto, chrome://tracing): a track
    per process, calls as boxes on the client's and the server's, arrows
    from request to handling, spawns and exits as instants. *)

(** {2 For recordings of several machines} (module Tracing) *)

val json_events : ?machine:string -> ?pid_base:int -> recording -> (string -> unit) -> unit
(** The events of {!to_json}, one JSON object each, given to the
    function: for a recording among others, its processes named
    ["pc: fatfs(7)"], their pids moved by [pid_base] (a machine's
    processes sorted together), its marks on their process's track. *)

val json_document : ((string -> unit) -> unit) -> string
(** A document of the events the function gives. *)

val is_bridge_mark : string -> bool
(** A mark of the IPC bridge ([ipcd]): ["bridge >pc q12.3"], a message
    sent to another machine, the 3rd on the bridge's channel 12 from the
    importing side ([q]; [r] from the exporting side); ["bridge <..."],
    one received. Shown as a short box, which Tracing's arrows join. *)
