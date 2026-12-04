(* The Wi-Fi over typed IPC: see wifi.mli. The service is in C
   (services/wifi/wifid.c, its "wifictl"), which follows the case numbers
   below. *)

type security = Open | Wpa2 | Other

type network = { ssid : string; channel : int; signal : int; security : security }

type _ request =
  | Status : (bool * string) request
  | Signal : int request
  | Scan : network list request
  | Join : string * string -> unit request
  | Disconnect : unit request
  | Enabled : bool request
  | Enable : bool -> bool request

let security_of_int = function 0 -> Open | 2 -> Wpa2 | _ -> Other
let int_of_security = function Open -> 0 | Wpa2 -> 2 | Other -> 1

let network_codec =
  Wire.(conv
          (fun n -> ((n.ssid, n.channel), (n.signal, int_of_security n.security)))
          (fun ((ssid, channel), (signal, s)) ->
             { ssid; channel; signal; security = security_of_int s })
          (pair (pair (field "ssid" string) (field "channel" int))
             (pair (field "signal" int) (field "security" int))))

let on_codec = Wire.(conv (fun b -> if b then 1 else 0) (fun v -> v <> 0) int)

let status_codec =
  Wire.(conv (fun (c, s) -> ((if c then 1 else 0), s)) (fun (c, s) -> (c <> 0, s))
          (pair (field "connected" int) (field "ssid" string)))

module Protocol = struct
  let id = "wifi/1"
  let summary =
    "The Wi-Fi of a Raspberry Pi (wifid, in C): the networks in range, \
     joining one with WPA2 or open, leaving it."
  let requests = Ipc.[
      request ~safe:true 2 "status"
        "Whether the Wi-Fi is connected (1), and the network's name."
        Wire.unit status_codec;
      request ~safe:true 4 "signal"
        "The access point's signal in dBm while connected (0 unknown)."
        Wire.unit Wire.int;
      request ~safe:true 5 "scan"
        "The networks in range (about 10 s), the strongest first: name, \
         channel, signal in dBm, security (0 open, 1 other, 2 WPA2)."
        Wire.unit Wire.(list network_codec);
      request 6 "join"
        "Join a network with its passphrase (empty: an open one), leaving \
         the current one; remembered for the next start."
        Wire.(pair (field "ssid" string) (field "passphrase" string)) Wire.unit;
      request 7 "disconnect" "Leave the network." Wire.unit Wire.unit;
      request 8 "power"
        "The Wi-Fi turned on (1: the network remembered joined again) or \
         off (0: left, nothing joined until on), or asked (-1): on (1) or \
         off (0)." Wire.(field "on" int) Wire.int ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Status -> case 2
    | Signal -> case 4
    | Scan -> case 5
    | Join (s, p) -> case 6; Wire.write w Wire.string s; Wire.write w Wire.string p
    | Disconnect -> case 7
    | Enabled -> case 8; Wire.write w Wire.int (-1)
    | Enable on -> case 8; Wire.write w Wire.int (if on then 1 else 0)

  let read_request r =
    match Wire.read r Wire.int with
    | 2 -> Request Status
    | 4 -> Request Signal
    | 5 -> Request Scan
    | 6 -> let s = Wire.read r Wire.string in Request (Join (s, Wire.read r Wire.string))
    | 7 -> Request Disconnect
    | 8 -> (match Wire.read r Wire.int with -1 -> Request Enabled | v -> Request (Enable (v <> 0)))
    | n -> raise (Wire.Error (Printf.sprintf "wifi: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Status -> status_codec
    | Signal -> Wire.int
    | Scan -> Wire.list network_codec
    | Join _ -> Wire.unit
    | Disconnect -> Wire.unit
    | Enabled -> on_codec
    | Enable _ -> on_codec
end

module I = Ipc.Make (Protocol)

(* the requests that wait (a scan, a join) on "wifictl"; the status and
   the signal on "wifi", answered meanwhile *)
type t = { ctl : I.client; quick : I.client }

let connect () = { ctl = I.connect "wifictl"; quick = I.connect "wifi" }

let call (type a) t (r : a request) : a =
  match r with
  | Status | Signal | Enabled -> I.call t.quick r
  | Scan | Join _ | Disconnect | Enable _ -> I.call t.ctl r

let security_name = function Open -> "open" | Wpa2 -> "WPA2" | Other -> "other"

let bars r = if r = 0 || r >= -55 then 4 else if r >= -65 then 3 else if r >= -75 then 2 else 1
