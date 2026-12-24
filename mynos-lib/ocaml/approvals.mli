(** Confirmations as a service: protocol ["approvals/1"], served by
    approvalsd (services/approvals), registered as ["approvals"]. An agent
    (or any program) asks before it changes things; a person answers from
    wherever approvalsd's requests reach: the command [approve], another
    machine through the IPC bridge ([pc/approvals]), later a window, a page,
    a Telegram bot (mynos-hhmr.7; doc/decisions/llm.md).

    {[
      let ap = Approvals.connect () in
      match Approvals.call ap (Ask ("agent on pi400", "tidy /home/user", "run: rm /home/user/old.txt", 0.)) with
      | Some ((Yes | All), note) -> (* go on, minding the note *) ...
      | Some (No, note) -> (* refused: the note may say why, or what instead *) ...
      | None -> (* no answer in time *) ...
    ]} *)

type answer = Yes | No | All
(** [All]: yes, and to everything else of the same task. *)

type reply = answer * string
(** An answer and a note for the asker, [""] if none: "yes, but leave the
    .ml files", "no: write it in /tmp". An agent gives the note to its
    model with the tool's result. *)

type pending = {
  id : int;
  asker : string;     (** who asks: "agent (pid 14)", "agent on pi400"... *)
  task : string;      (** what it is doing *)
  action : string;    (** what it asks to do: "run: rm /home/user/old.txt" *)
  since : float;      (** when, in seconds since 1970 *)
}

type _ request =
  | Ask : string * string * string * float -> reply option request
      (** [(asker, task, action, timeout)]: waits for a person's answer, at
          most [timeout] seconds (0.: as long as it takes); [None] if none
          came. Gone from the list once answered or given up. [Post] then
          [Result], in one call. *)
  | Pending : pending list request
      (** what waits for an answer, oldest first *)
  | Wait : int * float -> pending list request
      (** [(id, timeout)]: what waits with an id above [id], as soon as
          there is some, or [[]] after [timeout] seconds: for a program
          that shows the requests as they come *)
  | Answer : int * answer * string -> unit request
      (** [(id, answer, note)]: a person's answer to question [id]; an error
          if it is not waiting any more, or if the caller is not a program
          that a person answers with ([approve], the Approvals window...),
          started by a person's shell, the session or init *)
  | Post : string * string * string -> int request
      (** [(asker, task, action)]: a question asked without waiting: its id.
          For a program that also answers it itself (the agent window:
          its own buttons, or any other place, whichever comes first) *)
  | Result : int * float -> reply option request
      (** [(id, timeout)]: the answer to a question posted, as soon as it
          comes, or [None] after [timeout] seconds; once given, the
          question is gone. An error for a question that is not there, or
          another program's *)
  | Withdraw : int -> unit request
      (** a question posted, taken back (its asker no longer needs it) *)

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
