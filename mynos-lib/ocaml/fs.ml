(* fs/1, the protocol of the file services: see fs.mli. *)

type info = {
  mode : int; uid : int; gid : int;
  size : float; links : int; ino : int;
  atime : float; mtime : float; ctime : float;
}

type change = { to_mode : int; to_uid : int; to_gid : int; to_atime : float; to_mtime : float }
let no_change = { to_mode = -1; to_uid = -1; to_gid = -1; to_atime = -1.; to_mtime = -1. }

type _ request =
  | Open : string * int -> int request
  | Close : int -> unit request
  | Read : int * int -> string request
  | Write : int * string -> int request
  | Seek : int * int * int -> int request
  | List : string -> (string * int) list request
  | Remove : string -> unit request
  | Mkdir : string -> unit request
  | Rmdir : string -> unit request
  | Rename : string * string -> unit request
  | Space : (int * int) request
  | Truncate : int * int -> unit request
  | Ready : int -> int request
  | Share : int * bool -> int request
  | Take : int * int -> unit request
  | Lock : int * int * (float * float) -> (int * int * (float * float)) request
  | Identity : int -> (int * int) request
  | Lend : int -> int request
  | Lent : int * bool -> (int * bool) request
  | Stat : string * bool -> info request
  | Fstat : int -> info request
  | Set : (int * string * bool) * change -> unit request
  | Link : string * string -> unit request
  | Symlink : string * string -> unit request
  | Readlink : string -> string request
  | Finish : unit request
  | Access : string * int * int -> unit request
  | Wait : (int * int) list * bool -> int list request

let o_write = 1 and o_creat = 2 and o_trunc = 4 and o_append = 8
and o_excl = 16 and o_pipe = 32 and o_mkpipe = 64 and o_look = 128
and o_mapped = 256 and o_keep = 512 and o_noread = 1024 and o_both = 2048
let new_mode flags = if flags lsr 16 <> 0 then flags lsr 16 land 0o7777 else 0o644
let a_exec = 1 and a_write = 2 and a_read = 4
let lk_shared = 1 and lk_exclusive = 2 and lk_test = 4 and lk_process = 8 and lk_flock = 16
let can_read = 1 and can_write = 2 and hung_up = 4
let pipe_fd = 100000 and pipe_max = 65536
let io_max = 16384

let ok = 0 and not_found = 1 and too_many = 2 and denied = 3 and not_open = 4
and invalid = 5 and read_only = 6 and no_space = 7 and is_dir = 8
and not_empty = 9 and exists = 10 and not_dir = 11 and broken_pipe = 12 and mapped = 13
and link = 14 and io = 15 and not_owner = 16

let error_names = [| "ok"; "not_found"; "too_many"; "denied"; "not_open"; "invalid";
                     "read_only"; "no_space"; "is_dir"; "not_empty"; "exists"; "not_dir";
                     "broken_pipe"; "mapped"; "link"; "io"; "not_owner" |]

let error_name code =
  if code >= 0 && code < Array.length error_names then error_names.(code) else "invalid"

let fail code = failwith (error_name code)
let fail_link walked text = failwith (Printf.sprintf "link: %d %s" walked text)

let error_of message =
  let word = match String.index_opt message ':' with
    | Some i -> String.sub message 0 i | None -> message in
  let rec find i =
    if i >= Array.length error_names then invalid
    else if error_names.(i) = word then i else find (i + 1) in
  find 0

let path = Wire.(field "path" string)
let fd = Wire.(field "fd" int)
let open_args = Wire.(pair path (field "flags" int))
let read_args = Wire.(pair fd (field "max" int))
let write_args = Wire.(pair fd (field "data" string))
let seek_args = Wire.(triple fd (field "offset" int) (field "whence" int))
let truncate_args = Wire.(pair fd (field "size" int))
let share_args = Wire.(pair fd (field "own" bool))
let take_args = Wire.(pair fd (field "pid" int))
let identity = Wire.(pair (field "file" int) (field "version" int))
let lent_args = Wire.(pair fd (field "hold" bool))
let lent = Wire.(pair (field "pid" int) (field "writable" bool))
let info =
  Wire.(conv (fun i -> ((i.mode, i.uid, i.gid), (i.size, i.links, i.ino), (i.atime, i.mtime, i.ctime)))
          (fun ((mode, uid, gid), (size, links, ino), (atime, mtime, ctime)) ->
             { mode; uid; gid; size; links; ino; atime; mtime; ctime })
          (triple (triple (field "mode" int) (field "uid" int) (field "gid" int))
             (triple (field "size" float) (field "links" int) (field "inode" int))
             (triple (field "atime" float) (field "mtime" float) (field "ctime" float))))
