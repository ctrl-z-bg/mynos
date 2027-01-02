(** A disk's partition table, MBR or GPT: read, changed, written
    (doc/decisions/disks.md 1, mynos-onhm.1). One module for every program
    that reads or writes one: the file services' search for the system's
    disk (services/fs/drives.ml), ext2fs, the imager, the disks service.

    No I/O of its own: the disk is read through a function, and what is to
    be written is returned as sectors. Sector numbers are of 512 bytes; on
    an i386 (31-bit ints) below 2^30, disks of 512 GB.

    Written from the UEFI specification (2.10, chapter 5: the GPT and the
    protective MBR) and the MBR's customary layout (entries at 446, the
    extended partition's chain of EBRs). *)

exception Bad of string
(** A change that cannot be made, or a table that cannot be written: why. *)

type scheme = Mbr | Gpt

type part = {
  slot : int;          (** MBR: 0 to 3, a logical one 4 and on; GPT: its entry *)
  first : int;
  last : int;          (** sectors, both included *)
  mbr_type : int;      (** the MBR's type byte (GPT: 0) *)
  type_guid : string;  (** GPT: the type's 16 bytes as on the disk (MBR: "") *)
  guid : string;       (** GPT: the partition's own (MBR: "") *)
  name : string;       (** GPT: its name, UTF-8 (MBR: "") *)
  active : bool;       (** MBR: the boot flag *)
  attrs : string;      (** GPT: its 8 bytes of attributes *)
  logical : bool;      (** MBR: in the extended partition (read, never changed) *)
  raw : string;        (** the entry as read: written back as it was while unchanged *)
}

type t = {
  scheme : scheme;
  sectors : int;             (** the disk's *)
  parts : part list;         (** by slot *)
  boot_code : string;        (** sector 0's first 440 bytes *)
  signature : string;        (** MBR: the disk's 4 bytes at 440 *)
  disk_guid : string;        (** GPT *)
  first_usable : int;
  last_usable : int;
  notes : string list;       (** what was wrong and put right, or left *)
}

val sector : int
(** 512 *)

val align : int
(** 2048: where new partitions start, 1 MB apart *)

(** {1 Types} *)

val esp : string
val basic_data : string
val ms_reserved : string
val ms_recovery : string
val linux_fs : string
val linux_swap : string
val linux_lvm : string
val bios_boot : string
(** GPT types, as on the disk *)

val fat_types : int list
(** The MBR's FAT types: 0x01, 0x04, 0x06, 0x0B, 0x0C, 0x0E *)

val guid_of_text : string -> string
(** ["C12A7328-F81F-11D2-BA4B-00A0C93EC93B"]: its 16 bytes as on the disk *)

val guid_text : string -> string
(** The other way *)

val type_name : part -> string
(** ["EFI system"], ["FAT32 (LBA)"], ["Linux"]..., or the type's number *)

val mbr_type_of_gpt : string -> int
(** The MBR type closest to a GPT type (for a table converted): 0xEF, 0x07... *)

(** {1 Reading} *)

val u16 : string -> int -> int
val u32 : string -> int -> int
val u64 : string -> int -> int
(** Little-endian numbers (u64: the low 62 bits, an i386's low 30) *)

val is_bpb : string -> bool
(** A FAT boot sector (a volume on the whole disk: no table) *)

val mbr_entries : string -> part list
(** Sector 0's four entries that are not empty, the EBRs not followed *)

val is_gpt_header : string -> bool
(** ["EFI PART"] *)

val gpt_entries : (int -> int -> string) -> sectors:int -> string -> part list
(** The entries a GPT header points to, not empty; no CRC checked *)

val read : ?backup:bool -> (int -> int -> string) -> sectors:int -> t option
(** [read r ~sectors]: the table of a disk of [sectors], [r lba n] reading
    [n] sectors. None: no table (no 0xAA55, or a FAT volume on the whole
    disk). A protective MBR's GPT: the primary if its CRCs match, else the
    backup (noted); a GPT whose two headers are both wrong: the MBR as it
    is, noted. An MBR's logical partitions are read from its EBRs.
    [~backup:false]: a whole primary's backup is not read too (a reader
    that looks often and writes nothing) *)

(** {1 Changing} *)

val empty : scheme -> sectors:int -> t
(** A table with no partitions: a new GPT (128 entries, a new disk GUID)
    or MBR (no boot code, a new signature) *)

val gaps : t -> (int * int) list
(** The room that no partition takes, (first, last), each starting on
    {!align} and at least that long *)

val add : t -> ?slot:int -> first:int -> last:int -> ?mbr_type:int -> ?type_guid:string
  -> ?name:string -> ?active:bool -> unit -> t * part
(** A partition added: [first] to [last] within the usable sectors, on no
    other; the first free slot, or [slot]. GPT: a new GUID; the type
    [type_guid] (else basic data). MBR: [mbr_type] (else 0x0C), [active]:
    the only active one. Bad otherwise. *)

val remove : t -> int -> t
(** The partition of that slot taken out (not a logical one) *)

val resize : t -> int -> last:int -> t
(** Its last sector moved: grown into the room after it, or shrunk. The
    table only: the file system in it is not changed *)

val set_type : t -> int -> ?mbr_type:int -> ?type_guid:string -> unit -> t
val set_name : t -> int -> string -> t
val set_active : t -> int -> t

(** {1 Writing} *)

type image = {
  mbr : string;               (** sector 0 *)
  primary : string;           (** GPT: the header at 1 ("" for an MBR) *)
  entries : string;           (** GPT: the entries, at [entries_at] and [backup_entries_at] *)
  entries_at : int;
  backup_entries_at : int;
  backup : string;            (** GPT: the header at [backup_at] *)
  backup_at : int;
}

val image : t -> image
(** The table's sectors. Bad if it cannot be written: partitions that
    overlap or leave the disk, an MBR's partition past 2^32 sectors *)

val to_write : image -> (int * string) list
(** The sectors in the order they are best written: the entries, the
    backup header, the primary, sector 0 last (a table valid only once
    whole) *)

val describe : t -> string list
(** One line for the table, one for each partition and gap *)

(** {1 Helpers} *)

val crc32 : string -> int32
(** zlib's CRC-32, the GPT's *)

val random_bytes : int -> string
val new_guid : unit -> string
(** A random GUID (version 4), in a GPT's byte order *)
