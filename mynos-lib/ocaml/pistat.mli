(** A Raspberry Pi's clock, temperature and throttling, over typed IPC
    ([pistat/1]: pistatd, in C, services/pistat/pistatd.c; mynos-sk1y),
    from its firmware; a Pi 5's real-time clock (mynos-lm9z.13). *)

type status = {
  hz : int;                (** the ARM's clock now, as the firmware set it *)
  max_hz : int;
  measured_hz : int;       (** as the firmware measures it *)
  millidegrees : int;      (** the temperature, thousandths of a degree C *)
  max_millidegrees : int;  (** its limit *)
  throttled : int;         (** bit 0 under-voltage, 1 the clock capped, 2
                               throttled, 3 the soft temperature limit;
                               16-19 the same since boot. -1: not told *)
}

type _ request =
  | Status : status request
  | Rtc : int request            (** seconds since 1970; -1: no real-time clock *)
  | Save_clock : bool request    (** the clock now into the real-time clock *)
  | Tryboot : bool request       (** the next restart once from tryboot.txt *)
  | On_trial : bool request      (** this boot the firmware's tryboot *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val status : unit -> status option
(** [None] when there is no [pistat] service (not a Pi). *)

val rtc : unit -> int option
(** The real-time clock, in seconds since 1970: [None] without one (a Pi 4)
    or without the service. *)

val save_clock : unit -> bool
(** The clock now saved into the real-time clock (timed's, once NTP set
    it; pistatd writes its own clock, never a number given): whether it
    was. *)

val tryboot : unit -> bool
(** The next restart once from the firmware's tryboot.txt (a new system
    tried; the restart after, config.txt's again): whether the firmware
    took it. *)

val on_trial : unit -> bool option
(** Whether this boot is the firmware's tryboot (a system on trial:
    probation); [None] without the service. *)

val describe : status -> string * bool
(** ["ARM 1800 MHz of 1800 · 54.0 C · no throttling"], and whether
    something to worry about happened (under-voltage, throttling, the
    clock capped, the temperature limit: now or since boot). *)
