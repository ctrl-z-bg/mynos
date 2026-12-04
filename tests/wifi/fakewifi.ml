(* A stand-in for wifid on a machine without a Wi-Fi (QEMU), for the
   tests of the wifi command and the Wi-Fi window (mynos-xfq8): wifi/1's
   status, signal, scan, join, disconnect, on and off on "wifi" and "wifictl", from
   three made-up networks. "home" is WPA2 with the passphrase "correct
   horse", "cafe" open, "old-router" neither. It serves no frames: netd
   does not use it. *)

module S = Ipc.Make (Wifi.Protocol)

let networks = Wifi.[
    { ssid = "home"; channel = 6; signal = -48; security = Wpa2 };
    { ssid = "cafe"; channel = 11; signal = -71; security = Open };
    { ssid = "old-router"; channel = 1; signal = -83; security = Other } ]

let lock = Mutex.create ()
let connected = ref false
let current = ref ""
let enabled = ref true
let remembered = ref ""    (* the network joined last *)

let handler = { S.handle = fun (type a) _ (r : a Wifi.request) : a ->
    let locked f = Mutex.lock lock; Fun.protect ~finally:(fun () -> Mutex.unlock lock) f in
    match r with
    | Wifi.Status -> locked (fun () -> (!connected, !current))
    | Wifi.Signal -> locked (fun () -> if !connected then -48 else 0)
    | Wifi.Scan ->
      if not (locked (fun () -> !enabled)) then failwith "the Wi-Fi is off (wifi on)";
      Mynos.sleep 1.0; networks
    | Wifi.Join (ssid, pass) ->
      if not (locked (fun () -> !enabled)) then failwith "the Wi-Fi is off (wifi on)";
      Mynos.sleep 1.0;
      locked (fun () -> connected := false; current := ssid);
      (match List.find_opt (fun (n : Wifi.network) -> n.ssid = ssid) networks with
       | None -> failwith (Printf.sprintf "no network \"%s\" in range" ssid)
       | Some { security = Wifi.Wpa2; _ } when pass <> "correct horse" ->
         failwith "the passphrase was not accepted"
       | Some _ -> locked (fun () -> connected := true; remembered := ssid))
    | Wifi.Disconnect -> locked (fun () -> connected := false; current := "")
    | Wifi.Enabled -> locked (fun () -> !enabled)
    | Wifi.Enable on ->
      locked (fun () ->
          enabled := on;
          if not on then (connected := false; current := "")
          else if !remembered <> "" then (connected := true; current := !remembered);
          on) }

let () =
  ignore (Domain.spawn (fun () -> S.serve "wifi" handler));
  print_endline "fakewifi: serving wifi and wifictl";
  S.serve "wifictl" handler
