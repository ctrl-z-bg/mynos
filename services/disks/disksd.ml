(* disksd: the disks service, disks/1 (Diskctl; doc/decisions/disks.md 2,
   mynos-onhm.2): the drives, their partition tables (Parttab) and their
   formats (Fatmk) changed, for an administrator. Manual in init.rc: init
   starts it when a client asks (Diskctl.client), in the system's namespace,
   whose block services take writes.

   A job is checked first, as a whole: its operations applied to the
   table in memory, the formats planned; the plan said line by line. Carried
   out, it:
   - refuses the drive MyNOS runs from (the volume GRUB named, MYNOS_DISK;
     without it, every drive with a MYNOS volume), and a SATA disk that
     /etc/drivers/ahciwrite does not name (its driver would refuse it too);
   - says it is at work on the drive (Busy), so that the watch of the file
     services (services/fs/drives.ml) does not mount it meanwhile;
   - asks the drive's file services to let it go (fs/1's Finish, not
     ejected: drives.ml's from_disks): refused while files are open there;
     a read-only one is unmounted and ended;
   - writes the table (sector 0 last), reads it back, makes the volumes;
   - says it is done: the watch mounts the new volumes.
   One job at a time. *)

let say_log fmt = Printf.ksprintf (fun s -> Mynos.log ("disksd: " ^ s ^ "\n")) fmt

exception Refused of string
let refuse fmt = Printf.ksprintf (fun s -> raise (Refused s)) fmt

(* {1 The drives} *)

let prefixes = [ "usb"; "ata"; "ahci"; "vblk"; "sd"; "nvme"; "mmc" ]

let is_block name =
  List.exists (fun p ->
      String.starts_with ~prefix:p name && String.length name > String.length p
      && String.for_all (fun c -> c >= '0' && c <= '9') (String.sub name (String.length p) (String.length name - String.length p)))
    prefixes

let names () =
  List.sort_uniq compare (List.filter_map (fun (n, _, _) -> if is_block n then Some n else None) (Mynos.registered ()))

let connect name =
  try Block.connect ~service:name () with _ -> refuse "%s: no such drive" name

let model d name =
  match Block.call d Block.Model with
  | "" | exception _ -> name
  | m -> m

let reader d = fun lba n -> Block.read d lba n

let table d = Parttab.read (reader d) ~sectors:(Block.sectors d)

(* the drives MyNOS runs from: the one whose FAT volume GRUB named (init's
   MYNOS_DISK, Drives.wanted), else every drive with a MYNOS volume *)
let system_drives () =
  let ns = names () in
  let holds_mynos d = (Drives.has_fat d && Drives.fat_label d = "MYNOS") || Drives.ext2_label d = Some "MYNOS" in
  List.filter (fun n ->
      match Block.connect ~service:n () with
      | d ->
        (match Drives.wanted () with
         | Some id -> Drives.volume_id d = id && holds_mynos d
         | None -> holds_mynos d)
      | exception _ -> false) ns

