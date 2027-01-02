(* ext2fs DEVICE: the ext2 file system of a block service (ata0, vblk0,
   usb0...), as the service ext2-DEVICE at /mnt/DEVICE (mynos-8byl). It
   speaks fs/1 (module Fs), as fatfs does, and reads and writes the disk
   through the same cache (module Sectors).

   Written from the format's documentation (Dave Poirier's "The Second
   Extended File System", the layout the tools of e2fsprogs make), not from
   an implementation.

   The disk is an array of blocks (1, 2 or 4 KB), in groups. The superblock,
   1024 bytes from the start, says how many; after it comes the table of the
   groups: where each has its bitmaps (blocks and inodes in use) and its
   inodes. An inode is a file but for its name: its kind, its size, the
   numbers of its blocks: 12, then a block of numbers, a block of blocks of
   numbers, and one level more. A number 0 is a hole: zeros. A directory is
   a file of (inode, name).

   What we do not know: a bit of "incompat" set means that the disk cannot
   be read by who does not know it, and it is refused; one of "ro_compat",
   that it can be read and not written: read only. So is a disk that was
   not left clean (a block in use that its bitmap says free would be given to
   another file), unless our own check, at the start, finds in it only what a
   cut leaves, and puts it right (ext2check.ml).

   THE ORDER OF THE WRITES. A machine may stop between any two of them, and
   the disk must then be one that e2fsck repairs without losing what was
   there: no block of two files, no name that leads to nothing old.
   - A block or an inode is marked in its bitmap, on the disk, before
     anything on the disk says that it is its own (flush_bitmaps).
   - What is taken away goes the other way: the name first, then the inode,
     then the bits, which may be late.
   - Names and new inodes are written at once; the size and the blocks of a
     file that grows, once a second and before any request but a read, a
     write or a seek; its data at once.
   So what a cut leaves is blocks marked and of nobody, and counts that are
   wrong; and a file that was growing is as long as it was a second before.
   The superblock says "in use" from the first write to two quiet seconds
   after the last, or to the machine's orderly end: a disk nobody was writing
   is found clean.

   A symbolic link on the way of a path, or at the end of one that is to be
   opened, is not followed here: who asked is told what it says, and asks
   again, wherever it leads (doc/decisions/ext2.md). Modes and owners are
   kept and told, and stop nobody. *)

let device = if Array.length Sys.argv > 1 then Sys.argv.(1) else (prerr_endline "usage: ext2fs DEVICE [system]"; exit 2)
(* the system's own disk (fatfs found it, and became this): the service
   "ext2", at /mnt/disk0 *)
let system = Array.length Sys.argv > 2 && Sys.argv.(2) = "system"
let service_name = if system then "ext2" else "ext2-" ^ device
let say fmt = Printf.ksprintf (fun s -> Mynos.log ("ext2fs: " ^ s ^ "\n")) fmt
let give_up fmt = Printf.ksprintf (fun s -> Mynos.log (Printf.sprintf "ext2fs: %s: %s\n" device s); exit 0) fmt

(* ---- little-endian fields ---- *)

open Ext2check.Le

let time b i = float (u16 b (i + 2)) *. 65536. +. float (u16 b i)

(* ---- the volume ---- *)

let dev = match Block.connect ~service:device () with
  | d -> d
  | exception _ -> give_up "no such block service"

(* ext2's superblock, 1024 bytes from sector base *)
let superblock_at base =
  match Bytes.of_string (Block.read dev (base + 2) 2) with
  | b when u16 b 56 = 0xEF53 -> Some b
  | _ | exception _ -> None

(* the whole disk, or its first Linux partition (an MBR's 0x83, a GPT's
   Linux file system: Parttab, as services/fs/drives.ml finds it) that
   holds one *)
let base, sb =
  match superblock_at 0 with
  | Some b -> 0, b
  | None ->
    let parts = match Parttab.read ~backup:false (fun lba n -> Block.read dev lba n) ~sectors:(Block.sectors dev) with
      | Some t -> t.parts
      | None | exception _ -> [] in
    match List.find_map (fun (p : Parttab.part) ->
        if (p.mbr_type = 0x83 || p.type_guid = Parttab.linux_fs) && p.first > 0 && p.first < (1 lsl 30) - 2
        then Option.map (fun b -> (p.first, b)) (superblock_at p.first) else None) parts with
    | Some x -> x
    | None -> give_up "no ext2 file system"

let field i = try u32 sb i with Too_large -> give_up "too large for this machine"

let inodes_count = field 0
let blocks_count = field 4
let first_data_block = field 20
let log_block = field 24
let blocks_per_group = field 32
let inodes_per_group = field 40
let revision = field 76
let first_inode = if revision = 0 then 11 else field 84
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
  if ro_compat land lnot 0x3 <> 0 then say "%s: features a writer should know (0x%x): read only" device ro_compat

let sectors = Sectors.make dev ~base

(* THE DISK THAT FAILS. A request in the middle of its writes cannot go on,
   nor go back. So the file system's own (bitmaps, inodes, directories,
   numbers) are never refused: what the disk does not take is owed to it, in
   order (sectors.mli), and nothing more is changed till it takes it: a disk
   that was busy, or that is back, has it all; if the machine stops first,
   the check finds what a cut leaves. A file's data that are refused are told
   to who writes them, and the file is as long as it was (Refused).
   A read that fails while something changes leaves memory and disk apart:
   then nothing is written until the next start, and its check. (It went on
   writing, and broke what a cut would not have: mynos-mii0) *)
exception Io of string
exception Refused of string
let stopped = ref false
let stop why =
  if not !stopped then begin
    stopped := true;
    say "%s: %s: nothing more is written to it; it is checked at the next start" device why
  end
module Sectors = struct
  include Sectors
  let failed f = try f () with
    | Failure m -> raise (Io m)
    | Mynos.Error (f, c) -> raise (Io (f ^ ": " ^ Mynos.error_name c))
  let read c lba n = failed (fun () -> read c lba n)
  let write c lba b = if not !stopped then failed (fun () -> write c lba b)
  let write_owing c lba b = if not !stopped then write_owing c lba b
end

(* data at a block, only the sectors that are others than the disk's: a bit of
   a bitmap, an entry of a directory are one of a block's eight *)
let write_changed ?(write = Sectors.write_owing) b data =
  let lba = b * sectors_per_block and n = Bytes.length data / Block.sector in
  let old = Sectors.read sectors lba n in
  let same k = let at = k * Block.sector in
    let rec go i = i = 64 || (Bytes.get_int64_ne data (at + 8 * i) = Bytes.get_int64_ne old (at + 8 * i) && go (i + 1)) in go 0 in
  let rec go k =
    if k < n then
      if same k then go (k + 1)
      else begin
        let rec upto e = if e < n && not (same e) then upto (e + 1) else e in
        let e = upto (k + 1) in
        write sectors (lba + k) (Bytes.sub data (k * Block.sector) ((e - k) * Block.sector));
        go e
      end in
  go 0

(* not left clean: looked at first, by our own check, before anything is
   served (it may change what is read below). One that Linux says has errors
   is for e2fsck *)
let clean =
  if ro_compat land lnot 0x3 <> 0 then false
  else if u16 sb 58 land 2 <> 0 then (say "%s: it says that it has errors: read only, until e2fsck has looked at it" device; false)
  else if u16 sb 58 land 1 <> 0 then true
  else begin
    let start = Mynos.uptime () in
    let read b n = Sectors.read sectors (b * sectors_per_block) (n * sectors_per_block) in
    match Ext2check.run sb ~now:(Unix.time ()) ~read ~write:(write_changed ~write:Sectors.write) ~write_super:(Sectors.write sectors 2) with
    | Repaired what ->
      say "%s: it was not left clean: checked in %.1f s%s" device (Mynos.uptime () -. start) (if what = "" then ", nothing wrong" else ": " ^ what);
      true
    | Left why ->
      say "%s: it was not left clean, and the check leaves it as it is (%s): read only, until e2fsck has looked at it" device why;
      false
    | exception e ->
      say "%s: it was not left clean, and the check failed (%s): read only" device (Printexc.to_string e);
      false
  end

let writable = clean
let free_blocks = ref (field 12)
let free_inodes = ref (field 16)

(* the disk says something impossible: that request fails, the others go on *)
exception Broken of string
let broken fmt = Printf.ksprintf (fun s -> raise (Broken s)) fmt

let read_blocks b n =
  if b < first_data_block || n < 1 || b > blocks_count - n then broken "block %d (%d of them), out of the disk" b n;
  Sectors.read sectors (b * sectors_per_block) (n * sectors_per_block)

let groups = (blocks_count - first_data_block + blocks_per_group - 1) / blocks_per_group

(* the groups' table, kept whole: 32 bytes each, (blocks' bitmap, inodes'
   bitmap, inodes; free blocks, free inodes, directories) *)
let table_blocks = (32 * groups + block_size - 1) / block_size
let group_table =
  match read_blocks (first_data_block + 1) table_blocks with
  | t -> t
  | exception Broken s -> give_up "the groups' table: %s" s
let group_field g i = try u32 group_table (32 * g + i) with Too_large -> give_up "too large for this machine"
let inode_tables = Array.init groups (fun g -> group_field g 8)
let inode_blocks = (inodes_per_group * inode_size + block_size - 1) / block_size

(* ---- what is to be written ---- *)

let now () = Unix.time ()
let last_change = ref 0.                    (* (uptime) *)
let groups_changed = ref false              (* the counts: the table's, the superblock's *)
let in_use = ref false                      (* what the superblock says on the disk *)

let write_blocks b data =
  if b <= first_data_block || b > blocks_count - Bytes.length data / block_size then broken "block %d, written out of the disk" b;
  write_changed b data

