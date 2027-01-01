(* init: the first program of MyNOS, started by ocamlrun from the RAM disk
   (init.byte). It reads init.rc and starts what it lists:

     start PROGRAM ARGS...     start it and leave it running (services):
                               restarted if it crashes or is killed
     driver PROGRAM ARGS...    the same, with the io privilege (port I/O,
                               IRQs: doc/decisions/identity-and-permissions.md)
     namespaces PROGRAM ARGS...
                               the same, with the namespace privilege: mountd,
                               the mount tables (doc/decisions/filesystem.md),
                               first; init waits for its name, "mount", before
                               it goes on: the paths are its from then on
     users PROGRAM ARGS...     the same, with the users' privilege: userd
                               (doc/decisions/users.md); the shell is then
                               the first user's, not the system's
     respawn PROGRAM ARGS...   start it, and again whenever it ends (the
                               shell)
     provide NAME PROGRAM ARGS...
                               as start: the system's provider of the
                               service NAME, which a package may provide
                               instead (doc/decisions/service-providers.md)

   A bytecode program (.byte) runs on ocamlrun. Then init waits for its
   children: it restarts the ones marked respawn whenever they end, and
   services that crash or are killed (not more than 5 times a minute).
   The services of the packages installed on /home/user (pkg's
   /usr/local/pkg/services/NAME.rc: start lines, and provide lines of the names
   init.rc provides; programs of /usr/local/pkg;
   doc/decisions/binary-packages.md) are started too, once /home/user is
   there. It serves supervisor/1 (Supervisor): the services listed,
   started, stopped and restarted at a request, pkg's and sh's
   (doc/decisions/package-services.md). Its messages go to the kernel log
   (Mynos.log). *)

