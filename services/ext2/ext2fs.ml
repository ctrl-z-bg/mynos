(* ext2fs DEVICE: the ext2 file system of a block service (ata0, vblk0,
   usb0...), read only for now (mynos-8byl.1), as the service ext2-DEVICE at
   /mnt/DEVICE. It speaks fs/1 (module Fs), as fatfs does, and reads the
   disk through the same cache (module Sectors).

   Written from the format's documentation (Dave Poirier's "The Second
   Extended File System", the layout the tools of e2fsprogs make), not from
   an implementation.

   The disk is an array of blocks (1, 2 or 4 KB), in groups. The superblock,
   1024 bytes from the start, says how many; after it comes the table of the
   groups: where each has its bitmaps and its inodes. An inode is a file but
   for its name: its kind, its size, the numbers of its blocks: 12, then a
   block of numbers, a block of blocks of numbers, and one level more. A
   number 0 is a hole: zeros. A directory is a file of (inode, name).

   What we do not know: a bit of "incompat" set means that the disk cannot
   be read by who does not know it, and it is refused; one of "ro_compat",
   that it can be read and not written (read only as we are, it is said).

   Symbolic links are listed, and are not followed (mynos-8byl.3): opening
   one fails, invalid. *)

let device = if Array.length Sys.argv > 1 then Sys.argv.(1) else (prerr_endline "usage: ext2fs DEVICE"; exit 2)
let service_name = "ext2-" ^ device
let say fmt = Printf.ksprintf (fun s -> Mynos.log ("ext2fs: " ^ s ^ "\n")) fmt
let give_up fmt = Printf.ksprintf (fun s -> Mynos.log (Printf.sprintf "ext2fs: %s: %s\n" device s); exit 0) fmt

(* ---- little-endian fields ---- *)

let u8 b i = Char.code (Bytes.get b i)
let u16 b i = u8 b i lor (u8 b (i + 1) lsl 8)

(* OCaml's integers have 31 bits on i386: a number that does not fit there
   (a file of 1 GB and more, a block past the first 2^30) is no number to go
   on with *)
exception Too_large
let u32 b i =
  let high = u16 b (i + 2) in
  if Sys.int_size < 32 && high >= 0x4000 then raise Too_large;
  u16 b i lor (high lsl 16)

(* ---- the volume ---- *)

let dev = match Block.connect ~service:device () with
  | d -> d
  | exception _ -> give_up "no such block service"

