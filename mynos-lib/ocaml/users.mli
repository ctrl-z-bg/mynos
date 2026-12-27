(** The users (userd, "users/1"; doc/decisions/users.md): who they are, their
    numbers, homes and groups; to become one with its password. The list is
    /etc/users; the passwords, bcrypt's hashes, /etc/secrets/users. *)

type user = {
  name : string;
  number : int;
  home : string;                 (** "/home/ale" *)
  groups : string list;
  password : bool;               (** it has one: it may log in with it *)
}

type _ request =
  | List : user list request
  | Groups : (string * int) list request
  | Become : string -> user request
      (** The caller is that user from now on. For the system's programs
          (login, sshd): no password. "" is who the console is for. *)
  | Login : string * string -> user request
      (** The same with the password, for anybody. *)
  | Check : string * string -> user request
      (** The password only: nothing changes. For the system, and for a
          user's own (the screen's lock). *)
  | Add : string * string * string list -> user request
      (** Name, password ("": none), groups. An administrator's. *)
  | Remove : string -> unit request
      (** Its files stay. An administrator's; not the last one's. *)
  | Password : string * string * string -> unit request
      (** Name, old, new. One's own; an administrator any, without the old. *)
  | Set_groups : string * string list -> unit request
      (** Taken from its processes at once. An administrator's; one
          administrator is always left. *)
  | Rename : string * string -> unit request
      (** The name only: number and home stay. An administrator's. *)
  | Signal : int * int -> unit request
      (** A signal the kernel refused to the caller: an administrator's to a
          program of the system (not init, nor a driver); and INT, STOP or CONT
          from a terminal to what was started in it and is another user's now
          (su, sudo). *)
  | Sudo : string * string -> unit request
      (** The caller is the system's (user 0, no privilege) from now on: an
          administrator's program, with the password ("": given in this
          terminal in the last five minutes), and the command it is about to
          become, for the log. Without a password set, a person says yes
          (approvals). *)
  | Delete : string -> unit request
      (** As [Remove], and its home with all its files: always asked of a
          person first, of an administrator too. *)
  | First : int request
      (** The number of who the console and the screen are for, and nothing
          that needs the disk's secrets: for the services that ask it of each
          new caller. *)
  | Package : string * string -> string request
      (** ["install"], ["remove"] or ["upgrade"] of a package asked by who is no
          administrator: one is asked; then pkg runs as the system, and this is
          what it said. *)
  | Terminal : string * string * (int * string * string) -> int request
      (** a session of that user's, with the password, in a terminal that the system
          holds: its process (login -t), which connects to the caller's port; the
          terminal's kind; a command, [""] a shell. su's, in a window *)
  | Identity : int * int list -> unit request
      (** the caller, the system's, becomes the user of that number, in the groups of
          those: setuid's. For good; the number may be nobody's in the list *)

val call : 'a request -> 'a

val there : unit -> bool
(** Whether this system has userd: one without it has one user. *)

(** {1 The list, as written} *)

type entry = { e_name : string; e_number : int; e_home : string; e_groups : string list }

val default : entry list
(** Without /etc/users: [user], 1000, /home/user, admin and shared. *)

val home : unit -> string
(** The home of who runs this program: [HOME], which login sets from the list
    (/home/NAME). A program writes no home's path in itself: /home/user is a
    second name of one's own home, for the programs from before. *)

val builtin_groups : (string * int) list

val parse : string -> entry list * (string * int) list
(** Users and groups; a line that cannot be read is left out. *)

val print : entry list -> (string * int) list -> string

val good_name : string -> bool
(** A letter, then letters, digits, "-" and "_": 31 at most, lower case. *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : spawn:((unit -> unit) -> unit) -> handler -> 'b
