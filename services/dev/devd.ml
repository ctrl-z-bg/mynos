(* devd: a driver started when a device it drives is plugged in, stopped
   when none has been there for 30 s (doc/decisions/usb.md, choice 9), not
   a process waiting all the time for each kind of device there may never
   be. Its rules, /sbin/devices.rc, a line each:

     usb CLASS[/SUBCLASS[/PROTOCOL]]... DRIVER

   a USB interface of one of those classes (numbers decimal, or 0x
   hexadecimal), free (nobody holds it) in the device's configuration, or
   in another it may be set to (an Ethernet adapter's ECM is often in its
   second). DRIVER is a service of init.rc's, declared manual (not started
   at boot): devd asks init for it (supervisor/1), as service start does.

   - A driver that finds nothing it can drive may end (exit 0): devd does
     not start it again for that device, only for another (a device
     plugged in again has another number).
   - Stopped are only the drivers devd started (one turned on at boot in
     /etc/services stays), 30 s after their last device went: a drive that
     resets comes back within 15 s (umsd, mynos-e35k.15).
   - No USB (no usbd within 10 s): devd ends, its work none. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("devd: " ^ s)) fmt

let rules_file = "/sbin/devices.rc"
let grace = 30.

(* {1 The rules} *)

type pattern = { cls : int; sub : int; proto : int }        (* -1: any *)
type rule = { patterns : pattern list; driver : string }

let pattern w =
  match List.map int_of_string (String.split_on_char '/' w) with
  | [ c ] -> { cls = c; sub = -1; proto = -1 }
  | [ c; s ] -> { cls = c; sub = s; proto = -1 }
  | [ c; s; p ] -> { cls = c; sub = s; proto = p }
  | _ -> failwith w

let read_rules file =
  match In_channel.with_open_text file In_channel.input_lines with
  | exception Sys_error e -> log "%s" e; []
  | lines ->
    List.filter_map (fun l ->
        match String.split_on_char ' ' (String.trim l) |> List.filter (( <> ) "") with
        | [] -> None
        | w :: _ when w.[0] = '#' -> None
        | "usb" :: (_ :: _ :: _ as rest) ->
          let driver = List.nth rest (List.length rest - 1) in
          (match List.map pattern (List.filteri (fun i _ -> i < List.length rest - 1) rest) with
           | patterns -> Some { patterns; driver }
           | exception _ -> log "%s: cannot read %S" file l; None)
        | _ -> log "%s: cannot read %S" file l; None) lines

let fits rule (c, s, p) =
  List.exists (fun q -> q.cls = c && (q.sub < 0 || q.sub = s) && (q.proto < 0 || q.proto = p))
    rule.patterns

(* {1 The devices} *)

(* a configuration's interfaces (class, subclass, protocol), from its
   descriptors: each interface descriptor (type 4) *)
let interfaces_of d =
  let n = String.length d in
  let rec go i acc =
    if i + 2 > n then acc
    else
      let len = Char.code d.[i] in
      if len < 2 then acc
      else
        go (i + len)
          (if Char.code d.[i + 1] = 4 && i + 8 <= n then
             (Char.code d.[i + 5], Char.code d.[i + 6], Char.code d.[i + 7]) :: acc
           else acc) in
  go 0 []

(* the interfaces of a device's other configurations, read once (control
   transfers to the device), when a rule needs them *)
let others : (int, (int * int * int) list) Hashtbl.t = Hashtbl.create 16

let other_interfaces usb (d : Usb.device) =
  match Hashtbl.find_opt others d.Usb.id with
  | Some l -> l
  | None ->
    let now = try Usb.call usb (Usb.Configuration d.Usb.id) with _ -> "" in
    let rec go i acc =
      if i >= 8 then acc
      else match Usb.call usb (Usb.Configuration_at (d.Usb.id, i)) with
        | c when c = now -> go (i + 1) acc
        | c -> go (i + 1) (interfaces_of c @ acc)
        | exception _ -> acc in
    let l = go 0 [] in
    Hashtbl.replace others d.Usb.id l;
    l

(* {1 Who runs} *)

