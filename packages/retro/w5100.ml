(* W5100: WIZnet's TCP/IP chip, as the Spectranet (ZX Spectrum) and the
   MSX's W5100 cartridges have it (mynos-wc78, mynos-d8kj; the owner's,
   2026-12-22), its sockets MyNOS's (module Net, through netd). The chip
   does TCP and UDP itself: the 8-bit machine only fills buffers and
   writes commands, so its sockets are the system's.

   Its address space, as the machine sees it (Fuse's w5100.c as the
   reference for the behaviour, our own code):
   - 0x000-0x02F: MR, the gateway (GWR), the subnet mask (SUBR), the MAC
     address (SHAR), our address (SIPR), IMR, RMSR/TMSR (2 KB a socket
     only: 0x55);
   - 0x400-0x7FF: the four sockets' registers, 0x100 each: MR (TCP 1,
     UDP 2), CR (the command: OPEN 0x01, LISTEN 0x02, CONNECT 0x04,
     DISCON 0x08, CLOSE 0x10, SEND 0x20, RECV 0x40), IR (CON 1, DISCON 2,
     RECV 4, TIMEOUT 8, SEND_OK 0x10; written, the bits cleared), SR (the
     state), PORT, DIPR, DPORT, TX_FSR, TX_RR, TX_WR, RX_RSR, RX_RD (16
     bits, high byte first);
   - 0x4000-0x5FFF: the sockets' transmit buffers, 0x6000-0x7FFF their
     receive buffers, 2 KB each, rings (pointers taken & 0x7FF).

   A received UDP datagram is in the ring behind an 8-byte header: the
   sender's address, its port, the data's length. Our address registers
   are the machine's own business: the sockets are MyNOS's, its address
   theirs. So DHCP is answered here (a datagram to port 67: the offer or
   the acknowledgement, from MyNOS's own configuration, Net's Config):
   MyNOS's DHCP client holds port 68, and the address the machine is
   given is the one its sockets have. A UDP socket is bound to its port
   (Sn_PORT) at its first datagram sent, or when its port is written
   after OPEN (both bytes), as Fuse's: the Spectranet's DHCP client sends,
   then binds 68.

   Threads: the machine's own (registers, commands: OPEN, SEND, CLOSE
   do their part at once) and, a socket's, a reader (TCP's Recv, UDP's
   Recv_from, into the ring while it has room) and the waits that take
   long (CONNECT, a LISTEN's Accept); each its own connection to netd. A
   socket closed or opened again has a new generation: its old threads
   end without touching it. *)

let st_closed = 0x00 and st_init = 0x13 and st_listen = 0x14 and st_synsent = 0x15
and st_established = 0x17 and st_close_wait = 0x1C and st_udp = 0x22

