(* Wi-Fi: the networks in range, and joining one (mynos-xfq8), from the
   top bar's network panel. A Raspberry Pi's Wi-Fi, through wifid (module
   Wifi): a scan when the window opens and on Scan; a network chosen, its
   passphrase (WPA2) and Connect; Disconnect; Turn off (nothing joined:
   netd takes a cable plugged in meanwhile) and Turn on. What takes
   seconds (a scan 10, a join up to 15) runs in a domain of its own, and
   the window goes on drawing; the status (wifid's, and netd's card) is
   asked every 2 s, also in a domain. The command is wifi (sh). *)

let width = 460
let height = 470

type state = {
  mutable networks : Wifi.network list;
  mutable scanned : bool;               (* a scan has answered *)
  mutable busy : string;                (* what runs ("": nothing) *)
  mutable message : string;
  mutable failed : bool;                (* the message is an error *)
  mutable connected : bool;
  mutable ssid : string;
  mutable signal : int;
  mutable chosen : string option;
  mutable pass : string;
  mutable show : bool;                  (* the passphrase shown *)
  mutable no_wifi : bool;
  mutable enabled : bool;               (* the Wi-Fi not turned off *)
  mutable card : string;                (* netd's: "wifi", "genet"... ("" unknown) *)
}

let st = {
  networks = []; scanned = false; busy = ""; message = ""; failed = false;
  connected = false; ssid = ""; signal = 0; chosen = None; pass = ""; show = false;
  no_wifi = false; enabled = true; card = "" }

(* st is shared with the domains: always under lock *)
let lock = Mutex.create ()
let locked f = Mutex.lock lock; Fun.protect ~finally:(fun () -> Mutex.unlock lock) f

let reason = function
  | Ipc.Remote_error (_, m) -> m
  | Ipc.Protocol_error m -> m
  | Mynos.Error _ -> "wifid is not answering"
  | e -> Printexc.to_string e

(* work that takes seconds, in a domain: [label] meanwhile, then [f]'s
   message *)
let start label f =
  if st.busy = "" then begin
    st.busy <- label;
    st.message <- "";
    ignore (Domain.spawn (fun () ->
        let result = try Ok (f (Wifi.connect ())) with e -> Error (reason e) in
        locked (fun () ->
            st.busy <- "";
            match result with
            | Ok m -> st.message <- m; st.failed <- false
            | Error m -> st.message <- m; st.failed <- true)))
  end

let scan () =
  start "Looking for networks..." (fun w ->
      let l = Wifi.call w Wifi.Scan in
      locked (fun () -> st.networks <- l; st.scanned <- true);
      match l with
      | [] -> "No networks in range."
      | _ -> "")

let join ssid pass =
  start (Printf.sprintf "Connecting to %s..." ssid) (fun w ->
      Wifi.call w (Wifi.Join (ssid, pass));
      locked (fun () -> st.connected <- true; st.ssid <- ssid; st.pass <- ""; st.chosen <- None);
      Printf.sprintf "Connected to %s: the address comes by DHCP. Remembered for the \
                      next start." ssid)

let disconnect () =
  start "Disconnecting..." (fun w ->
      Wifi.call w Wifi.Disconnect;
      locked (fun () -> st.connected <- false);
      "Disconnected.")

let power on =
  start (if on then "Turning the Wi-Fi on..." else "Turning the Wi-Fi off...") (fun w ->
      let now = Wifi.call w (Wifi.Enable on) in
      locked (fun () ->
          st.enabled <- now;
          if not now then begin
            st.connected <- false; st.networks <- []; st.scanned <- false; st.chosen <- None
          end);
      (* on: the networks in range again *)
      if now then begin
        let l = try Wifi.call w Wifi.Scan with _ -> [] in
        locked (fun () -> st.networks <- l; st.scanned <- true)
      end;
      if now then "" else "The Wi-Fi is off.")

(* the status, every 2 s *)
let poll () =
  ignore (Domain.spawn (fun () ->
      let rec loop w =
        (match Wifi.call w Wifi.Status, Wifi.call w Wifi.Signal with
         | (c, s), sg -> locked (fun () -> st.connected <- c; st.ssid <- s; st.signal <- sg)
         | exception _ -> ());
        (match Wifi.call w Wifi.Enabled with
         | e -> locked (fun () -> st.enabled <- e)
         | exception _ -> ());
        Mynos.sleep 2.0;
        loop w in
      loop (Wifi.connect ())));
  (* netd's card, in a domain of its own: netd holds a request until it
     has an address (on the Wi-Fi, a network joined), and the Wi-Fi's
     status must go on meanwhile *)
  ignore (Domain.spawn (fun () ->
      let rec loop () =
        (match Net.call (Net.connect ()) Net.Interface with
         | card, _ -> locked (fun () -> st.card <- card)
         | exception _ -> ());
        Mynos.sleep 2.0;
        loop () in
      loop ()))

(* a name cut to n cells (at a character's start), "~" where it was cut *)
let fit n s =
  if Gfx.cells s <= n then s
  else
    let rec go i =
      if i <= 0 then "~"
      else if Char.code s.[i] land 0xC0 <> 0x80 && Gfx.cells (String.sub s 0 i) <= n - 1
      then String.sub s 0 i ^ "~"
      else go (i - 1) in
    go (String.length s - 1)

(* a signal's bars, 4 of them, lit by its strength *)
let draw_bars g x y lit colour =
  for i = 0 to 3 do
    let h = 4 + 3 * i in
    Gfx.fill g (x + 5 * i) (y + 14 - h) 3 h (if i < lit then colour else 0xC8D0D8)
  done

let () =
  (match Wifi.connect () with
   | w ->
     st.enabled <- (try Wifi.call w Wifi.Enabled with _ -> true);
     poll ();
     if st.enabled then locked scan
   | exception Mynos.Error _ -> st.no_wifi <- true);
  Gui.run ~title:"Wi-Fi" ~tick:0.5 width height () (fun ui () ->
      let g = ui.Gui.g in
      Mutex.lock lock;
      Fun.protect ~finally:(fun () -> Mutex.unlock lock) (fun () ->
          Gui.label ~bold:true ui 16 14 "Wi-Fi";
          if st.no_wifi then
            ignore (Gui.paragraph ui 16 44 (width - 32)
                      "This machine has no Wi-Fi that MyNOS drives: wifid runs on a \
                       Raspberry Pi 4, 400 or CM4. A cable, or QEMU's network, needs \
                       nothing to be set up.")
          else begin
            (* the state *)
            let line =
              if not st.enabled then "Off"
              else if st.connected then
                Printf.sprintf "Connected to %s%s" st.ssid
                  (if st.signal <> 0 then Printf.sprintf " (%d dBm)" st.signal else "")
              else if st.ssid <> "" then Printf.sprintf "Not connected (%s)" st.ssid
              else "Not connected" in
            Gfx.fill g 16 46 8 8 (if st.connected then 0x3FA45A else 0xE06C6C);
            Gui.label ui 32 40 line;
            (* the buttons *)
            if st.enabled && Gui.button ui 16 70 100 "Scan" && st.busy = "" then scan ();
            if st.enabled && st.connected && Gui.button ui 124 70 120 "Disconnect"
               && st.busy = "" then disconnect ();
            if Gui.button ui (width - 16 - 110) 70 110
                (if st.enabled then "Turn off" else "Turn on") && st.busy = "" then
              power (not st.enabled);
            (* netd's card: the cable, plugged in while the Wi-Fi was not
               connected, is the network now *)
            let cable = st.card <> "" && st.card <> "wifi" in
            if not st.enabled then begin
              let h = Gui.paragraph ~colour:Gui.muted ui 16 112 (width - 32)
                  "The Wi-Fi is off: no network is joined, none is looked for. \
                   A cable plugged in is used (within a second). Turn on joins \
                   the network remembered again." in
              if cable then
                ignore (Gui.paragraph ui 16 (112 + h + 12) (width - 32)
                          "The network goes through the cable now.")
            end else begin
            (* the networks *)
            Gui.label ~colour:Gui.muted ui 16 106
              (if st.scanned || st.networks <> [] then "Networks in range" else "");
            let list_y = 126 and list_h = 196 in
            Gui.scroll ui 1 16 list_y (width - 32) list_h (fun top ->
                List.iteri (fun i (n : Wifi.network) ->
                    let y = top + i * 24 in
                    let here = st.connected && n.ssid = st.ssid in
                    let selected = st.chosen = Some n.ssid in
                    let label = if here then fit 26 n.ssid ^ "  (connected)" else fit 39 n.ssid in
                    if Gui.list_item ui 16 y (width - 32 - 12) ~selected label then begin
                      if st.chosen <> Some n.ssid then st.pass <- "";
                      st.chosen <- Some n.ssid;
                      st.message <- ""
                    end;
                    let fg = if selected then 0xFFFFFF else Gui.muted in
                    let sec = match n.security with
                      | Wifi.Open -> "open" | Wifi.Wpa2 -> "WPA2" | Wifi.Other -> "other" in
                    ignore (Gfx.text g (width - 32 - 12 - 8 - 8 * 5 - 30) (y + 3) sec fg);
                    draw_bars g (width - 32 - 12 - 8 - 18) (y + 4) (Wifi.bars n.signal)
                      (if selected then 0xFFFFFF else Gui.accent))
                  st.networks;
                24 * List.length st.networks);
            (* the network chosen: its passphrase, Connect *)
            let y = list_y + list_h + 14 in
            (match st.chosen with
             | None when cable ->
               ignore (Gui.paragraph ~colour:Gui.muted ui 16 y (width - 32)
                         "The network goes through the cable now: the Wi-Fi is used \
                          again when MyNOS starts without one.")
             | None ->
               if st.networks <> [] then
                 Gui.label ~colour:Gui.muted ui 16 y "Choose a network to connect to it."
             | Some ssid ->
               let n = List.find_opt (fun (n : Wifi.network) -> n.ssid = ssid) st.networks in
               let security = match n with Some n -> n.security | None -> Wifi.Wpa2 in
               Gui.label ~bold:true ui 16 y ssid;
               (match security with
                | Wifi.Other ->
                  ignore (Gui.paragraph ~colour:Gui.muted ui 16 (y + 24) (width - 32)
                            "Not a WPA2 network (WEP, WPA or WPA3): MyNOS cannot join it.")
                | Wifi.Open | Wifi.Wpa2 ->
                  let wpa = security = Wifi.Wpa2 in
                  let enter = ref false in
                  if wpa then begin
                    Gui.label ui 16 (y + 28) "Passphrase";
                    if ui.Gui.field < 0 then ui.Gui.field <- 2;
                    enter := ui.Gui.field = 2
                             && List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys;
                    st.pass <- Gui.text_field ~secret:(not st.show) ui 2 112 (y + 24)
                        (width - 16 - 112 - 70) st.pass;
                    if Gui.button ui (width - 16 - 62) (y + 24) 62
                        (if st.show then "Hide" else "Show") then st.show <- not st.show
                  end else
                    Gui.label ~colour:Gui.muted ui 16 (y + 28) "An open network: no passphrase.";
                  let ok = not wpa || (String.length st.pass >= 8 && String.length st.pass <= 63) in
                  if (Gui.button ui 16 (y + 60) 120 "Connect" || !enter) && st.busy = "" then begin
                    if ok then join ssid (if wpa then st.pass else "")
                    else begin
                      st.message <- "A WPA2 passphrase is 8 to 63 characters.";
                      st.failed <- true
                    end
                  end))
            end;
            (* what runs, or how it went *)
            let my = height - 44 in
            if st.busy <> "" then Gui.label ~colour:Gui.muted ui 16 my st.busy
            else if st.message <> "" then
              ignore (Gui.paragraph ~colour:(if st.failed then 0xC0392B else 0x2E7D32) ui 16 my
                        (width - 32) st.message)
          end))
