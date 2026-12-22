type t

(** A link cable to another Game Boy (MyNOS's, mynos-wsnk). *)
type link = {
  exchange : int -> int;                       (** our clock: our byte out, theirs back (0xFF none) *)
  set_receiver : (int -> int) option -> unit;  (** their clock: what answers it, given to the cable *)
}

val create :
  sb:Mmap_register.t ->
  sc:Mmap_register.t ->
  ic:Interrupt_controller.t ->
  ?print_serial_port:bool ->
  unit ->
  t

val set_link : t -> link option -> unit

(** our clock's transfer, its machine cycles *)
val run : t -> mcycles:int -> unit

(** their clock: their byte in, ours out (the cable's thread calls it) *)
val receive : t -> int -> int

include Addressable_intf.S with type t := t
