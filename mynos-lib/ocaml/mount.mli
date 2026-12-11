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

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

val call : 'a request -> 'a
(** To mountd ("mount").
    @raise Ipc.Remote_error ("not_found", "invalid", "denied") *)

(** (The caller's namespace, a number: [ns] asks the kernel,
    [caml_mynos_namespace]; not here, so that a package using this
    module needs no primitive of the tree's.) *)