(* a SATA disk's serial, as ahcid describes it ("..., serial SERIAL; ...") *)
let serial name =
  match Ipc.describe name with
  | exception _ -> None
  | d ->
    let s = d.Ipc.summary and key = ", serial " in
    let rec find i =
      if i + String.length key > String.length s then None
      else if String.sub s i (String.length key) = key then Some (i + String.length key)
      else find (i + 1) in
    match find 0 with
    | None -> None
    | Some j ->
      let e = try String.index_from s j ';' with Not_found -> String.length s in
      (match String.trim (String.sub s j (e - j)) with "" | "(none)" -> None | v -> Some v)

(* whether its driver takes writes: a SATA disk only if ahciwrite names it *)
let writable name =
  if not (String.starts_with ~prefix:"ahci" name) then Ok ()
  else
    let named = try
        String.split_on_char '\n' (In_channel.with_open_bin "/etc/drivers/ahciwrite" In_channel.input_all)
        |> List.concat_map (String.split_on_char ' ') |> List.map String.trim |> List.filter (( <> ) "")
      with Sys_error _ -> [] in
    match serial name with
    | Some s when List.mem s named -> Ok ()
    | Some _ -> Error (Printf.sprintf "%s is a computer's own disk that /etc/drivers/ahciwrite does not name: never written" name)
    | None -> Error (Printf.sprintf "%s: its serial is not known, so /etc/drivers/ahciwrite cannot name it" name)

let mounts () = try Mount.call Mount.List with _ -> []

(* the file services of a drive: fatfs-usb0, ext2-usb0 *)
let services_of name = [ "fatfs-" ^ name; "ext2-" ^ name ]

let registered n = List.exists (fun (m, _, _) -> m = n) (Mynos.registered ())

let owner n = List.find_map (fun (m, _, pid) -> if m = n then Some pid else None) (Mynos.registered ())

let describe_drive d =
  match table d with
  | Some t -> Parttab.describe t
  | None ->
    (match Block.read d 0 1 with
     | s0 when Parttab.is_bpb s0 -> [ "no table: a FAT volume on the whole drive" ]
     | _ -> if Drives.ext2_label d <> None then [ "no table: an ext2 volume on the whole drive" ] else [ "no table" ]
     | exception _ -> [ "not read" ])

let drives () =
  let sys = system_drives () in
  let ms = mounts () in
  List.filter_map (fun n ->
      match Block.connect ~service:n () with
      | exception _ -> None
      | d ->
        let system = List.mem n sys in
        let mounted = List.filter_map (fun (e : Mount.entry) ->
            if List.mem e.service (services_of n) && e.root = "" then Some e.path
            else if system && (e.path = "/mnt/disk0" || e.path = "/boot") && e.root = "" then Some e.path
            else None) ms in
        Some { Diskctl.name = n; sectors = Block.sectors d; model = model d n; system; mounted;
               table = (try describe_drive d with _ -> [ "not read" ]) }) (names ())

(* {1 The plan} *)

let mb s = s / 2048

let size_text = function
  | s when s >= 2048 * 1024 * 10 -> Printf.sprintf "%d GB" (s / (2048 * 1024))
  | s when s >= 2048 * 1024 -> Printf.sprintf "%.1f GB" (float s /. float (2048 * 1024))
  | s -> Printf.sprintf "%d MB" (mb s)

(* what a partition is for: its MBR type and its GPT type *)
let types_of kind =
  match String.lowercase_ascii kind with
  | "fat32" | "fat" -> (0x0C, Parttab.basic_data)
  | "fat16" -> (0x0E, Parttab.basic_data)
  | "esp" | "efi" -> (0xEF, Parttab.esp)
  | "ext2" | "linux" -> (0x83, Parttab.linux_fs)
  | "data" | "ntfs" | "exfat" -> (0x07, Parttab.basic_data)
  | "swap" -> (0x82, Parttab.linux_swap)
  | k when String.length k > 2 && String.sub k 0 2 = "0x" ->
    (match int_of_string_opt k with
     | Some t when t > 0 && t < 256 -> (t, "")
     | _ -> refuse "%s: an MBR type is 0x01 to 0xFF" kind)
  | k when String.length k = 36 -> (0, (try Parttab.guid_of_text k with _ -> refuse "%s: not a GUID" kind))
  | _ -> refuse "%s: fat32, fat16, ext2, esp, linux, data, swap, ntfs, an MBR type (0x0C) or a GPT type's GUID" kind

let with_types (t : Parttab.t) kind f =
  let m, g = types_of kind in
  match t.scheme with
  | Parttab.Mbr -> if m = 0 then refuse "%s: a GPT's type, and the table is an MBR" kind else f ~mbr_type:m ~type_guid:""
  | Parttab.Gpt -> if g = "" then refuse "%s: an MBR's type, and the table is a GPT" kind else f ~mbr_type:0 ~type_guid:g

type format = { part : int; fs : string; label : string; first : int; total : int; layout : Fatmk.layout }

type plan = {
  drive : string;
  before : Parttab.t option;
  after : Parttab.t option;         (* None: no table written *)
  table_changed : bool;
  formats : format list;
  lines : string list;
}

let bad_table e = match e with
  | Parttab.Bad m -> Refused m
  | e -> e

let plan_of (job : Diskctl.job) =
  let d = connect job.drive in
  let sectors = Block.sectors d in
  let before = try table d with _ -> None in
  let lines = ref [] in
  let say fmt = Printf.ksprintf (fun s -> lines := s :: !lines) fmt in
  say "%s: %s, %s" job.drive (model d job.drive) (size_text sectors);
  (match before with
   | Some t -> List.iter (fun l -> say "  now: %s" l) (Parttab.describe t)
   | None -> say "  now: no partition table");
  let need t = match t with Some t -> t | None -> refuse "%s has no partition table: make one first (new gpt or new mbr)" job.drive in
  let whole = List.exists (function Diskctl.Format (0, _, _) -> true | _ -> false) job.ops in
  let changed = ref false in
  let t = ref before in
  (try
     List.iter (fun op ->
         match op with
         | Diskctl.New s ->
           t := Some (Parttab.empty s ~sectors); changed := true;
           say "a new %s: every partition of the old table gone" (match s with Parttab.Gpt -> "GPT" | Parttab.Mbr -> "MBR")
         | Diskctl.Add (size, at, kind, name) ->
           let tb = need !t in
           let gaps = Parttab.gaps tb in
           let first, last =
             if at > 0 then
               (match List.find_opt (fun (a, b) -> at >= a && at <= b) gaps with
                | Some (_, b) -> (at, if size = 0 then b else at + size - 1)
                | None -> refuse "sector %d is not in free room" at)
             else
               (match List.find_opt (fun (a, b) -> size = 0 || b - a + 1 >= size) gaps with
                | Some (a, b) -> (a, if size = 0 then b else a + size - 1)
                | None -> refuse "no free room of %s on %s" (size_text size) job.drive) in
           let tb, p = with_types tb kind (fun ~mbr_type ~type_guid ->
               Parttab.add tb ~first ~last
                 ?mbr_type:(if mbr_type = 0 then None else Some mbr_type)
                 ?type_guid:(if type_guid = "" then None else Some type_guid)
                 ?name:(if name = "" then None else Some name) ()) in
           t := Some tb; changed := true;
           say "partition %d added: %s, sectors %d to %d (%s)%s" (p.slot + 1) (Parttab.type_name p) first last
             (size_text (last - first + 1)) (if name = "" then "" else Printf.sprintf ", named %S" name)
         | Diskctl.Remove n ->
           let tb = need !t in
           let p = List.find_opt (fun (p : Parttab.part) -> p.slot = n - 1) tb.parts in
           t := Some (Parttab.remove tb (n - 1)); changed := true;
           (match p with
            | Some p -> say "partition %d taken out (%s, %s): what it held, never found again" n
                          (Parttab.type_name p) (size_text (p.last - p.first + 1))
            | None -> ())
         | Diskctl.Resize (n, size) ->
           let tb = need !t in
           let p = match List.find_opt (fun (p : Parttab.part) -> p.slot = n - 1) tb.parts with
             | Some p -> p | None -> refuse "there is no partition %d" n in
           let last = if size > 0 then p.first + size - 1
             else
               let next = List.fold_left (fun m (q : Parttab.part) ->
                   if not q.logical && q.first > p.last then min m (q.first - 1) else m) tb.last_usable tb.parts in
               next in
           t := Some (Parttab.resize tb (n - 1) ~last); changed := true;
           say "partition %d %s to %s (the table only: its volume is not %s)" n
             (if last > p.last then "grown" else "shrunk") (size_text (last - p.first + 1))
             (if last > p.last then "grown with it" else "shrunk: what lay past its new end is lost to it")
         | Diskctl.Active n ->
           t := Some (Parttab.set_active (need !t) (n - 1)); changed := true;
           say "partition %d the active one" n
         | Diskctl.Name (n, name) ->
           t := Some (Parttab.set_name (need !t) (n - 1) name); changed := true;
           say "partition %d named %S" n name
         | Diskctl.Type (n, kind) ->
           let tb = need !t in
           t := Some (with_types tb kind (fun ~mbr_type ~type_guid ->
               Parttab.set_type tb (n - 1) ?mbr_type:(if mbr_type = 0 then None else Some mbr_type)
                 ?type_guid:(if type_guid = "" then None else Some type_guid) ()));
           changed := true;
           say "partition %d's type: %s" n kind
         | Diskctl.Format _ -> ()) job.ops
   with e -> raise (bad_table e));
  if whole && !changed then refuse "a whole drive formatted has no table: not both in one job";
  (* the formats, on the table as it will be *)
  let formats = List.filter_map (function
      | Diskctl.Format (n, fs, label) ->
        let kind = match String.lowercase_ascii fs with
          | "fat" -> None | "fat16" -> Some Fatmk.Fat16 | "fat32" -> Some Fatmk.Fat32
          | "ext2" -> refuse "ext2 is not made by MyNOS yet (mynos-onhm.5)"
          | "exfat" -> refuse "exFAT is not made by MyNOS yet (mynos-onhm.8)"
          | _ -> refuse "%s: fat, fat16 or fat32" fs in
        let first, total =
          if n = 0 then (0, sectors)
          else match !t with
            | None -> refuse "no partition %d: the drive has no table" n
            | Some tb ->
              (match List.find_opt (fun (p : Parttab.part) -> p.slot = n - 1) tb.parts with
               | Some p -> (p.first, p.last - p.first + 1)
               | None -> refuse "there is no partition %d" n) in
        let layout = try Fatmk.plan ?kind ~total ~hidden:first () with Fatmk.Bad m -> refuse "%s" m in
        (try ignore (Fatmk.label_field label) with Fatmk.Bad m -> refuse "%s" m);
        Some { part = n; fs; label; first; total; layout }
      | _ -> None) job.ops in
  List.iter (fun f ->
      say "%s made on %s: %s%s; what it held, never found again"
        (Fatmk.kind_name f.layout.kind)
        (if f.part = 0 then "the whole drive (no table)" else Printf.sprintf "partition %d" f.part)
        (Fatmk.describe f.layout) (if f.label = "" then "" else Printf.sprintf ", labelled %s" (String.uppercase_ascii f.label)))
    formats;
  (match !t with
   | Some tb when !changed ->
     (try ignore (Parttab.image tb) with e -> raise (bad_table e));
     List.iter (fun l -> say "  then: %s" l) (Parttab.describe tb)
   | _ -> ());
  if not !changed && formats = [] then say "nothing to change";
  { drive = job.drive; before; after = (if !changed then !t else None); table_changed = !changed; formats;
    lines = List.rev !lines }

(* {1 Carrying it out} *)

(* the drive's file services gone: let go (Finish, not ejected), or, read
   only, unmounted and ended *)
let let_go ~say name =
  List.iter (fun svc ->
      if registered svc then begin
        let ro = List.exists (fun (e : Mount.entry) -> e.service = svc && e.ro) (mounts ()) in
        (match Fs.call (Fs.connect svc) Fs.Finish with
         | () -> say (Printf.sprintf "%s: %s let it go, all of it written" name svc)
         | exception Ipc.Remote_error (_, m) when String.starts_with ~prefix:"busy" m ->
           refuse "%s: %s" name m
         | exception _ when ro ->
           List.iter (fun (e : Mount.entry) ->
               if e.service = svc then (try Mount.call (Mount.Umount e.path) with _ -> ())) (mounts ());
           (match owner svc with Some pid -> (try Mynos.kill pid with _ -> ()) | None -> ());
           say (Printf.sprintf "%s: %s (read only) unmounted and ended" name svc)
         | exception Ipc.Remote_error (_, m) -> refuse "%s: %s would not let it go: %s" name svc m
         | exception e -> refuse "%s: %s would not let it go: %s" name svc (Printexc.to_string e));
        let rec wait n = if registered svc && n > 0 then (Mynos.sleep 0.2; wait (n - 1)) in
        wait 50;
        if registered svc then refuse "%s: %s did not end" name svc
      end) (services_of name)

let fat_stamp () =
  let t = Unix.localtime (Unix.gettimeofday ()) in
  let date = ((t.Unix.tm_year + 1900 - 1980) lsl 9) lor ((t.tm_mon + 1) lsl 5) lor t.tm_mday in
  let time = (t.tm_hour lsl 11) lor (t.tm_min lsl 5) lor (t.tm_sec / 2) in
  (date land 0xFFFF, time land 0xFFFF)

let carry_out ~say (p : plan) =
  let d = connect p.drive in
  let zeros = String.make (512 * 64) '\000' in
  let write lba data =
    try Block.write d lba data with
    | Failure m | Ipc.Remote_error (_, m) -> refuse "%s: sector %d not written: %s" p.drive lba m in
  let zero lba n ~what =
    let shown = ref 0 in
    let rec go at left =
      if left > 0 then begin
        let k = min left 64 in
        write at (if k = 64 then zeros else String.sub zeros 0 (k * 512));
        let done_ = n - left + k in
        if n > 2048 * 64 && done_ * 10 / n > !shown then begin
          shown := done_ * 10 / n;
          say (Printf.sprintf "%s: %d of %d MB" what (mb done_) (mb n))
        end;
        go (at + k) (left - k)
      end in
    go lba n in
  (* the table *)
  (match p.after with
   | Some tb when p.table_changed ->
     let img = try Parttab.image tb with e -> raise (bad_table e) in
     (* an MBR over a GPT: the GPT's headers cleared, no tool takes it for one *)
     (match p.before, tb.scheme with
      | Some { Parttab.scheme = Parttab.Gpt; _ }, Parttab.Mbr ->
        write 1 (String.make 512 '\000'); write (tb.sectors - 1) (String.make 512 '\000')
      | _ -> ());
     List.iter (fun (lba, data) -> write lba data) (Parttab.to_write img);
     (try Block.flush d with _ -> ());
     let back = List.for_all (fun (lba, data) ->
         try Block.read d lba (String.length data / 512) = data with _ -> false) (Parttab.to_write img) in
     if not back then refuse "%s: its partition table does not read back as written" p.drive;
     say (Printf.sprintf "%s: the partition table written, read back the same" p.drive)
   | _ -> ());
  (* the formats *)
  List.iter (fun f ->
      let where = if f.part = 0 then p.drive else Printf.sprintf "%s partition %d" p.drive f.part in
      let ops = try Fatmk.ops f.layout ~label:f.label ~serial:(Parttab.random_bytes 4) ~stamp:(fat_stamp ()) ()
        with Fatmk.Bad m -> refuse "%s" m in
      List.iter (function
          | Fatmk.Data (at, s) -> write (f.first + at) s
          | Fatmk.Zeros (at, n) -> zero (f.first + at) n ~what:("formatting " ^ where)) ops;
      (try Block.flush d with _ -> ());
      say (Printf.sprintf "%s: %s made" where (Fatmk.describe f.layout))) p.formats

(* {1 The service} *)

type work = { number : int; drive : string; lines : (int, string) Hashtbl.t;
              mutable state : int; mutable result : string }

let () =
  let lock = Mutex.create () in
  let current = ref None and count = ref 0 in
  let admin (c : Ipc.caller) =
    if Ipc.bridged c then failwith "denied: not from another machine";
    if not (Identity.admin (Identity.of_pid c.Ipc.pid)) then failwith "denied: an administrator's" in
  let busy drive = Mutex.protect lock (fun () ->
      match !current with Some w -> w.state = 0 && w.drive = drive | None -> false) in
  let run (job : Diskctl.job) say =
    let p = plan_of job in
    List.iter say p.lines;
    if job.plan_only then
      (if List.mem job.drive (system_drives ()) then say "(MyNOS runs from this drive: it would not be written)";
       (match writable job.drive with Error m -> say ("(" ^ m ^ ")") | Ok () -> ());
       "planned: nothing written")
    else if not p.table_changed && p.formats = [] then "nothing changed"
    else begin
      if List.mem job.drive (system_drives ()) then refuse "%s: MyNOS runs from it: never written" job.drive;
      (match writable job.drive with Error m -> refuse "%s" m | Ok () -> ());
      let_go ~say job.drive;
      carry_out ~say p;
      say (Printf.sprintf "%s: done; its volumes are mounted again in a few seconds" job.drive);
      "done"
    end in
  let handle (type a) (c : Ipc.caller) (r : a Diskctl.Protocol.request) : a =
    match r with
    | Diskctl.Protocol.Busy drive -> busy drive
    | Diskctl.Protocol.Drives -> drives ()
    | Diskctl.Protocol.Start job ->
      if not job.plan_only then admin c;
      if not (is_block job.drive) then failwith ("invalid: " ^ job.drive ^ " is not a drive's name");
      Mutex.protect lock (fun () ->
          (match !current with
           | Some w when w.state = 0 -> failwith ("busy: a job is at work on " ^ w.drive)
           | _ -> ());
          incr count;
          let w = { number = !count; drive = job.drive; lines = Hashtbl.create 32; state = 0; result = "" } in
          current := Some w;
          let say s = Mutex.protect lock (fun () -> Hashtbl.replace w.lines (Hashtbl.length w.lines) s) in
          let finish state result = Mutex.protect lock (fun () -> w.state <- state; w.result <- result) in
          ignore (Domain.spawn (fun () ->
              match run job say with
              | summary -> finish 1 summary;
                if not job.plan_only then say_log "%s: %s" job.drive summary
              | exception (Refused m | Failure m | Sys_error m | Parttab.Bad m | Fatmk.Bad m) ->
                finish 2 m; if not job.plan_only then say_log "%s: not done: %s" job.drive m
              | exception e -> finish 2 (Printexc.to_string e)));
          w.number)
    | Diskctl.Protocol.Follow (n, from) ->
      let look () = Mutex.protect lock (fun () ->
          match !current with
          | Some w when w.number = n ->
            let len = Hashtbl.length w.lines in
            Some ((if from < len then List.init (len - from) (fun i -> Hashtbl.find w.lines (from + i)) else []),
                  w.state, w.result)
          | _ -> None) in
      let rec wait k = match look () with
        | Some ([], 0, _) when k > 0 -> Mynos.sleep 0.1; wait (k - 1)
        | Some r -> r
        | None -> failwith "not_found: no such job" in
      wait 10 in
  Diskctl.I.serve Diskctl.service { Diskctl.I.handle }
