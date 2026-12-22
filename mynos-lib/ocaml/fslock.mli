(** Locks on the open files of a file service (fs/1's [Lock], mynos-otuj.2):
    what fcntl's F_SETLK and F_OFD_SETLK and flock ask, for the services
    that keep files others may write (tmpfs, fatfs). A lock only stops
    another lock, as on Linux: reads and writes do not look at it. The
    service never waits: a program that wants to asks again. *)

(** Who has a lock: a process (F_SETLK: gone with it, or when it closes any
    descriptor of the file), or an open file (F_OFD_SETLK, flock: every
    descriptor a fork or a dup made of it), known by its position, the same
    ref for all of them. *)
type owner = Process of int | Opened of int ref

type lock = {
  owner : owner;
  flock : bool;        (** flock's: a world of its own, the others' not seen *)
  exclusive : bool;
  first : float;       (** the bytes, from here... *)
  last : float;        (** ...to here; [infinity]: to the end, however long *)
}
(** Bytes as floats: whole up to 2{^53}, where an [int] of the i386 has 31
    bits. *)

type t = lock list
(** A file's locks, [[]] at first. *)

val conflict : t -> alive:(owner -> bool) -> lock -> lock option
(** A lock in the way of this one, if any; those whose owner is gone are
    not. *)

val set : t -> alive:(owner -> bool) -> lock -> t
(** This one put (there is no [conflict]): it takes the place of its
    owner's on the same bytes. The locks of owners gone are dropped. *)

val clear : t -> lock -> t
(** Its owner's locks on its bytes removed. *)

val drop : t -> owner -> t
(** All of an owner's locks removed. *)

val ask : t -> alive:(owner -> bool) -> pid:int -> opened:int ref ->
  int -> float * float -> t option * (int * int * (float * float))
(** fs/1's [Lock] asked by a process, on a descriptor with this position:
    the file's new locks (None: as they were), and the reply. *)