(* ext2's superblock, 1024 bytes from sector base *)
let superblock_at base =
  match Bytes.of_string (Block.read dev (base + 2) 2) with
  | b when u16 b 56 = 0xEF53 -> Some b
  | _ | exception _ -> None

(* the whole disk, or its first Linux partition (an MBR's, type 0x83) *)
let base, sb =
  match superblock_at 0 with
  | Some b -> 0, b
  | None ->
    let s0 = try Bytes.of_string (Block.read dev 0 1) with _ -> Bytes.make 512 '\000' in
    let rec first i =
      if i = 4 then give_up "no ext2 file system"
      else
        let e = 446 + 16 * i in
        if u16 s0 510 = 0xAA55 && u8 s0 (e + 4) = 0x83 then
          let at = try u32 s0 (e + 8) with Too_large -> -3 in
          match superblock_at at with Some b -> at, b | None -> first (i + 1)
        else first (i + 1) in
    first 0

let field i = try u32 sb i with Too_large -> give_up "too large for this machine"

let inodes_count = field 0
let blocks_count = field 4
let free_blocks = field 12
let first_data_block = field 20
let log_block = field 24
let blocks_per_group = field 32
let inodes_per_group = field 40
let clean = u16 sb 58 land 1 <> 0 && u16 sb 58 land 2 = 0
let revision = field 76
let inode_size = if revision = 0 then 128 else u16 sb 88
let features i = if revision = 0 then 0 else u16 sb i lor ((u16 sb (i + 2) land 0x3FFF) lsl 16)
let incompat = features 96
let ro_compat = features 100

let block_size = 1024 lsl log_block
let sectors_per_block = block_size / Block.sector

(* incompat: 0x2, the kind of a file beside its name in the directory;
   ro_compat: 0x1, copies of the superblock in some groups only; 0x2, files
   of 2 GB and more *)
let () =
  let names l bits = String.concat ", " (List.filter_map (fun (b, n) -> if bits land b <> 0 then Some n else None) l) in
  let unknown = incompat land lnot 0x2 in
  if unknown <> 0 then
    give_up "it has what this program does not know (%s: 0x%x), not mounted"
      (names [ 0x1, "compression"; 0x4, "a journal to replay"; 0x8, "a journal's disk"; 0x10, "meta_bg"; 0x40, "extents";
               0x80, "64bit"; 0x200, "flex_bg"; 0x1000, "large xattrs"; 0x8000, "inline data"; 0x10000, "encryption" ] unknown)
      unknown;
  if log_block > 2 || blocks_per_group = 0 || inodes_per_group = 0 || inode_size < 128 || inode_size > block_size
     || inode_size land (inode_size - 1) <> 0 || blocks_per_group > 8 * block_size || inodes_per_group > 8 * block_size
     || blocks_count <= first_data_block || first_data_block <> (if log_block = 0 then 1 else 0)
     || inodes_count > inodes_per_group * ((blocks_count - first_data_block + blocks_per_group - 1) / blocks_per_group) then
    give_up "a superblock that makes no sense";
  if blocks_count > Block.sectors dev / sectors_per_block then
    give_up "a file system larger than its disk";
  if ro_compat land lnot 0x3 <> 0 then say "%s: features not known (0x%x), of those that only a writer needs" device ro_compat;
  if not clean then say "%s: it was not left clean: e2fsck should look at it" device

let sectors = Sectors.make dev ~base

(* the disk says something impossible: that request fails, the others go on *)
exception Broken of string
let broken fmt = Printf.ksprintf (fun s -> raise (Broken s)) fmt

let read_blocks b n =
  if b < first_data_block || n < 1 || b > blocks_count - n then broken "block %d (%d of them), out of the disk" b n;
  Sectors.read sectors (b * sectors_per_block) (n * sectors_per_block)

let groups = (blocks_count - first_data_block + blocks_per_group - 1) / blocks_per_group

(* where each group has its inodes *)
let inode_tables =
  let n = (32 * groups + block_size - 1) / block_size in
  match read_blocks (first_data_block + 1) n with
  | t -> Array.init groups (fun g -> try u32 t (32 * g + 8) with Too_large -> give_up "too large for this machine")
  | exception Broken s -> give_up "the groups' table: %s" s

(* ---- the inodes ---- *)

type kind = File | Dir | Link | Other

type inode = {
  ino : int;
  kind : kind;
  size : int;                              (* max_int: more than this machine counts *)
  blocks : Bytes.t;                        (* the 15 numbers *)
  mutable locks : Fslock.t;
}

(* those read, a few hundred (one that is open is its descriptor's too) *)
let inodes : (int, inode) Hashtbl.t = Hashtbl.create 64

let read_inode ino =
  if ino < 1 || ino > inodes_count then broken "inode %d of %d" ino inodes_count;
  let g = (ino - 1) / inodes_per_group and i = (ino - 1) mod inodes_per_group in
  if g >= groups then broken "inode %d, of no group" ino;
  let at = i * inode_size in
  let b = read_blocks (inode_tables.(g) + at / block_size) 1 and at = at mod block_size in
  let kind = match u16 b at lsr 12 with 8 -> File | 4 -> Dir | 10 -> Link | _ -> Other in
  let size =
    if kind = File && (u16 b (at + 108) <> 0 || u16 b (at + 110) <> 0) then
      (* (4 GB and more: a file's upper half of the size) *)
      (try if Sys.int_size < 40 then max_int else u32 b (at + 4) lor (u32 b (at + 108) lsl 32) with Too_large -> max_int)
    else try u32 b (at + 4) with Too_large -> max_int in
  { ino; kind; size; blocks = Bytes.sub b (at + 40) 60; locks = [] }

let forget_inodes = ref (fun () -> Hashtbl.reset inodes)
let inode ino =
  match Hashtbl.find_opt inodes ino with
  | Some i -> i
  | None ->
    let i = read_inode ino in
    if Hashtbl.length inodes > 512 then !forget_inodes ();
    Hashtbl.replace inodes ino i;
    i

(* ---- a file's blocks ---- *)

let numbers = block_size / 4               (* in a block of numbers *)

(* the blocks of numbers read last: a file read in order asks the same one
   again and again *)
let recent : (int * Bytes.t) list ref = ref []
let number_in b i =
  let t = match List.assoc_opt b !recent with
    | Some t -> t
    | None ->
      let t = read_blocks b 1 in
      recent := (b, t) :: List.filteri (fun i _ -> i < 7) !recent;
      t in
  try u32 t (4 * i) with Too_large -> broken "a block's number past 2^30"

(* the disk's block that is the file's n-th; 0: a hole *)
let block_of f n =
  let direct i = try u32 f.blocks (4 * i) with Too_large -> broken "inode %d: a block's number past 2^30" f.ino in
  let through b i = if b = 0 then 0 else number_in b i in
  if n < 12 then direct n
  else
    let n = n - 12 in
    if n < numbers then through (direct 12) n
    else
      let n = n - numbers in
      if n < numbers * numbers then through (through (direct 13) (n / numbers)) (n mod numbers)
      else
        let n = n - numbers * numbers in
        let top = n / numbers / numbers in
        if top >= numbers then broken "inode %d: a block past the largest file" f.ino;
        through (through (through (direct 14) top) (n / numbers mod numbers)) (n mod numbers)

(* n bytes from pos (within the file): blocks that follow each other on the
   disk in one read *)
let read_at f pos n =
  let out = Bytes.make n '\000' in
  let rec go done_ =
    if done_ < n then begin
      let at = pos + done_ in
      let first = at / block_size and off = at mod block_size in
      let last = (pos + n - 1) / block_size in
      let b = block_of f first in
      let rec run k =
        if first + k <= last && block_of f (first + k) = (if b = 0 then 0 else b + k) then run (k + 1) else k in
      let k = run 1 in
      let m = min (n - done_) (k * block_size - off) in
      if b <> 0 then Bytes.blit (read_blocks b k) off out done_ m;
      go (done_ + m)
    end in
  go 0;
  out

(* ---- the directories ---- *)

(* each entry: f inode name, till one is wanted. (An index of a large
   directory, dir_index, is hidden in entries that are free for who does not
   know it) *)
let scan d f =
  if d.kind <> Dir then Fs.fail Fs.not_dir;
  if d.size mod block_size <> 0 || d.size = max_int then broken "directory %d: a size of %d" d.ino d.size;
  let rec blocks at =
    if at >= d.size then None
    else
      let b = read_at d at block_size in
      let rec entries i =
        if i >= block_size then blocks (at + block_size)
        else begin
          if i + 8 > block_size then broken "directory %d: an entry cut at %d" d.ino (at + i);
          let len = u16 b (i + 4) and name = u8 b (i + 6) in
          let ino = try u32 b i with Too_large -> broken "directory %d: an inode past 2^30" d.ino in
          if len < 8 || len land 3 <> 0 || i + len > block_size || name + 8 > len then
            broken "directory %d: an entry of %d bytes at %d" d.ino len (at + i);
          if ino = 0 then entries (i + len)
          else match f ino (Bytes.sub_string b (i + 8) name) with
            | None -> entries (i + len)
            | some -> some
        end in
      entries 0 in
  blocks 0

let root = 2

(* the names found last, (directory, name) -> inode: a file is asked for
   again and again (is it there, how large, open it), and a directory of a
   thousand names is long to read *)
let names : (int * string, int) Hashtbl.t = Hashtbl.create 256

let named d name =
  match Hashtbl.find_opt names (d.ino, name) with
  | Some ino -> Some ino
  | None ->
    let found = scan d (fun ino n -> if n = name then Some ino else None) in
    Option.iter (fun ino ->
        if Hashtbl.length names > 2048 then Hashtbl.reset names;
        Hashtbl.replace names (d.ino, name) ino) found;
    found

(* a path inside the volume: its inode *)
let lookup path =
  List.fold_left (fun d name ->
      if d.kind = Link then Fs.fail Fs.invalid;       (* (not followed yet) *)
      match named d name with
      | Some ino -> inode ino
      | None -> Fs.fail Fs.not_found)
    (inode root) (List.filter (( <> ) "") (String.split_on_char '/' (Mount.clean path)))

let list path =
  let l = ref [] in
  ignore (scan (lookup path) (fun ino name ->
      if name <> "." && name <> ".." then begin
        let i = inode ino in
        l := (name, if i.kind = Dir then -1 else i.size) :: !l
      end;
      None));
  List.sort compare !l

(* ---- the service: fs/1 ---- *)

type desc = {
  client : int;
  file : inode;
  pos : int ref;                            (* one for those a fork shares *)
  look : bool;                              (* Fs.o_look *)
  lender : int;
}

let descs : (int, desc) Hashtbl.t = Hashtbl.create 16
let next_fd = ref 1

(* (an open file's stays: its locks are in it) *)
let () = forget_inodes := fun () ->
    Hashtbl.reset inodes;
    Hashtbl.iter (fun _ d -> Hashtbl.replace inodes d.file.ino d.file) descs

let alive pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive | None -> false | exception Mynos.Error _ -> false

let new_desc d =
  (* (those of programs that ended without closing them) *)
  if Hashtbl.length descs >= 256 then
    List.iter (Hashtbl.remove descs) (Hashtbl.fold (fun n d l -> if alive d.client then l else n :: l) descs []);
  let n = !next_fd in
  incr next_fd;
  Hashtbl.replace descs n d;
  n

let owned me fd = match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d when d.client <> me -> Fs.fail Fs.denied
  | Some d -> d

let lock_alive = function
  | Fslock.Process p -> alive p
  | Fslock.Opened pos -> Hashtbl.fold (fun _ d yes -> yes || (d.pos == pos && alive d.client)) descs false

let changes = Fs.(o_write lor o_creat lor o_trunc lor o_append)

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (r : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    Fsguard.guard caller ~service:service_name r;
    try match r with
      | Fs.Open (name, flags) ->
        if flags land changes <> 0 then Fs.fail Fs.read_only;
        let f = lookup name in
        (match f.kind with
         | Dir -> Fs.fail Fs.is_dir
         | Link | Other -> Fs.fail Fs.invalid
         | File -> ());
        if f.size = max_int then begin
          say "%s: %s is too large for this machine" device name;
          Fs.fail Fs.invalid
        end;
        new_desc { client = me; file = f; pos = ref 0; look = flags land Fs.o_look <> 0; lender = 0 }
      | Fs.Close fd ->
        let d = owned me fd in
        Hashtbl.remove descs fd;
        if d.file.locks <> [] then begin
          if not d.look then d.file.locks <- Fslock.drop d.file.locks (Fslock.Process me);
          if not (lock_alive (Fslock.Opened d.pos)) then d.file.locks <- Fslock.drop d.file.locks (Fslock.Opened d.pos)
        end
      | Fs.Read (fd, max) ->
        let d = owned me fd in
        let n = Stdlib.max 0 (min (min max Fs.io_max) (d.file.size - !(d.pos))) in
        let s = if n = 0 then "" else Bytes.unsafe_to_string (read_at d.file !(d.pos) n) in
        d.pos := !(d.pos) + n;
        s
      | Fs.Seek (fd, offset, whence) ->
        let d = owned me fd in
        let base = match whence with
          | 0 -> 0 | 1 -> !(d.pos) | 2 -> d.file.size | _ -> Fs.fail Fs.invalid in
        if base + offset < 0 then Fs.fail Fs.invalid;
        d.pos := base + offset;
        !(d.pos)
      | Fs.List name -> list name
      | Fs.Space ->
        let kb n = n * (block_size / 1024) in
        (kb blocks_count, kb free_blocks)
      | Fs.Ready fd -> ignore (owned me fd); Fs.can_read
      | Fs.Share (fd, own) ->
        let d = owned me fd in
        new_desc { d with pos = if own then ref !(d.pos) else d.pos }
      | Fs.Take (fd, pid) ->
        (match Hashtbl.find_opt descs fd with
         | None -> Fs.fail Fs.not_open
         | Some d -> Hashtbl.replace descs fd { d with client = Fsguard.heir ~caller:me ~owner:d.client pid })
      | Fs.Lock (fd, how, bytes) ->
        let d = owned me fd in
        let locks, reply = Fslock.ask d.file.locks ~alive:lock_alive ~pid:me ~opened:d.pos how bytes in
        Option.iter (fun l -> d.file.locks <- l) locks;
        reply
      | Fs.Identity fd -> ((owned me fd).file.ino, 1)        (* (nobody writes it) *)
      | Fs.Lend fd ->
        let d = owned me fd in
        (match Fsguard.pager () with
         | -1 -> Fs.fail Fs.invalid
         | client -> new_desc { d with client; lender = me; look = true; pos = ref 0 })
      | Fs.Lent (fd, _) ->
        let d = owned me fd in
        if me <> Fsguard.pager () then Fs.fail Fs.denied;
        (d.lender, false)
      | Fs.Write (fd, _) -> ignore (owned me fd); Fs.fail Fs.read_only
      | Fs.Truncate (fd, _) -> ignore (owned me fd); Fs.fail Fs.read_only
      | Fs.Remove _ | Fs.Mkdir _ | Fs.Rmdir _ | Fs.Rename _ -> Fs.fail Fs.read_only
    with
    | Broken what -> say "%s: %s" device what; Fs.fail Fs.invalid }

let registered name = match Mynos.lookup name with _ -> true | exception Mynos.Error _ -> false

(* mounted once its name is registered; unmounted, and ended, when the drive
   is gone (a USB stick's) *)
let mount_and_watch () =
  let at = "/mnt/" ^ device in
  let rec wait n = if not (registered service_name) && n > 0 then (Mynos.sleep 0.05; wait (n - 1)) in
  wait 200;
  (match Mount.call (Mount.Mount (at, service_name, true)) with
   | () -> say "%s mounted at %s, read only" service_name at
   | exception e -> say "%s not mounted: %s" service_name (Printexc.to_string e));
  if String.length device > 3 && String.sub device 0 3 = "usb" then begin
    let rec gone n =
      n = 0 || match Block.read dev 0 1 with _ -> false | exception _ -> Mynos.sleep 0.5; gone (n - 1) in
    while not (gone 3) do Mynos.sleep 2. done;
    (try Mount.call (Mount.Umount at) with _ -> ());
    say "%s gone: %s unmounted" device at;
    exit 0
  end

let () =
  (match inode root with
   | { kind = Dir; _ } -> ()
   | _ -> give_up "its root is not a directory"
   | exception Broken s -> give_up "its root: %s" s);
  say "%s: ext2, %d blocks of %d bytes in %d groups, a cache of %d KB, service fs/1 as %s" device blocks_count block_size
    groups (Sectors.kb sectors) service_name;
  ignore (Thread.create mount_and_watch ());
  Fs.serve service_name handle
