(* The installer's window (mynos-85gq.1): MyNOS installed on this computer's
   own disk from the stick it runs from, step by step. `imager install`
   opens it; the welcome window offers it when MyNOS runs from a stick.

   The steps: the keyboard (changed at once) and the computer's name; the
   network (a cable, or a Wi-Fi network joined here and kept on the
   installed MyNOS); the first user and its password; packages of the
   published index and services; the disk; the summary; the install. The
   answers make a profile (doc/guides/imager.md) that the imager's
   service (Proto) checks first (the plan, -n: nothing written) and then
   carries out, as `imager PROFILE DISK --from self` does. The summary
   shows the plan, or why the disk is not written (its driver's switch,
   /etc/drivers/ahciwrite, among the reasons: the wizard never goes around
   it). The password leaves this window only as bcrypt's hash. *)

let width = 600
let height = 470

let reason = function
  | Ipc.Remote_error (_, m) -> m
  | Ipc.Protocol_error m -> m
  | Mynos.Error _ -> "the service is not answering"
  | Failure m | Sys_error m -> m
  | Repo.Bad m | Profile.Bad m -> m
  | e -> Printexc.to_string e

(* {1 The answers} *)

let layouts = [ "us", "English (US)"; "it", "Italian" ]

type job_state = Idle | Running | Done of string | Failed of string

type st = {
  mutable page : int;
  mutable entered : int;                  (* the page whose focus was set *)
  (* 1: keyboard, name *)
  mutable layout : int;
  mutable name : string;
  (* 2: network *)
  mutable wifi : bool;                    (* wifid answers *)
  mutable connected : bool;
  mutable ssid : string;
  mutable card : string;                  (* netd's ("wifi", "rtl8168"...) *)
  mutable networks : Wifi.network list;
  mutable scanned : bool;
  mutable chosen : string option;
  mutable pass : string;
  mutable keep_wifi : bool;
  mutable net_busy : string;
  mutable net_said : string;
  (* 3: the user *)
  mutable user : string;
  mutable pw : string;
  mutable pw2 : string;
  (* 4: packages, services *)
  mutable index : (string * string) list option;   (* name, description *)
  mutable index_said : string;
  mutable index_asked : bool;
  mutable packages : string list;
  mutable sshd : bool;
  (* 5: the disk *)
  mutable disks : (string * int * string) list option;   (* name, sectors, model *)
  mutable disks_said : string;
  mutable disk : string option;
  (* 6: the plan; 7: the install *)
  mutable plan : job_state;
  mutable plan_lines : string list;
  mutable agreed : bool;
  mutable install : job_state;
  mutable lines : string list;
  mutable progress : float;
}

let st = {
  page = 0; entered = -1; layout = 0; name = "mynos";
  wifi = false; connected = false; ssid = ""; card = ""; networks = []; scanned = false;
  chosen = None; pass = ""; keep_wifi = true; net_busy = ""; net_said = "";
  user = ""; pw = ""; pw2 = "";
  index = None; index_said = ""; index_asked = false; packages = []; sshd = false;
  disks = None; disks_said = ""; disk = None;
  plan = Idle; plan_lines = []; agreed = false; install = Idle; lines = []; progress = 0. }

(* st is shared with the domains: under lock *)
let lock = Mutex.create ()
let locked f = Mutex.protect lock f
let trace = Sys.getenv_opt "WIZARD_TRACE" <> None
let tr fmt = Printf.ksprintf (fun m -> if trace then (prerr_endline ("wizard: " ^ m); flush stderr)) fmt
let background f = ignore (Domain.spawn (fun () -> try f () with e -> tr "background: %s" (Printexc.to_string e)))

(* {1 The imager's service} *)

let client () =
  (match Mynos.lookup Proto.service with
   | _ -> ()
   | exception Mynos.Error _ ->
     (try ignore (Supervisor.start Proto.service)
      with Ipc.Remote_error (_, m) -> failwith ("the imager's service does not start: " ^ m));
     let rec wait n = match Mynos.lookup Proto.service with
       | _ -> ()
       | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.2; wait (n - 1)
       | exception Mynos.Error _ -> failwith "the imager's service did not register" in
     wait 50);
  Proto.I.connect Proto.service

(* the disks this computer has: not a stick, not a card, not the one MyNOS
   started from (called by the frame, which holds the lock) *)
let look_for_disks () =
  st.disks <- None; st.disks_said <- "Looking for disks...";
  tr "look_for_disks";
  background (fun () ->
      tr "devices: asking";
      match Proto.I.call (client ()) Proto.P.Devices with
      | devs, warn ->
        tr "devices: %d" (List.length devs);
        let own = List.filter_map (fun ((name, sectors, model), (boot, _)) ->
            if Install.internal name && boot = "" then Some (name, sectors, model) else None) devs in
        locked (fun () ->
            st.disks <- Some own;
            st.disks_said <- warn;
            (match st.disk with
             | Some d when not (List.exists (fun (n, _, _) -> n = d) own) -> st.disk <- None
             | _ -> ());
            if st.disk = None then
              match own with [ (n, _, _) ] -> st.disk <- Some n | _ -> ())
      | exception e -> locked (fun () -> st.disks <- Some []; st.disks_said <- reason e))

let size_text sectors =
  let mb = sectors / 2048 in
  if mb >= 10240 then Printf.sprintf "%d GB" (mb / 1024)
  else if mb >= 1024 then Printf.sprintf "%.1f GB" (float mb /. 1024.)
  else Printf.sprintf "%d MB" mb

let disk_text name =
  match st.disks with
  | Some l ->
    (match List.find_opt (fun (n, _, _) -> n = name) l with
     | Some (n, s, m) -> Printf.sprintf "%s (%s, %s)" n m (size_text s)
     | None -> name)
  | None -> name

(* {1 The profile} *)

let on_stick name = Sys.file_exists (Filename.concat Pkgdb.root name)

let firstuser = "/wizard/firstuser" and passwords = "/wizard/users"

external crypt : string -> string -> string = "caml_mynos_crypt"

(* bcrypt, as userd makes it *)
let hash password =
  let letters = "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" in
  let random = In_channel.with_open_bin "/dev/urandom" (fun ic -> really_input_string ic 21) in
  let salt = String.map (fun c -> letters.[Char.code c land 63]) random in
  let h = crypt password ("$2b$10$" ^ salt ^ ".") in
  if String.length h < 50 then failwith "no hash of the password could be made";
  h

(* the packages added: those chosen, and nettools for sshd *)
let wanted () =
  if st.sshd && not (on_stick "nettools") && not (List.mem "nettools" st.packages)
  then st.packages @ [ "nettools" ] else st.packages

let profile () =
  let lines = List.concat [
      [ "# made by the installer's window (imager install)"; "machine pc";
        "name " ^ st.name; "keymap " ^ fst (List.nth layouts st.layout) ];
      (if st.connected && st.card = "wifi" && st.keep_wifi then [ "keep /etc/secrets/wifi.env" ] else []);
      (if st.user <> "" then [ "file " ^ firstuser ^ " /etc/firstuser"; "secret " ^ passwords ^ " /etc/secrets/users" ] else []);
      (match wanted () with [] -> [] | l -> [ "package " ^ String.concat " " l ]);
      (if st.sshd then [ "service on sshd" ] else []) ] in
  String.concat "\n" lines ^ "\n"

(* the job: the profile, and the files it names (made here: the first
   user's name, its password's hash) *)
let job ~hashed ~plan_only target =
  let files = if st.user = "" then [] else
      [ firstuser, st.user ^ "\n";
        passwords, "# Passwords (userd): bcrypt's hashes\n" ^ st.user ^ " " ^ hashed ^ "\n" ] in
  { Engine.path = "the installer's answers"; text = profile ();
    names = List.map (fun (f, _) -> (f, f)) files; contents = files;
    wifi_pass = None; target; source = Engine.Self; plan_only; show_plan = plan_only;
    releases = Engine.releases_default }

(* a job followed to its end: [line] each line, the summary returned *)
let run_job j line =
  let c = client () in
  let n = Proto.I.call c (Proto.P.Start j) in
  let rec go from =
    let lines, state, result = Proto.I.call c (Proto.P.Follow (n, from)) in
    List.iter line lines;
    match state with
    | 0 -> go (from + List.length lines)
    | 1 -> result
    | _ -> failwith result in
  go 0

let hashed = ref ""

let check_plan () =
  match st.disk with
  | None -> ()
  | Some d ->
    st.plan <- Running; st.plan_lines <- []; st.agreed <- false;
    let pw = st.pw in
    background (fun () ->
        let result =
          try
            if !hashed = "" || not (crypt pw !hashed = !hashed) then hashed := hash pw;
            Ok (run_job (locked (fun () -> job ~hashed:!hashed ~plan_only:true d))
                  (fun l -> locked (fun () -> st.plan_lines <- st.plan_lines @ [ l ])))
          with e -> Error (reason e) in
        locked (fun () -> st.plan <- (match result with Ok s -> Done s | Error m -> Failed m)))

(* "writing ahci0: 120 of 512 MB", "reading ahci0 back" *)
let progress_of line =
  match Scanf.sscanf line "writing %_s %d of %d MB" (fun a b -> (a, b)) with
  | a, b when b > 0 -> Some (0.9 *. float a /. float b)
  | _ -> None
  | exception _ ->
    if String.starts_with ~prefix:"reading " line then Some 0.92 else None

let start_install () =
  match st.disk with
  | None -> ()
  | Some d ->
    st.install <- Running; st.lines <- []; st.progress <- 0.;
    let j = job ~hashed:!hashed ~plan_only:false d in
    background (fun () ->
        let result =
          try Ok (run_job j (fun l -> locked (fun () ->
              st.lines <- st.lines @ [ l ];
              Option.iter (fun p -> st.progress <- max st.progress p) (progress_of l))))
          with e -> Error (reason e) in
        locked (fun () ->
            match result with
            | Ok s -> st.install <- Done s; st.progress <- 1.
            | Error m -> st.install <- Failed m))

(* {1 The network} *)

let net_poll () =
  background (fun () ->
      let rec loop w =
        (match w with
         | Some w ->
           (match Wifi.call w Wifi.Status with
            | c, s -> locked (fun () -> st.connected <- c; st.ssid <- s)
            | exception _ -> ())
         | None -> ());
        Mynos.sleep 2.0;
        loop w in
      loop (try let w = Wifi.connect () in locked (fun () -> st.wifi <- true); Some w with _ -> None));
  background (fun () ->
      let rec loop () =
        (match Net.call (Net.connect ()) Net.Interface with
         | card, _ -> locked (fun () -> st.card <- card)
         | exception _ -> ());
        Mynos.sleep 2.0;
        loop () in
      loop ())

let net_work label f =
  if st.net_busy = "" then begin
    st.net_busy <- label; st.net_said <- "";
    background (fun () ->
        let said = try f (Wifi.connect ()) with e -> reason e in
        locked (fun () -> st.net_busy <- ""; st.net_said <- said))
  end

let scan () =
  net_work "Looking for networks..." (fun w ->
      let l = Wifi.call w Wifi.Scan in
      locked (fun () -> st.networks <- l; st.scanned <- true);
      if l = [] then "No networks in range." else "")

let join ssid pass =
  net_work (Printf.sprintf "Connecting to %s..." ssid) (fun w ->
      Wifi.call w (Wifi.Join (ssid, pass));
      locked (fun () -> st.connected <- true; st.ssid <- ssid; st.pass <- ""; st.chosen <- None);
      Printf.sprintf "Connected to %s." ssid)

let online () = st.card <> "" && (st.card <> "wifi" || st.connected)

(* {1 Packages} *)

let fetch_index () =
  st.index_asked <- true; st.index_said <- "Reading the packages' index...";
  background (fun () ->
      match Repo.read_index Profile.published with
      | v ->
        let entries = try Json.to_list (Json.member "packages" v) with _ -> [] in
        let seen = Hashtbl.create 64 in
        let l = List.filter_map (fun e ->
            match Repo.str "name" e with
            | Some n when not (Hashtbl.mem seen n) && not (on_stick n) ->
              Hashtbl.add seen n ();
              Some (n, Option.value (Repo.str "description" e) ~default:"")
            | _ -> None) entries in
        locked (fun () ->
            st.index <- Some (List.sort compare l);
            st.index_said <- if l = [] then "Every package of the index is on this stick already." else "")
      | exception e ->
        locked (fun () -> st.index_asked <- false; st.index_said <- "The packages' index: " ^ reason e))

(* {1 Drawing} *)

let steps = [| "Install MyNOS"; "Keyboard and name"; "Network"; "Your user";
               "Packages and services"; "The disk"; "Summary"; "Installing" |]

(* each step's line under its name: an installer may have a sense of humour *)
let taglines = [| "A new operating system. What could possibly go wrong?";
                  "Every great computer has a name. So will this one.";
                  "The internet is still out there. Let's go find it.";
                  "Somebody has to be in charge. Congratulations.";
                  "An OS with nothing on it is a very quiet screensaver.";
                  "Pick the lucky disk. It is about to have a big day.";
                  "The last moment to be sensible. Nobody will judge.";
                  "Sit back. This is the fun part." |]

(* while it writes, one every few seconds *)
let quips = [| "Teaching the disk a few new words...";
               "Writing an OS in OCaml, one sector at a time.";
               "Reticulating microkernels...";
               "Every window a process of its own. How civilised.";
               "Negotiating with the firmware. It drives a hard bargain.";
               "Adding zero bloat. We checked twice.";
               "Services rehearsing their IPC. Typed, of course.";
               "Still faster than the last update you sat through.";
               "Your old system is now a fond memory.";
               "Almost there. (Installers always say that.)" |]

let red = 0xB03020 and green = 0x2E7D32
let navy = 0x1B3A57 and orange = 0xF29B38 and pale = 0xB8C7D3

(* the 2003 website's Minotaur (gui/make-logo.sh), as the welcome window has it *)
let logo = lazy (try Some (Gfx.load_mask "/share/mynos-logo.pgm") with _ -> None)

(* text in big letters (fontd's face, Uifont); the toolkit's bold where the
   window is drawn at a scale *)
let big ui size x y s colour =
  let g = ui.Gui.g in
  if Gfx.scale_of g = 100 then
    let c = Uifont.cells size in
    Uifont.cell_w c * Uifont.draw_cells ~bold:true c g x y s colour
  else (Gui.label ~colour ~bold:true ui x y s; Gfx.label_width ~bold:true s)

let blink () = int_of_float (Mynos.uptime () *. 2.) mod 2 = 0

let checkbox ui x y w on label =
  let clicked = Gui.list_item ui x y w ~selected:false ((if on then "[x]  " else "[ ]  ") ^ label) in
  if clicked then not on else on

let good_user n = Users.good_name n && n <> "user" && n <> "root"

let password_problem () =
  if st.pw = "" then Some "Choose a password."
  else if String.length st.pw > 72 then Some "A password has 72 characters at most."
  else if String.exists (fun c -> c < ' ') st.pw then Some "No control characters in a password."
  else if st.pw <> st.pw2 then Some "The two passwords differ."
  else None

(* what keeps Next from going on ("": nothing) *)
let blocked () =
  match st.page with
  | 1 -> if Profile.good_name st.name then "" else "A name of letters, digits and -."
  | 2 -> if st.net_busy <> "" then st.net_busy else ""
  | 3 ->
    if not (good_user st.user) then "A user name: small letters and digits, starting with a letter."
    else Option.value (password_problem ()) ~default:""
  | 5 -> if st.disk = None then "Choose the disk." else ""
  | _ -> ""

let enter_page ui p =
  tr "enter %d" p;
  st.page <- p;
  if st.entered <> p then begin
    st.entered <- p;
    ui.Gui.field <- (match p with 1 -> 10 | 3 -> 20 | _ -> -1);
    match p with
    | 2 ->
      let cable = st.card <> "" && st.card <> "wifi" in
      if st.wifi && not st.connected && not st.scanned && not cable then scan ()
    | 4 -> if online () && st.index = None && not st.index_asked then fetch_index ()
    | 5 -> look_for_disks ()
    | 6 -> check_plan ()
    | 7 -> Gui.set_tick (Some 0.2); start_install ()   (* the bar's stripes march *)
    | _ -> ()
  end

(* the imager's lines in a scroll box, each wrapped: their height *)
let lines ui top w l =
  8 + List.fold_left (fun h line -> h + 2 + Gui.paragraph ~colour:Gui.muted ui 24 (top + 4 + h) w line) 0 l

let page_start ui y =
  let w = width - 32 in
  let h = Gui.paragraph ui 16 y w
      "This puts MyNOS on this computer's own disk, so that it starts without the stick. \
       Bold. Possibly visionary. A few questions first (the keyboard, a name, the \
       network, your user, the extras), then you choose the disk and see the whole plan \
       before a single byte is written." in
  let y = y + h + 12 in
  Gui.panel ui 16 y w 72;
  ignore (Gui.paragraph ~colour:red ui 28 (y + 10) (w - 24)
            "The disk you choose is erased whole: everything on it is lost, other systems \
             (Windows, Linux) too. MyNOS takes the disk alone; it does not sit beside \
             another system yet.");
  ignore (Gui.paragraph ~colour:Gui.muted ui 16 (y + 84) w
            "The disk starts as this computer started the stick: by a BIOS (an MBR, as \
             the stick's) or by UEFI (a GPT). A PC with a 64-bit or a 32-bit processor. \
             The stick is not changed.")

let page_keyboard ui y =
  Gui.label ~bold:true ui 16 y "Keyboard";
  List.iteri (fun i (code, label) ->
      if Gui.list_item ui 16 (y + 24 + i * 24) 260 ~selected:(i = st.layout) (label ^ "  (" ^ code ^ ")")
      then begin
        st.layout <- i;
        (try ignore (Console.call (Console.connect ()) (Console.Keymap i)) with _ -> ())
      end) layouts;
  Gui.label ~colour:Gui.muted ui 290 (y + 28) "Changed at once: try it.";
  let y = y + 24 + 24 * List.length layouts + 24 in
  Gui.label ~bold:true ui 16 y "The computer's name";
  st.name <- String.lowercase_ascii (Gui.text_field ui 10 16 (y + 22) 260 st.name);
  ignore (Gui.paragraph ~colour:Gui.muted ui 16 (y + 56) (width - 32)
            "Letters, digits and -: how the other machines of the MyNOS network will call \
             it. Choose well: they talk.")

let page_network ui y =
  let w = width - 32 in
  let cable = st.card <> "" && st.card <> "wifi" in
  if cable then
    ignore (Gui.paragraph ~colour:green ui 16 y w
              (Printf.sprintf "Connected by cable (%s). Nothing to set up: the installed MyNOS \
                               uses the cable too." st.card))
  else if st.connected then begin
    ignore (Gui.paragraph ~colour:green ui 16 y w (Printf.sprintf "Connected to the Wi-Fi network %s." st.ssid));
    st.keep_wifi <- checkbox ui 16 (y + 30) w st.keep_wifi
        "Keep this network on the installed MyNOS (its passphrase, not shown)";
    ignore (Gui.paragraph ~colour:Gui.muted ui 16 (y + 64) w
              "Packages can be added from the network in the next steps.")
  end else if not st.wifi then
    ignore (Gui.paragraph ui 16 y w
              "No network: no cable, and no Wi-Fi that MyNOS drives. Bravely offline, then: \
               MyNOS installs without one, and the packages can be added later (pkg install).")
  else begin
    Gui.label ui 16 y "Choose a Wi-Fi network, or plug in a cable. Or go on without a network.";
    if Gui.button ui (width - 16 - 90) (y - 4) 90 "Scan" then scan ();
    let list_y = y + 28 and list_h = 170 in
    Gui.scroll ui 1 16 list_y w list_h (fun top ->
        List.iteri (fun i (n : Wifi.network) ->
            let selected = st.chosen = Some n.ssid in
            if Gui.list_item ui 16 (top + i * 24) (w - 12) ~selected
                (Printf.sprintf "%s   (%s)" n.ssid (Wifi.security_name n.security))
            then begin
              if st.chosen <> Some n.ssid then st.pass <- "";
              st.chosen <- Some n.ssid; ui.Gui.field <- 12
            end) st.networks;
        24 * List.length st.networks);
    let y = list_y + list_h + 12 in
    match st.chosen with
    | None -> ()
    | Some ssid ->
      let n = List.find_opt (fun (n : Wifi.network) -> n.ssid = ssid) st.networks in
      let open_net = match n with Some { security = Wifi.Open; _ } -> true | _ -> false in
      if not open_net then begin
        Gui.label ui 16 (y + 4) "Passphrase";
        st.pass <- Gui.text_field ~secret:true ui 12 110 y 300 st.pass
      end;
      let enter = ui.Gui.field = 12 && List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys in
      if (Gui.button ui (width - 16 - 110) y 110 "Connect" || enter) && st.net_busy = "" then begin
        if open_net || (String.length st.pass >= 8 && String.length st.pass <= 63) then
          join ssid (if open_net then "" else st.pass)
        else st.net_said <- "A WPA2 passphrase is 8 to 63 characters."
      end
  end;
  let my = height - 92 in
  if st.net_busy <> "" then Gui.label ~colour:Gui.muted ui 16 my st.net_busy
  else if st.net_said <> "" then ignore (Gui.paragraph ui 16 my (width - 32) st.net_said)

let page_user ui y =
  Gui.label ui 16 (y + 8) "Name";
  st.user <- String.lowercase_ascii (Gui.text_field ui 20 150 (y + 4) 240 st.user);
  Gui.label ui 16 (y + 42) "Password";
  st.pw <- Gui.text_field ~secret:true ui 21 150 (y + 38) 240 st.pw;
  Gui.label ui 16 (y + 76) "Once more";
  st.pw2 <- Gui.text_field ~secret:true ui 22 150 (y + 72) 240 st.pw2;
  if List.mem "\t" ui.Gui.keys then
    ui.Gui.field <- (match ui.Gui.field with 20 -> 21 | 21 -> 22 | _ -> 20);
  ignore (Gui.paragraph ~colour:Gui.muted ui 16 (y + 114) (width - 32)
            "The installed MyNOS's first user, its administrator: it logs in with this \
             password, and it is the one asked to restart or turn the computer off. Great \
             power, modest responsibilities.")

let page_packages ui y =
  let w = width - 32 in
  Gui.label ~bold:true ui 16 y "Services";
  st.sshd <- checkbox ui 16 (y + 22) w st.sshd "sshd: log in from other computers (ssh, with the package nettools)";
  let y = y + 56 in
  Gui.label ~bold:true ui 16 y "Packages to add";
  Gui.label ~colour:Gui.muted ui 160 y "(those on this stick come along anyway)";
  (match st.index with
   | None ->
     let said = if st.index_said <> "" then st.index_said
       else if online () then "" else "Without a network: packages can be added later (pkg install)." in
     ignore (Gui.paragraph ~colour:Gui.muted ui 16 (y + 24) w said);
     if online () && not st.index_asked && Gui.button ui 16 (y + 60) 160 "Read the index" then fetch_index ()
   | Some l ->
     if st.index_said <> "" then Gui.label ~colour:Gui.muted ui 16 (y + 24) st.index_said;
     Gui.scroll ui 2 16 (y + 24) w (height - y - 24 - 60) (fun top ->
         List.iteri (fun i (n, d) ->
             let on = List.mem n st.packages in
             let d = if String.length d > 60 then String.sub d 0 57 ^ "..." else d in
             let now = checkbox ui 16 (top + i * 24) (w - 12) on (n ^ (if d = "" then "" else "  " ^ d)) in
             if now <> on then
               st.packages <- (if now then st.packages @ [ n ] else List.filter (( <> ) n) st.packages)) l;
         24 * List.length l))

let page_disk ui y =
  let w = width - 32 in
  Gui.label ~bold:true ui 16 y "Where MyNOS goes";
  if Gui.button ui (width - 16 - 90) (y - 4) 90 "Look again" then look_for_disks ();
  (match st.disks with
   | None -> Gui.label ~colour:Gui.muted ui 16 (y + 28) st.disks_said
   | Some [] ->
     ignore (Gui.paragraph ui 16 (y + 28) w
               ("This computer's own disk is not seen: MyNOS reads SATA disks in AHCI mode and \
                 in IDE mode (the firmware's setup says which), not NVMe yet."
                ^ if st.disks_said <> "" then " " ^ st.disks_said else ""))
   | Some l ->
     List.iteri (fun i (n, s, m) ->
         if Gui.list_item ui 16 (y + 28 + i * 24) w ~selected:(st.disk = Some n)
             (Printf.sprintf "%s   %s, %s" n m (size_text s)) then st.disk <- Some n) l;
     ignore (Gui.paragraph ~colour:red ui 16 (y + 40 + 24 * List.length l) w
               "The disk chosen is erased whole. The stick MyNOS runs from is not among them: \
                it is never written."))

let page_summary ui y =
  let w = width - 32 in
  let layout = snd (List.nth layouts st.layout) in
  let net = if st.card <> "" && st.card <> "wifi" then "the cable"
    else if st.connected && st.keep_wifi then "Wi-Fi " ^ st.ssid ^ ", kept"
    else if st.connected then "Wi-Fi " ^ st.ssid ^ ", not kept" else "none" in
  let rows = [ "Keyboard", layout; "Name", st.name; "Network", net; "User", st.user;
               "Packages", (match wanted () with [] -> "those of the stick" | l -> "those of the stick, and " ^ String.concat ", " l);
               "Services", (if st.sshd then "sshd" else "as on a new MyNOS");
               "Disk", (match st.disk with Some d -> disk_text d | None -> "-") ]
             @ (match Sys.getenv_opt "MYNOS_FIRMWARE" with
                 | Some "pc" -> [ "Starts", "by a BIOS: an MBR, as the stick's" ]
                 | Some "efi" -> [ "Starts", "by UEFI: a GPT" ]
                 | _ -> []) in
  List.iteri (fun i (k, v) ->
      Gui.label ~colour:Gui.muted ui 16 (y + i * 18) k;
      Gui.label ui 110 (y + i * 18) v) rows;
  let y = y + 18 * List.length rows + 10 in
  let box_h = height - y - 120 in
  Gui.scroll ui 3 16 y w box_h (fun top -> lines ui top (w - 24) st.plan_lines);
  let y = y + box_h + 8 in
  match st.plan with
  | Idle | Running -> Gui.label ~colour:Gui.muted ui 16 y "Checking the plan (nothing is written yet: relax)..."
  | Failed m ->
    ignore (Gui.paragraph ~colour:red ui 16 y w ("It cannot be installed there: " ^ m ^ ". Nothing was written."))
  | Done _ ->
    st.agreed <- checkbox ui 16 y w st.agreed
        (Printf.sprintf "Erase everything on %s and install MyNOS there"
           (match st.disk with Some d -> disk_text d | None -> "-"))

(* the bar: blue to the progress, its stripes marching while it works *)
let bar ui x y w h =
  let g = ui.Gui.g in
  Gfx.fill g x y w h 0xDCE3E9;
  let done_w = int_of_float (float w *. st.progress) in
  let colour = match st.install with Done _ -> green | Failed _ -> red | _ -> Gui.accent in
  Gfx.fill g x y done_w h colour;
  if st.install = Running && done_w > 0 then
    Gfx.with_clip x y done_w h (fun () ->
        let phase = int_of_float (Mynos.uptime () *. 24.) mod 16 in
        let rec stripe sx =
          if sx < x + done_w + h then begin
            for k = 0 to 5 do Gfx.line g (sx + k) y (sx + k - h) (y + h - 1) 0x3F85C2 done;
            stripe (sx + 16)
          end in
        stripe (x + phase - 16))

let page_install ui y =
  let w = width - 32 in
  let pct = int_of_float (st.progress *. 100.) in
  let pw = big ui 34 16 (y - 4) (Printf.sprintf "%d%%" pct) Gui.foreground in
  let said = match st.install with
    | Done _ -> "Done. Told you it would work."
    | Failed _ -> "Hm. That was not in the plan."
    | Idle | Running -> quips.(int_of_float (Mynos.uptime () /. 4.) mod Array.length quips) in
  Gui.label ~colour:Gui.muted ui (16 + pw + 20) (y + 12) said;
  bar ui 16 (y + 44) w 16;
  let y = y + 72 in
  let box_h = height - y - 110 in
  Gui.scroll_to_end ui 4;
  Gui.scroll ui 4 16 y w box_h (fun top -> lines ui top (w - 24) st.lines);
  let y = y + box_h + 8 in
  match st.install with
  | Idle | Running ->
    Gui.label ~colour:Gui.muted ui 16 y "Installing: leave the stick in and the computer on (a few minutes)."
  | Failed m -> ignore (Gui.paragraph ~colour:red ui 16 y w ("The install failed: " ^ m))
  | Done _ ->
    ignore (Gui.paragraph ~colour:green ui 16 y w
              "MyNOS is installed. Take the stick out, then restart: the computer starts MyNOS \
               from its disk, and asks nothing more. Welcome to the future (limited edition).")

(* the banner: navy (its first row and left edge plain: tests/imager/wizard.sh
   finds the window by them), the Minotaur peeking in, the step's name big,
   its line, and dots for the steps; the first page's is tall, the whole
   Minotaur in it. Its height. *)
let banner ui =
  let g = ui.Gui.g in
  let n = Array.length steps - 1 in
  let h = if st.page = 0 then 136 else 64 in
  Gfx.fill g 0 0 width h navy;
  (match Lazy.force logo with
   | Some m ->
     Gfx.with_clip 4 2 (width - 4) (h - 2) (fun () ->
         Gfx.draw_mask ~opacity:(if st.page = 0 then 90 else 46) g (width - 180) 12 m 0xE8EEF2)
   | None -> ());
  let title, line = match st.page, st.install with
    | 7, Done _ -> "Installed!", "You now run an OS almost nobody else does. Very exclusive."
    | 7, Failed _ -> "Well, that did not work", "Even the future has bad days."
    | p, _ -> steps.(p), taglines.(p) in
  if st.page = 0 then begin
    Gfx.fill g 16 30 6 52 orange;
    let tw = big ui 34 36 24 title 0xFFFFFF in
    if blink () then Gfx.fill g (36 + tw + 4) 30 14 34 orange;
    ignore (Gfx.text g 36 66 line pale);
    ignore (Gfx.text g 36 88 "An operating system in OCaml, on a microkernel." 0x8FA6BA);
    ignore (Gfx.text g 36 106 "On your own disk. On purpose." 0x8FA6BA)
  end else begin
    ignore (big ui 22 16 6 title 0xFFFFFF);
    ignore (Gfx.text g 16 40 line pale);
    let finished = match st.install with Done _ -> true | _ -> false in
    for i = 1 to n do
      let x = width - 16 - (n - i + 1) * 14 in
      if i < st.page || finished then Gfx.fill g x 14 8 8 orange
      else if i = st.page then Gfx.fill g (x - 1) 13 10 10 0xFFFFFF
      else Gfx.rect g x 14 8 8 0x5A7A96
    done;
    let s = if finished then "all done" else Printf.sprintf "step %d of %d" st.page n in
    ignore (Gfx.text g (width - 16 - Gfx.char_w * Gfx.cells s) 30 s 0x8FA6BA)
  end;
  Gfx.fill g 0 h width 3 0x2A5378;
  Gfx.fill g 0 h (width * st.page / n) 3 orange;
  h

let frame ui () =
  locked (fun () ->
      let y = banner ui + 16 in
      (match st.page with
       | 0 -> page_start ui y
       | 1 -> page_keyboard ui y
       | 2 -> page_network ui y
       | 3 -> page_user ui y
       | 4 -> page_packages ui y
       | 5 -> page_disk ui y
       | 6 -> page_summary ui y
       | _ -> page_install ui y);
      (* Back and Next *)
      let by = height - 42 in
      let why = blocked () in
      if why <> "" && st.page <> 2 then Gui.label ~colour:Gui.muted ui 16 (by - 24) why;
      let installing = st.page = 7 in
      if st.page > 0 && not installing && Gui.button ui 16 by 100 "Back" then enter_page ui (st.page - 1);
      if installing then begin
        match st.install with
        | Done _ ->
          if Gui.button ui (width - 16 - 120) by 120 "Restart" then Gui.spawn ~args:[ "-r" ] "/bin/turnoff.byte";
          if Gui.button ui (width - 16 - 120 - 8 - 100) by 100 "Close" then raise Gui.Quit
        | Failed _ -> if Gui.button ui 16 by 100 "Back" then enter_page ui 6
        | Idle | Running -> ()
      end else if st.page = 6 then begin
        let ready = (match st.plan with Done _ -> true | _ -> false) && st.agreed in
        if Gui.button ui (width - 16 - 150) by 150 (if ready then "Erase and install" else "Install") && ready then
          enter_page ui 7
      end else if Gui.button ui (width - 16 - 100) by 100 (if st.page = 0 then "Start" else "Next") && why = "" then
        enter_page ui (st.page + 1))

let main () =
  if Engine.kind_of_arch () <> "pc" then begin
    prerr_endline "imager install: MyNOS is installed on a PC's own disk only (a Raspberry Pi starts from its card)";
    exit 1
  end;
  st.layout <- (try
                  let l = Console.call (Console.connect ()) (Console.Keymap (-1)) in
                  if l >= 0 && l < List.length layouts then l else 0
                with _ -> 0);
  (try
     let n = String.trim (In_channel.with_open_bin "/etc/ipc/name" In_channel.input_all) in
     if Profile.good_name n then st.name <- n
   with Sys_error _ -> ());
  net_poll ();
  Gui.run ~title:"Install MyNOS" ~tick:0.5 width height () frame
