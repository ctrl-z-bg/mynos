(* The block devices (block/1: umsd's usb0..., ata0, ahci0, vblk0, sd0...),
   which of them MyNOS started from, and their file services. The system's,
   for the system only: a disk's sectors are every file of it (the drivers
   answer the system's namespace alone, mynos_fromSystem). *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

let u8 s i = Char.code s.[i]
let u16 s i = u8 s i lor (u8 s (i + 1) lsl 8)
(* (on an i386, right below 2^30: disks of 512 GB) *)
let u32 s i = u16 s i lor (u16 s (i + 2) lsl 16)

type dev = {
  name : string;            (* its service: "usb1" *)
  sectors : int;
  model : string;
  boot : string option;     (* why it is the system's: "/mnt/disk0", "/boot" *)
  mounted : (string * string) list;   (* its file services: (where, service) *)
}

let prefixes = [ "usb"; "ata"; "ahci"; "vblk"; "sd"; "nvme"; "mmc" ]

let is_block name =
  List.exists (fun p ->
      String.starts_with ~prefix:p name && String.length name > String.length p
      && String.for_all (fun c -> c >= '0' && c <= '9') (String.sub name (String.length p) (String.length name - String.length p)))
    prefixes

let kind_name name =
  if String.starts_with ~prefix:"usb" name then "a USB drive"
  else if String.starts_with ~prefix:"ahci" name then "a SATA disk"
  else if String.starts_with ~prefix:"ata" name then "an ATA disk"
  else if String.starts_with ~prefix:"vblk" name then "a virtio disk"
  else if String.starts_with ~prefix:"sd" name then "an SD card"
  else "a disk"

let connect name = try Block.connect ~service:name () with
  | Ipc.Remote_error (_, m) -> bad "%s: %s" name m
  | Mynos.Error _ -> bad "%s: no such device" name

let model d name =
  match Block.call d Block.Model with
  | "" -> kind_name name
  | m -> m
  | exception _ -> kind_name name

(* {1 Volumes}: where a disk's FAT volume starts (the whole disk, or the
   first FAT partition of its MBR), as fatfs reads it (services/fs/drives.ml) *)

let fat_types = [ 0x01; 0x04; 0x06; 0x0B; 0x0C; 0x0E ]

let is_bpb s = u16 s 11 = 512 && List.mem (u8 s 13) [ 1; 2; 4; 8; 16; 32; 64; 128 ] && (u8 s 16 = 1 || u8 s 16 = 2)

let partitions s0 =
  if u16 s0 510 <> 0xAA55 then []
  else List.filter_map (fun i ->
      let e = 446 + 16 * i in
      if u8 s0 (e + 4) = 0 then None else Some (u8 s0 (e + 4), u32 s0 (e + 8), u32 s0 (e + 12))) [ 0; 1; 2; 3 ]

(* 64 bits (an i386's: the low 30, disks of 512 GB) *)
let u64 s i = if Sys.int_size > 32 then u32 s i lor ((u32 s (i + 4)) lsl 32) else u32 s i

(* a GPT (mynos-85gq: a machine's own disk): its protective MBR (0xEE) and
   its primary header; its entries: (type GUID's bytes, first, last sector) *)
let esp_type = "\x28\x73\x2A\xC1\x1F\xF8\xD2\x11\xBA\x4B\x00\xA0\xC9\x3E\xC9\x3B"
let data_type = "\xA2\xA0\xD0\xEB\xE5\xB9\x33\x44\x87\xC0\x68\xB6\xB7\x26\x99\xC7"

let is_protective s0 = List.exists (fun (t, _, _) -> t = 0xEE) (partitions s0)

let gpt_header h = String.length h >= 92 && String.sub h 0 8 = "EFI PART"

(* the entries a header [h] points to *)
let gpt_entries d h =
  let at = u64 h 72 and n = min (u32 h 80) 128 and size = u32 h 84 in
  if size < 128 || size > 512 || 512 mod size <> 0 || at < 2 || at >= Block.sectors d then []
  else
    let per = 512 / size in
    let e = Block.read d at ((n + per - 1) / per) in
    List.filter_map (fun i ->
        let o = i * size in
        let t = String.sub e o 16 in
        if t = String.make 16 '\000' then None else Some (t, u64 e (o + 32), u64 e (o + 40)))
      (List.init n Fun.id)

let gpt_partitions d =
  let s0 = Block.read d 0 1 in
  if not (u16 s0 510 = 0xAA55 && is_protective s0) then []
  else
    let h = Block.read d 1 1 in
    if gpt_header h then gpt_entries d h else []

let fat_base d =
  let s0 = Block.read d 0 1 in
  if is_bpb s0 then Some 0
  else match List.find_map (fun (t, start, _) -> if List.mem t fat_types then Some start else None) (partitions s0) with
    | Some b -> Some b
    | None ->
      List.find_map (fun (t, first, _) ->
          if (t = esp_type || t = data_type) && first > 0 && (try is_bpb (Block.read d first 1) with _ -> false)
          then Some first else None) (try gpt_partitions d with _ -> [])

(* where the partitions end: what a copy of the disk needs (its MBR, the
   boot loader in the gap before the first). A GPT's: None (a stick is not
   made from it) *)
let used_sectors d =
  let s0 = Block.read d 0 1 in
  match partitions s0 with
  | [] -> None
  | ps when is_protective s0 -> ignore ps; None
  | ps -> Some (List.fold_left (fun m (_, start, count) -> max m (start + count)) 0 ps)

(* the disk's FAT volume: where it starts, its sectors (its boot sector's) *)
let fat_volume d =
  match fat_base d with
  | Some base ->
    let bs = Block.read d base 1 in
    let total = if u16 bs 19 <> 0 then u16 bs 19 else u32 bs 32 in
    Some (base, total)
  | None -> None

(* a SATA disk's serial number, as its driver describes it (ahcid: "...,
   serial SERIAL; sectors..."): what /etc/drivers/ahciwrite names *)
let serial name =
  match Ipc.describe name with
  | d ->
    let s = d.Ipc.summary in
    let key = ", serial " in
    let rec find i =
      if i + String.length key > String.length s then None
      else if String.sub s i (String.length key) = key then Some (i + String.length key)
      else find (i + 1) in
    (match find 0 with
     | Some j ->
       let e = try String.index_from s j ';' with Not_found -> String.length s in
       let v = String.trim (String.sub s j (e - j)) in
       if v = "" || v = "(none)" then None else Some v
     | None -> None)
  | exception _ -> None

(* an ext2 volume labelled MYNOS on the whole disk or its first Linux
   partition (drives.ml's ext2_label) *)
let ext2_mynos d =
  let label at =
    let b = Block.read d (at + 2) 1 in
    if u16 b 56 = 0xEF53 then
      let s = String.sub b 120 16 in
      Some (match String.index_opt s '\000' with Some i -> String.sub s 0 i | None -> s)
    else None in
  try
    match label 0 with
    | Some l -> l = "MYNOS"
    | None ->
      List.exists (fun (t, start, _) -> t = 0x83 && label start = Some "MYNOS") (partitions (Block.read d 0 1))
  with _ -> false

(* {1 Which device a mounted FAT volume is on}: a file of random bytes put
   there through its file service, then looked for in each disk's root
   folder, by its sectors. Nothing else tells it: the system's fatfs, at
   /mnt/disk0, chose its disk itself (Drives.system), and two disks may be
   alike (the second written from the first) *)

let probe_name = "IMGPROBE.TMP"
let probe_short = "IMGPROBETMP"

let random_bytes n =
  try In_channel.with_open_bin "/dev/urandom" (fun ic -> really_input_string ic n)
  with _ -> Random.self_init (); String.init n (fun _ -> Char.chr (Random.int 256))

let holds_probe d token =
  match fat_base d with
  | None -> false
  | Some base ->
    let bs = Block.read d base 1 in
    if not (is_bpb bs) then false
    else begin
      let spc = u8 bs 13 and reserved = u16 bs 14 and nfats = u8 bs 16 and root_entries = u16 bs 17 in
      let fat_size = if u16 bs 22 <> 0 then u16 bs 22 else u32 bs 36 in
      let total = if u16 bs 19 <> 0 then u16 bs 19 else u32 bs 32 in
      let root_sectors = (root_entries * 32 + 511) / 512 in
      let root_start = base + reserved + nfats * fat_size in
      let first_data = root_start + root_sectors in
      let clusters = (total - (first_data - base)) / max spc 1 in
      let fat32 = clusters >= 65525 in
      let cluster_lba c = first_data + (c - 2) * spc in
      let found = ref false in
      let scan sec =
        for i = 0 to 15 do
          let e = 32 * i in
          if String.sub sec e 11 = probe_short && u8 sec (e + 11) land 0x18 = 0 then begin
            let c = u16 sec (e + 26) lor ((u16 sec (e + 20) land 0x0FFF) lsl 16) in
            if c >= 2 && c < clusters + 2 && Block.read d (cluster_lba c) 1 = token then found := true
          end
        done in
      if not fat32 then
        for s = root_start to root_start + root_sectors - 1 do
          if not !found then scan (Block.read d s 1)
        done
      else begin
        let next c =
          let off = c * 4 in
          let s = Block.read d (base + reserved + off / 512) 1 in
          u16 s (off mod 512) lor ((u16 s (off mod 512 + 2) land 0x0FFF) lsl 16) in
        let rec walk c n =
          if c >= 2 && c < clusters + 2 && n < 4096 && not !found then begin
            let lba = cluster_lba c in
            for k = 0 to spc - 1 do if not !found then scan (Block.read d (lba + k) 1) done;
            walk (next c) (n + 1)
          end in
        walk (u32 bs 44 land 0x0FFFFFFF) 0
      end;
      !found
    end

(* the devices (among [names]) whose FAT volume is mounted at [at] *)
let probe at names =
  let token = random_bytes 512 in
  let f = Filename.concat at probe_name in
  Fun.protect ~finally:(fun () -> try Sys.remove f; ignore (Sys.readdir at) with Sys_error _ -> ())
    (fun () ->
       Out_channel.with_open_bin f (fun oc -> output_string oc token);
       (* (a listing: the file service writes the folder's entries first) *)
       ignore (Sys.readdir at);
       List.filter (fun n -> try holds_probe (Block.connect ~service:n ()) token with _ -> false) names)

(* {1 The devices} *)

let names () =
  List.sort_uniq compare
    (List.filter_map (fun (n, _, _) -> if is_block n then Some n else None) (Mynos.registered ()))

let mounts () = try Mount.call Mount.List with _ -> []

(* the device a file service is for, by its name: "fatfs-usb1", "ext2-usb1" *)
let service_device s =
  List.find_map (fun p ->
      if String.starts_with ~prefix:p s && s <> "fatfs-boot" then
        Some (String.sub s (String.length p) (String.length s - String.length p))
      else None) [ "fatfs-"; "ext2-"; "exfat-" ]

(* the devices, each with its size, its model, whether it is the system's
   (where /mnt/disk0 and /boot are) and where it is mounted; [unsure]: what
   could not be told (an ext2 system's disk: each ext2 MYNOS one taken for
   it) *)
let list () =
  let ns = names () in
  let ms = mounts () in
  let system = List.filter (fun (e : Mount.entry) -> e.path = "/mnt/disk0" || e.path = "/boot") ms in
  let boot = Hashtbl.create 4 in
  List.iter (fun (e : Mount.entry) ->
      match service_device e.service with
      | Some dev -> Hashtbl.replace boot dev e.path
      | None ->
        if e.service = "fatfs" || e.service = "fatfs-boot" then
          List.iter (fun dev -> Hashtbl.replace boot dev e.path) (probe e.path ns)
        else
          (* an ext2 system's disk: which, ext2fs does not say *)
          List.iter (fun dev ->
              try if ext2_mynos (Block.connect ~service:dev ()) then Hashtbl.replace boot dev (e.path ^ ", ext2 MYNOS")
              with _ -> ()) ns) system;
  let unsure = List.exists (fun (e : Mount.entry) -> e.service <> "fatfs" && e.service <> "fatfs-boot"
                                                     && service_device e.service = None) system in
  let found_system = Hashtbl.length boot > 0 in
  let devs = List.filter_map (fun n ->
      match Block.connect ~service:n () with
      | d ->
        Some { name = n; sectors = Block.sectors d; model = model d n; boot = Hashtbl.find_opt boot n;
               mounted = List.filter_map (fun (e : Mount.entry) ->
                   if service_device e.service = Some n && e.root = "" then Some (e.path, e.service) else None) ms }
      | exception _ -> None) ns in
  (devs, (if system <> [] && not found_system then Some "the system's disk was not found among them"
          else if unsure then Some "the system's disk is ext2: each ext2 MYNOS disk is taken for it" else None))

let mb sectors = sectors / 2048

let describe d =
  Printf.sprintf "%-6s %7d MB  %-28s %s" d.name (mb d.sectors) d.model
    (String.concat "; "
       ((match d.boot with Some w -> [ "MyNOS started from it (" ^ w ^ ")" ] | None -> [])
        @ List.map (fun (p, _) -> "mounted at " ^ p) d.mounted))

(* whether the driver takes a write: sector 0 written as it is *)
let writable d =
  match Block.read d 0 1 with
  | s -> (match Block.call d (Block.Write (0, s)) with () -> Ok () | exception Ipc.Remote_error (_, m) -> Error m
                                                     | exception Failure m -> Error m)
  | exception Failure m -> Error m

(* {1 Its file service}: stopped before the device is written (it keeps the
   FAT in its memory), started after *)

let owner service = List.find_map (fun (n, _, pid) -> if n = service then Some pid else None) (Mynos.registered ())

let rec wait_for ?(step = 0.2) n f = f () || (n > 0 && (Mynos.sleep step; wait_for ~step (n - 1) f))

let stop_services ~say dev =
  List.iter (fun service ->
      List.iter (fun (e : Mount.entry) ->
          if e.service = service then
            (try Mount.call (Mount.Umount e.path); say (Printf.sprintf "%s: %s unmounted" dev e.path)
             with e' -> say (Printf.sprintf "%s: %s not unmounted: %s" dev e.path (Printexc.to_string e')))) (mounts ());
      match owner service with
      | Some pid ->
        (try Mynos.kill pid with _ -> ());
        if not (wait_for 50 (fun () -> owner service = None)) then bad "%s: its %s (pid %d) does not end" dev service pid
      | None -> ()) [ "fatfs-" ^ dev; "ext2-" ^ dev; "exfat-" ^ dev ]

(* the device's FAT volume, mounted at /mnt/DEV by a fatfs of its own (as
   the system's fatfs starts one for a drive put in: its watch may have
   done it already) *)
let mount_fat ~say dev =
  let at = "/mnt/" ^ dev and service = "fatfs-" ^ dev in
  let state () = match Mount.call (Mount.Resolve at) with
    | s, "", ro when s = service && owner service <> None -> if ro then `Read_only else `Mounted
    | _ -> `No | exception _ -> `No in
  let started = ref false in
  let start () =
    if not !started && owner service = None then begin
      started := true;
      try ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/sbin/fatfs.byte"; dev |])
      with Mynos.Error (_, c) -> bad "%s: fatfs not started: %s" dev (Mynos.error_name c)
    end in
  (* (a SATA disk holding MyNOS: the system's fatfs mounts it read only, a
     fatfs that writes nothing: that one ended, ours started) *)
  let rec go n =
    match state () with
    | `Mounted -> ()
    | `Read_only when n > 0 -> stop_services ~say:(fun _ -> ()) dev; started := false; start (); Mynos.sleep 0.2; go (n - 1)
    | `No when n > 0 -> start (); Mynos.sleep 0.2; go (n - 1)
    | _ -> bad "%s: its FAT volume is not mounted at %s to be written" dev at in
  go 150;
  say (Printf.sprintf "%s: mounted at %s" dev at);
  at

(* written to the device, then unmounted, its fatfs ended *)
let unmount ~say dev =
  let at = "/mnt/" ^ dev in
  (try ignore (Sys.readdir at) with Sys_error _ -> ());
  (try Block.flush (Block.connect ~service:dev ()) with _ -> ());
  stop_services ~say:(fun _ -> ()) dev;
  say (Printf.sprintf "%s: written, %s unmounted" dev at)
