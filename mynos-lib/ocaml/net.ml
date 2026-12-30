(* The network over typed IPC: see net.mli. The service is in C
   (services/net/netd.c), which follows the case numbers below. *)

type config = {
  mac : string;
  address : string;
  netmask : string;
  gateway : string;
  dns : string;
}

type iface = {
  name : string;       (** ["lo"], ["eth0"], ["wg0"] *)
  card : string;       (** ["loopback"], the card's (["virtio"], ["ne2k"]...), ["wireguard"] *)
  up : bool;
  hwaddr : string;     (** its MAC (["00:00:00:00:00:00"]: none) *)
  inet : string;       (** its IPv4 address *)
  mask : string;
  gw : string;         (** the gateway (["0.0.0.0"]: none) *)
  mtu : int;
  rx_bytes : float; rx_packets : float;   (** since netd started (lo: 0) *)
  tx_bytes : float; tx_packets : float;
}

type _ request =
  | Config : config request
  | Ping : string * int -> int request
  | Resolve : string -> string request
  | Connect : string * int -> int request
  | Listen : int -> int request
  | Accept : int -> (int * string * int) request
  | Send : int * string -> int request
  | Recv : int * int -> string request
  | Close : int -> unit request
  | Set_timeout : int * int -> unit request
  | Connect_tls : string * int -> int request
  | Udp_bind : int -> int request
  | Send_to : int * string * int * string -> int request
  | Recv_from : int * int -> (string * int * string) request
  | Poll : (int * int) list * int -> int list request
  | Interface : (string * int) request
  | Shutdown : int -> unit request
  | Connect_h2 : string * int -> int request
      (* a TLS connection offering HTTP/2 (ALPN h2, then http/1.1) *)
  | Alpn : int -> string request
      (* a TLS socket's protocol, as its server chose it (ALPN): "h2", "http/1.1", "" none *)
  | Wg_up : string -> unit request
  | Wg_show : string request
  | Wg_down : unit request
  | Take : int -> unit request
      (* a socket of the caller's parent is the caller's too (a fork): closed
          when each has closed it *)
  | Has : int * int -> bool request
  | Local : int -> (string * int) request
      (* whether a process has this socket of ours too *)
  | Peers : int -> int list request
      (* the processes at a connection's other end, if on this machine *)
  | Nodelay : int * bool -> unit request
      (* small sends at once (TCP_NODELAY) *)
  | Interfaces : iface list request
      (* lo, eth0, wg0 when up: each one's address, MTU, traffic *)
  | Listen_at : string * int -> int request
  | Udp_bind_at : string * int -> int request
      (* Listen, Udp_bind at one of this machine's addresses *)

let config_codec =
  Wire.(conv
          (fun c -> (c.mac, c.address, (c.netmask, c.gateway, c.dns)))
          (fun (mac, address, (netmask, gateway, dns)) ->
             { mac; address; netmask; gateway; dns })
          (triple (field "mac" string) (field "address" string)
             (triple (field "netmask" string) (field "gateway" string)
                (field "dns" string))))

let iface_codec =
  Wire.(conv
          (fun i -> ((i.name, i.card, i.up), (i.hwaddr, i.inet, i.mask),
                     (i.gw, i.mtu, (i.rx_bytes, i.rx_packets, (i.tx_bytes, i.tx_packets)))))
          (fun ((name, card, up), (hwaddr, inet, mask), (gw, mtu, (rx_bytes, rx_packets, (tx_bytes, tx_packets)))) ->
             { name; card; up; hwaddr; inet; mask; gw; mtu; rx_bytes; rx_packets; tx_bytes; tx_packets })
          (triple (triple (field "name" string) (field "card" string) (field "up" bool))
             (triple (field "mac" string) (field "address" string) (field "netmask" string))
             (triple (field "gateway" string) (field "mtu" int)
                (triple (field "rx_bytes" float) (field "rx_packets" float)
                   (pair (field "tx_bytes" float) (field "tx_packets" float))))))

(* the requests' arguments, for the description (write_request writes
   them one after the other, as these tuples) *)
let socket = Wire.(field "socket" int)
let address = Wire.(field "address" string)
let port = Wire.(field "port" int)
let poll_args =
  Wire.(pair (field "sockets" (list (pair socket (field "events" int))))
          (field "timeout_ms" int))

module Protocol = struct
  let id = "net/1"
  let summary =
    "The network (TCP/IP over the NE2000 card; netd, in C): addresses, DNS, \
     TCP connections (also with TLS) and listening sockets, UDP, the \
     WireGuard interface wg0. Sockets are numbers and belong to the process \
     that made them."
  let requests = Ipc.[
      request ~safe:true 0 "config" "The network's configuration (by DHCP)."
        Wire.unit config_codec;
      request ~safe:true 1 "ping"
        "Ping an address (IPv4, dotted): the round trip time in ms."
        Wire.(pair address (field "timeout_ms" int)) Wire.int;
      request ~safe:true 2 "resolve" "A host name's IPv4 address (DNS)."
        Wire.(field "name" string) Wire.string;
      request 3 "connect"
        "A TCP connection to an address and port: its socket; \"timeout\" \
         after 20 s without one."
        Wire.(pair address port) Wire.int;
      request 4 "listen" "Listen on a TCP port: a listening socket."
        port Wire.int;
      request 5 "accept"
        "Wait for a connection on a listening socket: its socket, and the \
         peer's address and port."
        socket Wire.(triple socket address port);
      request 6 "send" "Send all of these bytes on a socket: their number."
        Wire.(pair socket (field "data" string)) Wire.int;
      request 7 "recv"
        "Receive at most max bytes (up to 16384) from a socket; empty at the \
         end. Waits."
        Wire.(pair socket (field "max" int)) Wire.string;
      request 8 "close" "Close a socket." socket Wire.unit;
      request 9 "set_timeout"
        "A recv or accept on this socket that waits longer than ms fails \
         with \"timeout\" (0: wait forever)."
        Wire.(pair socket (field "ms" int)) Wire.unit;
      request 10 "connect_tls"
        "A TCP connection with TLS to a host (a name, or an address) and \
         port, the server's certificate checked: its socket. send and recv \
         then carry the clear bytes. \"timeout\" after 20 s without the \
         connection and its handshake."
        Wire.(pair (field "host" string) port) Wire.int;
      request 11 "udp_bind" "A UDP socket on a port (0: any)." port Wire.int;
      request 12 "send_to" "Send one UDP datagram: its size."
        Wire.(Wire.conv (fun (s, a, p, d) -> ((s, a), (p, d)))
                (fun ((s, a), (p, d)) -> (s, a, p, d))
                (pair (pair socket address) (pair port (field "data" string))))
        Wire.int;
      request 13 "recv_from"
        "Receive one UDP datagram (at most max bytes): the sender's address \
         and port, and the data. Waits."
        Wire.(pair socket (field "max" int))
        Wire.(triple address port (field "data" string));
      request 14 "poll"
        "Wait until one of the sockets is ready for what it is asked for (1 \
         data or a connection to take, 2 a send would not wait), or after \
         timeout_ms (0: at once, negative: no limit): each one's flags, \
         those and 4 the peer closed, 8 failed, 16 not a socket of ours."
        poll_args Wire.(list int);
      request ~safe:true 15 "interface"
        "The card netd drives (ne2k, virtio, genet or wifi) and whether its \
         link is up (1)."
        Wire.unit Wire.(pair (field "card" string) (field "link" int));
      request 16 "shutdown"
        "Send no more on a TCP socket: the peer gets the end after the data \
         already sent; recv goes on until its end. Not on TLS."
        socket Wire.unit;
      request 17 "connect_h2"
        "connect_tls, its handshake offering HTTP/2 first (ALPN: h2, then \
         http/1.1): its socket; alpn says which the server chose."
        Wire.(pair (field "host" string) port) Wire.int;
      request 18 "alpn"
        "A TLS socket's application protocol, as its server chose it (RFC \
         7301): h2, http/1.1, or empty (none, or not TLS)."
        socket Wire.string;
      request 19 "wg_up"
        "Set up the WireGuard interface wg0 from a configuration in \
         wg-quick's format ([Interface] PrivateKey, Address, ListenPort; \
         [Peer] PublicKey, Endpoint as ADDRESS:PORT, AllowedIPs, \
         PresharedKey, PersistentKeepalive), in place of the one it had."
        Wire.(field "config" string) Wire.unit;
      request ~safe:true 20 "wg_show"
        "wg0 as wg show tells it: its public key and port, each peer's \
         endpoint, allowed IPs, latest handshake and transfer; empty when \
         it is down."
        Wire.unit Wire.string;
      request 21 "wg_down"
        "Take wg0 down: its keys and sessions are forgotten."
        Wire.unit Wire.unit;
      request 22 "take"
        "A socket of the caller's parent is the caller's too (a fork): it is \
         closed when each has closed it."
        socket Wire.unit;
      request ~safe:true 23 "has" "Whether a process has this socket of ours too."
        Wire.(pair socket (field "pid" int)) Wire.bool;
      request ~safe:true 24 "peers"
        "The processes at the other end of a connection, if it is on this \
         machine; empty: another machine's. An error if that end has closed."
        socket Wire.(list (field "pid" int));
      request 25 "nodelay"
        "A TCP socket's small sends go at once (1), for programs that wait for an answer to each, or \
         (0, a socket's way at first) wait for the bytes sent before to be acknowledged, to go together."
        Wire.(pair socket (field "on" int)) Wire.unit;
      request ~safe:true 26 "interfaces"
        "The network's interfaces: lo, the card as eth0, wg0 when it is up; each one's card, \
         whether it is up, MAC, address, netmask, gateway, MTU, and the bytes and packets \
         received and sent since netd started (lo's not counted: 0)."
        Wire.unit Wire.(list iface_codec);
      request 27 "listen_at"
        "listen, reached at one of this machine's addresses only (127.0.0.1: from this machine)."
        Wire.(pair (field "address" string) (field "port" int)) Wire.int;
      request 28 "udp_bind_at"
        "udp_bind, reached at one of this machine's addresses only."
        Wire.(pair (field "address" string) (field "port" int)) Wire.int;
      request ~safe:true 29 "local" "This end of a TCP connection, or a UDP socket's: its address (0.0.0.0: any of ours) and port."
        socket Wire.(pair (field "address" string) (field "port" int)) ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    let str = Wire.write w Wire.string and int = Wire.write w Wire.int in
    match r with
    | Config -> case 0
    | Ping (a, t) -> case 1; str a; int t
    | Resolve name -> case 2; str name
    | Connect (a, p) -> case 3; str a; int p
    | Listen p -> case 4; int p
    | Accept s -> case 5; int s
    | Send (s, d) -> case 6; int s; str d
    | Recv (s, n) -> case 7; int s; int n
    | Close s -> case 8; int s
    | Set_timeout (s, ms) -> case 9; int s; int ms
    | Connect_tls (h, p) -> case 10; str h; int p
    | Udp_bind p -> case 11; int p
    | Send_to (s, a, p, d) -> case 12; int s; str a; int p; str d
    | Recv_from (s, n) -> case 13; int s; int n
    | Poll (l, t) -> case 14; Wire.write w poll_args (l, t)
    | Interface -> case 15
    | Shutdown s -> case 16; int s
    | Connect_h2 (h, p) -> case 17; str h; int p
    | Alpn s -> case 18; int s
    | Wg_up c -> case 19; str c
    | Wg_show -> case 20
    | Wg_down -> case 21
    | Take s -> case 22; int s
    | Has (s, p) -> case 23; int s; int p
    | Local s -> case 29; int s
    | Peers s -> case 24; int s
    | Nodelay (s, on) -> case 25; int s; int (if on then 1 else 0)
    | Interfaces -> case 26
    | Listen_at (a, p) -> case 27; str a; int p
    | Udp_bind_at (a, p) -> case 28; str a; int p

  let read_request r =
    let str () = Wire.read r Wire.string and int () = Wire.read r Wire.int in
    match int () with
    | 0 -> Request Config
    | 1 -> let a = str () in Request (Ping (a, int ()))
    | 2 -> Request (Resolve (str ()))
    | 3 -> let a = str () in Request (Connect (a, int ()))
    | 4 -> Request (Listen (int ()))
    | 5 -> Request (Accept (int ()))
    | 6 -> let s = int () in Request (Send (s, str ()))
    | 7 -> let s = int () in Request (Recv (s, int ()))
    | 8 -> Request (Close (int ()))
    | 9 -> let s = int () in Request (Set_timeout (s, int ()))
    | 10 -> let h = str () in Request (Connect_tls (h, int ()))
    | 11 -> Request (Udp_bind (int ()))
    | 12 ->
      let s = int () in let a = str () in let p = int () in
      Request (Send_to (s, a, p, str ()))
    | 13 -> let s = int () in Request (Recv_from (s, int ()))
    | 14 -> let l, t = Wire.read r poll_args in Request (Poll (l, t))
    | 15 -> Request Interface
    | 16 -> Request (Shutdown (int ()))
    | 17 -> let h = str () in Request (Connect_h2 (h, int ()))
    | 18 -> Request (Alpn (int ()))
    | 19 -> Request (Wg_up (str ()))
    | 20 -> Request Wg_show
    | 21 -> Request Wg_down
    | 22 -> Request (Take (int ()))
    | 23 -> let s = int () in Request (Has (s, int ()))
    | 29 -> Request (Local (int ()))
    | 24 -> Request (Peers (int ()))
    | 25 -> let s = int () in Request (Nodelay (s, int () <> 0))
    | 26 -> Request Interfaces
    | 27 -> let a = str () in Request (Listen_at (a, int ()))
    | 28 -> let a = str () in Request (Udp_bind_at (a, int ()))
    | n -> raise (Wire.Error (Printf.sprintf "net: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Config -> config_codec
    | Ping _ -> Wire.int
    | Connect _ -> Wire.int
    | Connect_tls _ -> Wire.int
    | Udp_bind _ -> Wire.int
    | Send_to _ -> Wire.int
    | Recv_from _ -> Wire.(triple string int string)
    | Listen _ -> Wire.int
    | Send _ -> Wire.int
    | Resolve _ -> Wire.string
    | Recv _ -> Wire.string
    | Accept _ -> Wire.(triple int string int)
    | Close _ -> Wire.unit
    | Set_timeout _ -> Wire.unit
    | Poll _ -> Wire.(list int)
    | Interface -> Wire.(pair string int)
    | Shutdown _ -> Wire.unit
    | Connect_h2 _ -> Wire.int
    | Alpn _ -> Wire.string
    | Wg_up _ -> Wire.unit
    | Wg_show -> Wire.string
    | Wg_down -> Wire.unit
    | Take _ -> Wire.unit
    | Has _ -> Wire.bool
    | Local _ -> Wire.(pair string int)
    | Peers _ -> Wire.(list int)
    | Nodelay _ -> Wire.unit
    | Interfaces -> Wire.list iface_codec
    | Listen_at _ -> Wire.int
    | Udp_bind_at _ -> Wire.int
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect ?(service = "net") () =
  let rec go tries =
    match I.connect service with
    | c -> c
    | exception Mynos.Error _ when tries > 0 -> Mynos.sleep 0.1; go (tries - 1) in
  go 50

let call = I.call
