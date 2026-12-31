(* A ZX Spectrum 48K or 128K (spectrum.mli). Memory: 64 KB, the ROM in the first
   16 (writes there ignored). Port 0xFE (any even port): the keyboard's
   half-rows and EAR in, the border, MIC and the beeper out. Port 0x1F: a
   Kempston joystick, none held. Others read the floating bus: the byte
   the ULA fetches then, 0xFF in the border (Ula.floating). Port 0x2F out: a debug port that
   is not the Spectrum's, ASCII for the tests (Zeta's log, as the MSX's
   openMSX debugdevice); a real machine ignores it.

   A frame: 69,888 T-states; /INT for its first 32: asked again after
   each instruction while it lasts and the CPU has not taken it (EI just
   done). [ft]: the T-states into the frame.

   The 128K (a 32 KB ROM: its two): 70,908 T-states a frame, /INT 36;
   eight banks of 16 KB, 5 at 0x4000, 2 at 0x8000, one at 0xC000 that port
   0x7FFD chooses (bits 0-2; bit 3 the screen shown, bank 5 or 7; bit 4
   the ROM; bit 5 locks it until a reset); its AY on 0xFFFD (select, read)
   and 0xBFFD (write). The 64 KB the CPU sees stay one array, the bank at
   0xC000 copied in and out at each change; a bank 2 or 5 paged at 0xC000
   too is in two places, a write to either made to both ([alias]). *)

let frame_t = 69888
let int_len = 32

type stop =
  | Frame_done
  | Breakpoint of int
  | Watch of int * int

