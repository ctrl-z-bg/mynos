(** The services init supervises, listed, started, stopped, restarted: a
    request to init, which serves "supervisor/1" as the service
    [supervisor] (init/init.ml; doc/decisions/package-services.md). pkg
    asks it when a package with services is installed, upgraded or
    removed; [sh]'s [service] command, for the user and for the packages'
    scripts.

    A service is named by its program's file, without [.byte] ([jsd]), by
    its program's path, or by its whole command line. The name is one
    service's: the system's (init.rc) first, then the first package's.

    Any process may ask, as it may [kill] (MyNOS has one user), with
    kill's line: not the drivers. The system's services can be restarted,
    not stopped; the packages' ([/disk/pkg/services]), both. Only what
    init.rc and the packages' files name is ever started. *)

type info = {
  name : string;       (** ["jsd"] *)
  command : string;    (** its program and arguments *)
  package : string;    (** the package it is of; [""]: the system's *)
  pid : int;           (** 0: not running *)
  state : string;
  (** ["running"]; ["ended"] (by itself, with 0); ["stopped"] (asked);
      ["failed"] (it crashed, and is not started again) *)
}

type _ request =
  | List : info list request
  | Start : string -> info list request
  | Stop : string -> info list request
  | Restart : string -> info list request

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val list : unit -> info list

val start : string -> info list
(** Start it, if it is not running. The reply comes once it has registered
    a name (so that its clients find it), has ended with 0, or has run for
    two seconds. @raise Ipc.Remote_error (with the reason) if it is not
    known, or ends at once with an error: it is not tried again then. *)

val stop : string -> info list
(** End it (as [kill] does), and do not start it again until the next
    boot, or {!start}. *)

val restart : string -> info list
(** {!stop}, then {!start}: its program read again from its file. *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : handler -> 'b
(** Register as [supervisor] and answer (init). *)