type entry = {
  respawn : bool; io : bool; ns : bool; users : bool; argv : string list;
  provides : string;              (* the service it is a provider of; "": none *)
  native : string option;         (* a package's program pkg optimize compiled:
                                     run in place of its bytecode *)
  named : string;                 (* -n NAME: its service's name ("": its
                                     program's) *)
  manual : bool;                  (* declared, not started at boot unless
                                     /etc/services says on *)
  phase : int;                    (* 1: before init.rc's "await disk"
                                     (essential), 2: after it, a package's *)
}

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("init: " ^ s)) fmt

type rc_line = Entry of entry | Await | Needs of string * string list | Env of string * string

(* init.rc's env lines: NAME=VALUE in the environment of every program
   init starts (MyNOX's PATH and HOME); none in MyNOS's *)
let rc_env : (string * string) list ref = ref []

let parse_line line =
  let words =
    String.split_on_char ' ' (String.trim line)
    |> List.filter (fun w -> w <> "") in
  let entry ?(respawn = false) ?(io = false) ?(ns = false) ?(users = false) ?(provides = "") ?(manual = false) rest =
    let named, argv = match rest with "-n" :: n :: argv -> (n, argv) | argv -> ("", argv) in
    if argv = [] then None
    else Some (Entry { respawn; io; ns; users; argv; provides; native = None; named; manual; phase = 1 }) in
  match words with
  | [] -> None
  | w :: _ when w.[0] = '#' -> None
  | [ "await"; "disk" ] -> Some Await
  | "needs" :: n :: (_ :: _ as these) -> Some (Needs (n, these))
  | [ "env"; v ] when String.index_opt v '=' |> Option.fold ~none:false ~some:(fun i -> i > 0) ->
    let i = String.index v '=' in
    Some (Env (String.sub v 0 i, String.sub v (i + 1) (String.length v - i - 1)))
  | "start" :: rest -> entry rest
  | "manual" :: rest -> entry ~manual:true rest
  | "driver" :: rest -> entry ~io:true rest
  | "namespaces" :: rest -> entry ~ns:true rest
  | "users" :: rest -> entry ~users:true rest
  | "respawn" :: rest -> entry ~respawn:true rest
  | "provide" :: provides :: rest -> entry ~provides rest
  | _ -> log "init.rc: cannot read %S" line; None

(* a file's entries, each with its phase (2 after "await disk"), and its
   needs lines *)
let read_rc ?(system = false) file =
  match In_channel.with_open_text file In_channel.input_lines with
  | exception Sys_error e -> log "%s" e; ([], [])
  | lines ->
    let phase = ref 1 and needs = ref [] in
    let entries = List.filter_map (fun l ->
        match parse_line l with
        | Some (Entry e) -> Some { e with phase = !phase }
        | Some Await -> phase := 2; None
        | Some (Needs (n, l)) -> needs := (n, l) :: !needs; None
        | Some (Env (n, v)) when system -> rc_env := (n, v) :: List.remove_assoc n !rc_env; None
        | Some (Env _) -> log "%s: env is init.rc's alone" file; None
        | None -> None) lines in
    (entries, List.rev !needs)

let read_config file = fst (read_rc file)

(* the shell (init.rc's respawn sh): essential, and its output its own *)
let is_shell e =
  e.respawn && (match e.argv with p :: _ -> Filename.basename p = "sh.byte" || Filename.basename p = "sh"
                                | [] -> false)

(* init.rc has userd: the console's shell belongs to a user, whom login makes
   it before it becomes the shell (the same pid) *)
let has_users = ref false

let describe e = String.concat " " e.argv

(* a bytecode program's file: a bare name is the RAM disk's, in /sbin
   or /bin (Unix's folders, mynos-ewyy.9), else at its root (a test's
   RAM disk); a path stays *)
let program_file prog =
  if String.contains prog '/' then prog
  else match List.find_opt Sys.file_exists [ "/sbin/" ^ prog; "/bin/" ^ prog ] with
    | Some f -> f
    | None -> prog

(* start an entry: its pid, or None. A package's program compiled by pkg
   optimize runs native, its bytecode if that cannot start *)
let rec start e =
  let argv =
    match e.native, e.argv with
    | Some opt, _ :: args -> opt :: args
    | _, prog :: args when Filename.check_suffix prog ".byte" -> "ocamlrun" :: program_file prog :: args
    | _, argv -> argv in
  let argv = if !has_users && is_shell e then "/bin/login" :: "-f" :: "-" :: argv else argv in
  (* its output to logd's svcout (doc/decisions/service-management.md, 6):
     the second phase's and the packages', not the shell's. MYNOS_SVCOUT,
     not MYNOS_CONSOLE: the output only, and libmynos takes it out of the
     environment at start, so that the service's children (displayd's
     windows) do not inherit it *)
  let env =
    if e.phase = 2 && not (is_shell e) then
      Some (Array.append
              (Array.of_list (List.filter (fun v -> not (String.starts_with ~prefix:"MYNOS_SVCOUT=" v))
                                (Array.to_list (Mynos.environment ()))))
              [| "MYNOS_SVCOUT=svcout" |])
    else None in
  (* init.rc's env lines over it *)
  let env =
    if !rc_env = [] then env
    else
      let base = match env with Some a -> a | None -> Mynos.environment () in
      let named v n = String.starts_with ~prefix:(n ^ "=") v in
      Some (Array.append
              (Array.of_list (List.filter (fun v -> not (List.exists (fun (n, _) -> named v n) !rc_env))
                                (Array.to_list base)))
              (Array.of_list (List.rev_map (fun (n, v) -> n ^ "=" ^ v) !rc_env))) in
  (* the shell starts in HOME, when an env line gives one (a login's
     folder; MyNOS's sh.byte goes there itself) *)
  let home = match List.assoc_opt "HOME" !rc_env with
    | Some h when is_shell e && Sys.file_exists h && Sys.is_directory h -> Some h
    | _ -> None in
  let back = Sys.getcwd () in
  match Fun.protect ~finally:(fun () -> if home <> None then Sys.chdir back)
          (fun () -> Option.iter Sys.chdir home;
            Mynos.spawn ?env ~io:e.io ~ns:e.ns ~users:e.users (List.hd argv) (Array.of_list argv)) with
  | pid ->
    log "started %s (pid %d)%s" (describe e) pid
      (match e.native with Some opt -> " as " ^ opt | None -> "");
    (* mountd: its name before the next program, which may open a path
       (3 s at most) *)
    if e.ns then begin
      let rec wait n =
        match Mynos.lookup "mount" with
        | _ -> ()
        | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.01; wait (n - 1)
        | exception Mynos.Error _ -> log "%s: no \"mount\" registered" (describe e) in
      wait 300
    end;
    Some pid
  | exception Mynos.Error (_, code) when e.native <> None ->
    log "cannot start %s: %s: its bytecode" (Option.get e.native) (Mynos.error_name code);
    start { e with native = None }
  | exception Mynos.Error (_, code) ->
    log "cannot start %s: %s" (describe e) (Mynos.error_name code); None

let status_text = function
  | Mynos.Exited n when n = Supervisor.exit_no_device -> "no device"
  | Mynos.Exited n -> Printf.sprintf "exit code %d" n
  | Mynos.Signaled s -> Printf.sprintf "signal %d" s

(* an end that is no failure: its work done (0), or a driver whose
   hardware is not there (Supervisor.exit_no_device): not restarted *)
let clean_end = function
  | Mynos.Exited 0 -> true
  | Mynos.Exited n -> n = Supervisor.exit_no_device
  | _ -> false

(* ---- the power (Power, "power/1"): any process may ask (who may: below, power_service) ---- *)

(* the disks' own caches, written before the power goes; S seconds at most: a
   disk that does not answer does not keep the machine on (mynos-mii0). ahci0
   flushes only if it was written (/etc/drivers/ahciwrite, mynos-85gq) *)
let flush_disks s =
  let written = Atomic.make false in
  ignore (Domain.spawn (fun () ->
      List.iter (fun service -> try Block.flush (Block.connect ~service ()) with _ -> ()) [ "ata0"; "vblk0"; "ahci0" ];
      Atomic.set written true));
  let until = Mynos.uptime () +. s in
  let rec wait () = Atomic.get written || (Mynos.uptime () < until && (Mynos.sleep 0.05; wait ())) in
  if not (wait ()) then log "the disk did not write its cache: going on"

let power_off () =
  (* the graphical session first: the text console is back *)
  (* (not waited for without end: a display service that does not answer
     kept the machine on, mynos-tp8e) *)
  (match Mynos.lookup "display" with
   | _ ->
     let ended = Atomic.make false in
     ignore (Domain.spawn (fun () ->
         (try Display.call (Display.connect ()) Display.Stop with _ -> ());
         Atomic.set ended true));
     let rec wait n = Atomic.get ended || (n > 0 && (Mynos.sleep 0.05; wait (n - 1))) in
     if not (wait 100) then log "the graphical session does not end: going on without it"
   | exception Mynos.Error _ -> ());
  (* each disk's service told (the system's at /mnt/disk0, a stick's at
     /mnt/usb0): it writes what writes left (the FAT, the files' entries;
     ext2fs then says that the disk is clean, and takes no more changes)
     before it answers; then the drives' caches, which have these last
     writes too *)
  (try Array.iter (fun d ->
       try
         let service, _, _ = Mount.call (Mount.Resolve ("/mnt/" ^ d)) in
         Fs.call (Fs.connect service) Fs.Finish
       with _ -> ()) (Sys.readdir "/mnt") with _ -> ());
  flush_disks 10.;
  Mynos.sleep 0.3

(* ACPI's soft off (sleep state 5) as the firmware's tables say it
   (mynos-gx3x.6: a PC's, the BMAX Y11's): PM1a's and PM1b's control
   ports and SMI_CMD, ACPI_ENABLE (the FADT), _S5_'s SLP_TYPa and SLP_TYPb
   (the DSDT: a package of numbers after its name, read from its bytes);
   None where there are no tables (i386, AArch64) *)
(* a PC's ACPI table: number i in the firmware's XSDT, -1 its DSDT; ""
   where there is none (the runtime's, the system's own: not in Mynos,
   which packages link against the released runtimes' primitives) *)
external acpi_table : int -> string = "caml_mynos_acpi_table"

let acpi_s5 () =
  let u8 s o = Char.code s.[o] in
  let u32 s o = u8 s o lor (u8 s (o + 1) lsl 8) lor (u8 s (o + 2) lsl 16) lor (u8 s (o + 3) lsl 24) in
  let rec fadt i =
    let t = acpi_table i in
    if t = "" then None else if String.sub t 0 4 = "FACP" then Some t else fadt (i + 1) in
  try
    match fadt 0 with
    | None -> None
    | Some f ->
      let dsdt = acpi_table (-1) in
      let rec find i =
        if i + 8 >= String.length dsdt then raise Not_found
        else if String.sub dsdt i 4 = "_S5_" && u8 dsdt (i + 4) = 0x12 then i + 5
        else find (i + 1) in
      let p = find 36 in
      (* the package's length (1 to 4 bytes), its count, then its numbers *)
      let p = p + 1 + (u8 dsdt p lsr 6) + 1 in
      let number p = match u8 dsdt p with
        | 0x0A -> u8 dsdt (p + 1), p + 2
        | 0x0B -> u8 dsdt (p + 1) lor (u8 dsdt (p + 2) lsl 8), p + 3
        | 0x00 -> 0, p + 1
        | 0x01 -> 1, p + 1
        | n when n < 0x0A -> n, p + 1
        | _ -> raise Not_found in
      let a, p = number p in
      let b, _ = number p in
      Some (u32 f 64, u32 f 68, u32 f 48, u8 f 52, a land 7, b land 7)
  with _ -> None

let shutdown () =
  log "shutting down";
  power_off ();
  print_endline "\nMyNOS: turning the machine off.";
  (* the USB controllers stopped, their ports the firmware's again (the
     disks wrote what they had: power_off): the Aspire One's BIOS hung at
     S5 with EHCI running, the screen blank and the machine on *)
  (match Mynos.lookup "usb" with
   | _ ->
     let done_ = Atomic.make false in
     ignore (Domain.spawn (fun () ->
         (try Usb.call (Usb.connect ()) Usb.Off with _ -> ());
         Atomic.set done_ true));
     let rec wait n = Atomic.get done_ || (n > 0 && (Mynos.sleep 0.05; wait (n - 1))) in
     if not (wait 40) then log "usbd did not stop its controllers: going on"
   | exception Mynos.Error _ -> ());
  (* acpid first, where there is one (a PC's ACPI through ACPICA,
     mynos-gx3x.14.4): the firmware's _PTS, every GPE disabled and its
     status cleared, then S5. Written here, with acpid's events on, S5 woke
     the BMAX Y11 at once (its EC's GPE pending): a restart, not off *)
  (match Mynos.lookup "acpi" with
   | _ ->
     let asked = Atomic.make false in
     ignore (Domain.spawn (fun () -> try Acpi.power_off (); Atomic.set asked true with _ -> ()));
     let rec wait n = Atomic.get asked || (n > 0 && (Mynos.sleep 0.05; wait (n - 1))) in
     if wait 40 then begin
       log "acpid turns the machine off";
       Mynos.sleep 3.0;
       log "acpid did not turn the machine off: writing S5 here"
     end else log "acpid did not answer: writing S5 here"
   | exception Mynos.Error _ -> ());
  (match acpi_s5 () with
   | Some (pm1a, pm1b, smi, enable, typa, typb) when pm1a > 0 && pm1a < 0x10000 ->
     log "ACPI: PM1a %x, PM1b %x, S5 %d %d" pm1a pm1b typa typb;
     (* in ACPI's mode first (SCI_EN), as the FADT says to ask it *)
     if Mynos.inw pm1a land 1 = 0 && smi > 0 && smi < 0x10000 && enable > 0 then begin
       Mynos.outb smi enable;
       let rec wait n = if n > 0 && Mynos.inw pm1a land 1 = 0 then (Mynos.sleep 0.01; wait (n - 1)) in
       wait 300
     end;
     Mynos.outw pm1a ((typa lsl 10) lor 0x2000);
     if pm1b > 0 && pm1b < 0x10000 then Mynos.outw pm1b ((typb lsl 10) lor 0x2000);
     Mynos.sleep 1.0
   | _ -> ());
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

(* what changes the machine is for the system and the administrators
   (doc/decisions/users.md): at once *)
let allowed (caller : Ipc.caller) =
  not (Ipc.bridged caller && !has_users) && Identity.admin (Identity.of_pid caller.pid)

(* ---- the services, and who supervises them: this table ---- *)

type service = {
  name : string;                  (* its program's file, without .byte; a
                                     provider's: the service it provides *)
  mutable entry : entry;          (* (a package's: its native program as found
                                     at the last refresh) *)
  package : string;               (* "": init.rc's *)
  mutable pid : int;              (* 0: not running *)
  mutable wanted : bool;          (* false: not to be started again by itself *)
  mutable stopped : bool;         (* at a request *)
  mutable starting : bool;        (* at a request, not ready yet: a failure is
                                     the request's answer, not tried again *)
  mutable since : float;
  mutable last : Mynos.status option;    (* how it ended last *)
  mutable restarts : float list;         (* when it was restarted *)
  mutable unfit : bool;           (* a provider that failed: passed over until
                                     it is asked for, or the next boot *)
  mutable restarted : int;        (* started again after it ended, this boot *)
  mutable asked : bool;           (* started at a request (devd's for a device,
                                     service start), this boot: the choices
                                     of a disk that came late leave it be *)
}

let services : service list ref = ref []
(* the table's: main (the ends), the packages' launcher at boot and the
   supervisor are three domains *)
let lock = Mutex.create ()
let locked f = Mutex.protect lock f

let program e =
  let file = Filename.basename (List.hd e.argv) in
  Option.value (Filename.chop_suffix_opt ~suffix:".byte" file) ~default:file

let service package entry =
  { name = (if entry.provides <> "" then entry.provides
            else if entry.named <> "" then entry.named else program entry);
    entry; package; pid = 0;
    (* (a package's provider: started if it is the one chosen, by settle) *)
    wanted = entry.provides = "" || package = ""; stopped = false; starting = false; since = 0.;
    last = None; restarts = []; unfit = false; restarted = 0; asked = false }

let launch s =
  let started = locked (fun () ->
      if s.wanted && s.pid = 0 then
        match start s.entry with
        | Some pid -> s.pid <- pid; s.since <- Mynos.uptime (); Some pid
        | None -> None
      else None) in
  (* logd told whose its output is (not under the lock: logd may be
     starting again) *)
  match started with
  | Some pid when s.entry.phase = 2 && not (is_shell s.entry) ->
    (try Svclog.name pid s.name with _ -> ())
  | _ -> ()

(* ---- the power for who is no administrator (mynos-6f9x,
   doc/decisions/users.md) ----
   At once, if that user sits at the machine and nobody else is in. Else with an
   administrator's password (Power.Allowed: the menu's window), or an
   administrator's yes, for two minutes. We say who is in, not who asks. *)

(* what others wait for no longer than that: displayd's or userd's answer *)
let within s f =
  let got = Atomic.make None in
  ignore (Domain.spawn (fun () -> Atomic.set got (Some (try Some (f ()) with _ -> None))));
  let rec wait n = match Atomic.get got with
    | Some r -> r
    | None -> if n = 0 then None else (Mynos.sleep 0.05; wait (n - 1)) in
  wait (int_of_float (s /. 0.05))

let the_users () = Option.value (within 5. (fun () -> Users.call Users.List)) ~default:[]

(* the console's shell, by its pid: there with nobody at it *)
let console_shells () =
  locked (fun () -> List.filter_map (fun s -> if is_shell s.entry && s.pid <> 0 then Some s.pid else None) !services)

(* the first user's desktop with nothing opened in it is there too whenever
   somebody sits at the screen: these alone are nobody *)
let of_an_empty_desktop = [ "gui"; "welcome"; "screensaver" ]

(* the users who are in but that one, each with its programs' names. In is who
   has a program running, whatever started it (a desktop, ssh, a program left
   to run), but the above. (A user's desktop that is not the first's was opened
   with its password: it counts, empty too) *)
let others me (users : Users.user list) =
  let ps = List.map (fun (p : Mynos.process) -> (p, (Identity.of_pid p.p_pid).user)) (Mynos.processes ()) in
  let shells = console_shells () in
  let first = match users with u :: _ -> u.number | [] -> 0 in
  List.filter_map (fun (u : Users.user) ->
      if u.number = me then None
      else
        let its = List.filter_map (fun ((p : Mynos.process), user) ->
            if user = u.number && not (List.mem p.p_pid shells)
               && not (user = first && List.mem p.name of_an_empty_desktop) then Some p.name
            (* what the console's shell runs as the system: sudo's *)
            else if user = 0 && u.number = first && List.mem p.parent shells then Some p.name
            else None) ps in
        if its = [] then None
        else
          let names = List.sort_uniq compare (List.map (function "displayd" -> "a desktop" | "sh" -> "a shell" | n -> n) its) in
          let names = if List.length names > 5 then List.filteri (fun i _ -> i < 5) names @ [ "..." ] else names in
          Some (u, String.concat ", " names)) users

(* that user sits at the machine: at the screen (displayd says who), or, without
   a graphical session, at the console (a program of its shell's, after su) *)
let sits pid user =
  match (match Mynos.lookup "display" with
      | _ -> within 2. (fun () -> Display.call (Display.connect ()) Display.Sitter)
      | exception Mynos.Error _ -> Some 0) with
  | Some 0 ->
    let ps = Mynos.processes () and shells = console_shells () in
    let rec up p n = n < 64 && p > 1 && (List.mem p shells || match List.find_opt (fun (x : Mynos.process) -> x.p_pid = p) ps with
      | Some x -> up x.parent (n + 1) | None -> false) in
    up pid 0
  | Some n -> n = user
  | None -> false

(* a program in a fence, or another machine's (one the bridge started for a user
   of there too): asked of an administrator, always *)
let not_from_here (caller : Ipc.caller) = (Identity.of_pid caller.pid).confined || Ipc.of_bridge caller.pid

let people (caller : Ipc.caller) =
  let id = Identity.of_pid caller.pid in
  if not !has_users || allowed caller then { Power.at_once = true; others = []; admins = [] }
  else if not_from_here caller then { Power.at_once = false; others = []; admins = [] }
  else
    let users = the_users () in
    let others = others id.user users in
    let is_in (u : Users.user) = List.exists (fun ((o : Users.user), _) -> o.number = u.number) others in
    let admins = List.filter (fun (u : Users.user) -> u.password && List.mem "admin" u.groups) users in
    let first, then_ = List.partition is_in admins in
    { Power.at_once = users <> [] && others = [] && sits caller.pid id.user;
      others = List.map (fun ((u : Users.user), what) -> (u.name, what)) others;
      admins = List.map (fun (u : Users.user) -> u.name) (first @ then_) }

let ask_power (caller : Ipc.caller) what =
  let id = Identity.of_pid caller.pid in
  let who = match List.find_opt (fun (u : Users.user) -> u.number = id.user) (the_users ()) with
    | Some u -> u.name | None -> Printf.sprintf "user %d" id.user in
  let yes = not id.confined && match Approvals.call (Approvals.connect ())
        (Approvals.Ask (who, "the machine's power", Printf.sprintf "%s wants to turn the machine %s" who what, 120.)) with
    | Some ((Approvals.Yes | Approvals.All), _) -> true
    | _ | exception _ -> false in
  if not yes then failwith "denied: an administrator did not allow it"

(* an administrator's password, given by who is none: userd looks at it (a wrong
   one costs a second there, one at a time) *)
let with_password (caller : Ipc.caller) name password =
  if not_from_here caller then failwith "denied: not from a fence, nor from another machine";
  if not (List.exists (fun (u : Users.user) -> u.name = name && List.mem "admin" u.groups) (the_users ())) then
    failwith (Printf.sprintf "denied: %s is not an administrator" name);
  match Users.call (Users.Check (name, password)) with
  | _ -> ()
  | exception Ipc.Remote_error _ ->
    log "power: wrong password for %s, from pid %d" name caller.pid;
    failwith "denied: wrong password"

let power_service () =
  (* the reply first: then act, from another domain *)
  let turn (caller : Ipc.caller) restart how =
    log "%s asked by pid %d%s" (if restart then "reboot" else "shutdown") caller.pid how;
    ignore (Domain.spawn (fun () ->
        Mynos.sleep 0.2;
        flush_disks 40.;
        if restart then reboot () else shutdown ())) in
  let asked caller restart =
    if !has_users && not (allowed caller) && not (people caller).at_once then
      ask_power caller (if restart then "restart" else "off");
    turn caller restart "" in
  Power.serve { Power.handle = fun (type a) caller (r : a Power.request) : a ->
      match r with
      | Power.Shutdown -> asked caller false
      | Power.Reboot -> asked caller true
      | Power.People -> people caller
      | Power.Allowed (restart, name, password) ->
        if !has_users then with_password caller name password;
        turn caller restart (if !has_users then ", allowed by " ^ name else "") }

(* ---- what starts at boot: the defaults, and the user's choices
   (/etc/services: "on NAME", "off NAME";
   doc/decisions/service-management.md) ---- *)

(* (a manual one is not: started at a request, devd's for a device
   plugged in, and stopped when it is gone) *)
let essential s = s.package = "" && not s.entry.manual && (s.entry.phase = 1 || is_shell s.entry)

let choices_file = "/etc/services"
let choices : (string * bool) list ref = ref []

let read_choices_file () =
  match In_channel.with_open_text choices_file In_channel.input_lines with
  | exception Sys_error _ -> []
  | lines ->
    List.filter_map (fun l ->
        match String.split_on_char ' ' (String.trim l) |> List.filter (( <> ) "") with
        | [ "on"; n ] -> Some (n, true)
        | [ "off"; n ] -> Some (n, false)
        | [] -> None
        | w :: _ when w.[0] = '#' -> None
        | _ -> log "%s: cannot read %S" choices_file l; None) lines

let write_choices_file l =
  Save.file choices_file (fun oc ->
      output_string oc
        "# What starts at boot, the user's choices (service on|off|default NAME, the Services\n\
         # window's Manage tab): on NAME, off NAME; a name not here starts as its default\n\
         # (doc/decisions/service-management.md)\n";
      List.iter (fun (n, on) -> Printf.fprintf oc "%s %s\n" (if on then "on" else "off") n) l)

let default_boot s = not s.entry.manual
let at_boot s =
  if essential s then true
  else match List.assoc_opt s.name !choices with Some b -> b | None -> default_boot s

(* init.rc's needs lines: (NAME, what it needs) *)
let needs_table : (string * string list) list ref = ref []

(* ---- the packages' services ---- *)

let services_dir = "/usr/local/pkg/services"

(* /usr/local/pkg/N/P.byte's native program, if pkg optimize compiled package
   N (its installed file's fourth line "native", which an install, an
   upgrade or pkg optimize -u take away): /usr/local/bin/P.opt, which the
   package's commands run too (pkg.ml) *)
let native_program e =
  match String.split_on_char '/' (List.hd e.argv) with
  | [ ""; "usr"; "local"; "pkg"; n; file ] when Filename.check_suffix file ".byte" ->
    let opt = "/usr/local/bin/" ^ Filename.chop_suffix file ".byte" ^ ".opt" in
    let marked =
      match In_channel.with_open_text ("/usr/local/pkg/" ^ n ^ "/installed") In_channel.input_lines with
      | _ :: _ :: _ :: "native" :: _ -> true
      | _ -> false
      | exception Sys_error _ -> false in
    if marked && Sys.file_exists opt then Some opt else None
  | _ -> None

(* /usr/local/pkg/services/*.rc: each package's services, as start or provide
   lines of programs in /usr/local/pkg; anything else (a driver: the io
   privilege) is refused *)
let read_packages () =
  match Sys.readdir services_dir with
  | exception Sys_error _ -> []
  | files ->
    Array.sort compare files;
    Array.to_list files
    |> List.filter_map (fun f ->
        Option.map (fun p -> (p, f)) (Filename.chop_suffix_opt ~suffix:".rc" f))
    |> List.concat_map (fun (package, f) ->
        List.map (fun e -> service package { e with phase = 2 })
          (read_config (Filename.concat services_dir f)))
    |> List.filter (fun { entry = e; _ } ->
        let ok = not e.io && not e.ns && not e.respawn
                 && String.starts_with ~prefix:"/usr/local/pkg/" (List.hd e.argv)
                 && not (List.mem ".." (String.split_on_char '/' (List.hd e.argv))) in
        if not ok then log "%s: refused (start or provide, a program in /usr/local/pkg, only)" (describe e);
        ok)
    |> List.map (fun s -> { s with entry = { s.entry with native = native_program s.entry } })

(* whose the name is already: the system's, or another package's. A
   service has several providers only if init.rc says it may: the name is
   never a package's to choose (who provides js sees all that is in the
   pages) *)
let taken s =
  let mine = s.entry.provides in
  if mine <> "" then
    if List.exists (fun o -> o.package = "" && o.entry.provides = mine) !services then None
    else Some "not a service that a package may provide"
  else
    List.find_opt (fun o -> (o.name = s.name || program o.entry = s.name) && o.package <> s.package)
      !services
    |> Option.map (fun o ->
        if o.package = "" then "the system has its own, which stays"
        else Printf.sprintf "package %s has one of that name, which stays" o.package)

(* the providers chosen by hand (pkg use: /usr/local/pkg/services/NAME.use), by
   service; read with the packages' files, never under the lock: a read of
   /home/user waits for fatfs, which main could not restart meanwhile *)
let by_hand : (string * string) list ref = ref []

let read_choices () =
  locked (fun () -> !services)
  |> List.filter_map (fun s ->
      if s.package <> "" || s.entry.provides = "" then None
      else match In_channel.with_open_text (Printf.sprintf "%s/%s.use" services_dir s.name)
                   In_channel.input_line with
        | Some l -> Some (s.name, String.trim l)
        | None | exception Sys_error _ -> None)

(* the table brought up to the packages' files as they are now: the new
   services (not started), those gone and not running dropped; and those
   whose name is another's, with the reason: never in the table *)
let refresh () =
  let found = read_packages () and choices = read_choices () in
  locked (fun () ->
      by_hand := choices;
      let same a b =
        a.package = b.package && { a.entry with native = None } = { b.entry with native = None } in
      services := List.filter (fun s ->
          s.package = "" || s.pid <> 0 || List.exists (same s) found) !services;
      (* (pkg optimize, or -u, since: its next start as it says now) *)
      List.iter (fun s ->
          match List.find_opt (same s) found with
          | Some f when s.package <> "" -> s.entry <- f.entry
          | _ -> ()) !services;
      List.filter_map (fun s ->
          if List.exists (same s) !services then None
          else match taken s with
            | Some why -> Some (s, why)
            | None -> services := !services @ [ s ]; None) found)

(* ---- a service with more than one provider
   (doc/decisions/service-providers.md) ---- *)

(* a provider's name, for the user: its package, or the system's program *)
let provider s = if s.package = "" then program s.entry else s.package

(* the providers of a service, the first to serve first: the one chosen by
   hand, the packages', the system's *)
let ranked name =
  let mine = Option.value (List.assoc_opt name !by_hand) ~default:"" in
  let rank s = if provider s = mine then 0 else if s.package <> "" then 1 else 2 in
  List.filter (fun s -> s.entry.provides = name) !services
  |> List.stable_sort (fun a b -> compare (rank a) (rank b))

let chosen name = List.find_opt (fun s -> not s.unfit && not s.stopped) (ranked name)

let failf fmt = Printf.ksprintf failwith fmt

(* [ok ()] within [seconds], looked at every 20 ms *)
let rec wait_for seconds ok =
  ok () || (seconds > 0. && (Mynos.sleep 0.02; wait_for (seconds -. 0.02) ok))

(* ended, as kill does, and collected by main; not started again *)
let halt s =
  let pid = locked (fun () -> s.wanted <- false; s.pid) in
  if pid <> 0 then begin
    (try Mynos.kill pid with Mynos.Error _ -> ());        (* it ended meanwhile *)
    if not (wait_for 5. (fun () -> locked (fun () -> s.pid = 0))) then
      failf "%s: pid %d does not end" s.name pid
  end

(* why what answers as [name] cannot serve this MyNOS's programs, if it
   cannot: it must answer every request they make, as they write it. (A
   provider installed before the system was upgraded may not.) *)
let misfit name =
  let shape (r : Ipc.request_doc) = (r.case, r.name, r.args, r.reply) in
  let speaks id requests =
    match Ipc.describe ~timeout:5. name with
    | d ->
      let has = List.map shape d.Ipc.requests in
      if d.protocol <> id then Some (Printf.sprintf "it speaks %s, not %s" d.protocol id)
      else
        List.find_opt (fun r -> not (List.mem (shape r) has)) requests
        |> Option.map (fun (r : Ipc.request_doc) ->
            Printf.sprintf "it does not answer %s's %s as this MyNOS asks it" id r.name)
    | exception _ -> Some (Printf.sprintf "it does not say what it speaks (%s)" id) in
  match name with
  | "js" -> speaks Js.Protocol.id Js.Protocol.requests
  | _ -> None

(* whether something would be lost if another provider took its place now:
   open pages live inside js's (no answer: a script is running) *)
let in_use name =
  match name with
  | "js" ->
    (match Js.contexts ~timeout:2. () with
     | n -> n > 0
     | exception Mynos.Error _ ->
       (match Mynos.lookup "js" with _ -> true | exception Mynos.Error _ -> false)
     | exception _ -> true)
  | _ -> false

(* a provider started: None once it serves, or why it does not (a large
   one is read from an SD card: half a minute at most) *)
let serve_with s =
  let name = s.entry.provides in
  locked (fun () -> s.wanted <- true; s.starting <- true; s.last <- None);
  launch s;
  let pid = locked (fun () -> s.pid) in
  let serves () =
    try List.exists (fun (n, _, owner) -> n = name && owner = pid) (Mynos.registered ())
    with Mynos.Error _ -> false in
  ignore (wait_for 30. (fun () -> locked (fun () -> s.pid = 0) || serves ()));
  let why =
    if locked (fun () -> s.pid = 0) then None
    else if not (serves ()) then Some (Printf.sprintf "it does not serve %s" name)
    else misfit name in
  locked (fun () ->
      s.starting <- false;
      if s.pid <> 0 then why
      else match s.last with
        | Some st -> Some ("it ended at once: " ^ status_text st)
        | None -> Some "it cannot be started")

(* one change of provider at a time: pkg's and sh's requests, a provider
   that failed, the boot *)
let settling = Mutex.create ()

(* the service [name] served by the provider that is its turn. Another one
   serving now, and in use: left until the next boot or a restart, unless
   [force]. One that fails, or does not fit, is passed over *)
let rec settle_now force name =
  let first, running = locked (fun () ->
      (chosen name, List.find_opt (fun s -> s.pid <> 0) (ranked name))) in
  match first, running with
  | None, _ -> log "%s: no provider left" name
  | Some s, Some r when s == r -> ()
  | Some s, Some r when not force && in_use name ->
    log "%s: in use, with %s: %s from the next boot, or service restart %s" name (provider r)
      (provider s) name
  | Some s, r ->
    Option.iter halt r;
    match serve_with s with
    | None -> log "%s: provided by %s" name (provider s)
    | Some why ->
      log "%s: %s passed over: %s" name (provider s) why;
      locked (fun () -> s.unfit <- true);
      halt s;
      settle_now true name

let settle ?(force = false) name = Mutex.protect settling (fun () -> settle_now force name)

(* (a failure to end a process: said, not the end of the domain) *)
let settle_apart ?force name =
  ignore (Domain.spawn (fun () -> try settle ?force name with Failure m -> log "%s" m))

(* at boot, once /home/user is there (fatfs, which init.rc starts, takes a
   moment to come; without a disk, 15 s and no more) *)
let boot_packages () =
  let rec disk n =
    Sys.file_exists "/home/user" || (n > 0 && (Mynos.sleep 0.5; disk (n - 1))) in
  let go () =
    List.iter (fun (s, why) -> log "%s: not started: %s" (describe s.entry) why) (refresh ());
    (* (the choices read again: a disk later than the first phase's wait) *)
    let c = read_choices_file () in
    locked (fun () -> choices := c);
    List.iter launch (locked (fun () ->
        List.filter (fun s ->
            s.package <> "" && (at_boot s || (s.wanted <- false; false))) !services));
    (* the system's providers serve since the start; an installed one takes
       their place now, before anybody uses them *)
    List.iter (fun n -> try settle n with Failure m -> log "%s" m)
      (locked (fun () ->
           List.filter_map (fun s ->
               if s.package <> "" && s.entry.provides <> "" then Some s.name else None) !services)
       |> List.sort_uniq compare) in
  (* (a disk later than 15 s: the packages' services once it comes, not
     never: the Pi 500's card came late on 2026-12-21 and its sshd, a
     package's and on in /etc/services, was not started: no way in until
     its owner typed service start sshd at its keyboard, mynos-3hak) *)
  if disk 30 then go ()
  else begin
    log "the disk is not there yet: the packages' services once it comes";
    ignore (Domain.spawn (fun () -> if disk 240 then go ()))
  end

(* ---- supervisor/1 (Supervisor): any process may ask, as for kill ---- *)

let info s = {
  Supervisor.name = s.name; command = describe s.entry; package = s.package; pid = s.pid;
  state = (if s.pid <> 0 then "running"
           else if s.stopped then "stopped"
           else if s.last = None && not (at_boot s) && s.entry.provides = "" then "off"
           else if s.entry.provides <> "" then
             if s.unfit then "failed"
             else match chosen s.name with
               | Some c when c == s -> "next"
               | _ -> "standby"
           else match s.last with
             | Some (Mynos.Exited 0) -> "ended"
             | Some (Mynos.Exited n) when n = Supervisor.exit_no_device -> "no device"
             | None -> "stopped"                      (* never started *)
             | Some _ -> "failed") }

let detail s =
  let needs = Option.value (List.assoc_opt s.name !needs_table) ~default:[] in
  let needed_by = List.filter_map (fun (n, l) -> if List.mem s.name l then Some n else None)
      !needs_table in
  { Supervisor.info = info s; essential = essential s; driver = s.entry.io || s.entry.ns;
    at_boot = at_boot s; default_boot = essential s || default_boot s;
    since = (if s.pid <> 0 then s.since else 0.); restarts = s.restarted; needs; needed_by }

let stop s = locked (fun () -> s.stopped <- true); halt s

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
    if pid = 0 && not (match last with Some st -> clean_end st | None -> false) then begin
      locked (fun () -> s.wanted <- false);
      match last with
      | Some st -> failf "%s ended at once: %s (log says why)" s.name (status_text st)
      | None -> failf "%s: cannot start %s (log says why)" s.name (List.hd s.entry.argv)
    end
  end

let supervisor () =
  (* the services a request names: by name, program or command line *)
  let named ?(drivers = false) n =
    let refused = refresh () in
    let is s = s.name = n || List.hd s.entry.argv = n || describe s.entry = n in
    match locked (fun () -> List.filter is !services), List.find_opt (fun (s, _) -> is s) refused with
    | _, Some (s, why) when n <> s.name -> failf "%s: %s" s.name why   (* that one, by its path *)
    | [], Some (s, why) -> failf "%s: %s" s.name why
    | [], None -> failf "%s: no such service" n
    | ss, _ ->
      if not drivers then
        List.iter (fun s -> if s.entry.io || s.entry.ns then
                      failf "%s: a driver: turned on or off at boot only (service on|off)" s.name) ss;
      ss in
  let details ss = locked (fun () -> List.map detail ss) in
  (* the at-boot choice of [ss] (one service, its providers), written *)
  let choose ss what =
    let n = (List.hd ss).name in
    if what = Some false then
      List.iter (fun s -> if essential s then
                    failf "%s: essential: it starts at every boot" s.name) ss;
    let c = List.remove_assoc n (read_choices_file ()) in
    let default = List.for_all (fun s -> essential s || default_boot s) ss in
    let c = match what with
      | Some b when b <> default -> c @ [ (n, b) ]
      | _ -> c in
    (try write_choices_file c
     with Sys_error e -> failf "%s: not written: %s" choices_file e);
    locked (fun () -> choices := c);
    details ss in
  let infos ss = locked (fun () -> List.map info ss) in
  (* a request on providers: what it does to them, then the service settled;
     the reply is all its providers *)
  let provided ss = match ss with s :: _ when s.entry.provides <> "" -> Some s.name | _ -> None in
  let again ss = locked (fun () -> List.iter (fun s ->
      s.unfit <- false; s.stopped <- false; s.restarts <- []) ss) in
  let providers name = locked (fun () -> List.map info (ranked name)) in
  Supervisor.serve { Supervisor.handle = fun (type a) caller (r : a Supervisor.request) : a ->
      (match r with
       | Supervisor.List | Supervisor.Details -> ()
       | _ -> if !has_users && not (allowed caller) then failf "denied: the services are the administrators' to change");
      let asked what n = log "%s %s: asked by pid %d" what n caller.Ipc.pid in
      match r with
      | Supervisor.List -> ignore (refresh ()); infos (locked (fun () -> !services))
      | Supervisor.Start n ->
        let ss = named n in
        asked "start" n;
        locked (fun () -> List.iter (fun s -> s.asked <- true) ss);
        (match provided ss with
         | Some name -> again ss; settle name; providers name
         | None -> List.iter start_ready ss; infos ss)
      | Supervisor.Stop n ->
        let ss = named n in
        List.iter (fun s -> if essential s then
                      failf "%s: an essential service of the system: it can be restarted, not stopped" s.name) ss;
        asked "stop" n;
        locked (fun () -> List.iter (fun s -> s.asked <- false) ss);
        (match provided ss with
         | Some name ->
           (* it steps aside: the next one serves *)
           locked (fun () -> List.iter (fun s -> s.stopped <- true) ss);
           settle ~force:true name; providers name
         | None -> List.iter stop ss; infos ss)
      | Supervisor.Restart n ->
        let ss = named n in
        asked "restart" n;
        (match provided ss with
         | Some name ->
           again ss;
           Mutex.protect settling (fun () -> List.iter halt ss; settle_now true name);
           providers name
         | None -> List.iter (fun s -> stop s; start_ready s) ss; infos ss)
      | Supervisor.Details ->
        ignore (refresh ()); details (locked (fun () -> !services))
      | Supervisor.On n -> let ss = named ~drivers:true n in asked "on" n; choose ss (Some true)
      | Supervisor.Off n -> let ss = named ~drivers:true n in asked "off" n; choose ss (Some false)
      | Supervisor.Default n ->
        let ss = named ~drivers:true n in asked "default" n; choose ss None }

(* ---- a service ended ---- *)

let ended s pid status =
  let since, wanted, starting = locked (fun () ->
      s.pid <- 0; s.last <- Some status; (s.since, s.wanted, s.starting)) in
  log "%s (pid %d) ended: %s" (describe s.entry) pid (status_text status);
  (* SIGSYS: the kernel ended it for a call of MyNOS 1.0's (its memory
     calls, before the regions): built for an older MyNOS, it would only
     fail again. Said plainly, not restarted; pkg upgrade replaces it and
     starts it again (pkg boot does at once, with /usr/local/pkg/autoupgrade) *)
  let older = status = Mynos.Signaled 31 in
  if older then begin
    log "%s: built for an older MyNOS (1.0), it cannot run on this one: not restarted; \
         pkg upgrade replaces it%s" (describe s.entry)
      (if Sys.file_exists "/usr/local/pkg/autoupgrade" then " (pkg boot is doing it)" else "");
    if s.entry.provides = "" then locked (fun () -> s.wanted <- false)
  end;
  (* a provider that does not come back: the next one's turn *)
  let pass_over why =
    if s.entry.provides <> "" then begin
      log "%s: %s passed over: %s" s.name (provider s) why;
      locked (fun () -> s.unfit <- true; s.wanted <- false);
      settle_apart ~force:true s.name
    end in
  if older then pass_over "built for an older MyNOS"
  else if wanted && not starting then
    if s.entry.respawn then begin
      (* a program that keeps failing at once must not take the CPU *)
      if Mynos.uptime () -. since < 1.0 then Mynos.sleep 1.0;
      s.restarted <- s.restarted + 1;
      launch s
    end else if not (clean_end status) then begin
      (* a service that crashed or was killed comes back (one that
         ended by itself, exit 0, decided to: httpd without a network),
         five times a minute at most; its clients find it again by name *)
      let now = Mynos.uptime () in
      let recent = List.filter (fun t -> now -. t < 60.) s.restarts in
      if List.length recent >= 5 then begin
        log "%s: not restarted, it ended 5 times in a minute" (describe s.entry);
        pass_over "it keeps ending"
      end else begin
        s.restarts <- now :: recent;
        s.restarted <- s.restarted + 1;
        Mynos.sleep 0.3;
        log "restarting %s" (describe s.entry);
        launch s;
        if locked (fun () -> s.wanted && s.pid = 0) then pass_over "it cannot be started"
      end
    end else pass_over "it ended by itself"

(* ---- the second phase: after the disk (init.rc's "await disk") ---- *)

(* the service of the system's disk, once it is there: fatfs or ext2, which
   names itself to mountd ("disk" in /etc/fstab till then) *)
let the_disk () =
  match Mount.call Mount.List with
  | exception _ -> None
  | l -> Option.bind (List.find_opt (fun (e : Mount.entry) -> e.path = "/mnt/disk0") l) (fun (e : Mount.entry) ->
      if e.service = "disk" then None
      else match Mynos.lookup e.service with _ -> Some e.service | exception Mynos.Error _ -> None)

(* the disk there, or none (fatfs ended), within [seconds]; an ext2 one that
   was not left clean is checked first: waited for, a minute at most *)
let disk_ready seconds =
  let fatfs_ended () =
    locked (fun () -> List.exists (fun s -> s.name = "fatfs" && s.pid = 0 && s.last <> None) !services) in
  let settled () = the_disk () <> None || fatfs_ended () in
  wait_for seconds settled
  || (List.exists (fun p -> p.Mynos.name = "ext2fs") (try Mynos.processes () with _ -> []) && wait_for 60. settled)

(* the choices applied once the disk came late (the second phase started
   as the defaults said): what is off is not started again, and stopped if
   it runs; said in the log. Not one started at a request meanwhile: devd
   starts uvcd for a camera it finds, off at boot as it is, and the
   rounds' laptops saw it stopped as their stick's disk came (round 21 on
   the ASUS: no camera to show) *)
let apply_late () =
  let c = read_choices_file () in
  let off = locked (fun () ->
      choices := c;
      List.filter (fun s -> s.package = "" && s.entry.phase = 2 && not (at_boot s)) !services) in
  List.iter (fun s ->
      let running, asked = locked (fun () ->
          let asked = s.asked && s.pid <> 0 in
          if not asked then s.wanted <- false;
          s.pid <> 0, asked) in
      log "%s: off at boot (/etc/services)%s" s.name
        (if asked then ", kept: started at a request"
         else if running then ", stopped: the disk came late" else "");
      if running && not asked then try stop s with Failure m -> log "%s" m) off;
  (* and what is on, not started as the defaults said: started now *)
  let on = locked (fun () ->
      List.filter (fun s -> s.package = "" && s.entry.phase = 2 && at_boot s && s.pid = 0 && not s.wanted)
        !services) in
  List.iter (fun s ->
      log "%s: on at boot (/etc/services): started, the disk came late" s.name;
      locked (fun () -> s.wanted <- true);
      launch s) on

let second_phase () =
  let later = locked (fun () -> List.filter (fun s -> s.entry.phase = 2) !services) in
  if later <> [] then begin
    let ready = disk_ready 3. in
    if ready then begin
      let c = read_choices_file () in
      locked (fun () -> choices := c)
    end else log "the disk is not there yet: the second phase as the defaults say";
    List.iter (fun s ->
        if locked (fun () -> at_boot s) then launch s
        else begin
          locked (fun () -> s.wanted <- false);
          if default_boot s then log "%s: off at boot (/etc/services)" s.name
        end) later;
    if not ready then
      ignore (Domain.spawn (fun () -> if disk_ready 40. then apply_late ()))
  end;
  boot_packages ()

let () =
  (* our name, as ps, top and /proc/1/comm show it: the kernel's is the
     boot module's, ocamlrun (pidof init: BusyBox's, mynos-7wqy.9) *)
  (try Thread_info.set_name "init" with _ -> ());
  ignore (Domain.spawn power_service);
  let entries, needs =
    read_rc ~system:true (if Sys.file_exists "/sbin/init.rc" then "/sbin/init.rc" else "init.rc") in
  (* the boot's words, our arguments (GRUB's module line: ocamlrun
     /sbin/init.byte disk=1a2b-3c4d, tools/make-usb-pc.sh): disk=, the
     volume GRUB started from, in the environment of the programs started,
     MYNOS_DISK (fatfs takes that disk: a stick and a disk the imager
     installed MyNOS on, both there; mynos-85gq); firmware=, GRUB's
     platform (pc: a BIOS, efi: UEFI), MYNOS_FIRMWARE (the imager lays a
     disk out as this machine starts it: mynos-hxql) *)
  let word prefix var said =
    Array.iteri (fun i a ->
        let k = String.length prefix in
        if i > 0 && String.starts_with ~prefix a && String.length a > k then begin
          rc_env := (var, String.sub a k (String.length a - k)) :: List.remove_assoc var !rc_env;
          log "%s" (said (String.sub a k (String.length a - k)))
        end) Sys.argv in
  word "disk=" "MYNOS_DISK" (Printf.sprintf "the boot's disk: its volume %s");
  word "firmware=" "MYNOS_FIRMWARE" (Printf.sprintf "the boot's firmware (GRUB's platform): %s");
  has_users := List.exists (fun e -> e.users) entries;
  needs_table := needs;
  services := List.map (service "") entries;
  (* the names with providers: no other program may register one, between a
     provider and the next either *)
  List.iter (fun s ->
      if s.entry.provides <> "" then
        try Registry.call (Registry.Keep s.name)
        with Ipc.Remote_error (_, m) -> log "%s: not kept: %s" s.name m
           | Mynos.Error (_, code) -> log "%s: not kept: %s" s.name (Mynos.error_name code))
    !services;
  List.iter launch (List.filter (fun s -> s.entry.phase = 1 && at_boot s) !services);
  ignore (Domain.spawn supervisor);
  (* the second phase, then the packages' services, from another domain:
     main collects the ends meanwhile (fatfs's, without a disk) *)
  ignore (Domain.spawn second_phase);
  while locked (fun () -> List.exists (fun s -> s.pid <> 0) !services) do
    let pid, status = Mynos.wait_any () in
    Option.iter (fun s -> ended s pid status)
      (locked (fun () -> List.find_opt (fun s -> s.pid = pid) !services))
  done;
  log "nothing left to run"
