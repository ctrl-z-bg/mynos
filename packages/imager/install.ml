(* MyNOS installed on a machine's own disk (mynos-85gq): the disk written as
   a UEFI PC starts from it, a GPT with one EFI system partition holding
   MyNOS's FAT volume, the system's (a stick's FAT region, grown).

   The layout: a protective MBR (no boot code: a BIOS does not start such a
   disk), the primary GPT (header at sector 1, its 128 entries in 2 to 33),
   the EFI system partition from sector 2048 (1 MB), the backup GPT at the
   disk's end (its entries, then its header in the last sector); the rest
   unallocated. The firmware finds \EFI\BOOT\BOOTX64.EFI there (the
   removable media's path, which a disk's firmware looks at too when no
   boot entry names another: MyNOS sets no EFI variable). Unique disk and
   partition GUIDs, a new FAT serial (GRUB's disk=, fatfs's MYNOS_DISK: the
   machine starts the disk it booted, a stick beside it or not).

   The FAT volume is the source's, its files where they were: its reserved
   sectors (the boot sector, its backup, FSInfo: patched), its FATs (each
   grown, the clusters added free), its clusters (moved by what the FATs
   grew: their numbers stay). A FAT32 of 512 MB becomes one of 4 GB without
   rewriting a file. Only FAT32.

   What was on the disk does not survive where it could be taken for
   something: before anything, sector 0, the old GPT's headers (primary and
   backup) and the last sector zeroed (no table is valid while the disk is
   written); the first and last MB of every old partition (MBR or GPT:
   file systems' signatures, a RAID's or NTFS's at their end) zeroed,
   but where the new volume's own sectors go. Everything written is read back and compared; then
   the backup header, the primary header and sector 0, last.

   As a BIOS starts it (mynos-hxql: a machine started by one, or the
   profile's "partitions mbr"), the disk is laid out as the stick is
   instead: an MBR holding GRUB's boot code (the stick's sector 0: boot.img
   pointing at sector 1) and one partition, FAT32 (0x0C), active, from
   sector 2048; GRUB's core (the stick's sectors 1 to 2047, its blocklist
   from sector 2 as there) in the gap. The same volume in it, grown; no
   GPT (the old one's headers zeroed as above). UEFI starts such a disk
   too, from its FAT partition's \EFI\BOOT\BOOTX64.EFI, as it starts the
   stick. *)

type layout = Gpt | Mbr

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

let u8 = Disks.u8 and u16 = Disks.u16 and u32 = Disks.u32 and u64 = Disks.u64

let set_u8 b i v = Bytes.set b i (Char.chr (v land 0xFF))
let set_u16 b i v = set_u8 b i v; set_u8 b (i + 1) (v lsr 8)
let set_u32 b i v = set_u16 b i (v land 0xFFFF); set_u16 b (i + 2) ((v lsr 16) land 0xFFFF)
let set_u64 b i v = set_u32 b i v; set_u32 b (i + 4) ((v lsr 16) lsr 16)

(* zlib's CRC-32, the GPT's: in Int32 (an i386's OCaml int has 31 bits) *)
let crc_table = lazy (Array.init 256 (fun n ->
    let c = ref (Int32.of_int n) in
    for _ = 0 to 7 do
      c := if Int32.logand !c 1l = 1l then Int32.logxor 0xEDB88320l (Int32.shift_right_logical !c 1)
        else Int32.shift_right_logical !c 1
    done;
    !c))

let crc32 s =
  let t = Lazy.force crc_table in
  let c = ref (-1l) in
  String.iter (fun ch ->
      let i = Int32.to_int (Int32.logand (Int32.logxor !c (Int32.of_int (Char.code ch))) 0xFFl) in
      c := Int32.logxor t.(i) (Int32.shift_right_logical !c 8)) s;
  Int32.lognot !c

let set_i32 b i v =
  set_u16 b i (Int32.to_int (Int32.logand v 0xFFFFl));
  set_u16 b (i + 2) (Int32.to_int (Int32.shift_right_logical v 16))

(* a random GUID (version 4), in a GPT's byte order *)
let guid () =
  let b = Bytes.of_string (Disks.random_bytes 16) in
  set_u8 b 7 ((u8 (Bytes.to_string b) 7 land 0x0F) lor 0x40);
  set_u8 b 8 ((u8 (Bytes.to_string b) 8 land 0x3F) lor 0x80);
  Bytes.to_string b

let guid_text g =
  let h i = Printf.sprintf "%02X" (u8 g i) in
  String.concat "" [ h 3; h 2; h 1; h 0; "-"; h 5; h 4; "-"; h 7; h 6; "-"; h 8; h 9; "-";
                     h 10; h 11; h 12; h 13; h 14; h 15 ]

(* {1 The targets}: a machine's own disk, as opposed to a stick or a card *)

let internal name =
  List.exists (fun p -> String.starts_with ~prefix:p name) [ "ahci"; "ata"; "nvme"; "vblk"; "mmc" ]

(* {1 The FAT volume, grown} *)

let start = 2048                  (* the partition's first sector *)
let default_mb = 4096

type geometry = {
  reserved : int; nfats : int; spc : int;
  fat_old : int; total_old : int;   (* the source's *)
  fat_new : int; total_new : int;
  backup : int; fsinfo : int;       (* the boot sector's copy, FSInfo (0: none) *)
  clusters : int;
  serial : int * int;               (* the new volume's, its two halves *)
}

(* the volume [total] sectors long at most (at least the source's), from
   the source's boot sector [bs] *)
let geometry bs ~total =
  if String.length bs < 512 || not (Disks.is_bpb bs) then bad "the system's disk has no FAT boot sector";
  if u16 bs 22 <> 0 || u16 bs 17 <> 0 then bad "the system's disk is not FAT32: only a FAT32 one is installed";
  let reserved = u16 bs 14 and nfats = u8 bs 16 and spc = u8 bs 13 and fat_old = u32 bs 36 in
  let total_old = if u16 bs 19 <> 0 then u16 bs 19 else u32 bs 32 in
  let total_new = max total_old total in
  let fat_new = max fat_old ((((total_new - reserved) / spc + 2) * 4 + 511) / 512) in
  (* (the source's clusters all within the new volume, moved by what its
     FATs grew; else, too little room to grow, the source's own sizes) *)
  let fat_new, total_new =
    if total_old - reserved - nfats * fat_old <= total_new - reserved - nfats * fat_new then (fat_new, total_new)
    else (fat_old, total_old) in
  let clusters = (total_new - reserved - nfats * fat_new) / spc in
  if clusters < 65525 || clusters >= 0x0FFFFFF5 then bad "a FAT32 of %d clusters cannot be" clusters;
  let backup = let b = u16 bs 50 in if b > 0 && b < reserved then b else 0 in
  let fsinfo = let f = u16 bs 48 in if f > 0 && f < reserved then f else 0 in
  let serial = let r = Disks.random_bytes 4 in (u16 r 0, u16 r 2) in
  { reserved; nfats; spc; fat_old; total_old; fat_new; total_new; backup; fsinfo; clusters; serial }

let serial_text g = let lo, hi = g.serial in Printf.sprintf "%04x-%04x" hi lo

(* a source sector of the volume: where it goes in the new one *)
let map g v =
  if v < g.reserved then v
  else if v < g.reserved + g.nfats * g.fat_old then
    let k = (v - g.reserved) / g.fat_old and i = (v - g.reserved) mod g.fat_old in
    g.reserved + k * g.fat_new + i
  else v + g.nfats * (g.fat_new - g.fat_old)

(* the next place where [map] stops being contiguous, after [v] *)
let boundary g v =
  let bs = g.reserved :: List.init g.nfats (fun k -> g.reserved + (k + 1) * g.fat_old) in
  List.fold_left (fun m b -> if b > v && b < m then b else m) max_int bs

(* a reserved sector, as the new volume has it: the boot sector and its
   copy with the new size, FAT size, place and serial; FSInfo's hints
   "unknown" (fatfs makes them so too) *)
let patch g v data =
  if v = 0 || (g.backup > 0 && v = g.backup) then begin
    let b = Bytes.of_string data in
    set_u16 b 19 0; set_u32 b 32 g.total_new; set_u32 b 36 g.fat_new; set_u32 b 28 start;
    set_u16 b 67 (fst g.serial); set_u16 b 69 (snd g.serial);
    Bytes.to_string b
  end else if g.fsinfo > 0 && (v = g.fsinfo || (g.backup > 0 && v = g.backup + g.fsinfo))
          && String.sub data 0 4 = "RRaA" then begin
    let b = Bytes.of_string data in
    Bytes.fill b 488 8 '\xFF';
    Bytes.to_string b
  end else data

(* {1 Writing, every run kept to be read back} *)

type out = {
  d : Block.t;
  dev : string;
  mutable runs : (int * int * Digest.t) list;
  mutable count : int;            (* sectors written *)
}

let io o f = try f () with Failure m -> bad "%s: %s" o.dev m

let put o lba data =
  io o (fun () -> Block.write o.d lba data);
  let n = String.length data / 512 in
  o.runs <- (lba, n, Digest.string data) :: o.runs;
  o.count <- o.count + n

let zeros o lba n =
  let rec go lba n =
    if n > 0 then begin
      let k = min n 2048 in
      put o lba (String.make (k * 512) '\000');
      go (lba + k) (n - k)
    end in
  go lba n

let verify o =
  List.iter (fun (lba, n, sum) ->
      if Digest.string (io o (fun () -> Block.read o.d lba n)) <> sum then
        bad "%s: sectors %d to %d do not read back as they were written: not a disk to trust" o.dev lba (lba + n - 1))
    (List.rev o.runs)

(* {1 What the disk held}: its partitions' places, its old GPT headers *)

let old_layout d =
  let n = Block.sectors d in
  let s0 = Block.read d 0 1 in
  let mbr = if u16 s0 510 = 0xAA55 then
      List.filter_map (fun (t, s, c) -> if t <> 0xEE && c > 0 then Some (s, s + c - 1) else None) (Disks.partitions s0)
    else [] in
  let header lba = if lba > 0 && lba < n then (let h = Block.read d lba 1 in if Disks.gpt_header h then Some h else None) else None in
  let primary = header 1 in
  let backup_lba = match primary with Some h -> u64 h 32 | None -> n - 1 in
  let backup = header backup_lba in
  let backup, backup_lba = match backup with Some _ -> (backup, backup_lba) | None -> (header (n - 1), n - 1) in
  let parts h = try List.map (fun (_, f, l) -> (f, l)) (Disks.gpt_entries d h) with _ -> [] in
  let gpt = List.concat_map parts (List.filter_map Fun.id [ primary; backup ]) in
  (List.sort_uniq compare (mbr @ gpt), backup_lba)

(* {1 The GPT} *)

let entry_count = 128

let entries g ~part_guid =
  let b = Bytes.make (entry_count * 128) '\000' in
  Bytes.blit_string Disks.esp_type 0 b 0 16;
  Bytes.blit_string part_guid 0 b 16 16;
  set_u64 b 32 start;
  set_u64 b 40 (start + g.total_new - 1);
  String.iteri (fun i c -> set_u16 b (56 + 2 * i) (Char.code c)) "MyNOS";
  Bytes.to_string b

let header ~current ~other ~first_usable ~last_usable ~disk_guid ~entries_at ~entries_crc =
  let b = Bytes.make 512 '\000' in
  Bytes.blit_string "EFI PART" 0 b 0 8;
  set_u32 b 8 0x00010000;
  set_u32 b 12 92;
  set_u64 b 24 current; set_u64 b 32 other;
  set_u64 b 40 first_usable; set_u64 b 48 last_usable;
  Bytes.blit_string disk_guid 0 b 56 16;
  set_u64 b 72 entries_at;
  set_u32 b 80 entry_count; set_u32 b 84 128;
  set_i32 b 88 entries_crc;
  set_i32 b 16 (crc32 (Bytes.sub_string b 0 92));
  Bytes.to_string b

let protective_mbr n =
  let b = Bytes.make 512 '\000' in
  let e = 446 in
  set_u8 b (e + 1) 0x00; set_u8 b (e + 2) 0x02; set_u8 b (e + 3) 0x00;
  set_u8 b (e + 4) 0xEE;
  set_u8 b (e + 5) 0xFF; set_u8 b (e + 6) 0xFF; set_u8 b (e + 7) 0xFF;
  set_u32 b (e + 8) 1;
  set_u32 b (e + 12) (if Sys.int_size > 32 then min (n - 1) ((1 lsl 32) - 1) else n - 1);
  set_u16 b 510 0xAA55;
  Bytes.to_string b

(* {1 The MBR}, as a BIOS starts the disk: [area] the source's first MB *)

let check_boot_area area =
  if String.length area <> start * 512 then bad "the system's disk's first MB did not all come";
  if u16 area 510 <> 0xAA55 then bad "the system's disk has no MBR: no BIOS boot code to copy";
  if u32 area 0x5C <> 1 || u32 area 0x60 <> 0 then
    bad "the system's disk's boot code does not load GRUB's core from sector 1 (not a stick of tools/make-usb-pc.sh's)";
  if u32 area (512 + 0x1F4) <> 2 || u32 area (512 + 0x1F8) <> 0 then
    bad "GRUB's core on the system's disk does not go on from sector 2 (not a stick of tools/make-usb-pc.sh's)"

let mbr_sector area g ~signature =
  let b = Bytes.of_string (String.sub area 0 512) in
  Bytes.blit_string signature 0 b 440 4;
  set_u16 b 444 0;
  Bytes.fill b 446 64 '\000';
  let e = 446 in
  set_u8 b e 0x80;
  set_u8 b (e + 1) 0xFE; set_u8 b (e + 2) 0xFF; set_u8 b (e + 3) 0xFF;
  set_u8 b (e + 4) 0x0C;
  set_u8 b (e + 5) 0xFE; set_u8 b (e + 6) 0xFF; set_u8 b (e + 7) 0xFF;
  set_u32 b (e + 8) start;
  set_u32 b (e + 12) g.total_new;
  set_u16 b 510 0xAA55;
  Bytes.to_string b

(* the partition's size, in sectors, for [mb] megabytes asked (the
   source's at least, the disk's room at most) *)
let size_for d ~mb bs =
  let n = Block.sectors d in
  let room = (n - 34) - start in                  (* to the last usable sector *)
  let total_old = if u16 bs 19 <> 0 then u16 bs 19 else u32 bs 32 in
  if total_old > room then bad "the disk has %d MB for MyNOS, the system %d MB" (room / 2048) (total_old / 2048);
  let want = min room (mb * 2048) in
  max total_old (want / 2048 * 2048)

(* {1 The install}: [bs] the source's boot sector; [produce emit] gives the
   source volume's sectors, [emit v data] (v: the volume's sector number,
   data: whole sectors), in any order, each once. [say] the steps. The
   volume's serial, as GRUB says it, returned *)
let run ?(layout = Gpt) ?boot_area ~say ~dev ~bs ~total produce =
  let area = match layout, boot_area with
    | Mbr, Some a -> check_boot_area a; a
    | Mbr, None -> bad "no BIOS boot code from the system's disk"
    | Gpt, _ -> "" in
  let d = try Block.connect ~service:dev () with _ -> bad "%s: no such device" dev in
  let n = Block.sectors d in
  let last = n - 1 in
  let g = geometry bs ~total in
  let esp_last = start + g.total_new - 1 in
  if esp_last > last - 33 then bad "%s: %d MB, too small for %d MB" dev (n / 2048) (g.total_new / 2048);
  let o = { d; dev; runs = []; count = 0 } in
  let old, old_backup = io o (fun () -> old_layout d) in
  (match layout with
   | Gpt ->
     say (Printf.sprintf "%s: a GPT, an EFI system partition of %d MB (FAT32, %d clusters of %d KB: the system's %d MB grown), the rest unallocated"
            dev (g.total_new / 2048) g.clusters (g.spc / 2) (g.total_old / 2048))
   | Mbr ->
     say (Printf.sprintf "%s: an MBR with GRUB's boot code, a partition of %d MB, active (FAT32, %d clusters of %d KB: the system's %d MB grown), the rest unallocated"
            dev (g.total_new / 2048) g.clusters (g.spc / 2) (g.total_old / 2048)));
  if old <> [] then say (Printf.sprintf "%s: its %d old partitions' first and last MB zeroed (what they held: never found again)" dev (List.length old));
  (* no table valid while it is written *)
  io o (fun () ->
      let z = String.make 512 '\000' in
      List.iter (fun lba -> if lba >= 0 && lba < n then Block.write d lba z) (List.sort_uniq compare [ 0; 1; old_backup; last ]);
      Block.flush d);
  (* the old partitions' ends, outside the tables and what the new volume
     is written over (its reserved sectors, its FATs, the source's clusters;
     past them its free clusters, which nothing reads) *)
  let copied_last = start + map g (g.total_old - 1) in
  let wipe a b =
    let a = max a (if layout = Mbr then start else 34) and b = min b (last - 33) in
    let cut (a, b) = if a > b then [] else
        if b < start || a > copied_last then [ (a, b) ]
        else List.filter (fun (x, y) -> x <= y) [ (a, start - 1); (copied_last + 1, b) ] in
    cut (a, b) in
  let wipes = List.concat_map (fun (f, l) ->
      if f > l || f >= n then [] else wipe f (min l (f + 2047)) @ wipe (max f (l - 2047)) l) old in
  (* (overlapping ones once) *)
  let wipes = List.fold_left (fun acc (a, b) ->
      match acc with
      | (x, y) :: rest when a <= y + 1 -> (x, max y b) :: rest
      | _ -> (a, b) :: acc) [] (List.sort compare wipes) |> List.rev in
  List.iter (fun (a, b) -> zeros o a (b - a + 1)) wipes;
  (* the tables' entries, both; or GRUB's core in the gap *)
  let disk_guid = guid () and part_guid = guid () in
  let ents = entries g ~part_guid in
  (match layout with
   | Gpt -> put o 2 ents; put o (last - 32) ents
   | Mbr -> put o 1 (String.sub area 512 ((start - 1) * 512)));
  (* the FATs' new sectors: free clusters *)
  for k = 0 to g.nfats - 1 do
    zeros o (start + g.reserved + k * g.fat_new + g.fat_old) (g.fat_new - g.fat_old)
  done;
  (* the volume *)
  let seen = ref 0 and shown = ref 0 in
  let rec emit v data =
    let len = String.length data / 512 in
    let len = if v + len > g.total_old then max 0 (g.total_old - v) else len in
    if len > 0 then begin
      let k = min len (boundary g v - v) in
      let part = String.sub data 0 (k * 512) in
      let part = if v < g.reserved then
          String.concat "" (List.init k (fun i -> patch g (v + i) (String.sub part (i * 512) 512)))
        else part in
      put o (start + map g v) part;
      seen := !seen + k;
      if !seen * 10 / g.total_old > !shown then begin
        shown := !seen * 10 / g.total_old;
        say (Printf.sprintf "writing %s: %d of %d MB" dev (!seen / 2048) (g.total_old / 2048))
      end;
      if k < len then emit (v + k) (String.sub data (k * 512) ((len - k) * 512))
    end in
  produce emit;
  if !seen < g.total_old then bad "the system's volume did not all come (%d of %d sectors)" !seen g.total_old;
  io o (fun () -> Block.flush d);
  say (Printf.sprintf "reading %s back" dev);
  verify o;
  (* the tables, last *)
  match layout with
  | Mbr ->
    let signature = Disks.random_bytes 4 in
    let mbr = mbr_sector area g ~signature in
    io o (fun () ->
        Block.write d 0 mbr; Block.flush d;
        if Block.read d 0 1 <> mbr then bad "%s: its MBR does not read back as written" dev);
    say (Printf.sprintf "%s: %d MB written, read back the same; disk signature %08x, volume %s"
           dev (o.count / 2048) (u32 signature 0) (serial_text g));
    serial_text g
  | Gpt ->
  let ecrc = crc32 ents in
  let back = header ~current:last ~other:1 ~first_usable:34 ~last_usable:(last - 33) ~disk_guid
      ~entries_at:(last - 32) ~entries_crc:ecrc in
  let prim = header ~current:1 ~other:last ~first_usable:34 ~last_usable:(last - 33) ~disk_guid
      ~entries_at:2 ~entries_crc:ecrc in
  let mbr = protective_mbr n in
  io o (fun () ->
      Block.write d last back; Block.write d 1 prim; Block.write d 0 mbr; Block.flush d;
      if Block.read d last 1 <> back || Block.read d 1 1 <> prim || Block.read d 0 1 <> mbr then
        bad "%s: its partition tables do not read back as written" dev);
  say (Printf.sprintf "%s: %d MB written, read back the same; disk %s, partition %s, volume %s"
         dev (o.count / 2048) (guid_text disk_guid) (guid_text part_guid) (serial_text g));
  serial_text g
