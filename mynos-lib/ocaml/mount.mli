(** mount/1, the protocol of the mount tables (services/mount/mountd, in
    C; mynos-lib/include/mynos_mount.h; mynos-ewyy.1,
    doc/decisions/filesystem.md). Where a path lives: a file service (one
    that speaks fs/1) and the path inside it, in the caller's namespace's
    table. A process has its parent's namespace; 0 is the system's, read
    from /etc/fstab. libmynos keeps its process's table and reads it again
    when one changes; the commands mount, umount, bind, ns and df speak it
    here. *)

type entry = {
  path : string;        (** where: "/home/user" *)
  service : string;     (** its file service: "fatfs" *)
  root : string;        (** the folder of it mounted there: "" its root *)
  ro : bool;            (** read-only *)
}

type _ request =
  | Mount : string * string * bool -> unit request
      (** path, service, read-only: the service's root at path (one there
          before replaced) *)
  | Umount : string -> unit request
  | Bind : string * string * bool -> unit request
      (** from, to, read-only: to is what from is *)
  | List : entry list request              (** the caller's table *)
  | Resolve : string -> (string * string * bool) request
      (** a path's service, the path inside it, read-only *)
  | Unshare : int request
      (** a namespace of the caller's own, a copy of the one it had (its
          children's too from now on): its number *)
  | Confine : string * (string * string) list -> int request
      (** profile, variables: the caller in a confined namespace made from
          /etc/profiles/PROFILE (mynos-ewyy.4): the file services let it
          reach its table only, a mount or a bind there is asked of a
          person (approvalsd); its number *)
  | View : int * string -> (bool * (string * bool * bool) list) request
      (** pid, service: whether pid's namespace is confined, and the
          folders of the service it sees (root, read-only, hidden): the
          file services' check, {!Fsguard} *)
  | Profile : string * (string * string) list -> entry list request
      (** the table {!Confine} would give *)
  | Session : string -> int request
      (** The caller, a user's program, in its user's session: the system's
          table with that home at [/home/user], shared by all of that user's
          (doc/decisions/users.md). *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val clean : string -> string
(** A path made plain, without its leading "/": no doubled "/", no "." or
    ".." ([a/../etc/secrets] is [etc/secrets]). *)

val call : 'a request -> 'a
(** To mountd ("mount").
    @raise Ipc.Remote_error ("not_found", "invalid", "denied") *)

(** (The caller's namespace, a number: [ns] asks the kernel,
    [caml_mynos_namespace]; not here, so that a package using this
    module needs no primitive of the tree's.) *)
