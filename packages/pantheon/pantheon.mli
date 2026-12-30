(** pantheon/1: a computer of the past as a function (mynos-6qs2). Each
    request has a machine of its own, started from the same saved state and
    thrown away after: nothing of one request is seen by the next. *)

type answer = {
  status : int;       (** the command's exit status; 128 + N: killed by signal N *)
  output : string;    (** its standard output, byte by byte *)
  errors : string;    (** its standard error *)
  seconds : float;    (** how long it took, the machine's start included *)
}

type _ request =
  | Machines : (string * string) list request
  | Run : string * string * string * float -> answer request

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val machines : unit -> (string * string) list
val run : ?limit:float -> machine:string -> string -> string -> answer
(** [run ~machine command text] *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : handler -> 'b
