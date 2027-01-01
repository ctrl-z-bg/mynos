(* imager: the MyNOS Imager inside MyNOS (mynos-36y6.2), the PC's
   tools/mynos-imager.sh's profiles and engine: a card or a stick of MyNOS,
   ready, written from this MyNOS.

     imager devices
         the block devices: their size, their model, the one MyNOS started
         from, those mounted
     imager [-n] [--yes] PROFILE DEVICE [--from self | --from release TAG | --from FILE.img]
         the device (a service: usb1) written whole from this MyNOS's own
         disk (self, the default: its partitions, the boot loader before
         them; then everything of this machine's own taken off it), a
         release's image (TAG, or latest: downloaded, its SHA-256 checked,
         decompressed) or an image file; read back and compared; then the
         profile's settings, secrets and packages put on it, as the PC's
         imager does (doc/guides/imager.md). The device MyNOS started from
         is never written. -n: the checks and the plan only; without
         --yes, its name is typed to write it.
     imager install
         the installer's window (wizard.ml): MyNOS put on this computer's
         own disk from the stick it runs from, its questions answered
         first (the keyboard, the name, the network, the user, packages,
         the disk)
     imager serve
         the service (init's, "imager": the system's rights, which a
         disk's sectors want), started when an administrator's imager asks

   The command reads the profile and its files (with the rights of who runs
   it) and sends them to the service, which does the rest and says what it
   does; the command shows it. MYNOS_IMAGER_RELEASES: another place that
   answers as GitHub's API (the tests'). *)

let say_err fmt = Printf.ksprintf (fun s -> prerr_endline ("imager: " ^ s)) fmt
let die fmt = Printf.ksprintf (fun s -> prerr_endline ("imager: " ^ s); exit 1) fmt

open Proto


(* {1 The service} *)

type work = { number : int; lines : (int, string) Hashtbl.t; mutable state : int; mutable result : string }

let serve () =
  let lock = Mutex.create () in
  let current = ref None and count = ref 0 in
  let allowed (c : Ipc.caller) =
    if Ipc.bridged c then failwith "denied: not from another machine";
    if not (Identity.admin (Identity.of_pid c.Ipc.pid)) then failwith "denied: an administrator's" in
  let handle (type a) (c : Ipc.caller) (r : a P.request) : a =
    allowed c;
    match r with
    | P.Devices ->
      let devs, warn = Disks.list () in
      (List.map (fun (d : Disks.dev) ->
           ((d.name, d.sectors, d.model),
            (Option.value d.boot ~default:"", String.concat ", " (List.map fst d.mounted)))) devs,
       Option.value warn ~default:"")
    | P.Start job ->
      Mutex.protect lock (fun () ->
          (match !current with
           | Some w when w.state = 0 -> failwith "busy: a device is being written (imager's other job)"
           | _ -> ());
          incr count;
          let w = { number = !count; lines = Hashtbl.create 64; state = 0; result = "" } in
          current := Some w;
          let say s = Mutex.protect lock (fun () -> Hashtbl.replace w.lines (Hashtbl.length w.lines) s) in
          let finish state result = Mutex.protect lock (fun () -> w.state <- state; w.result <- result) in
          ignore (Domain.spawn (fun () ->
              match Engine.run ~say job with
              | summary -> finish 1 summary
              | exception (Engine.Bad m | Profile.Bad m | Disks.Bad m | Repo.Bad m | Xz.Bad m | Install.Bad m | Failure m | Sys_error m) ->
                finish 2 m
              | exception e -> finish 2 (Printexc.to_string e)));
          w.number)
    | P.Follow (n, from) ->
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
  I.serve service { I.handle }

(* {1 The command} *)

let client () =
  (match Mynos.lookup service with
   | _ -> ()
   | exception Mynos.Error _ ->
     (match Supervisor.start service with
      | _ -> ()
      | exception Ipc.Remote_error (_, m) -> die "its service does not start: %s (service start imager)" m);
     let rec wait n =
       match Mynos.lookup service with
       | _ -> ()
       | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.2; wait (n - 1)
       | exception Mynos.Error _ -> die "its service did not register (log | grep imager)" in
     wait 50);
  I.connect service

let call c r = try I.call c r with
  | Ipc.Remote_error (_, m) -> die "%s" m
  | Ipc.Protocol_error m -> die "the service: %s" m

