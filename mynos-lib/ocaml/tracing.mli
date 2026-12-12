(** Recordings of several machines at once, joined into one
    (doc/decisions/tracer.md, "Across machines"; mynos-hhmr.13).

    Each machine records itself: [traced] serves its recorder as
    protocol ["trace/1"], service ["trace"], which another machine calls
    through the IPC bridge ([MACHINE/trace]). The machine that asks
    records itself meanwhile, and joins the recordings:

    - {b in time}: a machine's recording starts while this one waits for
      its [start] (marks ["trace: start pc"], ["trace: started pc"]): it
      is put in the middle, then moved within what the bridge's messages
      allow (a message is received after it was sent: each one bounds the
      difference between two machines' clocks, as NTP does);
    - {b in causes}: the bridge ([ipcd]) marks every message it carries
      with its channel and its number on it ([Tracer.is_bridge_mark]),
      the same on both machines: the two marks of a message are joined by
      an arrow, in Perfetto, from one machine's track to the other's.

    {[
      let t = Tracing.record ~machines:[ "pc" ] ~at_start:ignore
          (fun () -> Mynos.uptime () > until) in
      Tracing.save "/home/user/both.trace" t;
      print_string (Tracing.to_json t)
    ]} *)

(** {2 The service} *)

type _ request =
  | Start : float -> string request
      (** a recording of this whole machine started, lasting at most these
          seconds: this machine's name (its [/etc/ipc/name]) *)
  | Stop : unit -> (int * float * int) request
      (** the recording stopped: its size in bytes, the clock's rate
          (kHz), the events lost *)
  | Chunk : int -> string request
      (** the recording's raw events from this offset, at most
          {!chunk_size} bytes *)

val chunk_size : int

type client
val connect : string -> client
(** A machine's recorder: [connect "pc"] is ["pc/trace"] (imported:
    [ipc import pc trace]); [connect ""] this machine's. *)

val call : client -> 'a request -> 'a

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : spawn:((unit -> unit) -> unit) -> string -> handler -> 'b

val own_name : unit -> string
(** This machine's name, as the bridge gives it ([/etc/ipc/name]), or
    ["here"]. *)

(** {2 Recordings joined} *)

type part = {
  machine : string;          (** as the machine that recorded calls it *)
  names : string list;       (** its names: that one, and its own *)
  raw : string;              (** its events, as the kernel wrote them *)
  info : Tracer.info;
  recording : Tracer.recording;   (** its times moved onto the first part's clock *)
  offset : float;            (** by this much, ms *)
  within : float;            (** give or take this much, ms *)
  by_messages : bool;        (** the bridge's messages placed it, not only the start *)
}

type t = {
  parts : part list;         (** the machine that recorded first *)
  arrows : (int * Tracer.event * int * Tracer.event) list;
      (** the bridge's messages found on both sides: (part, its mark
          sent, part, its mark received) *)
}

val record : ?limit:float -> machines:string list -> at_start:(unit -> unit) ->
  (unit -> bool) -> t
(** Start recording here, then on each machine (its [MACHINE/trace]),
    call [at_start], read this machine's events until the function says
    it is over, stop the machines and this one, fetch their events. A
    machine's recording ends by itself after [limit] seconds (600).
    @raise Tracer.Busy if a program here is recording
    @raise Failure if a machine cannot record (no [traced] there, or it
    is recording); the others are stopped. *)

val save : string -> t -> unit
(** @raise Sys_error if the file cannot be written *)

val is_joined : string -> bool
(** The file is a recording of several machines (not one of
    [Tracer.save]'s). *)

val load : string -> t
(** A file of {!save}; one of [Tracer.save]'s as one part. *)

val print_events : out_channel -> t -> unit
val print_calls : out_channel -> t -> unit
(** Each machine's, after a line saying where its clock was put. *)

val to_json : t -> string
(** For Perfetto: each machine's processes together ("pc: fatfs(7)"),
    and an arrow for each message between machines. *)

(** {2 Measures (mynos-hhmr.14)}

    What a piece of work cost the machines, from a recording of them:
    agentd's marks (a task's start, its end with the tokens and the money
    it used), the agent's model calls, the bridge's messages and their
    bytes (nettools 1.7). From the mark ["bench: ..."] to ["bench end..."]
    if a program made them ([agentbench.byte]), else from the first
    task's start to the last one's end. *)

type run = {
  on : string;               (** the machine *)
  task : int;                (** its number in that machine's agentd *)
  asker : string;            (** who gave it: ["b (agent)"], ["board #3, for b"] *)
  goal : string;             (** its first words *)
  began : float;             (** ms, on the joined clock *)
  ended : float;             (** [nan] if it had not ended *)
  state : string;            (** ["done"], ["stopped"], ["cancelled"], ["running"] *)
  tokens : int;
  cost : float;              (** from the profile's prices; 0. if not said *)
  cache_read : int;          (** of its tokens in, read from the provider's cache *)
  cache_written : int;       (** and written to it (0 in agentd's marks before
                                 mynos-xz8z) *)
}

type load = {
  name : string;             (** a machine *)
  tasks : int;               (** its tasks *)
  finished : int;            (** done *)
  task_time : float;         (** ms of its tasks, added up *)
  busy : float;              (** ms with a task, at least *)
  model_calls : int;
  used_tokens : int;
  read_cached : int;         (** of them, read from the cache, *)
  written_cached : int;      (** and written to it *)
  spent : float;
  messages_out : int;        (** messages it sent to the others, *)
  bytes_out : int;           (** and their bytes *)
}

type measures = {
  from : float;
  until : float;
  by_bench : string;         (** the bench's words: its way and parts; "" *)
  runs : run list;
  loads : load list;         (** one a machine *)
  messages : int;            (** between the machines, within the time measured *)
  bytes : int;
}

val measures : t -> measures

val print_measures : out_channel -> t -> unit
(** [trace measure]: the time, the tasks, the messages between the
    machines, each machine's share and the balance (the busiest machine's
    work against an even share), each task. *)
