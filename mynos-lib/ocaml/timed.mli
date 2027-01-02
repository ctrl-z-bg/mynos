(** time/1: the time from the network, with the service [time] (timed:
    services/time; doc/decisions/timed.md). timed asks NTP servers for the
    time once the network is up, and again each hour, and sets the clock
    (CLOCK_REALTIME; the time since boot never jumps). Reading the time
    needs no service: {!Mynos.time}. *)

type status = {
  synchronized : bool;   (** the clock was set, or found right, by a server *)
  server : string;       (** the last that answered ([""]: none yet) *)
  offset : float;        (** how far behind the clock was then, in seconds
                             (negative: ahead), before it was set *)
  age : float;           (** how long ago that was, in seconds *)
  error : string;        (** why the last try failed ([""]: it did not) *)
}

type zone = {
  name : string;         (** the machine's time zone: ["Europe/Rome"] *)
  short : string;        (** what it is called now: ["CET"] *)
  ahead : int;           (** how far ahead of UTC it is now, in seconds *)
}

type _ request =
  | Status : status request
  | Sync : status request
  | Zone : zone request
  | Set_zone : string -> unit request

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val status : unit -> status

val sync : unit -> status
(** Ask the servers now; the answer when it is done (some seconds at most).
    At most once each 15 s: sooner, the status as it is. *)

val zone : unit -> zone
(** The machine's time zone. To show a time, {!Zone}: this is for who has not
    the files, and for displayd's clock. *)

val set_zone : string -> unit
(** Another, by its name in [/share/zoneinfo]: [/etc/localtime] and
    [/etc/timezone] written. An administrator's.
    @raise Ipc.Remote_error who asks may not, or there is no such zone *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : handler -> 'b
(** Register as [time] and answer (timed). *)
