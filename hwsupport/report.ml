(* What this machine has, from what the services publish, each device
   looked up in the table (Table), and whether its driver runs this boot:
   the report the command and the window show (doc/decisions/hwsupport.md).

   - PCI: hwinfo's /tmp/hwinfo/pci.txt, written at every boot (a program
     without the io privilege cannot read the PCI's configuration);
   - USB: usbd's devices (usb/1), each interface's holder;
   - HD Audio codecs: soundd's card (sound/1's card);
   - ACPI's parts: acpid (acpi/1's parts);
   - the display, the network, the disks, the sound: what displayd,
     netd, the block services and soundd say, as lines of their kind;
   - the drivers: init's services (supervisor/1's details), devd's
     rules (/sbin/devices.rc). *)

type item = {
  kind : string;
  place : string;               (* "pci 00:02.0", "usb 1.2", "hda", "acpi" *)
  ids : string;                 (* "1234:1111" *)
  verdict : Table.verdict;
  extra : string;               (* the device's own words: its class, its interfaces *)
  driver : string;              (* its drivers this boot; "" none *)
  running : bool;               (* all of them running (or none named) *)
  by : string list;             (* the services that drive it: the table's, or who holds it *)
  taken : bool;                 (* one of them has it: a USB device's interface held *)
}

type t = {
  items : item list;
  live : (string * string) list;    (* kind, what its service says *)
  notes : string list;              (* what could not be looked at *)
}

let table_file = "/share/hwsupport.txt"
let pci_file = "/tmp/hwinfo/pci.txt"

let try_ f = try Some (f ()) with _ -> None

(* {1 The drivers} *)

type services = { details : Supervisor.detail list; devd : string list }

let devd_drivers () =
  match In_channel.with_open_bin "/sbin/devices.rc" In_channel.input_lines with
  | exception Sys_error _ -> []
  | lines ->
    List.filter_map (fun l ->
        match List.rev (String.split_on_char ' ' (String.trim l) |> List.filter (( <> ) "")) with
        | d :: _ :: _ when String.length l > 4 && String.sub l 0 4 = "usb " -> Some d
        | _ -> None) lines

let services () =
  { details = Option.value ~default:[] (try_ Supervisor.details); devd = devd_drivers () }

let find_service s name =
  List.find_opt (fun (d : Supervisor.detail) -> d.info.name = name) s.details

let by_pid s pid =
  List.find_map (fun (d : Supervisor.detail) -> if d.info.pid = pid then Some d.info.name else None) s.details

(* a driver this boot, in a few words, and whether it runs *)
let driver_state s name =
  match find_service s name with
  | None when s.details = [] -> (name ^ " (init's services not known)", true)
  | None -> (Printf.sprintf "%s: not a service of this system" name, false)
  | Some d when d.info.pid > 0 -> (name ^ " running", true)
  | Some _ when List.mem name s.devd ->
    (Printf.sprintf "%s not running (devd starts it when a device it drives comes)" name, false)
  | Some d when not d.at_boot -> (Printf.sprintf "%s off at boot: service on %s" name name, false)
  | Some d ->
    let why = match d.info.state with
      | "no device" -> "found nothing it drives"
      | "" -> "not running"
      | st -> st in
    (Printf.sprintf "%s %s: see service log %s" name why name, false)

let drivers_state s = function
  | [] -> ("", true)
  | ds ->
    let st = List.map (driver_state s) ds in
    (String.concat "; " (List.map fst st), List.for_all snd st)

let item s ~kind ~place ~ids ?(extra = "") (v : Table.verdict) =
  let driver, running =
    match v.status with
    | Table.Supported | Table.Partial -> drivers_state s v.drivers
    | _ -> ("", true) in
  let by = match v.status with Table.Supported | Table.Partial -> v.drivers | _ -> [] in
  { kind = (if v.kind = "" then kind else v.kind); place; ids; verdict = v; extra; driver; running; by; taken = by <> [] && running }

(* {1 PCI} *)

let pci table s notes =
  match In_channel.with_open_bin pci_file In_channel.input_all with
  | exception Sys_error _ ->
    (match Machine.name () with
     | "aarch64" -> notes := "no PCI functions listed: a Raspberry Pi's devices are its board's, \
                              not matched yet (mynos-akwd)" :: !notes
     | _ ->
       let st = fst (driver_state s "hwinfo") in
       notes := Printf.sprintf "no PCI list: hwinfo writes %s at boot (%s)" pci_file st :: !notes);
    []
  | text ->
    List.map (fun (p : Table.pci) ->
        let v = Table.pci table p in
        let cls = Table.class_hex p.cls in
        item s ~kind:"other" ~place:("pci " ^ p.place) ~ids:(Printf.sprintf "%04x:%04x" p.vendor p.device)
          ~extra:(Printf.sprintf "class %s%s" cls
                    (if p.subsystem = "" || p.subsystem = "0000:0000" then ""
                     else ", subsystem " ^ p.subsystem)) v)
      (Table.parse_pci text)

(* {1 USB} *)

let holder s = function
  | -1 -> "usbd"
  | 0 -> ""
  | p -> (match by_pid s p with Some n -> n | None -> Printf.sprintf "process %d" p)

let usb table s notes =
  match Usb.connect () with
  | exception _ -> notes := "no USB devices listed: usbd is not running (no USB controller)" :: !notes; []
  | t ->
    match Usb.call t Usb.Devices with
    | exception e -> notes := ("usbd: " ^ Printexc.to_string e) :: !notes; []
    | _, devices ->
      List.map (fun (d : Usb.device) ->
          let ifs = List.map (fun (i : Usb.interface) -> (i.cls, i.subclass, i.protocol)) d.interfaces in
          let v = Table.usb table ~vendor:d.vendor ~product:d.product ~dclass:d.dclass ~interfaces:ifs in
          let v = if d.name = "" then v else { v with name = d.name ^ " (" ^ v.name ^ ")" } in
          let parts = List.map (fun (i : Usb.interface) ->
              let iv = Table.usb_interface table (i.cls, i.subclass, i.protocol) in
              let who = match holder s i.holder, iv.drivers with
                | "", [] -> "no driver"
                | "", ds -> fst (drivers_state s ds)
                | h, _ -> h ^ " drives it" in
              Printf.sprintf "%d: %s (%s), %s" i.number iv.name
                (Table.class_hex [ i.cls; i.subclass; i.protocol ]) who) d.interfaces in
          let it = item s ~kind:"usb" ~place:("usb " ^ d.place) ~ids:(Printf.sprintf "%04x:%04x" d.vendor d.product)
              ~extra:(String.concat "; " parts) v in
          (* who holds it, not what the table names: usbd's own, or the
             driver devd started *)
          let held = List.filter_map (fun (i : Usb.interface) ->
              match holder s i.holder with "" -> None | h -> Some h) d.interfaces in
          if held <> [] then { it with driver = ""; running = true; by = List.sort_uniq compare held;
                          taken = true }
          else { it with taken = false }) devices

(* {1 HD Audio, ACPI} *)

let sound table s notes live =
  match Sound.card () with
  | exception Mynos.Error _ -> notes := "no sound service (soundd: no sound card)" :: !notes; []
  | exception Ipc.Remote_error (_, m) ->
    notes := ("soundd does not say its codecs: " ^ m) :: !notes; []
  | exception e -> notes := ("soundd: " ^ Printexc.to_string e) :: !notes; []
  | name, what, codecs ->
    if what <> "" then live := ("sound", "soundd: " ^ what) :: !live
    else if name <> "" then live := ("sound", "soundd: " ^ name) :: !live;
    (match try_ (fun () -> Sound.devices ()) with
     | Some (devs, _, _) ->
       List.iter (fun (n, does) -> if n <> name then
                     live := ("sound", Printf.sprintf "%s: %s" n
                                (String.concat " and " ((if does land 1 <> 0 then [ "plays" ] else [])
                                                        @ (if does land 2 <> 0 then [ "records" ] else []))))
                       :: !live) devs
     | None -> ());
    List.map (fun (vendor, device, driven) ->
        let v = Table.hda table ~vendor ~device in
        let it = item s ~kind:"sound" ~place:"hda codec" ~ids:(Printf.sprintf "%04x:%04x" vendor device) v in
        if driven then { it with driver = "soundd drives it"; running = true; by = [ "soundd" ]; taken = true }
        else if v.status = Table.Supported || v.status = Table.Partial then
          { it with driver = "soundd: not the codec it drives"; running = false }
        else it) codecs

let acpi table s notes =
  match Acpi.parts () with
  | exception Mynos.Error _ ->
    if Machine.name () = "x86_64" then
      notes := Printf.sprintf "no ACPI parts listed (%s)" (fst (driver_state s "acpid")) :: !notes;
    []
  | exception e -> notes := ("acpid: " ^ Printexc.to_string e) :: !notes; []
  | parts ->
    List.map (fun (p : Acpi.part) ->
        let v = Table.acpi table p.hid in
        item s ~kind:"power" ~place:"acpi" ~ids:p.hid
          ~extra:(String.concat ", " (List.filter (( <> ) "") [ p.path; p.state ])) v) parts

(* {1 What the services say} *)

let display live =
  match Display.backend () with
  | exception _ -> ()
  | name, can, _ ->
    live := ("display", "displayd: " ^ name ^ (if can = [] then "" else "; in hardware: " ^ String.concat ", " can)) :: !live;
    match Display.output () with
    | exception _ -> ()
    | o ->
      let size (w, h) = Printf.sprintf "%dx%d" w h in
      (match o.driven with
       | Some d -> live := ("display", "the screen: " ^ size d
                                       ^ (match o.own with Some w when w <> d -> ", its own mode " ^ size w | _ -> "")) :: !live
       | None -> ())

let network live =
  (match try_ (fun () -> Net.call (Net.connect ()) Net.Interfaces) with
   | Some ifs ->
     List.iter (fun (i : Net.iface) ->
         if i.name <> "lo" then
           (* (netd's eth0 on the Wi-Fi card goes with the Wi-Fi: under
              the Ethernet it said "the card wifi" by a card MyNOS
              does not drive, the TravelMate's round, 12-30) *)
           live := ((if i.card = "wifi" then "wifi" else "network"),
                   Printf.sprintf "%s: the card %s, %s" i.name i.card (if i.up then "up" else "down")) :: !live) ifs
   | None -> ());
  match try_ (fun () -> Wifi.call (Wifi.connect ()) Wifi.Status) with
  | Some (connected, _) -> live := ("wifi", if connected then "Wi-Fi: connected" else "Wi-Fi: not connected") :: !live
  | None -> ()

let block_prefixes = [ "usb"; "ata"; "ahci"; "vblk"; "sd"; "nvme"; "mmc" ]
let is_block name =
  List.exists (fun p ->
      let n = String.length p in
      String.starts_with ~prefix:p name && String.length name > n
      && String.for_all (fun c -> c >= '0' && c <= '9') (String.sub name n (String.length name - n)))
    block_prefixes

let storage s live =
  List.iter (fun (n, _, pid) ->
      if is_block n then begin
        let size = match try_ (fun () -> Block.sectors (Block.connect ~service:n ())) with
          | Some k -> Printf.sprintf ", %d MB" (k / 2048)
          | None -> "" in
        let model = match try_ (fun () -> Block.call (Block.connect ~service:n ()) Block.Model) with
          | Some m when m <> "" -> " " ^ m
          | _ -> "" in
        let who = match by_pid s pid with Some d -> " (" ^ d ^ ")" | None -> "" in
        live := ("storage", Printf.sprintf "%s%s%s%s" n who model size) :: !live
      end) (Option.value ~default:[] (try_ Mynos.registered))

(* {1 All} *)

(* [early]: given the devices as soon as they are known, before what the
   services say is asked (a drive just taken out holds its driver's
   answers up to 15 s: umsd waits for it to come back) *)
let collect ?(table = table_file) ?pci_text ?(early = ignore) () =
  let entries, errors = Table.load table in
  let notes = ref (List.map (fun e -> Printf.sprintf "%s: %s" table e) errors) in
  let live = ref [] in
  let s = services () in
  let pci_items = match pci_text with
    | None -> pci entries s notes
    | Some text ->
      List.map (fun (p : Table.pci) ->
          item s ~kind:"other" ~place:("pci " ^ p.place) ~ids:(Printf.sprintf "%04x:%04x" p.vendor p.device)
            ~extra:("class " ^ Table.class_hex p.cls) (Table.pci entries p)) (Table.parse_pci text) in
  if pci_text <> None then { items = pci_items; live = []; notes = List.rev !notes }
  else begin
    let items = pci_items @ usb entries s notes @ sound entries s notes live @ acpi entries s notes in
    early { items; live = List.rev !live; notes = List.rev !notes };
    display live; network live; storage s live;
    { items; live = List.rev !live; notes = List.rev !notes }
  end

(* the counts: supported, partial, unsupported (of which not in the
   table), internal *)
let counts r =
  let n st = List.length (List.filter (fun i -> i.verdict.Table.status = st) r.items) in
  (n Table.Supported, n Table.Partial, n Table.Unsupported + n Table.Unknown, n Table.Unknown, n Table.Internal)

let status_words (i : item) =
  match i.verdict.status with
  | Table.Unknown -> "unsupported (not in the table)"
  | st -> Table.status_name st

(* for the eyes: the PCI functions alike (a chipset's eight I2C
   controllers, its four UHCIs) on one line, "pci 00:16.0 and 7 more",
   their ids together; the counts stay the functions' *)
let grouped items =
  let key (i : item) =
    (i.kind, i.verdict.Table.name, i.verdict.status, i.verdict.note, i.driver, i.extra,
     String.starts_with ~prefix:"pci " i.place) in
  let rec go acc = function
    | [] -> List.rev acc
    | (i : item) :: rest when String.starts_with ~prefix:"pci " i.place ->
      let same, others = List.partition (fun j -> key j = key i) rest in
      let ids = List.sort_uniq compare (i.ids :: List.map (fun (j : item) -> j.ids) same) in
      let i = if same = [] then i
        else { i with place = Printf.sprintf "%s and %d more" i.place (List.length same);
                      ids = String.concat "," ids } in
      go (i :: acc) others
    | i :: rest -> go (i :: acc) rest in
  go [] items
