(* Which drive has the system's disk, and the drives that come and go: for
   fatfs and ext2fs (doc/decisions/ext2-system-disk.md, 1 and 2). Each is
   compiled with it. *)

let u8 b i = Char.code (Bytes.get b i)
let u16 b i = u8 b i lor (u8 b (i + 1) lsl 8)
let u32 b i = u16 b i lor (u16 b (i + 2) lsl 16)

(* the disk: ata's (ata0), a virtio disk's (vblk0, vblkd), a Raspberry
   Pi's SD card (sd0, sdhcid) or a USB drive's medium (usb0, umsd: a Pi
   started from a USB drive; sdhcid then leaves sd0 alone) *)
let disks = [ "ata0"; "vblk0"; "sd0"; "usb0" ]

let registered name = match Mynos.lookup name with _ -> true | exception Mynos.Error _ -> false

(* the disk's partition table (Parttab), its backup GPT not read: looked at
   often, never written here *)
let table d = Parttab.read ~backup:false (fun lba n -> Block.read d lba n) ~sectors:(Block.sectors d)

let fat_types = [ 0x01; 0x04; 0x06; 0x0B; 0x0C; 0x0E ]

let first_partition s0 types =
  if u16 s0 510 <> 0xAA55 then None
  else Option.map (fun i -> 446 + 16 * i + 8) (List.find_opt (fun i -> List.mem (u8 s0 (446 + 16 * i + 4)) types) [ 0; 1; 2; 3 ])

let is_bpb b = u16 b 11 = 512 && List.mem (u8 b 13) [1; 2; 4; 8; 16; 32; 64; 128] && (u8 b 16 = 1 || u8 b 16 = 2)

(* a GPT's FAT partition (mynos-85gq: a machine's own disk as the imager
   installs MyNOS on it, its EFI system partition): the protective MBR's
   0xEE, the primary header at sector 1, the first entry that is an EFI
   system partition or Microsoft's basic data and holds a FAT boot sector.
   (Sector numbers below 2^30 on an i386: disks of 512 GB) *)
let esp_type = "\x28\x73\x2A\xC1\x1F\xF8\xD2\x11\xBA\x4B\x00\xA0\xC9\x3E\xC9\x3B"
let data_type = "\xA2\xA0\xD0\xEB\xE5\xB9\x33\x44\x87\xC0\x68\xB6\xB7\x26\x99\xC7"

let is_exfat b = Bytes.sub_string b 3 8 = "EXFAT   "
let is_ntfs b = Bytes.sub_string b 3 8 = "NTFS    "

let boot_is d test at = at > 0 && (try test (Bytes.of_string (Block.read d at 1)) with _ -> false)
let gpt_volume d s0 types ours =
  if first_partition s0 [ 0xEE ] = None then None
  else
    let h = Bytes.of_string (Block.read d 1 1) in
    if Bytes.sub_string h 0 8 <> "EFI PART" then None
    else
      let at = u32 h 72 and n = min (u32 h 80) 128 and size = u32 h 84 in
      if size < 128 || size > 512 || 512 mod size <> 0 || at < 2 then None
      else
        let per = 512 / size in
        let entries = Bytes.of_string (Block.read d at ((n + per - 1) / per)) in
        let rec find i =
          if i >= n then None
          else
            let e = i * size in
            let t = Bytes.sub_string entries e 16 in
            let first = u32 entries (e + 32) in
            if List.mem t types && ours first then Some first
            else find (i + 1) in
        find 0
let gpt_fat d s0 = gpt_volume d s0 [ esp_type; data_type ] (boot_is d is_bpb)

