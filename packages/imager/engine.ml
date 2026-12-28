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

(* {1 The clean-up of a copy of this MyNOS}: nothing of this machine's own on
   the device, unless the profile puts it there (mynos-36y6.2) *)

let emptied = [ "etc/secrets"; "var/log"; "var/trace"; "var/cache"; "var/hwinfo"; "home" ]
let removed = [ "etc/ipc/name"; "etc/ipc/peers"; "etc/keymap"; "etc/ntp"; "etc/hosts"; "etc/services";
                "etc/users"; "etc/autostart"; "etc/drivers"; "local/pkg/firstboot"; "local/pkg/.part" ]

let clean ~say at =
  List.iter (fun d -> empty_dir (Filename.concat at d)) emptied;
  List.iter (fun f -> rm_rf (Filename.concat at f)) removed;
  mkdir_p (Filename.concat at "home/user");
  (* the first user named at its first start, as on a new stick *)
  write_file (Filename.concat at "etc/firstuser") "ask\n";
  say (Printf.sprintf "this machine's own taken off it: %s emptied; %s removed"
         (String.concat ", " (List.map (fun d -> "/" ^ d) emptied))
         (String.concat ", " (List.map (fun f -> "/" ^ f) removed)))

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
         let used = match Disks.used_sectors (Disks.connect b.name) with
           | Some u -> u | None -> bad "--from self: %s has no partition table" b.name in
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
   | Some (s, _) when s > t.sectors -> bad "%s: %d MB, the image %d MB" t.name (t.sectors / 2048) (s / 2048)
   | _ -> ());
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
    write_image ~say t.name sectors produce;
    let at = try Disks.mount_fat ~say t.name with Disks.Bad e -> bad "%s" e in
    if not (Sys.file_exists (Filename.concat at "etc")) then
      bad "%s: no MyNOS disk on its FAT volume (an ext2 one: not from MyNOS yet)" t.name;
    if job.source = Self then clean ~say at;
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
