(* Files' Network place (mynos-iydl.7): the machines on the local network
   that share files over SMB (Netbrowse: mDNS and NetBIOS), a machine's
   shares (the SMB client of services/smb, linked here), and a share
   opened: smbfs started, mounted at /net/NAME, entered. A login is asked
   when the machine wants one; kept, if the user says so, in
   /etc/secrets/smb/NAME (secretsd gives that folder to Files and smbfs
   alone). The network is used by a domain of its own: the window answers
   meanwhile. *)

open Smb_client

type login = { mutable user : string; mutable password : string; mutable remember : bool }

type host_view = {
  host : Netbrowse.host;
  mutable shares : share list option;        (* None: being asked *)
  mutable dialect : string;
  mutable guest : bool;
  mutable error : string;                    (* "" none *)
  mutable login : login option;              (* Some: the machine wants one, asked *)
  mutable creds : Ntlm.creds;                (* those that worked *)
  mutable pending : share option;            (* to open once logged in *)
}

type t = {
  mutable hosts : Netbrowse.host list option;  (* None: looking *)
  mutable address : string;                    (* typed: a machine by its address *)
  mutable at : host_view option;
  mutable opening : (string * float) option;  (* the folder awaited (/net/NAME), since when *)
  mutable message : string;
}

let st = { hosts = None; address = ""; at = None; opening = None; message = "" }
let lock = Mutex.create ()
let locked f = Mutex.protect lock f

let in_background f = ignore (Domain.spawn (fun () -> try f () with _ -> ()))

let look () =
  locked (fun () -> st.hosts <- None; st.at <- None; st.message <- "");
  in_background (fun () ->
      let hs = try Netbrowse.smb_hosts () with _ -> [] in
      locked (fun () -> st.hosts <- Some hs))

(* ---- logins kept ---- *)

let kept_dir = "/etc/secrets/smb"
let kept_file name =
  Filename.concat kept_dir (String.map (fun c -> match c with ':' | '/' | '\\' -> '-' | c -> c) (String.lowercase_ascii name))

let kept name =
  match In_channel.with_open_bin (kept_file name) In_channel.input_all with
  | exception Sys_error _ -> None
  | s -> (match String.split_on_char '\n' s with
      | u :: p :: _ when u <> "" -> Some { Ntlm.user = u; domain = ""; password = p }
      | _ -> None)

let keep name (c : Ntlm.creds) =
  (try if not (Sys.file_exists kept_dir) then Sys.mkdir kept_dir 0o700 with Sys_error _ -> ());
  try Save.file (kept_file name) (fun oc -> Printf.fprintf oc "%s\n%s\n" c.user c.password); true
  with Sys_error _ -> false

