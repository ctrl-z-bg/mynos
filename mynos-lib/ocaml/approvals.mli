(** Confirmations as a service: protocol ["approvals/1"], served by
    approvalsd (services/approvals), registered as ["approvals"]. An agent
    (or any program) asks before it changes things; a person answers from
    wherever approvalsd's requests reach: the command [approve], another
    machine through the IPC bridge ([pc/approvals]), later a window, a page,
    a Telegram bot (mynos-hhmr.7; doc/decisions/llm.md).

    {[
      let ap = Approvals.connect () in
      match Approvals.call ap (Ask ("agent on pi400", "tidy /disk", "run: rm /disk/old.txt", 0.)) with
      | Some Yes | Some All -> (* go on *) ...
      | Some No | None -> (* refused, or no answer in time *) ...
    ]} *)

type answer = Yes | No | All
(** [All]: yes, and to everything else of the same task. *)

type pending = {
  id : int;
  asker : string;     (** who asks: "agent (pid 14)", "agent on pi400"... *)
  task : string;      (** what it is doing *)
  action : string;    (** what it asks to do: "run: rm /disk/old.txt" *)
  since : float;      (** when, in seconds since 1970 *)
}

type _ request =
  | Ask : string * string * string * float -> answer option request
      (** [(asker, task, action, timeout)]: waits for a person's answer, at
          most [timeout] seconds (0.: as long as it takes); [None] if none
          came. Gone from the list once answered or given up. *)
  | Pending : pending list request
      (** what waits for an answer, oldest first *)
  | Wait : int * float -> pending list request
      (** [(id, timeout)]: what waits with an id above [id], as soon as
          there is some, or [[]] after [timeout] seconds: for a program
          that shows the requests as they come *)
  | Answer : int * answer -> unit request
      (** a person's answer to request [id]; an error if it is not waiting
          any more *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : ?service:string -> unit -> t
(** [service]: ["approvals"] by default; another machine's through the
    bridge, ["pc/approvals"]. @raise Mynos.Error if there is none. *)

val call : t -> 'a request -> 'a

val answer_name : answer -> string
(** ["yes"], ["no"], ["all"]. *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

val serve : spawn:((unit -> unit) -> unit) -> string -> handler -> 'b
(** The service's side, a thread per connection ([spawn]): approvalsd. *)
