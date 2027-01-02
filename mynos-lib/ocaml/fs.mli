(** fs/1, the protocol of the file services (mynos-lib/include/mynos_fs.h):
    memrofs (the RAM disk, [/], read-only), tmpfs ([/tmp]), fatfs
    ([/home/user]). Programs use files through the standard library (libmynos
    speaks this protocol for them); this module speaks it typed, for the
    services and for programs that want to.

    {[
      let c = Fs.connect "fatfs" in
      Fs.call c (Fs.List "docs")        (* [("a.txt", 12); ("old", -1)] *)
    ]}
    Paths are inside the service: ["docs/a.txt"], no leading slash. A
    descriptor belongs to the process that opened it. *)

type info = {
  mode : int;           (** the kind and the permissions, as Unix's [st_mode] *)
  uid : int; gid : int;
  size : float;         (** a float: more than an i386 [int] holds *)
  links : int;          (** its names *)
  ino : int;
  atime : float; mtime : float; ctime : float;   (** seconds since 1970; 0: not kept *)
}

type change = {
  to_mode : int; to_uid : int; to_gid : int;     (** -1: as it is *)
  to_atime : float; to_mtime : float;            (** -1: as it is; -2: now *)
}
val no_change : change

type _ request =
  | Open : string * int -> int request      (** path, flags: a descriptor *)
  | Close : int -> unit request
  | Read : int * int -> string request      (** fd, max: [""] at the end *)
  | Write : int * string -> int request     (** fd, data: bytes written *)
  | Seek : int * int * int -> int request   (** fd, offset, whence (0 1 2) *)
  | List : string -> (string * int) list request
      (** a directory's entries: name, size ([-1]: a directory) *)
  | Remove : string -> unit request
  | Mkdir : string -> unit request
  | Rmdir : string -> unit request
  | Rename : string * string -> unit request
  | Space : (int * int) request
      (** the file system's size and its space free, in KB *)
  | Truncate : int * int -> unit request
      (** fd, size: the file made that long, cut or longer (zeros); the
          position stays *)
  | Ready : int -> int request
      (** what would be answered at once: {!can_read}, {!can_write},
          {!hung_up} (poll) *)
  | Share : int * bool -> int request
      (** another descriptor of the same open file, the caller's: with the
          same position, the two moving it together (for a child to take),
          or ([true]) with one of its own *)
  | Take : int * int -> unit request
      (** fd, 0: a descriptor of the caller's parent becomes the caller's,
          what a fork leaves the child; fd, pid: the caller's becomes its
          child's, what a spawn gives it. Services that keep no such thing answer
          [invalid] to both: the child opens the file again *)
  | Lock : int * int * (float * float) -> (int * int * (float * float)) request
      (** fd, how ([lk_*]), the first and the last byte ([infinity]: to the
          end): a lock put, removed or asked about, at once. The reply's pid
          is 0 if it is done (or nothing is in the way), else it is what is:
          its process (-1: an open file's), how, its bytes. See {!Fslock} *)
  | Identity : int -> (int * int) request
      (** which file an open one is, and its version: a number that is another
          after each write, truncation or emptying. Neither is used again
          while the service runs; one started again counts anew. A service
          that answers [invalid] (or knows no such request): what is read of
          its files is not to be kept *)
  | Lend : int -> int request
      (** a descriptor: another of the same open file, the pager's (the
          process registered as ["pager"]), which may do with the file what
          the caller may *)
  | Lent : int * bool -> (int * bool) request
      (** the pager's only: who lent it a descriptor (0: nobody), whether it
          may write; with [true], while it is open the file is {!mapped} *)
  | Stat : string * bool -> info request
      (** path; [true]: a symbolic link at its end is an error {!link}, as one
          on the way is always *)
  | Fstat : int -> info request
  | Set : (int * string * bool) * change -> unit request
      (** (descriptor, path (used if it is -1), as [Stat]'s) *)
  | Link : string * string -> unit request       (** a file's path, its new name *)
  | Symlink : string * string -> unit request    (** what it says, its path *)
  | Readlink : string -> string request
  | Finish : unit request
      (** from init, before the power goes: all is written to the disk, and
          (ext2) nothing changes from here, for half a minute at most. From a
          program, to the service of a drive that is not the system's: written,
          unmounted and let go, to be taken out; [busy: ...] while files are
          open there *)
  | Access : string * int * int -> unit request
      (** path, what ({!a_read} and the like, 0: only whether it is there), pid:
          whether {!Open}, or a change there, would be [denied] to the caller; for
          the system's programs, to process pid (0: the caller) *)
  | Wait : (int * int) list * bool -> int list request
      (** (fd, want) list, block: {!Ready} of each, in one request (poll's,
          mynos-m3mx.26). With block, answered only once one of them has some
          of its want (ready's bits); the caller gives up by freeing the
          channel. tmpfs's; the others answer [invalid] *)

(** Open flags *)

val o_write : int
val o_creat : int
val o_trunc : int
val o_append : int
val o_excl : int
(** With [o_creat]: the open fails ([exists]) if the file is there. *)

val o_look : int
(** Opened by the library for a moment, not by its program ([stat], [access],
    [truncate] of a path): closing it does not take away the process's locks
    on the file, as closing any other descriptor of it does (POSIX). A service
    built before it takes no notice. *)

val o_mapped : int
(** The caller understands the error {!mapped}: its reads and writes of a file
    that processes share in their memory go to the pager, which has the pages
    (doc/decisions/pager.md, "One file, written and mapped"). *)

val o_keep : int
(** tmpfs, with {!o_mkpipe}: a pipe that stays, and is listed, until it is
    removed (mkfifo), not one that goes with its maker. *)

val o_noread : int
(** Opened to write only: a file one may write and not read. Without it who opens
    to write must be allowed to read too. *)

val new_mode : int -> int
(** With {!o_creat}: the mode of the file made, in the flags' upper bits (FS_O_MODE);
    0644 if they say none. A service that answers {!Access} takes it. *)

val a_exec : int
val a_write : int
val a_read : int
(** {!Access}'s *)

(** {2 Pipes (tmpfs)}

    What is written into one waits there until it is read, by whoever reads:
    a [Read] waits for some, and answers [""] once no process has it open
    for writing; a [Write] waits while it holds [pipe_max] bytes (not its
    maker's: the shell's own commands write all they have), and fails
    ([broken_pipe]) once no process has it open for reading. *)

val o_pipe : int
(** The caller knows pipes: a pipe's descriptor is [pipe_fd] or above, its
    [Read] answers what there is, and [Seek (fd, -n, 1)] gives back the last
    [n] bytes read. For another caller (a program built before pipes) a
    [Read] waits for all it asks, as a file's would have it. *)

val o_mkpipe : int
(** With [o_creat]: make a pipe, not a file. *)

val lk_shared : int
val lk_exclusive : int
val lk_test : int
val lk_process : int
val lk_flock : int
(** [Lock]'s how: shared or exclusive (neither: the lock removed); only
    asked; the process's own, not the open file's; flock's. *)

val can_read : int
val can_write : int
val hung_up : int
(** What [Ready] answers, added up. [hung_up]: nobody at a pipe's other end. *)

val o_both : int
(** A pipe open to read and to write by one descriptor (O_RDWR): its own other end. *)

val pipe_fd : int
val pipe_max : int

val io_max : int
(** The largest Read or Write: 16384. *)

(** Errors: an Error reply's message starts with its name. *)

val ok : int
val not_found : int
val too_many : int
val denied : int
val not_open : int
val invalid : int
val read_only : int
val no_space : int
val is_dir : int
val not_empty : int
val exists : int
val not_dir : int
val broken_pipe : int

val io : int
(** The disk did not answer, or said that it could not. *)

val not_owner : int
(** Only a file's owner changes its mode, its group, its dates; only the system its
    owner (EPERM). *)

val link : int
(** A symbolic link is on the way (doc/decisions/ext2.md): the message goes on
    with how many bytes of the path lead to it, and what it says. *)

val fail_link : int -> string -> 'a

val mapped : int
(** The file is shared in processes' memory: the pager reads and writes it
    (told to who opened it with {!o_mapped} only). *)

val error_name : int -> string
val error_of : string -> int
(** The error of a message ("not_found: ..."): {!invalid} if none fits. *)

val fail : int -> 'a
(** In a service: answer with this error. *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

(** {1 Clients} *)

type client
val connect : string -> client
(** The file service registered under this name: "memrofs", "tmpfs",
    "fatfs". *)

(** A name that no program may see: empty, [.], [..], with a [/] or a NUL. A
    [List]'s answer never has one, whatever the disk or the other machine says. *)
val misleading : string -> bool

val call : client -> 'a request -> 'a
(** @raise Ipc.Remote_error with the error's message. *)

(** {1 Services} *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : string -> handler -> 'b
(** Register under this name and answer requests, one at a time. *)

val serve_sessions : spawn:((unit -> unit) -> unit) -> string -> handler -> 'b
(** The same, each connection served by a thread of its own: for a service
    whose answer to one may wait while the others go on (secretsd, a
    person's yes). [spawn]: {!Ipc.Make}'s. *)

(** For a service that answers some later (tmpfs: a pipe's read), as
    {!Ipc.Make}'s. *)

val decode : string -> (Protocol.packed, string) result
val reply : 'a request -> 'a -> string
val error_reply : string -> string
val answer : Ipc.caller -> handler -> string -> string
val answer_request : Ipc.caller -> handler -> 'a request -> string
