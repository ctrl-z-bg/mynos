(** The packages' archives (tar, [.tar.gz]) read from their files by pieces:
    neither an archive nor a file in it is ever whole in memory, or in a
    string, whose limit is 16 MB on the i386 (mynos-7wqy.44). *)

exception Bad of string
(** What is wrong with the archive: cut short, damaged. *)

val piece_size : int
(** What is read, and written, at a time. *)

type entry = {
  name : string;        (** its path as the archive has it (a pax header's, if long) *)
  kind : char;          (** ustar's: ['0'] a file, ['5'] a folder, ['1'] a hard link, ['2'] a symbolic one... *)
  mode : int;
  link : string;        (** what a link leads to *)
  size : int;
}

type contents
(** A file's contents, as the archive is read: once, before the next entry. *)

val iter : compression:string -> string -> (entry -> contents -> unit) -> unit
(** The entries of the archive in a file, in its order. All of the archive is
    read, up to a gzip's trailer: when it returns, the CRC-32 was right.
    [compression]: ["none"] or ["gzip"].
    @raise Bad @raise Sys_error when the file cannot be read *)

val text : contents -> string
(** Of a small file (up to 8 MB). @raise Bad *)

val copy : contents -> out_channel -> unit
(** Whatever its size. @raise Bad @raise Sys_error of the output *)

val parts : string -> string list
(** An entry's path, its parts. @raise Bad if it leaves its folder. *)