(* ---- a machine's shares ---- *)

let wants_login = function
  | 0xC000006Dl | 0xC0000022l | 0xC000006El | 0xC0000072l | 0xC0000064l | 0xC000015Bl -> true
  | _ -> false

(* (set below: a share opened, once logged in) *)
let open_later : (host_view -> share -> unit) ref = ref (fun _ _ -> ())

let ask_shares hv (c : Ntlm.creds) ~remember =
  locked (fun () -> hv.shares <- None; hv.error <- "");
  in_background (fun () ->
      let h = hv.host in
      match Smbconnect.login ~connect:(fun () -> Smb_net.transport h.address h.port) ~server:h.address c with
      | s ->
        let shares = try s.shares () with _ -> [] in
        s.logoff ();
        let kept_ok = if remember && c.user <> "" then keep h.name c else true in
        locked (fun () ->
            hv.shares <- Some (List.filter (fun sh -> not sh.hidden && sh.kind = 0) shares);
            hv.dialect <- s.dialect; hv.guest <- s.guest; hv.creds <- c; hv.login <- None;
            if not kept_ok then hv.error <- "The login could not be kept (/etc/secrets/smb).");
        (match locked (fun () -> let p = hv.pending in hv.pending <- None; p) with
         | Some sh -> !open_later hv sh
         | None -> ())
      | exception Error (status, _) when wants_login status ->
        locked (fun () ->
            hv.shares <- Some [];
            hv.login <- Some { user = (match hv.login with Some l -> l.user | None -> c.user); password = ""; remember = true };
            if c.user <> "" then hv.error <- "The user or the password is wrong.")
      | exception e ->
        locked (fun () ->
            hv.shares <- Some [];
            hv.error <- (match e with
                | Closed -> h.name ^ " closed the connection."
                | Error (s, _) -> status_name s
                | Ipc.Remote_error (_, m) -> m
                | e -> Printexc.to_string e)))

let choose_host h =
  let hv = { host = h; shares = None; dialect = ""; guest = false; error = ""; login = None;
             creds = Ntlm.anonymous; pending = None } in
  locked (fun () -> st.at <- Some hv);
  ask_shares hv (Option.value ~default:Ntlm.anonymous (kept h.name)) ~remember:false

let submit_login hv =
  match hv.login with
  | Some l when l.user <> "" ->
    ask_shares hv { Ntlm.user = l.user; domain = ""; password = l.password } ~remember:l.remember
  | _ -> ()

(* ---- a share opened ---- *)

let mount_name (h : Netbrowse.host) share =
  String.map (fun c -> match c with
      | 'a' .. 'z' | '0' .. '9' | '.' | '_' | '-' -> c
      | 'A' .. 'Z' -> Char.lowercase_ascii c
      | _ -> '-') (h.name ^ "-" ^ share)

let mounted path = List.exists (fun (e : Mount.entry) -> e.path = path) (try Mount.call Mount.List with _ -> [])

let start_smbfs hv share name path =
  let c = hv.creds in
  let env = Array.append
      (Array.of_list (List.filter (fun kv -> not (String.starts_with ~prefix:"MYNOS_SMB_PASSWORD=" kv))
                        (Array.to_list (Mynos.environment ()))))
      (if c.user = "" then [||] else [| "MYNOS_SMB_PASSWORD=" ^ c.password |]) in
  let args = [ "ocamlrun"; "/bin/smbfs.byte" ] @ (if c.user = "" then [] else [ "-U"; c.user ])
             @ [ "//" ^ hv.host.address ^ (if hv.host.port = 445 then "" else ":" ^ string_of_int hv.host.port)
                 ^ "/" ^ share.share; name ] in
  match Mynos.spawn ~env "ocamlrun" (Array.of_list args) with
  | _ -> locked (fun () -> st.opening <- Some (path, Mynos.uptime ()))
  | exception e -> locked (fun () -> st.message <- "smbfs did not start: " ^ Printexc.to_string e)

(* the folder to go to: at once if mounted; else the share tried with the
   login there is (a login asked if it is refused), smbfs started, and the
   folder awaited (arrived) *)
let open_share hv share =
  let name = mount_name hv.host share.share in
  let path = "/net/" ^ name in
  if mounted path then Some path
  else begin
    locked (fun () -> st.message <- "Opening " ^ share.share ^ "..."; st.opening <- Some ("", Mynos.uptime ()));
    in_background (fun () ->
        let h = hv.host in
        match Smbconnect.login ~connect:(fun () -> Smb_net.transport h.address h.port) ~server:h.address hv.creds with
        | s ->
          (match s.connect share.share with
           | t -> t.disconnect (); s.logoff (); start_smbfs hv share name path
           | exception Error (status, _) when wants_login status ->
             s.logoff ();
             locked (fun () ->
                 st.opening <- None; st.message <- "";
                 hv.pending <- Some share;
                 hv.error <- (if hv.creds.user = "" || hv.guest then share.share ^ " wants a login" else "access denied to " ^ share.share);
                 hv.login <- Some { user = hv.creds.user; password = ""; remember = true })
           | exception e ->
             s.logoff ();
             locked (fun () -> st.opening <- None;
                      st.message <- share.share ^ ": " ^ (match e with Error (s, _) -> status_name s | e -> Printexc.to_string e)))
        | exception e ->
          locked (fun () -> st.opening <- None;
                   st.message <- (match e with Error (s, _) -> status_name s | Closed -> "the connection ended" | e -> Printexc.to_string e)));
    None
  end

let () = open_later := (fun hv sh -> ignore (open_share hv sh))

(* each frame: the folder awaited, if it is there now *)
let arrived () =
  match locked (fun () -> st.opening) with
  | Some (path, _) when path <> "" && mounted path ->
    locked (fun () -> st.opening <- None; st.message <- ""); Some path
  | Some (_, since) when Mynos.uptime () -. since > 20. ->
    locked (fun () -> st.opening <- None; st.message <- "The share did not open (smbfs: see the log).");
    None
  | _ -> None

let busy () = locked (fun () ->
    st.hosts = None || st.opening <> None
    || (match st.at with Some hv -> hv.shares = None | None -> false))

(* ---- drawn in Files' list ---- *)

let row = 22

(* the list: the machines, or a machine's shares; what was clicked *)
let draw ui ~x ~y ~w ~h =
  let g = ui.Gui.g in
  let clicked = ref None in
  let head label = Gfx.fill g x y w row 0xDFE6EC; ignore (Gfx.text ~bold:true g (x + 8) (y + 3) label Gui.foreground) in
  let hosts, at = locked (fun () -> (st.hosts, st.at)) in
  let rows, empty = match at with
    | None ->
      head "   Machine                     Address           Found by";
      (match hosts with
       | None -> ([], "(looking at the network...)")
       | Some hs -> (List.map (fun (hh : Netbrowse.host) ->
           (`Host hh, Printf.sprintf "%-28s %-17s %s" hh.name hh.address (String.concat ", " hh.via))) hs,
                     "(no machine sharing files answered)"))
    | Some hv ->
      head (Printf.sprintf "   %s: its shared folders" hv.host.name);
      (match hv.shares with
       | None -> ([], "(asking " ^ hv.host.name ^ "...)")
       | Some l -> (List.map (fun sh -> (`Share sh, Printf.sprintf "%-28s %s" sh.share sh.comment)) l,
                    if hv.login <> None then "(" ^ hv.host.name ^ " wants a login: below)"
                    else if hv.error <> "" then "(" ^ hv.error ^ ")" else "(no shared folder)")) in
  let box_y = y + row and box_h = h - row in
  Gui.scroll ui 1 x box_y w box_h (fun top ->
      List.iteri (fun i (what, label) ->
          let ry = top + i * row in
          if ry > box_y - row && ry < box_y + box_h then begin
            let over = Gui.hovered ui (x + 1) ry (w - 13) row in
            if over then Gfx.fill g (x + 1) ry (w - 13) row 0xDCE6EF;
            ignore (Gfx.text ~max:((w - 40) / 8) g (x + 31) (ry + 3) label Gui.foreground);
            let px, py = ui.Gui.press in
            if ui.Gui.clicked && over && px >= x && py >= ry && py < ry + row then clicked := Some what
          end) rows;
      if rows = [] then ignore (Gfx.text g (x + 8) (top + 4) empty Gui.muted);
      row * List.length rows + 4);
  !clicked

(* the bottom: the login asked, or what is shown *)
let draw_bottom ui ~x ~y ~cells =
  let at = locked (fun () -> st.at) and msg = locked (fun () -> st.message) in
  match at with
  | Some ({ login = Some l; _ } as hv) ->
    ignore (Gui.text ~bold:true ~max:cells ui x (y + 10)
              (Printf.sprintf "Log in to %s (%s)" hv.host.name (if hv.error <> "" then hv.error else "its account")) Gui.foreground);
    ignore (Gui.text ui x (y + 38) "User" Gui.muted);
    l.user <- Gui.text_field ui 7 (x + 44) (y + 34) 150 l.user;
    ignore (Gui.text ui (x + 206) (y + 38) "Password" Gui.muted);
    l.password <- Gui.text_field ~secret:true ui 8 (x + 280) (y + 34) 150 l.password;
    if ui.Gui.field <> 7 && ui.Gui.field <> 8 then ui.Gui.field <- (if l.user = "" then 7 else 8);
    if Gui.button ui (x + 440) (y + 32) 120 (if l.remember then "Keep it: yes" else "Keep it: no") then
      l.remember <- not l.remember;
    let enter = List.mem "\r" ui.Gui.keys || List.mem "\n" ui.Gui.keys in
    if (Gui.button ui (x + 566) (y + 32) 60 "OK" || enter) && l.user <> "" then (ui.Gui.field <- -1; submit_login hv);
    true
  | Some hv ->
    let what =
      if hv.shares = None then "Asking " ^ hv.host.name ^ " (" ^ hv.host.address ^ ") for its shared folders..."
      else if hv.dialect = "" then Printf.sprintf "%s: %s" hv.host.name (if hv.error <> "" then hv.error else "no answer")
      else Printf.sprintf "%s: %s%s. Click a folder to open it."
          (if hv.host.via = [ "typed" ] then hv.host.name else hv.host.name ^ ", " ^ hv.host.address) hv.dialect
          (if hv.guest then ", as a guest" else if hv.creds.user <> "" then ", as " ^ hv.creds.user else ", anonymously") in
    ignore (Gui.text ~max:cells ui x (y + 10) what Gui.foreground);
    let note =
      if msg <> "" then msg
      else if String.starts_with ~prefix:"SMB1" hv.dialect then
        "Only SMB1: an old, weaker protocol, used as it offers nothing newer."
      else "Up: the machines." in
    ignore (Gui.text ~max:(cells - 16) ui x (y + 34) note Gui.muted);
    if hv.shares <> None && (hv.guest || hv.creds.user = "") then
      if Gui.button ui (x + 8 * cells - 112) (y + 30) 112 "Log in..." then
        locked (fun () -> hv.login <- Some { user = ""; password = ""; remember = true }; hv.error <- "");
    false
  | None ->
    let hosts = locked (fun () -> st.hosts) in
    ignore (Gui.text ~max:cells ui x (y + 10)
              (match hosts with
               | None -> "Looking for the machines that share files (mDNS, NetBIOS)..."
               | Some hs -> Printf.sprintf "%d machines share files on this network. Click one for its folders." (List.length hs))
              Gui.foreground);
    (* a machine that does not announce itself: by its address *)
    ignore (Gui.text ui x (y + 38) "Or an address:" Gui.muted);
    let a = Gui.text_field ui 9 (x + 120) (y + 34) 180 (locked (fun () -> st.address)) in
    locked (fun () -> st.address <- a);
    let enter = ui.Gui.field = 9 && (List.mem "\r" ui.Gui.keys || List.mem "\n" ui.Gui.keys) in
    if (Gui.button ui (x + 310) (y + 32) 90 "Connect" || enter) && String.trim a <> "" then begin
      ui.Gui.field <- -1;
      let a = String.trim a in
      (* ADDRESS, or ADDRESS:PORT *)
      let address, port = match String.rindex_opt a ':' with
        | Some i when i > 0 -> (match int_of_string_opt (String.sub a (i + 1) (String.length a - i - 1)) with
            | Some p when p > 0 && p < 65536 -> (String.sub a 0 i, p)
            | _ -> (a, 445))
        | _ -> (a, 445) in
      choose_host { Netbrowse.name = a; address; port; via = [ "typed" ] }
    end;
    if msg <> "" then ignore (Gui.text ~max:(cells - 52) ui (x + 410) (y + 38) msg Gui.muted);
    false

(* a share of the machine shown, clicked *)
let open_chosen sh = match locked (fun () -> st.at) with Some hv -> open_share hv sh | None -> None

(* Up: from a machine's shares to the machines *)
let up () = locked (fun () -> match st.at with Some _ -> st.at <- None; true | None -> false)
