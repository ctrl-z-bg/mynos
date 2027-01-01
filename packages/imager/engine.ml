(* The imager's work inside MyNOS (mynos-36y6.2): a profile onto a block
   device, from MyNOS's own disk (self), a release's image or an image
   file; the device read back and compared, then its MyNOS disk given the
   profile's settings and packages, as the PC's tools/imager/imager.py
   gives a card. Run by the service (the system: it writes devices), for an
   administrator's imager command. *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

type source = Self | Release of string | Image of string

type job = {
  path : string;                          (* the profile's, for messages *)
  text : string;
  names : (string * string) list;         (* a name the profile has: its file's path *)
  contents : (string * string) list;      (* that path: its bytes, read by who asked *)
  wifi_pass : string option;              (* asked at the keyboard *)
  target : string;
  source : source;
  plan_only : bool;
  show_plan : bool;
  releases : string;                      (* GitHub's API, or another that answers as it *)
}

let releases_default = "https://api.github.com/repos/ctrl-z-bg/mynos/releases/"

let profile job =
  let p = Profile.parse ~path:job.path ~text:job.text
      ~resolve:(fun name ~folder:_ -> List.assoc_opt name job.names)
      ~load:(fun f -> match List.assoc_opt f job.contents with Some t -> t | None -> raise (Sys_error (f ^ ": not sent"))) in
  (match job.wifi_pass with Some pw when p.Profile.wifi_ssid <> None && p.wifi_pass = None -> p.wifi_pass <- Some pw | _ -> ());
  p

(* the machines: this package's (tools/imager/machines, the PC's) *)
let machines () =
  let here = Filename.concat (Filename.dirname Sys.executable_name) "machines" in
  let f = List.find_opt Sys.file_exists [ here; "/usr/local/pkg/imager/machines" ] in
  match f with
  | Some f -> Profile.machines_of_text (In_channel.with_open_bin f In_channel.input_all)
  | None -> bad "no table of machines (/usr/local/pkg/imager/machines): pkg install imager again"

let kind_of_arch () = match Machine.name () with "aarch64" -> "raspi" | _ -> "pc"

let mb_of_bytes n = (n + (1 lsl 20) - 1) lsr 20

(* {1 Paths on the device's MyNOS disk} *)

let rec mkdir_p d =
  if d <> "/" && d <> "." && not (Sys.file_exists d) then begin
    mkdir_p (Filename.dirname d);
    try Sys.mkdir d 0o755 with Sys_error _ when Sys.file_exists d -> ()
  end

let rec rm_rf p =
  if Sys.file_exists p then
    if Sys.is_directory p then begin
      Array.iter (fun f -> rm_rf (Filename.concat p f)) (Sys.readdir p);
      Sys.rmdir p
    end else Sys.remove p

let empty_dir p = if Sys.file_exists p && Sys.is_directory p then Array.iter (fun f -> rm_rf (Filename.concat p f)) (Sys.readdir p)

let write_file path text =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc text)

let copy_file src dst =
  mkdir_p (Filename.dirname dst);
  In_channel.with_open_bin src (fun ic ->
      Out_channel.with_open_bin dst (fun oc ->
          let b = Bytes.create 65536 in
          let rec go () = match In_channel.input ic b 0 65536 with
            | 0 -> () | n -> Out_channel.output oc b 0 n; go () in
          go ()))

(* {1 Sources} *)

(* a release's image (tools/make-release.sh: NAME-KIND.img.xz and its
   .sha256), found among its files (GitHub's API), downloaded through netd
   into the cache, its SHA-256 checked (one there already: checked again) *)
let release_image ~say ~releases tag kind =
  let url = releases ^ (if tag = "latest" then "latest" else "tags/" ^ tag) in
  let rel = try Json.of_string (Repo.fetch url) with
    | Repo.Bad m -> bad "release %s: not found (%s)" tag m
    | Json.Error m -> bad "release %s: %s" tag m in
  let s k v = match Json.member k v with Json.Null -> "" | x -> Json.to_string_value x in
  let name = s "tag_name" rel in
  let assets = match Json.member "assets" rel with
    | Json.Array l -> List.map (fun a -> (s "name" a, s "browser_download_url" a)) l | _ -> [] in
  let suffix = "-" ^ kind ^ ".img.xz" in
  let img = List.find_opt (fun (n, _) -> String.ends_with ~suffix n) assets in
  match img with
  | Some (file, img_url) when List.mem_assoc (file ^ ".sha256") assets ->
    let want = match Profile.words (Repo.fetch (List.assoc (file ^ ".sha256") assets)) with
      | w :: _ -> String.lowercase_ascii (String.trim w) | [] -> "" in
    let dir = Filename.concat Repo.cache "releases" in
    mkdir_p dir;
    let kept = Filename.concat dir file in
    if Sys.file_exists kept && (say (Printf.sprintf "%s: in the cache, its SHA-256 checked" file); Sha256.file kept = want)
    then kept
    else begin
      say (Printf.sprintf "downloading %s (release %s)" file (if name = "" then tag else name));
      let part = kept ^ ".part" in
      let sum = Sha256.init () and got = ref 0 and last = ref 0 in
      (try
         Out_channel.with_open_bin part (fun oc ->
             let stream status _ =
               if status <> 200 then None
               else Some (fun data ->
                   output_string oc data;
                   Sha256.feed_string sum data;
                   got := !got + String.length data;
                   if !got - !last >= 4 lsl 20 then (last := !got; say (Printf.sprintf "  %d MB" (!got lsr 20)))) in
             match Http.request ~timeout:60000 ~headers:[ "user-agent", "mynos-imager" ] ~stream img_url with
             | { Http.status = 200; truncated = false; _ } -> ()
             | { Http.status = 200; _ } -> bad "%s: the connection ended after %d bytes" file !got
             | r -> bad "%s: %d %s" img_url r.Http.status r.Http.reason
             | exception Http.Error m -> bad "%s: %s" img_url m)
       with e -> (try Sys.remove part with Sys_error _ -> ()); raise e);
      if Sha256.hex sum <> want then begin
        Sys.remove part;
        bad "%s: its SHA-256 is not the release's: not used" file
      end;
      Sys.rename part kept;
      kept
    end
  | _ ->
    bad "release %s: no %s image in it (made by tools/make-release.sh since 2026-12-28)"
      (if name = "" then tag else name) kind

(* a raw image's kind, from its first sector: GRUB's MBR (a PC's stick,
   tools/make-usb-pc.sh), or a FAT partition without it (a Pi's card) *)
let image_kind s0 =
  let has sub s = let n = String.length sub in
    let rec at i = i + n <= String.length s && (String.sub s i n = sub || at (i + 1)) in at 0 in
  if String.length s0 < 512 then None
  else if has "GRUB" (String.sub s0 0 446) then Some "pc"
  else if List.exists (fun (t, _, _) -> List.mem t Disks.fat_types) (Disks.partitions s0) then Some "raspi"
  else None

let kind_text = function "raspi" -> "a Raspberry Pi's card" | "pc" -> "a PC's stick" | k -> k

(* {1 Writing}: the image in pieces of 1 MB, by their numbers (any order);
   sector 0 zeroed first, all the rest read back and compared piece by
   piece, then sector 0 written and read back: no file service takes the
   device for a volume before it is whole and checked (the system's fatfs
   starts one for each FAT drive it sees, which may write to its volume:
   once, during a read back, sectors 2048 to 4095 were not as written) *)

let piece = 2048          (* sectors *)

let write_image ~say dev sectors produce =
  let d = Disks.connect dev in
  let n = (sectors + piece - 1) / piece in
  let sums = Array.make n "" in
  let first = ref "" in
  let done_ = ref 0 and shown = ref 0 in
  let total_mb = sectors / 2048 in
  let io f = try f () with Failure m -> bad "%s: %s" dev m in
  io (fun () -> Block.write d 0 (String.make 512 '\000'));
  let put i data =
    if i < 0 || i >= n || String.length data <> min piece (sectors - i * piece) * 512 then
      bad "a piece of the image out of place (%d)" i;
    (* (piece 0's sum with its sector 0 as it is meanwhile: zeros) *)
    sums.(i) <- Digest.string (if i = 0 then String.make 512 '\000' ^ String.sub data 512 (String.length data - 512) else data);
    io (fun () ->
        if i = 0 then begin
          first := String.sub data 0 512;
          if String.length data > 512 then Block.write d 1 (String.sub data 512 (String.length data - 512))
        end else Block.write d (i * piece) data);
    incr done_;
    if !done_ * 100 / n >= !shown + 10 then begin
      shown := !done_ * 100 / n;
      say (Printf.sprintf "writing %s: %d of %d MB" dev (!done_ * piece / 2048) total_mb)
    end in
  produce put;
  Array.iteri (fun i s -> if s = "" then bad "the image's piece %d did not come" i) sums;
  io (fun () -> Block.flush d);
  say (Printf.sprintf "reading %s back" dev);
  let wrong a b = bad "%s: sectors %d to %d do not read back as they were written: not a device to trust" dev a b in
  for i = 0 to n - 1 do
    let k = min piece (sectors - i * piece) in
    let back = io (fun () -> Block.read d (i * piece) k) in
    if Digest.string back <> sums.(i) then wrong (i * piece) (i * piece + k - 1)
  done;
  io (fun () -> Block.write d 0 !first; Block.flush d);
  if io (fun () -> Block.read d 0 1) <> !first then wrong 0 0;
  say (Printf.sprintf "%s: %d MB written, read back the same" dev total_mb)

(* pieces from a stream of bytes: [feed] what comes, [finish] at its end *)
let pieces sectors put =
  let buf = Bytes.create (piece * 512) and fill = ref 0 and i = ref 0 in
  let emit () =
    if !fill > 0 then begin
      let want = min piece (sectors - !i * piece) * 512 in
      if !fill > want then bad "the image is longer than it said";
      if !fill < want then Bytes.fill buf !fill (want - !fill) '\000';
      put !i (Bytes.sub_string buf 0 want);
      incr i; fill := 0
    end in
  let feed b o len =
    let o = ref o and len = ref len in
    while !len > 0 do
      let k = min !len (piece * 512 - !fill) in
      Bytes.blit b !o buf !fill k;
      fill := !fill + k; o := !o + k; len := !len - k;
      if !fill = piece * 512 then emit ()
    done in
  (feed, emit)

(* a FAT volume's serial made new on a stick's copy (a GRUB's disk= and
   fatfs's MYNOS_DISK tell two MyNOS disks by it, mynos-85gq): [put]'s
   pieces patched where the volume's boot sector and its copy are; [base]
   the volume's first sector, else read from piece 0's MBR (a stream's
   pieces come in order) *)
let renew_serial ?base put =
  let base = ref base in
  let lo, hi = let r = Disks.random_bytes 4 in (Disks.u16 r 0, Disks.u16 r 2) in
  let patch b off =
    let fat32 = Disks.u16 (Bytes.sub_string b off 512) 22 = 0 in
    let o = off + if fat32 then 67 else 39 in
    Bytes.set b o (Char.chr (lo land 0xFF)); Bytes.set b (o + 1) (Char.chr (lo lsr 8));
    Bytes.set b (o + 2) (Char.chr (hi land 0xFF)); Bytes.set b (o + 3) (Char.chr (hi lsr 8)) in
  fun i data ->
    if !base = None && i = 0 && String.length data >= 512 then
      base := List.find_map (fun (t, start, _) -> if List.mem t Disks.fat_types then Some start else None)
          (Disks.partitions (String.sub data 0 512));
    match !base with
    | Some b when b >= i * piece && (b - i * piece + 1) * 512 <= String.length data
                  && Disks.is_bpb (String.sub data ((b - i * piece) * 512) 512) ->
      let bytes = Bytes.of_string data in
      let off = (b - i * piece) * 512 in
      patch bytes off;
      let backup = Disks.u16 data (off + 50) in
      let boff = off + backup * 512 in
      if backup > 0 && backup < 32 && boff + 512 <= String.length data
         && Disks.is_bpb (String.sub data boff 512) then patch bytes boff;
      put i (Bytes.to_string bytes)
    | _ -> put i data

(* the first [n] bytes an xz holds, decompressed *)
exception Enough of string
let xz_head xz n =
  let buf = Buffer.create n in
  try
    In_channel.with_open_bin xz (fun ic ->
        Xz.decode ic (fun b o len ->
            Buffer.add_subbytes buf b o (min len (n - Buffer.length buf));
            if Buffer.length buf >= n then raise (Enough (Buffer.contents buf))));
    Buffer.contents buf
  with Enough s -> s

(* a stick's image: where its FAT volume starts (its MBR's first FAT
   partition), from its first sector *)
let image_base s0 =
  match List.find_map (fun (t, start, _) -> if List.mem t Disks.fat_types then Some start else None)
          (Disks.partitions s0) with
  | Some b -> b
  | None -> bad "the image has no FAT partition: not a PC's stick"

(* {1 The clean-up of a copy of this MyNOS}: nothing of this machine's own on
   the device, unless the profile puts it there (mynos-36y6.2) *)

let emptied = [ "etc/secrets"; "var/log"; "var/trace"; "var/cache"; "var/hwinfo"; "home" ]
let removed = [ "etc/ipc/name"; "etc/ipc/peers"; "etc/keymap"; "etc/ntp"; "etc/hosts"; "etc/services";
                "etc/users"; "etc/autostart"; "etc/drivers"; "etc/installed"; "local/pkg/firstboot"; "local/pkg/.part" ]

(* what [keep] names on the copy: its files' bytes, by their paths there *)
let rec kept_files f =
  if not (Sys.file_exists f) then []
  else if Sys.is_directory f then
    List.concat_map (fun n -> kept_files (Filename.concat f n)) (Array.to_list (Sys.readdir f))
  else [ (f, In_channel.with_open_bin f In_channel.input_all) ]

let clean ?(keep = []) ~say at =
  let kept = List.concat_map (fun path ->
      match Profile.on_disk path with
      | Some rel ->
        let f = Filename.concat at rel in
        (match kept_files f with
         | [] -> say (Printf.sprintf "keep %s: not on this MyNOS" path); []
         | l -> l)
      | None -> []) keep in
  List.iter (fun d -> empty_dir (Filename.concat at d)) emptied;
  List.iter (fun f -> rm_rf (Filename.concat at f)) removed;
  mkdir_p (Filename.concat at "home/user");
  (* the first user named at its first start, as on a new stick *)
  write_file (Filename.concat at "etc/firstuser") "ask\n";
  say (Printf.sprintf "this machine's own taken off it: %s emptied; %s removed"
         (String.concat ", " (List.map (fun d -> "/" ^ d) emptied))
         (String.concat ", " (List.map (fun f -> "/" ^ f) removed)));
  List.iter (fun (f, text) -> write_file f text) kept;
  if keep <> [] then
    say (Printf.sprintf "kept, as this MyNOS has them: %s (%d files)" (String.concat " " keep) (List.length kept))

(* {1 The job} *)

let run ~say job =
  let p = profile job in
  let table = machines () in
  let m = match List.find_opt (fun (m : Profile.machine) -> m.m_name = p.machine) table with
    | Some m -> m
    | None -> bad "%s: no such machine (machines: %s)" p.machine
                (String.concat " " (List.map (fun (m : Profile.machine) -> m.m_name) table)) in
  let notes = ref [] in
  let note s = notes := s :: !notes in
  if m.ethernet = "no" && not (Profile.wifi p) then
    bad "%s has no Ethernet: the profile needs its wifi-ssid or wifi-env" m.description;
  if m.ethernet = "?" && not (Profile.wifi p) then note "no Wi-Fi in the profile: the network only by a cable, where MyNOS drives it";
  if m.wifi = "no" && Profile.wifi p then note (m.description ^ ": MyNOS does not drive its Wi-Fi: wifi.env is there for another chip");
  if p.filesystem = "ext2" then bad "filesystem ext2: not from MyNOS yet (the PC's tools/mynos-imager.sh makes such a card)";
  if m.kind = "raspi" && p.verbose = Some true then
    bad "verbose: a Raspberry Pi's card is made so by the PC's tools/mynos-imager.sh only";
  (* the device *)
  let devs, warn = Disks.list () in
  (match warn with
   | Some w when String.starts_with ~prefix:"the system's disk was not found" w ->
     bad "%s: which device MyNOS started from cannot be told: nothing is written" w
   | Some w -> note w
   | None -> ());
  let t = match List.find_opt (fun (d : Disks.dev) -> d.name = job.target) devs with
    | Some t -> t
    | None -> bad "%s: no such device (imager devices: %s)" job.target
                (String.concat " " (List.map (fun (d : Disks.dev) -> d.name) devs)) in
  (match t.boot with
   | Some w -> bad "%s: MyNOS started from it (%s): never written" t.name w
   | None -> ());
  (match Disks.writable (Disks.connect t.name) with
   | Ok () -> ()
   | Error e -> bad "%s: its driver does not take writes: %s" t.name e);
  (* a machine's own disk (ahci0...): MyNOS installed on it, a GPT
     (Install); a stick or a card: written as one *)
  let install = Install.internal t.name in
  if install && m.kind <> "pc" then
    bad "%s is %s: MyNOS is installed on a PC's own disk only (UEFI), not for %s" t.name (Disks.kind_name t.name)
      m.description;
  (* (ata: a SATA controller in IDE mode, or an old IDE disk; its driver
     writes it only when ahciwrite names its serial, which its description
     does not say yet: the MyNOS installed could not write its own disk,
     mynos-gqdz) *)
  if install && String.starts_with ~prefix:"ata" t.name then
    bad "%s: a disk seen in IDE mode: MyNOS is not installed on one yet (in the firmware's setup, the SATA controller in AHCI mode shows it as ahci0)" t.name;
  let target_serial =
    if install && String.starts_with ~prefix:"ahci" t.name then
      (match Disks.serial t.name with
       | Some s -> Some s
       | None -> bad "%s: its serial number is not known: the MyNOS installed could not write its own disk (/etc/drivers/ahciwrite)" t.name)
    else None in
  if p.keep <> [] && job.source <> Self then bad "keep: only with --from self (a file of this MyNOS kept on the copy)";
  (* the source: its kind, its size if known now *)
  let src_kind, src_sectors, src_text =
    match job.source with
    | Self ->
      let boot = List.filter (fun (d : Disks.dev) -> d.boot = Some "/mnt/disk0") devs in
      (match boot with
       | [ b ] ->
         (match Mount.call (Mount.Resolve "/mnt/disk0") with
          | ("fatfs", _, _) -> ()
          | (s, _, _) -> bad "--from self: the system's disk is %s's: only a FAT one is copied yet" s
          | exception _ -> bad "--from self: no system's disk");
         let src = Disks.connect b.name in
         let used = match Disks.used_sectors src, Disks.fat_volume src with
           | Some u, _ when not install -> u
           | _, Some (base, total) when install -> base + total
           | None, Some _ when Disks.gpt_partitions src <> [] ->
             bad "--from self: %s has a GPT (MyNOS installed on a disk): a stick is made --from release TAG" b.name
           | _ -> bad "--from self: %s has no partition table" b.name in
         (kind_of_arch (), Some (used, b.name), Printf.sprintf "this MyNOS's own disk (%s, its first %d MB)" b.name (used / 2048))
       | _ -> bad "--from self: the system's disk is not one device")
    | Release tag -> (m.kind, None, Printf.sprintf "release %s's image" tag)
    | Image f ->
      let len = try In_channel.with_open_bin f In_channel.length |> Int64.to_int with Sys_error e -> bad "%s" e in
      if len = 0 || len mod 512 <> 0 then bad "%s: not an image (its size is not whole sectors)" f;
      let s0 = In_channel.with_open_bin f (fun ic -> really_input_string ic 512) in
      (match image_kind s0 with
       | Some k -> (k, Some (len / 512, ""), Printf.sprintf "the image %s (%d MB)" f (len lsr 20))
       | None -> bad "%s: neither a PC's stick nor a Raspberry Pi's card (no MBR of theirs)" f) in
  if src_kind <> m.kind then
    bad "%s is %s, %s %s's: refused (--from release TAG gives the right kind)" src_text (kind_text src_kind) m.m_name
      (kind_text m.kind);
  (match src_sectors with
   | Some (s, _) when s > t.sectors && not install -> bad "%s: %d MB, the image %d MB" t.name (t.sectors / 2048) (s / 2048)
   | _ -> ());
  let install_mb = Option.value p.size ~default:Install.default_mb in
  (* the layout of a machine's own disk: as this machine starts (GRUB's
     platform, MYNOS_FIRMWARE from init), or the profile's (mynos-hxql) *)
  let layout, why = match p.partitions, Sys.getenv_opt "MYNOS_FIRMWARE" with
    | Some "mbr", _ -> (Install.Mbr, "the profile's partitions mbr")
    | Some _, _ -> (Install.Gpt, "the profile's partitions gpt")
    | None, Some "pc" -> (Install.Mbr, "this machine was started by a BIOS")
    | None, Some "efi" -> (Install.Gpt, "this machine was started by UEFI")
    | None, _ -> (Install.Gpt, "how this machine was started is not known (a stick made before 2027-01-01): as UEFI") in
  (* a BIOS's boot code, GRUB's: this MyNOS's disk's first MB (a stick's) *)
  let self_boot_area () = match src_sectors with
    | Some (_, boot) ->
      let src = Disks.connect boot in
      (match Disks.fat_volume src with
       | Some (base, _) when base = Install.start -> ()
       | _ -> bad "%s: its FAT volume does not start at 1 MB, as a stick of tools/make-usb-pc.sh's: no BIOS boot code to copy" boot);
      (try Block.read src 0 Install.start with Failure e -> bad "%s: %s" boot e)
    | None -> bad "no source" in
  if install && layout = Install.Mbr && job.source = Self then
    (try Install.check_boot_area (self_boot_area ()) with Install.Bad e -> bad "%s" e);
  (* the packages *)
  let pkgs = if p.packages = [] then None else begin
      let index = try Repo.read_index p.packages_from with Repo.Bad e -> bad "%s" e in
      let chosen, archives = try Repo.resolve index p.packages_from p.packages m notes with Repo.Bad e -> bad "%s" e in
      Some (index, chosen, archives)
    end in
  let left_out = ref [] in
  let files = Profile.settings p ~left_out in
  let summary = Printf.sprintf "%s: %s, %d MB" t.name t.model (t.sectors / 2048) in
  if job.show_plan then begin
    say (Printf.sprintf "%s (%s) onto %s" m.m_name m.description summary);
    say ("its system: " ^ src_text);
    if install then begin
      let ahci = match target_serial with Some _ -> "; /etc/drivers/ahciwrite naming its serial on it" | None -> "" in
      let mb = min install_mb ((t.sectors - 34 - Install.start) / 2048) in
      match layout with
      | Install.Gpt ->
        say (Printf.sprintf "%s: MyNOS installed on it, as a UEFI PC starts it (%s): a GPT, an EFI system partition of %d MB at most (FAT32, the system's files), the rest unallocated; all it holds lost%s"
               t.name why mb ahci)
      | Install.Mbr ->
        say (Printf.sprintf "%s: MyNOS installed on it, as a BIOS starts it (%s): an MBR with GRUB's boot code, the stick's, one partition of %d MB at most (FAT32, active, the system's files), the rest unallocated; all it holds lost%s"
               t.name why mb ahci)
    end;
    say (Printf.sprintf "its name %s; keymap %s; Wi-Fi %s; ssh keys %d; services %s; filesystem %s%s"
           (Option.value p.name ~default:"(none: mynos)") (Option.value p.keymap ~default:"(the default)")
           (if Profile.wifi p then "on" else "none") (List.length p.ssh_keys)
           (if p.services = [] then "as they come" else String.concat ", " p.services) p.filesystem
           (if p.verbose = Some true then ", verbose" else ""));
    Option.iter (fun (_, chosen, archives) ->
        let names = List.sort_uniq compare (List.filter_map (fun e -> Repo.str "name" e) chosen) in
        let size = List.fold_left (fun n (a : Repo.archive) -> n + a.size) 0 archives in
        say (Printf.sprintf "packages: %s (with what they need: %s), %d KB to put on it"
               (String.concat " " p.packages) (String.concat " " names) ((size + 1023) / 1024))) pkgs;
    if t.mounted <> [] then
      note (Printf.sprintf "%s is mounted (%s): unmounted first" t.name (String.concat ", " (List.map fst t.mounted)));
    if !left_out <> [] then note ("left out (no passphrase given): " ^ String.concat ", " !left_out);
    List.iter (fun n -> say ("note: " ^ n)) (List.rev !notes)
  end;
  if job.plan_only then summary
  else begin
    (* what comes from the network first: nothing written if it fails *)
    let got = match pkgs with
      | None -> []
      | Some (_, _, archives) -> (try Repo.download ~say archives with Repo.Bad e -> bad "%s" e) in
    let release_xz = ref None in
    let produce, sectors = match job.source, src_sectors with
      | Self, Some (used, boot) ->
        let src = Disks.connect boot in
        (* the volume's FAT after its files: what was written meanwhile is
           in the FAT copied (a file begun during the copy is then whole,
           or the room it took marked taken) *)
        let fat_end = match Disks.fat_base src with
          | Some base ->
            let bs = Block.read src base 1 in
            let fat_size = if Disks.u16 bs 22 <> 0 then Disks.u16 bs 22 else Disks.u32 bs 36 in
            base + Disks.u16 bs 14 + Disks.u8 bs 16 * fat_size
          | None -> 0 in
        let n = (used + piece - 1) / piece and last_fat = (fat_end - 1) / piece in
        let last_fat = min last_fat (n - 1) in
        let order = List.init (n - last_fat - 1) (fun k -> last_fat + 1 + k) @ List.init (last_fat + 1) Fun.id in
        ((fun put -> List.iter (fun i ->
             let k = min piece (used - i * piece) in
             put i (try Block.read src (i * piece) k with Failure e -> bad "%s: %s" boot e)) order), used)
      | Image f, Some (s, _) ->
        ((fun put ->
            let feed, finish = pieces s put in
            In_channel.with_open_bin f (fun ic ->
                let b = Bytes.create 65536 in
                let rec go () = match In_channel.input ic b 0 65536 with
                  | 0 -> () | k -> feed b 0 k; go () in
                go ());
            finish ()), s)
      | Release tag, _ ->
        let xz = release_image ~say ~releases:job.releases tag m.kind in
        release_xz := Some xz;
        let bytes = try In_channel.with_open_bin xz Xz.size with Xz.Bad e -> bad "%s: %s" xz e in
        let s = (bytes + 511) / 512 in
        if s > t.sectors then bad "%s: %d MB, the image %d MB" t.name (t.sectors / 2048) (mb_of_bytes bytes);
        ((fun put ->
            let feed, finish = pieces s put in
            say (Printf.sprintf "decompressing %s (%d MB) onto %s" (Filename.basename xz) (mb_of_bytes bytes) t.name);
            (try In_channel.with_open_bin xz (fun ic -> Xz.decode ic feed)
             with Xz.Bad e -> bad "%s: %s: damaged, or not xz's (half written: %s holds nothing usable)" xz e t.name);
            finish ()), s)
      | _ -> bad "no source" in
    Disks.stop_services ~say t.name;
    if install then begin
      (* the source's FAT volume, as Install takes it: its boot sector, its
         sectors by their numbers in it (from self: its clusters first, its
         FATs last, as for a stick) *)
      let bs, produce_volume = match job.source, src_sectors with
        | Self, Some (_, boot) ->
          let src = Disks.connect boot in
          let base, total = match Disks.fat_volume src with Some v -> v | None -> bad "%s: no FAT volume" boot in
          let bs = Block.read src base 1 in
          let fat_end = min total (Disks.u16 bs 14 + Disks.u8 bs 16 * Disks.u32 bs 36) in
          let chunks a b = List.init ((b - a + piece - 1) / piece) (fun k -> (a + k * piece, min piece (b - a - k * piece))) in
          (bs, fun emit ->
              List.iter (fun (v, k) -> emit v (try Block.read src (base + v) k with Failure e -> bad "%s: %s" boot e))
                (chunks fat_end total @ chunks 0 fat_end))
        | Image f, _ ->
          let s0 = In_channel.with_open_bin f (fun ic -> really_input_string ic 512) in
          let base = image_base s0 in
          let bs = In_channel.with_open_bin f (fun ic -> In_channel.seek ic (Int64.of_int (base * 512)); really_input_string ic 512) in
          (bs, fun emit ->
              In_channel.with_open_bin f (fun ic ->
                  In_channel.seek ic (Int64.of_int (base * 512));
                  let b = Bytes.create (piece * 512) in
                  let rec go v = match In_channel.really_input ic b 0 (piece * 512) with
                    | Some () -> emit v (Bytes.to_string b); go (v + piece)
                    | None ->
                      (* the end: what is there, in whole sectors *)
                      let rest = In_channel.input ic b 0 (piece * 512) in
                      if rest > 0 then emit v (Bytes.sub_string b 0 (rest / 512 * 512)) in
                  go 0))
        | Release _, _ ->
          (* produce: the stick's image, in pieces: the volume's from them *)
          let head = match !release_xz with
            | Some xz -> (try xz_head xz (4 lsl 20) with Xz.Bad e -> bad "%s: %s: damaged, or not xz's" xz e)
            | None -> bad "no release" in
          let base = image_base (String.sub head 0 512) in
          if String.length head < (base + 1) * 512 then bad "the release's image is shorter than its first partition";
          (String.sub head (base * 512) 512, fun emit ->
              produce (fun i data ->
                  let first = i * piece and k = String.length data / 512 in
                  if first + k > base then begin
                    let skip = max 0 (base - first) in
                    emit (first + skip - base) (String.sub data (skip * 512) ((k - skip) * 512))
                  end))
        | _ -> bad "no source" in
      let total = try Install.size_for (Disks.connect t.name) ~mb:install_mb bs with Install.Bad e -> bad "%s" e in
      let boot_area = if layout <> Install.Mbr then None else Some (match job.source with
          | Self -> self_boot_area ()
          | Image f ->
            (try In_channel.with_open_bin f (fun ic -> really_input_string ic (Install.start * 512))
             with End_of_file | Sys_error _ -> bad "%s: shorter than 1 MB" f)
          | Release _ ->
            (match !release_xz with
             | Some xz -> (try String.sub (xz_head xz (4 lsl 20)) 0 (Install.start * 512) with Xz.Bad e | Failure e -> bad "%s: %s" xz e)
             | None -> bad "no release")) in
      ignore (try Install.run ~layout ?boot_area ~say ~dev:t.name ~bs ~total produce_volume with Install.Bad e -> bad "%s" e)
    end else
      write_image ~say t.name sectors
        (match job.source, src_sectors with
         | Self, Some (_, boot) -> (fun put -> produce (renew_serial ?base:(Disks.fat_base (Disks.connect boot)) put))
         | _ -> (fun put -> produce (renew_serial put)));
    let at = try Disks.mount_fat ~say t.name with Disks.Bad e -> bad "%s" e in
    if not (Sys.file_exists (Filename.concat at "etc")) then
      bad "%s: no MyNOS disk on its FAT volume (an ext2 one: not from MyNOS yet)" t.name;
    if job.source = Self then clean ~keep:p.keep ~say at;
    if m.kind = "raspi" && not p.ocaml_native && Sys.file_exists (Filename.concat at "local/ocaml") then begin
      rm_rf (Filename.concat at "local/ocaml");
      say "OCaml's native compiler taken off (ocaml-native no)"
    end;
    (match m.kind, p.verbose with
     | "pc", Some v ->
       let cfg = Filename.concat at "boot/grub/grub.cfg" in
       (try
          let text = In_channel.with_open_bin cfg In_channel.input_all in
          (* GRUB's second entry: the kernel's messages on the screen *)
          let key = "set default=" in
          let rec find i =
            if i + String.length key + 1 > String.length text then None
            else if String.sub text i (String.length key) = key
                 && (let c = text.[i + String.length key] in c = '0' || c = '1') then Some (i + String.length key)
            else find (i + 1) in
          match find 0 with
          | Some j ->
            let text' = String.mapi (fun k c -> if k = j then (if v then '1' else '0') else c) text in
            if text' <> text then write_file cfg text'
          | None -> ()
        with Sys_error e -> note ("GRUB's settings: " ^ e))
     | _ -> ());
    List.iter (fun (dest, text) ->
        match Profile.on_disk dest with
        | Some f -> write_file (Filename.concat at f) text
        | None -> bad "%s: not a place on MyNOS's disk" dest) files;
    say (Printf.sprintf "the profile's settings on it: %d files" (List.length files));
    (* the installed MyNOS writes its own disk: its driver's switch, naming
       this disk alone (the clean-up took this machine's off) *)
    Option.iter (fun serial ->
        let f = Filename.concat at "etc/drivers/ahciwrite" in
        let had = try In_channel.with_open_bin f In_channel.input_all with Sys_error _ -> "" in
        let lines = List.map String.trim (String.split_on_char '\n' had) in
        if not (List.mem serial lines) then
          write_file f (had ^ (if had = "" || had.[String.length had - 1] = '\n' then "" else "\n") ^ serial ^ "\n");
        say (Printf.sprintf "/etc/drivers/ahciwrite on it: %s, its own disk, writable by it" serial)) target_serial;
    if install then begin
      (* the disk says it is one installed (the welcome window offers the
         installer only on a system without it: mynos-85gq.1) *)
      write_file (Filename.concat at "etc/installed") (Printf.sprintf "%s\n" t.name);
      let cfg = try In_channel.with_open_bin (Filename.concat at "boot/grub/grub.cfg") In_channel.input_all with Sys_error _ -> "" in
      let rec has i sub = i + String.length sub <= String.length cfg && (String.sub cfg i (String.length sub) = sub || has (i + 1) sub) in
      if not (has 0 "disk=$mynos_disk") then
        say "note: its GRUB does not say which disk it started (a stick made before 2026-12-29): with a stick of MyNOS beside it, the machine may take the stick's system"
    end;
    (match pkgs with
     | None -> ()
     | Some (index, chosen, archives) ->
       let need = Repo.need archives in
       (match Fs.call (Fs.connect ("fatfs-" ^ t.name)) Fs.Space with
        | _, free when need / 1024 > free ->
          bad "the packages want about %d MB at the first boot, %s has %d MB free" (need lsr 20) t.name (free / 1024)
        | _ -> ()
        | exception _ -> ());
       let repo = Filename.concat at "local/pkg/firstboot" in
       List.iter (fun (kept, dest) -> copy_file kept (Filename.concat repo dest)) got;
       write_file (Filename.concat repo Pkgdb.index_name) (Repo.device_index index chosen);
       write_file (Filename.concat repo "install") (String.concat "" (List.map (fun n -> n ^ "\n") p.packages));
       say (Printf.sprintf "packages on it, installed at its first start: %s" (String.concat " " p.packages)));
    Disks.unmount ~say t.name;
    summary
  end
