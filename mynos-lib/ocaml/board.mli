(** The board: a space shared by the agents of a network of machines,
    protocol ["board/1"], served by boardd (services/board) as ["board"];
    another machine's through the IPC bridge, ["pc/board"] (mynos-hhmr.12,
    doc/decisions/agents.md).

    Tasks, results and notes are written on it; nobody hands anything to
    anybody. Each machine's agentd, if its owner says so
    ([AGENT_BOARD=SERVICE] in its rules), takes the open tasks that fit it
    and posts what came of them; a task's agent may post its parts and
    notes for the others ("here a camera is needed"). A taken task is held
    by a lease its taker renews: if the taker falls silent, the task is
    open again, for another machine. Who wrote an item is said by the
    board, from the bridge's identity, never by the writer. *)

type kind = Task | Result | Note

type state =
  | Open
  | Taken                 (** by [taker], while its lease is renewed *)
  | Done
  | Failed
  | Dropped               (** by stop everything, or by its author *)

type item = {
  id : int;
  kind : kind;
  parent : int;           (** the task it belongs to; 0: none *)
  author : string;        (** the machine that wrote it ("pi400"), or the
                              board's own name for its own programs *)
  text : string;
  sees : bool;            (** a task: it needs a model that sees pictures *)
  budget : int;           (** a task: the tokens it may use *)
  state : state;          (** a task's; [Done] for the others *)
  taker : string;         (** who took it, "" if nobody *)
  tokens : int;           (** a task: the tokens it used, once ended *)
  version : int;          (** the board's version when it last changed *)
}

type post = {
  p_kind : kind;          (** a [Result] is posted by [Finish] only *)
  p_parent : int;
  p_text : string;
  p_sees : bool;
  p_budget : int;         (** a task needs one, no larger than its parent's *)
}

type _ request =
  | Post : post -> int request
      (** an item written: its id. A task at most {!max_depth} deep under
          other tasks. *)
  | Changes : int * float -> (item list * int) request
      (** [(since, timeout)]: the items changed after version [since],
          waiting at most [timeout] seconds for one (a subscription), and
          the board's version now *)
  | Item : int -> item request
  | Take : int * float -> unit request
      (** [(task, lease)]: the open task is the caller's, while it renews
          it at least every [lease] seconds. Fails if it is not open. *)
  | Renew : int -> unit request
  | Finish : int * string * bool * int -> int request
      (** [(task, text, failed, tokens)]: the caller's task ended; its
          result posted (its id) *)
  | Release : int -> unit request
      (** the caller's task open again *)
  | Stop : unit -> int request
      (** stop everything: every open or taken task dropped; how many *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : ?service:string -> unit -> t
(** ["board"], or [$MYNOS_BOARD] when set; another machine's:
    ["pc/board"]. *)

val call : t -> 'a request -> 'a

val max_depth : int
(** 3 *)

val kind_name : kind -> string
val state_name : state -> string

val task : ?parent:int -> ?sees:bool -> budget:int -> string -> post
val note : ?parent:int -> string -> post

val thread : t -> int -> item list
(** A task, and every item under it (its parts, results and notes, and
    theirs), in the order written. *)

val show : item -> string
(** One line: "#3 task open, by pi400, 5000 tokens: ..." *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

val serve : spawn:((unit -> unit) -> unit) -> string -> handler -> 'b

(** {1 An agent's tools} *)

val tools : ?service:string -> ?task:int -> ?left:(unit -> int) -> unit -> Agent.extra list
(** [board_read] (the open tasks and the latest items, or a task's
    thread), [board_post] (a task, within what the budget has [left], or a
    note; under [task], the one the agent works on, if any) and
    [board_wait] (wait for a task's parts to end: their results). *)