(* where the disk's FAT volume starts: the whole disk (0), its MBR's first
   FAT partition, or (~gpt, the default) its GPT's first EFI system or
   basic data partition that holds a FAT boot sector (mynos-85gq: a
   machine's own disk as the imager installs MyNOS on it) *)
let fat_start ?(gpt = true) d =
  match Block.read d 0 1 with
  | s0 when Parttab.is_bpb s0 -> Some 0
  | s0 when is_exfat (Bytes.of_string s0) || is_ntfs (Bytes.of_string s0) -> None   (* (no partition table, whatever is in its place) *)
  | _ ->
    (match try table d with _ -> None with
     | Some { Parttab.scheme = Parttab.Mbr; parts; _ } ->
       List.find_map (fun (p : Parttab.part) ->
           if not p.logical && List.mem p.mbr_type Parttab.fat_types then Some p.first else None) parts
     | Some { Parttab.scheme = Parttab.Gpt; parts; _ } when gpt ->
       List.find_map (fun (p : Parttab.part) ->
           if (p.type_guid = Parttab.esp || p.type_guid = Parttab.basic_data) && p.first > 0
              && (try Parttab.is_bpb (Block.read d p.first 1) with _ -> false) then Some p.first else None) parts
     | _ -> None)
  | exception _ -> None

(* where its exFAT volume starts (exfatfs), or its NTFS one (ntfsfs): the whole
   disk, an MBR's partition (type 7, both), or a GPT's *)
let volume_start ours d =
  let is = boot_is d ours in
  match Bytes.of_string (Block.read d 0 1) with
  | s0 ->
    if ours s0 then Some 0
    else if u16 s0 510 <> 0xAA55 || is_bpb s0 || is_exfat s0 || is_ntfs s0 then None
    else
      (match List.find_opt (fun e -> u8 s0 (e + 4) = 7 && is (u32 s0 (e + 8))) [ 446; 462; 478; 494 ] with
       | Some e -> Some (u32 s0 (e + 8))
       | None -> try gpt_volume d s0 [ data_type ] is with _ -> None)
  | exception _ -> None
let exfat_start d = volume_start is_exfat d
let ntfs_start d = volume_start is_ntfs d

(* a FAT volume on it: the whole disk, or a FAT partition of its MBR (a
   laptop's own disk, NTFS, before the USB stick in the list: the Samsung
   N510's, mynos-gx3x.11), or of its GPT (not with ~gpt:false: a laptop's
   own EFI system partition is never taken for MyNOS's at the last try,
   mynos-gqdz) *)
let has_fat ?gpt d = fat_start ?gpt d <> None

(* the boot sector of the disk's FAT volume *)
let fat_boot d =
  match fat_start d with
  | Some at -> (try Some (Bytes.of_string (Block.read d at 1)) with _ -> None)
  | None -> None

(* the label of the disk's FAT volume (the whole disk's, or its first FAT
   partition's): MyNOS's disks say MYNOS (tools/make-usb-pc.sh,
   make-sd-raspi.sh, grow-disk.sh, the tests' images) *)
let fat_label d =
  match fat_boot d with
  | Some b ->
    let fat32 = u16 b 22 = 0 in            (* (sectors per FAT 0: FAT32's place) *)
    String.trim (Bytes.sub_string b (if fat32 then 71 else 43) 11)
  | None -> ""

(* its volume's serial number as GRUB's probe --fs-uuid says it, 1a2b-3c4d
   (the boot's disk=, below) *)
let volume_id d =
  match fat_boot d with
  | Some b ->
    let o = if u16 b 22 = 0 then 67 else 39 in
    Printf.sprintf "%02x%02x-%02x%02x" (u8 b (o + 3)) (u8 b (o + 2)) (u8 b (o + 1)) (u8 b o)
  | None -> ""

(* its ext2 file system that ext2fs knows (services/ext2: its magic number, no
   "incompat" feature but the one it has), on the whole drive or on the first
   Linux partition (an MBR's 0x83, a GPT's Linux file system) that holds one:
   its label. A drive of another kind (ext4) is left alone:
   ext2fs would refuse it each time *)
let ext2_label d =
  let known at =
    let b = Bytes.of_string (Block.read d (at + 2) 1) in
    if u16 b 56 = 0xEF53 && u16 b 96 land lnot 0x2 = 0 && u16 b 98 = 0 then
      let s = Bytes.sub_string b 120 16 in
      Some (match String.index_opt s '\000' with Some i -> String.sub s 0 i | None -> s)
    else None in
  try
    match known 0 with
    | Some l -> Some l
    | None ->
      match table d with
      | Some t ->
        List.find_map (fun (p : Parttab.part) ->
            if (p.mbr_type = 0x83 || p.type_guid = Parttab.linux_fs) && p.first > 0 && p.first < (1 lsl 30) - 2
            then (try known p.first with _ -> None) else None) t.parts
      | None -> None
  with _ -> None

(* where a file system of its family starts that ext2fs does not know: an ext4
   (an ext3 to be put right from its journal): ext4fs's, on the whole drive, a
   Linux partition of an MBR, or one of a GPT (Linux's type, or data) *)
let linux_type = "\xAF\x3D\xC6\x0F\x83\x84\x72\x47\x8E\x79\x3D\x69\xD8\x47\x7D\xE4"
let ext4_start d =
  let is at = try let b = Bytes.of_string (Block.read d (at + 2) 1) in
      u16 b 56 = 0xEF53 && not (u16 b 96 land lnot 0x2 = 0 && u16 b 98 = 0) with _ -> false in
  match Bytes.of_string (Block.read d 0 1) with
  | s0 ->
    if is 0 then Some 0
    else if u16 s0 510 <> 0xAA55 then None
    else
      (match List.find_opt (fun e -> u8 s0 (e + 4) = 0x83 && u16 s0 (e + 10) < 0x4000 && is (u32 s0 (e + 8))) [ 446; 462; 478; 494 ] with
       | Some e -> Some (u32 s0 (e + 8))
       | None -> try gpt_volume d s0 [ linux_type; data_type ] is with _ -> None)
  | exception _ -> None

(* its FAT volume is only what starts a PC (a GPT's EFI system partition) *)
let only_esp d =
  fat_start ~gpt:false d = None
  && (try gpt_volume d (Bytes.of_string (Block.read d 0 1)) [ data_type ] (boot_is d is_bpb) = None with _ -> false)

type kind = Fat | Ext2

(* the block services there, with their names *)
let connected names =
  List.filter_map (fun s -> match Block.connect ~service:s () with
      | d -> Some (s, d)
      | exception _ -> None) names

let usb_here () = registered "usb"

(* usbd there, or still starting (its process alive, its service not yet
   registered): a USB drive may come *)
let usb_may_come () =
  usb_here () || (try List.exists (fun p -> p.Mynos.name = "usbd") (Mynos.processes ()) with _ -> false)

(* the system's disk: the first whose volume is MyNOS's, FAT or ext2,
   labelled MYNOS; else, at the last try, the first with a FAT volume. A
   laptop's own disk may have a FAT partition of its own (Windows', a maker's
   recovery): MyNOS started from its USB stick took the stick's, not the
   laptop's, once ata found disks on more places than the primary's master
   (the Aspire One, 2026-12). An ext2 one without the label is somebody
   else's, never taken: a Linux machine's.
   (Waited for only where a USB drive may still come: without usbd, a FAT
   disk is taken at once, labelled or not: the tests' disks, a QEMU's) *)
let rec labelled ?(any = false) tries =
  let named = connected disks in
  let ours (s, d) =
    if has_fat d && fat_label d = "MYNOS" then Some (Fat, s, d)
    else if ext2_label d = Some "MYNOS" then Some (Ext2, s, d) else None in
  match List.find_map ours named with
  | Some x -> Some x
  | None ->
    match List.find_opt (fun (_, d) -> has_fat ~gpt:false d) named with
    | Some (s, d) when any || not (usb_may_come ()) -> Some (Fat, s, d)
    | _ -> if tries > 0 then (Mynos.sleep 0.1; labelled ~any (tries - 1)) else None

(* the boot's disk (mynos-85gq): GRUB says which volume it started from
   (grub.cfg's disk=, its probe --fs-uuid: init gives it to the programs it
   starts as MYNOS_DISK), so that a machine with two MyNOS disks, a stick
   and its own disk where the imager installed MyNOS, takes the one it
   started from. The device whose FAT volume has that serial, among the
   disks and a PC's SATA disk (ahci0: only so, never by its label alone),
   that holds MyNOS: its FAT volume labelled MYNOS, or an ext2 MYNOS beside
   a FAT BOOT one *)
let wanted () =
  match Sys.getenv_opt "MYNOS_DISK" with
  | Some v when String.length v = 9 && v.[4] = '-' -> Some (String.lowercase_ascii v)
  | _ -> None

let rec booted id tries =
  (* (a serial is not unique: mformat gives the same to two volumes made
     alike, a disk may be a clone; only one of MyNOS's is taken) *)
  let ours (s, d) =
    if volume_id d <> id then None
    else if fat_label d = "MYNOS" then Some (Fat, s, d)
    else if ext2_label d = Some "MYNOS" then Some (Ext2, s, d) else None in
  match List.find_map ours (connected (disks @ [ "ahci0" ])) with
  | Some x -> Some x
  | None -> if tries > 0 then (Mynos.sleep 0.1; booted id (tries - 1)) else None

(* no block service after 10 s, 30 s if there is USB (a drive's medium is
   found a few seconds after usbd starts, later for a card reader's slots):
   no disk (ata found none, or is not there) *)
let system () =
  match (match wanted () with
      | Some id ->
        (match booted id (if usb_may_come () then 300 else 100) with
         | Some x -> Some x
         | None ->
           Mynos.log (Printf.sprintf "fatfs: the disk the boot names (its volume %s) is not here: the first MYNOS one\n" id);
           None)
      | None -> None) with
  | Some x -> Some x
  | None ->
  match labelled 100 with
  | Some x -> Some x
  | None ->
    match (if usb_here () then labelled 200 else None) with
    | Some x -> Some x
    | None ->
      match labelled ~any:true 0 with          (* no MYNOS volume: any FAT one *)
      | Some x -> Some x
      | None -> match connected disks with
        | (s, d) :: _ -> Some (Fat, s, d)      (* none with FAT: the first, as before *)
        | [] -> None

(* mounted once its name is registered *)
let mount ~say at service ~ro =
  let rec wait n = if not (registered service) && n > 0 then (Mynos.sleep 0.05; wait (n - 1)) in
  wait 200;
  match Mount.call (Mount.Mount (at, service, ro)) with
  | () -> say (Printf.sprintf "%s mounted at %s%s" service at (if ro then ", read only" else ""))
  | exception e -> say (Printf.sprintf "%s not mounted at %s: %s" service at (Printexc.to_string e))

(* ---- a drive taken out safely (mynos-e35k.12) ----

   Fs.Finish from a person's program (eject, Files), not init, to the file
   service of one of the other drives: refused, with their names, while
   programs have files open there; else all is written, the drive's own cache
   too, the folder unmounted and the drive let go (Block.Eject). The service
   then ends, as when the drive is gone. Asked by the disks service
   (mynos-onhm.2, to change the drive's partitions or formats): the same,
   but the drive is not ejected; the watch below starts a file service for
   it again once that service has done. *)

(* who may ask: a program of this machine's, not a confined one *)
let may_eject caller ~service =
  Ipc.remote caller = None && not (Fsguard.confined caller.Ipc.pid ~service)

(* [holders]: the processes that have files open there *)
let not_busy holders =
  match List.sort_uniq compare holders with
  | [] -> ()
  | pids ->
    let all = try Mynos.processes () with _ -> [] in
    let name pid = match List.find_opt (fun p -> p.Mynos.p_pid = pid) all with
      | Some p -> Printf.sprintf "%s (pid %d)" p.Mynos.name pid | None -> Printf.sprintf "pid %d" pid in
    failwith ("busy: files are open there, by " ^ String.concat ", " (List.map name pids))

(* the disks service asking *)
let from_disks caller =
  List.exists (fun (n, _, pid) -> n = Diskctl.service && pid = caller.Ipc.pid)
    (try Mynos.registered () with _ -> [])

(* false: a drive that cannot be let go (a card's slot): all is written all
   the same, and its service waits for it to go, serving nothing.
   ~eject:false (the disks service's): not ejected, the service ends *)
let let_go ?(eject = true) ~say ~at device =
  let d = Block.connect ~service:device () in
  Block.flush d;
  (try Mount.call (Mount.Umount at) with _ -> ());
  if not eject then begin
    say (Printf.sprintf "%s let go for the disks service: %s unmounted, all of it written" device at);
    true
  end else begin
    let ejected = match Block.call d Block.Eject with () -> true | exception _ -> false in
    say (Printf.sprintf "%s ejected: %s unmounted, all of it written" device at);
    ejected
  end

(* ---- the other drives (mynos-ewyy.3) ----

   Who has the system's disk looks for the drives that come after it (a USB
   stick, a card in a second slot) every two seconds: for each with a FAT
   volume it starts a fatfs of its own (fatfs.byte DEVICE), for an ext2 one an
   ext2fs, for an exFAT one an exfatfs, for an NTFS one an ntfsfs, for an ext4 one an ext4fs, which mounts it at /mnt/DEVICE. That one looks at its drive every
   two seconds too: gone (umsd: "the drive was removed"), it unmounts it and
   ends; another is started when it is back. *)

let others = [ "usb0"; "usb1"; "usb2"; "usb3"; "usb4"; "usb5"; "usb6"; "usb7"; "sd1"; "ahci0" ]

(* what is started for a drive: its program, the volume's kind, the name of its
   service. An exFAT or NTFS volume before a FAT one: a disk that has both (a Mac's
   GPT, Ventoy's sticks) has its files on the exFAT, and on the FAT what
   starts a PC. (So with an ext4 beside an EFI system partition; but on a
   Raspberry Pi OS card the FAT one, config.txt's, is shown, as before)
   A PC's SATA disk (ahci0) only when it holds MyNOS (the imager's install,
   its FAT volume labelled MYNOS), read only (fatfs.byte ahci0 ro): a stick
   reads the installed system's files (a hardware round's), never writes
   them; a laptop's own system (Windows', Linux's) is left alone *)
let program_for s d =
  if s = "ahci0" then (if has_fat d && fat_label d = "MYNOS" then Some ("fatfs", "a FAT", "fatfs-", [ "ro" ]) else None)
  else if exfat_start d <> None then Some ("exfatfs", "an exFAT", "exfat-", [])
  else if ntfs_start d <> None then Some ("ntfsfs", "an NTFS", "ntfs-", [])
  else if has_fat d && not (only_esp d && ext4_start d <> None) then Some ("fatfs", "a FAT", "fatfs-", [])
  else if ext2_label d <> None then Some ("ext2fs", "an ext2", "ext2-", [])
  else if ext4_start d <> None then Some ("ext4fs", "an ext4", "ext4-", []) else None

let watch ~say ~taken =
  let started = Hashtbl.create 4 in
  while true do
    Mynos.sleep 2.;
    List.iter (fun s ->
        if s <> taken && registered s && not (List.exists (fun p -> registered (p ^ s)) [ "fatfs-"; "ext2-"; "exfat-"; "ntfs-"; "ext4-" ])
           (* (one that still checks its drive has no service yet) *)
           && (match Hashtbl.find_opt started s with
               | Some (t, pid) -> Mynos.uptime () -. t > 30.
                                  && (match Mynos.process_info pid with
                                      | Some { Mynos.alive; _ } -> not alive | None -> true | exception Mynos.Error _ -> true)
               | None -> true)
           && not (Diskctl.busy s) then   (* (its partitions being changed: mynos-onhm.2) *)
          match (match Block.connect ~service:s () with
              | d -> program_for s d
              | exception _ -> None) with        (* (gone: umsd's own error, not Mynos.Error) *)
          | None -> ()
          | Some (program, kind, prefix, args) ->
            let name = prefix ^ s in
            Hashtbl.replace started s (Mynos.uptime (), 0);
            match Mynos.spawn "ocamlrun" (Array.of_list ([ "ocamlrun"; "/sbin/" ^ program ^ ".byte"; s ] @ args)) with
            | pid ->
              Hashtbl.replace started s (Mynos.uptime (), pid);
              say (Printf.sprintf "%s, %s volume: %s (pid %d) at /mnt/%s%s" s kind name pid s
                            (if args = [ "ro" ] then ", read only" else ""))
            | exception Mynos.Error (_, c) -> say (s ^ ": not started: " ^ Mynos.error_name c)) others
  done