let stat_args = Wire.(pair path (field "follow" bool))
let set_args =
  Wire.(pair (triple fd path (field "follow" bool))
          (conv (fun c -> ((c.to_mode, c.to_uid, c.to_gid), (c.to_atime, c.to_mtime)))
             (fun ((to_mode, to_uid, to_gid), (to_atime, to_mtime)) -> { to_mode; to_uid; to_gid; to_atime; to_mtime })
             (pair (triple (field "mode" int) (field "uid" int) (field "gid" int))
                (pair (field "atime" float) (field "mtime" float)))))
let symlink_args = Wire.(pair (field "text" string) path)
let lock_bytes = Wire.(field "bytes" (pair (field "first" float) (field "last" float)))
let lock_args = Wire.(triple fd (field "how" int) lock_bytes)
let lock_reply = Wire.(triple (field "pid" int) (field "how" int) lock_bytes)
let rename_args = Wire.(pair (field "from" string) (field "to" string))
let access_args = Wire.(triple path (field "what" int) (field "pid" int))

(* a name that a folder of a damaged disk, or of a machine not to be trusted,
   may have, and no program may see (mynos-jdu2): empty, or cut by C at its NUL,
   it is the folder itself, and cp -r never ends; "..", or with a /, it leads
   elsewhere. Left out of a list by who answers it and by who reads it *)
let misleading name = name = "" || name = "." || name = ".." || String.exists (fun c -> c = '/' || c = '\000') name
let without_misleading l =
  let right (name, _) = not (misleading name) in
  if List.for_all right l then l else List.filter right l
let entries = Wire.(conv without_misleading without_misleading (list (pair (field "name" string) (field "size" int))))
let wait_args = Wire.(pair (field "fds" (list (pair fd (field "want" int)))) (field "block" bool))

