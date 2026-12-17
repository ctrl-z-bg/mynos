(** Snapshots: .sna, .z80 (versions 1, 2 and 3) and .szx; a 48K's or a
    128K's (read_z80, read_szx), or a 48K's alone (load_sna, load_z80). The
    memory is the machine's 64 KB (the RAM at 0x4000-0xFFFF); the border's
    colour comes back. *)

val load_sna : string -> Z80.t -> Bytes.t -> int
(** A .sna's contents: the registers set, the RAM written, then the RETN
    its PC is on the stack for; the border. [Failure] if not one. *)

val load_z80 : string -> Z80.t -> Bytes.t -> int
(** A .z80's contents (compressed or not); the border. [Failure] if not
    one, or not a 48K's. *)

type image = {
  border : int;
  m128 : bool;
  port_7ffd : int;              (** a 128K's last write to 0x7FFD *)
  ay : int array option;        (** a 128K's AY: its 16 registers, then the selected one *)
  ram48 : (int * string) list;  (** a 48K's pages: address, 16 KB *)
  banks : (int * string) list;  (** a 128K's: bank 0-7, 16 KB *)
}

val read_z80 : string -> Z80.t -> image
(** A .z80 of a 48K or a 128K (versions 1 to 3): the registers set, the
    rest returned. *)

val read_szx : string -> Z80.t -> image
(** A .szx (zx-state, as Fuse and Spectaculator write it, and as RZX
    recordings embed it) of a 48K, a 128K or a +2: the registers set (and
    the CPU's HALT), the rest returned. Its pages may be zlib-packed. *)

val save_z80_128 : Z80.t -> (int -> string) -> port_7ffd:int -> ay:int array -> ay_sel:int ->
  border:int -> string
(** A 128K's state as a .z80 (version 3): its banks ([bank k], 16 KB),
    port 0x7FFD's value, the AY's registers. *)

val save_sna : Z80.t -> Bytes.t -> border:int -> string
(** The machine as a .sna (its PC put on the stack of the copy, not of the
    machine). *)

val save_z80 : Z80.t -> Bytes.t -> border:int -> string
(** The machine as a .z80, version 3, its pages compressed. *)
