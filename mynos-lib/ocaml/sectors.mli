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
(** Whole sectors, from [lba]. *)

val kb : t -> int
(** How much it keeps. *)
