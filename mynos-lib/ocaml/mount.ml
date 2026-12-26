(* mount/1, the protocol of the mount tables: see mount.mli. *)

type entry = { path : string; service : string; root : string; ro : bool }

type _ request =
  | Mount : string * string * bool -> unit request
  | Umount : string -> unit request
  | Bind : string * string * bool -> unit request
  | List : entry list request
  | Resolve : string -> (string * string * bool) request
  | Unshare : int request
  | Confine : string * (string * string) list -> int request
  | View : int * string -> (bool * (string * bool * bool) list) request
  | Profile : string * (string * string) list -> entry list request
  | Session : string -> int request

let clean name =
  let parts = String.split_on_char '/' name in
  let rec go acc = function
    | [] -> List.rev acc
    | ("" | ".") :: rest -> go acc rest
    | ".." :: rest -> go (match acc with _ :: a -> a | [] -> []) rest
    | p :: rest -> go (p :: acc) rest in
  String.concat "/" (go [] parts)

let path = Wire.(field "path" string)
let mount_args = Wire.(triple path (field "service" string) (field "ro" bool))
let bind_args = Wire.(triple (field "from" string) (field "to" string) (field "ro" bool))
let entry =
  Wire.(conv (fun e -> ((e.path, e.service), (e.root, e.ro)))
          (fun ((path, service), (root, ro)) -> { path; service; root; ro })
          (pair (pair path (field "service" string)) (pair (field "root" string) (field "ro" bool))))
let entries = Wire.list entry
let resolved = Wire.(triple (field "service" string) (field "name" string) (field "ro" bool))
let profile_args =
  Wire.(pair (field "profile" string) (list (pair (field "name" string) (field "value" string))))
let view_args = Wire.(pair (field "pid" int) (field "service" string))
let view_reply =
  Wire.(pair (field "confined" bool) (list (triple (field "root" string) (field "ro" bool) (field "hidden" bool))))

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
         from now on): its number." Wire.unit Wire.int;
      request 6 "confine"
        "The caller in a confined namespace made from a profile (/etc/profiles): what the \
         file services let it reach; a mount or a bind there is asked of a person. Its \
         number." profile_args Wire.int;
      request ~safe:true 7 "view"
        "What a process's namespace sees of a service (the folders of it there): for the \
         file services' checks." view_args view_reply;
      request ~safe:true 8 "profile" "The table a confined namespace would have."
        profile_args entries;
      request 9 "session"
        "The caller, a user's program, in that user's session: the system's table with this \
         home at /home/user, shared by all of that user's." (Wire.field "home" Wire.string) Wire.int ]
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
    | Confine (p, v) -> Wire.write w Wire.int 6; Wire.write w profile_args (p, v)
    | View (pid, s) -> Wire.write w Wire.int 7; Wire.write w view_args (pid, s)
    | Profile (p, v) -> Wire.write w Wire.int 8; Wire.write w profile_args (p, v)
    | Session h -> Wire.write w Wire.int 9; Wire.write w (Wire.field "home" Wire.string) h

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let p, s, ro = Wire.read r mount_args in Request (Mount (p, s, ro))
    | 1 -> Request (Umount (Wire.read r path))
    | 2 -> let f, t, ro = Wire.read r bind_args in Request (Bind (f, t, ro))
    | 3 -> Wire.read r Wire.unit; Request List
    | 4 -> Request (Resolve (Wire.read r path))
    | 5 -> Wire.read r Wire.unit; Request Unshare
    | 6 -> let p, v = Wire.read r profile_args in Request (Confine (p, v))
    | 7 -> let pid, s = Wire.read r view_args in Request (View (pid, s))
    | 8 -> let p, v = Wire.read r profile_args in Request (Profile (p, v))
    | 9 -> Request (Session (Wire.read r path))
    | n -> raise (Wire.Error (Printf.sprintf "mount: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Mount _ -> Wire.unit
    | Umount _ -> Wire.unit
    | Bind _ -> Wire.unit
    | List -> entries
    | Resolve _ -> resolved
    | Unshare -> Wire.int
    | Confine _ -> Wire.int
    | View _ -> view_reply
    | Profile _ -> entries
    | Session _ -> Wire.int
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "mount") r
