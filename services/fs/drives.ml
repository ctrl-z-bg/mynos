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

let fat_types = [ 0x01; 0x04; 0x06; 0x0B; 0x0C; 0x0E ]

let first_partition s0 types =
  if u16 s0 510 <> 0xAA55 then None
  else Option.map (fun i -> 446 + 16 * i + 8) (List.find_opt (fun i -> List.mem (u8 s0 (446 + 16 * i + 4)) types) [ 0; 1; 2; 3 ])

(* a FAT volume on it: the whole disk, or a FAT partition of its MBR (a
   laptop's own disk, NTFS, before the USB stick in the list: the Samsung
   N510's, mynos-gx3x.11) *)
let has_fat d =
  match Bytes.of_string (Block.read d 0 1) with
  | s0 ->
    (u16 s0 11 = 512 && List.mem (u8 s0 13) [1; 2; 4; 8; 16; 32; 64; 128]
     && (u8 s0 16 = 1 || u8 s0 16 = 2))
    || first_partition s0 fat_types <> None
  | exception _ -> false

(* the label of the disk's FAT volume (the whole disk's, or its first FAT
   partition's): MyNOS's disks say MYNOS (tools/make-usb-pc.sh,
   make-sd-raspi.sh, grow-disk.sh, the tests' images) *)
let fat_label d =
  try
    let s0 = Bytes.of_string (Block.read d 0 1) in
    let whole = u16 s0 11 = 512 && (u8 s0 16 = 1 || u8 s0 16 = 2) in
    let at = if whole then 0 else match first_partition s0 fat_types with Some e -> u32 s0 e | None -> -1 in
    if at < 0 then ""
    else
      let b = Bytes.of_string (Block.read d at 1) in
      let fat32 = u16 b 22 = 0 in            (* (sectors per FAT 0: FAT32's place) *)
      String.trim (Bytes.sub_string b (if fat32 then 71 else 43) 11)
  with _ -> ""

(* its ext2 file system that ext2fs knows (services/ext2: its magic number, no
   "incompat" feature but the one it has), on the whole drive or on its first
   Linux partition: its label. A drive of another kind (ext4) is left alone:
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
      let s0 = Bytes.of_string (Block.read d 0 1) in
      match first_partition s0 [ 0x83 ] with
      | Some e when u16 s0 (e + 2) < 0x4000 -> known (u32 s0 e)
      | _ -> None
  with _ -> None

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
    match List.find_opt (fun (_, d) -> has_fat d) named with
    | Some (s, d) when any || not (usb_may_come ()) -> Some (Fat, s, d)
    | _ -> if tries > 0 then (Mynos.sleep 0.1; labelled ~any (tries - 1)) else None

(* no block service after 10 s, 30 s if there is USB (a drive's medium is
   found a few seconds after usbd starts, later for a card reader's slots):
   no disk (ata found none, or is not there) *)
let system () =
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

(* ---- the other drives (mynos-ewyy.3) ----

   Who has the system's disk looks for the drives that come after it (a USB
   stick, a card in a second slot) every two seconds: for each with a FAT
   volume it starts a fatfs of its own (fatfs.byte DEVICE), for an ext2 one an
   ext2fs, which mounts it at /mnt/DEVICE. That one looks at its drive every
   two seconds too: gone (umsd: "the drive was removed"), it unmounts it and
   ends; another is started when it is back. *)

let others = [ "usb0"; "usb1"; "usb2"; "usb3"; "sd1" ]

let watch ~say ~taken =
  let started = Hashtbl.create 4 in
  while true do
    Mynos.sleep 2.;
    List.iter (fun s ->
        if s <> taken && registered s && not (registered ("fatfs-" ^ s)) && not (registered ("ext2-" ^ s))
           && (match Hashtbl.find_opt started s with
               | Some t -> Mynos.uptime () -. t > 30. | None -> true) then
          match (match Block.connect ~service:s () with
              | d -> if has_fat d then Some ("fatfs", "FAT") else if ext2_label d <> None then Some ("ext2fs", "ext2") else None
              | exception _ -> None) with        (* (gone: umsd's own error, not Mynos.Error) *)
          | None -> ()
          | Some (program, kind) ->
            Hashtbl.replace started s (Mynos.uptime ());
            let name = (if kind = "FAT" then "fatfs-" else "ext2-") ^ s in
            match Mynos.spawn "ocamlrun" [| "ocamlrun"; "/sbin/" ^ program ^ ".byte"; s |] with
            | pid -> say (Printf.sprintf "%s, %s %s volume: %s (pid %d) at /mnt/%s" s
                            (if kind = "FAT" then "a" else "an") kind name pid s)
            | exception Mynos.Error (_, c) -> say (s ^ ": not started: " ^ Mynos.error_name c)) others
  done
