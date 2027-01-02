(** Time zones: what a clock on the wall says (doc/decisions/time-zone.md).
    The system's clock is UTC always ({!Mynos.time}), and so are the dates of
    files; a zone is for showing them.

    The machine's zone is [/etc/localtime], a compiled zone of the IANA's
    database, and its name [/etc/timezone], as on Linux: C programs (musl's
    [localtime]) and OCaml's [Unix.localtime] follow them by themselves, but
    read them once. This module reads them when asked. All the zones are in
    [/share/zoneinfo]. timed sets the machine's ({!Timed.set_zone}). *)

type t

val utc : t

val current : unit -> t
(** The machine's now; or the environment's [TZ], if it is set. {!utc} if there
    is none, or it cannot be read. *)

val name : unit -> string
(** ["Europe/Rome"]; ["UTC"] if none was set. *)

type moment = {
  year : int; month : int; day : int;            (** from 1 *)
  weekday : int;                                 (** 0: Sunday *)
  hour : int; minute : int; second : int;
  offset : int;                                  (** seconds ahead of UTC *)
  zone : string;                                 (** ["CET"], ["CEST"], ["UTC"] *)
}

val moment : t -> float -> moment
(** That time (seconds since 1970, UTC) in the zone. *)

val seconds : t -> int -> int -> int -> int -> int -> int -> float
(** [seconds zone year month day hour minute second]: the time at which the
    clocks there say that. Of an hour that comes twice, or never, one near. *)

val date : t -> float -> string
(** ["2027-01-02"] *)

val to_minute : t -> float -> string
(** ["2027-01-02 17:05"] *)

(** {1 The database} *)

val names : unit -> string list
(** Those of [/share/zoneinfo], in order. *)

val load : string -> string
(** A zone's file, by its name.
    @raise Failure if there is none, or it is not a zone *)

val parse : string -> t
(** What is in such a file.
    @raise Failure it is not one *)

val rule : string -> t
(** A zone by its rule, as POSIX writes it: ["CET-1CEST,M3.5.0,M10.5.0/3"].
    @raise Failure it is not one *)
