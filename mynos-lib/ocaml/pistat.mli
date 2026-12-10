(** A Raspberry Pi's clock, temperature and throttling, over typed IPC
    ([pistat/1]: pistatd, in C, services/pistat/pistatd.c; mynos-sk1y),
    from its firmware. *)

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

type _ request = Status : status request

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val status : unit -> status option
(** [None] when there is no [pistat] service (not a Pi). *)

val describe : status -> string * bool
(** ["ARM 1800 MHz of 1800 · 54.0 C · no throttling"], and whether
    something to worry about happened (under-voltage, throttling, the
    clock capped, the temperature limit: now or since boot). *)
