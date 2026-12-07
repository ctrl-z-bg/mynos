(* init: the first program of MyNOS, started by ocamlrun from the RAM disk
   (init.byte). It reads init.rc and starts what it lists:

     start PROGRAM ARGS...     start it and leave it running (services):
                               restarted if it crashes or is killed
     driver PROGRAM ARGS...    the same, with the io privilege (port I/O,
                               IRQs: doc/decisions/identity-and-permissions.md)
     respawn PROGRAM ARGS...   start it, and again whenever it ends (the
                               shell)

   A bytecode program (.byte) runs on ocamlrun. Then init waits for its
   children: it restarts the ones marked respawn whenever they end, and
   services that crash or are killed (not more than 5 times a minute).
   The services of the packages installed on /disk (pkg's
   /disk/pkg/services/NAME.rc: start lines only, programs of /disk/pkg;
   doc/decisions/binary-packages.md) are started too, once /disk is
   there. It serves supervisor/1 (Supervisor): the services listed,
   started, stopped and restarted at a request, pkg's and sh's
   (doc/decisions/package-services.md). Its messages go to the kernel log
   (Mynos.log). *)

type entry = { respawn : bool; io : bool; argv : string list }

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("init: " ^ s)) fmt

let parse_line line =
  let words =
    String.split_on_char ' ' (String.trim line)
    |> List.filter (fun w -> w <> "") in
  match words with
  | [] -> None
  | w :: _ when w.[0] = '#' -> None
  | "start" :: (_ :: _ as argv) -> Some { respawn = false; io = false; argv }
  | "driver" :: (_ :: _ as argv) -> Some { respawn = false; io = true; argv }
  | "respawn" :: (_ :: _ as argv) -> Some { respawn = true; io = false; argv }
  | _ -> log "init.rc: cannot read %S" line; None

let read_config file =
  match In_channel.with_open_text file In_channel.input_lines with
  | lines -> List.filter_map parse_line lines
  | exception Sys_error e -> log "%s" e; []

let describe e = String.concat " " e.argv

(* start an entry: its pid, or None *)
let start e =
  let argv =
    match e.argv with
    | prog :: _ when Filename.check_suffix prog ".byte" -> "ocamlrun" :: e.argv
    | argv -> argv in
  match Mynos.spawn ~io:e.io (List.hd argv) (Array.of_list argv) with
  | pid -> log "started %s (pid %d)" (describe e) pid; Some pid
  | exception Mynos.Error (_, code) ->
    log "cannot start %s: %s" (describe e) (Mynos.error_name code); None

let status_text = function
  | Mynos.Exited n -> Printf.sprintf "exit code %d" n
  | Mynos.Signaled s -> Printf.sprintf "signal %d" s

(* ---- the power (Power, "power/1"): any process may ask ---- *)

let power_off () =
  (* the graphical session first: the text console is back *)
  (match Mynos.lookup "display" with
   | _ -> (try Display.call (Display.connect ()) Display.Stop with _ -> ())
   | exception Mynos.Error _ -> ());
  Mynos.sleep 0.3

let shutdown () =
  log "shutting down";
  power_off ();
  print_endline "\nMyNOS: turning the machine off.";
  (* ACPI's PM1a control, sleep state 5: QEMU's PIIX4 (0x604), older QEMU
     and Bochs (0xB004), VirtualBox (0x4004) *)
  Mynos.outw 0x604 0x2000;
  Mynos.outw 0xB004 0x2000;
  Mynos.outw 0x4004 0x3400;
  Mynos.sleep 1.0;
  print_endline "MyNOS: the machine did not turn itself off; it can be turned off now.";
  while true do Mynos.sleep 3600. done

