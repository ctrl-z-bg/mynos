(** Konami's SCC (the 051649), the sound chip in some of Konami's MegaROMs
    (Nemesis 2 and 3, Salamander, Space Manbow, King's Valley 2): five
    channels, each a waveform of 32 signed samples played in a loop at
    its own frequency, with a volume of 16 levels. The fourth and fifth
    channels share a waveform. Its registers are at 0x9800-0x98FF of the
    cartridge (mirrored to 0x9FFF) while the bank at 0x8000 is 0x3F:
    0x00-0x7F the waveforms (read back too), 0x80-0x89 the frequencies
    (12 bits, low byte first: a tone of clock / (32 x (f + 1)), silent
    under 9), 0x8A-0x8E the volumes, 0x8F which channels are on.

    As the PSG ({!Ay8910}), a frame's writes are kept with their T-states
    while the sound is on, and [render] makes the frame's samples. *)

type t

val create : unit -> t
val reset : t -> unit

val write : t -> tstate:int -> int -> int -> unit
(** [write t ~tstate offset value]: a write at 0x9800 + [offset] (any
    mirror, [offset] 0 to 0x7FF). *)

val read : t -> int -> int
(** A read at 0x9800 + [offset]: the waveforms, 0xFF elsewhere. *)

val image : t -> Bytes.t
(** What the 2 KB at 0x9800-0x9FFF read now: kept up to date as the
    waveforms are written (the machine maps reads there). *)

val set_on : t -> bool -> unit

val render : t -> frame_tstates:int -> int -> int array
(** [render t ~frame_tstates n]: the frame's sound as [n] samples (the
    PSG's count for the frame), each the mean of the channels over its
    time, in the PSG's scale; zeros when off. *)

val registers : t -> int array
(** The five frequencies, the five volumes, which channels are on, then
    the four waveforms' 128 samples (signed), as the program last wrote
    them: the tests read what a player plays (with the sound on, the
    frame's writes are applied at once). *)

val active : t -> bool
(** Whether a channel is on and audible: else [render] need not be mixed. *)

val state_size : int
val save : t -> string
val restore : t -> string -> unit
