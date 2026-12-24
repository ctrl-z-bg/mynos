(** Agents that work together: a machine's agent as a service, protocol
    ["agent/1"], served by agentd (services/agentd) as ["agent"]; another
    machine's through the IPC bridge, ["pi400/agent"] (mynos-hhmr.9,
    doc/decisions/agents.md).

    A task given to another machine's agent runs there, with that
    machine's tools and model, within a budget it must have; its actions
    are confirmed by that machine's owner (its approvalsd), unless a local
    caller gave it as pre-authorized. It lives while its asker follows it:
    [Events] or [Status] at least every [lease] seconds, else it stops.

    Between peers (mynos-hhmr.10), a contract net: a task's asker calls
    for offers ([Call]), each machine's agentd answers by its owner's rules
    with an [Offer] (the model it would use, what the budget may cost
    there, its load) or a [Decline]; the asker chooses and [Accept]s one,
    [Reject]s the others. A task running may do the same for its parts:
    hierarchies that come from the task, at most {!max_depth} deep, each
    part's budget taken from its asker's. [Stop] stops everything, on
    every machine reachable. *)

type task = {
  goal : string;            (** in plain words *)
  profile : string;         (** a profile of that machine's llmd; "": its default *)
  max_tokens : int;         (** the budget: tokens (0: none), *)
  max_cost : float;         (** or money (0.: none): one of them, at least *)
  pre_authorized : bool;    (** no question asked: a local caller's only *)
  lease : float;            (** seconds without news from the asker before it stops *)
  depth : int;              (** times handed on so far: 0 from a person's agent *)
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
  machine : string;         (** its name (/etc/ipc/name), "" if it has none *)
  processor : string;       (** {!Machine.name} *)
  profiles : (string * bool) list;   (** its llmd's profiles, and whether each sees *)
  running : int;            (** its tasks running now *)
  free_mb : int;
}

type call = {
  need : string;            (** the task, in plain words *)
  sees : bool;              (** it needs a model that takes pictures *)
  budget_tokens : int;      (** its budget: tokens, *)
  budget_cost : float;      (** or money: one of them, at least *)
}
(** A call for offers. *)

type offer = {
  offer_id : int;           (** its number on that machine, held [held] seconds *)
  by : string;              (** the machine's name *)
  model : string;           (** the profile it would use *)
  sees_pictures : bool;
  price : float;            (** the most the budget may cost there, from the profile's
                                prices; 0. if they are not said *)
  load : int;               (** its tasks running and offers held, but those of the program that
                                asks, given against an offer: it counts them itself ({!best}) *)
  memory : int;             (** MB free *)
  held : float;
}

type bid = Offer of offer | Decline of string   (** why: busy, no model that fits... *)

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
  | Call : call -> bid request
      (** a call for offers: this machine's, by its owner's rules
          ([/etc/agent.env]), or why not *)
  | Accept : int * task -> int request
      (** [(offer, task)]: the task given against the offer (by its
          caller, held still), its budget no larger than called for; it
          runs with the offer's model: its id *)
  | Reject : int -> unit request
      (** an offer not taken *)
  | Stop : string -> int request
      (** stop everything: every task here cancelled, every offer dropped,
          new tasks refused for 30 s; passed on to every other machine's
          agent reachable from here, once (a stop's id is passed on only
          the first time it comes). The tasks stopped here. *)
  | Tell : int * string -> unit request
      (** [(id, text)]: a message for a running task, given to its model
          with its next tool's result, saying who sent it (mynos-hhmr.11) *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : ?service:string -> unit -> t
(** ["agent"] by default; another machine's: ["pi400/agent"]. *)

val call : t -> 'a request -> 'a

val state_name : state -> string

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

val serve : spawn:((unit -> unit) -> unit) -> string -> handler -> 'b

(** {1 Working with others} *)

val max_depth : int
(** 3: a task handed on from a task handed on from a task. *)

val peers : unit -> (string * card) list
(** The agents reachable: this machine's ("agent", as ["here"]) and every
    other machine's imported through the bridge ("MACHINE/agent"), with
    their cards; those that do not answer are left out. *)

val delegate :
  ?service:string -> ?max_tokens:int -> ?max_cost:float -> ?profile:string ->
  ?lease:float -> ?depth:int -> ?on_event:(event -> unit) -> string -> state * string
(** A task given to [service]'s agent and followed to its end (renewing
    its lease): its last state, and the model's last words there. *)

val delegate_to :
  ?instead:string list -> ?max_tokens:int -> ?max_cost:float -> ?profile:string ->
  ?lease:float -> ?depth:int -> ?on_event:(event -> unit) -> string -> string ->
  string * state * string
(** [delegate_to machine goal]: as {!delegate}, to a machine by its name
    (["here"], ["pc"]); if that machine or its agent cannot be reached, or
    goes away while the task runs ("recv: broken"), the task is given to
    the next of [instead], and so on (mynos-hhmr.15): the machine that
    carried it out, its last state, its last words. A refusal (busy, not
    allowed) or the task's own end is not passed on. A task given again
    may have done part of its work where it fell. *)

val call_for_offers : ?among:string list -> ?wait:float -> call -> (string * bid) list
(** The call sent to every agent reachable (or to those named, ["here"]
    or a machine's name) at once: each one's answer, [Decline "no answer
    in time"] for those still silent after [wait] seconds (5). *)

val best : (string * bid) list -> (string * offer) option
(** The asker's rule: the cheapest offer for the budget, then the least
    loaded, then the one with the most free memory. A machine's load
    counts the tasks this program gave it against an offer ({!announce},
    {!accept}) and that have not ended: parts called for together spread over the machines
    instead of all going where the most memory is free (mynos-hhmr.15). *)

val accept :
  ?lease:float -> ?depth:int -> ?on_event:(event -> unit) -> string -> offer -> call ->
  state * string * int
(** The call's task given to the machine against its offer, and followed
    to its end: its last state, its last words, the tokens it used. *)

val reject_others : ?keep:string * int -> (string * bid) list -> unit
(** Every offer rejected but [keep] (a machine and its offer's number). *)

val announce :
  ?among:string list -> ?sees:bool -> ?max_tokens:int -> ?max_cost:float -> ?lease:float ->
  ?depth:int -> ?on_event:(event -> unit) -> string -> string * state * string
(** A contract net in one call: offers called for, the {!best} accepted,
    the others rejected, the task followed to its end. A machine that
    declined as busy is asked again if the best offer comes from one that
    has more of this program's tasks. The result: the machine that took
    it, its last state, its last words. [max_tokens]: 20000.
    @raise Failure if no one offers (why each declined). *)

val stop : ?service:string -> unit -> int
(** Stop everything (a new stop's id), from this machine's agentd: the
    tasks it stopped. *)

(** {1 An agent's tools to work with others} *)

val tools : ?depth:int -> ?left:(unit -> int) -> unit -> Agent.extra list
(** [peers], [delegate], [offers] (a call for offers), [accept_offer] and
    [results], for an agent that may hand work to others ({!Agent.create}
    [~extra]; [agent -d]; agentd's tasks). [depth]: the task's own (0); a
    task at {!max_depth} hands nothing on. [left]: the tokens its budget
    has left (no limit by default): a task handed on gets at most what its
    [budget] says (20000 by default), and never more than is left, less
    what the tasks handed on before used (those still running: their whole
    budget). [delegate] and [accept_offer] wait for the task to end,
    unless [wait] is ["no"]: then it runs while the model goes on, and
    [results] waits for every such task and gives their final words
    (mynos-hhmr.15: a model's parts at once, not one after the other). *)
