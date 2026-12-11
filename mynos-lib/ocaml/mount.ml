(* mount/1, the protocol of the mount tables: see mount.mli. *)

type entry = { path : string; service : string; root : string; ro : bool }

type _ request =
  | Mount : string * string * bool -> unit request
  | Umount : string -> unit request
  | Bind : string * string * bool -> unit request
  | List : entry list request
  | Resolve : string -> (string * string * bool) request
  | Unshare : int request

let path = Wire.(field "path" string)
let mount_args = Wire.(triple path (field "service" string) (field "ro" bool))
let bind_args = Wire.(triple (field "from" string) (field "to" string) (field "ro" bool))
let entry =
  Wire.(conv (fun e -> ((e.path, e.service), (e.root, e.ro)))
          (fun ((path, service), (root, ro)) -> { path; service; root; ro })
          (pair (pair path (field "service" string)) (pair (field "root" string) (field "ro" bool))))
let entries = Wire.list entry
let resolved = Wire.(triple (field "service" string) (field "name" string) (field "ro" bool))

module Protocol = struct
  let id = "mount/1"
  let summary =
    "The mount tables (mountd): where a path lives, a file service and the path inside \
     it, in each namespace. A process has its parent's namespace; 0 is the system's, \
     from /etc/fstab."
  let requests = Ipc.[
      request 0 "mount"
        "Mount a file service (one that speaks fs/1) at a path, read-only if ro, in the \
         caller's namespace (one there before is replaced)." mount_args Wire.unit;
      request 1 "umount" "Unmount what is at a path." path Wire.unit;
      request 2 "bind" "Make to what from is (a service's folder: the disk's etc at /etc)."
        bind_args Wire.unit;
      request ~safe:true 3 "list"
        "The caller's table: each path, its service, the folder of it, read-only."
        Wire.unit entries;
      request ~safe:true 4 "resolve" "Where a path lives: its service and the path inside it."
        path resolved;
      request 5 "unshare"
        "A namespace of the caller's own, a copy of the one it had (its children's too \
         from now on): its number." Wire.unit Wire.int ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Mount (p, s, ro) -> Wire.write w Wire.int 0; Wire.write w mount_args (p, s, ro)
    | Umount p -> Wire.write w Wire.int 1; Wire.write w path p
    | Bind (f, t, ro) -> Wire.write w Wire.int 2; Wire.write w bind_args (f, t, ro)
    | List -> Wire.write w Wire.int 3; Wire.write w Wire.unit ()
    | Resolve p -> Wire.write w Wire.int 4; Wire.write w path p
    | Unshare -> Wire.write w Wire.int 5; Wire.write w Wire.unit ()

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let p, s, ro = Wire.read r mount_args in Request (Mount (p, s, ro))
    | 1 -> Request (Umount (Wire.read r path))
    | 2 -> let f, t, ro = Wire.read r bind_args in Request (Bind (f, t, ro))
    | 3 -> Wire.read r Wire.unit; Request List
    | 4 -> Request (Resolve (Wire.read r path))
    | 5 -> Wire.read r Wire.unit; Request Unshare
    | n -> raise (Wire.Error (Printf.sprintf "mount: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Mount _ -> Wire.unit
    | Umount _ -> Wire.unit
    | Bind _ -> Wire.unit
    | List -> entries
    | Resolve _ -> resolved
    | Unshare -> Wire.int
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "mount") r

(* the system call (native 47, mynos_namespace): MYNOS_NS_OF, 0 (ours) *)
external namespace_raw : int -> int -> int -> int = "caml_mynos_namespace"

let namespace () = namespace_raw 0 0 0
