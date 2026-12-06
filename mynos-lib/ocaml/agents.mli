(** Agents that work together: a machine's agent as a service, protocol
    ["agent/1"], served by agentd (services/agentd) as ["agent"]; another
    machine's through the IPC bridge, ["pi400/agent"] (mynos-hhmr.9,
    doc/decisions/agents.md).

    A task given to another machine's agent runs there, with that
    machine's tools and model, within a budget it must have; its actions
    are confirmed by that machine's owner (its approvalsd), unless a local
    caller gave it as pre-authorized. It lives while its asker follows it:
    [Events] or [Status] at least every [lease] seconds, else it stops. *)

type task = {
  goal : string;            (** in plain words *)
  profile : string;         (** a profile of that machine's llmd; "": its default *)
  max_tokens : int;         (** the budget: tokens (0: none), *)
  max_cost : float;         (** or money (0.: none): one of them, at least *)
  pre_authorized : bool;    (** no question asked: a local caller's only *)
  lease : float;            (** seconds without news from the asker before it stops *)
}

type event =
  | Said of string                     (** the model's words *)
  | Action of string                   (** what a tool did, once allowed *)
  | Result of string * bool            (** a tool's result, an error *)
  | Note of string                     (** the recording, a stop, a refusal *)

type state = Running | Done | Stopped | Cancelled

type status = {
  id : int;
  goal_of : string;
  asker : string;           (** who gave it: "here", or "pi400 (agent)" *)
  state : state;
  tokens_in : int;
  tokens_out : int;
}

type card = {
  machine : string;         (** its name (/disk/ipc/name), "" if it has none *)
  processor : string;       (** {!Machine.name} *)
  profiles : (string * bool) list;   (** its llmd's profiles, and whether each sees *)
  running : int;            (** its tasks running now *)
  free_mb : int;
}

type _ request =
  | Card : card request
      (** what this machine offers *)
  | Delegate : task -> int request
      (** a task to carry out here: its id *)
  | Events : int * int * float -> (event list * state) request
      (** [(id, n, timeout)]: the task's events from the [n]th (from 0),
          waiting at most [timeout] seconds for one; and its state *)
  | Status : int -> status request
  | Tasks : status list request
  | Cancel : int -> unit request

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : ?service:string -> unit -> t
(** ["agent"] by default; another machine's: ["pi400/agent"]. *)

val call : t -> 'a request -> 'a

val state_name : state -> string

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

val serve : spawn:((unit -> unit) -> unit) -> string -> handler -> 'b

(** {1 An agent's tools to work with others} *)

val peers : unit -> (string * card) list
(** The agents reachable: this machine's ("agent", as ["here"]) and every
    other machine's imported through the bridge ("MACHINE/agent"), with
    their cards; those that do not answer are left out. *)

val delegate :
  ?service:string -> ?max_tokens:int -> ?max_cost:float -> ?profile:string ->
  ?lease:float -> ?on_event:(event -> unit) -> string -> state * string
(** A task given to [service]'s agent and followed to its end (renewing
    its lease): its last state, and the model's last words there. *)

val tools : unit -> Agent.extra list
(** [peers] and [delegate], for an agent that may hand work to others
    ({!Agent.create} [~extra]; [agent -d]). A delegation gets at most the
    tokens its [budget] says (20000 by default). *)
