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

(** {2 Process groups} (doc/decisions/groups.md): numbers the kernel keeps, for
    the programs that ask (a Unix shell); the system's own shell has no need. *)

val group : int -> int
(** A process's group (0: the caller's); 1 the system's; negative: no such process. *)

val session : int -> int

val set_group : int -> int -> bool
(** [set_group pid g]: the caller's, or a child's ([g] 0: a group of its own). *)

val in_front : foreground:int -> int -> bool
(** For a console: whether a process may read when [foreground] (a pid, [-N] for
    group N, 0) is in front: only a group keeps the others from it. *)

val has_group : session:int -> int -> bool
(** Whether a group is there, in that session. *)

val signal_group : int -> int -> unit
(** A signal to all in a group; nothing if it is gone. *)
