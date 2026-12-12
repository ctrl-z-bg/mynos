(** Each thread's processor time and name (mynos-85zk.5): in a program of
    several threads, which one works. A module of its own, not in
    {!Mynos}: its C primitives came after MyNOS 1.0.1, and a bytecode
    program carries the primitives of every module it links, so a package
    that links only [Mynos] still starts on a 1.0.1 (or a [v1.x]) system
    (as {!Machine}). Link this one only in the system's own programs. *)

type t = {
  tid : int;       (** the thread's id (gettid's; the first thread's is the pid) *)
  cpu_ms : int;    (** its processor time, in milliseconds (the timer's ticks that found it running) *)
  name : string;   (** the name it gave itself ({!set_name}), [""] if none *)
}

val of_process : int -> t list
(** A process's threads (system call 41). Raises {!Mynos.Error} for a
    process that is not there. *)

val set_name : string -> unit
(** Name the calling thread (system call 42; its first 15 bytes kept), as
    {!of_process} and [ps -t] show it. An OCaml thread ([Thread.create])
    is a thread of the kernel's: each names itself. A program of many
    commands names its main thread after the one it runs (nettools's sshd,
    utils's grep): {!shown_name}. *)

val shown_name : Mynos.process -> string
(** What to show a process as (ps, the System window, top): its main
    thread's name (the thread whose tid is the pid), if it gave itself
    one, else the kernel's name of it, its program's (mynos-32ji). Only
    shown: the kernel's name stays the process's identity (secretsd's
    rules, the recordings), which a program cannot change. *)
