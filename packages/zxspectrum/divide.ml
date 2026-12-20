(* Divide: the DivIDE interface (the owner's, 2026-12-20; mynos-dlo6): an
   IDE disk for the Spectrum, 8 KB of firmware (EEPROM: ESXDOS, the
   user's, in /home/user/roms/zx), 32 KB of RAM in four 8 KB banks.

   Its memory over the ROM's 0x0000-0x3FFF, when mapped: 0x0000-0x1FFF the
   firmware (CONMEM, or mapped without MAPRAM) or RAM bank 3 read only
   (MAPRAM); 0x2000-0x3FFF the RAM bank of the control port's low bits,
   writable but bank 3 under MAPRAM. Mapped by the control port's CONMEM
   (bit 7, at once) or by itself (the firmware there): at a fetch from
   0x3D00-0x3DFF at once, after the instruction fetched from 0x0000,
   0x0008, 0x0038, 0x0066, 0x04C6 or 0x0562; unmapped after one fetched
   from 0x1FF8-0x1FFF (Spectrum's). The control port 0xE3 (bit 7 CONMEM,
   bit 6 MAPRAM, once set kept till a power-on, bits 0-1 the bank).

   The IDE disk's registers by their ports' low byte: 0xA3 data (a byte a
   read or write: DivIDE latches the bus's other half), 0xA7 error and
   features, 0xAB sector count, 0xAF sector (LBA 0-7), 0xB3 and 0xB7 the
   cylinder (LBA 8-23), 0xBB drive and head (bit 6 LBA, bit 4 the slave,
   LBA 24-27), 0xBF status and command. Commands: IDENTIFY, READ and WRITE
   SECTORS (with and without retries), and as done at once the ones a
   driver sends to set a disk up (INITIALIZE PARAMETERS, SET FEATURES,
   RECALIBRATE, SET MULTIPLE, FLUSH, the power ones); the rest aborted.

   Images: raw (.img: its 512-byte sectors), or .hdf (RS-IDE: a header,
   "RS-IDE" and 0x1A, its version, its flags, its data's offset; its
   sectors 512 bytes, a halved image's (8-bit, flags bit 0) refused).
   Read and written a sector at a time in their file, never held whole (a
   disk is hundreds of MB; a byte string here at most 16 MB); a file not
   writable: the disk write protected. *)

let sector = 512

type disk = {
  fd : Unix.file_descr;
  writable : bool;
  offset : int;                         (* its sectors' first byte *)
  sectors : int;
  file : string;
  heads : int; spt : int; cyls : int;   (* (a CHS address: 16 heads, 63 sectors a track) *)
}

type t = {
  mutable firmware : string;            (* 8 KB; "" none (looked for again at each attaching) *)
  ram : Bytes.t;                        (* 32 KB, four banks *)
  mutable control : int;
  mutable mapram : bool;
  mutable auto : bool;                  (* mapped by itself *)
  disks : disk option array;            (* master, slave *)
  (* the IDE registers *)
  mutable error : int; mutable count : int; mutable lba0 : int; mutable lba1 : int; mutable lba2 : int;
  mutable head : int; mutable status : int;
  buf : Bytes.t; mutable pos : int;
  mutable left : int;                   (* sectors still to transfer *)
  mutable writing : bool;
  mutable lba : int;                    (* the sector being transferred *)
}

let create firmware =
  { firmware; ram = Bytes.make 0x8000 '\000'; control = 0; mapram = false; auto = false;
    disks = [| None; None |];
    error = 0; count = 1; lba0 = 1; lba1 = 0; lba2 = 0; head = 0xA0; status = 0x50;
    buf = Bytes.make sector '\000'; pos = 0; left = 0; writing = false; lba = 0 }

let has_firmware t = String.length t.firmware = 8192
let conmem t = t.control land 0x80 <> 0
let mapped t = conmem t || t.auto
let bank t = t.control land 3

(* what 0x0000-0x3FFF hold now (mapped): 16 KB *)
let page t =
  let b = Bytes.make 0x4000 '\xFF' in
  if conmem t || not t.mapram then
    (if has_firmware t then Bytes.blit_string t.firmware 0 b 0 0x2000)
  else Bytes.blit t.ram (3 * 0x2000) b 0 0x2000;
  Bytes.blit t.ram (bank t * 0x2000) b 0x2000 0x2000;
  b

(* a write under 0x4000, mapped: to the bank there (true), unless it is
   read only (bank 3 under MAPRAM, the firmware's half) *)
let write t a v =
  if a >= 0x2000 && a < 0x4000 && not (t.mapram && bank t = 3 && not (conmem t)) then begin
    Bytes.set_uint8 t.ram (bank t * 0x2000 + (a - 0x2000)) v; true
  end else false

(* ---- the disk ---- *)

(* n bytes at [pos] of the disk's file into [b] at [o] (short: zeros) *)
let pread d pos b o n =
  ignore (Unix.lseek d.fd pos Unix.SEEK_SET);
  let rec go k = if k < n then match Unix.read d.fd b (o + k) (n - k) with 0 -> () | r -> go (k + r) in
  Bytes.fill b o n '\000';
  go 0

let of_image ~file =
  let fd, writable =
    try Unix.openfile file [ Unix.O_RDWR ] 0, true
    with Unix.Unix_error _ ->
      (try Unix.openfile file [ Unix.O_RDONLY ] 0, false
       with Unix.Unix_error (e, _, _) -> failwith (file ^ ": " ^ Unix.error_message e)) in
  let size = (Unix.fstat fd).Unix.st_size in
  let d0 = { fd; writable; offset = 0; sectors = 0; file; heads = 16; spt = 63; cyls = 1 } in
  let h = Bytes.make 0x16 '\000' in
  pread d0 0 h 0 0x16;
  let offset =
    if size >= 0x16 && Bytes.sub_string h 0 7 = "RS-IDE\x1A" then begin
      if Bytes.get_uint8 h 8 land 1 <> 0 then (Unix.close fd; failwith "hdf: a halved image (8-bit): not here");
      Bytes.get_uint16_le h 9
    end else 0 in
  let sectors = (size - offset) / sector in
  if sectors <= 0 then (Unix.close fd; failwith "ide: not a disk image (512-byte sectors)");
  { d0 with offset; sectors; cyls = max 1 (sectors / (d0.heads * d0.spt)) }

let eject t n =
  Option.iter (fun d -> try Unix.close d.fd with Unix.Unix_error _ -> ()) t.disks.(n);
  t.disks.(n) <- None
let insert t n ~file = let d = of_image ~file in eject t n; t.disks.(n) <- Some d
let disk_status t n = Option.map (fun d -> Filename.basename d.file, not d.writable) t.disks.(n)

let current t = t.disks.((t.head lsr 4) land 1)

let address t =
  if t.head land 0x40 <> 0 then
    ((t.head land 0x0F) lsl 24) lor (t.lba2 lsl 16) lor (t.lba1 lsl 8) lor t.lba0
  else match current t with
    | Some d -> (((t.lba2 lsl 8) lor t.lba1) * d.heads + (t.head land 0x0F)) * d.spt + (t.lba0 - 1)
    | None -> 0

(* a sector of [b] written in the disk's file *)
let save_sector d lba b =
  try
    ignore (Unix.lseek d.fd (d.offset + lba * sector) Unix.SEEK_SET);
    let rec go k = if k < sector then go (k + Unix.write d.fd b k (sector - k)) in
    go 0
  with Unix.Unix_error _ -> ()

let fail t = t.status <- 0x41; t.error <- 0x04; t.left <- 0      (* DRDY, ERR; ABRT *)

(* a sector to read into the buffer, or the transfer's end *)
let next_read t =
  match current t with
  | Some d when t.left > 0 && t.lba < d.sectors ->
    pread d (d.offset + t.lba * sector) t.buf 0 sector;
    t.pos <- 0; t.status <- 0x58                                   (* DRDY, DSC, DRQ *)
  | Some _ when t.left > 0 -> t.error <- 0x10; t.status <- 0x41; t.left <- 0   (* IDNF *)
  | _ -> t.status <- 0x50

let identify t d =
  Bytes.fill t.buf 0 sector '\000';
  let w i v = Bytes.set_uint16_le t.buf (2 * i) (v land 0xFFFF) in
  let text i n s =                     (* ATA strings: two characters a word, swapped *)
    let s = s ^ String.make (2 * n) ' ' in
    for k = 0 to n - 1 do w (i + k) ((Char.code s.[2 * k] lsl 8) lor Char.code s.[2 * k + 1]) done in
  w 0 0x0040; w 1 d.cyls; w 3 d.heads; w 6 d.spt;
  text 10 10 "MYNOS0001"; text 23 4 "1.0"; text 27 20 "MyNOS DivIDE disk";
  w 47 0x8001; w 49 0x0200; w 53 1; w 54 d.cyls; w 55 d.heads; w 56 d.spt;
  w 57 (d.cyls * d.heads * d.spt); w 58 ((d.cyls * d.heads * d.spt) lsr 16);
  w 60 d.sectors; w 61 (d.sectors lsr 16)

let command t v =
  t.error <- 0;
  match current t with
  | None -> t.status <- 0x00                                       (* (no device there) *)
  | Some d ->
    match v with
    | 0xEC -> identify t d; t.pos <- 0; t.left <- 0; t.writing <- false; t.status <- 0x58
    | 0x20 | 0x21 ->
      t.writing <- false; t.lba <- address t; t.left <- (if t.count = 0 then 256 else t.count); next_read t
    | 0x30 | 0x31 ->
      t.writing <- true; t.lba <- address t; t.left <- (if t.count = 0 then 256 else t.count);
      if not d.writable then fail t
      else if t.lba < d.sectors then (t.pos <- 0; t.status <- 0x58) else (t.error <- 0x10; t.status <- 0x41)
    | 0x91 | 0xEF | 0x10 | 0xC6 | 0xE7 | 0xEA | 0xE0 | 0xE1 | 0xE5 | 0x40 | 0x41 | 0x70 ->
      t.status <- 0x50
    | _ -> fail t

let data_in t =
  if t.status land 0x08 = 0 then 0xFF
  else begin
    let v = Bytes.get_uint8 t.buf t.pos in
    t.pos <- t.pos + 1;
    if t.pos >= sector then begin
      if t.left > 0 then begin
        t.left <- t.left - 1; t.lba <- t.lba + 1; t.count <- (t.count - 1) land 0xFF;
        if t.left > 0 then next_read t else t.status <- 0x50
      end else t.status <- 0x50                                   (* (IDENTIFY's) *)
    end;
    v
  end

let data_out t v =
  if t.status land 0x08 <> 0 && t.writing then begin
    Bytes.set_uint8 t.buf t.pos v;
    t.pos <- t.pos + 1;
    if t.pos >= sector then
      match current t with
      | Some d ->
        save_sector d t.lba t.buf;
        t.left <- t.left - 1; t.lba <- t.lba + 1; t.count <- (t.count - 1) land 0xFF; t.pos <- 0;
        if t.left > 0 && t.lba < d.sectors then t.status <- 0x58 else (t.status <- 0x50; t.writing <- false)
      | None -> t.status <- 0x50
  end

(* the ports, by their low byte: an IN's value; None not DivIDE's *)
let port_in t p =
  match p with
  | 0xA3 -> Some (data_in t)
  | 0xA7 -> Some t.error
  | 0xAB -> Some t.count
  | 0xAF -> Some t.lba0
  | 0xB3 -> Some t.lba1
  | 0xB7 -> Some t.lba2
  | 0xBB -> Some t.head
  | 0xBF -> Some (if current t = None then 0x00 else t.status)
  | _ -> None

(* an OUT: true if DivIDE's; [remap] when its memory changed *)
let port_out t p v ~remap =
  match p with
  | 0xA3 -> data_out t v; true
  | 0xA7 -> true                                                   (* (features) *)
  | 0xAB -> t.count <- v; true
  | 0xAF -> t.lba0 <- v; true
  | 0xB3 -> t.lba1 <- v; true
  | 0xB7 -> t.lba2 <- v; true
  | 0xBB -> t.head <- v; true
  | 0xBF -> command t v; true
  | 0xE3 ->
    t.control <- v;
    if v land 0x40 <> 0 then t.mapram <- true;                       (* (kept till a power-on) *)
    remap (); true
  | _ -> false