let lock = Mutex.create ()
let tried : (int * string, unit) Hashtbl.t = Hashtbl.create 16  (* (device, driver) *)
let mine : (string, float) Hashtbl.t = Hashtbl.create 8
(* the drivers devd started: since when none of their devices is there
   (infinity: one is) *)

let running name =
  match List.find_opt (fun (i : Supervisor.info) -> i.Supervisor.name = name) (Supervisor.list ()) with
  | Some i -> i.Supervisor.pid <> 0
  | None -> false
  | exception _ -> false

let start rule (d : Usb.device) =
  if not (running rule.driver) then
    match Supervisor.start rule.driver with
    | _ ->
      log "%s started for %04x:%04x at %s%s" rule.driver d.Usb.vendor d.Usb.product d.Usb.place
        (if d.Usb.name = "" then "" else " (" ^ d.Usb.name ^ ")");
      Mutex.protect lock (fun () -> Hashtbl.replace mine rule.driver infinity)
    | exception Ipc.Remote_error (_, m) -> log "%s: not started: %s" rule.driver m
    | exception e -> log "%s: not started: %s" rule.driver (Printexc.to_string e)

(* the devices now: the drivers they want started, and which of devd's
   still have one *)
let scan usb rules (devices : Usb.device list) =
  let wanted = Hashtbl.create 8 in
  List.iter (fun (d : Usb.device) ->
      if d.Usb.dclass <> 9 then begin                   (* (hubs: usbd's) *)
        let triple (i : Usb.interface) = (i.Usb.cls, i.Usb.subclass, i.Usb.protocol) in
        let free = List.filter_map (fun (i : Usb.interface) ->
            if i.Usb.holder = 0 then Some (triple i) else None) d.Usb.interfaces in
        let held = List.filter_map (fun (i : Usb.interface) ->
            if i.Usb.holder > 0 then Some (triple i) else None) d.Usb.interfaces in
        List.iter (fun rule ->
            let starts = List.exists (fits rule) free in
            let starts = starts || (held = [] && List.exists (fits rule) (other_interfaces usb d)) in
            if starts || List.exists (fits rule) held then Hashtbl.replace wanted rule.driver ();
            if starts && not (Mutex.protect lock (fun () -> Hashtbl.mem tried (d.Usb.id, rule.driver)))
            then begin
              Mutex.protect lock (fun () -> Hashtbl.replace tried (d.Usb.id, rule.driver) ());
              start rule d
            end) rules
      end) devices;
  let now = Mynos.uptime () in
  Mutex.protect lock (fun () ->
      Hashtbl.filter_map_inplace (fun name since ->
          if Hashtbl.mem wanted name then Some infinity
          else Some (if since = infinity then now else since)) mine)

(* each 5 s: devd's drivers without a device for [grace] stopped *)
let reaper () =
  while true do
    Mynos.sleep 5.;
    let now = Mynos.uptime () in
    let gone = Mutex.protect lock (fun () ->
        let l = Hashtbl.fold (fun name since acc ->
            if now -. since >= grace then name :: acc else acc) mine [] in
        List.iter (Hashtbl.remove mine) l;
        l) in
    List.iter (fun name ->
        match Supervisor.stop name with
        | _ -> log "%s stopped: its devices are gone" name
        | exception e -> log "%s: not stopped: %s" name (Printexc.to_string e)) gone
  done

let rec connect n =
  match Usb.connect () with
  | usb -> Some usb
  | exception _ -> if n = 0 then None else (Mynos.sleep 0.5; connect (n - 1))

let () =
  match read_rules rules_file with
  | [] -> log "no rules (%s)" rules_file
  | rules ->
    match connect 20 with
    | None -> ()                                        (* no USB here: by choice *)
    | Some usb ->
      ignore (Thread.create reaper ());
      let rec watch usb =
        match Usb.call usb Usb.Devices with
        | exception e ->
          (* usbd started again: the same devices have new numbers *)
          log "usbd: %s" (Printexc.to_string e);
          (match connect 60 with Some usb -> watch usb | None -> log "no usbd: ending")
        | changes, devices ->
          scan usb rules devices;
          (try ignore (Usb.call usb (Usb.Changed changes)) with _ -> ());
          watch usb in
      watch usb