let reboot () =
  log "restarting";
  power_off ();
  print_endline "\nMyNOS: restarting.";
  (* the keyboard controller's reset line; else the reset control
     register (PCI's 0xCF9: a hard reset), which AArch64's kernel answers
     with PSCI's SYSTEM_RESET *)
  for _ = 1 to 100 do
    if Mynos.inb 0x64 land 2 = 0 then Mynos.outb 0x64 0xFE
  done;
  Mynos.outb 0xCF9 0x06;
  Mynos.sleep 1.0;
  log "the machine did not restart"

let power_service () =
  Power.serve { Power.handle = fun (type a) caller (r : a Power.request) : a ->
      (* the reply first: then act, from another domain *)
      let act = match r with Power.Shutdown -> shutdown | Power.Reboot -> reboot in
      log "%s asked by pid %d" (match r with Power.Shutdown -> "shutdown" | Power.Reboot -> "reboot")
        caller.Ipc.pid;
      ignore (Domain.spawn (fun () ->
          Mynos.sleep 0.2;
          (* the disk's cache, written before the power goes *)
          List.iter (fun service ->
              try Block.flush (Block.connect ~service ()) with _ -> ())
            [ "ata0"; "vblk0" ];
          act ()));
      match r with Power.Shutdown -> () | Power.Reboot -> () }

(* ---- the services, and who supervises them: this table ---- *)

type service = {
  name : string;                  (* its program's file, without .byte *)
  entry : entry;
  package : string;               (* "": init.rc's *)
  mutable pid : int;              (* 0: not running *)
  mutable wanted : bool;          (* false: not to be started again by itself *)
  mutable stopped : bool;         (* at a request *)
  mutable starting : bool;        (* at a request, not ready yet: a failure is
                                     the request's answer, not tried again *)
  mutable since : float;
  mutable last : Mynos.status option;    (* how it ended last *)
  mutable restarts : float list;         (* when it was restarted *)
}

let services : service list ref = ref []
(* the table's: main (the ends), the packages' launcher at boot and the
   supervisor are three domains *)
let lock = Mutex.create ()
let locked f = Mutex.protect lock f

let service package entry =
  let file = Filename.basename (List.hd entry.argv) in
  let name = Option.value (Filename.chop_suffix_opt ~suffix:".byte" file) ~default:file in
  { name; entry; package; pid = 0; wanted = true; stopped = false; starting = false; since = 0.;
    last = None; restarts = [] }

let launch s =
  locked (fun () ->
      if s.wanted && s.pid = 0 then
        match start s.entry with
        | Some pid -> s.pid <- pid; s.since <- Mynos.uptime ()
        | None -> ())

(* ---- the packages' services ---- *)

let services_dir = "/disk/pkg/services"

(* /disk/pkg/services/*.rc: each package's services, as start lines of
   programs in /disk/pkg; anything else (a driver: the io privilege) is
   refused *)
let read_packages () =
  match Sys.readdir services_dir with
  | exception Sys_error _ -> []
  | files ->
    Array.sort compare files;
    Array.to_list files
    |> List.filter_map (fun f ->
        Option.map (fun p -> (p, f)) (Filename.chop_suffix_opt ~suffix:".rc" f))
    |> List.concat_map (fun (package, f) ->
        List.map (service package) (read_config (Filename.concat services_dir f)))
    |> List.filter (fun { entry = e; _ } ->
        let ok = not e.io && not e.respawn
                 && String.starts_with ~prefix:"/disk/pkg/" (List.hd e.argv)
                 && not (List.mem ".." (String.split_on_char '/' (List.hd e.argv))) in
        if not ok then log "%s: refused (start PROGRAM, in /disk/pkg, only)" (describe e);
        ok)

(* whose the name is already: the system's, or another package's *)
let taken s =
  List.find_opt (fun o -> o.name = s.name && o.package <> s.package) !services
  |> Option.map (fun o ->
      if o.package = "" then "the system has its own, which stays"
      else Printf.sprintf "package %s has one of that name, which stays" o.package)

(* the table brought up to the packages' files as they are now: the new
   services (not started), those gone and not running dropped; and those
   whose name is another's, with the reason: never in the table *)
let refresh () =
  let found = read_packages () in
  locked (fun () ->
      let same a b = a.package = b.package && a.entry = b.entry in
      services := List.filter (fun s ->
          s.package = "" || s.pid <> 0 || List.exists (same s) found) !services;
      List.filter_map (fun s ->
          if List.exists (same s) !services then None
          else match taken s with
            | Some why -> Some (s, why)
            | None -> services := !services @ [ s ]; None) found)

(* at boot, once /disk is there (fatfs, which init.rc starts, takes a
   moment to come; without a disk, 15 s and no more) *)
let boot_packages () =
  let rec disk n =
    Sys.file_exists "/disk" || (n > 0 && (Mynos.sleep 0.5; disk (n - 1))) in
  if disk 30 then begin
    List.iter (fun (s, why) -> log "%s: not started: %s" (describe s.entry) why) (refresh ());
    List.iter launch (locked (fun () -> List.filter (fun s -> s.package <> "") !services))
  end

(* ---- supervisor/1 (Supervisor): any process may ask, as for kill ---- *)

let info s = {
  Supervisor.name = s.name; command = describe s.entry; package = s.package; pid = s.pid;
  state = (if s.pid <> 0 then "running"
           else if s.stopped then "stopped"
           else match s.last with
             | Some (Mynos.Exited 0) -> "ended"
             | None -> "stopped"                      (* never started *)
             | Some _ -> "failed") }

let failf fmt = Printf.ksprintf failwith fmt

(* [ok ()] within [seconds], looked at every 20 ms *)
let rec wait_for seconds ok =
  ok () || (seconds > 0. && (Mynos.sleep 0.02; wait_for (seconds -. 0.02) ok))

(* ended, as kill does, and collected by main *)
let stop s =
  let pid = locked (fun () -> s.wanted <- false; s.stopped <- true; s.pid) in
  if pid <> 0 then begin
    (try Mynos.kill pid with Mynos.Error _ -> ());        (* it ended meanwhile *)
    if not (wait_for 5. (fun () -> locked (fun () -> s.pid = 0))) then
      failf "%s: pid %d does not end" s.name pid
  end

(* started, and ready: a name registered (its clients find it), or ended
   with 0 (its work done), or running for two seconds without a name *)
let start_ready s =
  if locked (fun () -> s.pid = 0) then begin
    locked (fun () ->
        s.wanted <- true; s.stopped <- false; s.starting <- true; s.last <- None);
    launch s;
    let pid = locked (fun () -> s.pid) in
    ignore (wait_for 2. (fun () ->
        locked (fun () -> s.pid = 0)
        || (try List.exists (fun (_, _, owner) -> owner = pid) (Mynos.registered ())
            with Mynos.Error _ -> false)));
    let pid, last = locked (fun () -> s.starting <- false; (s.pid, s.last)) in
    if pid = 0 && last <> Some (Mynos.Exited 0) then begin
      locked (fun () -> s.wanted <- false);
      match last with
      | Some st -> failf "%s ended at once: %s (log says why)" s.name (status_text st)
      | None -> failf "%s: cannot start %s (log says why)" s.name (List.hd s.entry.argv)
    end
  end

let supervisor () =
  (* the services a request names: by name, program or command line *)
  let named n =
    let refused = refresh () in
    let is s = s.name = n || List.hd s.entry.argv = n || describe s.entry = n in
    match locked (fun () -> List.filter is !services), List.find_opt (fun (s, _) -> is s) refused with
    | _, Some (s, why) when n <> s.name -> failf "%s: %s" s.name why   (* that one, by its path *)
    | [], Some (s, why) -> failf "%s: %s" s.name why
    | [], None -> failf "%s: no such service" n
    | ss, _ ->
      List.iter (fun s -> if s.entry.io then failf "%s: a driver: not allowed" s.name) ss;
      ss in
  let infos ss = locked (fun () -> List.map info ss) in
  Supervisor.serve { Supervisor.handle = fun (type a) caller (r : a Supervisor.request) : a ->
      let asked what n = log "%s %s: asked by pid %d" what n caller.Ipc.pid in
      match r with
      | Supervisor.List -> ignore (refresh ()); infos (locked (fun () -> !services))
      | Supervisor.Start n ->
        let ss = named n in
        asked "start" n; List.iter start_ready ss; infos ss
      | Supervisor.Stop n ->
        let ss = named n in
        List.iter (fun s -> if s.package = "" then
                      failf "%s: a service of the system: it can be restarted, not stopped" s.name) ss;
        asked "stop" n; List.iter stop ss; infos ss
      | Supervisor.Restart n ->
        let ss = named n in
        asked "restart" n;
        List.iter (fun s -> stop s; start_ready s) ss; infos ss }

(* ---- a service ended ---- *)

let ended s pid status =
  let since, wanted, starting = locked (fun () ->
      s.pid <- 0; s.last <- Some status; (s.since, s.wanted, s.starting)) in
  log "%s (pid %d) ended: %s" (describe s.entry) pid (status_text status);
  if wanted && not starting then
    if s.entry.respawn then begin
      (* a program that keeps failing at once must not take the CPU *)
      if Mynos.uptime () -. since < 1.0 then Mynos.sleep 1.0;
      launch s
    end else if status <> Mynos.Exited 0 then begin
      (* a service that crashed or was killed comes back (one that
         ended by itself, exit 0, decided to: httpd without a network),
         five times a minute at most; its clients find it again by name *)
      let now = Mynos.uptime () in
      let recent = List.filter (fun t -> now -. t < 60.) s.restarts in
      if List.length recent >= 5 then
        log "%s: not restarted, it ended 5 times in a minute" (describe s.entry)
      else begin
        s.restarts <- now :: recent;
        Mynos.sleep 0.3;
        log "restarting %s" (describe s.entry);
        launch s
      end
    end

let () =
  ignore (Domain.spawn power_service);
  services := List.map (service "") (read_config "init.rc");
  List.iter launch !services;
  ignore (Domain.spawn supervisor);
  (* (the packages' services are launched from another domain) *)
  ignore (Domain.spawn boot_packages);
  while locked (fun () -> List.exists (fun s -> s.pid <> 0) !services) do
    let pid, status = Mynos.wait_any () in
    Option.iter (fun s -> ended s pid status)
      (locked (fun () -> List.find_opt (fun s -> s.pid = pid) !services))
  done;
  log "nothing left to run"
