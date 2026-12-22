(* Gblink: the Game Boy's link cable between two CamlBoys (mynos-wsnk, the
   owner's, 2026-12-22), over MyNOS's TCP (module Net): one waits for its
   partner on a port ([listen]), the other connects to it ([connect]), on
   the same machine (127.0.0.1) or another.

   The cable carries whole bytes, as the Game Boy's serial port moves
   them: two bytes a message, 'M' and the byte of the side whose clock
   runs the transfer (its SC 0x81), 'R' and the other's byte that answers
   it (its SB, if a transfer waited on the external clock; 0xFF, the line
   high, if none did). The side whose clock runs waits for the answer (the
   emulation stopped meanwhile, as the transfer is a moment on the Game
   Boy: on one machine a fraction of a millisecond, across a network its
   round trip); a second at most, then 0xFF, as with no cable.

   A thread reads the cable: an 'M' it answers at once through the serial
   port (Serial_port's [receive]: the shift register runs on the cable's
   clock, whatever the CPU does, a paused emulator too); an 'R' wakes the
   side waiting for it. Both clocks at once (each side's 'M' crossing the
   other's): each answers 0xFF (its own transfer on its own clock), as
   two Game Boys both driving the line. Net's calls from two threads: each
   its own connection to netd. *)

type t = {
  send_net : Net.t;                     (* the emulation's: its sends *)
  sock : int;
  lock : Mutex.t;
  replied : Condition.t;
  mutable reply : int option;           (* an 'R' come in *)
  mutable waiting : bool;               (* our clock's transfer waiting for its 'R' *)
  mutable receiver : (int -> int) option;   (* the serial port's: their byte in, ours out *)
  mutable closed : bool;
}

let port_default = 7174

let send t tag b =
  if not t.closed then
    try ignore (Net.call t.send_net (Net.Send (t.sock, Printf.sprintf "%c%c" tag (Char.chr (b land 0xFF)))))
    with _ -> t.closed <- true

(* the reading thread: its own connection to netd, two bytes a message *)
let reader t =
  let net = Net.connect () in
  let buf = Buffer.create 4 in
  let rec loop () =
    match Net.call net (Net.Recv (t.sock, 64)) with
    | "" -> ()
    | s ->
      Buffer.add_string buf s;
      while Buffer.length buf >= 2 do
        let m = Buffer.sub buf 0 2 in
        let rest = Buffer.sub buf 2 (Buffer.length buf - 2) in
        Buffer.clear buf; Buffer.add_string buf rest;
        let b = Char.code m.[1] in
        Mutex.lock t.lock;
        (match m.[0] with
         | 'R' -> t.reply <- Some b; Condition.broadcast t.replied; Mutex.unlock t.lock
         | 'M' ->
           Mutex.unlock t.lock;
           send t 'R' (match t.receiver with Some f -> f b | None -> 0xFF)
         | _ -> Mutex.unlock t.lock)
      done;
      loop ()
    | exception _ -> ()
  in
  loop ();
  Mutex.lock t.lock; t.closed <- true; Condition.broadcast t.replied; Mutex.unlock t.lock

let make sock =
  let t = { send_net = Net.connect (); sock; lock = Mutex.create (); replied = Condition.create ();
            reply = None; waiting = false; receiver = None; closed = false } in
  ignore (Thread.create reader t);
  t

(* the partner that connects to [port]: the cable's end, its address *)
let listen ?(port = port_default) () =
  let net = Net.connect () in
  let l = Net.call net (Net.Listen port) in
  let s, addr, _ = Net.call net (Net.Accept l) in
  (try Net.call net (Net.Close l) with _ -> ());
  make s, addr

let connect ?(port = port_default) host =
  let net = Net.connect () in
  let addr = if String.length host > 0 && host.[0] >= '0' && host.[0] <= '9' then host else Net.call net (Net.Resolve host) in
  make (Net.call net (Net.Connect (addr, port)))

let closed t = t.closed

(* a second at most for the answer: Condition has no timeout here, so the
   wait is in short sleeps *)
let exchange t b =
  if t.closed then 0xFF
  else begin
    Mutex.lock t.lock; t.reply <- None; t.waiting <- true; Mutex.unlock t.lock;
    send t 'M' b;
    let deadline = Mynos.uptime () +. 1. in
    let rec wait () =
      Mutex.lock t.lock;
      let r = t.reply and c = t.closed in
      Mutex.unlock t.lock;
      match r with
      | Some x -> x
      | None when c || Mynos.uptime () > deadline -> 0xFF
      | None -> Thread.delay 0.0002; wait ()
    in
    let r = wait () in
    Mutex.lock t.lock; t.waiting <- false; t.reply <- None; Mutex.unlock t.lock;
    r
  end

let serial_link t = { Serial_port.exchange = exchange t; set_receiver = (fun r -> t.receiver <- r) }

let close t =
  t.closed <- true;
  (try Net.call t.send_net (Net.Close t.sock) with _ -> ())
