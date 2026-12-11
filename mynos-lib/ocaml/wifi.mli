(** The Wi-Fi of a Raspberry Pi 4, 400 or CM4, over IPC with wifid
    (services/wifi), protocol ["wifi/1"]: the networks in range, joining
    one, leaving it (mynos-xfq8, doc/decisions/wifi.md). The [wifi]
    command and the Wi-Fi window use it.

    {[
      let w = Wifi.connect ();;
      Wifi.call w Wifi.Scan;;                     (* the networks in range *)
      Wifi.call w (Wifi.Join ("home", "secret passphrase"));;
      Wifi.call w Wifi.Status;;                   (* (true, "home") *)
    ]}

    wifid serves [Scan], [Join], [Disconnect] and [Enable] on
    ["wifictl"], one at a time, apart from netd's frames (on ["wifi"] and
    ["wifirx"]), since a scan takes 10 s and a join up to 15; [Status],
    [Signal] and [Enabled] on ["wifi"], answered meanwhile. A machine without a Wi-Fi (a PC, QEMU) has
    no wifid: {!connect} raises {!Mynos.Error}. *)

type security =
  | Open           (** no passphrase *)
  | Wpa2           (** WPA2-PSK (with AES): the one MyNOS joins with a passphrase *)
  | Other          (** WEP, WPA, WPA3...: not joined by MyNOS *)

type network = {
  ssid : string;   (** its name *)
  channel : int;
  signal : int;    (** dBm: -50 strong, -80 weak *)
  security : security;
}

type _ request =
  | Status : (bool * string) request
      (** connected, and the network's name (being joined, or joined:
          [""] none) *)
  | Signal : int request
      (** the access point's signal in dBm while connected (0 unknown) *)
  | Scan : network list request
      (** a scan (about 10 s): the networks in range, the strongest
          first, each name once (hidden ones left out) *)
  | Join : string * string -> unit request
      (** [(ssid, passphrase)] ([""]: an open network): the network
          joined, the current one left first. Up to 15 s; fails with the
          reason (["the passphrase was not accepted"], ["no network ...
          in range"]...). Joined, it is remembered in [/etc/secrets/wifi.env]
          and joined again at the next start; netd asks DHCP for an
          address on it. *)
  | Disconnect : unit request
      (** the network left (it stays remembered) *)
  | Enabled : bool request
      (** the Wi-Fi is on (not turned off) *)
  | Enable : bool -> bool request
      (** the Wi-Fi turned on ([true]: the network remembered joined
          again, up to 15 s) or off ([false]: the network left, nothing
          joined, scans refused, until it is turned on; the radio stays
          powered); remembered in [/etc/secrets/wifi.env] ([ENABLED=0]). Off,
          netd takes a cable plugged in meanwhile. Its state after. *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** wifid's service; raises {!Mynos.Error} if there is none (no Wi-Fi). *)

val call : t -> 'a request -> 'a
(** Raises {!Ipc.Remote_error} when the request fails. *)

val security_name : security -> string
(** ["open"], ["WPA2"], ["other"] *)

val bars : int -> int
(** A signal in dBm as bars, 1 to 4 (0 dBm, unknown: 4). *)