module Protocol = struct
  let id = "fs/1"
  let summary =
    "Files: open, read, write, list and change the files of a file service \
     (memrofs: /, read-only; tmpfs: /tmp; fatfs: the disk, /mnt/disk0 and its \
     folders /etc, /home, /var, /usr/local). Paths are inside the \
     service: \"docs/a.txt\", no leading slash. Errors start with a name: \
     not_found, denied, read_only, is_dir, exists, not_empty..."
  let requests = Ipc.[
      request 0 "open"
        "Open a file: its descriptor. flags: 1 write, 2 create, 4 truncate, 8 \
         append (0: read), 128 only for a moment: its close leaves the process's locks, \
         256 the caller understands mapped (17, 18); \
         tmpfs: 32 the caller knows pipes, 64 with 2, make one." open_args Wire.int;
      request ~safe:true 1 "close" "Close a descriptor." fd Wire.unit;
      request ~safe:true 2 "read" "Up to max bytes (16384 at most) from the position: \
                                  \"\" at the end." read_args Wire.string;
      request 3 "write" "Write data (16384 bytes at most) at the position: how many."
        write_args Wire.int;
      request ~safe:true 4 "seek" "Move the position: whence 0 from the start, 1 from \
                                  here, 2 from the end. The new position." seek_args Wire.int;
      request ~safe:true 5 "list" "A directory's entries: names and sizes (-1: a \
                                  directory)." path entries;
      request 6 "remove" "Remove a file." path Wire.unit;
      request 7 "mkdir" "Make a directory." path Wire.unit;
      request 8 "rmdir" "Remove an empty directory." path Wire.unit;
      request 9 "rename" "Rename a file (one of the new name is replaced)." rename_args
        Wire.unit;
      request ~safe:true 10 "space"
        "The file system's size and the space free in it, in KB (a read-only one: none free)."
        Wire.unit Wire.(pair (field "size_kb" int) (field "free_kb" int));
      request 11 "truncate" "Make an open file this long: cut, or longer with zeros."
        truncate_args Wire.unit;
      request ~safe:true 12 "ready"
        "What would be answered at once: 1 a read, 2 a write; 4: nobody at a \
         pipe's other end." fd Wire.int;
      request 13 "share" "Another descriptor of the same open file: its position the \
                          same (for a child to take), or its own." share_args Wire.int;
      request 14 "take" "A descriptor of the caller's parent becomes the caller's (pid 0), or \
                         the caller's its child's." take_args Wire.unit;
      request 15 "lock" "Put a lock on an open file's bytes (how: 1 shared, 2 exclusive, \
                         0 remove it; with 4 only ask; 8 the process's, not the open \
                         file's; 16 flock's). At once: pid 0, done; else what is in the \
                         way (tmpfs, fatfs)." lock_args lock_reply;
      request ~safe:true 16 "identity"
        "Which file an open one is, and its version, another after each write: \
         neither number is used again while the service runs. For who keeps a \
         file's contents (pagerd)." fd identity;
      request 17 "lend"
        "Another descriptor of the open file, the pager's (pagerd): for it to map the \
         file, or read and write it, as the caller may." fd Wire.int;
      request 18 "lent"
        "The pager's: who lent it this descriptor (0: nobody, it opened it), and whether \
         it may write. With hold, while it is open the file is mapped by who shares it: \
         who opened it with flag 256 gets the error mapped from a read, a write or a \
         truncation, and asks the pager for it." lent_args lent;
      request ~safe:true 19 "stat"
        "What a file or folder is: its mode (the kind too, as Unix's st_mode), owner, \
         size, names, inode, and its dates in seconds since 1970. follow: if it is a \
         symbolic link, the error link, as any on the way of a path: link: N TEXT, the \
         first N bytes of the path are a link that says TEXT." stat_args info;
      request ~safe:true 20 "fstat" "The same of an open file." fd info;
      request 21 "set"
        "Change the mode, the owner, the dates of an open file, or, with fd -1, of a \
         path. -1: as it is; a date -2: now." set_args Wire.unit;
      request 22 "link" "Give a file another name, in the same service." rename_args Wire.unit;
      request 23 "symlink" "Make a symbolic link that says text." symlink_args Wire.unit;
      request ~safe:true 24 "readlink" "What a symbolic link says." path Wire.string;
      request 25 "finish"
        "From init, before the power goes: all is written to the disk, and (ext2) \
         nothing changes from here, for half a minute at most: a change gets the \
         error read_only. From a program of this machine's, to the service of a drive \
         that is not the system's: all is written, the drive unmounted and let go, to \
         be taken out; busy, with their names, while programs have files open there; \
         denied for the system's disk and the services without a drive." Wire.unit Wire.unit;
      request ~safe:true 26 "access"
        "Whether the caller may (what: 1 run it, or pass through a folder, 2 write, 4 read, added \
         up; 0: whether it is there) as open would say: denied if not. For the system's \
         programs, whether process pid may (0: the caller)." access_args Wire.unit;
      request ~safe:true 27 "wait"
        "Ready for each of the caller's descriptors, as ready answers it, in one \
         request (poll). block: answered only once one of them has some of its want \
         (ready's bits), however long that takes; the caller gives up by freeing \
         the channel (tmpfs's pipes; mynos-m3mx.26)." wait_args Wire.(list int) ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Open (p, f) -> case 0; Wire.write w open_args (p, f)
    | Close d -> case 1; Wire.write w fd d
    | Read (d, n) -> case 2; Wire.write w read_args (d, n)
    | Write (d, s) -> case 3; Wire.write w write_args (d, s)
    | Seek (d, o, wh) -> case 4; Wire.write w seek_args (d, o, wh)
    | List p -> case 5; Wire.write w path p
    | Remove p -> case 6; Wire.write w path p
    | Mkdir p -> case 7; Wire.write w path p
    | Rmdir p -> case 8; Wire.write w path p
    | Rename (a, b) -> case 9; Wire.write w rename_args (a, b)
    | Space -> case 10
    | Truncate (d, n) -> case 11; Wire.write w truncate_args (d, n)
    | Ready d -> case 12; Wire.write w fd d
    | Share (d, o) -> case 13; Wire.write w share_args (d, o)
    | Take (d, p) -> case 14; Wire.write w take_args (d, p)
    | Lock (d, h, b) -> case 15; Wire.write w lock_args (d, h, b)
    | Identity d -> case 16; Wire.write w fd d
    | Lend d -> case 17; Wire.write w fd d
    | Lent (d, h) -> case 18; Wire.write w lent_args (d, h)
    | Stat (p, f) -> case 19; Wire.write w stat_args (p, f)
    | Fstat d -> case 20; Wire.write w fd d
    | Set (f, c) -> case 21; Wire.write w set_args (f, c)
    | Link (a, b) -> case 22; Wire.write w rename_args (a, b)
    | Symlink (t, p) -> case 23; Wire.write w symlink_args (t, p)
    | Readlink p -> case 24; Wire.write w path p
    | Finish -> case 25
    | Access (p, w', d) -> case 26; Wire.write w access_args (p, w', d)
    | Wait (l, b) -> case 27; Wire.write w wait_args (l, b)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let p, f = Wire.read r open_args in Request (Open (p, f))
    | 1 -> Request (Close (Wire.read r fd))
    | 2 -> let d, n = Wire.read r read_args in Request (Read (d, n))
    | 3 -> let d, s = Wire.read r write_args in Request (Write (d, s))
    | 4 -> let d, o, wh = Wire.read r seek_args in Request (Seek (d, o, wh))
    | 5 -> Request (List (Wire.read r path))
    | 6 -> Request (Remove (Wire.read r path))
    | 7 -> Request (Mkdir (Wire.read r path))
    | 8 -> Request (Rmdir (Wire.read r path))
    | 9 -> let a, b = Wire.read r rename_args in Request (Rename (a, b))
    | 10 -> Request Space
    | 11 -> let d, n = Wire.read r truncate_args in Request (Truncate (d, n))
    | 12 -> Request (Ready (Wire.read r fd))
    | 13 -> let d, o = Wire.read r share_args in Request (Share (d, o))
    | 14 -> let d, p = Wire.read r take_args in Request (Take (d, p))
    | 15 -> let d, h, b = Wire.read r lock_args in Request (Lock (d, h, b))
    | 16 -> Request (Identity (Wire.read r fd))
    | 17 -> Request (Lend (Wire.read r fd))
    | 18 -> let d, h = Wire.read r lent_args in Request (Lent (d, h))
    | 19 -> let p, f = Wire.read r stat_args in Request (Stat (p, f))
    | 20 -> Request (Fstat (Wire.read r fd))
    | 21 -> let f, c = Wire.read r set_args in Request (Set (f, c))
    | 22 -> let a, b = Wire.read r rename_args in Request (Link (a, b))
    | 23 -> let t, p = Wire.read r symlink_args in Request (Symlink (t, p))
    | 24 -> Request (Readlink (Wire.read r path))
    | 25 -> Request Finish
    | 26 -> let p, w, d = Wire.read r access_args in Request (Access (p, w, d))
    | 27 -> let l, b = Wire.read r wait_args in Request (Wait (l, b))
    | n -> raise (Wire.Error (Printf.sprintf "fs: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Open _ -> Wire.int
    | Close _ -> Wire.unit
    | Read _ -> Wire.string
    | Write _ -> Wire.int
    | Seek _ -> Wire.int
    | List _ -> entries
    | Remove _ -> Wire.unit
    | Mkdir _ -> Wire.unit
    | Rmdir _ -> Wire.unit
    | Rename _ -> Wire.unit
    | Space -> Wire.(pair (field "size_kb" int) (field "free_kb" int))
    | Truncate _ -> Wire.unit
    | Ready _ -> Wire.int
    | Share _ -> Wire.int
    | Take _ -> Wire.unit
    | Lock _ -> lock_reply
    | Identity _ -> identity
    | Lend _ -> Wire.int
    | Lent _ -> lent
    | Stat _ -> info
    | Fstat _ -> info
    | Set _ -> Wire.unit
    | Link _ -> Wire.unit
    | Symlink _ -> Wire.unit
    | Readlink _ -> Wire.string
    | Finish -> Wire.unit
    | Access _ -> Wire.unit
    | Wait _ -> Wire.(list int)
end

module I = Ipc.Make (Protocol)

type client = I.client
let connect service = I.connect service
let call = I.call

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve name h = I.serve name h
let serve_sessions ~spawn name h = I.serve_sessions ~spawn name h
let decode = I.decode
let reply = I.reply
let error_reply = I.error_reply
let answer caller h msg = I.answer ~caller h msg
let answer_request caller h r = I.answer_request ~caller h r
