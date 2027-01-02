(* fatfs: the FAT filesystem of the disk, written in OCaml. Programs see it
   as /home/user (libmynos sends /home/user/PATH here as PATH). It reads and writes
   the disk through the block service of the ATA driver (module Block), and
   speaks fs/1, the protocol of the file services (module Fs,
   mynos-lib/include/mynos_fs.h), over typed IPC.

   FAT16 and FAT32, as made by mkfs.fat; directories; 8.3 names (with the
   lower-case flags of Windows NT) and VFAT long names, read and written.
   The whole FAT is kept in memory. Data goes to the disk when it is
   written, only the sectors it is in; the FAT's changed sectors (to
   every copy) and the files' entries, new ones too, go together once a
   second, and before a request that takes something away or wants them
   there (a removal, a rename, an fsync): a power cut leaves a file as it
   was a second before, and never a cluster in two files (sync, flush_held,
   flush_fat, moves: tests/ext2/fatcuts.py looks after every write). The
   sectors read are cached (a 128th of the RAM, 2 MB to 64 MB,
   write-through), missing ones read in runs, and an open file keeps its
   cluster chain while the FAT does not change. File times come from the
   clock read at boot. *)

(* ---- protocol: flags and errors as in Fs ---- *)

let o_write = 1 and o_creat = 2 and o_trunc = 4 and o_append = 8
and o_excl = 16

let ok = 0 and not_found = 1 and too_many = 2 and denied = 3
and not_open = 4 and invalid = 5 and no_space = 7 and is_dir = 8
and not_empty = 9 and exists = 10 and not_dir = 11 and mapped = 13

let io_max = 16384

(* a request that fails with a status *)
exception Status of int

(* ---- little-endian fields ---- *)

let u8 b i = Char.code (Bytes.get b i)
let u16 b i = u8 b i lor (u8 b (i + 1) lsl 8)
(* OCaml ints have 31 bits on i386: u32 is for values below 2^30 (sizes,
   counts); 32-bit fields with high bits are handled as two halves *)
let u32 b i = u16 b i lor (u16 b (i + 2) lsl 16)
let set_u8 b i v = Bytes.set b i (Char.chr (v land 0xFF))
let set_u16 b i v = set_u8 b i v; set_u8 b (i + 1) (v lsr 8)
let set_u32 b i v = set_u16 b i (v land 0xFFFF); set_u16 b (i + 2) (v lsr 16)

(* ---- the volume ---- *)

(* fatfs.byte: the system's disk (Drives), at /mnt/disk0; if that is an ext2
   one, this process becomes ext2fs, which goes on as it.
   fatfs.byte DEVICE: the FAT volume of that block service only, as the
   service fatfs-DEVICE, mounted at /mnt/DEVICE while the drive is there
   (mynos-ewyy.3: a USB stick put in while MyNOS runs).
   fatfs.byte DEVICE boot: the same, as fatfs-boot at /boot: the partition a
   Raspberry Pi or a PC starts from, beside an ext2 system's disk.
   fatfs.byte DEVICE ro: as fatfs-DEVICE, mounted read only, and nothing
   written to the device (a PC's own disk with MyNOS installed, seen from a
   stick: Drives.watch, mynos-85gq) *)
let only = if Array.length Sys.argv > 1 then Some Sys.argv.(1) else None
let boot_partition = Array.length Sys.argv > 2 && Sys.argv.(2) = "boot"
let read_only = Array.length Sys.argv > 2 && Sys.argv.(2) = "ro"
let service_name = match only with Some _ when boot_partition -> "fatfs-boot" | Some d -> "fatfs-" ^ d | None -> "fatfs"

(* the block service taken, and the disk. Ending with 0, without one, says so
   to init, which then does not start fatfs again five times (mynos-f2d) *)
let taken, dev =
  match only with
  | Some s ->
    (match Block.connect ~service:s () with
     | d when Drives.has_fat d -> s, d
     | _ | exception _ -> Mynos.log ("fatfs: no FAT volume on " ^ service_name ^ "\n"); exit 0)
  | None ->
    match Drives.system () with
    | None -> Mynos.log "fatfs: no disk (no block service): no /mnt/disk0\n"; exit 0
    | Some (Drives.Fat, s, d) -> s, d
    | Some (Drives.Ext2, s, _) ->
      Mynos.log (Printf.sprintf "fatfs: the system's disk, on %s, is ext2: ext2fs goes on\n" s);
      let ocamlrun = if Sys.file_exists "/bin/ocamlrun" then "/bin/ocamlrun" else "/ocamlrun" in
      (try Unix.execv ocamlrun [| "ocamlrun"; "/sbin/ext2fs.byte"; s; "system" |]
       with e -> Mynos.log ("fatfs: ext2fs not started: " ^ Printexc.to_string e); exit 1)

(* where the volume starts: sector 0 if the disk is the volume (mkfs.fat
   on the whole disk: MyNOS's disk images), else the first FAT partition
   of its partition table (an MBR: a real SD card's, which a Raspberry
   Pi's firmware wants; a GPT: a PC's disk the imager installed MyNOS on,
   its EFI system partition) *)
let base = Option.value (Drives.fat_start dev) ~default:0

let boot = Bytes.of_string (Block.read dev base 1)
let bps = u16 boot 11
let spc = u8 boot 13

(* a partition whose table says FAT and which holds something else, or was
   never formatted: said, and no disk (not an error of ours, which init would
   start again five times) *)
let not_fat () =
  Mynos.log (Printf.sprintf "fatfs: %s: no FAT16 or FAT32 file system of 512-byte sectors on it, though its partition says so: not mounted\n" taken);
  exit 0
let () = if bps <> 512 || spc = 0 then not_fat ()

let reserved = u16 boot 14
let nfats = u8 boot 16
let root_entries = u16 boot 17
let total = if u16 boot 19 <> 0 then u16 boot 19 else u32 boot 32
let fat_size = if u16 boot 22 <> 0 then u16 boot 22 else u32 boot 36
let root_sectors = (root_entries * 32 + bps - 1) / bps
let root_start = reserved + nfats * fat_size          (* FAT16 root *)
let first_data = root_start + root_sectors
let clusters = (total - first_data) / spc
let fat32 = clusters >= 65525
let root_cluster = if fat32 then u32 boot 44 else 0
let cluster_bytes = spc * bps

let () = if clusters < 4085 then not_fat ()

(* ---- the sectors, through a cache (Sectors: a 128th of the RAM, written
   through) ---- *)

let sectors = Sectors.make dev ~base
let read_sectors = Sectors.read sectors
(* the FAT, the directories: what the disk does not take is owed to it, and
   nothing is changed meanwhile (the handler). A file's data: refused, and who
   writes is told (write_file) *)
let write_sectors = Sectors.write_owing sectors
let write_data = Sectors.write sectors
(* read only: nothing reaches the device (the mount refuses the writes
   already; this, what the service would write by itself) *)
let write_sectors, write_data =
  if read_only then ((fun _ _ -> raise (Status denied)), (fun _ _ -> raise (Status denied)))
  else (write_sectors, write_data)

(* the directories' sectors held: changed in memory, on the disk together with
   those of the files made next, a second later at most ([sync], below; a USB
   stick takes 10 ms for each write, however small: mynos-69f2). What is read
   has them in it *)
let held : (int, Bytes.t) Hashtbl.t = Hashtbl.create 64
let holding = ref false                 (* what [store] is given is held *)
let read_sectors lba n =
  let b = read_sectors lba n in
  if Hashtbl.length held > 0 then
    for k = 0 to n - 1 do
      match Hashtbl.find_opt held (lba + k) with
      | Some s -> Bytes.blit s 0 b (k * bps) bps
      | None -> ()
    done;
  b
(* a directory's sectors, from lba (a sector held stays so until the FAT it may
   need is written) *)
let store lba b =
  for k = 0 to Bytes.length b / bps - 1 do
    let s = Bytes.sub b (k * bps) bps in
    if !holding || Hashtbl.mem held (lba + k) then Hashtbl.replace held (lba + k) s
    else write_sectors (lba + k) s
  done

(* ---- the FAT ---- *)

(* kept whole in memory: read once, not through the cache *)
let fat = Bytes.of_string (Block.read dev (base + reserved) fat_size)
let fat_version = ref 0                 (* changes with every change of the FAT *)
let dirty = Array.make fat_size false
(* the same, as a list: the FAT of a 32 GB card is 7452 sectors, and a
   walk of the array at every request took 0.7 ms (mynos-yd80) *)
let dirty_list : int list ref = ref []

let eoc = if fat32 then 0x0FFFFFFF else 0xFFFF
let is_end c = if fat32 then c >= 0x0FFFFFF8 else c >= 0xFFF8

let get_fat c =
  if fat32 then u16 fat (4 * c) lor ((u16 fat (4 * c + 2) land 0x0FFF) lsl 16)
  else u16 fat (2 * c)

