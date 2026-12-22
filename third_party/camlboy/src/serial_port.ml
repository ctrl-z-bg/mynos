open Uints

(* MyNOS (2026-12-22, mynos-wsnk): the transfer as the DMG does it. SC
   0x81 (start, internal clock): eight bits at 8192 Hz, 1024 machine
   cycles, then SB holds the byte that came in (0xFF with no cable: the
   line stays high), SC's bit 7 clears and the serial interrupt is
   requested. SC 0x80 (start, external clock): the transfer is the other
   Game Boy's clock, whenever it comes (the cable calls [receive], from
   its own thread, as the shift register runs on the cable's clock
   whatever the CPU does): SB answers it and takes its byte, the same
   interrupt; no transfer started, the line high (0xFF). *)

type link = {
  exchange : int -> int;                   (** our clock: our byte out, theirs back (0xFF none) *)
  set_receiver : (int -> int) option -> unit;  (** their clock: what answers it, given to the cable *)
}

type t = {
  sb : Mmap_register.t;         (* Serial transfer data *)
  sc : Mmap_register.t;         (* Serial transfer control *)
  print_serial_port : bool;
  ic : Interrupt_controller.t;
  mutable left : int;           (* machine cycles to the end of our clock's transfer (0: none) *)
  mutable link : link option;
}

let create ~sb ~sc ~ic ?(print_serial_port = false) () =
  { sb; sc; print_serial_port; ic; left = 0; link = None }

let sc_value t = Uint8.to_int (Mmap_register.peek t.sc)
let sb_value t = Uint8.to_int (Mmap_register.peek t.sb)

let finish t byte =
  Mmap_register.write_byte t.sb ~addr:(Uint16.of_int 0xFF01) ~data:(Uint8.of_int byte);
  Mmap_register.write_byte t.sc ~addr:(Uint16.of_int 0xFF02) ~data:(Uint8.of_int (sc_value t land 0x7F));
  Interrupt_controller.request t.ic Interrupt_controller.Serial_port

let read_byte t addr =
  match addr with
  | _ when Mmap_register.accepts t.sb addr -> Mmap_register.read_byte t.sb addr
  | _ when Mmap_register.accepts t.sc addr ->
    (* (the DMG's unused bits read as 1) *)
    Uint8.(Mmap_register.read_byte t.sc addr lor of_int 0x7E)
  | _ -> failwith "invalid addr"

let write_byte t ~addr ~data =
  match addr with
  | _ when Mmap_register.accepts t.sb addr -> Mmap_register.write_byte t.sb ~addr ~data
  | _ when Mmap_register.accepts t.sc addr ->
    Mmap_register.write_byte t.sc ~addr ~data;
    if t.print_serial_port && Uint8.(data = of_int 0x81) then begin
      Printf.printf "%c" Uint8.(Mmap_register.peek t.sb |> to_int |> Char.unsafe_chr);
      flush_all ();
    end;
    let d = Uint8.to_int data in
    t.left <- (if d land 0x81 = 0x81 then 1024 else 0)
  | _ -> failwith "invalid addr"

let run t ~mcycles =
  if t.left > 0 then begin
    t.left <- t.left - mcycles;
    if t.left <= 0 then begin
      t.left <- 0;
      let theirs = match t.link with Some l -> l.exchange (sb_value t) | None -> 0xFF in
      finish t theirs
    end
  end

(* the other's clock, a byte of theirs: ours waiting on it answers and
   takes theirs; none waiting, the line high *)
let receive t b =
  if sc_value t land 0x81 = 0x80 then begin let ours = sb_value t in finish t b; ours end
  else 0xFF

(* the cable plugged in (or out): it answers their clock with [receive] *)
let set_link t l =
  Option.iter (fun (o : link) -> o.set_receiver None) t.link;
  t.link <- l;
  Option.iter (fun (n : link) -> n.set_receiver (Some (receive t))) l

let accepts t addr =
  Mmap_register.accepts t.sb addr || Mmap_register.accepts t.sc addr
