(** The services init supervises, listed, started, stopped, restarted: a
    request to init, which serves "supervisor/1" as the service
    [supervisor] (init/init.ml; doc/decisions/package-services.md). pkg
    asks it when a package with services is installed, upgraded or
    removed; [sh]'s [service] command, for the user and for the packages'
    scripts.

    A service is named by its program's file, without [.byte] ([jsd]), by
    its program's path, or by its whole command line. The name is one
    service's: the system's (init.rc) first, then the first package's.

    A service with more than one provider ([js]: the system's jsd, or a
    package's; doc/decisions/service-providers.md) is in the list once for
    each, under the service's name; one of them runs. A request names the
    service, or one provider by its program or command line, and is
    answered with all of them.

    Any process may ask, as it may [kill] (MyNOS has one user), with
    kill's line: the drivers are only turned on or off at boot. The
    essential services (init.rc's first phase, before [await disk], and
    the shell) can be restarted, not stopped nor turned off; the others,
    the system's and the packages' ([/usr/local/pkg/services]), all of it.
    What starts at boot: the defaults, and the user's choices in
    [/etc/services] ([off NAME], [on NAME];
    doc/decisions/service-management.md). Only what init.rc and the
    packages' files name is ever started. *)

type info = {
  name : string;       (** ["jsd"] *)
  command : string;    (** its program and arguments *)
  package : string;    (** the package it is of; [""]: the system's *)
  pid : int;           (** 0: not running *)
  state : string;
  (** ["running"]; ["ended"] (by itself, with 0); ["no device"] (a driver
      whose hardware is not there: {!exit_no_device}); ["stopped"] (asked);
      ["failed"] (it crashed, and is not started again; a provider: passed
      over); a provider not running: ["standby"], or ["next"] (its turn, at
      the next boot or {!restart}: the one that runs is in use) *)
}

(** A service in full: {!details}. *)
type detail = {
  info : info;
  essential : bool;    (** restarted only: never stopped nor off at boot *)
  driver : bool;       (** the io privilege: on or off at boot only *)
  at_boot : bool;      (** started at boot, the user's choice or the default *)
  default_boot : bool; (** at boot by default (init.rc's, its package's) *)
  since : float;       (** started at (seconds since boot); 0: not running *)
  restarts : int;      (** started again after it ended, in this boot *)
  needs : string list;     (** the services it needs (init.rc's [needs]) *)
  needed_by : string list; (** the services that need it *)
}

type _ request =
  | List : info list request
  | Start : string -> info list request
  | Stop : string -> info list request
  | Restart : string -> info list request
  | Details : detail list request
  | On : string -> detail list request
  | Off : string -> detail list request
  | Default : string -> detail list request

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val exit_no_device : int
(** 69: a driver's exit code when the hardware it drives is not there (C's
    MYNOS_EXIT_NO_DEVICE, mynos.h). init logs "no device", shows it so, and
    does not start it again: as an exit with 0, not a failure. *)

val list : unit -> info list

val start : string -> info list
(** Start it, if it is not running. The reply comes once it has registered
    a name (so that its clients find it), has ended with 0, or has run for
    two seconds. @raise Ipc.Remote_error (with the reason) if it is not
    known, or ends at once with an error: it is not tried again then. A
    provider: considered again, and started if it is its turn and the one
    that runs is not in use. *)

val stop : string -> info list
(** End it (as [kill] does), and do not start it again until the next
    boot, or {!start}. A provider: the next one serves. *)

val restart : string -> info list
(** {!stop}, then {!start}: its program read again from its file. A service
    with providers: the one whose turn it is, even if it was in use. *)

val details : unit -> detail list
(** Every service in full. *)

val on : string -> detail list
(** Started at boot from the next one ([on NAME] in [/etc/services], or
    the line out if that is its default). Not started now: {!start}. *)

val off : string -> detail list
(** Not started at boot from the next one. Not stopped now: {!stop}.
    @raise Ipc.Remote_error for an essential one. *)

val default : string -> detail list
(** At boot as its default says: its line out of [/etc/services]. *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : handler -> 'b
(** Register as [supervisor] and answer (init). *)