type sock = {
  mutable mode : int;
  mutable state : int;
  mutable ir : int;
  port : Bytes.t;                     (* 2 *)
  dip : Bytes.t;                      (* 4 *)
  dport : Bytes.t;                    (* 2 *)
  mutable tx_rr : int;
  mutable tx_wr : int;
  mutable last_send : int;
  mutable rx_rsr : int;
  mutable rx_rd : int;
  mutable old_rx_rd : int;
  tx : Bytes.t;                       (* 0x800 *)
  rx : Bytes.t;                       (* 0x800 *)
  mutable fd : int;                   (* netd's socket, -1 none (UDP: not bound yet) *)
  mutable port_w : int;               (* Sn_PORT's bytes written since OPEN or another register *)
  mutable lfd : int;                  (* a listening one, -1 none *)
  mutable gen : int;
}

type t = {
  gw : Bytes.t; sub : Bytes.t; sha : Bytes.t; sip : Bytes.t;
  s : sock array;
  lock : Mutex.t;
  mutable net : Net.t option;         (* the machine's thread's connection *)
  mutable log : string -> unit;       (* errors told, and the address DHCP gave: on stderr *)
}

let new_sock () =
  { mode = 0; state = st_closed; ir = 0; port = Bytes.make 2 '\000'; dip = Bytes.make 4 '\000';
    dport = Bytes.make 2 '\000'; tx_rr = 0; tx_wr = 0; last_send = 0; rx_rsr = 0; rx_rd = 0;
    old_rx_rd = 0; tx = Bytes.make 0x800 '\000'; rx = Bytes.make 0x800 '\000'; fd = -1; port_w = 0; lfd = -1; gen = 0 }

let create () =
  { gw = Bytes.make 4 '\000'; sub = Bytes.make 4 '\000'; sha = Bytes.of_string "\x00\x05\x5d\x12\x34\x56";
    sip = Bytes.make 4 '\000'; s = Array.init 4 (fun _ -> new_sock ()); lock = Mutex.create ();
    net = None; log = prerr_endline }

let net t = match t.net with
  | Some n -> n
  | None -> let n = Net.connect () in t.net <- Some n; n

let addr b = Printf.sprintf "%d.%d.%d.%d" (Bytes.get_uint8 b 0) (Bytes.get_uint8 b 1) (Bytes.get_uint8 b 2) (Bytes.get_uint8 b 3)
let port16 b = (Bytes.get_uint8 b 0 lsl 8) lor Bytes.get_uint8 b 1

let with_lock t f = Mutex.lock t.lock; Fun.protect ~finally:(fun () -> Mutex.unlock t.lock) f

let close_fds t s =
  let n = net t in
  if s.fd >= 0 then (try Net.call n (Net.Close s.fd) with _ -> ());
  if s.lfd >= 0 then (try Net.call n (Net.Close s.lfd) with _ -> ());
  s.fd <- -1; s.lfd <- -1; s.gen <- s.gen + 1

let clean s =
  s.ir <- 0; s.tx_rr <- 0; s.tx_wr <- 0; s.last_send <- 0; s.rx_rsr <- 0; s.rx_rd <- 0; s.old_rx_rd <- 0

(* a received chunk into the ring, behind what waits there (the reader's,
   under the lock); its room checked by the caller *)
let put_rx s data =
  let n = String.length data in
  let off = (s.old_rx_rd + s.rx_rsr) land 0x7FF in
  for i = 0 to n - 1 do Bytes.set s.rx ((off + i) land 0x7FF) data.[i] done;
  s.rx_rsr <- s.rx_rsr + n;
  s.ir <- s.ir lor 0x04

(* the reader of a socket of generation [g]: what comes, into the ring as
   it has room (waiting meanwhile); the peer's end, CLOSE_WAIT *)
let reader t i g =
  let s = t.s.(i) in
  let n = Net.connect () in
  let alive () = s.gen = g in
  let udp = s.state = st_udp in
  let rec loop () =
    if alive () then begin
      let room = with_lock t (fun () -> 0x800 - s.rx_rsr) in
      if room < (if udp then 9 else 1) then (Thread.delay 0.005; loop ())
      else if udp then begin
        match Net.call n (Net.Recv_from (s.fd, room - 8)) with
        | a, p, d ->
          let h = Bytes.create 8 in
          (match List.map int_of_string (String.split_on_char '.' a) with
           | [ x; y; z; w ] -> Bytes.set_uint8 h 0 x; Bytes.set_uint8 h 1 y; Bytes.set_uint8 h 2 z; Bytes.set_uint8 h 3 w
           | _ -> ());
          Bytes.set_uint16_be h 4 p; Bytes.set_uint16_be h 6 (String.length d);
          with_lock t (fun () -> if alive () then put_rx s (Bytes.to_string h ^ d));
          loop ()
        | exception _ -> ()
      end else
        match Net.call n (Net.Recv (s.fd, min room 4096)) with
        | "" -> with_lock t (fun () -> if alive () then begin s.state <- st_close_wait; s.ir <- s.ir lor 0x02 end)
        | d -> with_lock t (fun () -> if alive () then put_rx s d); loop ()
        | exception _ -> with_lock t (fun () -> if alive () then begin s.state <- st_close_wait; s.ir <- s.ir lor 0x02 end)
    end in
  loop ()

let start_reader t i = let g = t.s.(i).gen in ignore (Thread.create (fun () -> reader t i g) ())

let cmd_open t i =
  let s = t.s.(i) in
  close_fds t s; clean s;
  match s.mode land 0x0F with
  | 1 -> s.state <- st_init
  | 2 -> s.state <- st_udp
  | _ -> s.state <- st_closed

(* a UDP socket bound to its port (not yet): its reader started *)
let udp_bind t i =
  let s = t.s.(i) in
  (* (68, DHCP's client port: MyNOS's own client holds it; its answers
     come from here, dhcp_reply) *)
  if s.state = st_udp && s.fd < 0 && port16 s.port <> 68 then
    match Net.call (net t) (Net.Udp_bind (port16 s.port)) with
    | fd -> s.fd <- fd; start_reader t i
    | exception e -> t.log ("w5100: UDP port " ^ string_of_int (port16 s.port) ^ ": " ^ Printexc.to_string e)

(* DHCP answered (a datagram to port 67, [d]): BOOTREPLY, its message type
   the answer's (DISCOVER 1: OFFER 2; REQUEST 3: ACK 5), MyNOS's address,
   mask, gateway (the server, as far as the machine knows) and DNS; into
   the socket's ring as from the gateway's port 67 *)
let dhcp_reply t s d =
  let len = String.length d in
  if len >= 240 && d.[0] = '\001' then begin
    let rec mtype o = if o + 2 > len then 0 else match Char.code d.[o] with
      | 255 -> 0 | 0 -> mtype (o + 1)
      | 53 when o + 2 < len -> Char.code d.[o + 2]
      | _ -> mtype (o + 2 + Char.code d.[o + 1]) in
    let ans = match mtype 240 with 1 -> 2 | 3 -> 5 | _ -> 0 in
    if ans <> 0 then
      match Net.call (net t) Net.Config with
      | exception e -> t.log ("w5100: DHCP: " ^ Printexc.to_string e)
      | c ->
        let ip a = match List.map int_of_string (String.split_on_char '.' a) with
          | [ w; x; y; z ] -> String.init 4 (fun k -> Char.chr (List.nth [ w; x; y; z ] k))
          | _ -> "\000\000\000\000" | exception _ -> "\000\000\000\000" in
        let b = Bytes.make 240 '\000' in
        Bytes.set b 0 '\002'; Bytes.set b 1 '\001'; Bytes.set b 2 '\006';
        Bytes.blit_string d 4 b 4 4;                      (* xid *)
        Bytes.blit_string d 10 b 10 2;                    (* flags *)
        Bytes.blit_string (ip c.Net.address) 0 b 16 4;    (* yiaddr *)
        Bytes.blit_string (ip c.Net.gateway) 0 b 20 4;    (* siaddr *)
        Bytes.blit_string d 28 b 28 16;                   (* chaddr *)
        Bytes.blit_string "\099\130\083\099" 0 b 236 4;  (* the magic cookie *)
        let opt k v = String.make 1 (Char.chr k) ^ String.make 1 (Char.chr (String.length v)) ^ v in
        let o = opt 53 (String.make 1 (Char.chr ans)) ^ opt 54 (ip c.Net.gateway) ^ opt 1 (ip c.Net.netmask)
                ^ opt 3 (ip c.Net.gateway) ^ opt 6 (ip c.Net.dns) ^ opt 51 "\000\001\081\128" ^ "\255" in
        let reply = Bytes.to_string b ^ o in
        let h = Bytes.create 8 in
        Bytes.blit_string (ip c.Net.gateway) 0 h 0 4;
        Bytes.set_uint16_be h 4 67; Bytes.set_uint16_be h 6 (String.length reply);
        if 0x800 - s.rx_rsr >= 8 + String.length reply then begin
          put_rx s (Bytes.to_string h ^ reply);
          if ans = 5 then t.log ("w5100: DHCP: " ^ c.Net.address ^ " given (MyNOS's own)")
        end
  end

let cmd_connect t i =
  let s = t.s.(i) in
  if s.state = st_init then begin
    s.state <- st_synsent;
    let g = s.gen and a = addr s.dip and p = port16 s.dport in
    ignore (Thread.create (fun () ->
        let n = Net.connect () in
        match Net.call n (Net.Connect (a, p)) with
        | fd -> with_lock t (fun () ->
            if s.gen = g then begin s.fd <- fd; s.state <- st_established; s.ir <- s.ir lor 0x01; start_reader t i end
            else (try Net.call n (Net.Close fd) with _ -> ()))
        | exception e -> with_lock t (fun () ->
            t.log (Printf.sprintf "w5100: %s:%d: %s" a p (Printexc.to_string e));
            if s.gen = g then begin s.state <- st_closed; s.ir <- s.ir lor 0x08 end)) ())
  end

let cmd_listen t i =
  let s = t.s.(i) in
  if s.state = st_init then
    match Net.call (net t) (Net.Listen (port16 s.port)) with
    | lfd ->
      s.lfd <- lfd; s.state <- st_listen;
      let g = s.gen in
      ignore (Thread.create (fun () ->
          let n = Net.connect () in
          match Net.call n (Net.Accept lfd) with
          | fd, _, _ -> with_lock t (fun () ->
              if s.gen = g then begin
                (try Net.call n (Net.Close lfd) with _ -> ());
                s.lfd <- -1; s.fd <- fd; s.state <- st_established; s.ir <- s.ir lor 0x01; start_reader t i end
              else (try Net.call n (Net.Close fd) with _ -> ()))
          | exception _ -> ()) ())
    | exception e -> t.log ("w5100: listen " ^ string_of_int (port16 s.port) ^ ": " ^ Printexc.to_string e);
      s.state <- st_closed; s.ir <- s.ir lor 0x08

(* what lies in the transmit ring from TX_RR to TX_WR *)
let pending s =
  let n = (s.tx_wr - s.tx_rr) land 0xFFFF in
  String.init n (fun k -> Bytes.get s.tx ((s.tx_rr + k) land 0x7FF))

let cmd_send t i =
  let s = t.s.(i) in
  let data = pending s in
  (match s.state with
   | x when x = st_established || x = st_close_wait ->
     (try ignore (Net.call (net t) (Net.Send (s.fd, data))) with e -> t.log ("w5100: send: " ^ Printexc.to_string e))
   | x when x = st_udp && port16 s.dport = 67 -> dhcp_reply t s data
   | x when x = st_udp ->
     udp_bind t i;
     if s.fd >= 0 then
       (try ignore (Net.call (net t) (Net.Send_to (s.fd, addr s.dip, port16 s.dport, data)))
        with e -> t.log ("w5100: sendto: " ^ Printexc.to_string e))
   | _ -> ());
  s.tx_rr <- s.tx_wr; s.last_send <- s.tx_wr;
  s.ir <- s.ir lor 0x10

let cmd_recv s =
  let taken = (s.rx_rd - s.old_rx_rd) land 0xFFFF in
  s.rx_rsr <- max 0 (s.rx_rsr - taken);
  s.old_rx_rd <- s.rx_rd

let command t i c =
  let s = t.s.(i) in
  match c with
  | 0x01 -> cmd_open t i
  | 0x02 -> cmd_listen t i
  | 0x04 -> cmd_connect t i
  | 0x08 -> if s.state = st_established || s.state = st_close_wait then begin
      close_fds t s; s.state <- st_closed; s.ir <- s.ir lor 0x02 end
  | 0x10 -> close_fds t s; s.state <- st_closed
  | 0x20 -> cmd_send t i
  | 0x40 -> cmd_recv s
  | _ -> ()

let hi v = (v lsr 8) land 0xFF and lo v = v land 0xFF

let read t reg =
  with_lock t (fun () ->
      if reg < 0x30 then
        match reg with
        | 0 -> 0
        | r when r >= 0x01 && r <= 0x04 -> Bytes.get_uint8 t.gw (r - 1)
        | r when r >= 0x05 && r <= 0x08 -> Bytes.get_uint8 t.sub (r - 5)
        | r when r >= 0x09 && r <= 0x0E -> Bytes.get_uint8 t.sha (r - 9)
        | r when r >= 0x0F && r <= 0x12 -> Bytes.get_uint8 t.sip (r - 0x0F)
        | 0x16 -> 0xEF
        | 0x1A | 0x1B -> 0x55
        | _ -> 0xFF
      else if reg >= 0x400 && reg < 0x800 then begin
        let s = t.s.((reg lsr 8) - 4) in
        match reg land 0xFF with
        | 0x00 -> s.mode land 0x0F | 0x01 -> 0 | 0x02 -> s.ir | 0x03 -> s.state
        | 0x04 -> Bytes.get_uint8 s.port 0 | 0x05 -> Bytes.get_uint8 s.port 1
        | r when r >= 0x0C && r <= 0x0F -> Bytes.get_uint8 s.dip (r - 0x0C)
        | 0x10 -> Bytes.get_uint8 s.dport 0 | 0x11 -> Bytes.get_uint8 s.dport 1
        | 0x20 -> hi (0x800 - ((s.tx_wr - s.tx_rr) land 0xFFFF)) | 0x21 -> lo (0x800 - ((s.tx_wr - s.tx_rr) land 0xFFFF))
        | 0x22 -> hi s.tx_rr | 0x23 -> lo s.tx_rr
        | 0x24 -> hi s.tx_wr | 0x25 -> lo s.tx_wr
        | 0x26 -> hi s.rx_rsr | 0x27 -> lo s.rx_rsr
        | 0x28 -> hi s.rx_rd | 0x29 -> lo s.rx_rd
        | _ -> 0xFF
      end
      else if reg >= 0x6000 && reg < 0x8000 then Bytes.get_uint8 t.s.((reg - 0x6000) / 0x800).rx (reg land 0x7FF)
      else if reg >= 0x4000 && reg < 0x6000 then Bytes.get_uint8 t.s.((reg - 0x4000) / 0x800).tx (reg land 0x7FF)
      else 0xFF)

let write t reg b =
  with_lock t (fun () ->
      if reg < 0x30 then
        match reg with
        | 0 -> if b land 0x80 <> 0 then Array.iteri (fun i s -> close_fds t s; t.s.(i) <- { (new_sock ()) with gen = s.gen + 1 }) t.s
        | r when r >= 0x01 && r <= 0x04 -> Bytes.set_uint8 t.gw (r - 1) b
        | r when r >= 0x05 && r <= 0x08 -> Bytes.set_uint8 t.sub (r - 5) b
        | r when r >= 0x09 && r <= 0x0E -> Bytes.set_uint8 t.sha (r - 9) b
        | r when r >= 0x0F && r <= 0x12 -> Bytes.set_uint8 t.sip (r - 0x0F) b
        | _ -> ()
      else if reg >= 0x400 && reg < 0x800 then begin
        let i = (reg lsr 8) - 4 in
        let s = t.s.(i) in
        let r = reg land 0xFF in
        (* (Sn_PORT's two bytes after OPEN: a UDP socket bound there) *)
        if r = 0x04 || r = 0x05 then begin
          s.port_w <- s.port_w + 1;
          if s.port_w = 2 then begin s.port_w <- 0; Bytes.set_uint8 s.port (r - 4) b; udp_bind t i end
        end else s.port_w <- 0;
        match r with
        | 0x00 -> s.mode <- b
        | 0x01 -> command t i b
        | 0x02 -> s.ir <- s.ir land lnot b
        | 0x04 -> Bytes.set_uint8 s.port 0 b | 0x05 -> Bytes.set_uint8 s.port 1 b
        | r when r >= 0x0C && r <= 0x0F -> Bytes.set_uint8 s.dip (r - 0x0C) b
        | 0x10 -> Bytes.set_uint8 s.dport 0 b | 0x11 -> Bytes.set_uint8 s.dport 1 b
        | 0x24 -> s.tx_wr <- (s.tx_wr land 0xFF) lor (b lsl 8)
        | 0x25 -> s.tx_wr <- (s.tx_wr land 0xFF00) lor b
        | 0x28 -> s.rx_rd <- (s.rx_rd land 0xFF) lor (b lsl 8)
        | 0x29 -> s.rx_rd <- (s.rx_rd land 0xFF00) lor b
        | _ -> ()
      end
      else if reg >= 0x4000 && reg < 0x6000 then Bytes.set_uint8 t.s.((reg - 0x4000) / 0x800).tx (reg land 0x7FF) b
      else ())

(* the machine reset: every socket closed *)
let reset t = with_lock t (fun () -> Array.iteri (fun i s -> close_fds t s; t.s.(i) <- { (new_sock ()) with gen = s.gen + 1 }) t.s)
