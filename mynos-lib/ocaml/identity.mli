(** Whose a process is (native call 52, doc/decisions/users.md): what the
    kernel says of a caller, in one call. A module of its own, not fields of
    {!Ipc.caller}: a package that uses [Ipc] still starts on a system whose
    runtime does not have the primitive. For the system's services. *)

type t = {
  pid : int;
  user : int;              (** 0: the system *)
  confined : bool;         (** in a fence: an agent's task *)
  groups : int list;       (** at most 32; not the user's own, its number *)
}

val nobody : t
(** What is taken for the identity of a process that is not there: a user
    that has nothing. *)

val of_pid : int -> t
(** A process's (0: ours); {!nobody} if there is none. *)

val of_channel : int -> t
(** That of the process at the other end of one of our channels. *)

val in_group : t -> int -> bool
(** The system is in every group. *)

val admin_group : int
(** The administrators' group, 10; userd's list may not change it. *)

val shared_group : int
(** Who may use /home/shared, 100. *)

val room_group : int
(** Who may use the microphone and the camera when not at the screen, 102. *)

val admin : t -> bool
(** The system, or an administrator's program that is not confined. *)

val open_port : int -> bool
(** One of our ports is for the other users' programs too, who find its name
    as [NAME@USER] ({!Mynos.lookup}), never by the name alone:
    {[let port = Mynos.register "chat" in
      ignore (Identity.open_port port);
      I.serve_port port handler]}
    Who calls is in {!of_pid}[ caller.pid]. Closed again when the port changes
    owner or our process its user. [false]: not ours, or we are in a fence. *)

val close_port : int -> bool
(** For our user's programs only, as every port is when it is made. *)

(** {1 userd's} (the privilege MYNOS_PRIV_USERS) *)

val set : int -> user:int -> groups:int list -> bool
(** A process is that user's from now on, without privileges. *)

val revoke : user:int -> group:int -> unit
(** No process of the user is in the group any more. *)

val watchers : int -> unit
(** Who is in the group may record and read the kernel's log. *)

val drop : int list -> bool
(** Our own groups, fewer (anybody's). *)
