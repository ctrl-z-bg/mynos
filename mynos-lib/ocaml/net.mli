(** The network, over typed IPC with the network service [net] (netd:
    lwIP and the NE2000 driver, services/net). Protocol ["net/1"].

    {[
      let n = Net.connect ();;
      Net.call n Net.Config;;                  (* the address, by DHCP *)
      Net.call n (Net.Ping ("10.0.2.2", 1000));;   (* round trip, in ms *)
      let s = Net.call n (Net.Connect ("10.0.2.2", 8000));;
      let t = Net.call n (Net.Connect_tls ("example.com", 443));;
      Net.call n (Net.Send (s, "hello"));;
      Net.call n (Net.Recv (s, 4096));;
    ]}

    Addresses are dotted IPv4 strings. Sockets are numbers, and belong to
    the process that made them (a connection from [Accept], to the process
    that accepted it): another one gets ["not your socket"]. netd closes the
    sockets of a process that ended within a second, so a restarted server
    can listen on its port again. [Recv], [Accept] and [Recv_from] wait. *)

type config = {
  mac : string;        (** ["52:54:00:12:34:56"] *)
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
      (** [(address, timeout_ms)]: the round trip time in ms *)
  | Resolve : string -> string request
      (** a host name: its address (DNS) *)
  | Connect : string * int -> int request
      (** [(address, port)]: a TCP socket *)
  | Listen : int -> int request
      (** a TCP port: a listening socket *)
  | Accept : int -> (int * string * int) request
      (** a listening socket: a connection's socket, and the peer's address
          and port *)
  | Send : int * string -> int request
      (** all of the bytes; their number *)
  | Recv : int * int -> string request
      (** at most this many bytes (up to 16384); [""] at the end *)
  | Close : int -> unit request
  | Set_timeout : int * int -> unit request
      (** [(socket, ms)]: a [Recv] or [Accept] on it that waits longer
          fails with ["timeout"]; 0: wait forever (the default) *)
  | Connect_tls : string * int -> int request
      (** [(host, port)]: a TCP socket with TLS over it (1.2 or 1.3).
          [host] is a name (resolved by DNS) or an address. The server's
          certificate must be valid for [host] and come from an authority
          netd trusts: Mozilla's list ([/share/cacert.pem] on the RAM disk) and
          the user's ([/home/user/ca.pem], if any). [Send] and [Recv] then carry
          the clear bytes. *)
  | Udp_bind : int -> int request
      (** a UDP port (0: any): a UDP socket. Up to 32 datagrams wait to be
          read; later ones are dropped. *)
  | Send_to : int * string * int * string -> int request
      (** [(socket, address, port, data)]: one datagram (up to 8192
          bytes); its size *)
  | Recv_from : int * int -> (string * int * string) request
      (** [(socket, max)]: the next datagram, waiting for one
          ({!Set_timeout} applies): [(address, port, data)], [data] cut to
          [max] bytes *)
  | Poll : (int * int) list * int -> int list request
      (** [([(socket, events); ...], timeout_ms)]: wait until a socket is
          ready for its events (1 data, the end or a connection to accept;
          2 a [Send] would not wait), or [timeout_ms] (0: at once;
          negative: no limit): each socket's flags, its events that are
          ready and 4 the peer closed, 8 the connection failed, 16 not a
          socket of ours. *)
  | Interface : (string * int) request
      (** the card netd drives (["ne2k"], ["virtio"], ["genet"],
          ["wifi"]) and whether its link is up (1) *)
  | Shutdown : int -> unit request
  | Connect_h2 : string * int -> int request
      (** [Connect_tls], its handshake offering HTTP/2 first (ALPN: h2,
          then http/1.1); {!Alpn} says which the server chose *)
  | Alpn : int -> string request
      (** a TLS socket's application protocol, as its server chose it
          (RFC 7301): "h2", "http/1.1"; "" none (or not TLS) *)
      (** a TCP socket sends no more: the peer gets the end (its [Recv]
          gives [""]) after the data already sent, while [Recv] here goes
          on until the peer's end ([shutdown(SHUT_WR)]). A [Send] after it
          fails with ["sending shut down"]. Not on a TLS socket. A netd
          older than 2026-12-02 answers ["unknown request"]. *)
  | Wg_up : string -> unit request
      (** WireGuard (doc/decisions/wireguard.md): the interface wg0 set up
          from a configuration in wg-quick's format, in place of the one it
          had: [[Interface]] with [PrivateKey], [Address] (one IPv4
          address and its [/BITS]) and [ListenPort] (none: any), then a
          [[Peer]] for each peer, with [PublicKey], [AllowedIPs] (the
          addresses routed to it, and those it may send from),
          [Endpoint] ([ADDRESS:PORT]: a name must be resolved first, as
          the command [wg] does), [PresharedKey], [PersistentKeepalive].
          wg-quick's [DNS], [Table], [PostUp] and the like are ignored.
          The error names the line. A netd older than 2026-12-03 answers
          ["unknown request"]. *)
  | Wg_show : string request
      (** wg0 as [wg show] tells it; [""] when it is down *)
  | Wg_down : unit request
      (** wg0 taken down, its keys forgotten *)
  | Take : int -> unit request
      (** a socket of the caller's parent is the caller's too (a fork): closed
          when each has closed it *)
  | Has : int * int -> bool request
  | Local : int -> (string * int) request   (** this end of a TCP connection, or a UDP socket's: its address and port *)
      (** whether a process has this socket of ours too *)
  | Peers : int -> int list request
      (** the processes at the other end of a connection, if that end is on
          this machine; []: another machine's. An error if it has closed *)
  | Nodelay : int * bool -> unit request
      (** [(socket, on)]: a TCP socket's small sends go at once, not once
          the bytes before them are acknowledged (TCP_NODELAY): for a
          program that waits for an answer to each *)
  | Interfaces : iface list request
      (** lo, the card as eth0, wg0 when it is up: each one's addresses, MTU
          and traffic, for ifconfig and route (libmynos's SIOCGIF* ioctls,
          /proc/net/dev and route; mynos-7wqy.16) *)
  | Listen_at : string * int -> int request
  | Udp_bind_at : string * int -> int request
      (** [Listen] and [Udp_bind], reached at one of this machine's
          addresses only ("127.0.0.1": from this machine) *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : ?service:string -> unit -> t
(** The network service (["net"]), waiting up to 5 s for it to start. *)

val call : t -> 'a request -> 'a
(** Raises {!Ipc.Remote_error} when the request fails. *)

val config_codec : config Wire.t