let devices () =
  let c = client () in
  let devs, warn = call c P.Devices in
  if devs = [] then print_endline "imager: no block device";
  List.iter (fun ((name, sectors, model), (boot, mounted)) ->
      print_endline (Disks.describe { Disks.name; sectors; model; boot = (if boot = "" then None else Some boot);
                                      mounted = (if mounted = "" then [] else [ (mounted, "") ]) }))
    devs;
  if warn <> "" then print_endline ("imager: note: " ^ warn)

(* the profile, read here: its text, the paths of the files it names and
   their bytes *)
let read_profile path =
  let text = try In_channel.with_open_bin path In_channel.input_all with Sys_error m -> die "%s" m in
  let dir = Filename.dirname (if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path) in
  let names = ref [] and contents = ref [] in
  let expand name =
    if name = "~" || String.starts_with ~prefix:"~/" name then
      Filename.concat (Users.home ()) (String.sub name (min 2 (String.length name)) (max 0 (String.length name - 2)))
    else if Filename.is_relative name then Filename.concat dir name else name in
  let resolve name ~folder =
    let f = expand name in
    let there = Sys.file_exists f && Sys.is_directory f = folder in
    if there then (if not (List.mem_assoc name !names) then names := (name, f) :: !names; Some f) else None in
  let load f =
    let t = In_channel.with_open_bin f In_channel.input_all in
    if not (List.mem_assoc f !contents) then contents := (f, t) :: !contents;
    t in
  let p = try Profile.parse ~path ~text ~resolve ~load with Profile.Bad m -> die "%s" m in
  (p, text, List.rev !names, List.rev !contents)

let follow c n =
  let rec go from =
    let lines, state, result = call c (P.Follow (n, from)) in
    List.iter (fun l -> print_endline ("imager: " ^ l)) lines;
    let from = from + List.length lines in
    match state with
    | 0 -> go from
    | 1 -> result
    | _ -> die "%s" result in
  go 0

let usage () =
  prerr_endline "usage: imager devices\n       imager install\n       imager [-n] [--yes] PROFILE DEVICE [--from self | --from release TAG | --from FILE.img]";
  exit 2

let write args =
  let plan_only = ref false and yes = ref false and source = ref Engine.Self and rest = ref [] in
  let rec go = function
    | "-n" :: l -> plan_only := true; go l
    | "--yes" :: l -> yes := true; go l
    | "--from" :: "self" :: l -> source := Engine.Self; go l
    | "--from" :: "release" :: tag :: l -> source := Engine.Release tag; go l
    | "--from" :: "release" :: [] -> die "--from release: which? (a tag, or latest)"
    | "--from" :: f :: l ->
      let f = if Filename.is_relative f then Filename.concat (Sys.getcwd ()) f else f in
      source := Engine.Image f; go l
    | a :: _ when String.length a > 1 && a.[0] = '-' -> die "%s: not an option (-n, --yes, --from)" a
    | a :: l -> rest := !rest @ [ a ]; go l
    | [] -> () in
  go args;
  let path, target = match !rest with [ p; t ] -> (p, t) | _ -> usage () in
  let p, text, names, contents = read_profile path in
  let releases = match Sys.getenv_opt "MYNOS_IMAGER_RELEASES" with
    | Some r when r <> "" -> r | _ -> Engine.releases_default in
  let job = { Engine.path; text; names; contents; wifi_pass = None; target; source = !source;
              plan_only = true; show_plan = true; releases } in
  let c = client () in
  let summary = follow c (call c (P.Start job)) in
  if not !plan_only then begin
    let wifi_pass =
      if p.Profile.wifi_ssid <> None && p.wifi_pass = None && not !yes then begin
        print_string "imager: the Wi-Fi's passphrase (shown as typed; empty: an open network): ";
        flush stdout;
        Some (try input_line stdin with End_of_file -> "")
      end else None in
    print_endline ("imager: " ^ summary ^ ": written whole, all it holds lost");
    if not !yes then begin
      Printf.printf "imager: type its name (%s) to write it: %!" target;
      let a = try String.trim (input_line stdin) with End_of_file -> "" in
      if a <> target then die "not written"
    end;
    let t0 = Mynos.uptime () in
    ignore (follow c (call c (P.Start { job with plan_only = false; show_plan = false; wifi_pass })));
    Printf.printf "imager: %s: ready (in %.0f s); it can be taken out\n" target (Mynos.uptime () -. t0)
  end

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "serve" ] -> serve ()
  | [ "devices" ] -> devices ()
  | [ "install" ] -> Wizard.main ()
  | [] | [ ("-h" | "--help" | "help") ] -> usage ()
  | args -> write args
