(** A disk's sectors, through a cache, for the file systems (fatfs, ext2fs).

    Sectors read are kept (a 128th of the RAM, 2 MB to 64 MB; the oldest go
    first), so that a file read twice, a directory looked up at every command
    (PATH) or two readers of one file read the disk once: a program started
    again is not read again (2 MB, all machines' before, was less than one of
    them: the Pi 500 read its 2.4 MB bench from the card at each start,
    mynos-yd80). Writes go to the disk at once and to the cache. Missing
    sectors are read in runs: one request for consecutive sectors. *)

type t

val make : Block.t -> base:int -> t
(** Of the volume that starts at sector [base] of the disk. *)

val read : t -> int -> int -> Bytes.t
(** [read c lba n]: [n] sectors of the volume from [lba], a fresh buffer. *)

val write : t -> int -> Bytes.t -> unit
(** Whole sectors, from [lba].
    @raise Failure ["io: ..."] the disk did not take them, or something is
    owed to it (below) *)

(** {2 A disk that does not take a write} (mynos-mii0, mynos-tvzi)

    A file system in the middle of a change can neither go on, if a write of
    its tables fails, nor go back. So those are never refused: what the disk
    did not take is owed to it, with all that comes after, in order, and what
    is read is as if it had been written. While something is owed the file
    system begins no change. A disk that was busy, or that is back, gets it
    all; if the machine stops first, the disk is as after a power cut. *)

val write_owing : t -> int -> Bytes.t -> unit
(** The same, never failing: written, or owed. *)

val owes : t -> int
(** How many writes are owed. *)

val settle : t -> bool
(** They are tried again, in order; whether nothing is owed any more. *)

val why : t -> string
(** What the disk said, the first time. *)

val kb : t -> int
(** How much it keeps. *)
