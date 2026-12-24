(* fatfs: the FAT filesystem of the disk, written in OCaml. Programs see it
   as /home/user (libmynos sends /home/user/PATH here as PATH). It reads and writes
   the disk through the block service of the ATA driver (module Block), and
   speaks fs/1, the protocol of the file services (module Fs,
   mynos-lib/include/mynos_fs.h), over typed IPC.

   FAT16 and FAT32, as made by mkfs.fat; directories; 8.3 names (with the
   lower-case flags of Windows NT) and VFAT long names, read and written.
   The whole FAT is kept in memory. Data goes to the disk when it is
   written, only the sectors it is in; the FAT's changed sectors (to
   every copy) and the files' entries go before any request but a read, a
   write or a seek (a close, an open, a listing), during writes once a
   second, and a second after the last write: a power cut leaves a file
   as it was a second before, the disk consistent (sync, below). The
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

(* the disk: ata's (ata0), a virtio disk's (vblk0, vblkd), a Raspberry
   Pi's SD card (sd0, sdhcid) or a USB drive's medium (usb0, umsd: a Pi
   started from a USB drive; sdhcid then leaves sd0 alone) *)
let disks = [ "ata0"; "vblk0"; "sd0"; "usb0" ]

(* fatfs.byte DEVICE: the FAT volume of that block service only, as the
   service fatfs-DEVICE, mounted at /mnt/DEVICE while the drive is there
   (mynos-ewyy.3: a USB stick put in while MyNOS runs). The system's fatfs,
   without an argument, starts one for each other drive that comes *)
let only = if Array.length Sys.argv > 1 then Some Sys.argv.(1) else None
let service_name = match only with Some d -> "fatfs-" ^ d | None -> "fatfs"

