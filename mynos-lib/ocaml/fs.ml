(* fs/1, the protocol of the file services: see fs.mli. *)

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

let o_write = 1 and o_creat = 2 and o_trunc = 4 and o_append = 8
and o_excl = 16 and o_pipe = 32 and o_mkpipe = 64 and o_look = 128
and o_mapped = 256
let lk_shared = 1 and lk_exclusive = 2 and lk_test = 4 and lk_process = 8 and lk_flock = 16
let can_read = 1 and can_write = 2 and hung_up = 4
let pipe_fd = 100000 and pipe_max = 65536
let io_max = 16384

let ok = 0 and not_found = 1 and too_many = 2 and denied = 3 and not_open = 4
and invalid = 5 and read_only = 6 and no_space = 7 and is_dir = 8
and not_empty = 9 and exists = 10 and not_dir = 11 and broken_pipe = 12 and mapped = 13

let error_names = [| "ok"; "not_found"; "too_many"; "denied"; "not_open"; "invalid";
                     "read_only"; "no_space"; "is_dir"; "not_empty"; "exists"; "not_dir";
                     "broken_pipe"; "mapped" |]

let error_name code =
  if code >= 0 && code < Array.length error_names then error_names.(code) else "invalid"

let fail code = failwith (error_name code)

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
let lock_bytes = Wire.(field "bytes" (pair (field "first" float) (field "last" float)))
let lock_args = Wire.(triple fd (field "how" int) lock_bytes)
let lock_reply = Wire.(triple (field "pid" int) (field "how" int) lock_bytes)
let rename_args = Wire.(pair (field "from" string) (field "to" string))
let entries = Wire.(list (pair (field "name" string) (field "size" int)))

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
         truncation, and asks the pager for it." lent_args lent ]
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
end

module I = Ipc.Make (Protocol)

type client = I.client
let connect service = I.connect service
let call = I.call

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve name h = I.serve name h
let decode = I.decode
let reply = I.reply
let error_reply = I.error_reply
let answer caller h msg = I.answer ~caller h msg
