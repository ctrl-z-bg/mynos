(** svclog/1: each service's output, kept by logd (services/logd;
    doc/decisions/service-management.md, 6). init starts the services of
    its second phase and the packages' with [MYNOS_CONSOLE=log]: what they
    write goes to logd's console service, [log], which writes it on (the
    screen, the serial log), keeps each service's last lines, and appends
    them to [/var/log/services/NAME.log]. *)

type _ request =
  | Lines : string * int -> string list request
      (** a service's last [n] lines (0: all that are kept), the oldest
          first; [] for a service that wrote nothing *)
  | Name : int * string -> unit request
      (** init: the process [pid] is the service [name] (its lines so
          far, and from then on, are the service's) *)
  | Names : string list request
      (** the services that wrote something, this boot *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val lines : ?n:int -> string -> string list
(** {!Lines}, asked of logd ([svclog]). @raise Mynos.Error if logd is not
    there. *)

val name : int -> string -> unit
(** {!Name}: init's. *)

val names : unit -> string list

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : handler -> 'b
(** Register as [svclog] and answer (logd). *)
