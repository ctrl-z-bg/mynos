(** Each user's home is that user's (doc/decisions/users.md): the check the
    service of the system's disk (fatfs, ext2fs) makes of its callers, beside
    {!Fsguard}'s. The list of the users is the disk's own [etc/users], read
    here and not asked of userd, which reads it from this disk.

    The system's programs (user 0): everything. A user's:
    - its home, all of it, but not the folder's own name;
    - another's home: nothing, an administrator's programs neither;
    - [home/shared]: who is in the group [shared];
    - a folder of [home] that is nobody's: the administrators;
    - the rest of the disk: read by all, changed by the administrators. *)

type t

val make : service:string -> read:(unit -> string option) -> t
(** [service] as {!Fsguard.guard}'s; [read ()] the text of [etc/users], [None]
    without one. *)

val guard : t -> Ipc.caller -> 'a Fs.request -> unit
(** @raise Ipc.Remote_error "denied: ..." (as {!Fs.fail}) *)

val allow : t -> Identity.t -> string -> write:bool -> unit
(** The same for one name, for who opens files of the disk for others (pagerd).
    @raise Failure "denied" (as {!Fs.fail}) *)

val owner : t -> string -> int
(** Whose a file there is, for a file system that does not keep it, or for a
    file the system makes: its home's, else 0. *)
