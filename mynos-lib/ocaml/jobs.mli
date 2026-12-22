(** A shell's jobs (mynos-zmy8): programs ended, stopped and continued with
    all they started, as Ctrl-C, Ctrl-Z and [fg] do: Unix's signals, which a
    program may handle (libmynos's signals.c), else their default actions
    (system call 46). A module of its own, not in {!Mynos}: its C primitives came
    after MyNOS 1.0.1 (see {!Thread_info}). Link it only in the system's own
    programs. *)

type state =
  | Ended of Mynos.status
  | Stopped                  (** still there: {!continue} it, {!wait} again *)

val wait : int -> state
(** As {!Mynos.wait}, but it returns too when the child is stopped, once
    each time. *)

val interrupt : int -> unit
(** End a process and all it started, as Ctrl-C ([Signaled 2]), but those
    that handle SIGINT, which do as they please. These five
    raise {!Mynos.Error} as {!Mynos.kill} does, for the process named. *)

val kill : int -> unit
(** The same, as killed ([Signaled 9]). *)

val stop : int -> unit
(** Stop a process and all it started: none of their threads runs until
    {!continue}. What is sent to them meanwhile waits. *)

val continue : int -> unit

val resized : int -> unit
(** Its terminal's size has changed (SIGWINCH): nothing, but for a program
    that handles it. *)

val signal : int -> int -> unit
(** One process only, by the signal's number: {!sigint}, {!sigterm} and
    {!sigkill} end it, {!sigstop} stops it, {!sigcont} continues it. *)

val sigint : int
val sigkill : int
val sigterm : int
val sigcont : int
val sigstop : int

val is_stopped : int -> bool
