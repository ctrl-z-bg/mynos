(* The MyNOS network's window (mynos-o6qh.6): `net window`, or the
   Applications window (nettools's RUN). Outside a network: a code (and
   the hub's address, if it is not on the local network) and Join. In
   one: this machine (its name, its address, wg0 up or down), the hub
   (its endpoint, the last handshake, what went each way), the members,
   each pinged every 5 s (online and its round trip, or silent); Invite
   (a code, shown large), Refresh (the members, from the hub), Turn off
   and Turn on (wg0 down and up again: still a member), Leave. What takes
   seconds (joining, a call to the hub) runs in a domain of its own; the
   state is read every 2 s, in a domain too. Net_main does the work, as
   the command does. *)

let width = 500
let height = 660

type member = { m_name : string; m_addr : string; mutable rtt : int option; mutable asked : bool }

type state = {
  mutable joined : bool;
  mutable name : string;
  mutable address : string;
  mutable up : bool;
  mutable endpoint : string;
  mutable handshake : int option;     (* seconds ago *)
  mutable transfer : string;
  mutable members : member list;
  mutable code : string;
  mutable hub : string;
  mutable invite : string;            (* the last code given ("" none) *)
  mutable confirm_leave : bool;
  mutable busy : string;
  mutable message : string;
  mutable failed : bool;
  (* remote IPC (mynos-o6qh.7) *)
  mutable selected : string;          (* a member chosen ("" none) *)
  mutable services : (string * string * string) list;   (* its exports, asked *)
  mutable services_of : string;
  mutable files_shared : bool;        (* /etc/ipc/exports has the disk *)
  mutable screen_shared : bool;       (* and display *)
  mutable ipcd_up : bool;
  mutable imported : string list;     (* the proxy names here (MACHINE/SERVICE) *)
}

let st = {
  joined = false; name = ""; address = ""; up = false; endpoint = ""; handshake = None;
  transfer = ""; members = []; code = ""; hub = ""; invite = ""; confirm_leave = false;
  busy = ""; message = ""; failed = false;
  selected = ""; services = []; services_of = ""; files_shared = false; screen_shared = false;
  ipcd_up = false; imported = [] }

let lock = Mutex.create ()
let locked f = Mutex.lock lock; Fun.protect ~finally:(fun () -> Mutex.unlock lock) f

let reason = function
  | Failure m -> m
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error _ -> "the network service (netd) is not answering"
  | e -> Printexc.to_string e

let start label f =
  if st.busy = "" then begin
    st.busy <- label;
    st.message <- "";
    ignore (Domain.spawn (fun () ->
        let result = try Ok (f ()) with e -> Error (reason e) in
        locked (fun () ->
            st.busy <- "";
            match result with
            | Ok m -> st.message <- m; st.failed <- false
            | Error m -> st.message <- m; st.failed <- true)))
  end

(* what wg show says: the hub's endpoint, the last handshake, the transfer *)
let read_show s =
  let lines = String.split_on_char '\n' s |> List.map String.trim in
  let after prefix =
    List.find_map (fun l ->
        let n = String.length prefix in
        if String.length l > n && String.sub l 0 n = prefix
        then Some (String.sub l n (String.length l - n)) else None) lines in
  let handshake = match after "latest handshake: " with
    | Some v -> (try Scanf.sscanf v "%d second" (fun n -> Some n) with _ -> None)
    | None -> None in
  (match after "endpoint: " with Some e -> e | None -> ""),
  handshake,
  (match after "transfer: " with Some t -> t | None -> "")

let set_members l =
  let old = st.members in
  st.members <- List.map (fun (n, a) ->
      match List.find_opt (fun m -> m.m_addr = a) old with
      | Some m when m.m_name = n -> m
      | _ -> { m_name = n; m_addr = a; rtt = None; asked = false }) l

(* {1 remote IPC: what this machine shares, what the others export} *)

let exports_file = Filename.concat Ipc_disc.dir "exports"
let export_lines () = Net_main.read_lines exports_file |> List.filter (fun l -> String.trim l <> "")
let shares service = List.exists (fun l -> match Ipc_disc.words l with s :: _ -> s = service | [] -> false)
    (export_lines ())

(* this program, to start ipcd and sshd with: the package's, else the one
   running *)
let nettools () =
  if Sys.file_exists "/usr/local/bin/nettools.byte" then "/usr/local/bin/nettools.byte" else Sys.argv.(0)

let ipcd_running () = try ignore (Mynos.lookup "ipc"); true with _ -> false

(* ipcd started, if it is not running: what a member shares is asked
   through it, and an import is its *)
(* a daemon of this package, started by init (supervisor/1: restarted if it
   ends, its output kept by logd; doc/decisions/service-management.md),
   or by hand where init does not know it (a MyNOS before 2.1) *)
let by_init name =
  match Supervisor.start name with
  | _ -> ()
  | exception _ -> Gui.spawn ~args:[ name ] (nettools ())

let start_ipcd () =
  if not (ipcd_running ()) then begin
    by_init "ipcd";
    let rec wait n = if n > 0 && not (ipcd_running ()) then (Mynos.sleep 0.5; wait (n - 1)) in
    wait 20
  end

(* sshd, which the others' ipcd log in to: only when this machine shares
   something (mynos-113n: started on a member's click, with nothing
   exported it said "nobody may log in" in the Terminal) *)
let sshd_running () =
  match Net_io.connect "127.0.0.1" 22 with
  | s -> (try Net_io.call (Net.Close s) with _ -> ()); true
  | exception _ -> false

let start_sshd () = if not (sshd_running ()) then by_init "sshd"

(* the service that has the disk: fatfs, or ext2 *)
let the_disk () =
  match Mount.call (Mount.Resolve "/mnt/disk0") with
  | "ext2", _, _ -> "ext2"
  | _ | exception _ -> "fatfs"

let share service mode on =
  start (if on then "Sharing..." else "Sharing no more...") (fun () ->
      let others = List.filter (fun l -> match Ipc_disc.words l with s :: _ -> s <> service | [] -> true)
          (export_lines ()) in
      let lines = if on then others @ [ service ^ " " ^ mode ] else others in
      if not (Sys.file_exists Ipc_disc.dir) then Sys.mkdir Ipc_disc.dir 0o755;
      Out_channel.with_open_bin exports_file (fun oc ->
          List.iter (fun l -> output_string oc (l ^ "\n")) lines);
      if on then begin
        start_sshd (); start_ipcd ();
        (* what is shared is reached after a reboot too: both at boot *)
        List.iter (fun n -> try ignore (Supervisor.on n) with _ -> ()) [ "sshd"; "ipcd" ]
      end;
      match service, on with
      | ("fatfs" | "ext2"), true -> "The files of /home/user shared, read-only, with the network's members."
      | "display", true -> "The screen shared: the members may open their windows on it."
      | _ -> "Shared no more.")

let ipc () = Ipcd.I.connect "ipc"

let show_services name =
  start ("Asking " ^ name ^ " what it shares...") (fun () ->
      start_ipcd ();
      let l = Ipcd.I.call (ipc ()) (Ipcd.List name) in
      locked (fun () -> st.services <- l; st.services_of <- name);
      if l = [] then name ^ " shares nothing (its /etc/ipc/exports is empty)." else "")

let import name service =
  start (Printf.sprintf "Importing %s/%s..." name service) (fun () ->
      let proxy = Ipcd.I.call (ipc ()) (Ipcd.Import (name, service)) in
      locked (fun () -> if not (List.mem proxy st.imported) then st.imported <- proxy :: st.imported);
      match service with
      | "display" -> Printf.sprintf "%s is a service here: a program started with \
                                     MYNOS_DISPLAY=%s opens its windows on %s's screen." proxy proxy name
      | _ -> Printf.sprintf "%s is a service here: the programs reach it as they reach \
                             their own (the Services window lists it)." proxy)

(* an import taken back (mynos-txii) *)
let unimport name service =
  start (Printf.sprintf "Taking %s/%s back..." name service) (fun () ->
      Ipcd.I.call (ipc ()) (Ipcd.Unimport (name, service));
      locked (fun () -> st.imported <- List.filter (( <> ) (name ^ "/" ^ service)) st.imported);
      Printf.sprintf "%s/%s is not a service here any more." name service)

(* the state, every 2 s; the members pinged every 5 s *)
let poll () =
  ignore (Domain.spawn (fun () ->
      let rec loop () =
        let joined = Net_main.joined () in
        let show = try Net.call (Net.connect ()) Net.Wg_show with _ -> "" in
        let endpoint, handshake, transfer = read_show show in
        let address = if joined then Net_main.conf_value "address" else "" in
        let members = if joined then Net_main.local_members () else [] in
        let files = shares (the_disk ()) and screen = shares "display" and ipcd = ipcd_running () in
        let imported = if ipcd then
            (try List.map (fun (n, _, _) -> n) (Ipcd.I.call (Ipcd.I.connect "ipc") Ipcd.Imports)
             with _ -> [])
          else [] in
        locked (fun () ->
            st.joined <- joined;
            st.address <- address;
            st.up <- show <> "";
            st.endpoint <- endpoint;
            st.handshake <- handshake;
            st.transfer <- transfer;
            st.files_shared <- files; st.screen_shared <- screen; st.ipcd_up <- ipcd;
            st.imported <- imported;
            set_members members);
        Mynos.sleep 2.0;
        loop () in
      loop ()));
  ignore (Domain.spawn (fun () ->
      let rec loop () =
        let targets = locked (fun () ->
            if st.up then List.filter (fun m -> m.m_name <> st.name) st.members else []) in
        List.iter (fun m ->
            let r = try Some (Net.call (Net.connect ()) (Net.Ping (m.m_addr, 1500))) with _ -> None in
            locked (fun () -> m.rtt <- r; m.asked <- true)) targets;
        Mynos.sleep 5.0;
        loop () in
      loop ()))

let join () =
  let code = String.trim st.code and hub = String.trim st.hub in
  start "Joining..." (fun () ->
      let name, address = Net_main.join code (if hub = "" then None else Some hub) in
      locked (fun () -> st.code <- ""; st.name <- name);
      Printf.sprintf "In the network as %s (%s). The others reach it as %s.mynos." name address name)

let invite () =
  start "Asking the hub for a code..." (fun () ->
      let c = Net_main.invite () in
      locked (fun () -> st.invite <- c);
      "")

let refresh () =
  start "Asking the hub for the members..." (fun () ->
      let ms = Net_main.members () in
      locked (fun () -> set_members ms);
      Printf.sprintf "%d machines in the network." (List.length ms))

let power on =
  start (if on then "Bringing wg0 up..." else "Taking wg0 down...") (fun () ->
      if on then
        Net.call (Net.connect ()) (Net.Wg_up (In_channel.with_open_bin Net_main.conf_file In_channel.input_all))
      else Net.call (Net.connect ()) Net.Wg_down;
      if on then "wg0 is up." else "wg0 is down: still a member; Turn on brings it back.")

let leave () =
  start "Leaving..." (fun () ->
      let w = Net_main.leave () in
      locked (fun () -> st.invite <- ""; st.members <- []);
      match w with Some w -> w | None -> "Out of the network.")

let dot g x y c = Gfx.fill g x y 8 8 c
let green = 0x3FA45A and amber = 0xE8B04A and red = 0xE06C6C

let frame ui () =
  let g = ui.Gui.g in
  Mutex.lock lock;
  Fun.protect ~finally:(fun () -> Mutex.unlock lock) (fun () ->
      Gui.label ~bold:true ui 16 14 "MyNOS network";
      if not st.joined then begin
        let h = Gui.paragraph ~colour:Gui.muted ui 16 44 (width - 32)
            "This machine is not in a MyNOS network. Ask a member (net invite) or the \
             hub (mynos-hubd invite) for a code: it works once, for 10 minutes. The hub \
             is found on the local network; in QEMU, or from elsewhere, give its address \
             too." in
        let y = 44 + h + 16 in
        Gui.label ui 16 (y + 4) "Code";
        if ui.Gui.field < 0 then ui.Gui.field <- 1;
        st.code <- Gui.text_field ui 1 120 y (width - 136) st.code;
        Gui.label ui 16 (y + 40) "Hub address";
        st.hub <- Gui.text_field ui 2 120 (y + 36) (width - 136) st.hub;
        Gui.label ~colour:Gui.muted ui 120 (y + 64) "(empty: looked for on this network)";
        let enter = ui.Gui.field = 1 && List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys in
        if (Gui.button ui 16 (y + 92) 120 "Join" || enter) && st.busy = "" then join ()
      end else begin
        (* this machine *)
        let c = if not st.up then red
          else match st.handshake with Some s when s < 180 -> green | _ -> amber in
        dot g 16 46 c;
        Gui.label ui 32 40
          (Printf.sprintf "%s, %s%s" (if st.name = "" then "this machine" else st.name) st.address
             (if st.up then "" else " (wg0 down)"));
        Gui.label ~colour:Gui.muted ui 32 62
          (if not st.up then "Not connected: Turn on brings wg0 up again."
           else match st.handshake with
             | Some s -> Printf.sprintf "Hub %s, last handshake %d s ago" st.endpoint s
             | None -> Printf.sprintf "Hub %s, no handshake yet" st.endpoint);
        if st.transfer <> "" then Gui.label ~colour:Gui.muted ui 32 82 st.transfer;
        (* the buttons *)
        if Gui.button ui 16 108 100 "Invite" && st.busy = "" then invite ();
        if Gui.button ui 124 108 100 "Refresh" && st.busy = "" then refresh ();
        if Gui.button ui 232 108 110 (if st.up then "Turn off" else "Turn on") && st.busy = "" then
          power (not st.up);
        if Gui.button ui (width - 16 - 100) 108 100 "Leave" && st.busy = "" then
          st.confirm_leave <- true;
        let y = 146 in
        if st.confirm_leave then begin
          ignore (Gui.paragraph ui 16 y (width - 32)
                    "Leave the network? The hub forgets this machine; joining again needs a \
                     new code.");
          if Gui.button ui 16 (y + 40) 120 "Leave it" then (st.confirm_leave <- false; leave ());
          if Gui.button ui 144 (y + 40) 100 "Cancel" then st.confirm_leave <- false
        end else if st.invite <> "" then begin
          Gui.label ~colour:Gui.muted ui 16 y "A code for another machine (once, 10 minutes):";
          Gui.label ~bold:true ui 16 (y + 22) st.invite;
          Gui.label ~colour:Gui.muted ui 16 (y + 44) ("There: net join " ^ st.invite);
          if Gui.button ui (width - 16 - 80) (y + 18) 80 "Hide" then st.invite <- ""
        end;
        (* the members: a click chooses one, for its services *)
        let ly = 220 and lh = 150 in
        Gui.label ~colour:Gui.muted ui 16 ly "Members (a click: what it shares)";
        Gui.scroll ui 3 16 (ly + 20) (width - 32) lh (fun top ->
            List.iteri (fun i m ->
                let y = top + i * 24 in
                let me = m.m_name = st.name || m.m_addr = (match String.index_opt st.address '/' with
                    | Some j -> String.sub st.address 0 j | None -> st.address) in
                let colour, what =
                  if me then green, "this machine"
                  else if not st.up then Gui.muted, ""
                  else match m.rtt, m.asked with
                    | Some ms, _ -> green, Printf.sprintf "%d ms" ms
                    | None, true -> red, "silent"
                    | None, false -> Gui.muted, "..." in
                let selected = st.selected = m.m_name in
                if Gui.list_item ui 16 y (width - 32 - 12) ~selected "" && not me && m.m_name <> "hub"
                   && st.busy = "" then begin
                  st.selected <- m.m_name;
                  show_services m.m_name
                end;
                let fg = if selected then 0xFFFFFF else Gui.foreground in
                let mg = if selected then 0xFFFFFF else Gui.muted in
                dot g 20 (y + 7) colour;
                Gui.label ~colour:fg ui 36 (y + 2) (m.m_name ^ ".mynos");
                Gui.label ~colour:mg ui 220 (y + 2) m.m_addr;
                Gui.label ~colour:mg ui 340 (y + 2) what)
              st.members;
            24 * List.length st.members);
        (* what this machine shares *)
        let sy = ly + 20 + lh + 14 in
        Gui.label ~colour:Gui.muted ui 16 (sy + 4) "This machine shares";
        if Gui.button ui 180 sy 150 (if st.files_shared then "Files: shared" else "Share files")
           && st.busy = "" then share (the_disk ()) "read-only" (not st.files_shared);
        if Gui.button ui 338 sy 146 (if st.screen_shared then "Screen: shared" else "Share screen")
           && st.busy = "" then share "display" "windows" (not st.screen_shared);
        (* the member chosen: its services, Import (Remove when imported) *)
        let vy = sy + 40 in
        if st.services_of <> "" && st.services_of = st.selected then begin
          Gui.label ~bold:true ui 16 vy (st.services_of ^ " shares");
          List.iteri (fun i (svc, mode, _) ->
              let y = vy + 24 + i * 30 in
              Gui.label ui 32 (y + 4) svc;
              Gui.label ~colour:Gui.muted ui 160 (y + 4) mode;
              let here = List.mem (st.services_of ^ "/" ^ svc) st.imported in
              if Gui.button ui (width - 16 - 100) y 100 (if here then "Remove" else "Import")
                 && st.busy = "" then
                (if here then unimport else import) st.services_of svc)
            st.services
        end else if st.selected = "" then
          Gui.label ~colour:Gui.muted ui 16 vy
            (if st.ipcd_up then "Choose a member to see what it shares."
             else "Choose a member to see what it shares (ipcd starts).")
      end;
      let my = height - 44 in
      if st.busy <> "" then Gui.label ~colour:Gui.muted ui 16 my st.busy
      else if st.message <> "" then
        ignore (Gui.paragraph ~colour:(if st.failed then 0xC0392B else 0x2E7D32) ui 16 my
                  (width - 32) st.message))

let main () =
  st.name <- (try String.lowercase_ascii (Ipcd.my_name ()) with _ -> "");
  poll ();
  Gui.run ~title:"MyNOS network" ~tick:1.0 width height () frame

let () = Net_main.window := main
