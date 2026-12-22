(* The Spectranet (mynos-rpxa, mynos-d8kj; the owner's, 2026-12-22): a
   ZX Spectrum's Ethernet card, its W5100 (W5100: packages/retro, its
   sockets MyNOS's), 128 KB of flash (an AMD Am29F010: its firmware) and
   128 KB of RAM, in 4 KB pages over the ROM while it is paged in. Fuse's
   peripherals/spectranet.c and flash/am29f010.c as the reference for the
   behaviour; our own code.

   Paged in, 0x0000-0x3FFF hold: flash page 0 (0x0000), page A (0x1000)
   and page B (0x2000), as ports 0x003B and 0x013B choose them, and RAM
   page 0xC0 (0x3000). Pages 0x00-0x1F are the flash, 0x40-0x47 the
   W5100's registers and buffers (its 32 KB), 0xC0-0xDF the RAM; others
   read 0xFF. In at reset (its firmware boots), at a fetch from 0x0008 or
   0x3FF8-0x3FFF, at its NMI (the programmable trap: port 0x023B, two
   bytes, armed by port 0x033B's bit 3); out after the instruction at
   0x007C; by port 0x033B's bit 0 (in; out only if it was put in so).
   Its NMI once, till the RETN that ends it.

   The flash: every write while it is in is the chip's command too (its
   address through page B), as the real card's; the programming, sector
   and chip erasing, the chip's ID. Its firmware the user's, put in by
   the official installer (installer.tap), and kept in a file (the front
   end's): none there, the card as with its disable jumper on (never in
   at reset, no traps) so that the installer can run. *)

let flash_size = 0x20000

type t = {
  flash : Bytes.t;
  ram : Bytes.t;
  w : W5100.t;
  mutable page_a : int;
  mutable page_b : int;
  mutable paged : bool;
  mutable via_io : bool;                (* paged in by port 0x033B: out the same way *)
  mutable trap : int;
  mutable trap_on : bool;
  mutable trap_msb : bool;              (* the trap's next byte its high one *)
  mutable nmi_ff : bool;                (* its NMI taken, no other till RETN *)
  mutable fstate : int;                 (* the flash's commands: 0 none, 2-6 their cycles, 7 a byte to program, 8 its ID *)
  mutable dirty : bool;                 (* the flash written since it was kept *)
  mutable enabled : bool;               (* firmware in it (at the last reset): in at reset, its traps *)
}

let create () =
  { flash = Bytes.make flash_size '\255'; ram = Bytes.make 0x20000 '\000'; w = W5100.create ();
    page_a = 0xFF; page_b = 0xFF; paged = false; via_io = false; trap = 0; trap_on = false;
    trap_msb = false; nmi_ff = false; fstate = 0; dirty = false; enabled = false }

let has_firmware t = Bytes.get t.flash 0 <> '\255'

(* the flash, given (the file's: 128 KB, else none) or taken (to keep) *)
let set_flash t s =
  Bytes.fill t.flash 0 flash_size '\255';
  if String.length s = flash_size then Bytes.blit_string s 0 t.flash 0 flash_size;
  t.dirty <- false

let is_w5100 p = p >= 0x40 && p < 0x48

(* slot n's page (0x0000, 0x1000, 0x2000, 0x3000) *)
let page_of t n = match n with 0 -> 0x00 | 1 -> t.page_a | 2 -> t.page_b | _ -> 0xC0

(* slot n into the machine's memory: a page's contents (the W5100's read
   by [read], live) *)
let blit_slot t mem n =
  let p = page_of t n in
  if p < 0x20 then Bytes.blit t.flash (p * 0x1000) mem (n * 0x1000) 0x1000
  else if p >= 0xC0 && p < 0xE0 then Bytes.blit t.ram ((p - 0xC0) * 0x1000) mem (n * 0x1000) 0x1000
  else Bytes.fill mem (n * 0x1000) 0x1000 '\255'

let blit t mem = for n = 0 to 3 do blit_slot t mem n done

(* reads that are not the memory's bytes: a W5100 page in A or B, or the
   flash showing its ID; the machine's bus then [read]'s *)
let live t = t.paged && (is_w5100 t.page_a || is_w5100 t.page_b || t.fstate = 8)

let read t mem a =
  if a < 0x4000 then begin
    let p = page_of t (a lsr 12) in
    if is_w5100 p then W5100.read t.w (((p - 0x40) lsl 12) lor (a land 0xFFF))
    else if t.fstate = 8 && p < 0x20 then
      (match a land 0xFF with 0 -> 0x01 | 1 -> 0x20 | 2 -> 0x00 | _ -> 0xFF)   (* AMD, the Am29F010B, unprotected *)
    else Char.code (Bytes.unsafe_get mem a)
  end else Char.code (Bytes.unsafe_get mem a)

(* the flash's own bytes changed at [off] ([len] of them): where its
   pages are in, the machine's memory too *)
let flash_shown t mem off len =
  for n = 0 to 2 do
    let p = page_of t n in
    if p < 0x20 && off < (p + 1) * 0x1000 && off + len > p * 0x1000 then blit_slot t mem n
  done

(* a write as the flash's command (Am29F010: page B's flash page, its
   address within the 16 KB sector; the commands' addresses 11 bits) *)
let flash_write t mem a v =
  let pb = t.page_b in
  if pb < 0x20 then begin
    let sector = pb / 4 and addr = (pb mod 4) * 0x1000 + (a land 0xFFF) in
    let fa = addr land 0x7FF in
    (match t.fstate with
     | 0 -> if fa = 0x555 && v = 0xAA then t.fstate <- 2
     | 2 -> t.fstate <- (if fa = 0x2AA && v = 0x55 then 3 else 0)
     | 3 -> t.fstate <- (if fa <> 0x555 then 0 else match v with 0xA0 -> 7 | 0x80 -> 4 | 0x90 -> 8 | _ -> 0)
     | 4 -> t.fstate <- (if fa = 0x555 && v = 0xAA then 5 else 0)
     | 5 -> t.fstate <- (if fa = 0x2AA && v = 0x55 then 6 else 0)
     | 6 ->
       if fa = 0x555 && v = 0x10 then begin
         Bytes.fill t.flash 0 flash_size '\255'; t.dirty <- true; flash_shown t mem 0 flash_size
       end else if v = 0x30 then begin
         Bytes.fill t.flash (sector * 0x4000) 0x4000 '\255'; t.dirty <- true; flash_shown t mem (sector * 0x4000) 0x4000
       end;
       t.fstate <- 0
     | 7 ->
       let off = sector * 0x4000 + addr in
       Bytes.set t.flash off (Char.chr v); t.dirty <- true; flash_shown t mem off 1;
       t.fstate <- 0
     | _ -> ());
    if v = 0xF0 then t.fstate <- 0
  end

(* a write to 0x0000-0x3FFF while it is in: the flash's command, then the
   W5100's register or the RAM (the flash's bytes only by its commands) *)
let write t mem a v =
  flash_write t mem a v;
  let p = page_of t (a lsr 12) in
  if is_w5100 p then W5100.write t.w (((p - 0x40) lsl 12) lor (a land 0xFFF)) v
  else if p >= 0xC0 && p < 0xE0 then begin
    Bytes.set t.ram ((p - 0xC0) * 0x1000 + (a land 0xFFF)) (Char.chr v);
    Bytes.unsafe_set mem a (Char.unsafe_chr v)
  end

(* its ports (the whole 16 bits): [Some v] its own *)
let port_in t ~border ~p7ffd port =
  match port land 0xFFFF with
  | 0x023B -> Some 0x03                 (* the CPLD's version *)
  | 0x033B -> Some ((border land 7) lor (if t.trap_on then 0x08 else 0) lor (if p7ffd land 8 <> 0 then 0x10 else 0))
  | _ -> None

(* an OUT: true if its own; [remap] the memory again (a page changed, in
   or out) *)
let port_out t port v ~remap =
  match port land 0xFFFF with
  | 0x003B -> t.page_a <- v; if t.paged then remap (); true
  | 0x013B -> t.page_b <- v; if t.paged then remap (); true
  | 0x023B ->
    if t.trap_msb then t.trap <- (t.trap land 0xFF) lor (v lsl 8) else t.trap <- (t.trap land 0xFF00) lor v;
    t.trap_msb <- not t.trap_msb; true
  | 0x033B ->
    if v land 1 <> 0 then begin
      if not t.paged then begin t.paged <- true; t.via_io <- true; remap () end
    end else if t.via_io && t.paged then begin t.paged <- false; t.via_io <- false; remap () end;
    t.trap_on <- v land 8 <> 0; true
  | _ -> false

(* the machine reset (its button: Fuse's hard reset): its pages, its trap,
   the W5100's sockets; in, if it has firmware *)
let reset t =
  t.page_a <- 0xFF; t.page_b <- 0xFF; t.trap <- 0; t.trap_on <- false; t.trap_msb <- false;
  t.nmi_ff <- false; t.fstate <- 0; t.via_io <- false;
  t.enabled <- has_firmware t;
  t.paged <- t.enabled;
  W5100.reset t.w
