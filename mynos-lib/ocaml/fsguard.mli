(** A file service's check of its callers (mynos-ewyy.4,
    doc/decisions/filesystem.md, proposals A and D): a process in a
    confined namespace (an agent's task, made from a profile by mountd)
    reaches only the folders of the service its table shows, read-only
    where they are, and nothing where the profile hides (/etc/secrets).
    tmpfs, fatfs and sshfs call it at each request that names a file: a
    program that speaks fs/1 to them by name, not through libmynos's
    table, is held to the same.

    The caller's namespace comes from the kernel (native 47); what it sees,
    from mountd (mount/1's view), kept here until the kernel's generation
    of that namespace moves on. The system's namespace, and one of
    [ns new]'s (not confined), reach everything. *)

val ns_of : int -> int
(** A process's namespace: 0, the system's. *)

val may_set : Ipc.caller -> service:string -> writable:bool -> unit
(** [Fs.Set] of an open file: a confined caller must have it open to write
    (it may see its folder read only, and the descriptor does not say);
    fails with [denied]. *)

val guard : Ipc.caller -> service:string -> 'a Fs.request -> unit
(** Returns if the request may go on.
    Of a [fatfs] the names are compared as FAT does, capitals or not.
    @raise the reply [denied] (a name the namespace does not show, or
    hides), [read_only] (a change where it is read-only) *)

val secrets : Ipc.caller -> service:string -> 'a Fs.request -> unit
(** The system's disk: its [etc/secrets] is secretsd's alone (mynos-ewyy.7),
    the process registered as ["secrets"], which serves it at [/etc/secrets]
    to the programs its rules name. Returns if the request may go on; to
    anyone else, ipcd's bridge too, what names it is refused, and to
    everyone renaming [etc].
    @raise the reply [denied] *)

val reaches : int -> service:string -> bool
(** Whether process [pid] reaches the service at all: not confined, or its
    namespace shows some folder of it (ipcd's proxies of another machine's
    file services). *)

val confined : int -> service:string -> bool
(** Whether process [pid]'s requests to the service are held to folders
    at all: a system call for the system's namespace (no), the cached
    view for another. ipcd reads a proxy's messages only when it is (the
    rest pass as they are). *)

val clean : string -> string
(** {!Mount.clean}. *)

val heir : ?fd:int -> caller:int -> owner:int -> int -> int
(** fs/1's [Take] on a descriptor of [owner]'s: whose it becomes. With 0 the
    caller's, if it is the owner's child; with a pid that child's, if the
    caller is the owner. With [-secret] (below -1) and the descriptor [fd]:
    from the owner an offer, and it stays the owner's; from another, with
    the same secret, it becomes that one's, once (a descriptor passed in a
    local socket, SCM_RIGHTS: libmynos's socket.c). Else the request
    fails, [denied]. *)

(** {2 The pager, and the files it holds} ({!Fs.Lend}, {!Fs.Lent}) *)

val pager : unit -> int
(** The process registered as ["pager"], or -1. *)

type held
(** Of a file: whether the pager has it shared in processes' memory. *)

val not_held : unit -> held
val hold : held -> int -> unit
(** The pager, by its pid, holds the file with one descriptor more. *)

val let_go : held -> int -> unit
val held : held -> bool
(** False again if that pager has ended. *)