(* an RZX playing (Rzx): its frames, the one playing, its fetches so far
   (the bus's M1 reads: the R register's increments, the interrupt's not),
   its port values used; port reads past a frame's values (out of step:
   the live machine's answer) and frames whose values were not all read *)
type rzx_play = {
  rec_frames : Rzx.frame array;
  creator : string;
  mutable fi : int;
  mutable fetched : int;
  mutable inp : int;
  mutable misses : int;
  mutable unread : int;
  mutable first_off : int;              (* the first frame out of step, -1 none *)
  mutable active : bool;
}

(* an RZX being recorded: its snapshot (.z80), the frames so far (each
   its fetches, its port values: the file's layout), this frame's *)
type rzx_rec = {
  snap : string;
  start_ft : int;                       (* the T-states into the frame at its start *)
  frames_data : Buffer.t;
  mutable nframes : int;
  mutable rfetched : int;
  rins : Buffer.t;
}

(* the joystick a game controller is (set_joystick) *)
type joystick = [ `None | `Kempston | `Cursor | `Sinclair1 | `Sinclair2 ]

type t = {
  mem : Bytes.t;
  z : Z80.t;
  mutable direct : Z80.bus;             (* the bus under the RZX's and the watchpoints': [plain], or [snet_bus] *)
  plain : Z80.bus;
  snet_bus : Z80.bus;                   (* reads through the Spectranet (its W5100, its flash's ID) while they show *)
  mutable watch_f : (int -> bool -> bool) option;
  snet : Spectranet.t;                  (* a Spectranet (mynos-rpxa) *)
  snet_fw : unit -> string;             (* its flash, kept (none: "") *)
  snet_keep : string -> unit;
  mutable snet_on : bool;
  mutable last_fe : int;                (* port 0xFE's last byte (the Spectranet's control port reads its border) *)
  ula : Ula.t;
  beeper : Beeper.t;
  kb : Keyboard.t;                      (* the window's keys *)
  kq : Keyboard.t;                      (* emu/1's, from [keys_queue] *)
  kp : Keyboard.t;                      (* a game controller's keys (set_pad) *)
  mutable kempston : int;               (* its Kempston bits: right 1, left 2, down 4, up 8, fire 16 *)
  mutable joy : joystick;               (* the joystick a controller is (set_joystick) *)
  keys_queue : (Keyboard.key list * int) Queue.t;
  mutable key_now : (Keyboard.key list * int) option;   (* held, frames left *)
  mutable key_gap : int;                (* frames let go after a group *)
  mutable ft : int;
  mutable int_taken : bool;             (* this frame's interrupt *)
  mutable frame : int;
  mutable ear_out : int;                (* bit 4 last written: EAR read back *)
  mutable tape : Tape.t option;
  mutable instant : bool;               (* the ROM's loads at once (Tape.trap's); else every block a signal *)
  if1 : If1.t option;                   (* an Interface 1 and its Microdrives (mynos-sae0) *)
  mutable if1_on : bool;                (* attached: its ROM paged, its ports answered *)
  divide : Divide.t;                    (* a DivIDE (mynos-dlo6) *)
  divide_fw : unit -> string;           (* its firmware, looked for when it is attached *)
  mutable divide_on : bool;
  mutable watch_hit : int;              (* an address a watchpoint saw, -1 none *)
  font : (string, string) Hashtbl.t;    (* the ROM's characters, as cells *)
  dbg : Buffer.t;                       (* port 0x2F's text since debug_output *)
  m128 : bool;
  flen : int;                           (* T-states a frame *)
  ilen : int;                           (* of /INT *)
  roms : string array;                  (* a 128K's two *)
  banks : Bytes.t array;                (* a 128K's eight; 2, 5 and the paged one are in mem *)
  mutable port_7ffd : int;
  mutable paged : int;                  (* the bank at 0xC000 *)
  alias : int ref;                      (* 2 or 5 paged: its other place, 0x8000 or 0x4000; else 0 *)
  ay : Ay8910.t;                        (* a 128K's sound (a 48K's: never written) *)
  mutable rzx : rzx_play option;        (* a recording played (and played out: kept for rzx_report) *)
  mutable recording : rzx_rec option;   (* a recording being made *)
  mutable contended : bool;             (* memory and I/O contention (mynos-frmu): on by default *)
  mutable ulaplus : bool;               (* ULAplus's ports answered (mynos-4zav.10): on by default *)
}

let peek_b t a = Char.code (Bytes.unsafe_get t.mem a)

(* the T-state into the frame of the bus cycle now: with contention, as
   the core times it within the instruction; else its start *)
let at t = t.ft + Z80.now t.z - Z80.tstates t.z

(* the bus: memory at once; the ports through the machine, which is made
   after it ([t_ref] set then) *)
(* the screen shown: bank 5 (at 0x4000), or a 128K's bank 7 *)
let shown t =
  if t.m128 && t.port_7ffd land 8 <> 0 then
    (if t.paged = 7 then t.mem, 0xC000 else t.banks.(7), 0)
  else t.mem, 0x4000

let flash t = t.frame land 16 <> 0

(* the picture composed up to now, before the screen changes *)
let beam t =
  let mem, base = shown t in
  Ula.catch_up t.ula mem ~base ~flash:(flash t) ~tstate:t.ft

(* what 0x0000-0x3FFF hold: the DivIDE's memory (mapped), the Interface
   1's ROM (its 8 KB twice), or the machine's ROM *)
let low t =
  if t.snet_on && t.snet.Spectranet.paged then Spectranet.blit t.snet t.mem
  else if t.divide_on && Divide.mapped t.divide then Bytes.blit (Divide.page t.divide) 0 t.mem 0 0x4000
  else match t.if1 with
    | Some i when i.If1.active ->
      Bytes.blit_string i.If1.rom 0 t.mem 0 8192; Bytes.blit_string i.If1.rom 0 t.mem 8192 8192
    | _ -> Bytes.blit_string t.roms.(if t.m128 then (t.port_7ffd lsr 4) land 1 else 0) 0 t.mem 0 16384

(* the Spectranet's reads (its W5100, its flash's ID) through the bus
   only while they show: [direct] the bus that reads through it, the RZX's
   and the watchpoints' over it again (rebus, set_watch's); else the plain
   one, a read the memory's byte as ever *)
let rebus = ref (fun (_ : t) -> ())
let snet_rebus t =
  let want = if t.snet_on && Spectranet.live t.snet then t.snet_bus else t.plain in
  if t.direct != want then begin t.direct <- want; !rebus t end

(* the 16 KB pages contended (bit p: p * 0x4000): 0x4000's, and a
   128K's odd bank at 0xC000 *)
let cpages t = if t.m128 && t.paged land 1 = 1 then 0b1010 else 0b0010

(* port 0x7FFD: the bank at 0xC000 (the one that was there copied back),
   the screen, the ROM; locked once bit 5 is set *)
let page t v =
  if t.port_7ffd land 0x20 = 0 then begin
    beam t;
    let bank = v land 7 in
    if bank <> t.paged then begin
      (match t.paged with
       | 5 -> Bytes.blit t.mem 0xC000 t.mem 0x4000 16384
       | 2 -> Bytes.blit t.mem 0xC000 t.mem 0x8000 16384
       | p -> Bytes.blit t.mem 0xC000 t.banks.(p) 0 16384);
      (match bank with
       | 5 -> Bytes.blit t.mem 0x4000 t.mem 0xC000 16384
       | 2 -> Bytes.blit t.mem 0x8000 t.mem 0xC000 16384
       | b -> Bytes.blit t.banks.(b) 0 t.mem 0xC000 16384);
      t.paged <- bank;
      if t.contended then Z80.set_contended_pages t.z (cpages t);
      t.alias := (match bank with 5 -> 0x4000 | 2 -> 0x8000 | _ -> 0)
    end;
    let rom_changed = (v lxor t.port_7ffd) land 0x10 <> 0 in
    t.port_7ffd <- v land 0x3F;
    if rom_changed then low t
  end

(* a bank's contents now, wherever it is *)
let bank t b =
  if b = 5 then Bytes.sub_string t.mem 0x4000 16384
  else if b = 2 then Bytes.sub_string t.mem 0x8000 16384
  else if b = t.paged then Bytes.sub_string t.mem 0xC000 16384
  else Bytes.to_string t.banks.(b)

let make_bus t_ref alias mem =
  let rd a = Char.code (Bytes.unsafe_get mem a) in
  let wr a v =
    if a < 0x4000 then begin
      match !t_ref with
      | Some t when t.snet_on && t.snet.Spectranet.paged -> Spectranet.write t.snet mem a v; snet_rebus t
      | Some t when t.divide_on && Divide.mapped t.divide ->
        if Divide.write t.divide a v then Bytes.unsafe_set mem a (Char.unsafe_chr v)
      | _ -> ()
    end else begin
      (* the screen (bank 5's, or a 128K's at 0xC000): the picture the
         beam composed up to now first *)
      if a < 0x5B00 || (a >= 0xC000 && a < 0xDB00) then
        (match !t_ref with Some t -> beam t | None -> ());
      let c = Char.unsafe_chr v in
      Bytes.unsafe_set mem a c;
      let al = !alias in
      if al <> 0 then
        if a >= 0xC000 then Bytes.unsafe_set mem (a - 0xC000 + al) c
        else if a >= al && a < al + 0x4000 then Bytes.unsafe_set mem (a - al + 0xC000) c
    end in
  let input port =
    match !t_ref with
    | None -> 0xFF
    | Some t ->
    if t.m128 && port land 0xC003 = 0xC001 then Ay8910.read t.ay
    else if port land 1 = 0 then
      (Keyboard.read t.kb (port lsr 8) land Keyboard.read t.kq (port lsr 8) land Keyboard.read t.kp (port lsr 8))
      lor 0xA0
      lor (match t.tape with
           | Some tp when Tape.playing tp -> if Tape.level tp then 0x40 else 0   (* EAR: the tape's signal *)
           | _ -> if t.ear_out <> 0 then 0x40 else 0)
    else if t.snet_on && port land 0xFF = 0x3B && port land 0xFC00 = 0 then
      (match Spectranet.port_in t.snet ~border:t.last_fe ~p7ffd:(if t.m128 then t.port_7ffd else 0) port with
       | Some v -> v | None -> 0xFF)
    else if port land 0xFF = 0x1F && t.joy = `Kempston then t.kempston
    else if t.if1_on && (port land 0xFF = 0xE7 || port land 0xFF = 0xEF || port land 0xFF = 0xF7) then
      (match t.if1, port land 0xFF with
       | Some i, 0xE7 -> If1.data_in i
       | Some i, 0xEF -> If1.status i
       | _ -> 0xFF)
    else if t.divide_on && port land 3 = 3 && port land 0xFF >= 0xA3 && port land 0xFF <= 0xBF then
      (match Divide.port_in t.divide (port land 0xFF) with Some v -> v | None -> 0xFF)
    else if t.ulaplus && port = 0xFF3B then Ula.plus_read t.ula
    else
      (* the floating bus: the IN's read (with contention, its T-state;
         else ~8 T-states into it) *)
      let mem, base = shown t in
      Ula.floating t.ula mem ~base ~tstate:(if t.contended then at t else t.ft + 8) in
  let output port v =
    match !t_ref with
    | None -> ()
    | Some t ->
    if port land 1 = 0 then begin
      t.last_fe <- v;
      let ts = at t in
      Ula.set_border t.ula ~tstate:ts (v land 7);
      t.ear_out <- v land 0x10;
      Beeper.level t.beeper ~tstate:ts (v land 0x10 <> 0)
    end
    else if port land 0xFF = 0x2F then Buffer.add_char t.dbg (Char.chr (v land 0xFF))
    else if t.snet_on && port land 0xFF = 0x3B && port land 0xFC00 = 0 then
      ignore (Spectranet.port_out t.snet port v ~remap:(fun () -> low t; snet_rebus t))
    else if t.if1_on && (port land 0xFF = 0xE7 || port land 0xFF = 0xEF || port land 0xFF = 0xF7) then
      (match t.if1, port land 0xFF with
       | Some i, 0xE7 -> If1.data_out i v
       | Some i, 0xEF -> If1.control i v
       | _ -> ())
    else if t.divide_on && (port land 0xFF = 0xE3 || (port land 3 = 3 && port land 0xFF >= 0xA3 && port land 0xFF <= 0xBF)) then
      ignore (Divide.port_out t.divide (port land 0xFF) v ~remap:(fun () -> low t))
    else if t.ulaplus && port = 0xBF3B then Ula.plus_select t.ula v
    else if t.ulaplus && port = 0xFF3B then begin beam t; Ula.plus_write t.ula v end
    else if t.m128 && port land 0x8003 = 0x0001 then page t v
    else if t.m128 && port land 0xC003 = 0xC001 then Ay8910.select t.ay v
    else if t.m128 && port land 0xC003 = 0x8001 then Ay8910.write t.ay ~tstate:(at t) v in
  Z80.{ fetch = rd; read = rd; write = wr; input; output }

(* the ROM's font (0x3D00: characters 32 to 127, 8 bytes each), as the
   cells of the screen show them, plain or inverse; in UTF-8, the
   Spectrum's own three (its 94, 96 and 127: an arrow, the pound, the
   copyright sign) *)
let font_of rom =
  let h = Hashtbl.create 256 in
  for c = 127 downto 32 do
    let cell = String.sub rom (0x3D00 + (c - 32) * 8) 8 in
    let text = match c with 94 -> "\u{2191}" | 96 -> "\u{a3}" | 127 -> "\u{a9}" | _ -> String.make 1 (Char.chr c) in
    Hashtbl.replace h cell text;
    Hashtbl.replace h (String.map (fun x -> Char.chr (Char.code x lxor 0xFF)) cell) text
  done;
  Hashtbl.replace h (String.make 8 '\000') " ";
  h

(* ---- contention (mynos-frmu) ----

   The ULA reads the screen from 0x4000-0x7FFF (a 128K's banks 1, 3, 5
   and 7: those at 0xC000 too) while it draws the picture's 192 lines:
   a CPU cycle there, or with such an address on the bus, waits. Its
   delay by the T-state into the frame: from the first line's first
   (14335 on the 48K, 14361 on the 128K), each line's 128 of the picture
   in eights, 6 5 4 3 2 1 0 0; none in the border and the retrace. A
   port: its first T-state delayed if its high byte is such an address;
   then the ULA's (an even port) its last three as one, another its three
   one by one if its high byte is such, else none (FUSE's, as its
   tests.expected marks them) *)
let delays m128 =
  let flen = if m128 then 70908 else frame_t in
  let first = if m128 then 14361 else 14335 and line = if m128 then 228 else 224 in
  let d = Bytes.make (flen + 256) '\000' in             (* (an instruction past the frame's end: none) *)
  let pat = [| 6; 5; 4; 3; 2; 1; 0; 0 |] in
  for y = 0 to 191 do
    for x = 0 to 127 do Bytes.set d (first + y * line + x) (Char.chr pat.(x land 7)) done
  done;
  d

let delays48 = lazy (delays false) and delays128 = lazy (delays true)

(* the core's T-states against the frame's, wherever they part (the
   frame's end, the tape's trap, a load, a reset) *)
let rebase t = if t.contended then Z80.set_contention_base t.z (Z80.tstates t.z - t.ft)

let set_contention t on =
  t.contended <- on;
  if not on then Z80.clear_contention t.z
  else begin
    let d = Lazy.force (if t.m128 then delays128 else delays48) in
    let n = Bytes.length d in
    let z = t.z in
    let dl now =
      let p = t.ft + now - Z80.tstates z in
      if p >= 0 && p < n then Char.code (Bytes.unsafe_get d p) else 0 in
    let cont a = (cpages t lsr ((a lsr 14) land 3)) land 1 <> 0 in
    Z80.set_contention_table z ~delays:d ~pages:(cpages t)
      ~io_early:(fun now p -> (if cont p then now + dl now else now) + 1)
      ~io_late:(fun now p ->
          if p land 1 = 0 then now + dl now + 3
          else if cont p then begin
            let n1 = now + dl now + 1 in
            let n2 = n1 + dl n1 + 1 in
            n2 + dl n2 + 1
          end else now + 3);
    rebase t
  end

let contention t = t.contended

(* ULAplus (mynos-4zav.10): its ports answered, or not (the palette off) *)
let set_ulaplus t on = t.ulaplus <- on; if not on then Ula.plus_reset t.ula
let ulaplus t = t.ulaplus
let ulaplus_palette t = Ula.plus_on t.ula

let create ?if1 ?(divide = fun () -> "") ?(spectranet = ((fun () -> ""), (fun _ -> ()))) ~rom () =
  let m128 = String.length rom = 32768 in
  if String.length rom <> 16384 && not m128 then invalid_arg "Spectrum: a 48K's ROM is 16 KB, a 128K's 32";
  let roms = if m128 then [| String.sub rom 0 16384; String.sub rom 16384 16384 |] else [| rom |] in
  let mem = Bytes.make 0x10000 '\000' in
  Bytes.blit_string roms.(0) 0 mem 0 16384;
  let t_ref = ref None in
  let alias = ref 0 in
  let direct = make_bus t_ref alias mem in
  let snet = Spectranet.create () in
  let snet_bus = { direct with Z80.read = (fun a -> Spectranet.read snet mem a) } in
  let t = { mem; z = Z80.create direct; direct; plain = direct; snet_bus; watch_f = None; snet;
            snet_fw = fst spectranet; snet_keep = snd spectranet; snet_on = false; last_fe = 0; ula = Ula.create ~m128 (); beeper = Beeper.create ~clock:(if m128 then 3546900 else 3500000) ();
            kb = Keyboard.create (); kq = Keyboard.create (); kp = Keyboard.create (); kempston = 0; joy = `Kempston; keys_queue = Queue.create ();
            key_now = None; key_gap = 0; ft = 0; int_taken = false; frame = 0; ear_out = 0;
            tape = None; instant = true; if1 = Option.map If1.create if1; if1_on = false;
            divide = Divide.create ""; divide_fw = divide; divide_on = false; watch_hit = -1; font = font_of roms.(Array.length roms - 1); dbg = Buffer.create 256;
            m128; flen = (if m128 then 70908 else frame_t); ilen = (if m128 then 36 else int_len); roms;
            banks = Array.init (if m128 then 8 else 0) (fun _ -> Bytes.make 16384 '\000');
            port_7ffd = 0; paged = 0; alias; rzx = None; recording = None; contended = false; ulaplus = true;
            ay = Ay8910.create ~clock:(if m128 then 1773400 else 1789772) ~cpu_clock:(if m128 then 3546900 else 3500000) } in
  t_ref := Some t;
  set_contention t true;
  t

(* the Interface 1's ROM in (its 8 KB twice over 0x0000-0x3FFF) or out
   (the machine's own back) *)
let if1_page t on =
  match t.if1 with
  | Some i when i.If1.active <> on -> i.If1.active <- on; low t
  | _ -> ()

let reset t =
  Bytes.fill t.mem 0x4000 0xC000 '\000';
  if t.m128 then begin
    Array.iter (fun b -> Bytes.fill b 0 16384 '\000') t.banks;
    t.paged <- 0; t.port_7ffd <- 0; t.alias := 0;
    Bytes.blit_string t.roms.(0) 0 t.mem 0 16384;
    Ay8910.reset t.ay
  end;
  (match t.rzx with Some p when p.active -> p.active <- false | _ -> ());
  t.recording <- None;
  Z80.set_bus t.z t.direct;
  Z80.reset t.z;
  t.ft <- 0; t.int_taken <- false; t.tape <- None; rebase t;
  Option.iter (fun i -> i.If1.active <- false) t.if1;
  t.divide.Divide.auto <- false; t.divide.Divide.control <- 0;
  if t.snet_on then Spectranet.reset t.snet;
  low t;
  snet_rebus t;
  Queue.clear t.keys_queue; t.key_now <- None; t.key_gap <- 0;
  Keyboard.clear t.kq;
  Ula.plus_reset t.ula;
  Ula.invalidate t.ula

let z80 t = t.z
let frame t = t.frame
let cycles t = t.frame * t.flen + t.ft
let debug_output t = let s = Buffer.contents t.dbg in Buffer.clear t.dbg; s

(* ---- keys: emu/1's, a group at a time, by frames ---- *)

(* the NMI button (mynos-pzxg): the Spectranet's, in with its NMI (its
   menu) once till its RETN; without it, the Z80's NMI (the 48K ROM's
   handler at 0x0066) *)
let nmi t =
  let s = t.snet in
  if t.snet_on && s.Spectranet.enabled then begin
    if not s.Spectranet.nmi_ff then begin
      s.Spectranet.nmi_ff <- true;
      if not s.Spectranet.paged then begin s.Spectranet.paged <- true; s.Spectranet.via_io <- false; low t; snet_rebus t end;
      t.ft <- t.ft + Z80.nmi t.z
    end
  end else t.ft <- t.ft + Z80.nmi t.z

let press t key down =
  if key = Keyboard.Nmi then (if down then nmi t) else Keyboard.set t.kb key down

let queue_keys t groups = List.iter (fun g -> Queue.push g t.keys_queue) groups

let keys_pending t = t.key_now <> None || t.key_gap > 0 || not (Queue.is_empty t.keys_queue)

let keys_frame t =
  match t.key_now with
  | Some (keys, n) ->
    if n <= 1 then begin
      List.iter (fun k -> Keyboard.set t.kq k false) keys;
      t.key_now <- None;
      (* let go a frame; six if the next group presses one of these keys
         again (the ROM takes a key again once it was up for a while) *)
      t.key_gap <-
        (match Queue.peek_opt t.keys_queue with
         | Some (next, _) when List.exists (fun k -> List.mem k keys) next -> 6
         | _ -> 1)
    end else t.key_now <- Some (keys, n - 1)
  | None ->
    if t.key_gap > 0 then t.key_gap <- t.key_gap - 1
    else if not (Queue.is_empty t.keys_queue) then begin
      let keys, n = Queue.pop t.keys_queue in
      List.iter (fun k -> if k = Keyboard.Nmi then nmi t else Keyboard.set t.kq k true) keys;
      t.key_now <- Some (keys, n)
    end

(* ---- running ---- *)

(* the bus while an RZX plays: the fetches counted, the port reads
   answered by the frame's values in order (past them: the live machine's,
   counted as out of step) *)
let rzx_bus t p =
  let d = t.direct in
  { d with Z80.fetch = (fun a -> p.fetched <- p.fetched + 1; d.Z80.fetch a);
           Z80.input = (fun port ->
               let ins = p.rec_frames.(p.fi).Rzx.ins in
               if p.inp < String.length ins then begin
                 let v = Char.code (String.unsafe_get ins p.inp) in
                 p.inp <- p.inp + 1; v
               end else begin
                 p.misses <- p.misses + 1;
                 if p.first_off < 0 then p.first_off <- p.fi;
                 d.Z80.input port
               end) }

(* the bus while an RZX is recorded: the fetches counted, each port
   read's value kept *)
let rec_bus t r =
  let d = t.direct in
  { d with Z80.fetch = (fun a -> r.rfetched <- r.rfetched + 1; d.Z80.fetch a);
           Z80.input = (fun port -> let v = d.Z80.input port in Buffer.add_char r.rins (Char.unsafe_chr v); v) }

(* the bus under the watchpoints: a recording's played or made, or the direct one *)
let base_bus t =
  match t.rzx, t.recording with
  | Some p, _ when p.active -> rzx_bus t p
  | _, Some r -> rec_bus t r
  | _ -> t.direct

(* an RZX's frame over: its fetches done (halted, once the frame's
   interrupt was taken or its /INT is over, the rest of them: the CPU
   fetches HALT again till the next) *)
let rzx_over t p =
  let target = p.rec_frames.(p.fi).fetches in
  if p.fetched < target && Z80.halted t.z && (t.int_taken || t.ft >= t.ilen) then p.fetched <- target;
  p.fetched >= target

let frame_over t =
  match t.rzx with
  | Some p when p.active -> rzx_over t p
  | _ -> t.ft >= t.flen

(* the recording played out: the live machine's bus, keys and timing again *)
let rzx_stop t p = p.active <- false; Z80.set_bus t.z (base_bus t)

(* a recording's frame ended: its fetches, its port values *)
let rec_frame r =
  let ins = Buffer.contents r.rins in
  let w16 v = Buffer.add_char r.frames_data (Char.unsafe_chr (v land 0xFF)); Buffer.add_char r.frames_data (Char.unsafe_chr ((v lsr 8) land 0xFF)) in
  w16 r.rfetched; w16 (String.length ins); Buffer.add_string r.frames_data ins;
  r.nframes <- r.nframes + 1; r.rfetched <- 0; Buffer.clear r.rins

(* the frame's end: its picture, the next frame begun (an RZX's: its next
   frame's, the interrupt at its start, its T-state 0) *)
let end_frame t =
  (let mem, base = shown t in Ula.frame_done t.ula mem ~base ~flash:(flash t));
  (* the Spectranet's flash written (its installer): kept, once a second *)
  if t.snet.Spectranet.dirty && t.frame mod 50 = 0 then begin
    t.snet.Spectranet.dirty <- false;
    (try t.snet_keep (Bytes.to_string t.snet.Spectranet.flash) with _ -> ())
  end;
  (match t.rzx with
   | Some p when p.active ->
     if p.inp < String.length p.rec_frames.(p.fi).ins then begin
       p.unread <- p.unread + 1;
       if p.first_off < 0 then p.first_off <- p.fi
     end;
     p.fi <- p.fi + 1; p.fetched <- 0; p.inp <- 0;
     (* the next frame's T-state: what the frame ran past its length, as
        the live machine carries it (the interrupt's window shorter by it:
        after an EI it may be missed); a frame shorter here (a recording of
        a machine with contention): 0 *)
     t.ft <- (if t.ft >= t.flen then t.ft - t.flen else 0); rebase t;
     if p.fi >= Array.length p.rec_frames then rzx_stop t p
   | _ -> t.ft <- t.ft - t.flen; rebase t);
  (match t.recording with Some r -> rec_frame r | None -> ());
  t.frame <- t.frame + 1;
  t.int_taken <- false;
  keys_frame t

let render t =
  let mem, base = shown t in
  Ula.render ~base t.ula mem ~flash:(flash t)

(* one instruction, and what comes with it: the tape's trap; or the
   interrupt taken while /INT lasts, alone: the handler's first
   instruction is the next step, so that a breakpoint on 0x0038 sees it *)
(* (RZX, as Fuse has it: a recording's frame ends where an interrupt is
   taken, so one taken late, after an EI, ends one more: a "retriggered"
   frame, a few fetches; a replay offers each frame's interrupt once, at
   its start, and not again in it: the next frame, a retriggered one,
   brings it) *)
let one t =
  let z = t.z in
  let ft0 = t.ft in
  let n = if not t.int_taken && t.ft < t.ilen then Z80.interrupt z 0xFF else 0 in
  if n > 0 then begin
    t.int_taken <- true; t.ft <- t.ft + n;
    (match t.recording with Some r when r.rfetched > 0 -> rec_frame r | _ -> ())
  end else begin
    (match t.rzx with Some p when p.active && not t.int_taken -> t.int_taken <- true | _ -> ());
    (* the Interface 1's ROM: in at a fetch from 0x0008 or 0x1708 (the
       48 BASIC's ROM in), out after the instruction at 0x0700 *)
    let pc = Z80.get z Z80.PC in
    let if1_in = match t.if1 with Some i -> i.If1.active | None -> false in
    if t.if1_on && (not if1_in) && (pc = 0x0008 || pc = 0x1708) && (not t.m128 || t.port_7ffd land 0x10 <> 0) then
      if1_page t true;
    (* the DivIDE's own mapping (its firmware there): at once at a fetch
       from 0x3D00-0x3DFF, after the instruction at one of its entries *)
    let dv = t.divide_on && Divide.has_firmware t.divide in
    if dv && pc land 0xFF00 = 0x3D00 && not t.divide.Divide.auto then begin
      t.divide.Divide.auto <- true; low t
    end;
    (* the Spectranet: in at a fetch from 0x0008 or 0x3FF8-0x3FFF (its
       firmware there); its NMI's RETN seen (ED 45 and its copies) *)
    let sn = t.snet_on in
    let retn =
      sn && begin
        let s = t.snet in
        if s.Spectranet.enabled && (not s.Spectranet.paged) && (pc = 0x0008 || pc land 0xFFF8 = 0x3FF8) then begin
          s.Spectranet.paged <- true; s.Spectranet.via_io <- false; low t; snet_rebus t
        end;
        s.Spectranet.nmi_ff && peek_b t pc = 0xED
        && (match peek_b t ((pc + 1) land 0xFFFF) with 0x45 | 0x55 | 0x5D | 0x65 | 0x6D | 0x75 | 0x7D -> true | _ -> false)
      end in
    (match t.tape with
     | Some tape when pc = 0x0556 && (not t.m128 || t.port_7ffd land 0x10 <> 0) && not if1_in
                      && not (t.divide_on && Divide.mapped t.divide) ->
       if Tape.trap ~instant:t.instant tape z t.direct.Z80.write
       then begin t.ft <- t.ft + 10; rebase t end
       else t.ft <- t.ft + Z80.step z
     | _ -> t.ft <- t.ft + Z80.step z);
    if pc = 0x0700 && (match t.if1 with Some i -> i.If1.active | None -> false) then if1_page t false;
    (* the Spectranet: out after the instruction at 0x007C; its NMI after
       the instruction at its trap (the CPU takes an NMI at an
       instruction's end), once till its RETN *)
    if sn then begin
      let s = t.snet in
      if retn then s.Spectranet.nmi_ff <- false;
      if pc = 0x007C && s.Spectranet.paged then begin
        s.Spectranet.paged <- false; s.Spectranet.via_io <- false; low t; snet_rebus t
      end;
      if s.Spectranet.enabled && s.Spectranet.trap_on && pc = s.Spectranet.trap && not s.Spectranet.nmi_ff then begin
        s.Spectranet.nmi_ff <- true;
        if not s.Spectranet.paged then begin s.Spectranet.paged <- true; low t; snet_rebus t end;
        t.ft <- t.ft + Z80.nmi t.z
      end
    end;
    if dv then begin
      let d = t.divide in
      if (not d.Divide.auto) && (pc = 0x0000 || pc = 0x0008 || pc = 0x0038 || pc = 0x0066 || pc = 0x04C6 || pc = 0x0562) then begin
        d.Divide.auto <- true; low t
      end else if d.Divide.auto && pc land 0xFFF8 = 0x1FF8 then begin
        d.Divide.auto <- false; low t
      end
    end
  end;
  (* the tape on, as long (its signal read by the next IN) *)
  match t.tape with Some tp -> Tape.advance tp (t.ft - ft0) | None -> ()

let run_fast t =
  (match t.rzx with
   | Some p when p.active -> while not (rzx_over t p) do one t done
   | _ -> while t.ft < t.flen do one t done);
  end_frame t;
  Frame_done

let run_checked t ~check =
  let rec go first =
    if frame_over t then begin end_frame t; Frame_done end
    else
      let pc = Z80.get t.z Z80.PC in
      if not first && check pc then Breakpoint pc
      else begin
        t.watch_hit <- -1;
        one t;
        if t.watch_hit >= 0 then Watch (Z80.get t.z Z80.PC, t.watch_hit) else go false
      end in
  go true

let step t =
  t.watch_hit <- -1;
  one t;
  if t.watch_hit >= 0 then Watch (Z80.get t.z Z80.PC, t.watch_hit)
  else if frame_over t then begin end_frame t; Frame_done end
  else Frame_done

let set_watch t w =
  (* (over an RZX's bus while one plays or is recorded) *)
  t.watch_f <- w;
  let base = base_bus t in
  match w with
  | None -> Z80.set_bus t.z base
  | Some f ->
    let d = base in
    Z80.set_bus t.z
      { d with Z80.read = (fun a -> if f a false then t.watch_hit <- a; d.Z80.read a);
               Z80.write = (fun a v -> if f a true then t.watch_hit <- a; d.Z80.write a v) }

let () = rebus := (fun t -> set_watch t t.watch_f)

(* ---- memory, screen, sound ---- *)

let peek t space a =
  match space with
  | Emu_proto.Cpu -> peek_b t (a land 0xFFFF)
  | Emu_proto.Ram -> if a < 0 || a >= 0xC000 then failwith "ram: 0 to 0xBFFF" else peek_b t (0x4000 + a)
  | Emu_proto.Rom -> if a < 0 || a >= 0x4000 then failwith "rom: 0 to 0x3FFF" else peek_b t a
  | Emu_proto.Vram -> failwith "a Spectrum has no vram (its screen is in ram, from 0)"

let poke t space a v =
  let v = Char.unsafe_chr (v land 0xFF) in
  match space with
  | Emu_proto.Cpu -> t.direct.Z80.write (a land 0xFFFF) (Char.code v); Ula.invalidate t.ula
  | Emu_proto.Ram -> if a < 0 || a >= 0xC000 then failwith "ram: 0 to 0xBFFF" else (t.direct.Z80.write (0x4000 + a) (Char.code v); Ula.invalidate t.ula)
  | Emu_proto.Rom -> failwith "the rom is read only"
  | Emu_proto.Vram -> failwith "a Spectrum has no vram"

let screen t = render t; Ula.pixels t.ula

let count_tears t on = let mem, base = shown t in Ula.count_tears t.ula mem ~base on
let torn t = Ula.torn t.ula
let changed t = Ula.changed t.ula

let screen_text t =
  let b = Buffer.create (33 * 24) in
  let cell = Bytes.create 8 in
  for row = 0 to 23 do
    for col = 0 to 31 do
      for k = 0 to 7 do
        let y = row * 8 + k in
        let mem, base = shown t in
        let a = base + (((y land 0xC0) lsl 5) lor ((y land 7) lsl 8) lor ((y land 0x38) lsl 2)) in
        Bytes.set cell k (Bytes.get mem (a + col))
      done;
      Buffer.add_string b (try Hashtbl.find t.font (Bytes.to_string cell) with Not_found -> "?")
    done;
    Buffer.add_char b '\n'
  done;
  Buffer.contents b

let set_audio t on = Beeper.set_on t.beeper on; if t.m128 then Ay8910.set_on t.ay on

(* the beeper's sound, and a 128K's AY mixed in *)
let audio_samples t =
  let b = Beeper.samples t.beeper ~frame_tstates:t.flen in
  if not t.m128 then b
  else begin
    let a = Ay8910.samples t.ay ~frame_tstates:t.flen in
    let n = min (String.length a) (String.length b) / 2 in
    if n = 0 then (if b = "" then a else b)
    else begin
      let out = Bytes.of_string b in
      for k = 0 to n - 1 do
        let v = Bytes.get_int16_le out (2 * k) + String.get_int16_le a (2 * k) in
        Bytes.set_int16_le out (2 * k) (max (-32768) (min 32767 v))
      done;
      Bytes.unsafe_to_string out
    end
  end

(* ---- files ---- *)

let read_file f =
  let ic = open_in_bin f in
  Fun.protect ~finally:(fun () -> close_in ic) (fun () -> really_input_string ic (in_channel_length ic))

let ext f = String.lowercase_ascii (Filename.extension f)

(* a 48K's or a 128K's image (Snapshot.read_z80, read_szx) put in *)
let put_image t im =
  if im.Snapshot.m128 && not t.m128 then failwith "a 128K's snapshot: zx128 plays it";
  if im.m128 then begin
    (* its banks, then its paging (the bank at 0xC000 copied in) *)
    t.port_7ffd <- 0; t.paged <- 0; t.alias := 0;
    Bytes.blit_string t.roms.(0) 0 t.mem 0 16384;
    List.iter (fun (b, d) ->
        match b with
        | 5 -> Bytes.blit_string d 0 t.mem 0x4000 16384
        | 2 -> Bytes.blit_string d 0 t.mem 0x8000 16384
        | 0 -> Bytes.blit_string d 0 t.mem 0xC000 16384
        | b -> Bytes.blit_string d 0 t.banks.(b) 0 16384) im.banks;
    page t im.port_7ffd;
    (match im.ay with
     | Some r -> Ay8910.set_registers t.ay (Array.sub r 0 16); Ay8910.select t.ay r.(16)
     | None -> ())
  end else begin
    List.iter (fun (at, d) -> Bytes.blit_string d 0 t.mem at 16384) im.ram48;
    (* a 48K's on a 128K: its ROM, the paging locked *)
    if t.m128 then begin t.paged <- 0; t.port_7ffd <- 0; t.alias := 0; page t 0x30 end
  end;
  Ula.set_border t.ula ~tstate:0 im.border; Ula.plus_reset t.ula; t.ft <- 0; rebase t; t.int_taken <- true;
  Ula.invalidate t.ula

let rec load_data t name ext data =
  t.recording <- None;
  if ext <> ".rzx" then (match t.rzx with Some p when p.active -> rzx_stop t p | _ -> ());
  Z80.set_bus t.z (base_bus t);
  match ext with
  | ".szx" ->
    let im = Snapshot.read_szx data t.z in
    put_image t im;
    Printf.sprintf "snapshot %s (.szx%s)" name (if im.m128 then ", 128K" else "")
  | ".rzx" ->
    (* a recording: its snapshot, then its frames played *)
    let r = Rzx.read data in
    let sx, sd = match r.snapshot with
      | Some x -> x
      | None -> failwith "RZX: no snapshot in it (one recorded from a reset: not played yet)" in
    let what = load_data t name ("." ^ sx) sd in
    let p = { rec_frames = r.frames; creator = r.creator; fi = 0; fetched = 0; inp = 0; misses = 0; unread = 0; first_off = -1;
              active = Array.length r.frames > 0 } in
    t.rzx <- Some p;
    if r.tstates < t.flen then begin t.ft <- r.tstates; rebase t end;
    if p.active then Z80.set_bus t.z (rzx_bus t p);
    Printf.sprintf "recording %s (%s): %d frames from its %s" name r.creator (Array.length r.frames) what
  | _ -> load_file_data t name ext data

and load_file_data t name ext data =
  match ext with
  | ".sna" ->
    let border = Snapshot.load_sna data t.z t.mem in
    Ula.set_border t.ula ~tstate:0 border; Ula.plus_reset t.ula; t.ft <- 0; rebase t; t.int_taken <- true;
    Ula.invalidate t.ula;
    Printf.sprintf "snapshot %s (.sna)" (name)
  | ".z80" ->
    let im = Snapshot.read_z80 data t.z in
    put_image t im;
    Printf.sprintf "snapshot %s (.z80%s)" name (if im.m128 then ", 128K" else "")
  | ".tap" | ".tzx" ->
    let tape = if ext = ".tzx" then Tape.of_tzx ~m128:t.m128 data else Tape.of_string data in
    reset t;
    t.tape <- Some tape;
    (* the ROM ready (its tests of memory, its message), then LOAD ""; a
       128K's menu: its first entry, the Tape Loader. A .tap whose first
       file is code (Bytes: the Spectranet's installer), LOAD "" CODE: LOAD
       "" passes it by, looking for a program (its start the user's to
       type: RANDOMIZE USR) *)
    let code = ext = ".tap" && String.length data > 4 && data.[2] = '\000' && data.[3] = '\003' in
    queue_keys t (([], 110) :: Keyboard.parse (if t.m128 then "ENTER" else if code then "J SS+P SS+P CS+SS I ENTER" else "J SS+P SS+P ENTER"));
    Printf.sprintf "tape %s, %d blocks" (name) (Tape.blocks tape)
  | e -> failwith ("not a .sna, .z80, .szx, .rzx, .tap or .tzx: " ^ e)

(* the Interface 1 and the DivIDE: one or the other (both take RST 8, as
   on the real machines, where they clash): one attached, the other off *)
let snet_keep_now t =
  if t.snet.Spectranet.dirty then begin
    t.snet.Spectranet.dirty <- false;
    (try t.snet_keep (Bytes.to_string t.snet.Spectranet.flash) with _ -> ())
  end

let set_if1 t on =
  if t.if1 <> None && on <> t.if1_on then begin
    if not on then Option.iter If1.save_all t.if1;
    if on then begin t.divide_on <- false; snet_keep_now t; t.snet_on <- false end;
    t.if1_on <- on; reset t
  end

(* the DivIDE attached (powered on: MAPRAM off) or taken off *)
let set_divide t on =
  if on <> t.divide_on then begin
    t.divide.Divide.mapram <- false;
    if on then begin
      t.divide.Divide.firmware <- (try t.divide_fw () with _ -> "");
      if t.if1_on then Option.iter If1.save_all t.if1;
      t.if1_on <- false;
      snet_keep_now t; t.snet_on <- false
    end;
    t.divide_on <- on; reset t
  end

(* the Spectranet attached (its flash read again: the installer's work
   kept) or taken off (its flash kept, its sockets closed); the Interface 1
   and the DivIDE off (all three take RST 8) *)
let set_spectranet t on =
  if on <> t.snet_on then begin
    if on then begin
      Spectranet.set_flash t.snet (try t.snet_fw () with _ -> "");
      if t.if1_on then Option.iter If1.save_all t.if1;
      t.if1_on <- false; t.divide_on <- false
    end else begin
      snet_keep_now t; W5100.reset t.snet.Spectranet.w; t.snet.Spectranet.paged <- false
    end;
    t.snet_on <- on; reset t
  end

(* the interfaces, by number: the Interface 1 (its ROM found), the DivIDE *)
let interface_list t = (if t.if1 <> None then [ `If1 ] else []) @ [ `Divide; `Spectranet ]
let interfaces t =
  List.map (function
      | `If1 -> "Interface 1 (Microdrives)", t.if1_on
      | `Divide -> "DivIDE (IDE disk)", t.divide_on
      | `Spectranet -> "Spectranet (network)", t.snet_on)
    (interface_list t)
(* what to tell the user when interface n is attached: the DivIDE without
   its firmware, where to put it *)
let interface_notice t n =
  match List.nth_opt (interface_list t) n with
  | Some `Divide when not (Divide.has_firmware t.divide) ->
    [ "The DivIDE needs its firmware, ESXDOS, not included with MyNOS.";
      "";
      "Download ESXDOS for the DivIDE from esxdos.org, and put its";
      "ESXIDE.BIN (8 KB; esxdos.bin is fine too) in roms/zx in your home;";
      "then choose Media, DivIDE again (off, then on).";
      "";
      "The disk needs ESXDOS's BIN and SYS folders, as on a real DivIDE.";
      "Until then the DivIDE is attached but never maps itself in." ]
  | Some `Spectranet when not (Spectranet.has_firmware t.snet) ->
    [ "The Spectranet needs its firmware, not included with MyNOS.";
      "";
      "Build its installer from github.com/spectrumero/spectranet";
      "(make in its installer folder: installer.tap), load it here";
      "(Media, open installer.tap: LOAD \"\" CODE is typed), then";
      "type RANDOMIZE USR 27000: it writes the firmware.";
      "MyNOS keeps it in your home, roms/zx/spectranet.flash;";
      "the next reset starts the Spectranet. Its sockets are MyNOS's.";
      "";
      "Until then the Spectranet is attached but does not start." ]
  | _ -> []

let set_interface t n on =
  match List.nth_opt (interface_list t) n with
  | Some `If1 -> set_if1 t on
  | Some `Divide -> set_divide t on
  | Some `Spectranet -> set_spectranet t on
  | None -> ()

let load t file =
  match ext file, t.if1 with
  | ".mdr", Some i ->
    (* a Microdrive cartridge: in drive 1, written back to its file; the
       Interface 1 attached for it *)
    if not t.if1_on then set_if1 t true;
    If1.insert i 0 ~file (read_file file);
    Printf.sprintf "Microdrive 1: %s" (Filename.basename file)
  | ".mdr", None -> failwith "mdr: no Interface 1 (its ROM, if1-2.rom, not found)"
  | (".hdf" | ".img"), _ ->
    (* a disk: the DivIDE's master, the DivIDE attached for it *)
    if not t.divide_on then set_divide t true
    else if not (Divide.has_firmware t.divide) then begin
      (* (its firmware looked for again: found, the machine started again
         for it to boot) *)
      t.divide.Divide.firmware <- (try t.divide_fw () with _ -> "");
      if Divide.has_firmware t.divide then reset t
    end;
    Divide.insert t.divide 0 ~file;
    Printf.sprintf "DivIDE: %s" (Filename.basename file)
  | _ -> load_data t (Filename.basename file) (ext file) (read_file file)

(* the Microdrives (the Media menu, mynos-sae0): how many (8 with an
   Interface 1), drive n's cartridge (its file's name, write protected),
   one put in from a file, a new one (unformatted, kept in [file]), one
   taken out; their changes written back *)
let drive_list t =
  (if t.if1_on && t.if1 <> None then [ `Md 0; `Md 1 ] else []) @ (if t.divide_on then [ `Ide 0; `Ide 1 ] else [])
let drives t =
  List.map (function
      | `Md n -> Printf.sprintf "Microdrive %d" (n + 1), [ ".mdr" ], "microdrives", Some "cartridge"
      | `Ide n -> (if n = 0 then "DivIDE master" else "DivIDE slave"), [ ".hdf"; ".img" ], "disks", None)
    (drive_list t)
let drive_status t n =
  match List.nth_opt (drive_list t) n, t.if1 with
  | Some (`Md m), Some i -> If1.status_of i m
  | Some (`Ide m), _ -> Divide.disk_status t.divide m
  | _ -> None
let drive_insert t n file =
  match List.nth_opt (drive_list t) n, t.if1 with
  | Some (`Md m), Some i -> If1.insert i m ~file (read_file file)
  | Some (`Ide m), _ -> Divide.insert t.divide m ~file
  | _ -> failwith "no such drive"
let drive_new t n file =
  match List.nth_opt (drive_list t) n, t.if1 with
  | Some (`Md m), Some i -> If1.blank i m ~file
  | _ -> failwith "no new medium for that drive here"
let drive_eject t n =
  match List.nth_opt (drive_list t) n, t.if1 with
  | Some (`Md m), Some i -> If1.eject i m
  | Some (`Ide m), _ -> Divide.eject t.divide m
  | _ -> ()
let save_drives t = Option.iter If1.save_all t.if1

(* the recording playing or played: how far, how well *)
let rzx_report t =
  match t.rzx with
  | None -> None
  | Some p ->
    Some (Printf.sprintf "rzx: %d of %d frames played%s, %d port reads past a frame's values, %d frames with values unread%s (%s)"
            p.fi (Array.length p.rec_frames) (if p.active then "" else " (over: the live machine since)")
            p.misses p.unread (if p.first_off >= 0 then Printf.sprintf ", the first out of step frame %d" p.first_off else "")
            p.creator)

(* a state saved by save_state at a frame's end, to go on from: as load,
   but the next frame's interrupt still to come (load takes it as taken: a
   snapshot's first frame without one); runs that save and load are then
   the same as one that goes straight on *)
let load_state t file =
  let r = load t file in
  t.int_taken <- false;
  (* the frame's T-state where save_state left it and the CPU's HALT
     (FILE.ft: a .z80 keeps neither): the run then goes on to the T-state,
     as if it had never stopped *)
  (try
     match String.split_on_char ' ' (String.trim (read_file (file ^ ".ft"))) with
     | [ ft; h ] -> t.ft <- int_of_string ft; rebase t; Z80.set_halted t.z (h = "1")
     | [ ft ] -> t.ft <- int_of_string ft; rebase t
     | _ -> ()
   with _ -> ());
  (* this frame's picture: the cells the beam passed, from the state *)
  (let mem, base = shown t in Ula.restart t.ula mem ~base ~flash:(flash t) ~tstate:t.ft);
  r

(* the machine as a .z80 (a 128K's: its banks, paging, AY) *)
let z80_data t =
  let border = Ula.border t.ula in
  if t.m128 then Snapshot.save_z80_128 t.z (bank t) ~port_7ffd:t.port_7ffd ~ay:(Ay8910.registers t.ay) ~ay_sel:0 ~border
  else Snapshot.save_z80 t.z t.mem ~border

let save_state t file =
  let border = Ula.border t.ula in
  let data = match ext file with
    | ".sna" -> Snapshot.save_sna t.z t.mem ~border
    | ".z80" -> z80_data t
    | e -> failwith ("a state is a .z80 or .sna: " ^ e) in
  let oc = open_out_bin file in
  output_string oc data;
  close_out oc;
  (* beside it, the frame's T-state (load_state's) *)
  let oc = open_out_bin (file ^ ".ft") in
  output_string oc (Printf.sprintf "%d %d" t.ft (if Z80.halted t.z then 1 else 0));
  close_out oc

(* ---- recording an RZX ---- *)

(* from now on: the machine as it is (a .z80), then its frames. A replay's
   frames begin just after their interrupt: this frame's taken first, if
   it is still to come (the instructions till then not recorded) *)
let rzx_record t =
  while not t.int_taken && t.ft < t.ilen do one t done;
  let r = { snap = z80_data t; start_ft = t.ft; frames_data = Buffer.create 65536; nframes = 0; rfetched = 0; rins = Buffer.create 64 } in
  t.recording <- Some r;
  Z80.set_bus t.z (base_bus t)

let rzx_recorded t = match t.recording with Some r -> r.nframes | None -> 0

let tape_playing t = match t.tape with Some tp -> Tape.playing tp | None -> false

(* the Media menu's (mynos-cmkg): the tape stopped, played, rewound; where
   it is (its block from 1, of how many, playing); its blocks in the ROM's
   timing at once or as a signal *)
let tape_control t a =
  match t.tape with
  | Some tp -> (match a with `Play -> Tape.play tp | `Stop -> Tape.stop tp | `Rewind -> Tape.rewind tp)
  | None -> ()
let tape_status t =
  match t.tape with
  | Some tp -> let n = Tape.blocks tp in Some (min n (n - Tape.left tp + 1), n, Tape.playing tp)
  | None -> None
let set_instant t b = t.instant <- b

let rzx_record_stop t =
  t.recording <- None;
  Z80.set_bus t.z (base_bus t)

(* the recording so far, as an .rzx (v0.13, nothing packed: the creator,
   the snapshot, the input); the recording goes on *)
let rzx_record_save t file =
  match t.recording with
  | None -> failwith "rzx: nothing recorded (rzx_record first)"
  | Some r ->
    let b = Buffer.create (Buffer.length r.frames_data + String.length r.snap + 64) in
    let u8 v = Buffer.add_char b (Char.unsafe_chr (v land 0xFF)) in
    let u16 v = u8 v; u8 (v lsr 8) in
    let u32 v = u16 v; u16 (v lsr 16) in
    Buffer.add_string b "RZX!"; u8 0; u8 13; u32 0;
    (* the creator: its name (20 bytes, ASCIIZ), its version *)
    u8 0x10; u32 29;
    let name = "MyNOS zxspectrum" in
    Buffer.add_string b name; Buffer.add_string b (String.make (20 - String.length name) '\000');
    u16 1; u16 8;
    (* the snapshot: not external, not packed, a .z80 *)
    u8 0x30; u32 (17 + String.length r.snap); u32 0; Buffer.add_string b "z80\000"; u32 (String.length r.snap);
    Buffer.add_string b r.snap;
    (* the input: its frames, the T-states into the frame at its start, not packed *)
    u8 0x80; u32 (18 + Buffer.length r.frames_data); u32 r.nframes; u8 0; u32 r.start_ft; u32 0;
    Buffer.add_buffer b r.frames_data;
    let oc = open_out_bin file in
    Buffer.output_buffer oc b;
    close_out oc

(* the Kempston joystick alone (its bits: right 1, left 2, down 4, up 8,
   fire 16), no key with it *)
let set_kempston t v = t.kempston <- v land 0x1F

(* a game controller: as a Kempston joystick (port 0x1F), and as the keys
   of a cursor joystick and Zeta's games (5 left, 6 down, 7 up, 8 right, 0
   fire; M the second button) *)
(* the joystick a game controller is (the owner's, 2026-12-22: some games
   are at odds with one or another): none; a Kempston interface (port
   0x1F: answered only then); the cursor keys (Protek, AGF: 5 6 7 8, 0
   fire); the Interface 2's (Sinclair) first (6 left, 7 right, 8 down, 9
   up, 0 fire) or second (1 left, 2 right, 3 down, 4 up, 5 fire). Its
   second button M, but with none. *)
let joystick_kinds : joystick list = [ `None; `Kempston; `Cursor; `Sinclair1; `Sinclair2 ]
let joystick_name = function
  | `None -> "Joystick: none" | `Kempston -> "Joystick: Kempston" | `Cursor -> "Joystick: cursor keys (Protek, AGF)"
  | `Sinclair1 -> "Joystick: Sinclair 1 (Interface 2: 6-0)" | `Sinclair2 -> "Joystick: Sinclair 2 (Interface 2: 1-5)"
let joysticks t = List.map (fun k -> joystick_name k, k = t.joy) joystick_kinds
let set_joystick t k = Keyboard.clear t.kp; t.kempston <- 0; t.joy <- k

let set_pad t ~dirs ~fire ~fire2 =
  let up = dirs land 1 <> 0 and down = dirs land 2 <> 0 and left = dirs land 4 <> 0
  and right = dirs land 8 <> 0 in
  let keys l = List.iter (fun (k, on) -> Keyboard.set t.kp (Keyboard.Digit k) on) l in
  (match t.joy with
   | `None -> ()
   | `Kempston ->
     t.kempston <- (if right then 1 else 0) lor (if left then 2 else 0) lor (if down then 4 else 0)
                   lor (if up then 8 else 0) lor (if fire then 16 else 0)
   | `Cursor -> keys [ 5, left; 6, down; 7, up; 8, right; 0, fire ]
   | `Sinclair1 -> keys [ 6, left; 7, right; 8, down; 9, up; 0, fire ]
   | `Sinclair2 -> keys [ 1, left; 2, right; 3, down; 4, up; 5, fire ]);
  if t.joy <> `None then Keyboard.set t.kp (Keyboard.Letter 'M') fire2
