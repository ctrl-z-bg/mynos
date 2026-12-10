(** The processors' load, each one's (mynos-vva4): the time each spent in
    its idle thread, as the kernel counts it (its counters,
    mynos-core/kernel/kstat.h). A module of its own, as {!Machine}: its C
    primitive ([caml_mynos_cpu_times]) came after MyNOS 1.0.2, and a
    bytecode program carries the primitives of every module it links;
    a package that links it says so ([MIN_MYNOS]). *)

type times = {
  cycles : float;         (** the processors' clock now, in cycles *)
  idle : float array;     (** each processor's cycles in its idle thread *)
}
(** The cycles are the TSC's (x86) or the generic timer's (AArch64): only
    their differences mean something. *)

val times : unit -> times
(** Now. One element of [idle] for each processor that runs. Raises
    [Mynos.Error] if the kernel does not tell. *)

val busy : times -> times -> float array
(** Between two readings, how busy each processor was: 0 to 100 (%). *)
