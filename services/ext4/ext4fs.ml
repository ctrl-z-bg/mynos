(* ext4fs: the ext4 file system of a drive, read only, a service in OCaml
   speaking fs/1, as ntfsfs (doc/decisions/ext4.md, mynos-e35k.14): a Linux
   machine's external disks. ext3's too, when ext2fs cannot have them.
     ext4fs.byte DEVICE   the ext4 volume of that block service, as the service
   ext4-DEVICE, mounted at /mnt/DEVICE, read only, while the drive is there
   (started by Drives.watch). Nothing is ever written to the drive.

   Written from the format's documentation (the kernel's "ext4 Data Structures
   and Algorithms"), not from an implementation.

   On the disk: ext2's groups, inodes and folders (services/ext2/ext2fs.ml
   tells them), which ext2fs reads and writes, and more that it does not know:
   - a file's blocks as a tree of extents (so many blocks from there), not a
     number for each; one that is small in the inode itself;
   - block numbers of 48 bits, the groups' table in pieces over the disk;
   - a journal: what changes in the file system's own blocks is written there
     first, a transaction at a time, and in its place later. A drive pulled out
     has its last changes only there. Linux copies them in their places when it
     mounts; here they are only looked up: a block that the journal has is read
     from the journal (Journal, below).

   Here is the format; what is asked of the service, in Readonly. All that the
   disk says is checked before it is used. *)

open Readonly

let set_u16 = Bytes.set_uint16_le
let wide high b lo = if high = 0 then u32 b lo else if Sys.int_size < 63 then raise Too_large else u32 b lo lor (high lsl 32)

(* ---- the volume ---- *)

let base = match Drives.ext4_start dev with
  | Some n -> n | None -> give_up "no ext4 volume"
let sectors = Sectors.make dev ~base
let on_disk = Sectors.read sectors 2 2                 (* (the superblock: what the journal has of it is read below) *)

let field i = try u32 on_disk i with Too_large -> give_up "too large for this machine"
let revision = field 76
let features i = if revision = 0 then 0l else Bytes.get_int32_le on_disk i
let has word bit = Int32.logand word bit <> 0l
let compat = features 92 and incompat = features 96 and ro_compat = features 100

