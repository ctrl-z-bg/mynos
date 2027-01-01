(** A Zilog Z80, an instruction at a time, its T-states counted
    (doc/decisions/retro-emulators.md). Pure OCaml, [int] only: every byte
    masked ([land 0xFF]), every word ([land 0xFFFF]), the same on 31 and
    63 bits. All the prefixes (CB, ED, DD, FD, DDCB, FDCB), the
    undocumented instructions and flags (bits 3 and 5), MEMPTR, as FUSE
    has them. *)

type bus = {
  fetch : int -> int;            (** an opcode's read (an M1 cycle): address
                                     0..0xFFFF -> 0..0xFF *)
  read : int -> int;             (** any other read of memory *)
  write : int -> int -> unit;
  input : int -> int;            (** a port: its whole 16 bits (BC, or A and n) *)
  output : int -> int -> unit;
}
(** Memory and ports. [fetch] is apart from [read] for the machines that
    need it (contention, paging on M1) and for watchpoints, which look at
    [read] only: the instructions' fetches are breakpoints' business. The
    bytes of an instruction after its opcode (operands, displacements)
    are [read]s. *)

type t

val create : bus -> t
(** Reset: PC 0, interrupts off, IM 0, AF and SP 0xFFFF. *)

val set_bus : t -> bus -> unit
(** Watchpoints: a bus that checks, put in only while there are some. *)

val bus : t -> bus
val reset : t -> unit

val step : t -> int
(** One instruction, all its prefixes (a run of DD and FD: each but the
    last a 4-T-state NOP, as the chip); in HALT, 4 T-states. Its
    T-states, also added to [tstates]. *)

val interrupt : t -> int -> int
(** /INT, this byte on the data bus (IM 2's vector, IM 0's instruction:
    RST only): the T-states of its acceptance; 0 if not accepted (IFF1
    off, or just after EI): the machine asks again while its /INT lasts.
    Leaves HALT. *)

val nmi : t -> int
val halted : t -> bool
val set_halted : t -> bool -> unit
(** A saved machine's HALT given back (its PC on the HALT instruction, as
    the CPU leaves it while halted). *)

val hidden : t -> int
val set_hidden : t -> int -> unit
(** What the registers do not show and the next instructions depend on,
    for a state: HALT (bit 0: an interrupt then resumes after the HALT),
    the last instruction an EI (bit 1: no interrupt before the next one),
    Q (bits 8-15: the flags the last instruction set, which SCF and CCF
    read). *)

val tstates : t -> int
val set_tstates : t -> int -> unit

val set_contention :
  t -> mem:(int -> int -> int) -> io_early:(int -> int -> int) -> io_late:(int -> int -> int) -> unit
(** Contention (mynos-frmu): every cycle of an instruction timed as it
    happens, as FUSE does. [mem now addr]: the delay before a cycle with
    [addr] on the bus starts at T-state [now] (as [tstates] counts): a
    memory read or write (3 T-states), an opcode's fetch (4), or one of
    an instruction's internal T-states (FUSE's contend_read_no_mreq, at
    the address its bus holds then: IR, HL, PC...). A port's 4: [io_early
    now port] gives the T-state after its first, when the port is read or
    written, [io_late now port] the T-state after the other three. An
    instruction's T-states are then its constant plus the delays.
    Invalid_argument in a core built without contention (a machine's
    z80_config.ml: [let contention = false], the MSX's). *)

val set_contention_table :
  t -> delays:Bytes.t -> pages:int -> io_early:(int -> int -> int) -> io_late:(int -> int -> int) -> unit
(** The same, faster (no call a cycle): a cycle's delay [delays]'s byte at
    the T-state into the frame ([now] minus the base: [set_contention_base]),
    if its address's 16 KB are contended (bit p of [pages]: p * 0x4000);
    none past the table's end. *)

val set_contended_pages : t -> int -> unit
(** The pages contended now (a bank paged in or out). *)

val set_contention_base : t -> int -> unit
(** [tstates] minus the T-state into the frame, before an instruction
    (or an interrupt) if they no longer differ by it. *)

val clear_contention : t -> unit
(** No contention again: a cycle's cost back to a test of a flag. *)

val now : t -> int
(** While an instruction runs (in a bus function), the T-state of its
    cycle now, if there is contention; else [tstates], its start. *)

type reg =
  | A | F | B | C | D | E | H | L | AF | BC | DE | HL
  | AF' | BC' | DE' | HL' | IX | IY | SP | PC | I | R
  | IM | IFF1 | IFF2 | MEMPTR

val get : t -> reg -> int
val set : t -> reg -> int -> unit
(** Values masked to the register's width. *)

val registers : t -> (string * int) list
(** All of them, named: emu/1's [regs]. *)

(** {2 Decoding: the core's rules, shared with Z80_disasm} *)

type prefix = Plain | Cb | Ed | Dd | Fd | Ddcb | Fdcb

val decode : (int -> int) -> int -> prefix * int * int * int
(** [decode read pc]: the prefix, the opcode, its displacement (DD, FD,
    DDCB, FDCB: signed; else 0), the address after the opcode (and, for
    DDCB and FDCB, after the displacement and the opcode, which come in
    that order). A run of DD and FD counts as its last one, as [step]
    takes it. *)

(** The fields' names: [r8] "B" "C" "D" "E" "H" "L" "(HL)" "A"; [rp] "BC"
    "DE" "HL" "SP"; [rp2] "BC" "DE" "HL" "AF"; [cc] "NZ" "Z" "NC" "C" "PO"
    "PE" "P" "M"; [alu] "ADD A," "ADC A," "SUB " "SBC A," "AND " "XOR "
    "OR " "CP "; [rot] "RLC" "RRC" "RL" "RR" "SLA" "SRA" "SLL" "SRL". *)

val r8 : string array
val rp : string array
val rp2 : string array
val cc : string array
val alu : string array
val rot : string array
