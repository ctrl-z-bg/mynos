(** Turning the machine off, or restarting it: a request to init, which
    serves "power/1" as the service [power] (init/init.ml). Any process may
    ask; what is asked by a user who is no administrator is done at once if
    that user sits at the machine and nobody else is in, else an administrator
    is asked (doc/decisions/users.md). The power is init's, which has the [io]
    privilege; the [shutdown] command asks it, and the menu's window
    (gui/turnoff.ml).

    Before it acts, init ends the graphical session (the text console is
    back), then turns the machine off through ACPI (QEMU, Bochs) or
    restarts it through the keyboard controller. File services write
    through: nothing waits to be written. *)

type people = {
  at_once : bool;                      (** the caller's shutdown would not be asked of anybody *)
  others : (string * string) list;     (** who else is in, and with what: ["cesare", "text, files"] *)
  admins : string list;                (** the administrators who have a password, one who is in first *)
}

type _ request =
  | Shutdown : unit request
  | Reboot : unit request
  | People : people request
  | Allowed : bool * string * string -> unit request
      (** [(restart, name, password)]: with an administrator's password, which
          userd looks at. Refused to a confined program and to another machine's. *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val call : 'a request -> 'a
val shutdown : unit -> unit
val reboot : unit -> unit
(** They return once init has the request; the machine stops soon after. *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : handler -> 'b
(** Register as [power] and answer (init). *)