(* (what is only for who writes, in ro_compat, is not looked at) *)
let () =
  let known = 0x3E7D6l in          (* file types, a journal to replay, meta_bg, extents, 64bit, MMP, flex_bg, large xattrs' inodes,
                                      the checksums' seed, large folders, data in the inode, encryption, folders without capitals *)
  let unknown = Int32.logand incompat (Int32.lognot known) in
  if unknown <> 0l then give_up "it has what this program does not know (0x%lx)" unknown

let log_block = field 24
let () = if log_block > 6 then give_up "blocks of a size that ext4 has not"
let block_size = 1024 lsl log_block
let per = block_size / Block.sector
let first_data_block = field 20
let blocks_per_group = field 32 and inodes_per_group = field 40
let inodes_count = field 0
let wide_groups = has incompat 0x80l
let blocks_count = try wide (if wide_groups then field 336 else 0) on_disk 4 with Too_large -> give_up "too large for this machine"
let inode_size = if revision = 0 then 128 else u16 on_disk 88
let descriptor = if wide_groups then u16 on_disk 254 else 32

let groups =
  if blocks_per_group = 0 || inodes_per_group = 0 || blocks_per_group > 1 lsl 29 || inodes_per_group > 8 * block_size
     || not (is_power inode_size) || inode_size < 128 || inode_size > block_size
     || not (is_power descriptor) || descriptor < 32 || descriptor > block_size
     || first_data_block > 1 || blocks_count <= first_data_block then give_up "a superblock that makes no sense";
  if blocks_count > (Block.sectors dev - base) / per then give_up "a file system larger than its disk";
  let n = (blocks_count - first_data_block + blocks_per_group - 1) / blocks_per_group in
  if (inodes_count + inodes_per_group - 1) / inodes_per_group > n then give_up "a superblock that makes no sense";
  n

(* ---- the blocks: the journal's first ---- *)

let in_journal : (int, int * bool) Hashtbl.t = Hashtbl.create 64      (* block -> where the journal has it; its first bytes changed *)

let raw b n =
  if b < 0 || n < 1 || n > blocks_count || b > blocks_count - n then broken "block %d (%d of them), out of the disk" b n;
  Sectors.read sectors (b * per) (n * per)

let blocks b n =
  let d = raw b n in
  if Hashtbl.length in_journal > 0 then
    for i = 0 to n - 1 do
      match Hashtbl.find_opt in_journal (b + i) with
      | Some (at, escaped) ->
        Bytes.blit (raw at 1) 0 d (i * block_size) block_size;
        if escaped then Bytes.set_int32_be d (i * block_size) 0xC03B3998l
      | None -> ()
    done;
  d

(* ---- the groups' table ---- *)

(* does this group begin with a copy of the superblock *)
let has_super g =
  let rec power_of n p = p = g || (p < g && power_of n (p * n)) in
  if g = 0 then true
  else if has compat 0x200l then g = field 588 || g = field 592
  else not (has ro_compat 1l) || g = 1 || power_of 3 3 || power_of 5 5 || power_of 7 7

let table : (int, Bytes.t) Hashtbl.t = Hashtbl.create 16
let inode_table g =
  let each = block_size / descriptor in
  let i = g / each in
  let b = match Hashtbl.find_opt table i with
    | Some b -> b
    | None ->
      let at =
        if not (has incompat 0x10l) || i < field 260 then first_data_block + 1 + i
        else first_data_block + i * each * blocks_per_group + (if has_super (i * each) then 1 else 0) in
      let b = blocks at 1 in
      if Hashtbl.length table > 1024 then Hashtbl.reset table;
      Hashtbl.replace table i b;
      b in
  let o = g mod each * descriptor in
  wide (if descriptor >= 64 then u32 b (o + 40) else 0) b (o + 8)

(* ---- the inodes ---- *)

type inode = {
  ino : int;
  mode : int;
  flags : int32;
  length : int;                 (* max_int: more than this machine counts *)
  raw : Bytes.t;                (* all of it *)
  mutable link : string option; (* what it says, once read *)
}

let f_index_extents = 0x80000l and f_inside = 0x10000000l and f_encrypted = 0x800l and f_compressed = 0x4l

let load_inode ino =
  if ino < 1 || ino > inodes_count then broken "inode %d of %d" ino inodes_count;
  let g = (ino - 1) / inodes_per_group and at = (ino - 1) mod inodes_per_group * inode_size in
  let b = blocks (inode_table g + at / block_size) 1 in
  let raw = Bytes.sub b (at mod block_size) inode_size in
  let mode = u16 raw 0 in
  if mode = 0 || u16 raw 26 = 0 then broken "inode %d: of no file" ino;
  let length =
    try
      (* (the upper half: a file's; a folder's only where they may be that large) *)
      if mode lsr 12 = 8 || has incompat 0x4000l then wide (u32 raw 108) raw 4 else u32 raw 4
    with Too_large -> max_int in
  { ino; mode; flags = Bytes.get_int32_le raw 32; length; raw; link = None }

let inodes : (int, inode) Hashtbl.t = Hashtbl.create 64
let inode n = match Hashtbl.find_opt inodes n with
  | Some f -> f
  | None ->
    let f = load_inode n in
    if Hashtbl.length inodes >= 512 then Hashtbl.reset inodes;
    Hashtbl.replace inodes n f;
    f

(* ---- where a file's blocks are ---- *)

(* block i of the file: where on the disk (-1: nowhere, zeros), and how many
   follow there, itself counted *)
let extents get f i =
  (* (the tree's node: in the inode, or a block; the last entry not after i) *)
  let rec node b o room depth =
    if u16 b o <> 0xF30A then broken "inode %d: its tree of extents" f.ino;
    let n = u16 b (o + 2) and d = u16 b (o + 6) in
    if n > room || d > 5 || (depth >= 0 && d <> depth) then broken "inode %d: its tree of extents" f.ino;
    (* (numbers of 32 bits: more than an int of an i386, where no file is so long) *)
    let first k = try u32 b (o + 12 * (k + 1)) with Too_large -> max_int in
    let rec find lo hi = if lo >= hi then lo else let m = (lo + hi + 1) / 2 in if first m <= i then find m hi else find lo (m - 1) in
    let next k = if k + 1 < n then first (k + 1) else max_int in
    if n = 0 then -1, max_int
    else if first 0 > i then -1, first 0 - i
    else begin
      let k = find 0 (n - 1) in
      let e = o + 12 * (k + 1) in
      let after = next k - i in
      if after <= 0 then broken "inode %d: its extents are not in order" f.ino;
      if d > 0 then begin
        let c, follow = node (get (wide (u16 b (e + 8)) b (e + 4))) 0 ((block_size - 12) / 12) (d - 1) in
        c, min follow after
      end else begin
        let len = u16 b (e + 4) in
        let written = len <= 32768 in
        let len = if written then len else len - 32768 in
        let k = i - first k in
        if k >= len then -1, after
        else if not written then -1, min after (len - k)
        else wide (u16 b (e + 6)) b (e + 8) + k, min after (len - k)
      end
    end in
  node f.raw 40 4 (-1)

(* ext2's way: 12 numbers, a block of them, a block of blocks, one level more *)
let numbers get f i =
  let each = block_size / 4 in
  let run b o n =                      (* (those after it that follow on the disk, in the same block of numbers) *)
    let c = u32 b (4 * o) in
    let rec more k = if o + k < n && k < 256 && u32 b (4 * (o + k)) = (if c = 0 then 0 else c + k) then more (k + 1) else k in
    (if c = 0 then -1 else c), more 1 in
  if i < 12 then run (Bytes.sub f.raw 40 48) i 12
  else
    let rec level l i size =           (* (size: the blocks of the file that a number of this level's block stands for) *)
      if l > 3 then broken "inode %d: longer than its blocks" f.ino
      else if size > max_int / each then down (u32 f.raw (40 + 4 * (11 + l))) i size l
      else if i < size * each then down (u32 f.raw (40 + 4 * (11 + l))) i size l
      else level (l + 1) (i - size * each) (size * each)
    and down c i size l =
      if c = 0 then -1, 1
      else
        let b = get c in
        if l = 1 then run b i each else down (u32 b (4 * (i / size))) (i mod size) (size / each) (l - 1) in
    level 1 (i - 12) 1

let locate ?(get = fun b -> blocks b 1) f i = if has f.flags f_index_extents then extents get f i else numbers get f i

(* ---- data in the inode: 60 bytes where the extents would be, and the rest in
   the attribute "system.data", after the inode's fields ---- *)

let rest_inside f =
  if inode_size < 132 then Bytes.empty
  else
    let start = 128 + u16 f.raw 128 in
    if start + 4 > inode_size || Bytes.get_int32_le f.raw start <> 0xEA020000l then Bytes.empty
    else
      let first = start + 4 in
      let rec go i =
        if i + 16 > inode_size || Bytes.get_int32_le f.raw i = 0l then Bytes.empty
        else
          let n = u8 f.raw i in
          if i + 16 + n > inode_size then broken "inode %d: its attributes" f.ino;
          if u8 f.raw (i + 1) = 7 && Bytes.sub_string f.raw (i + 16) n = "data" then begin
            let at = first + u16 f.raw (i + 2) and size = u32 f.raw (i + 8) in
            if size > inode_size || at + size > inode_size then broken "inode %d: its data" f.ino;
            Bytes.sub f.raw at size
          end else go (i + 16 + (n + 3) land lnot 3) in
      go first

(* (a length past them is zeros: a file made longer and not written) *)
let inside f pos n =
  let b = Bytes.cat (Bytes.sub f.raw 40 60) (rest_inside f) in
  let out = Bytes.make n '\000' in
  let k = min n (Bytes.length b - pos) in
  if k > 0 then Bytes.blit b pos out 0 k;
  out

(* n bytes from pos, all of them in it *)
let read f pos n =
  if has f.flags f_inside then inside f pos n
  else begin
    let out = Bytes.make n '\000' in
    let stop = pos + n in
    let rec go p =
      if p < stop then begin
        let c, follow = locate f (p / block_size) in
        let at = p mod block_size in
        let k = if follow > (stop - p) / block_size + 1 then stop - p else min (stop - p) (follow * block_size - at) in
        if c >= 0 then begin
          if c = 0 then broken "inode %d: a block that is no file's" f.ino;
          Bytes.blit (blocks c ((at + k + block_size - 1) / block_size)) at out (p - pos) k
        end;
        go (p + k)
      end in
    go pos;
    out
  end

(* ---- the journal ----

   A file (inode 8) used in a circle: its superblock, then transactions: a
   block that says of which blocks the next ones are the new contents
   (descriptor), those, and a block that says that it is all there (commit). A
   transaction without its commit never was. A "revoke" takes back what was said
   of a block until then: it is another file's now. Numbers are big-endian. *)
module Journal = struct
  let b16 b i = Bytes.get_uint16_be b i
  let b32 b i = fits (Int64.logand (Int64.of_int32 (Bytes.get_int32_be b i)) 0xFFFFFFFFL)
  let magic = 0xC03B3998l

  (* CRC32C, in two halves (an int of an i386 has 31 bits) *)
  let high, low =
    let h = Array.make 256 0 and l = Array.make 256 0 in
    for i = 0 to 255 do
      let c = ref (Int32.of_int i) in
      for _ = 1 to 8 do
        c := if Int32.logand !c 1l <> 0l then Int32.logxor (Int32.shift_right_logical !c 1) 0x82F63B78l else Int32.shift_right_logical !c 1
      done;
      h.(i) <- Int32.to_int (Int32.shift_right_logical !c 16);
      l.(i) <- Int32.to_int (Int32.logand !c 0xFFFFl)
    done;
    h, l
  let crc (h, l) b from n =
    let h = ref h and l = ref l in
    for i = from to from + n - 1 do
      let k = (!l lxor u8 b i) land 255 in
      l := (!l lsr 8) lor ((!h land 255) lsl 8) lxor low.(k);
      h := (!h lsr 8) lxor high.(k)
    done;
    !h, !l
  let ones = 0xFFFF, 0xFFFF
  let said b i = b16 b i, b16 b (i + 2)

  (* what it has: how many transactions, or why it cannot be read *)
  let read_log () =
    let number = field 224 in
    if number = 0 then failwith "its journal is on another disk";
    (* (all of it from the disk as it is) *)
    let f = load_inode number in
    let block i =
      match locate ~get:(fun b -> raw b 1) f i with
      | c, _ when c > 0 -> c
      | _ -> broken "a hole in the journal" in
    let s = raw (block 0) 1 in
    if Bytes.get_int32_be s 0 <> magic || b32 s 4 < 3 || b32 s 12 <> block_size then broken "its journal's first block";
    let version = b32 s 4 in
    let wants = if version = 4 then Bytes.get_int32_be s 40 else 0l in
    if Int32.logand wants (Int32.lognot 0x3Fl) <> 0l then failwith (Printf.sprintf "its journal has what this program does not know (0x%lx)" wants);
    let wide = has wants 2l and v3 = has wants 0x10l and v2 = has wants 8l in
    let sums = v2 || v3 in
    let first = b32 s 20 and start = b32 s 28 in
    (* (Linux's "fast commits" are after the circle, and have a format of their
       own: not read) *)
    let last = b32 s 16 - (if has wants 0x20l then (match b32 s 84 with 0 -> 256 | n -> n) else 0) in
    if first < 1 || last <= first || last > f.length / block_size || (start <> 0 && (start < first || start >= last)) then broken "its journal's first block";
    let seed = if sums then crc ones s 48 16 else ones in
    let sum_ok b at =                   (* a block of the journal's own, its checksum at [at] *)
      let c = Bytes.copy b in
      Bytes.set_int32_be c at 0l;
      crc seed c 0 block_size = said b at in
    let tail = if sums then 4 else 0 in
    let after i n = let i = i + n in if i >= last then i - (last - first) else i in
    let tag = if v3 then 16 else (if wide then 12 else 8) + (if v2 then 2 else 0) in
    let room = last - first in
    let sequence = Bytes.get_int32_be s 24 in
    (* one transaction from block i on, its number seq: what it says, where the
       next one starts; None: it is not all there *)
    let transaction i seq left =
      let s4 = Bytes.create 4 in
      Bytes.set_int32_be s4 0 seq;
      let rec go i left tags revoked =
        if left <= 0 then None
        else
          let b = raw (block i) 1 in
          if Bytes.get_int32_be b 0 <> magic || Bytes.get_int32_be b 8 <> seq then None
          else match b32 b 4 with
            | 1 ->
              if sums && not (sum_ok b (block_size - 4)) then None
              else begin
                let rec each o k tags =
                  if o + tag > block_size - tail then Some (k, tags)
                  else begin
                    let flags = if v3 then b32 b (o + 4) else b16 b (o + 6) in
                    let high = if wide then b32 b (o + 8) else 0 in
                    let number = if high = 0 then b32 b o else if Sys.int_size < 63 then raise Too_large else b32 b o lor (high lsl 32) in
                    if k >= left then None
                    else begin
                      let at = block (after i k) in
                      let good =
                        not sums ||
                        (let h, l = crc (crc seed s4 0 4) (raw at 1) 0 block_size in
                         if v3 then said b (o + 12) = (h, l) else b16 b (o + 4) = l) in
                      if not good then None
                      else begin
                        let tags = (number, at, flags land 1 <> 0) :: tags in
                        if flags land 8 <> 0 then Some (k + 1, tags)
                        else each (o + tag + (if flags land 2 <> 0 then 0 else 16)) (k + 1) tags
                      end
                    end
                  end in
                match each 12 1 tags with
                | None -> None
                | Some (k, tags) -> go (after i k) (left - k) tags revoked
              end
            | 2 ->
              if sums && not (sum_ok b 16) then None
              else Some (tags, revoked, after i 1, left - 1)
            | 5 ->
              if sums && not (sum_ok b (block_size - 4)) then None
              else begin
                let stop = b32 b 12 and size = if wide then 8 else 4 in
                if stop < 16 || stop > block_size - tail then broken "its journal";
                let rec each o l =
                  if o + size > stop then l
                  else each (o + size) ((if wide && b32 b o <> 0 then (if Sys.int_size < 63 then raise Too_large else b32 b o lsl 32 lor b32 b (o + 4))
                                         else b32 b (if wide then o + 4 else o)) :: l) in
                go (after i 1) (left - 1) tags (each 16 revoked)
              end
            | _ -> None in
      go i left [] [] in
    (* in the order they were made: the last word on a block is the one that
       holds. What a transaction revokes, it revokes for those before it, and
       for itself what it does not say again (Linux takes it back then) *)
    let rec all i seq left n =
      match transaction i seq left with
      | None -> n
      | Some (tags, revoked, i, left) ->
        let gone = Hashtbl.create 64 in
        List.iter (fun b -> Hashtbl.remove in_journal b; Hashtbl.replace gone b ()) revoked;
        List.iter (fun (b, at, escaped) -> if not (Hashtbl.mem gone b) then Hashtbl.replace in_journal b (at, escaped)) (List.rev tags);
        all i (Int32.succ seq) left (n + 1) in
    if start = 0 then 0 else all start sequence room 0
end

let () =
  if has incompat 4l then
    match Journal.read_log () with
    | n ->
      if n > 0 then say "%s: it was not left clean: %d changes to %d blocks are read from its journal" device n (Hashtbl.length in_journal)
    | exception e ->
      Hashtbl.reset in_journal;
      say "%s: it was not left clean, and its journal is not read (%s): what was changed last may not be there" device
        (match e with Broken s | Failure s -> s | Too_large -> "too large for this machine" | e -> Printexc.to_string e)

(* ---- folders ---- *)

let root = 2

type folder = { by_name : (string, int) Hashtbl.t; all : (string * int) list }

(* the names between i and stop. (An index of a large folder is in what looks as
   entries of no inode) *)
let rec names_in d b i stop f =
  if i < stop then begin
    if i + 8 > stop then broken "folder %d: a name" d.ino;
    let len = match u16 b (i + 4) with (65535 | 0) when block_size = 65536 -> 65536 | n -> n in
    let n = u8 b (i + 6) in
    if len < 8 || len land 3 <> 0 || len > stop - i || n + 8 > len then broken "folder %d: a name" d.ino;
    let ino = u32 b i in
    (* (nor a name that leads elsewhere: with a /; . and .. are not asked of the disk) *)
    if ino <> 0 then (let name = Bytes.sub_string b (i + 8) n in if not (Fs.misleading name) then f name ino);
    names_in d b (i + len) stop f
  end

let load_folder d =
  let by_name = Hashtbl.create 64 and all = ref [] in
  let keep name ino = all := (name, ino) :: !all; Hashtbl.replace by_name name ino in
  if has d.flags f_encrypted then Fs.fail Fs.denied;
  if has d.flags f_inside then begin
    (* (4 bytes for the folder it is in, names, and more names in the attribute) *)
    names_in d d.raw 44 100 keep;
    let more = rest_inside d in
    names_in d more 0 (Bytes.length more) keep
  end else begin
    if d.length > 1 lsl 29 || d.length mod block_size <> 0 then broken "folder %d: %d bytes long" d.ino d.length;
    let rec go i =
      if i < d.length / block_size then
        match locate d i with
        | -1, n -> go (i + min n (d.length / block_size))
        | 0, _ -> broken "folder %d: a block that is no file's" d.ino
        | c, n ->
          let n = min (min n 16) (d.length / block_size - i) in
          let b = blocks c n in
          for k = 0 to n - 1 do names_in d b (k * block_size) ((k + 1) * block_size) keep done;
          go (i + n) in
    go 0
  end;
  { by_name; all = !all }

let folders : (int, folder) Hashtbl.t = Hashtbl.create 64
let folder d = match Hashtbl.find_opt folders d.ino with
  | Some l -> l
  | None ->
    let l = load_folder d in
    if Hashtbl.length folders >= 64 then Hashtbl.reset folders;
    Hashtbl.replace folders d.ino l;
    l

(* ---- the service ---- *)

let kind f = match f.mode lsr 12 with
  | 8 -> File
  | 4 -> Dir
  | 10 ->
    (match f.link with
     | Some l -> Link l
     | None ->
       if has f.flags f_encrypted then Fs.fail Fs.denied;
       if f.length < 1 || f.length > 65536 then broken "inode %d: a link of %d bytes" f.ino f.length;
       let l =
         if f.length < 60 && not (has f.flags f_index_extents) && not (has f.flags f_inside) then Bytes.sub_string f.raw 40 f.length
         else Bytes.to_string (read f 0 f.length) in
       if String.contains l '\000' then broken "inode %d: a link with a NUL" f.ino;
       f.link <- Some l;
       Link l)
  | _ -> Other

(* seconds since 1970: 32 bits with a sign, and two more in an inode that has room *)
let time f i more =
  let t = Int32.to_float (Bytes.get_int32_le f.raw i) in
  if inode_size >= 132 && 128 + u16 f.raw 128 >= more + 4 then t +. 4294967296. *. float (u8 f.raw more land 3) else t

let info f = {
  Fs.mode = f.mode; links = u16 f.raw 26; ino = f.ino;
  uid = u16 f.raw 2 lor ((u16 f.raw 120 land 0x3FFF) lsl 16); gid = u16 f.raw 24 lor ((u16 f.raw 122 land 0x3FFF) lsl 16);
  size = (if f.length < max_int then float f.length else Int64.to_float (Int64.logor (Int64.shift_left (Int64.of_int (u16 f.raw 108 lor (u16 f.raw 110 lsl 16))) 32)
                                                               (Int64.logand (Int64.of_int32 (Bytes.get_int32_le f.raw 4)) 0xFFFFFFFFL)));
  atime = time f 8 140; mtime = time f 16 136; ctime = time f 12 132 }

module Service = Serve (struct
    let prefix = "ext4-"
    let kilobytes = blocks_count * (block_size / 1024)
    type file = inode
    let root () = inode root
    let number f = f.ino
    let kind = kind
    let info = info
    let step d name = match Hashtbl.find_opt (folder d).by_name name with
      | Some n -> inode n
      | None -> Fs.fail Fs.not_found
    (* (one whose inode is damaged is there, and asked for it is an error) *)
    let entries d = List.map (fun (name, n) ->
        match inode n with
        | f -> (name, if f.mode lsr 12 = 4 then -1 else f.length)
        | exception (Broken _ | Too_large) -> (name, 0)) (folder d).all
    type data = inode
    let data f name =
      if has f.flags f_encrypted then (say "%s: %s: not read: encrypted" device name; Fs.fail Fs.denied);
      if has f.flags f_compressed then (say "%s: %s: not read: compressed" device name; Fs.fail Fs.io);
      if f.length = max_int then raise Too_large;
      f
    let size f = f.length
    let read = read
  end)

let () =
  (match let r = inode root in if r.mode lsr 12 <> 4 then broken "no folder"; ignore (folder r) with
   | () -> ()
   | exception (Broken why | Failure why) -> give_up "its root folder: %s" why
   | exception (Too_large | Invalid_argument _ | Not_found) -> give_up "its root folder makes no sense");
  if has (Int32.of_int (u16 on_disk 58)) 2l then say "%s: it says that it has errors: e2fsck should look at it" device;
  say "%s: ext4, %d blocks of %d bytes, a cache of %d KB, service fs/1 as %s, read only" device blocks_count block_size
    (Sectors.kb sectors) Service.service_name;
  Service.run ()