let write_super () =
  set_u32 sb 12 !free_blocks;
  set_u32 sb 16 !free_inodes;
  set_time sb 48 (now ());
  set_u16 sb 58 (if !in_use then u16 sb 58 land lnot 1 else u16 sb 58 lor 1);
  Sectors.write_owing sectors 2 sb

(* something is owed to the disk: tried again, every two seconds at most (one
   that is gone takes its time to say so) *)
let last_try = ref 0. and said = ref false
let owing () =
  let n = Sectors.owes sectors in
  if n > 0 && not !said then begin
    said := true;
    say "%s: the disk does not take what is written (%s): nothing is changed till it does" device (Sectors.why sectors)
  end;
  if n > 0 && not !stopped && Mynos.uptime () -. !last_try > 2. then begin
    ignore (Sectors.settle sectors);
    last_try := Mynos.uptime ()
  end;
  if !said && Sectors.owes sectors = 0 then begin
    said := false;
    say "%s: the disk takes what is written again: all of it is there" device
  end;
  Sectors.owes sectors > 0

(* a request that has begun to change something (its end: the handler) *)
let began = ref false

(* the power is about to go (init's Finish, below): nothing changes until
   then, half a minute at most (a machine that did not turn off goes on) *)
let ended_until = ref 0.

(* before the first change, and any after a quiet while *)
let changing () =
  if not writable || !stopped || Mynos.uptime () < !ended_until then Fs.fail Fs.read_only;
  if owing () then Fs.fail Fs.io;
  began := true;
  last_change := Mynos.uptime ();
  if not !in_use then (in_use := true; write_super ())

(* ---- the bitmaps ---- *)

type bitmap = { at : int; bits : Bytes.t; mutable changed : bool }

let bitmaps field = Array.init groups (fun g -> lazy (
    let at = group_field g field in { at; bits = read_blocks at 1; changed = false }))
let block_bitmaps = bitmaps 0 and inode_bitmaps = bitmaps 4

let bit m i = u8 m.bits (i lsr 3) land (1 lsl (i land 7)) <> 0
let set_bit m i = set_u8 m.bits (i lsr 3) (u8 m.bits (i lsr 3) lor (1 lsl (i land 7))); m.changed <- true
let clear_bit m i = set_u8 m.bits (i lsr 3) (u8 m.bits (i lsr 3) land lnot (1 lsl (i land 7))); m.changed <- true

(* the first free from i on, below limit, or -1 *)
let rec free_from m i limit =
  if i >= limit then -1
  else if i land 7 = 0 && u8 m.bits (i lsr 3) = 0xFF then free_from m (i + 8) limit
  else if bit m i then free_from m (i + 1) limit
  else i

let flush_bitmaps () =
  let write m = if Lazy.is_val m then begin
      let m = Lazy.force m in
      if m.changed then (write_blocks m.at m.bits; m.changed <- false)
    end in
  Array.iter write block_bitmaps; Array.iter write inode_bitmaps

(* a group's count (12: free blocks; 14: free inodes; 16: directories) *)
let count g i d =
  let at = 32 * g + i in
  set_u16 group_table at (max 0 (u16 group_table at + d));
  groups_changed := true

let blocks_in g = min blocks_per_group (blocks_count - first_data_block - g * blocks_per_group)

(* the file system's own blocks, whatever a bitmap says *)
let bitmap_blocks = lazy (
  let h = Hashtbl.create (2 * groups) in
  for g = 0 to groups - 1 do Hashtbl.replace h (group_field g 0) (); Hashtbl.replace h (group_field g 4) () done;
  h)
let system_block b =
  let g = (b - first_data_block) / blocks_per_group in
  b <= first_data_block + table_blocks || (b >= inode_tables.(g) && b < inode_tables.(g) + inode_blocks)
  || Hashtbl.mem (Lazy.force bitmap_blocks) b

(* a free block, after goal if there is one: a file's follow each other *)
let take_block goal =
  let goal = if goal > first_data_block && goal < blocks_count then goal else first_data_block + 1 in
  let g0 = (goal - first_data_block) / blocks_per_group in
  let rec group k =
    if k > groups then Fs.fail Fs.no_space
    else
      let g = (g0 + k) mod groups in
      if u16 group_table (32 * g + 12) = 0 then group (k + 1)
      else begin
        let m = Lazy.force block_bitmaps.(g) in
        let rec from i =
          match free_from m i (blocks_in g) with
          | -1 -> group (k + 1)
          | i ->
            let b = first_data_block + g * blocks_per_group + i in
            set_bit m i;
            if system_block b then (say "%s: block %d is the file system's own and its bitmap says free" device b; from (i + 1))
            else begin
              count g 12 (-1);
              decr free_blocks;
              b
            end in
        from (if k = 0 then (goal - first_data_block) mod blocks_per_group else 0)
      end in
  group 0

let give_block b =
  if b <= first_data_block || b >= blocks_count || system_block b then say "%s: block %d is no file's: not freed" device b
  else begin
    let g = (b - first_data_block) / blocks_per_group and i = (b - first_data_block) mod blocks_per_group in
    let m = Lazy.force block_bitmaps.(g) in
    if bit m i then (clear_bit m i; count g 12 1; incr free_blocks)
    else say "%s: block %d was free already" device b
  end

(* ---- the inodes ---- *)

type kind = File | Dir | Link | Other

type inode = {
  ino : int;
  kind : kind;
  mutable mode : int;
  mutable uid : int; mutable gid : int;
  blocks : Bytes.t;                        (* the 15 numbers *)
  acl : int;                               (* its extended attributes' block, or 0 *)
  mutable size : int;                      (* max_int: more than this machine counts *)
  mutable links : int;                     (* its names; 0: it goes with its last descriptor *)
  mutable used : int;                      (* sectors, the blocks of numbers too *)
  mutable flags : int;                     (* the lower half: 0x1000, a directory with an index *)
  mutable mtime : float option;            (* when we changed it *)
  mutable ctime : float option;            (* and it or what is said of it; None: as the disk has it *)
  mutable last : int;                      (* the block it was given last *)
  mutable locks : Fslock.t;
  held : Fsguard.held;
}

let where ino =
  if ino < 1 || ino > inodes_count then broken "inode %d of %d" ino inodes_count;
  let g = (ino - 1) / inodes_per_group and i = (ino - 1) mod inodes_per_group in
  if g >= groups then broken "inode %d, of no group" ino;
  let at = i * inode_size in
  let b = inode_tables.(g) + at / block_size in
  if b <= first_data_block || b >= blocks_count then broken "inode %d: its table is out of the disk" ino;
  (* (its first 128 bytes are in one sector) *)
  b * sectors_per_block + at mod block_size / Block.sector, at mod Block.sector

let read_inode ino =
  let lba, at = where ino in
  let b = Sectors.read sectors lba 1 in
  let mode = u16 b at in
  let kind = match mode lsr 12 with 8 -> File | 4 -> Dir | 10 -> Link | _ -> Other in
  let size =
    if kind = File && (u16 b (at + 108) <> 0 || u16 b (at + 110) <> 0) then
      (* (4 GB and more: a file's upper half of the size) *)
      (try if Sys.int_size < 40 then max_int else u32 b (at + 4) lor (u32 b (at + 108) lsl 32) with Too_large -> max_int)
    else try u32 b (at + 4) with Too_large -> max_int in
  { ino; kind; mode; uid = u16 b (at + 2) lor (u16 b (at + 120) lsl 16); gid = u16 b (at + 24) lor (u16 b (at + 122) lsl 16);
    size; blocks = Bytes.sub b (at + 40) 60; links = u16 b (at + 26); flags = u16 b (at + 32);
    used = (try u32 b (at + 28) with Too_large -> 0); acl = (try u32 b (at + 104) with Too_large -> 0);
    mtime = None; ctime = None; last = 0; locks = []; held = Fsguard.not_held () }

(* on the disk, now. fresh: whatever was in its place goes; deleted: the time
   of it, by which e2fsck knows *)
let write_inode ?(fresh = false) ?(deleted = false) f =
  let lba, at = where f.ino in
  let b = Sectors.read sectors lba 1 in
  let t = now () in
  if fresh then begin
    let n = max 1 (inode_size / Block.sector) in
    if n > 1 then Sectors.write_owing sectors lba (Bytes.make (n * Block.sector) '\000');
    Bytes.fill b at (min inode_size Block.sector) '\000';
    set_u16 b at f.mode;
    set_u16 b (at + 2) f.uid; set_u16 b (at + 120) (f.uid lsr 16);
    set_u16 b (at + 24) f.gid; set_u16 b (at + 122) (f.gid lsr 16);
    List.iter (fun i -> set_time b (at + i) t) [ 8; 12; 16 ]
  end;
  set_u16 b (at + 4) (f.size land 0xFFFF);
  set_u16 b (at + 6) (f.size lsr 16);
  if f.kind = File && Sys.int_size > 32 then set_u32 b (at + 108) (f.size lsr 32);
  set_u16 b (at + 26) f.links;
  set_u32 b (at + 28) f.used;
  set_u16 b (at + 32) f.flags;
  Bytes.blit f.blocks 0 b (at + 40) 60;
  (* (the moment of the change, not of this writing, up to a second later) *)
  Option.iter (set_time b (at + 12)) f.ctime;
  Option.iter (set_time b (at + 16)) f.mtime;
  if deleted then set_time b (at + 20) t;
  Sectors.write_owing sectors lba b

(* what the disk has of it, and what we have not written yet *)
let info f =
  let lba, at = where f.ino in
  let b = Sectors.read sectors lba 1 in
  { Fs.mode = f.mode; uid = f.uid; gid = f.gid;
    size = float f.size; links = f.links; ino = f.ino; atime = time b (at + 8); ctime = (match f.ctime with Some t -> t | None -> time b (at + 12));
    mtime = (match f.mtime with Some t -> t | None -> time b (at + 16)) }

let set f (c : Fs.change) =
  let lba, at = where f.ino in
  let b = Sectors.read sectors lba 1 in
  if c.to_mode >= 0 then (f.mode <- f.mode land 0xF000 lor (c.to_mode land 0xFFF); set_u16 b at f.mode);
  let id low high v = if v >= 0 then (set_u16 b (at + low) v; set_u16 b (at + high) (v lsr 16)) in
  id 2 120 c.to_uid;
  id 24 122 c.to_gid;
  if c.to_uid >= 0 then f.uid <- c.to_uid;
  if c.to_gid >= 0 then f.gid <- c.to_gid;
  let date i t = if t >= 0. || t = -2. then set_time b (at + i) (if t = -2. then now () else t) in
  date 8 c.to_atime;
  if c.to_mtime <> -1. then f.mtime <- None;      (* (this one, not that of its last write) *)
  date 16 c.to_mtime;
  f.ctime <- None;
  set_time b (at + 12) (now ());
  Sectors.write_owing sectors lba b

(* those read, a few hundred. One that is open, or to be written, stays: there
   is one record of each *)
let inodes : (int, inode) Hashtbl.t = Hashtbl.create 64
let changed : (int, inode) Hashtbl.t = Hashtbl.create 16
let is_open = ref (fun (_ : inode) -> false)

let inode ino =
  match Hashtbl.find_opt inodes ino with
  | Some i -> i
  | None ->
    let i = read_inode ino in
    if Hashtbl.length inodes > 512 then
      Hashtbl.filter_map_inplace (fun ino i -> if Hashtbl.mem changed ino || !is_open i then Some i else None) inodes;
    Hashtbl.replace inodes ino i;
    i

(* its contents changed: its entry is written at the next sync *)
let touch f = let t = now () in f.mtime <- Some t; f.ctime <- Some t; Hashtbl.replace changed f.ino f

(* what is said of it changed, its names or its owner: its ctime only *)
let dated f = f.ctime <- Some (now ()); Hashtbl.replace changed f.ino f
let write_dated f = f.ctime <- Some (now ()); write_inode f

(* which file, and which version of it (Fs.Identity): numbers of ours, an
   inode's own is given again *)
let counter = ref 0
let new_number () = incr counter; !counter
let idents : (int, int * int) Hashtbl.t = Hashtbl.create 16
let new_version f = match Hashtbl.find_opt idents f.ino with
  | Some (id, _) -> Hashtbl.replace idents f.ino (id, new_number ())
  | None -> ()

(* a free inode: a directory's in the group with the most room, a file's in
   its directory's *)
let take_inode parent dir =
  let free g = u16 group_table (32 * g + 14) in
  let g0 =
    if dir then begin
      let best = ref 0 in
      for g = 1 to groups - 1 do
        if free g > 0 && u16 group_table (32 * g + 12) > u16 group_table (32 * !best + 12) then best := g
      done;
      !best
    end else (parent - 1) / inodes_per_group in
  let rec group k =
    if k >= groups then Fs.fail Fs.no_space
    else
      let g = (g0 + k) mod groups in
      if free g = 0 then group (k + 1)
      else
        let m = Lazy.force inode_bitmaps.(g) in
        match free_from m (if g = 0 then first_inode - 1 else 0) inodes_per_group with
        | -1 -> group (k + 1)
        | i ->
          set_bit m i;
          count g 14 (-1);
          if dir then count g 16 1;
          decr free_inodes;
          g * inodes_per_group + i + 1 in
  group 0

let give_inode f =
  let g = (f.ino - 1) / inodes_per_group and i = (f.ino - 1) mod inodes_per_group in
  let m = Lazy.force inode_bitmaps.(g) in
  if f.ino >= first_inode && bit m i then begin
    clear_bit m i;
    count g 14 1;
    if f.kind = Dir then count g 16 (-1);
    incr free_inodes
  end

(* ---- a file's blocks ---- *)

let numbers = block_size / 4               (* in a block of them *)

(* the blocks of numbers, those in use and those to be written: a file read in
   order asks the same one again and again *)
type table = { numbers : Bytes.t; mutable to_write : bool;
               mutable level : int }        (* 1: the file's blocks; 2, 3: other tables *)
let tables : (int, table) Hashtbl.t = Hashtbl.create 64

let table b =
  match Hashtbl.find_opt tables b with
  | Some t -> t
  | None ->
    let t = { numbers = read_blocks b 1; to_write = false; level = 1 } in
    if Hashtbl.length tables > 64 then Hashtbl.filter_map_inplace (fun _ t -> if t.to_write then Some t else None) tables;
    Hashtbl.replace tables b t;
    t

let number b i = try u32 b (4 * i) with Too_large -> broken "a block's number past 2^30"

(* where the number of the file's n-th block is: which of the inode's 15, then
   the place in each block of numbers on the way *)
let way f n =
  if n < 12 then n, []
  else
    let n = n - 12 in
    if n < numbers then 12, [ n ]
    else
      let n = n - numbers in
      if n < numbers * numbers then 13, [ n / numbers; n mod numbers ]
      else
        let n = n - numbers * numbers in
        let top = n / numbers / numbers in
        if top >= numbers then broken "inode %d: a block past the largest file" f.ino;
        14, [ top; n / numbers mod numbers; n mod numbers ]

(* the disk's block that is the file's n-th; 0: a hole *)
let block_of f n =
  let first, rest = way f n in
  List.fold_left (fun b i -> if b = 0 then 0 else number (table b).numbers i) (number f.blocks first) rest

(* the same, given one if it is a hole; true if it is new: its bytes on the
   disk are whatever was there *)
let block_for f n =
  let take rest =
    let b = take_block (if f.last > 0 then f.last + 1
                        else first_data_block + (f.ino - 1) / inodes_per_group * blocks_per_group + 1) in
    f.last <- b;
    f.used <- f.used + sectors_per_block;
    Hashtbl.replace changed f.ino f;
    if rest <> [] then
      Hashtbl.replace tables b { numbers = Bytes.make block_size '\000'; to_write = true; level = List.length rest };
    b in
  let first, rest = way f n in
  let rec down b fresh = function
    | [] -> b, fresh
    | i :: rest ->
      let t = table b in
      match number t.numbers i with
      | 0 ->
        let c = take rest in
        set_u32 t.numbers (4 * i) c;
        t.to_write <- true;
        t.level <- 1 + List.length rest;
        (* (it may have been put out of the table by take) *)
        Hashtbl.replace tables b t;
        down c true rest
      | c -> down c false rest in
  match number f.blocks first with
  | 0 ->
    let b = take rest in
    set_u32 f.blocks (4 * first) b;
    down b true rest
  | b -> down b false rest

(* the file's n-th block, a hole again *)
let unplace f n =
  let first, rest = way f n in
  let rec down b = function
    | [] -> ()
    | i :: rest ->
      let t = table b in
      if rest = [] then (set_u32 t.numbers (4 * i) 0; t.to_write <- true; Hashtbl.replace tables b t)
      else down (number t.numbers i) rest in
  if rest = [] then set_u32 f.blocks (4 * first) 0 else down (number f.blocks first) rest;
  f.used <- max 0 (f.used - sectors_per_block);
  f.last <- 0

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

(* data at pos: how much of it (less, or no_space, when the disk is full).
   Whole sectors go to the disk; a new block goes whole, zeros around the
   data *)
let write_at f pos data =
  let n = String.length data in
  let largest = (if Sys.int_size < 32 then 1 lsl 30 - 1 else (12 + numbers + numbers * numbers) * block_size + (1 lsl 40)) in
  if pos > largest - n then Fs.fail Fs.no_space;
  let first = pos / block_size and last = (pos + n - 1) / block_size in
  let places = ref [] in
  let full = (try for i = first to last do places := block_for f i :: !places done; false
              with Failure _ when !places <> [] -> true) in
  let places = Array.of_list (List.rev !places) in
  let n = if full then min n (Array.length places * block_size - pos mod block_size) else n in
  let count = Array.length places in
  let run_at = ref (0, 0) in
  let rec go i =
    if i < count then begin
      let b, _ = places.(i) in
      let rec run k = if i + k < count && fst places.(i + k) = b + k then run (k + 1) else k in
      let k = run 1 in
      (* the run's bytes of the file, and the data's among them *)
      let start = (first + i) * block_size in
      let lo = max pos start - start and hi = min (pos + n) (start + k * block_size) - start in
      let fresh_head = snd places.(i) and fresh_tail = snd places.(i + k - 1) in
      let sector = Block.sector in
      let from = if fresh_head then 0 else lo / sector * sector in
      let upto = if fresh_tail then k * block_size else (hi + sector - 1) / sector * sector in
      let out = Bytes.make (upto - from) '\000' in
      let old at = Bytes.blit (Sectors.read sectors (b * sectors_per_block + at / sector) 1) 0 out (at - from) sector in
      if not fresh_head && lo <> from then old from;
      if not fresh_tail && hi <> upto then old (upto - sector);
      Bytes.blit_string data (start + lo - pos) out (lo - from) (hi - lo);
      if b <= first_data_block || b > blocks_count - k || system_block b then broken "inode %d: block %d is not a file's" f.ino b;
      run_at := (i, k);
      Sectors.write sectors (b * sectors_per_block + from / sector) out;
      go (i + k)
    end in
  (try go 0 with Io why ->
     (* the blocks it was given for this are not its own any more; free, but
        for those of the write that was refused: marked and nobody's, for one
        of them may be one that the disk does not take *)
     let at, k = !run_at in
     Array.iteri (fun i (b, fresh) -> if fresh then begin
         unplace f (first + i);
         if i < at || i >= at + k then give_block b
       end) places;
     Hashtbl.replace changed f.ino f;
     raise (Refused why));
  if pos + n > f.size then f.size <- pos + n;
  touch f;
  new_version f;
  n

(* ---- what waits, written ---- *)

let last_sync = ref 0.

(* (the lowest first: a table is on the disk before the one that says where
   it is, or a cut between the two would leave whatever was in its place) *)
let write_tables () =
  Hashtbl.fold (fun b t l -> if t.to_write then (t.level, b, t) :: l else l) tables []
  |> List.sort (fun (l, b, _) (l', b', _) -> compare (l, b) (l', b'))
  |> List.iter (fun (_, b, t) -> write_blocks b t.numbers; t.to_write <- false)

let pending () = !groups_changed || Hashtbl.length changed > 0

let sync () =
  last_sync := Mynos.uptime ();
  if pending () && not !stopped then begin
    began := true;
    flush_bitmaps ();
    write_tables ();
    (* (a file of 2 GB: a disk that says it has such) *)
    if Hashtbl.fold (fun _ f big -> big || (f.kind = File && f.size lsr 30 >= 2)) changed false && revision > 0 then
      set_u16 sb 100 (u16 sb 100 lor 2);
    Hashtbl.iter (fun _ f -> write_inode f) changed;
    Hashtbl.reset changed;
    if !groups_changed then begin
      write_blocks (first_data_block + 1) group_table;
      groups_changed := false
    end;
    write_super ()
  end

(* ---- blocks taken from a file ---- *)

(* the numbers of the blocks from the file's keep-th on, taken out of the
   inode and of its blocks of numbers (in memory: see truncate and destroy
   for when what is written) *)
let cut_blocks f keep =
  let gone = ref [] in
  let free b = gone := b :: !gone; f.used <- max 0 (f.used - sectors_per_block) in
  (* the tree under b, of so many levels, whose first block is the file's
     at-th: true if nothing of it is kept *)
  let rec tree b level at =
    if b < first_data_block || b >= blocks_count then broken "inode %d: block %d, out of the disk" f.ino b;
    if level = 0 then (if at >= keep then (free b; true) else false)
    else begin
      let t = table b in
      let span = if level = 1 then 1 else if level = 2 then numbers else numbers * numbers in
      for i = 0 to numbers - 1 do
        let first = at + i * span in
        if first + span > keep then
          match number t.numbers i with
          | 0 -> ()
          | c -> if tree c (level - 1) first then (set_u32 t.numbers (4 * i) 0; t.to_write <- true)
      done;
      if at >= keep then (free b; Hashtbl.remove tables b; true)
      else (Hashtbl.replace tables b t; false)
    end in
  let top i level at = match number f.blocks i with
    | 0 -> ()
    | b -> if tree b level at then set_u32 f.blocks (4 * i) 0 in
  for i = 0 to 11 do top i 0 i done;
  top 12 1 12;
  top 13 2 (12 + numbers);
  top 14 3 (12 + numbers + numbers * numbers);
  !gone

let truncate f size =
  if size < 0 || size = max_int || (Sys.int_size < 32 && size >= 1 lsl 30 - 1) then Fs.fail Fs.invalid;
  if size < f.size then begin
    (* what is after the new end in its last block: zeros, if the file is made
       longer again *)
    let off = size mod block_size in
    if off <> 0 then begin
      match block_of f (size / block_size) with
      | 0 -> ()
      | b -> let d = read_blocks b 1 in Bytes.fill d off (block_size - off) '\000'; write_blocks b d
    end;
    let gone = cut_blocks f ((size + block_size - 1) / block_size) in
    f.size <- size;
    f.last <- 0;
    touch f;
    sync ();                                (* nothing leads to them, then they are free *)
    List.iter give_block gone
  end else if size > f.size then (f.size <- size; touch f);
  new_version f

(* the indexes of the large directories (below, index_of), by inode *)
type index = {
  places : (string, int * int) Hashtbl.t;   (* a name: its block on the disk, its inode *)
  mutable blocks : int array;               (* the directory's, in order *)
  mutable room : int array;                 (* in each: no entry has more than this free *)
  mutable bytes : int;                      (* the directory's size when it was made: another, and it is made again *)
  whole : bool;                             (* false: not to be kept in memory, read it *)
  mutable asked : int;                      (* the last time *)
}
let indexes : (int, index) Hashtbl.t = Hashtbl.create 16
let drop_index d = Hashtbl.remove indexes d.ino

(* a file with no name and no descriptor: its inode, then its blocks *)
let destroy f =
  let gone =
    match f.kind with
    | File | Dir -> (try cut_blocks f 0 with Broken s -> say "%s: %s: its blocks stay marked" device s; [])
    | Link when f.used > (if f.acl <> 0 then sectors_per_block else 0) ->
      (match number f.blocks 0 with 0 -> [] | b -> set_u32 f.blocks 0 0; [ b ])
    | Link | Other -> [] in
  f.links <- 0;
  f.size <- 0;
  f.used <- 0;
  if f.kind <> Other then Bytes.fill f.blocks 0 60 '\000';
  Hashtbl.remove changed f.ino;
  Hashtbl.remove inodes f.ino;
  Hashtbl.remove idents f.ino;
  drop_index f;                             (* (its number will be another's) *)
  write_inode ~deleted:true f;
  List.iter give_block gone;
  (* (its extended attributes, that files may share: a count of them) *)
  if f.acl > first_data_block && f.acl < blocks_count then begin
    let b = read_blocks f.acl 1 in
    if u16 b 0 = 0 && u16 b 2 = 0xEA02 then
      if u16 b 4 <= 1 && u16 b 6 = 0 then give_block f.acl
      else (set_u32 b 4 (u32 b 4 - 1); write_blocks f.acl b)
  end;
  give_inode f

(* ---- the directories ---- *)

(* each block: f its number on the disk, its bytes; till f gives something *)
let blocks_of d f =
  if d.kind <> Dir then Fs.fail Fs.not_dir;
  if d.size mod block_size <> 0 || d.size = max_int then broken "directory %d: a size of %d" d.ino d.size;
  let rec go n =
    if n * block_size >= d.size then None
    else match block_of d n with
      | 0 -> go (n + 1)
      | b -> match f b (read_blocks b 1) with None -> go (n + 1) | some -> some in
  go 0

(* each entry of a block: f where it is, where the one before is (-1: it is
   the first), its length, its inode (0: free), its name's length. (An index
   of a large directory, dir_index, is hidden in entries that are free for
   who does not know it) *)
let entries_of d b f =
  let rec go i before =
    if i >= block_size then None
    else begin
      if i + 8 > block_size then broken "directory %d: an entry cut" d.ino;
      let len = u16 b (i + 4) and name = u8 b (i + 6) in
      let ino = try u32 b i with Too_large -> broken "directory %d: an inode past 2^30" d.ino in
      if len < 8 || len land 3 <> 0 || i + len > block_size || name + 8 > len then
        broken "directory %d: an entry of %d bytes at %d" d.ino len i;
      match f i before len ino name with
      | None -> go (i + len) i
      | some -> some
    end in
  go 0 (-1)

(* f inode name, till one is wanted *)
let scan d f =
  blocks_of d (fun _ b -> entries_of d b (fun i _ _ ino n -> if ino = 0 then None else f ino (Bytes.sub_string b (i + 8) n)))

let room n = (8 + n + 3) land lnot 3        (* an entry's, its name of n bytes *)
(* the free bytes after an entry's name, or a free entry's *)
let free_in len ino n = if ino = 0 then len else len - room n

(* THE INDEX of a directory of two blocks or more, in memory: where each name
   is, and how much room each block has. Without it a name that is not there,
   and so each new one, is all the directory read: 5.5 ms a file at 12000
   names (mynos-h57l). Whoever changes a directory's blocks changes it, or
   drops it: anything that goes wrong in between, and a directory that is not
   as it should be (a block that cannot be read, a name twice), is read as if
   there were no index. All of them together have most_names names at most
   (about 110 bytes each, 70 on 32 bits), the one not asked for longest goes *)
let most_names = 40000
let asking = ref 0
let rec fit d =
  if Hashtbl.fold (fun _ x n -> n + Hashtbl.length x.places) indexes 0 > most_names || Hashtbl.length indexes > 64 then begin
    let ino, _ = Hashtbl.fold (fun ino x (_, t as l) -> if x.asked < t then (ino, x.asked) else l) indexes (0, max_int) in
    Hashtbl.remove indexes ino;             (* (d's own, if it alone is too large: then it is read) *)
    if ino <> d.ino then fit d
  end
let index_of d =
  if d.kind <> Dir || d.size < 2 * block_size || !stopped then None
  else begin
    incr asking;
    let x = match Hashtbl.find_opt indexes d.ino with
      | Some x when x.bytes = d.size -> x
      | _ ->
        let places = Hashtbl.create 256 and blocks = ref [] and rooms = ref [] in
        let whole = match blocks_of d (fun at b ->
            let most = ref 0 in
            let no = entries_of d b (fun i _ len ino n ->
                most := max !most (free_in len ino n);
                if ino = 0 then None
                else begin
                  let name = Bytes.sub_string b (i + 8) n in
                  if Hashtbl.mem places name || Hashtbl.length places >= most_names then Some ()
                  else (Hashtbl.replace places name (at, ino); None)
                end) in
            blocks := at :: !blocks; rooms := !most :: !rooms;
            no) with
        | no -> no = None
        | exception _ -> false in
        if not whole then Hashtbl.reset places;
        let array l = if whole then Array.of_list (List.rev l) else [||] in
        let x = { places; blocks = array !blocks; room = array !rooms; bytes = d.size; whole; asked = 0 } in
        Hashtbl.replace indexes d.ino x;
        x.asked <- !asking;
        fit d;
        x in
    x.asked <- !asking;
    if x.whole then Some x else None
  end

let place_of x at =
  let rec go n = if x.blocks.(n) = at then n else go (n + 1) in
  go 0

(* f changes d's blocks, and its index: if it fails, no index *)
let or_no_index d f = try f () with e -> drop_index d; raise e

(* EXT2FS_CHECK (tests/ext2): each index compared with its directory after
   each change (one change in 16 for the large ones) *)
let checking = Sys.getenv_opt "EXT2FS_CHECK" <> None
let checked = ref 0
let check_index d =
  if checking then match Hashtbl.find_opt indexes d.ino with
    | Some x when x.whole && x.bytes = d.size && (incr checked; Array.length x.blocks < 8 || !checked land 15 = 0) ->
      let n = ref 0 and k = ref 0 in
      let wrong what = Mynos.log (Printf.sprintf "ext2fs: CHECK: directory %d: the index's %s are not the disk's\n" d.ino what) in
      ignore (blocks_of d (fun at b ->
          if !k >= Array.length x.blocks || x.blocks.(!k) <> at then wrong "blocks"
          else ignore (entries_of d b (fun i _ len ino l ->
              if free_in len ino l > x.room.(!k) then wrong "rooms";
              if ino <> 0 then begin
                incr n;
                if Hashtbl.find_opt x.places (Bytes.sub_string b (i + 8) l) <> Some (at, ino) then wrong "names"
              end;
              None));
          incr k; None));
      if !k <> Array.length x.blocks || !n <> Hashtbl.length x.places then wrong "counts"
    | _ -> ()

let root = 2

(* the names found last, (directory, name) -> inode: a file is asked for
   again and again (is it there, how large, open it), and a directory of a
   thousand names is long to read. What changes a name changes it here *)
let names : (int * string, int) Hashtbl.t = Hashtbl.create 256
let remember d name ino =
  if Hashtbl.length names > 2048 then Hashtbl.reset names;
  Hashtbl.replace names (d.ino, name) ino

let named d name =
  match Hashtbl.find_opt names (d.ino, name) with
  | Some ino -> Some ino
  | None ->
    let found = match index_of d with
      | Some x -> Option.map snd (Hashtbl.find_opt x.places name)
      | None -> scan d (fun ino n -> if n = name then Some ino else None) in
    Option.iter (remember d name) found;
    found

let step d name =
  match named d name with
  | Some ino -> inode ino
  | None -> Fs.fail Fs.not_found

let parts path = List.filter (( <> ) "") (String.split_on_char '/' (Mount.clean path))

(* what a symbolic link says: in the inode itself if it is short *)
let text_of f =
  if f.size < 60 && f.used <= (if f.acl <> 0 then sectors_per_block else 0) then Bytes.sub_string f.blocks 0 f.size
  else if f.size > block_size then broken "inode %d: a link of %d bytes" f.ino f.size
  else Bytes.to_string (read_at f 0 f.size)

(* ---- who may what (mynos-t6ra.5, doc/decisions/users.md, step 5) ----
   Unix's rules, on the system's disk once it says that its modes and owners are
   true (its mark, below): user 0 may all; the owner is held to the first three
   bits, who is in the group to the next, the others to the last. One rule is not
   Unix's: an administrator is as the owner of what is user 0's, or one person
   alone would need sudo to edit /etc. What a fence hides (Fsguard) and the
   secrets are looked at before: whoever refuses wins. On any other disk the
   modes are only shown *)

let enforced = ref false
let system_s = { Identity.nobody with user = 0; confined = false }
let who = ref system_s                       (* whose the request being served is *)

let as_system f = let w = !who in who := system_s; Fun.protect ~finally:(fun () -> who := w) f

(* (not of /home: the names in it are the users' homes, which nobody takes away or
   puts another in the place of, but the system) *)
let is_home f = f.kind = Dir && named (inode root) "home" = Some f.ino

let owns f =
  !who.user = 0 || f.uid = !who.user
  || (f.uid = 0 && Identity.in_group !who Identity.admin_group && not (is_home f))

let in_its_group f = f.gid = !who.user || List.mem f.gid !who.groups

let may f what =
  not !enforced
  || if !who.user = 0 then what land Fs.a_exec = 0 || f.kind = Dir || f.mode land 0o111 <> 0
  else
    let bits = if owns f then f.mode lsr 6 else if in_its_group f then f.mode lsr 3 else f.mode in
    bits land what = what

let need f what = if not (may f what) then Fs.fail Fs.denied

(* a name of directory d made, given to another file or taken away. there: the
   file it is of now; in a directory with the sticky bit only its owner's, or the
   directory's *)
let need_names ?there d =
  need d (Fs.a_write lor Fs.a_exec);
  match there with
  | Some f when !enforced && !who.user <> 0 && is_home f -> Fs.fail Fs.denied
  | Some f when !enforced && d.mode land 0o1000 <> 0 && not (owns f || owns d) -> Fs.fail Fs.not_owner
  | _ -> ()

(* a path inside the volume: its inode. A link on the way, or at the end if
   it is to be followed, is an error that says how much of the path is behind
   (as Mount.clean has it) and what the link says *)
let walk ?(into = false) names ~follow =
  let rec go above d behind = function
    | [] -> d
    | name :: rest ->
      (* (a file on the way: ENOTDIR, not ENOENT, pjdfstest) *)
      if d.kind <> Dir then Fs.fail Fs.not_dir;
      need d Fs.a_exec;
      let f = step d name in
      (* (a folder again on its own way down, on a damaged disk or one made on
         purpose: cp -r, find would go round in it for ever, so nobody goes in;
         into: who asks is about to; mynos-9rep) *)
      let above = d.ino :: above in
      if f.kind = Dir && (into || rest <> []) && name <> "." && name <> ".." && List.mem f.ino above then Fs.fail Fs.io;
      let behind = behind + String.length name + (if behind > 0 then 1 else 0) in
      if f.kind = Link && (follow || rest <> []) then Fs.fail_link behind (text_of f)
      else go above f behind rest in
  go [] (inode root) 0 names

let lookup ?(follow = true) ?into path = walk ?into (parts path) ~follow

(* its directory, and its name there *)
let parent path =
  match List.rev (parts path) with
  | [] -> Fs.fail Fs.is_dir
  | name :: above ->
    if String.length name > 255 then Fs.fail Fs.invalid;
    let d = walk ~into:true (List.rev above) ~follow:true in
    if d.kind <> Dir then Fs.fail Fs.not_dir;
    d, name

let list path =
  let l = ref [] in
  let d = lookup path ~into:true in
  if d.kind = Dir && d.ino <> root then need d Fs.a_read;      (* (the root: fsync's, of anybody) *)
  ignore (scan d (fun ino name ->
      if name <> "." && name <> ".." then begin
        let i = inode ino in
        l := (name, if i.kind = Dir then -1 else i.size) :: !l
      end;
      None));
  List.sort compare !l

(* ---- the directories changed ---- *)

(* the kind beside the name, if this disk has it there *)
let kind_byte f =
  if incompat land 0x2 = 0 then 0
  else match f.mode lsr 12 with 8 -> 1 | 4 -> 2 | 2 -> 3 | 6 -> 4 | 1 -> 5 | 12 -> 6 | 10 -> 7 | _ -> 0

let put_entry b i len f name =
  set_u32 b i f.ino;
  set_u16 b (i + 4) len;
  set_u8 b (i + 6) (String.length name);
  set_u8 b (i + 7) (kind_byte f);
  Bytes.blit_string name 0 b (i + 8) (String.length name)

(* we do not keep an index: the directory has none from now on (e2fsck -D
   makes it again), and it is said before its blocks change *)
let unindex d =
  if d.flags land 0x1000 <> 0 then (d.flags <- d.flags land lnot 0x1000; write_inode d)

(* the name on the disk at once. What it names is there already *)
let add_name d name f =
  unindex d;
  let need = room (String.length name) in
  let index = index_of d in
  let most = ref 0 in                        (* (the largest room seen in the block) *)
  let into at b =
    most := 0;
    entries_of d b (fun i _ len ino n ->
        let used = if ino = 0 then 0 else room n in
        most := max !most (len - used);
        if len - used < need then None
        else begin
          put_entry b (i + used) (len - used) f name;
          (* (the entry before is made shorter last: until then nothing
             leads to the new one. Both may be in one sector) *)
          if used > 0 then begin
            if (i + 4) / Block.sector <> (i + used) / Block.sector
            || (i + used + need - 1) / Block.sector <> (i + 4) / Block.sector then write_blocks at b;
            set_u16 b (i + 4) used
          end;
          write_blocks at b;
          Some ()
        end) in
  or_no_index d (fun () ->
      let put = match index with
        | None -> blocks_of d into
        | Some x ->
          let rec go n =
            if n = Array.length x.blocks then None
            else if x.room.(n) < need then go (n + 1)
            else
              let at = x.blocks.(n) in
              match into at (read_blocks at 1) with
              | Some () -> Hashtbl.replace x.places name (at, f.ino); Some ()
              | None -> x.room.(n) <- !most; go (n + 1) in
          go 0 in
      match put with
      | Some () -> ()
      | None ->
        let at, _ = block_for d (d.size / block_size) in
        let b = Bytes.make block_size '\000' in
        put_entry b 0 block_size f name;
        flush_bitmaps ();
        write_blocks at b;
        write_tables ();
        d.size <- d.size + block_size;
        write_inode d;
        Option.iter (fun x ->
            Hashtbl.replace x.places name (at, f.ino);
            x.blocks <- Array.append x.blocks [| at |];
            x.room <- Array.append x.room [| block_size - need |];
            x.bytes <- d.size;
            fit d) index);
  check_index d;
  remember d name f.ino;
  touch d

(* f where the entry is: its bytes' block, its place, the one before, its
   length; then what the index has of it from now on (None: it is gone) *)
let at_name d name f now =
  let here at b = entries_of d b (fun i before len ino n ->
      if ino <> 0 && n = String.length name && Bytes.sub_string b (i + 8) n = name then Some (at, b, i, before, len) else None) in
  let index = index_of d in
  let found = match index with
    | None -> blocks_of d here
    | Some x -> Option.bind (Hashtbl.find_opt x.places name) (fun (at, _) -> here at (read_blocks at 1)) in
  match found with
  | None -> Fs.fail Fs.not_found
  | Some (at, b, i, before, len) ->
    or_no_index d (fun () ->
        f b i before len;
        write_blocks at b;
        Option.iter (fun x -> match now with
            | Some ino -> Hashtbl.replace x.places name (at, ino)
            | None -> Hashtbl.remove x.places name; x.room.(place_of x at) <- block_size) index);
    check_index d

let take_name d name =
  unindex d;
  at_name d name (fun b i before len ->
      if before >= 0 then set_u16 b (before + 4) (u16 b (before + 4) + len) else set_u32 b i 0) None;
  Hashtbl.remove names (d.ino, name);
  touch d

(* the name is another file's from now on: one sector written, it is the old
   one's or the new one's *)
let give_name d name f =
  at_name d name (fun b i _ _ -> set_u32 b i f.ino; set_u8 b (i + 7) (kind_byte f)) (Some f.ino);
  remember d name f.ino;
  touch d

(* files without a name that somebody has open: theirs till the last closes *)
let nameless : inode list ref = ref []

let one_link_less f =
  f.links <- (if f.kind = Dir then 0 else max 0 (f.links - 1));
  if f.links > 0 then dated f
  else if !is_open f then begin
    (* (deleted, on the disk: a cut leaves its blocks marked, nothing more) *)
    nameless := f :: !nameless;
    write_inode ~deleted:true f
  end else destroy f

(* whose a file made now in d is: who asks for it. One that the system makes in a
   user's home is that user's: maker, by the request's name (made_by). One that an
   administrator could not make there but as such is the system's, or the next
   administrator could not change it. A directory with the setgid bit gives its
   group, and the bit to a directory *)
let maker = ref 0
let converting = ref false                    (* (a disk of before, below) *)
let owner_in d =
  let u = !maker in
  if (!enforced || !converting) && u <> 0 && !who.user = u && d.uid = 0 && d.uid <> u
     && (if in_its_group d then d.mode lsr 3 else d.mode) land 3 <> 3 then 0 else u

let make ?(text = "") d name mode =
  if name = "" || name = "." || name = ".." then Fs.fail Fs.invalid;
  let dir = mode lsr 12 = 4 in
  if dir && d.links >= 32000 then Fs.fail Fs.no_space;
  let ino = take_inode d.ino dir in
  let uid = owner_in d in
  let gid = if d.mode land 0o2000 <> 0 then d.gid else uid in
  let mode = if dir then mode lor (d.mode land 0o2000) else mode in
  let f = { ino; uid; gid; kind = (match mode lsr 12 with 4 -> Dir | 10 -> Link | _ -> File); mode; blocks = Bytes.make 60 '\000'; acl = 0; size = 0;
            links = (if dir then 2 else 1); used = 0; flags = 0; mtime = None; ctime = None; last = 0; locks = [];
            held = Fsguard.not_held () } in
  (try
     if dir then begin
       let at, _ = block_for f 0 in
       let b = Bytes.make block_size '\000' in
       put_entry b 0 12 f ".";
       put_entry b 12 (block_size - 12) d "..";
       flush_bitmaps ();
       write_blocks at b;
       f.size <- block_size
     end else begin
       let n = String.length text in
       if n >= 60 then begin
         let at, _ = block_for f 0 in
         let b = Bytes.make block_size '\000' in
         Bytes.blit_string text 0 b 0 n;
         flush_bitmaps ();
         write_blocks at b
       end else (Bytes.blit_string text 0 f.blocks 0 n; flush_bitmaps ());
       f.size <- n
     end;
     Hashtbl.remove changed ino;
     write_inode ~fresh:true f;
     Hashtbl.replace inodes ino f;
     add_name d name f
   with e -> f.links <- 0; destroy f; raise e);
  if dir then (d.links <- d.links + 1; write_dated d);
  f

let empty f = scan f (fun _ n -> if n = "." || n = ".." then None else Some ()) = None

(* a folder that goes: what is remembered of the names in it *)
let forget_names f = drop_index f; Hashtbl.filter_map_inplace (fun (i, _) x -> if i = f.ino then None else Some x) names

let remove path ~want_dir =
  let d, name = parent path in
  let f = step d name in
  if want_dir && f.kind <> Dir then Fs.fail Fs.not_dir;
  if not want_dir && f.kind = Dir then Fs.fail Fs.is_dir;
  need_names d ~there:f;
  if want_dir && not (empty f) then Fs.fail Fs.not_empty;
  changing ();
  take_name d name;
  one_link_less f;
  if want_dir then begin
    forget_names f;
    d.links <- max 2 (d.links - 1);
    write_inode d
  end

let link path target =
  let f = lookup path ~follow:false in
  if f.kind = Dir then Fs.fail Fs.not_owner;             (* (EPERM) *)
  let d, name = parent target in
  if named d name <> None then Fs.fail Fs.exists;
  need_names d;
  if f.links >= 32000 then Fs.fail Fs.no_space;
  changing ();
  (* (counted first: a count too high keeps a file too long, one too low
     frees it with a name) *)
  f.links <- f.links + 1;
  write_dated f;
  match add_name d name f with
  | () -> ()
  | exception e -> f.links <- f.links - 1; write_inode f; raise e

let symlink text path =
  if text = "" || String.length text >= block_size || String.contains text '\000' then Fs.fail Fs.invalid;
  let d, name = parent path in
  if named d name <> None then Fs.fail Fs.exists;
  need_names d;
  changing ();
  ignore (make d name 0o120777 ~text)

let rename path target =
  let d, name = parent path and d2, name2 = parent target in
  let f = step d name in
  let there = match named d2 name2 with Some ino -> Some (inode ino) | None -> None in
  match there with
  | Some t when t == f -> ()                (* (itself, or another name of it: POSIX) *)
  | _ ->
    need_names d ~there:f;
    need_names d2 ?there;
    if f.kind = Dir && d != d2 then need f Fs.a_write;        (* (its ".." changes) *)
    (* a directory inside itself, at any depth: nothing would lead to it *)
    if f.kind = Dir then begin
      ignore (lookup path ~into:true ~follow:false);
      let rec above d n =
        if d == f || n > 1000 then Fs.fail Fs.invalid;
        if d.ino <> root then above (step d "..") (n + 1) in
      above d2 0
    end;
    (* (a directory in the place of an empty one, which goes: POSIX) *)
    (match there with
     | Some t when t.kind = Dir && f.kind = Dir -> if not (empty t) then Fs.fail Fs.not_empty
     | Some t when t.kind = Dir -> Fs.fail Fs.is_dir
     | Some _ when f.kind = Dir -> Fs.fail Fs.not_dir
     | _ -> ());
    changing ();
    (* the new name first: two for a moment, never none *)
    (match there with Some _ -> give_name d2 name2 f | None -> add_name d2 name2 f);
    take_name d name;
    if f.kind = Dir && d != d2 then begin
      at_name f ".." (fun b i _ _ -> set_u32 b i d2.ino) (Some d2.ino);
      remember f ".." d2.ino;
      d2.links <- d2.links + 1; write_inode d2;
      d.links <- max 2 (d.links - 1); write_inode d
    end;
    dated f;
    Option.iter one_link_less there;
    match there with
    | Some t when t.kind = Dir -> forget_names t; d2.links <- max 2 (d2.links - 1); write_inode d2      (* (its "..") *)
    | _ -> ()

(* ---- the service: fs/1 ---- *)

type desc = {
  client : int;
  file : inode;
  pos : int ref;                            (* one for those a fork shares *)
  writes : bool;
  reads : bool;
  append : bool;
  look : bool;                              (* Fs.o_look *)
  mapped : bool;                            (* Fs.o_mapped *)
  lender : int;                             (* the pager's: who lent it *)
  mutable holds : bool;                     (* the pager's: the file mapped *)
}

let descs : (int, desc) Hashtbl.t = Hashtbl.create 16
(* a descriptor's number: below Fs.pipe_fd, from where libmynos takes one for
   a pipe's; the numbers go round, those in use passed over. (They only grew:
   after 100,000 files opened no program could seek in one, nor a shared
   program start, until the next boot; mynos-7wqy.51.) They begin 200 below
   the end, so that every boot goes round *)
let next_fd = ref (Fs.pipe_fd - 200)
let rec new_fd () =
  let n = !next_fd in
  next_fd := if n + 1 >= Fs.pipe_fd then 3 else n + 1;
  if Hashtbl.mem descs n then new_fd () else n

let alive pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive | None -> false | exception Mynos.Error _ -> false

let () = is_open := fun f -> Hashtbl.fold (fun _ d yes -> yes || d.file == f) descs false

(* the files without a name that nobody has any more *)
let drop_nameless () =
  let keep, gone = List.partition !is_open !nameless in
  nameless := keep;
  List.iter destroy gone

(* the descriptors of programs that ended without closing them *)
let sweep () =
  let dead = Hashtbl.fold (fun n d l -> if alive d.client then l else (n, d) :: l) descs [] in
  List.iter (fun (n, d) -> Hashtbl.remove descs n; if d.holds then Fsguard.let_go d.file.held d.client) dead;
  drop_nameless ()

let new_desc d =
  if Hashtbl.length descs >= 256 then sweep ();
  let n = new_fd () in
  Hashtbl.replace descs n d;
  n

let owned me fd = match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d when d.client <> me -> Fs.fail Fs.denied
  | Some d -> d

let lock_alive = function
  | Fslock.Process p -> alive p
  | Fslock.Opened pos -> Hashtbl.fold (fun _ d yes -> yes || (d.pos == pos && alive d.client)) descs false

let close me fd d =
  Hashtbl.remove descs fd;
  if d.holds then Fsguard.let_go d.file.held me;
  if d.file.locks <> [] then begin
    if not d.look then d.file.locks <- Fslock.drop d.file.locks (Fslock.Process me);
    if not (lock_alive (Fslock.Opened d.pos)) then d.file.locks <- Fslock.drop d.file.locks (Fslock.Opened d.pos)
  end;
  (* (sweep: a child that ended had them too) *)
  if !nameless <> [] then sweep ()

(* a file that processes share in their memory: the pager reads and writes it
   for who knows (doc/decisions/pager.md) *)
let elsewhere d = if d.mapped && Fsguard.held d.file.held then Fs.fail Fs.mapped

let open_ me name flags =
  let has bit = flags land bit <> 0 in
  let writes = has Fs.o_write in
  if not writable && (writes || has Fs.o_creat || has Fs.o_trunc) then Fs.fail Fs.read_only;
  let f =
    match lookup name with
    | f ->
      (match f.kind with
       | Dir -> Fs.fail Fs.is_dir
       | Link | Other -> Fs.fail Fs.invalid
       | File -> ());
      if has Fs.o_creat && has Fs.o_excl then Fs.fail Fs.exists;
      need f ((if has Fs.o_noread then 0 else Fs.a_read) lor (if writes || has Fs.o_trunc then Fs.a_write else 0));
      f
    | exception Failure m when has Fs.o_creat && Fs.error_of m = Fs.not_found ->
      let d, name = parent name in          (* (its directory must be there) *)
      need_names d;
      changing ();
      make d name (0o100000 lor Fs.new_mode flags) in
  if f.size = max_int then begin
    say "%s: %s is too large for this machine" device name;
    Fs.fail Fs.invalid
  end;
  if writes && has Fs.o_trunc && f.size > 0 then begin
    if has Fs.o_mapped && Fsguard.held f.held then Fs.fail Fs.mapped;
    changing ();
    truncate f 0
  end;
  new_desc { client = me; file = f; pos = ref 0; writes; reads = not (has Fs.o_noread); append = has Fs.o_append; look = has Fs.o_look;
             mapped = has Fs.o_mapped; lender = 0; holds = false }

(* once a second (ticker): what waits is written; after two quiet seconds the
   disk says that it is clean *)
let say_clean () =
  if !in_use && not !stopped && not (owing ()) && !nameless = [] then begin
    in_use := false;
    write_super ()
  end
let tick () =
  if !nameless <> [] then sweep ();
  sync ();
  if Mynos.uptime () -. !last_change > 2. then say_clean ()

(* Finish, init's when the power is about to go (its power_off): there are no
   two quiet seconds then, the shell has just written its history. Written,
   clean, and read only from here: logd writes the services' lines every
   second, and did it after this one time in five, soon after a start
   (mynos-8byl.4) *)
let init = 1
let the_end () =
  say_clean ();
  if not !in_use then ended_until := Mynos.uptime () +. 30.

let self = Mynos.getpid ()

let homes = Homes.make ~service:service_name ~read:(fun () ->
    match as_system (fun () -> lookup "etc/users") with
    | f when f.kind = File -> Some (Bytes.to_string (read_at f 0 (min f.size 65536)))
    | _ -> None
    | exception Failure _ -> None)

(* the disk's own word that its modes and owners are true: a file of the system's
   (tools/ext2-disk.py writes it). Read once, at the start *)
let mark = "etc/permissions"
let () =
  if system then
    match lookup mark with
    | f when f.kind = File && f.uid = 0 -> enforced := true; say "%s: its modes and owners are enforced" device
    | _ | exception Failure _ -> converting := writable

(* A disk of before (all of it user 1000's, nobody held to it): made so once, while
   it is used, a folder at a time between the requests; until it is done the homes
   are held to Homes, as before. What is 1000's in /etc, /var and /usr/local is the
   system's; the homes are their users', private; /home/shared its group's. The mark
   is written last: a power cut before it, and the next start does it all again,
   which changes nothing twice *)
let to_convert : string Queue.t = Queue.create ()

let change f ?(mode = f.mode land 0xFFF) uid gid =
  if (mode, uid, gid) <> (f.mode land 0xFFF, f.uid, f.gid) then begin
    changing ();
    set f { Fs.no_change with to_mode = mode; to_uid = uid; to_gid = gid }
  end

let convert_begins () =
  say "%s: a disk of before: its owners and modes put in order, once" device;
  let r = inode root in
  change r ~mode:0o755 0 0;
  List.iter (fun n -> match named r n with
      | Some i when (inode i).kind = Dir -> Queue.add n to_convert
      | _ -> ()) [ "home"; "etc"; "var"; "local" ]

let converted = ref 0
let convert_one path f =
  incr converted;
  let system_s v = if v = 1000 then 0 else v in
  match String.split_on_char '/' path with
  | [ "home" ] -> change f ~mode:0o755 0 0
  | [ "home"; h ] when f.kind = Dir ->
    let n = Homes.owner homes path in
    if h = "shared" then change f ~mode:0o2770 0 Identity.shared_group
    else if n > 0 then change f ~mode:0o700 n n
  | "home" :: "shared" :: _ ->
    (* (all of its group changed all of it) *)
    let m = f.mode land 0xFFF in
    if f.kind <> Link then change f ~mode:(m lor ((m lsr 3) land 0o070) lor (if f.kind = Dir then 0o2000 else 0)) f.uid Identity.shared_group
  | "home" :: h :: _ ->
    (* (a home filled from outside, tools/ext2-disk.py's: all of it 1000's) *)
    let n = Homes.owner homes ("home/" ^ h) in
    if n > 0 && f.uid = 1000 && n <> 1000 then change f n n
  | _ -> change f (system_s f.uid) (system_s f.gid)

let convert_step () =
  match Queue.take_opt to_convert with
  | Some path -> begin
    (* (looked up now: it may be gone, or another, since it was listed) *)
    match lookup ~follow:false path with
    | exception Failure _ -> ()
    | d when d.kind <> Dir -> ()
    | d ->
      convert_one path d;
      let l = ref [] in
      ignore (scan d (fun i n -> if n <> "." && n <> ".." then l := (n, i) :: !l; None));
      List.iter (fun (n, i) ->
          let f = inode i and path = path ^ "/" ^ n in
          if f.kind <> Dir then convert_one path f
          (* (the first user's home is as it was) *)
          else if not (String.starts_with ~prefix:"home/" path && Homes.owner homes path = 1000) then Queue.add path to_convert
          else convert_one path f) !l
    end
  | None -> begin
    (* all of it on the disk, then the mark *)
    sync ();
    if Sectors.owes sectors = 0 then begin
      maker := 0;
      let d = lookup "etc" in
      (match named d "permissions" with
       | Some i -> let f = inode i in take_name d "permissions"; one_link_less f
       | None -> ());
      let f = make d "permissions" 0o100644 in
      ignore (write_at f 0 "The modes and owners of this disk are enforced (doc/decisions/users.md, step 5).\n");
      Hashtbl.replace changed f.ino f;
      sync ();
      converting := false;
      enforced := true;
      say "%s: done: %d files and folders seen; its modes and owners are enforced" device !converted
    end end

let made_by (type a) (r : a Fs.request) =
  let by name =
    let u = !who.user in
    maker := if u > 0 then u else if system then Homes.owner homes name else 0 in
  match r with
  | Fs.Open (name, flags) when flags land Fs.o_creat <> 0 -> by name
  | Fs.Mkdir name | Fs.Symlink (_, name) -> by name
  | _ -> ()

(* a change of a file's mode, owner, dates: what the caller may of it, as it is
   done *)
let may_set f (c : Fs.change) =
  let root = !who.user = 0 in
  if not root then begin
    if c.to_uid >= 0 && c.to_uid <> f.uid then Fs.fail Fs.not_owner;
    if (c.to_mode >= 0 || c.to_uid >= 0 || c.to_gid >= 0) && not (owns f) then Fs.fail Fs.not_owner;
    if c.to_gid >= 0 && c.to_gid <> f.gid && c.to_gid <> !who.user && not (List.mem c.to_gid !who.groups) then
      Fs.fail Fs.not_owner;
    (* (now, both: who may write it; other dates: the owner) *)
    if (c.to_atime <> -1. || c.to_mtime <> -1.) && not (owns f) then
      if c.to_atime = -2. && c.to_mtime = -2. then need f Fs.a_write else Fs.fail Fs.not_owner
  end;
  (* the bits that would lend the owner's or the group's rights: not kept with
     another owner, nor given with a group one is not in. (They lend nothing
     here; the disk may be opened elsewhere) *)
  let mode = if c.to_mode >= 0 then c.to_mode else f.mode land 0xFFF in
  let mode = if (c.to_uid >= 0 || c.to_gid >= 0) && c.to_mode < 0 && f.kind = File && not root then mode land lnot 0o6000 else mode in
  let mode = if c.to_mode >= 0 && not root && f.kind = File && not (in_its_group f) then mode land lnot 0o2000 else mode in
  if mode = f.mode land 0xFFF && c.to_mode < 0 then c else { c with to_mode = mode }

(* the drive ejected, as fatfs's *)
let ended : [ `No | `Waits | `Ejected ] ref = ref `No

let eject caller =
  if system || not (Drives.may_eject caller ~service:service_name) then Fs.fail Fs.denied;
  Drives.not_busy (Hashtbl.fold (fun _ d l ->
      if d.client = Fsguard.pager () then (if d.holds then d.lender :: l else l)
      else if alive d.client then d.client :: l else l) descs []);
  sweep ();
  sync ();
  say_clean ();
  if Sectors.owes sectors > 0 then Fs.fail Fs.io;
  ended := if Drives.let_go ~eject:(not (Drives.from_disks caller)) ~say:(say "%s") ~at:("/mnt/" ^ device) device then `Ejected else `Waits

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (r : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    if !ended <> `No then failwith "not_found: the drive was ejected";
    who := Identity.of_pid me;
    (* (asked by a program of the system's for another process: as if it asked) *)
    let caller = match r with
      | Fs.Access (_, _, pid) when pid <> 0 ->
        if !who.user <> 0 then Fs.fail Fs.denied;
        who := Identity.of_pid pid; { caller with pid }
      | _ -> caller in
    Fsguard.guard caller ~service:service_name r;
    if system then (Fsguard.secrets caller ~service:service_name r; if not !enforced then Homes.guard homes !who r);
    made_by r;
    let on_disk () = Fs.fail Fs.read_only in
    let writable = writable && not !stopped in
    began := false;
    let answer : a = try
      (match r with
       | Fs.Read _ | Fs.Write _ | Fs.Seek _ | Fs.Ready _ | Fs.Wait _ | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
       | Fs.Lend _ | Fs.Lent _ | Fs.Stat _ | Fs.Fstat _ | Fs.Readlink _ | Fs.Access _ -> ()
       | _ -> sync ());
      match r with
      | Fs.Open (name, flags) -> open_ me name flags
      | Fs.Close fd -> close me fd (owned me fd)
      | Fs.Read (fd, max) ->
        let d = owned me fd in
        if not d.reads then Fs.fail Fs.denied;
        elsewhere d;
        let n = Stdlib.max 0 (min (min max Fs.io_max) (d.file.size - !(d.pos))) in
        let s = if n = 0 then "" else Bytes.unsafe_to_string (read_at d.file !(d.pos) n) in
        d.pos := !(d.pos) + n;
        s
      | Fs.Write (fd, data) ->
        let d = owned me fd in
        if not d.writes then Fs.fail Fs.denied;
        elsewhere d;
        if data = "" then 0
        else begin
          changing ();
          if d.append then d.pos := d.file.size;
          let n = write_at d.file !(d.pos) data in
          d.pos := !(d.pos) + n;
          if Mynos.uptime () -. !last_sync >= 1. then sync ();
          n
        end
      | Fs.Seek (fd, offset, whence) ->
        let d = owned me fd in
        let base = match whence with
          | 0 -> 0 | 1 -> !(d.pos) | 2 -> d.file.size | _ -> Fs.fail Fs.invalid in
        if base + offset < 0 then Fs.fail Fs.invalid;
        d.pos := base + offset;
        !(d.pos)
      | Fs.List name ->
        if me = self then begin
          tick ();
          if !converting then as_system (fun () ->
              if !converted = 0 && Queue.is_empty to_convert then convert_begins ();
              changing ();
              (* (a twentieth of a second at most: who waits is served) *)
              let t = Mynos.uptime () in
              while !converting && Mynos.uptime () < t +. 0.05 do convert_step () done)
        end;
        list name
      | Fs.Finish -> if me <> init then eject caller else the_end ()
      | Fs.Space ->
        if !nameless <> [] then sweep ();
        let kb n = n * (block_size / 1024) in
        (kb blocks_count, if writable then kb !free_blocks else 0)
      | Fs.Ready fd ->
        let d = owned me fd in
        (if d.reads then Fs.can_read else 0) + (if d.writes then Fs.can_write else 0)
      | Fs.Wait _ -> Fs.fail Fs.invalid                   (* (tmpfs's pipes') *)
      | Fs.Share (fd, own) ->
        let d = owned me fd in
        new_desc { d with holds = false; pos = if own then ref !(d.pos) else d.pos }
      | Fs.Take (fd, pid) ->
        (match Hashtbl.find_opt descs fd with
         | None -> Fs.fail Fs.not_open
         | Some d -> Hashtbl.replace descs fd { d with client = Fsguard.heir ~fd ~caller:me ~owner:d.client pid })
      | Fs.Lock (fd, how, bytes) ->
        let d = owned me fd in
        let locks, reply = Fslock.ask d.file.locks ~alive:lock_alive ~pid:me ~opened:d.pos how bytes in
        Option.iter (fun l -> d.file.locks <- l) locks;
        reply
      | Fs.Identity fd ->
        let d = owned me fd in
        elsewhere d;
        (match Hashtbl.find_opt idents d.file.ino with
         | Some i -> i
         | None -> let i = (new_number (), new_number ()) in Hashtbl.replace idents d.file.ino i; i)
      | Fs.Lend fd ->
        let d = owned me fd in
        (* (one that only writes too: a write to a file that is mapped goes by the pager,
           which asks Ready whether its program may read, and gives it nothing if not) *)
        (match Fsguard.pager () with
         | -1 -> Fs.fail Fs.invalid
         | client -> new_desc { d with client; lender = me; mapped = false; append = false; look = true; holds = false;
                                       pos = ref 0 })
      | Fs.Lent (fd, hold) ->
        let d = owned me fd in
        if me <> Fsguard.pager () then Fs.fail Fs.denied;
        if hold && not d.holds then (d.holds <- true; Fsguard.hold d.file.held me);
        (d.lender, d.writes)
      | Fs.Truncate (fd, size) ->
        let d = owned me fd in
        if not d.writes then Fs.fail Fs.denied;
        elsewhere d;
        changing ();
        truncate d.file size
      | Fs.Remove name -> if writable then remove name ~want_dir:false else on_disk ()
      | Fs.Rmdir name -> if writable then remove name ~want_dir:true else on_disk ()
      | Fs.Mkdir name ->
        if not writable then on_disk ();
        let d, last = parent name in
        if named d last <> None then Fs.fail Fs.exists;
        need_names d;
        changing ();
        ignore (make d last 0o040755)
      | Fs.Rename (name, target) -> if writable then rename name target else on_disk ()
      | Fs.Stat (name, follow) -> info (lookup name ~follow)
      | Fs.Fstat fd -> info (owned me fd).file
      | Fs.Access (name, what, _) ->
        let f = lookup name in
        if what land Fs.a_write <> 0 && not writable then on_disk ();
        need f what
      | Fs.Set ((fd, name, follow), change) ->
        let f =
          if fd >= 0 then begin
            let d = owned me fd in
            Fsguard.may_set caller ~service:service_name ~writable:d.writes;
            d.file
          end else lookup name ~follow in
        if not writable then on_disk ();
        let change = if !enforced then may_set f change else change in
        changing ();
        set f change
      | Fs.Link (name, target) -> if writable then link name target else on_disk ()
      | Fs.Symlink (text, name) -> if writable then symlink text name else on_disk ()
      | Fs.Readlink name ->
        let f = lookup name ~follow:false in
        if f.kind = Link then text_of f else Fs.fail Fs.invalid
    with
    | Broken what -> say "%s: %s" device what; Fs.fail Fs.invalid
    | Too_large -> say "%s: a number too large for this machine" device; Fs.fail Fs.invalid
    | Io what ->
      (* (a read that fails while something changes leaves it half done too) *)
      if !began then stop what else say "%s: %s" device what;
      Fs.fail Fs.io
    | Refused what -> say "%s: a file's data not taken (%s)" device what; Fs.fail Fs.io in
    (* (who changes something, closes it, or asks that it is on the disk
       (libmynos's fsync: the root listed as "/") is told) *)
    if Sectors.owes sectors > 0
    && (ignore (owing ()); match r with Fs.Open _ -> false | Fs.Close _ | Fs.List "/" -> true | _ -> !began) then Fs.fail Fs.io;
    answer }

(* a request to ourselves, once a second while there is something to write or
   to say *)
let ticker () =
  let client = ref None in
  while true do
    Mynos.sleep (if !converting then 0.02 else 1.);
    if !converting || pending () || !in_use || !nameless <> [] || Sectors.owes sectors > 0 then
      try
        let c = match !client with Some c -> c | None -> let c = Fs.connect service_name in client := Some c; c in
        ignore (Fs.call c (Fs.List "/"))
      with _ -> client := None
  done

(* mounted once its name is registered; unmounted, and ended, when the drive
   is gone (a USB stick's) *)
(* the FAT partition beside the system's (the boot files of a Pi, a PC): a
   fatfs for it, at /boot, started again if it breaks. True once it is there *)
let boot_partition () =
  Drives.has_fat dev && begin
    (* (there already: this ext2fs was started again) *)
    if not (Drives.registered "fatfs-boot") then ignore (Thread.create (fun () ->
        let rec run n =
          match Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/sbin/fatfs.byte"; device; "boot" |]) with
          | Mynos.Exited 0 -> ()
          | _ when n > 0 -> Mynos.sleep 1.; run (n - 1)
          | _ | exception _ -> say "%s: no /boot" device in
        run 5) ());
    let there () = match Mount.call Mount.List with
      | l -> List.exists (fun (e : Mount.entry) -> e.path = "/boot" || e.path = "boot") l | exception _ -> false in
    let rec wait n = there () || (n > 0 && (Mynos.sleep 0.05; wait (n - 1))) in
    wait 100
  end

let mount_and_watch () =
  let log = say "%s" in
  if system then begin
    (* (/boot first: who waits for the disk finds both) *)
    ignore (boot_partition ());
    Drives.mount ~say:log "/mnt/disk0" service_name ~ro:(not writable);
    Drives.watch ~say:log ~taken:device
  end;
  let at = "/mnt/" ^ device in
  Drives.mount ~say:log at service_name ~ro:(not writable);
  if String.length device > 3 && String.sub device 0 3 = "usb" then begin
    let rec gone n =
      n = 0 || match Block.read dev 0 1 with _ -> false | exception _ -> Mynos.sleep 0.5; gone (n - 1) in
    while not (!ended = `Ejected || gone 3) do Mynos.sleep 2. done;
    if !ended = `No then begin
      (try Mount.call (Mount.Umount at) with _ -> ());
      say "%s gone: %s unmounted" device at
    end;
    Mynos.sleep 0.2;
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
  if writable then ignore (Thread.create ticker ());
  Fs.serve service_name handle