(* a FAT volume on it: the whole disk, or a FAT partition of its MBR (a
   laptop's own disk, NTFS, before the USB stick in the list: the Samsung
   N510's, mynos-gx3x.11) *)
let has_fat d =
  match Bytes.of_string (Block.read d 0 1) with
  | s0 ->
    (u16 s0 11 = 512 && List.mem (u8 s0 13) [1; 2; 4; 8; 16; 32; 64; 128]
     && (u8 s0 16 = 1 || u8 s0 16 = 2))
    || (u16 s0 510 = 0xAA55
        && List.exists (fun i -> List.mem (u8 s0 (446 + 16 * i + 4)) [0x01; 0x04; 0x06; 0x0B; 0x0C; 0x0E])
             [0; 1; 2; 3])
  | exception _ -> false

(* the block services there, with their names *)
let connected_named () =
  List.filter_map (fun s ->
      match Block.connect ~service:s () with
      | d -> Some (s, d)
      | exception _ -> None) (match only with Some d -> [ d ] | None -> disks)

let connected () = List.map snd (connected_named ())

(* the name of the disk taken (the drives the system's fatfs leaves to
   others: mynos-ewyy.3) *)
let taken = ref ""

(* the label of the disk's FAT volume (the whole disk's, or its first FAT
   partition's): MyNOS's disks say MYNOS (tools/make-usb-pc.sh,
   make-sd-raspi.sh, grow-disk.sh, the tests' images) *)
let label d =
  try
    let s0 = Bytes.of_string (Block.read d 0 1) in
    let whole = u16 s0 11 = 512 && (u8 s0 16 = 1 || u8 s0 16 = 2) in
    let rec first i =
      if i = 4 then -1
      else let e = 446 + 16 * i in
        if List.mem (u8 s0 (e + 4)) [0x01; 0x04; 0x06; 0x0B; 0x0C; 0x0E] then u32 s0 (e + 8)
        else first (i + 1) in
    let at = if whole then 0 else if u16 s0 510 = 0xAA55 then first 0 else -1 in
    if at < 0 then ""
    else
      let b = Bytes.of_string (Block.read d at 1) in
      let fat32 = u16 b 22 = 0 in            (* (sectors per FAT 0: FAT32's place) *)
      String.trim (Bytes.sub_string b (if fat32 then 71 else 43) 11)
  with _ -> ""

(* the disk: the first whose FAT volume is MyNOS's (labelled MYNOS), else,
   at the last try, the first with a FAT volume. A laptop's own disk may
   have a FAT partition of its own (Windows', a maker's recovery): MyNOS
   started from its USB stick took the stick's, not the laptop's, once ata
   found disks on more places than the primary's master (the Aspire One,
   2026-12) *)
let usb_here () = match Mynos.lookup "usb" with _ -> true | exception Mynos.Error _ -> false

(* usbd there, or still starting (its process alive, its service not yet
   registered): a USB drive may come *)
let usb_may_come () =
  usb_here () || (try List.exists (fun p -> p.Mynos.name = "usbd") (Mynos.processes ()) with _ -> false)

(* (waited for only where a USB drive may still come: without usbd, a FAT
   disk is taken at once, labelled or not: the tests' disks, a QEMU's; and
   a drive asked for by name) *)
let rec device ?(any = false) tries =
  let named = connected_named () in
  match List.find_opt (fun (_, d) -> has_fat d && label d = "MYNOS") named with
  | Some (s, d) -> taken := s; d
  | None ->
    let fat = List.find_opt (fun (_, d) -> has_fat d) named in
    match fat with
    | Some (s, d) when any || only <> None || not (usb_may_come ()) -> taken := s; d
    | _ ->
      if tries > 0 then (Mynos.sleep 0.1; device ~any (tries - 1))
      else raise (Mynos.Error ("no disk", -1))

(* no block service after 10 s, 30 s if there is USB (a drive's medium is
   found a few seconds after usbd starts, later for a card reader's slots):
   no disk (ata found none, or is not there). Ending with 0 says so to
   init, which then does not start fatfs again five times (mynos-f2d) *)
let dev =
  let found ?any tries = match device ?any tries with d -> Some d | exception Mynos.Error _ -> None in
  match found 100 with
  | Some d -> d
  | None ->
    match (if usb_here () then found 200 else None) with
    | Some d -> d
    | None ->
      match found ~any:true 0 with             (* no MYNOS volume: any FAT one *)
      | Some d -> d
      | None ->
      match connected_named () with
      | (s, d) :: _ -> taken := s; d    (* none with FAT: the first, as before *)
      | [] ->
        Mynos.log (if only = None then "fatfs: no disk (no block service): no /mnt/disk0\n"
                   else "fatfs: no FAT volume on " ^ service_name ^ "\n");
        exit 0

(* where the volume starts: sector 0 if the disk is the volume (mkfs.fat
   on the whole disk: MyNOS's disk images), else the first FAT
   partition of its partition table (an MBR: a real SD card's, which a
   Raspberry Pi's firmware wants) *)
let base =
  let s0 = Bytes.of_string (Block.read dev 0 1) in
  let volume = u16 s0 11 = 512 && List.mem (u8 s0 13) [1; 2; 4; 8; 16; 32; 64; 128]
               && (u8 s0 16 = 1 || u8 s0 16 = 2) in
  let rec first i =
    if i = 4 then 0
    else
      let e = 446 + 16 * i in
      if List.mem (u8 s0 (e + 4)) [0x01; 0x04; 0x06; 0x0B; 0x0C; 0x0E] then u32 s0 (e + 8)
      else first (i + 1) in
  if volume || u16 s0 510 <> 0xAA55 then 0 else first 0

let boot = Bytes.of_string (Block.read dev base 1)
let bps = u16 boot 11
let spc = u8 boot 13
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

let () =
  if bps <> 512 || spc = 0 || clusters < 4085 then
    failwith "fatfs: not a FAT16 or FAT32 volume of 512-byte sectors"

(* ---- the sectors, through a cache (Sectors: a 128th of the RAM, written
   through) ---- *)

let sectors = Sectors.make dev ~base
let read_sectors = Sectors.read sectors
(* the FAT, the directories: what the disk does not take is owed to it, and
   nothing is changed meanwhile (the handler). A file's data: refused, and who
   writes is told (write_file) *)
let write_sectors = Sectors.write_owing sectors
let write_data = Sectors.write sectors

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

(* FAT32 entries have 28 bits: the top 4 are kept *)
let set_fat c v =
  if fat32 then begin
    set_u16 fat (4 * c) (v land 0xFFFF);
    set_u16 fat (4 * c + 2)
      ((u16 fat (4 * c + 2) land 0xF000) lor ((v lsr 16) land 0x0FFF))
  end else set_u16 fat (2 * c) v;
  incr fat_version;
  fat_dirty c

(* the clusters of files removed while open (below): theirs in memory until
   the last who has the file closes it, free already on the disk, where
   nothing leads to them. So a machine that stops meanwhile loses nothing *)
let nameless : (int, unit) Hashtbl.t = Hashtbl.create 16
let unname c = Hashtbl.replace nameless c (); fat_dirty c

(* write the changed sectors of the FAT to every copy *)
let flush_fat () =
  let entry = if fat32 then 4 else 2 in
  List.iter (fun i ->
      let s = Bytes.sub fat (i * bps) bps in
      if Hashtbl.length nameless > 0 then
        for k = 0 to bps / entry - 1 do
          if Hashtbl.mem nameless (i * bps / entry + k) then begin
            set_u16 s (entry * k) 0;
            if fat32 then set_u16 s (4 * k + 2) (u16 s (4 * k + 2) land 0xF000)
          end
        done;
      for k = 0 to nfats - 1 do write_sectors (reserved + k * fat_size + i) s done;
      dirty.(i) <- false)
    (List.sort_uniq compare !dirty_list);
  dirty_list := []

let next_free = ref 2

let alloc_cluster () =
  let rec find c n =
    if n = 0 then raise (Status no_space)
    else
      let c = if c >= clusters + 2 then 2 else c in
      if get_fat c = 0 then c else find (c + 1) (n - 1) in
  let c = find !next_free clusters in
  set_fat c eoc;
  next_free := c + 1;
  c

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

(* FAT32: the free-cluster hints become "unknown", as we change the FAT *)
let () =
  if fat32 then begin
    let fsinfo = u16 boot 48 in
    if fsinfo > 0 && fsinfo < reserved then begin
      let s = read_sectors fsinfo 1 in
      if u16 s 0 = 0x5252 && u16 s 2 = 0x4161 then begin   (* "RRaA" *)
        List.iter (fun o -> set_u16 s o 0xFFFF) [ 488; 490; 492; 494 ];
        write_sectors fsinfo s
      end
    end
  end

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

type loaded = { dir : dir; clus : int list; data : Bytes.t }

let load d =
  match d with
  | Root16 -> { dir = d; clus = []; data = read_sectors root_start root_sectors }
  | Chain c ->
    let cl = chain c in
    { dir = d; clus = cl; data = Bytes.concat Bytes.empty (List.map read_cluster cl) }

let store l =
  match l.dir with
  | Root16 -> write_sectors root_start l.data
  | Chain _ ->
    List.iteri (fun i c -> write_cluster c (Bytes.sub l.data (i * cluster_bytes) cluster_bytes))
      l.clus

(* only the sector holding byte [off] of the directory: a file's entry
   changes at each of its writes, and the whole directory written each
   time made most of a small write's requests (mynos-ro7) *)
let store_sector l off =
  let s = off / bps in
  let lba = match l.dir with
    | Root16 -> root_start + s
    | Chain _ ->
      let per = cluster_bytes / bps in
      cluster_lba (List.nth l.clus (s / per)) + s mod per in
  write_sectors lba (Bytes.sub l.data (s * bps) bps)

let slots l = Bytes.length l.data / 32

type entry = {
  name : string;          (* long name, or the short one *)
  attr : int;
  first : int;            (* first cluster *)
  size : int;
  slot : int;             (* slot of the 8.3 entry *)
  first_slot : int;       (* first slot of its long name entries *)
}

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

(* the entries of a loaded directory, without "." and ".." *)
let entries l =
  let b = l.data in
  let rec go i lfn lfn_start lfn_sum acc =
    if i >= slots l then List.rev acc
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
            name = (if long_ok then utf8_of_units lfn else short);
            attr;
            first = u16 b (off + 26) lor (if fat32 then u16 b (off + 20) lsl 16 else 0);
            size = u32 b (off + 28);
            slot = i;
            first_slot = (if long_ok then lfn_start else i);
          } in
          let acc = if short = "." || short = ".." then acc else e :: acc in
          go (i + 1) [] (-1) 0 acc
        end in
  go 0 [] (-1) 0 []

let same a b = String.lowercase_ascii a = String.lowercase_ascii b

let find l name = List.find_opt (fun e -> same e.name name) (entries l)

let entry_dir e = if e.first = 0 then root else Chain e.first

(* the directory containing a path, and the last name of the path *)
let parent path =
  let parts = List.filter (fun s -> s <> "") (String.split_on_char '/' path) in
  match List.rev parts with
  | [] -> raise (Status invalid)
  | last :: rev_dirs ->
    let d =
      List.fold_left (fun d name ->
          match find (load d) name with
          | Some e when e.attr land attr_dir <> 0 -> entry_dir e
          | Some _ -> raise (Status not_dir)
          | None -> raise (Status not_found))
        root (List.rev rev_dirs) in
    (d, last)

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
    let d, name = parent path in
    match find (load d) name with
    | Some e when e.attr land attr_dir <> 0 -> entry_dir e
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
  let taken =
    List.map (fun e -> String.sub (Bytes.sub_string l.data (32 * e.slot) 11) 0 11)
      (entries l) in
  let rec try_n n =
    let tail = "~" ^ string_of_int n in
    let b = String.sub base 0 (min (String.length base) (8 - String.length tail)) ^ tail in
    let raw = b ^ String.make (8 - String.length b) ' ' ^ ext ^ String.make (3 - String.length ext) ' ' in
    if List.mem raw taken then try_n (n + 1) else raw in
  try_n 1

(* free consecutive slots in a directory, growing it if needed *)
let rec free_slots l k =
  let n = slots l in
  let free i = let b = u8 l.data (32 * i) in b = 0 || b = 0xE5 in
  let rec scan i run =
    if i >= n then None
    else if free i then (if run + 1 = k then Some (i - k + 1) else scan (i + 1) (run + 1))
    else scan (i + 1) 0 in
  match scan 0 0, l.dir with
  | Some s, _ -> (l, s)
  | None, Root16 -> raise (Status no_space)
  | None, Chain _ ->
    let c = alloc_cluster () in
    zero_cluster c;
    set_fat (List.nth l.clus (List.length l.clus - 1)) c;
    flush_fat ();
    free_slots (load l.dir) k

(* write an entry (and its long name) for name in directory d *)
let add_entry ?(renaming = -1) d name attr first =
  if name = "" || String.length name > 255 || name = "." || name = ".."
     || String.exists (fun c -> c = '/' || c = '\\' || c < ' ') name then
    raise (Status invalid);
  let l = load d in
  (* the entry being renamed does not count: a new name that differs only
     in case is still that file's *)
  if List.exists (fun e -> same e.name name && e.slot <> renaming) (entries l) then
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
  let l, s = free_slots l (List.length lfn + 1) in
  let b = l.data in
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
  store l;
  s + n

(* mark an entry and its long name entries deleted *)
let delete_entry d e =
  let l = load d in
  for i = e.first_slot to e.slot do set_u8 l.data (32 * i) 0xE5 done;
  store l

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
let next_fd = ref 3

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
    store_sector l off
  end

(* what writes leave to write: the FAT's changed sectors (dirty) and the
   entries of the files written, put on the disk before any request but
   a read, a write or a seek (a close, an open, a listing...), and during
   writes once a second. Written after each write, they were three
   sectors more for 16 KB of data (two FATs, the entry), each 1.9 ms of
   the Pi 500's card programming (mynos-yd80). A power cut meanwhile
   leaves the file as at the last time: the FAT on the disk does not yet
   give the new clusters to it *)
let pending : file list ref = ref []
let last_sync = ref 0.

let sync () =
  flush_fat ();
  List.iter update_entry (List.rev !pending);
  pending := [];
  last_sync := Mynos.uptime ()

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
      let slot = add_entry d last 0x20 0 in
      { fdir = d; fslot = slot; first = 0; size = 0; clusters = (-1, -1, [||]); locks = []; held = Fsguard.not_held (); ident = None }
    | None -> raise (Status not_found) in
  let f = { client = r.(1); file; pos = ref 0; writable; append = r.(3) land o_append <> 0;
            look = r.(3) land Fs.o_look <> 0; mapped = r.(3) land Fs.o_mapped <> 0; lender = 0; holds = false } in
  let fd = !next_fd in
  incr next_fd;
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
    if dir && entries (load (entry_dir e)) <> [] then raise (Status not_empty);
    (match opened d e.slot with
     | Some f -> delete_entry d e; take_name f
     | None -> delete_entry d e; forget_ident d e.slot; free_chain e.first);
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
      if moving_dir && through e.first target then raise (Status invalid);
      (match find (load d2) last2 with
       | Some t when d = d2 && t.slot = e.slot -> ()   (* only the case *)
       | Some t when t.attr land attr_dir <> 0 -> raise (Status is_dir)
       | Some _ when moving_dir -> raise (Status not_dir)
       | Some _ -> remove target ~want_dir:false
       | None -> ());
      let e = match find (load d) last with Some e -> e | None -> raise (Status not_found) in
      let slot = add_entry ~renaming:(if d = d2 then e.slot else -1) d2 last2 e.attr e.first in
      let l = load d2 in
      set_u32 l.data (32 * slot + 28) e.size;
      store l;
      (* the old entry, by its place: by name (case-insensitive) a rename
         that changes only the case would find the new one, delete it, and
         lose the file (mynos-qaw) *)
      let e = match List.find_opt (fun x -> x.slot = e.slot) (entries (load d)) with
        | Some e -> e | None -> raise (Status not_found) in
      delete_entry d e;
      (* (the file is the same at its new place: its number with it, and
         who has it open) *)
      let i = Hashtbl.find_opt idents (d, e.slot) in
      forget_ident d e.slot;
      forget_ident d2 slot;
      Option.iter (Hashtbl.replace idents (d2, slot)) i;
      Option.iter (fun f -> f.fdir <- d2; f.fslot <- slot) open_;
      (* a directory moved elsewhere: its ".." names the new parent *)
      if moving_dir && d <> d2 then begin
        let l = load (Chain e.first) in
        let p = match d2 with Chain c when c <> root_cluster -> c | _ -> 0 in
        set_u16 l.data (32 + 20) (p lsr 16);
        set_u16 l.data (32 + 26) (p land 0xFFFF);
        store l
      end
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
      if keep = 0 then f.first <- 0 else set_fat cl.(keep - 1) eoc;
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
    store_sector l off
  end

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

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (q : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    (* the internal functions take a request as an array: type, client, fd,
       arg1, arg2 *)
    let r ?(fd = 0) ?(a1 = 0) ?(a2 = 0) () = [| 0; me; fd; a1; a2 |] in
    (* a confined caller (an agent's task): its namespace's folders only
       (mynos-ewyy.4) *)
    Fsguard.guard caller ~service:service_name q;
    if only = None then Fsguard.secrets caller ~service:service_name q;
    if owing () && changes q then Fs.fail Fs.io;
    let answer : a = try
      (match q with
       | Fs.Read _ | Fs.Write _ | Fs.Seek _ | Fs.Ready _
       | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
       | Fs.Lend _ | Fs.Lent _ | Fs.Fstat _ -> ()
       | _ ->
         if !pending <> [] || !dirty_list <> [] then sync ();
         if !nameless_files <> [] && ((match q with Fs.Space -> true | _ -> false) || Mynos.uptime () -. !last_drop > 2.) then drop_nameless ());
      match q with
      | Fs.Open (name, flags) -> do_open (r ~a1:flags ()) name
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
        (* the clusters, and those the FAT says are free *)
        let free = ref 0 in
        for c = 2 to clusters + 1 do if get_fat c = 0 then incr free done;
        (clusters * (cluster_bytes / 512) / 2, !free * (cluster_bytes / 512) / 2)
      | Fs.Truncate (fd, size) ->
        let f = owned (r ~fd ()) in
        if not f.writable then raise (Status denied);
        elsewhere f;
        truncate f size
      | Fs.Ready fd -> ignore (owned (r ~fd ())); Fs.can_read + Fs.can_write
      | Fs.Share (fd, own) ->
        let f = owned (r ~fd ()) in
        let n = !next_fd in
        incr next_fd;
        Hashtbl.replace descs n { f with holds = false; pos = if own then ref !(f.pos) else f.pos };
        n
      | Fs.Take (fd, pid) ->
        (match Hashtbl.find_opt descs fd with
         | None -> raise (Status not_open)
         | Some f ->
           let client = Fsguard.heir ~caller:me ~owner:f.client pid in
           Hashtbl.replace descs fd { f with client })
      | Fs.Identity fd ->
        let f = owned (r ~fd ()) in
        elsewhere f;
        let i = ident_of f.file in
        (i.id, i.version)
      | Fs.Stat (name, _) ->
        (match entry_of name with None -> folder_info | Some (d, slot) -> info d slot None)
      | Fs.Fstat fd -> let f = (owned (r ~fd ())).file in info f.fdir f.fslot (Some f)
      | Fs.Set ((-1, name, _), c) -> Option.iter (fun (d, slot) -> set d slot c) (entry_of name)
      | Fs.Set ((fd, _, _), c) -> 
        let d = owned (r ~fd ()) in
        Fsguard.may_set caller ~service:service_name ~writable:d.writable;
        set d.file.fdir d.file.fslot c
      | Fs.Link _ | Fs.Symlink _ | Fs.Readlink _ -> raise (Status invalid)
      | Fs.Lend fd ->
        let f = owned (r ~fd ()) in
        let client = Fsguard.pager () in
        if client < 0 then raise (Status invalid);
        let n = !next_fd in
        incr next_fd;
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
    | Invalid_argument e -> Mynos.log ("fatfs: " ^ e); Fs.fail Fs.invalid in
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
    Mynos.sleep 1.0;
    if Sectors.owes sectors > 0
    || (!pending <> [] && Mynos.uptime () -. !last_sync >= 1.0)
    || (!nameless_files <> [] && Mynos.uptime () -. !last_drop > 5.) then
      try
        let c = match !client with
          | Some c -> c
          | None -> let c = Fs.connect service_name in client := Some c; c in
        ignore (Fs.call c (Fs.List "/"))
      with _ -> client := None
  done

(* ---- the other drives (mynos-ewyy.3) ----

   The system's fatfs looks for the drives that come after it (a USB
   stick, a card in a second slot) every two seconds: for each with a FAT
   volume it starts a fatfs of its own (fatfs.byte DEVICE), which mounts
   it at /mnt/DEVICE. That one looks at its drive every two seconds too:
   gone (umsd: "the drive was removed"), it unmounts it and ends; the
   system's starts another when it is back. *)

let others = [ "usb0"; "usb1"; "usb2"; "usb3"; "sd1" ]

let registered name = match Mynos.lookup name with _ -> true | exception Mynos.Error _ -> false

(* an ext2 file system that ext2fs knows (services/ext2: its magic number, no
   "incompat" feature but the one it has), on the whole drive or on its first
   Linux partition. A drive of another kind (ext4) is left alone: ext2fs
   would refuse it each time *)
let has_ext2 d =
  let known at =
    let b = Bytes.of_string (Block.read d (at + 2) 1) in
    u16 b 56 = 0xEF53 && u16 b 96 land lnot 0x2 = 0 && u16 b 98 = 0 in
  try
    known 0 ||
    (let s0 = Bytes.of_string (Block.read d 0 1) in
     u16 s0 510 = 0xAA55
     && (match List.find_opt (fun i -> u8 s0 (446 + 16 * i + 4) = 0x83) [ 0; 1; 2; 3 ] with
         | Some i -> let e = 446 + 16 * i + 8 in u16 s0 (e + 2) < 0x4000 && known (u32 s0 e)
         | None -> false))
  with _ -> false

let watch_others () =
  let started = Hashtbl.create 4 in
  while true do
    Mynos.sleep 2.;
    List.iter (fun s ->
        if s <> !taken && registered s && not (registered ("fatfs-" ^ s)) && not (registered ("ext2-" ^ s))
           && (match Hashtbl.find_opt started s with
               | Some t -> Mynos.uptime () -. t > 30. | None -> true) then
          match (match Block.connect ~service:s () with
              | d -> if has_fat d then Some ("fatfs", "FAT") else if has_ext2 d then Some ("ext2fs", "ext2") else None
              | exception _ -> None) with        (* (gone: umsd's own error, not Mynos.Error) *)
          | None -> ()
          | Some (program, kind) ->
            Hashtbl.replace started s (Mynos.uptime ());
            let name = (if kind = "FAT" then "fatfs-" else "ext2-") ^ s in
            match Mynos.spawn "ocamlrun" [| "ocamlrun"; "/sbin/" ^ program ^ ".byte"; s |] with
            | pid -> Mynos.log (Printf.sprintf "fatfs: %s, %s %s volume: %s (pid %d) at /mnt/%s\n" s
                                  (if kind = "FAT" then "a" else "an") kind name pid s)
            | exception Mynos.Error (_, c) -> Mynos.log ("fatfs: " ^ s ^ ": not started: " ^ Mynos.error_name c)) others
  done

(* this drive's fatfs: mounted once its name is registered, unmounted and
   ended when the drive is gone *)
let mount_and_watch dev_name =
  let at = "/mnt/" ^ dev_name in
  let rec wait n = if not (registered service_name) && n > 0 then (Mynos.sleep 0.05; wait (n - 1)) in
  wait 200;
  (match Mount.call (Mount.Mount (at, service_name, false)) with
   | () -> Mynos.log (Printf.sprintf "fatfs: %s mounted at %s" service_name at)
   | exception e -> Mynos.log (Printf.sprintf "fatfs: %s not mounted: %s" service_name (Printexc.to_string e)));
  let d = Block.connect ~service:dev_name () in
  let rec gone n =
    if n = 0 then true
    else match Block.read d 0 1 with
      | _ -> false
      | exception _ -> Mynos.sleep 0.5; gone (n - 1) in
  while not (gone 3) do Mynos.sleep 2. done;
  (try Mount.call (Mount.Umount at) with _ -> ());
  Mynos.log (Printf.sprintf "fatfs: %s gone: %s unmounted" dev_name at);
  exit 0

let () =
  ignore (Thread.create ticker ());
  Mynos.log (Printf.sprintf "fatfs: FAT%d, %d clusters of %d bytes, a cache of %d KB, service fs/1 as %s"
               (if fat32 then 32 else 16) clusters cluster_bytes (Sectors.kb sectors) service_name);
  ignore (Domain.spawn (fun () ->
      match only with
      | None -> watch_others ()
      | Some d -> mount_and_watch d));
  Fs.serve service_name handle