(* cluster c's sector of the FAT is to be written *)
let fat_dirty c =
  let i = (if fat32 then 4 else 2) * c / bps in
  if not dirty.(i) then begin dirty.(i) <- true; dirty_list := i :: !dirty_list end

(* the free clusters: counted at the first Space, then kept here (-1: not
   counted yet). Space scanned the FAT each time, 16 ms on a 768 MB disk,
   and Wine asks it at many of the files it opens (mynos-m3mx.26) *)
let free_count = ref (-1)

(* FAT32 entries have 28 bits: the top 4 are kept. The open files' cluster
   lists (clusters_of) kept until a change that can alter a chain: a used
   cluster freed or linked elsewhere. A free cluster taken, or a chain's end
   given a next cluster (a file growing: its writer keeps its own list), alter
   none; counted as changes, every file written made each read of every other
   file walk its whole chain again (a 2 h render beside 14 files of 1 GB ran
   at 2x real time, 27x into /tmp; mynos-4ugm) *)
let fresh : (int, unit) Hashtbl.t = Hashtbl.create 64     (* clusters free on the disk still, taken since *)
let set_fat c v =
  let was = get_fat c in
  if was = 0 && v <> 0 then Hashtbl.replace fresh c () else if v = 0 then Hashtbl.remove fresh c;
  if !free_count >= 0 && c >= 2 && c <= clusters + 1 then begin
    if was = 0 && v <> 0 then decr free_count
    else if was <> 0 && v = 0 then incr free_count
  end;
  if was <> 0 && not (is_end was && v <> 0 && not (is_end v)) then incr fat_version;
  if fat32 then begin
    set_u16 fat (4 * c) (v land 0xFFFF);
    set_u16 fat (4 * c + 2)
      ((u16 fat (4 * c + 2) land 0xF000) lor ((v lsr 16) land 0x0FFF))
  end else set_u16 fat (2 * c) v;
  fat_dirty c

(* the clusters of files removed while open (below): theirs in memory until
   the last who has the file closes it, free already on the disk, where
   nothing leads to them. So a machine that stops meanwhile loses nothing *)
let nameless : (int, unit) Hashtbl.t = Hashtbl.create 16
let unname c = Hashtbl.replace nameless c (); fat_dirty c

(* FAT32: the free-cluster hints become "unknown", as we change the FAT:
   before its first change is written (not at the start: a disk only read
   is not written; a PC's SATA disk takes writes once its driver has read
   its switch, /etc/drivers/ahciwrite, on that disk: mynos-85gq) *)
let fsinfo_unknown = ref (not fat32 || read_only)
let fsinfo_invalidate () =
  if not !fsinfo_unknown then begin
    let fsinfo = u16 boot 48 in
    if fsinfo > 0 && fsinfo < reserved then begin
      let s = read_sectors fsinfo 1 in
      if u16 s 0 = 0x5252 && u16 s 2 = 0x4161 then begin   (* "RRaA" *)
        List.iter (fun o -> set_u16 s o 0xFFFF) [ 488; 490; 492; 494 ];
        write_sectors fsinfo s
      end
    end;
    fsinfo_unknown := true
  end

(* write the changed sectors of the FAT to every copy. A machine may stop after
   any of them, and no cluster that a file leads to may be free then: the next
   to write would take it too (mynos-4qc2). So the last sectors first, as a file
   grows upwards; where one leads to a cluster just taken in a sector before it
   (next_free gone round), its chain ends there until that one is written *)
let flush_fat () =
  if !dirty_list <> [] then begin
    fsinfo_invalidate ();
    let entry = if fat32 then 4 else 2 in
    let per = bps / entry in
    (* (the top 4 bits of FAT32's entries stay) *)
    let put s k v =
      set_u16 s (entry * k) (v land 0xFFFF);
      if fat32 then set_u16 s (4 * k + 2) (u16 s (4 * k + 2) land 0xF000 lor (v lsr 16)) in
    let write ~whole i =
      let s = Bytes.sub fat (i * bps) bps and ended = ref false in
      for k = 0 to per - 1 do
        let c = i * per + k in
        if Hashtbl.length nameless > 0 && Hashtbl.mem nameless c then put s k 0
        else if not whole then begin
          let next = get_fat c in
          if next / per < i && Hashtbl.mem fresh next then (put s k eoc; ended := true)
        end
      done;
      for k = 0 to nfats - 1 do write_sectors (reserved + k * fat_size + i) s done;
      dirty.(i) <- false;
      !ended in
    let again = List.filter (write ~whole:false) (List.sort_uniq (fun a b -> compare b a) !dirty_list) in
    List.iter (fun i -> ignore (write ~whole:true i)) again;
    Hashtbl.reset fresh;
    dirty_list := []
  end

(* where the next cluster is looked for: at first (0) in the first 4 MB free in
   one piece, not at the first free cluster: new files go together, not into the
   holes that removed ones left, each a jump of 10-15 ms on a USB stick
   (mynos-69f2). The holes are for when the disk's end is reached *)
let next_free = ref 0
let first_room () =
  let want = max 1 (4 * 1024 * 1024 / cluster_bytes) in
  let rec go c n =
    if c >= clusters + 2 then 2
    else if get_fat c <> 0 then go (c + 1) 0
    else if n + 1 >= want then c - n
    else go (c + 1) (n + 1) in
  go 2 0

let alloc_cluster () =
  if !next_free = 0 then next_free := first_room ();
  let rec find c n =
    if n = 0 then raise (Status no_space)
    else
      let c = if c >= clusters + 2 then 2 else c in
      if get_fat c = 0 then c else find (c + 1) (n - 1) in
  let c = find !next_free clusters in
  set_fat c eoc;
  next_free := c + 1;
  c

(* what is held, on the disk: the FAT first, as an entry may lead only to
   clusters that are its file's there; sectors that follow each other in one
   write. To stop after any write leaves clusters of nobody, at worst *)
let flush_held () =
  flush_fat ();
  let rec runs = function
    | [] -> ()
    | lba :: rest ->
      let rec last j = function k :: rest when k = j + 1 && k < lba + 32 -> last k rest | rest -> j, rest in
      let j, rest = last lba rest in
      write_sectors lba (Bytes.concat Bytes.empty (List.init (j - lba + 1) (fun k -> Hashtbl.find held (lba + k))));
      runs rest in
  runs (List.sort compare (Hashtbl.fold (fun lba _ l -> lba :: l) held []));
  Hashtbl.reset held

(* the clusters of a chain *)
let chain first =
  let rec go c acc n =
    if c < 2 || is_end c || n > clusters then List.rev acc
    else go (get_fat c) (c :: acc) (n + 1) in
  go first [] 0

let free_cluster c = Hashtbl.remove nameless c; set_fat c 0
let free_chain first = List.iter free_cluster (chain first)

let cluster_lba c = first_data + (c - 2) * spc
let read_cluster c = read_sectors (cluster_lba c) spc
let write_cluster c b = write_sectors (cluster_lba c) b
let zero_cluster c = write_cluster c (Bytes.make cluster_bytes '\000')


(* ---- time ---- *)

(* FAT date and time (UTC), by two seconds, from 1980 to 2107 *)
let fat_time t =
  (* the seconds since 1970 do not fit an OCaml int on i386 (31 bits):
     split them into days and seconds while still a float *)
  let t = Float.min (Float.max t 315532800.) 4354819198. in
  let days = int_of_float (t /. 86400.) in
  let secs = int_of_float (t -. Float.of_int days *. 86400.) in
  (* days since 1970-01-01 to a civil date (Howard Hinnant's algorithm) *)
  let z = days + 719468 in
  let era = z / 146097 in
  let doe = z - era * 146097 in
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 in
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100) in
  let mp = (5 * doy + 2) / 153 in
  let d = doy - (153 * mp + 2) / 5 + 1 in
  let m = if mp < 10 then mp + 3 else mp - 9 in
  let y = yoe + era * 400 + (if m <= 2 then 1 else 0) in
  let date = ((max 0 (y - 1980)) lsl 9) lor (m lsl 5) lor d in
  let time = ((secs / 3600) lsl 11) lor ((secs / 60 mod 60) lsl 5) lor (secs mod 60 / 2) in
  (date, time)
let fat_now () = fat_time (Mynos.time ())

(* and back: seconds since 1970; 0 if there is none *)
let of_fat date time =
  if date = 0 then 0.
  else begin
    let y = 1980 + date lsr 9 and m = (date lsr 5) land 15 and d = date land 31 in
    let y = if m <= 2 then y - 1 else y in
    let era = y / 400 in
    let yoe = y - era * 400 in
    let doy = (153 * (if m > 2 then m - 3 else m + 9) + 2) / 5 + d - 1 in
    let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468 in
    float days *. 86400. +. float ((time lsr 11) * 3600 + ((time lsr 5) land 63) * 60 + (time land 31) * 2)
  end

(* ---- directories ---- *)

(* the FAT16 root is a fixed region; other directories are chains *)
type dir = Root16 | Chain of int

let root = if fat32 then Chain root_cluster else Root16

type entry = {
  name : string;          (* long name, or the short one *)
  mutable attr : int;
  mutable first : int;    (* first cluster *)
  mutable size : int;
  slot : int;             (* slot of the 8.3 entry *)
  first_slot : int;       (* first slot of its long name entries *)
}

(* a directory, kept as it is on the disk, with its entries decoded: made at its
   first use, and every change of ours goes to the disk, to [data] and to the
   tables at once ([indexed], [unindexed], [refresh]): what a new file costs does
   not grow with the files there. It was read and compared whole at each use, and
   decoded again after each change: 2009 files took 40 s (mynos-kn86). It can be
   forgotten at any time ([forget_dir]), and must be when its clusters go *)
type loaded = {
  dir : dir;
  mutable clus : int array;
  mutable data : Bytes.t;
  by_slot : (int, entry) Hashtbl.t;
  by_name : (string, entry) Hashtbl.t;    (* in lower case *)
  shorts : (string, unit) Hashtbl.t;      (* the 11-byte names taken, one binding for each *)
  mutable listed : entry list option;     (* in the directory's order, once asked for *)
  from : int array;       (* no run of k free slots begins before slot from.(k) *)
  mutable tidy : bool;    (* nothing after the end's mark: else a new entry would bring
                             back what is there, and it is cleared first *)
}

(* only the sector holding byte [off] of the directory: a file's entry
   changes at each of its writes, and the whole directory written each
   time made most of a small write's requests (mynos-ro7) *)
let sector_at l off =
  let s = off / bps in
  match l.dir with
  | Root16 -> root_start + s
  | Chain _ ->
    let per = cluster_bytes / bps in
    cluster_lba l.clus.(s / per) + s mod per
let store_sector l off = store (sector_at l off) (Bytes.sub l.data (off / bps * bps) bps)

(* only the sectors holding bytes [first] to [last]: a new entry, or a
   removed one, is a few slots, and the whole directory written each time
   made creating N files write O(N^2) bytes (mynos-35jc: openssl's 5000 man
   pages in one directory, over 700 MB written for a 9 MB package) *)
let store_range l first last =
  for s = first / bps to last / bps do store_sector l (s * bps) done

let slots l = Bytes.length l.data / 32
let longest_run = 21                      (* 20 slots of 13 units, and the 8.3 entry *)

let attr_dir = 0x10 and attr_lfn = 0x0F and attr_volume = 0x08

let short_name b off =
  let part o n = String.trim (Bytes.sub_string b o n) in
  let base = part off 8 and ext = part (off + 8) 3 in
  let nt = u8 b (off + 12) in
  let base = if nt land 0x08 <> 0 then String.lowercase_ascii base else base in
  let ext = if nt land 0x10 <> 0 then String.lowercase_ascii ext else ext in
  if ext = "" then base else base ^ "." ^ ext

let checksum b off =
  let s = ref 0 in
  for i = 0 to 10 do
    s := (((!s land 1) lsl 7) + (!s lsr 1) + u8 b (off + i)) land 0xFF
  done;
  !s

(* UTF-16 code units <-> UTF-8 (the Basic Multilingual Plane) *)
let utf8_of_units units =
  let buf = Buffer.create 32 in
  List.iter (fun u -> Buffer.add_utf_8_uchar buf
                (if Uchar.is_valid u then Uchar.of_int u else Uchar.rep)) units;
  Buffer.contents buf

let units_of_utf8 s =
  let rec go i acc =
    if i >= String.length s then List.rev acc
    else
      let d = String.get_utf_8_uchar s i in
      let u = Uchar.to_int (Uchar.utf_decode_uchar d) in
      go (i + Uchar.utf_decode_length d) ((if u > 0xFFFF then 0x5F else u) :: acc) in
  go 0 []

let lfn_offsets = [ 1; 3; 5; 7; 9; 14; 16; 18; 20; 22; 24; 28; 30 ]

(* the entries in slots [i] to [stop] (not included) of a directory's bytes, in
   their order, without "." and ".." *)
let decode b i stop =
  let rec go i lfn lfn_start lfn_sum acc =
    if i >= stop then List.rev acc
    else
      let off = 32 * i in
      let first_byte = u8 b off in
      if first_byte = 0 then List.rev acc
      else if first_byte = 0xE5 then go (i + 1) [] (-1) 0 acc
      else
        let attr = u8 b (off + 11) in
        if attr = attr_lfn then begin
          let part =
            List.filter_map (fun o ->
                let u = u16 b (off + o) in
                if u = 0 || u = 0xFFFF then None else Some u) lfn_offsets in
          if first_byte land 0x40 <> 0 then go (i + 1) part i (u8 b (off + 13)) acc
          else go (i + 1) (part @ lfn) lfn_start lfn_sum acc
        end else if attr land attr_volume <> 0 then go (i + 1) [] (-1) 0 acc
        else begin
          let short = short_name b off in
          let long_ok = lfn <> [] && lfn_start >= 0 && lfn_sum = checksum b off in
          let e = {
            name = (if not long_ok then short
                    else let long = utf8_of_units lfn in
                      if Fs.misleading long then short else long);      (* (and a short one such: Fs leaves it out) *)
            attr;
            first = u16 b (off + 26) lor (if fat32 then u16 b (off + 20) lsl 16 else 0);
            size = u32 b (off + 28);
            slot = i;
            first_slot = (if long_ok then lfn_start else i);
          } in
          let acc = if short = "." || short = ".." then acc else e :: acc in
          go (i + 1) [] (-1) 0 acc
        end in
  go i [] (-1) 0 []

let raw_short l e = Bytes.sub_string l.data (32 * e.slot) 11

(* an entry that is on the disk and in [data], put in the tables; and taken out
   (its bytes still there) *)
let indexed l e =
  Hashtbl.replace l.by_slot e.slot e;
  Hashtbl.add l.by_name (String.lowercase_ascii e.name) e;
  Hashtbl.add l.shorts (raw_short l e) ();
  l.listed <- None

let unindexed l e =
  Hashtbl.remove l.by_slot e.slot;
  let key = String.lowercase_ascii e.name in
  let same = Hashtbl.find_all l.by_name key in
  List.iter (fun _ -> Hashtbl.remove l.by_name key) same;
  List.iter (fun x -> if x.slot <> e.slot then Hashtbl.add l.by_name key x) (List.rev same);
  Hashtbl.remove l.shorts (raw_short l e);
  l.listed <- None

(* a slot's attributes, first cluster and size changed in [data] *)
let refresh l slot = match Hashtbl.find_opt l.by_slot slot with
  | None -> ()                                       (* ("..") *)
  | Some e ->
    let off = 32 * slot in
    e.attr <- u8 l.data (off + 11);
    e.first <- u16 l.data (off + 26) lor (if fat32 then u16 l.data (off + 20) lsl 16 else 0);
    e.size <- u32 l.data (off + 28)

let read_dir d =
  let clus, data = match d with
    | Root16 -> [], read_sectors root_start root_sectors
    | Chain c ->
      let cl = chain c in
      cl, Bytes.concat Bytes.empty (List.map read_cluster cl) in
  let n = Bytes.length data / 32 in
  let rec ends i = if i >= n || u8 data (32 * i) = 0 then i else ends (i + 1) in
  let rec empty i = i >= n || (u8 data (32 * i) = 0 && empty (i + 1)) in
  let l = { dir = d; clus = Array.of_list clus; data; by_slot = Hashtbl.create 64; by_name = Hashtbl.create 64;
            shorts = Hashtbl.create 64; listed = None; from = Array.make (longest_run + 1) 0; tidy = empty (ends 0) } in
  List.iter (indexed l) (decode data 0 n);
  l

let loaded_dirs : (dir, loaded) Hashtbl.t = Hashtbl.create 64
let forget_dir d = Hashtbl.remove loaded_dirs d

(* slots free from s on: a run may begin with those before them *)
let slots_freed l s =
  for j = 1 to longest_run do l.from.(j) <- min l.from.(j) (max 0 (s - j + 1)) done

(* mark an entry and its long name entries deleted: the sector of the entry
   first (a long name without its entry is nothing; an entry without its long
   name is a file of another name) *)
let delete_entry l e =
  unindexed l e;
  slots_freed l e.first_slot;
  for i = e.first_slot to e.slot do set_u8 l.data (32 * i) 0xE5 done;
  store_sector l (32 * e.slot);
  for s = 32 * e.first_slot / bps to 32 * e.slot / bps - 1 do store_sector l (s * bps) done

(* ---- a file moved (mynos-4qc2) ----

   Its new entry is written, then the old one deleted: one write, if they are in
   one sector. Else a machine that stops between the two would leave two names
   with the same clusters, which the removal of either frees for others. So both
   say meanwhile that they are one file's, each where the other is: in the
   fields of the creation's hundredths (no valid number), its time and date, the
   last reading's date, which have their values again at the end. Marks that are
   found as a directory is read are of a move that did not come to its end: it
   does then, before anybody can use either name *)
let moved_from = 0xF1 and moved_to = 0xF2

let mark l slot how l2 slot2 =
  let off = 32 * slot and off2 = 32 * slot2 in
  set_u8 l.data (off + 13) how;
  set_u32 l.data (off + 14) (sector_at l2 off2);
  set_u16 l.data (off + 18) (off2 mod bps / 32)

(* a folder's "..": the one it is in now *)
let set_parent first d =
  let lba = cluster_lba first in
  let b = read_sectors lba 1 in
  let p = match d with Chain c when c <> root_cluster -> c | _ -> 0 in
  if Bytes.sub_string b 32 11 = "..         " && (u16 b 58 <> p land 0xFFFF || u16 b 52 <> p lsr 16) then begin
    set_u16 b 52 (p lsr 16);
    set_u16 b 58 (p land 0xFFFF);
    write_sectors lba b;
    forget_dir (Chain first)
  end

let finish_moves l =
  let marked how = Hashtbl.fold (fun _ e es -> if u8 l.data (32 * e.slot + 13) = how then e :: es else es) l.by_slot [] in
  (* the other entry's sector and place there, if it is there and says the same of this one *)
  let other e how =
    let off = 32 * e.slot in
    let lba = u32 l.data (off + 14) and o = u16 l.data (off + 18) land 15 * 32 in
    if lba < (match root with Root16 -> root_start | Chain _ -> first_data) || lba >= total then None
    else begin
      let s = read_sectors lba 1 in
      if u8 s o <> 0 && u8 s o <> 0xE5 && u8 s (o + 11) <> attr_lfn && u8 s (o + 13) = how
         && u32 s (o + 14) = sector_at l off && u16 s (o + 18) = off mod bps / 32
         && u16 s (o + 26) = u16 l.data (off + 26) && u16 s (o + 20) = u16 l.data (off + 20)
      then Some (lba, s, o) else None
    end in
  let unmark e =
    let off = 32 * e.slot in
    set_u8 l.data (off + 13) 0;
    Bytes.blit l.data (off + 22) l.data (off + 14) 4;     (* (the last change's) *)
    Bytes.blit l.data (off + 24) l.data (off + 18) 2;
    store_sector l off in
  let said e = Mynos.log (Printf.sprintf "%s: %s: its move, interrupted, brought to its end" service_name e.name) in
  if Hashtbl.length held > 0 && (marked moved_from <> [] || marked moved_to <> []) then flush_held ();
  List.iter (fun e -> if other e moved_to <> None then (said e; delete_entry l e) else unmark e) (marked moved_from);
  List.iter (fun e ->
      (match other e moved_from with
       | Some (lba, s, o) -> said e; set_u8 s o 0xE5; write_sectors lba s
       | None -> ());
      if e.attr land attr_dir <> 0 && e.first >= 2 then set_parent e.first l.dir;
      unmark e) (marked moved_to)

let load d = match Hashtbl.find_opt loaded_dirs d with
  | Some l -> l
  | None ->
    let l = read_dir d in
    if not read_only then finish_moves l;
    if Hashtbl.length loaded_dirs >= 64 then Hashtbl.reset loaded_dirs;
    Hashtbl.replace loaded_dirs d l;
    l

let by_slot a b = compare a.slot b.slot
let entries l = match l.listed with
  | Some es -> es
  | None ->
    let es = List.sort by_slot (Hashtbl.fold (fun _ e es -> e :: es) l.by_slot []) in
    l.listed <- Some es;
    es

(* the tables against the disk read again: after each change, for the tests
   (tests/fat: FATFS_CHECK=1) *)
let checking = Sys.getenv_opt "FATFS_CHECK" <> None
let check_dirs () =
  Hashtbl.iter (fun d l ->
      let n = read_dir d in
      let sorted h = List.sort compare (Hashtbl.fold (fun k v a -> (k, v) :: a) h []) in
      let wrong what = Mynos.log (Printf.sprintf "fatfs: CHECK: a directory's %s are not the disk's\n" what) in
      if not (Bytes.equal l.data n.data) || l.clus <> n.clus then wrong "bytes";
      if entries l <> entries n || sorted l.by_slot <> sorted n.by_slot then wrong "entries";
      if sorted l.by_name <> sorted n.by_name then wrong "names";
      if sorted l.shorts <> sorted n.shorts then wrong "short names";
      Array.iteri (fun k from ->
          let run = ref 0 in
          for i = 0 to min (slots l) (from + k - 1) - 1 do
            let b = u8 l.data (32 * i) in
            if b = 0 || b = 0xE5 then incr run else run := 0;
            if k > 0 && !run >= k && i - k + 1 < from then (run := min_int; wrong "free slots")
          done) l.from) loaded_dirs

let same a b = String.lowercase_ascii a = String.lowercase_ascii b

(* (of two of one name, on a disk with a mistake, the first in the directory) *)
let find l name = match Hashtbl.find_all l.by_name (String.lowercase_ascii name) with
  | [] -> None
  | [ e ] -> Some e
  | e :: es -> Some (List.fold_left (fun a b -> if b.slot < a.slot then b else a) e es)

let entry_dir e = if e.first = 0 then root else Chain e.first

(* the folder of an entry, on a way down through these. One of them again (a
   damaged disk, or one made on purpose): cp -r, find would go round in it for
   ever, so nobody goes in (mynos-9rep) *)
let into above e =
  let d = entry_dir e in
  if List.mem d above then raise (Status Fs.io);
  d

(* the directories on the way to a path, its own first, and its last name *)
let way_to path =
  let parts = List.filter (fun s -> s <> "") (String.split_on_char '/' path) in
  match List.rev parts with
  | [] -> raise (Status invalid)
  | last :: rev_dirs ->
    let way =
      List.fold_left (fun above name ->
          match find (load (List.hd above)) name with
          | Some e when e.attr land attr_dir <> 0 -> into above e :: above
          | Some _ -> raise (Status not_dir)
          | None -> raise (Status not_found))
        [ root ] (List.rev rev_dirs) in
    (way, last)
let parent path = let way, last = way_to path in (List.hd way, last)

(* whether the way to a path goes through this directory (its first
   cluster): an entry of that path is inside it, however deep *)
let through first path =
  let rec go d = function
    | [] | [ _ ] -> false
    | name :: rest ->
      match find (load d) name with
      | Some e when e.attr land attr_dir <> 0 -> e.first = first || go (entry_dir e) rest
      | _ -> false in
  go root (List.filter (fun s -> s <> "") (String.split_on_char '/' path))

(* the directory named by a path ("" is the root) *)
let directory path =
  if String.for_all (fun c -> c = '/') path then root
  else
    let way, name = way_to path in
    match find (load (List.hd way)) name with
    | Some e when e.attr land attr_dir <> 0 -> into way e
    | Some _ -> raise (Status not_dir)
    | None -> raise (Status not_found)

(* ---- new entries ---- *)

let short_chars = "!#$%&'()-@^_`{}~"
let short_char c =
  (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || String.contains short_chars c

let split_ext name =
  match String.rindex_opt name '.' with
  | Some i when i > 0 -> (String.sub name 0 i, String.sub name (i + 1) (String.length name - i - 1))
  | _ -> (name, "")

(* the 11-byte short name and NT case flags when the name fits 8.3 *)
let fits_short name =
  let base, ext = split_ext name in
  let uniform s = s = String.lowercase_ascii s || s = String.uppercase_ascii s in
  let valid s = String.for_all short_char (String.uppercase_ascii s) in
  if base <> "" && String.length base <= 8 && String.length ext <= 3
     && valid base && valid ext && uniform base && uniform ext
     && not (String.contains base '.') then
    let pad s n = s ^ String.make (n - String.length s) ' ' in
    let flags =
      (if base <> String.uppercase_ascii base then 0x08 else 0)
      lor (if ext <> String.uppercase_ascii ext then 0x10 else 0) in
    Some (pad (String.uppercase_ascii base) 8 ^ pad (String.uppercase_ascii ext) 3, flags)
  else None

(* a short alias BASIS~N.EXT, unique in the directory *)
let short_alias l name =
  let base, ext = split_ext name in
  let clean s n =
    let s = String.uppercase_ascii s in
    let b = Buffer.create n in
    String.iter (fun c -> if Buffer.length b < n && short_char c then Buffer.add_char b c) s;
    Buffer.contents b in
  let base = clean base 6 and ext = clean ext 3 in
  let base = if base = "" then "FILE" else base in
  (* the aliases taken, in a table: a list searched for each try
     made the 5000 man pages of a folder (openssl's) cost billions of
     comparisons (mynos-35jc) *)
  let taken = l.shorts in
  let alias base n =
    let tail = "~" ^ string_of_int n in
    let b = String.sub base 0 (min (String.length base) (8 - String.length tail)) ^ tail in
    b ^ String.make (8 - String.length b) ' ' ^ ext ^ String.make (3 - String.length ext) ' ' in
  let rec free base n last =
    if n > last then None
    else let raw = alias base n in
      if Hashtbl.mem taken raw then free base (n + 1) last else Some raw in
  (* BASIS~1 to ~4, then, as Windows and Linux do, two letters of the basis
     and four hexadecimal digits of the long name's hash: names that begin
     alike (EVP_PKEY_...) do not try ~1, ~2... up to their number *)
  match free base 1 4 with
  | Some raw -> raw
  | None ->
    let hashed = String.sub base 0 (min 2 (String.length base))
                 ^ Printf.sprintf "%04X" (Hashtbl.hash name land 0xFFFF) in
    match free hashed 1 max_int with Some raw -> raw | None -> raise (Status no_space)

(* the first k free slots in a row, the directory grown if there are none *)
let rec free_slots l k =
  let n = slots l in
  let free i = let b = u8 l.data (32 * i) in b = 0 || b = 0xE5 in
  let rec scan i run =
    if i >= n then None
    else if free i then (if run + 1 = k then Some (i - k + 1) else scan (i + 1) (run + 1))
    else scan (i + 1) 0 in
  match scan l.from.(k) 0, l.dir with
  | Some s, _ -> s
  | None, Root16 -> raise (Status no_space)
  | None, Chain _ ->
    l.from.(k) <- max l.from.(k) (n - k + 1);
    let c = alloc_cluster () in
    zero_cluster c;
    set_fat l.clus.(Array.length l.clus - 1) c;
    flush_fat ();
    l.clus <- Array.append l.clus [| c |];
    l.data <- Bytes.cat l.data (Bytes.make cluster_bytes '\000');
    free_slots l k

(* the first k free slots, at s, are taken: no longer run begins before their end *)
let slots_taken l s k =
  for j = 1 to longest_run do
    if j >= k || (l.from.(j) >= s && l.from.(j) < s + k) then l.from.(j) <- max l.from.(j) (s + k)
  done
(* an entry (and its long name) for name in a directory, not written yet: the
   first slot and the entry's own *)
let new_entry ?(renaming = -1) l name attr first =
  if name = "" || String.length name > 255 || name = "." || name = ".."
     || String.exists (fun c -> c = '/' || c = '\\' || c < ' ') name then
    raise (Status invalid);
  (* the entry being renamed does not count: a new name that differs only
     in case is still that file's *)
  if List.exists (fun e -> e.slot <> renaming)
      (Hashtbl.find_all l.by_name (String.lowercase_ascii name)) then
    raise (Status exists);
  let raw, flags, lfn =
    match fits_short name with
    | Some (raw, flags) -> (raw, flags, [])
    | None ->
      let units = units_of_utf8 name in
      let n = (List.length units + 12) / 13 in
      (* each long entry holds 13 units: the name, a 0, then 0xFFFF *)
      let padded = Array.make (13 * n) 0xFFFF in
      List.iteri (fun i u -> padded.(i) <- u) units;
      if List.length units < 13 * n then padded.(List.length units) <- 0;
      (short_alias l name, 0, List.init n (fun k -> Array.sub padded (13 * k) 13)) in
  if not l.tidy then begin
    let n = slots l in
    let rec ends i = if i >= n || u8 l.data (32 * i) = 0 then i else ends (i + 1) in
    let i = ends 0 in
    if i < n then (Bytes.fill l.data (32 * i) (32 * (n - i)) '\000'; store_range l (32 * i) (32 * n - 1));
    l.tidy <- true
  end;
  let s = free_slots l (List.length lfn + 1) in
  let b = l.data in                            (* (it may have grown) *)
  let short_off = 32 * (s + List.length lfn) in
  Bytes.fill b short_off 32 '\000';
  Bytes.blit_string raw 0 b short_off 11;
  let sum = checksum b short_off in
  let n = List.length lfn in
  List.iteri (fun k units ->                   (* k = 0: the first 13 units *)
      let off = 32 * (s + n - 1 - k) in
      Bytes.fill b off 32 '\000';
      set_u8 b off ((k + 1) lor (if k = n - 1 then 0x40 else 0));
      set_u8 b (off + 11) attr_lfn;
      set_u8 b (off + 13) sum;
      List.iteri (fun j o -> set_u16 b (off + o) units.(j)) lfn_offsets)
    lfn;
  let date, time = fat_now () in
  set_u8 b (short_off + 11) attr;
  set_u8 b (short_off + 12) flags;
  set_u16 b (short_off + 14) time;
  set_u16 b (short_off + 16) date;
  set_u16 b (short_off + 18) date;
  set_u16 b (short_off + 20) (first lsr 16);
  set_u16 b (short_off + 22) time;
  set_u16 b (short_off + 24) date;
  set_u16 b (short_off + 26) (first land 0xFFFF);
  slots_taken l s (n + 1);
  List.iter (indexed l) (decode b s (s + n + 1));
  (s, s + n)

(* the same, written *)
let add_entry d name attr first =
  let l = load d in
  let s, slot = new_entry l name attr first in
  store_range l (32 * s) (32 * slot + 31);
  slot

(* ---- open files ---- *)

(* identity's numbers (below) *)
type ident = { id : int; mutable version : int }

(* a file that is open, once for all who have it open (mynos-jk1q: each
   descriptor had its own size and clusters, so that two programs writing to
   one file wrote over each other, and lost clusters on the disk) *)
type file = {
  mutable fdir : dir;       (* where its entry is *)
  mutable fslot : int;      (* -1: removed, or replaced, while open: it has no
                               name, and goes when the last closes it *)
  mutable first : int;
  mutable size : int;
  mutable clusters : int * int * int array;   (* first, FAT version, its clusters *)
  held : Fsguard.held;                        (* (the same) *)
  mutable locks : Fslock.t;                   (* (while it is open: with the record) *)
  mutable ident : ident option;               (* (a nameless file's) *)
}

type desc = {
  client : int;
  file : file;
  whose : int;              (* its home's user (Homes.owner), for Fstat *)
  pos : int ref;            (* one for those a fork shares *)
  writable : bool;
  append : bool;
  look : bool;              (* Fs.o_look: closed, the locks stay *)
  mapped : bool;            (* Fs.o_mapped *)
  lender : int;             (* the pager's: who lent it *)
  mutable holds : bool;     (* the pager's: the file mapped *)
}

(* a file's clusters, kept while the FAT does not change: not walked again
   at every read *)
let clusters_of (f : file) =
  let first, version, cl = f.clusters in
  if first = f.first && version = !fat_version then cl
  else begin
    let cl = Array.of_list (chain f.first) in
    f.clusters <- (f.first, !fat_version, cl);
    cl
  end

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

(* the file of an entry, if someone has it open. A descriptor of a process
   that ended without closing it (killed while it had the file open) is
   forgotten here, as tmpfs's sweep does: it held the file open for good,
   and its removal and a rename onto it were refused till a restart
   (Ariadne's cookie jar, killed while writing it: mynos-irm9) *)
let alive pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive
  | None -> false
  | exception Mynos.Error _ -> false
let opened d slot =
  let dead = ref [] in
  let f = Hashtbl.fold (fun fd x acc ->
      if x.file.fdir = d && x.file.fslot = slot then
        (if alive x.client then Some x.file else (dead := fd :: !dead; acc))
      else acc) descs None in
  List.iter (Hashtbl.remove descs) !dead;
  f

(* identity's numbers, by the place of a file's entry, for the files somebody
   asked about: forgotten with the entry, never given again *)
let idents : (dir * int, ident) Hashtbl.t = Hashtbl.create 16
let numbers = ref 0
let new_number () = incr numbers; !numbers
let ident_at f =
  if f.fslot >= 0 then Hashtbl.find_opt idents (f.fdir, f.fslot) else f.ident
let ident_of f =
  match ident_at f with
  | Some i -> i
  | None ->
    let i = { id = new_number (); version = new_number () } in
    if f.fslot >= 0 then Hashtbl.replace idents (f.fdir, f.fslot) i else f.ident <- Some i;
    i
let touched f =
  match ident_at f with
  | Some i -> i.version <- new_number ()
  | None -> ()
let forget_ident d slot = Hashtbl.remove idents (d, slot)

(* an open file's name taken away (removed, or another put in its place):
   who has it open goes on with it, as on Unix (a library replaced while
   programs use it: doc/decisions/loader.md, 4) *)
let nameless_files : file list ref = ref []
let take_name f =
  f.ident <- Hashtbl.find_opt idents (f.fdir, f.fslot);
  forget_ident f.fdir f.fslot;
  f.fslot <- -1;
  List.iter unname (chain f.first);
  nameless_files := f :: !nameless_files

(* the nameless files nobody has open any more: their clusters free. Who
   ended without closing counts as closed *)
let last_drop = ref 0.
let drop_nameless () =
  last_drop := Mynos.uptime ();
  let held f = Hashtbl.fold (fun _ x yes -> yes || (x.file == f && alive x.client)) descs false in
  let keep, drop = List.partition held !nameless_files in
  if drop <> [] then begin
    nameless_files := keep;
    let dead = Hashtbl.fold (fun fd x l -> if List.memq x.file drop then fd :: l else l) descs [] in
    List.iter (Hashtbl.remove descs) dead;
    List.iter (fun f -> free_chain f.first; f.first <- 0; f.size <- 0) drop;
    flush_fat ()
  end

(* write back the first cluster, size and time of an open file's entry *)
let update_entry (f : file) =
  if f.fslot >= 0 then begin
    let l = load f.fdir in
    let off = 32 * f.fslot in
    let date, time = fat_now () in
    set_u16 l.data (off + 20) (f.first lsr 16);
    set_u16 l.data (off + 26) (f.first land 0xFFFF);
    set_u32 l.data (off + 28) f.size;
    set_u16 l.data (off + 22) time;
    set_u16 l.data (off + 24) date;
    set_u16 l.data (off + 18) date;
    refresh l f.fslot;
    store_sector l off
  end

(* what writes and new files leave to write: the FAT's changed sectors
   (dirty), the entries of the files written (pending) and the directories'
   sectors with them (held). On the disk once a second, and before any request
   that takes something away or that wants it there (a removal, a rename, a
   folder made, an fsync: [waits], below), which is then written in an order of
   its own. Written after each write, they were three sectors more for 16 KB
   of data (two FATs, the entry), each 1.9 ms of the Pi 500's card programming
   (mynos-yd80); at each open and close, five writes for each small file, 60 ms
   on a USB stick: Emacs has 4380 (mynos-69f2). A power cut meanwhile leaves
   the files as at the last time: the FAT on the disk does not yet give the new
   clusters to them *)
let pending : file list ref = ref []
let last_sync = ref 0.
let owed () = !pending <> [] || !dirty_list <> [] || Hashtbl.length held > 0

(* the entries of the files written, as they are now, in memory *)
let settle () =
  if !pending <> [] then begin
    holding := true;
    Fun.protect ~finally:(fun () -> holding := false) (fun () ->
        List.iter update_entry (List.rev !pending);
        pending := [])
  end

let sync () =
  settle ();
  flush_held ();
  last_sync := Mynos.uptime ()

(* the users' homes (doc/decisions/users.md): the system's disk only *)
let users_file = ref (fun () -> None)
let homes = Homes.make ~service:service_name ~read:(fun () -> !users_file ())
let whose name = if only = None then Homes.owner homes name else 0

let do_open r name =
  let d, last = parent name in
  let writable = r.(3) land o_write <> 0 in
  let l = load d in
  let file =
    match find l last with
    | Some e when e.attr land attr_dir <> 0 -> raise (Status is_dir)
    | Some _ when r.(3) land o_creat <> 0 && r.(3) land o_excl <> 0 ->
      raise (Status exists)
    | Some e ->
      let f = match opened d e.slot with
        | Some f -> f
        | None -> { fdir = d; fslot = e.slot; first = e.first; size = e.size; clusters = (-1, -1, [||]); locks = []; held = Fsguard.not_held (); ident = None } in
      if writable && r.(3) land o_trunc <> 0 && r.(3) land Fs.o_mapped <> 0 && Fsguard.held f.held then raise (Status mapped);
      if writable && r.(3) land o_trunc <> 0 && (f.size > 0 || f.first <> 0) then begin
        (* (the entry first: its clusters free on the disk while it still
           names them would be another file's too, after a cut) *)
        let was = f.first in
        f.first <- 0;
        f.size <- 0;
        touched f;
        update_entry f;
        free_chain was;
        flush_fat ()
      end;
      f
    | None when r.(3) land o_creat <> 0 ->
      (* (FAT keeps one bit of a mode: read only) *)
      holding := true;
      let slot = Fun.protect ~finally:(fun () -> holding := false) (fun () ->
          add_entry d last (if Fs.new_mode r.(3) land 0o222 = 0 then 0x21 else 0x20) 0) in
      { fdir = d; fslot = slot; first = 0; size = 0; clusters = (-1, -1, [||]); locks = []; held = Fsguard.not_held (); ident = None }
    | None -> raise (Status not_found) in
  let f = { client = r.(1); file; whose = 0; pos = ref 0; writable; append = r.(3) land o_append <> 0;
            look = r.(3) land Fs.o_look <> 0; mapped = r.(3) land Fs.o_mapped <> 0; lender = 0; holds = false } in
  let fd = new_fd () in
  Hashtbl.replace descs fd f;
  fd

let owned r =
  match Hashtbl.find_opt descs r.(2) with
  | None -> raise (Status not_open)
  | Some f when f.client <> r.(1) -> raise (Status denied)
  | Some f -> f

(* n bytes of a file from pos *)
let read_file f n =
  let n = max 0 (min n (f.file.size - !(f.pos))) in
  let cl = clusters_of f.file in
  let buf = Bytes.create n in
  let rec go done_ =
    if done_ < n then begin
      let p = !(f.pos) + done_ in
      let idx = p / cluster_bytes and o = p mod cluster_bytes in
      (* the clusters that follow each other on the disk, from idx: one read *)
      let last = (!(f.pos) + n - 1) / cluster_bytes in
      let j = ref idx in
      while !j < last && cl.(!j + 1) = cl.(!j) + 1 do incr j done;
      let run = read_sectors (cluster_lba cl.(idx)) ((!j - idx + 1) * spc) in
      let k = min (n - done_) (Bytes.length run - o) in
      Bytes.blit run o buf done_ k;
      go (done_ + k)
    end in
  go 0;
  f.pos := !(f.pos) + n;
  Bytes.to_string buf

(* data into a file at pos. The chain is the open file's (clusters_of),
   grown at its end: not walked again, nor appended to one cluster at a
   time, at every write. Clusters that follow each other on the disk are
   written in one request (Block.write cuts it to max_count sectors), and
   of them only the sectors the data is in (a cluster rewritten whole
   wrote each 32 KB cluster twice, for writes of 16 KB, mynos-yd80); a
   sector written in part keeps what was there before *)
let rec write_file d data =
  let f = d.file in
  if d.append then d.pos := f.size;
  (* past the end, in a later cluster: zeros to the end of the last one,
     which held what was on the disk there *)
  if !(d.pos) / cluster_bytes > f.size / cluster_bytes && f.size mod cluster_bytes <> 0 then
    ignore (write_file { d with pos = ref f.size; append = false }
              (String.make (cluster_bytes - f.size mod cluster_bytes) '\000'));
  let n = String.length data in
  if n = 0 then 0
  else begin
    let needed = (!(d.pos) + n + cluster_bytes - 1) / cluster_bytes in
    let cl = clusters_of f in
    let old = Array.length cl in
    let cl =
      if old >= needed then cl
      else begin
        let grown = Array.make needed 0 in
        Array.blit cl 0 grown 0 old;
        for i = old to needed - 1 do
          let c = alloc_cluster () in
          if f.fslot < 0 then unname c;
          if i = 0 then f.first <- c else set_fat grown.(i - 1) c;
          grown.(i) <- c
        done;
        f.clusters <- (f.first, !fat_version, grown);
        grown
      end in
    (* the disk did not take the data: the new clusters given back (the next
       to write gets others: next_free is past them) *)
    let refused () =
      if old < needed then begin
        for i = old to needed - 1 do free_cluster cl.(i) done;
        if old = 0 then f.first <- 0 else (set_fat cl.(old - 1) eoc; if f.fslot < 0 then unname cl.(old - 1));
        f.clusters <- (-1, -1, [||])
      end;
      raise (Status Fs.io) in
    (try
    (* new clusters before the written range (after a seek past the end)
       hold zeros *)
    for i = old to !(d.pos) / cluster_bytes - 1 do write_data (cluster_lba cl.(i)) (Bytes.make cluster_bytes '\000') done;
    let last = (!(d.pos) + n - 1) / cluster_bytes in
    let idx = ref (!(d.pos) / cluster_bytes) in
    while !idx <= last do
      (* the run of clusters that follow each other on the disk *)
      let j = ref !idx in
      while !j < last && cl.(!j + 1) = cl.(!j) + 1 do incr j done;
      (* the bytes written there: the data, and before it, in its first
         cluster, the zeros from the end of the file *)
      let run = !idx * cluster_bytes and run_end = (!j + 1) * cluster_bytes in
      let lo = max run (if f.size < !(d.pos) then max f.size (!(d.pos) / cluster_bytes * cluster_bytes) else !(d.pos))
      and hi = min run_end (!(d.pos) + n) in
      (* their sectors, whole: a sector written in part keeps what was
         there before (zeros past the end of the file) *)
      let a = lo / bps * bps and b = (hi + bps - 1) / bps * bps in
      let buf = Bytes.make (b - a) '\000' in
      let keep s =
        let ci = s / cluster_bytes in
        if s < f.size && ci < old then begin
          let c = read_sectors (cluster_lba cl.(ci) + s mod cluster_bytes / bps) 1 in
          let z = f.size - s in
          if z < bps then Bytes.fill c z (bps - z) '\000';
          Bytes.blit c 0 buf (s - a) bps
        end in
      if a < lo then keep a;
      if hi < b && (b - bps > a || a = lo) then keep (b - bps);
      let p = max a !(d.pos) and q = min b (!(d.pos) + n) in
      Bytes.blit_string data (p - !(d.pos)) buf (p - a) (q - p);
      write_data (cluster_lba cl.(!idx) + (a - run) / bps) buf;
      idx := !j + 1
    done
     with Failure _ | Mynos.Error _ -> refused ());
    d.pos := !(d.pos) + n;
    if !(d.pos) > f.size then f.size <- !(d.pos);
    touched f;
    if not (List.memq f !pending) then pending := f :: !pending;
    if Mynos.uptime () -. !last_sync >= 1.0 then sync ();
    n
  end

let do_mkdir name =
  let d, last = parent name in
  let c = alloc_cluster () in
  let b = Bytes.make cluster_bytes '\000' in
  let date, time = fat_now () in
  let dot off raw first =
    Bytes.blit_string raw 0 b off 11;
    set_u8 b (off + 11) attr_dir;
    set_u16 b (off + 14) time;
    set_u16 b (off + 16) date;
    set_u16 b (off + 20) (first lsr 16);
    set_u16 b (off + 22) time;
    set_u16 b (off + 24) date;
    set_u16 b (off + 26) (first land 0xFFFF) in
  let parent_cluster = match d with Chain p when p <> root_cluster -> p | _ -> 0 in
  dot 0 ".          " c;
  dot 32 "..         " parent_cluster;
  forget_dir (Chain c);
  write_cluster c b;
  flush_fat ();
  (try ignore (add_entry d last attr_dir c)
   with e -> free_chain c; flush_fat (); raise e)

let remove name ~want_dir =
  let d, last = parent name in
  match find (load d) last with
  | None -> raise (Status not_found)
  | Some e ->
    let dir = e.attr land attr_dir <> 0 in
    if want_dir && not dir then raise (Status not_dir);
    if (not want_dir) && dir then raise (Status is_dir);
    if dir && Hashtbl.length (load (entry_dir e)).by_slot > 0 then raise (Status not_empty);
    (match opened d e.slot with
     | Some f -> delete_entry (load d) e; take_name f
     | None -> delete_entry (load d) e; forget_ident d e.slot;
       if dir then forget_dir (entry_dir e);
       free_chain e.first);
    flush_fat ()

(* rename (or move) an entry; an existing file of the new name goes *)
let do_rename name target =
  let target =
    match String.index_opt target '\000' with
    | Some n -> String.sub target 0 n
    | None -> target in
  let d, last = parent name in
  let d2, last2 = parent target in
  match find (load d) last with
  | None -> raise (Status not_found)
  | Some e ->
    let open_ = opened d e.slot in
    if d = d2 && same last last2 && last = last2 then ()
    else begin
      let moving_dir = e.attr land attr_dir <> 0 in
      (* a directory moved inside itself, at any depth, would be lost with
         all it holds: nothing would lead to it (mynos-0bvw.7; only its own
         entries were looked at) *)
      if moving_dir then ignore (directory name);
      if moving_dir && through e.first target then raise (Status invalid);
      let over = match find (load d2) last2 with
        | Some t when d = d2 && t.slot = e.slot -> None   (* only the case *)
        (* (a directory in the place of an empty one, which goes: POSIX) *)
        | Some t when t.attr land attr_dir <> 0 && moving_dir -> remove target ~want_dir:true; None
        | Some t when t.attr land attr_dir <> 0 -> raise (Status is_dir)
        | Some _ when moving_dir -> raise (Status not_dir)
        (* a file in the place of another: in its entry, so that the name is
           there all the time, the old file's or the new one's (a file saved:
           Save). Its clusters go at the end *)
        | Some t when t.name = last2 -> Some t
        | Some _ -> remove target ~want_dir:false; None
        | None -> None in
      (* (from here the two directories are these: what is not written yet is
         in them alone) *)
      let l = load d in
      let l2 = if d = d2 then l else load d2 in
      let e = match find l last with Some e -> e | None -> raise (Status not_found) in
      let first2, slot = match over with
        | Some t -> t.slot, t.slot
        | None -> new_entry ~renaming:(if d = d2 then e.slot else -1) l2 last2 e.attr e.first in
      let freed = match over with
        | None -> 0
        | Some t ->
          (match opened d2 t.slot with
           | Some f -> take_name f; 0
           | None -> t.first) in
      let off = 32 * e.slot and off2 = 32 * slot in
      (* its dates, first cluster and size; of these the ones that marks take *)
      set_u8 l2.data (off2 + 11) (u8 l.data (off + 11));
      Bytes.blit l.data (off + 13) l2.data (off2 + 13) 19;
      let dates = Bytes.sub l.data (off + 13) 7 in
      refresh l2 slot;
      let one = sector_at l off = sector_at l2 off2 in
      if one then
        (* (the new long name's part before that sector, whose write does both) *)
        for s = 32 * first2 / bps to off2 / bps - 1 do store_sector l2 (s * bps) done
      else begin
        mark l e.slot moved_from l2 slot;
        mark l2 slot moved_to l e.slot;
        store_sector l off;
        store_range l2 (32 * first2) (off2 + 31)
      end;
      (* the old entry, by its place: by name (case-insensitive) a rename
         that changes only the case would find the new one, delete it, and
         lose the file (mynos-qaw) *)
      delete_entry l e;
      (* (the file is the same at its new place: its number with it, and
         who has it open) *)
      let i = Hashtbl.find_opt idents (d, e.slot) in
      forget_ident d e.slot;
      forget_ident d2 slot;
      Option.iter (Hashtbl.replace idents (d2, slot)) i;
      Option.iter (fun f -> f.fdir <- d2; f.fslot <- slot) open_;
      if moving_dir && d <> d2 then set_parent e.first d2;
      if not one then begin
        Bytes.blit dates 0 l2.data (off2 + 13) 7;
        store_sector l2 off2
      end;
      if over <> None then (free_chain freed; flush_fat ())
    end

(* ---- the service: fs/1 (module Fs), typed IPC ---- *)

(* the file that long: its clusters past the new end freed, or, longer, its
   last byte written (write_file puts zeros before it) *)
let truncate d size =
  let f = d.file in
  if size < 0 then raise (Status invalid);
  if size > f.size then
    ignore (write_file { d with pos = ref (size - 1); append = false } "\000")
  else if size < f.size then begin
    let cl = clusters_of f in
    let keep = (size + cluster_bytes - 1) / cluster_bytes in
    (* (the entry first: see do_open's truncation) *)
    let first = f.first in
    f.size <- size;
    if keep = 0 then f.first <- 0;
    update_entry f;
    f.first <- first;
    if keep < Array.length cl then begin
      (* (and the chain's end on the disk before the clusters past it are free there) *)
      if keep = 0 then f.first <- 0 else (set_fat cl.(keep - 1) eoc; flush_fat ());
      for i = keep to Array.length cl - 1 do free_cluster cl.(i) done;
      f.clusters <- (-1, -1, [||])
    end;
    touched f;
    if not (List.memq f !pending) then pending := f :: !pending;
    sync ()
  end

(* locks: as tmpfs's *)
let lock_alive = function
  | Fslock.Process p -> alive p
  | Fslock.Opened pos -> Hashtbl.fold (fun _ d yes -> yes || (d.pos == pos && alive d.client)) descs false

let close me fd d =
  Hashtbl.remove descs fd;
  let f = d.file in
  if d.holds then Fsguard.let_go f.held d.client;
  if f.locks <> [] then begin
    if not d.look then f.locks <- Fslock.drop f.locks (Fslock.Process me);
    if not (lock_alive (Fslock.Opened d.pos)) then f.locks <- Fslock.drop f.locks (Fslock.Opened d.pos)
  end;
  if f.fslot < 0 then drop_nameless ()

(* as tmpfs's *)
let elsewhere d = if d.mapped && Fsguard.held d.file.held then raise (Status mapped)

(* dates and permissions (doc/decisions/ext2.md, 4): FAT has the last change's
   date, the last reading's day, and one bit, "read only", which here stops
   nobody. The rest is said, not kept: 0755, as Linux mounts a FAT (a Unix
   shell runs from PATH only a file with an x; mynos-7wqy.1) *)
let folder_info = { Fs.mode = 0o040755; uid = 0; gid = 0; size = 0.; links = 1; ino = 0; atime = 0.; mtime = 0.; ctime = 0. }
let info d slot (f : file option) =
  if slot < 0 then
    { folder_info with Fs.mode = 0o100755; links = 0; size = (match f with Some f -> float f.size | None -> 0.) }
  else begin
    let l = load d in
    let b = l.data and off = 32 * slot in
    let mtime =
      if (match f with Some f -> List.memq f !pending | None -> false) then Float.trunc (Mynos.time ())
      else of_fat (u16 b (off + 24)) (u16 b (off + 22)) in
    let attr = u8 b (off + 11) in
    let size = match f with
      | Some f -> float f.size
      | None -> float (u16 b (off + 30)) *. 65536. +. float (u16 b (off + 28)) in
    { folder_info with
      Fs.mode = (if attr land attr_dir <> 0 then 0o040755 else 0o100755) land (if attr land 1 <> 0 then lnot 0o222 else -1);
      size = (if attr land attr_dir <> 0 then 0. else size);
      atime = of_fat (u16 b (off + 18)) 0; mtime; ctime = mtime }
  end

(* where a name is: None, the volume's own folder *)
let entry_of path =
  if List.for_all (fun p -> p = "") (String.split_on_char '/' path) then None
  else begin
    let d, name = parent path in
    match find (load d) name with
    | Some e -> Some (d, e.slot)
    | None -> raise (Status not_found)
  end

let set d slot (c : Fs.change) =
  if slot >= 0 then begin
    let l = load d in
    let b = l.data and off = 32 * slot in
    if c.Fs.to_mode >= 0 && u8 b (off + 11) land attr_dir = 0 then
      set_u8 b (off + 11) (u8 b (off + 11) land lnot 1 lor (if c.Fs.to_mode land 0o222 = 0 then 1 else 0));
    let at v = fat_time (if v = -2. then Mynos.time () else v) in
    if c.Fs.to_atime <> -1. then set_u16 b (off + 18) (fst (at c.Fs.to_atime));
    if c.Fs.to_mtime <> -1. then begin
      let date, time = at c.Fs.to_mtime in
      set_u16 b (off + 22) time;
      set_u16 b (off + 24) date
    end;
    refresh l slot;
    holding := true;
    store_sector l off;
    holding := false
  end

(* whether what is owed is written before this request: those that only look,
   or make a file, close one or set its dates, leave it owed for its second *)
let waits (type a) (q : a Fs.request) = match q with
  | Fs.Open (name, flags) when flags land Fs.o_trunc <> 0 ->
    (match entry_of name with Some _ -> true | None -> false | exception Status _ -> false)
  | Fs.Close fd -> (match Hashtbl.find_opt descs fd with Some d -> d.file.fslot < 0 | None -> false)
  | Fs.List "/" -> true                                   (* (fsync) *)
  | Fs.Open _ | Fs.List _ | Fs.Stat _ | Fs.Access _ | Fs.Set _ | Fs.Space -> false
  | _ -> true

(* what a request changes on the disk (an Open for writing alone, nothing) *)
let changes (type a) (q : a Fs.request) = match q with
  | Fs.Open (_, flags) -> flags land (Fs.o_creat lor Fs.o_trunc) <> 0
  | Fs.Write _ | Fs.Truncate _ | Fs.Remove _ | Fs.Mkdir _ | Fs.Rmdir _ | Fs.Rename _ | Fs.Set _ -> true
  | _ -> false

(* whether who asks wants to know that it is on the disk: a change, a close,
   an fsync (the root listed as "/": libmynos's, and our ticker) *)
let answers_for (type a) (q : a Fs.request) = match q with
  | Fs.Open _ -> false
  | Fs.Close _ | Fs.List "/" -> true
  | q -> changes q

(* something is owed to the disk: tried again, every two seconds at most (one
   that is gone takes its time to say so) *)
let last_try = ref 0. and said = ref false
let owing () =
  let n = Sectors.owes sectors in
  if n > 0 && not !said then begin
    said := true;
    Mynos.log (Printf.sprintf "%s: the disk does not take what is written (%s): nothing is changed till it does" service_name (Sectors.why sectors))
  end;
  if n > 0 && Mynos.uptime () -. !last_try > 2. then begin
    ignore (Sectors.settle sectors);
    last_try := Mynos.uptime ()
  end;
  if !said && Sectors.owes sectors = 0 then begin
    said := false;
    Mynos.log (Printf.sprintf "%s: the disk takes what is written again: all of it is there" service_name)
  end;
  Sectors.owes sectors > 0

let () = users_file := fun () ->
    let me = Mynos.getpid () in
    match do_open [| 0; me; 0; 0; 0 |] "etc/users" with
    | exception Status _ -> None
    | fd ->
      let d = Hashtbl.find descs fd in
      let s = read_file d (min d.file.size 65536) in
      close me fd d;
      Some s

(* the drive ejected (Drives.let_go): `Waits for one that could not be let go,
   until it is taken out *)
let ended : [ `No | `Waits | `Ejected ] ref = ref `No

let eject caller =
  match only with
  | Some device when not boot_partition && not read_only && Drives.may_eject caller ~service:service_name ->
    Drives.not_busy (Hashtbl.fold (fun _ d l ->
        if d.client = Fsguard.pager () then (if d.holds then d.lender :: l else l)
        else if alive d.client then d.client :: l else l) descs []);
    if Sectors.owes sectors > 0 then raise (Status Fs.io);
    let say m = Mynos.log ("fatfs: " ^ m) in
    ended := if Drives.let_go ~eject:(not (Drives.from_disks caller)) ~say ~at:("/mnt/" ^ device) device then `Ejected else `Waits
  | _ -> raise (Status denied)

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (q : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    if !ended <> `No then failwith "not_found: the drive was ejected";
    (* the internal functions take a request as an array: type, client, fd,
       arg1, arg2 *)
    let r ?(fd = 0) ?(a1 = 0) ?(a2 = 0) () = [| 0; me; fd; a1; a2 |] in
    (* a confined caller (an agent's task): its namespace's folders only
       (mynos-ewyy.4) *)
    let id = lazy (Identity.of_pid me) in
    (* (asked by a program of the system's for another process: as if it asked) *)
    let caller, id = match q with
      | Fs.Access (_, _, pid) when pid <> 0 ->
        if (Lazy.force id).Identity.user <> 0 then Fs.fail Fs.denied;
        ({ caller with pid }, lazy (Identity.of_pid pid))
      | _ -> (caller, id) in
    Fsguard.guard caller ~service:service_name q;
    if only = None then (Fsguard.secrets caller ~service:service_name q; Homes.guard homes (Lazy.force id) q)
    (* (a disk with MyNOS installed, seen from a stick: its secrets nobody's) *)
    else if read_only then Fsguard.secrets caller ~service:service_name q;
    if owing () && changes q then Fs.fail Fs.io;
    let answer : a = try
      (match q with
       | Fs.Read _ | Fs.Write _ | Fs.Seek _ | Fs.Ready _ | Fs.Wait _
       | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
       | Fs.Lend _ | Fs.Lent _ | Fs.Fstat _ -> ()
       | _ ->
         settle ();
         if owed () && (waits q || Mynos.uptime () -. !last_sync >= 1.0) then sync ();
         if !nameless_files <> [] && ((match q with Fs.Space -> true | _ -> false) || Mynos.uptime () -. !last_drop > 2.) then drop_nameless ());
      match q with
      | Fs.Open (name, flags) ->
        let fd = do_open (r ~a1:flags ()) name in
        let n = whose name in
        if n <> 0 then Hashtbl.replace descs fd { (Hashtbl.find descs fd) with whose = n };
        fd
      | Fs.Close fd -> close me fd (owned (r ~fd ()))
      | Fs.Read (fd, n) -> let f = owned (r ~fd ()) in elsewhere f; read_file f (min n io_max)
      | Fs.Write (fd, data) ->
        let f = owned (r ~fd ()) in
        if not f.writable then raise (Status denied);
        elsewhere f;
        write_file f data
      | Fs.Seek (fd, offset, whence) ->
        let f = owned (r ~fd ()) in
        let base = match whence with
          | 0 -> 0 | 1 -> !(f.pos) | 2 -> f.file.size | _ -> raise (Status invalid) in
        if base + offset < 0 then raise (Status invalid);
        f.pos := base + offset;
        !(f.pos)
      | Fs.List name ->
        List.map (fun e -> (e.name, if e.attr land attr_dir <> 0 then -1 else e.size))
          (entries (load (directory name)))
      | Fs.Remove name -> remove name ~want_dir:false
      | Fs.Mkdir name -> do_mkdir name
      | Fs.Rmdir name -> remove name ~want_dir:true
      | Fs.Rename (name, target) -> do_rename name target
      | Fs.Space ->
        (* the clusters, and those the FAT says are free (counted once:
           set_fat keeps the count) *)
        if !free_count < 0 then begin
          let free = ref 0 in
          for c = 2 to clusters + 1 do if get_fat c = 0 then incr free done;
          free_count := !free
        end;
        (clusters * (cluster_bytes / 512) / 2, !free_count * (cluster_bytes / 512) / 2)
      | Fs.Truncate (fd, size) ->
        let f = owned (r ~fd ()) in
        if not f.writable then raise (Status denied);
        elsewhere f;
        truncate f size
      | Fs.Ready fd -> ignore (owned (r ~fd ())); Fs.can_read + Fs.can_write
      | Fs.Wait _ -> raise (Status invalid)               (* (tmpfs's pipes') *)
      | Fs.Share (fd, own) ->
        let f = owned (r ~fd ()) in
        let n = new_fd () in
        Hashtbl.replace descs n { f with holds = false; pos = if own then ref !(f.pos) else f.pos };
        n
      | Fs.Take (fd, pid) ->
        (match Hashtbl.find_opt descs fd with
         | None -> raise (Status not_open)
         | Some f ->
           let client = Fsguard.heir ~fd ~caller:me ~owner:f.client pid in
           Hashtbl.replace descs fd { f with client })
      | Fs.Identity fd ->
        let f = owned (r ~fd ()) in
        elsewhere f;
        let i = ident_of f.file in
        (i.id, i.version)
      | Fs.Stat (name, _) ->
        (match entry_of name with None -> folder_info
                                | Some (d, slot) -> let n = whose name in { (info d slot None) with Fs.uid = n; gid = n })
      | Fs.Fstat fd -> let d = owned (r ~fd ()) in
        { (info d.file.fdir d.file.fslot (Some d.file)) with Fs.uid = d.whose; gid = d.whose }
      | Fs.Set ((-1, name, _), c) -> Option.iter (fun (d, slot) -> set d slot c) (entry_of name)
      | Fs.Set ((fd, _, _), c) -> 
        let d = owned (r ~fd ()) in
        Fsguard.may_set caller ~service:service_name ~writable:d.writable;
        set d.file.fdir d.file.fslot c
      | Fs.Link _ | Fs.Symlink _ | Fs.Readlink _ -> raise (Status invalid)
      (* (who may: said above, by Homes; FAT has no more to say) *)
      | Fs.Access (name, _, _) -> ignore (entry_of name)
      | Fs.Finish -> if me <> 1 then eject caller              (* (written above) *)
      | Fs.Lend fd ->
        let f = owned (r ~fd ()) in
        let client = Fsguard.pager () in
        if client < 0 then raise (Status invalid);
        let n = new_fd () in
        Hashtbl.replace descs n { f with client; lender = me; mapped = false; append = false; look = true;
                                         holds = false; pos = ref 0 };
        n
      | Fs.Lent (fd, hold) ->
        let f = owned (r ~fd ()) in
        if me <> Fsguard.pager () then raise (Status denied);
        if hold && not f.holds then (f.holds <- true; Fsguard.hold f.file.held me);
        (f.lender, f.writable)
      | Fs.Lock (fd, how, bytes) ->
        let d = owned (r ~fd ()) in
        let locks, reply = Fslock.ask d.file.locks ~alive:lock_alive ~pid:me ~opened:d.pos how bytes in
        Option.iter (fun l -> d.file.locks <- l) locks;
        reply
    with
    | Status st -> Fs.fail st
    (* (stopped midway: the directories are read again) *)
    | Invalid_argument e -> Hashtbl.reset loaded_dirs; Mynos.log ("fatfs: " ^ e); Fs.fail Fs.invalid
    | (Out_of_memory | Stack_overflow | Not_found | Failure _) as e -> Hashtbl.reset loaded_dirs; raise e in
    if checking && changes q then check_dirs ();
    if Sectors.owes sectors > 0 && (ignore (owing ()); answers_for q) then Fs.fail Fs.io;
    answer }

(* once a second while writes leave something to write: a request to
   ourselves (the root listed), which writes it before it is answered. A
   program that ends without closing its file (C's exit, OCaml's
   at_exit: flushed, not closed) leaves it a second at most. The same for
   the nameless files of programs that ended *)
let ticker () =
  let client = ref None in
  while true do
    (* (what is owed waits 1.25 s at most) *)
    Mynos.sleep (if owed () then 0.25 else 1.0);
    if Sectors.owes sectors > 0
    || (owed () && Mynos.uptime () -. !last_sync >= 1.0)
    || (!nameless_files <> [] && Mynos.uptime () -. !last_drop > 5.) then
      try
        let c = match !client with
          | Some c -> c
          | None -> let c = Fs.connect service_name in client := Some c; c in
        ignore (Fs.call c (Fs.List "/"))
      with _ -> client := None
  done

(* this drive's fatfs: mounted once its name is registered, unmounted and
   ended when the drive is gone *)
let say m = Mynos.log ("fatfs: " ^ m)

let mount_and_watch dev_name =
  let at = if boot_partition then "/boot" else "/mnt/" ^ dev_name in
  (* (another fatfs of this drive's there first, the imager's or the
     watch's: this one goes, and mounts nothing over that one's) *)
  let rec ours n =
    match List.find_opt (fun (name, _, _) -> name = service_name) (Mynos.registered ()) with
    | Some (_, _, pid) -> pid = Mynos.getpid ()
    | None -> n > 0 && (Mynos.sleep 0.05; ours (n - 1)) in
  if not (ours 200) then begin
    say (Printf.sprintf "%s: served by another fatfs already: this one ends" service_name);
    exit 0
  end;
  Drives.mount ~say at service_name ~ro:read_only;
  let d = Block.connect ~service:dev_name () in
  let rec gone n =
    if n = 0 then true
    else match Block.read d 0 1 with
      | _ -> false
      | exception _ -> Mynos.sleep 0.5; gone (n - 1) in
  while not (!ended = `Ejected || gone 3) do Mynos.sleep 2. done;
  if !ended = `No then begin
    (try Mount.call (Mount.Umount at) with _ -> ());
    say (Printf.sprintf "%s gone: %s unmounted" dev_name at)
  end;
  Mynos.sleep 0.2;                          (* (the answer to who ejected it gone out) *)
  exit 0

let () =
  ignore (Thread.create ticker ());
  Mynos.log (Printf.sprintf "fatfs: FAT%d, %d clusters of %d bytes, a cache of %d KB, service fs/1 as %s"
               (if fat32 then 32 else 16) clusters cluster_bytes (Sectors.kb sectors) service_name);
  ignore (Domain.spawn (fun () ->
      match only with
      | None ->
        (* (fstab's "disk" is this one: mountd puts the name everywhere) *)
        Drives.mount ~say "/mnt/disk0" service_name ~ro:false;
        Drives.watch ~say ~taken
      | Some d -> mount_and_watch d));
  Fs.serve service_name handle
