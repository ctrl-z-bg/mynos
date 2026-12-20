(* If1: the ZX Interface 1 and its Microdrives (the owner's, 2026-12-20;
   mynos-sae0). Its 8 KB ROM (if1-2.rom) is paged in over the Spectrum's
   by an instruction fetched from 0x0008 or 0x1708 and out after the one
   at 0x0700 (Spectrum's). Its ports, by their low byte: 0xE7 the
   Microdrives' data, 0xEF their control (out) and status (in), 0xF7 the
   RS232 and network (idle here).

   A Microdrive cartridge is a .mdr (the format of Spectator, Fuse, XZX,
   Spectaculator): up to 254 sectors of 543 bytes, a 15-byte header and a
   528-byte record (its 15 bytes, 512 of data, a checksum), then a byte
   for its write protection (not 0: protected). As Fuse models it, by
   port access rather than time: a drive's head on a byte of the
   cartridge, the bytes of a block read one an IN of 0xE7, the gaps and
   syncs before the blocks made by the status reads (both bits low a
   while, then high), the 12-byte preamble a write begins with (10 zeros,
   2 0xFF) counted, the block's bytes stored after it; a cartridge's
   blocks known formatted (their preamble written once, or the file's)
   give their syncs. The drives' motors: a shift register clocked by the
   control port's falling CLK, its data bit inverted, entering drive 1. *)

let block_len = 543
let head_len = 15
let data_len = 512
let formatted = 0xFF                    (* a block's preamble known: its syncs given *)

type drive = {
  mutable data : Bytes.t;               (* its sectors, 543 bytes each *)
  mutable sectors : int;
  mutable wp : bool;
  mutable file : string;                (* where it is written back *)
  mutable modified : bool;
  mutable inserted : bool;
  mutable motor : bool;
  mutable head : int;
  mutable transferred : int;            (* bytes of the block read or written since the last control access *)
  mutable max_bytes : int;              (* the block's: 15 a header, 528 a record *)
  mutable last : int;
  mutable gap : int;
  mutable sync : int;
  pream : int array;                    (* each block's (0-255 headers, 256-511 records) preamble: its bytes counted, or formatted *)
}

type t = {
  rom : string;
  drives : drive array;
  mutable clk : bool;
  mutable active : bool;                (* its ROM paged in *)
}

let new_drive () =
  { data = Bytes.empty; sectors = 0; wp = false; file = ""; modified = false; inserted = false;
    motor = false; head = 0; transferred = 0; max_bytes = head_len; last = 0xFF; gap = 15; sync = 15;
    pream = Array.make 512 0 }

let create rom = { rom; drives = Array.init 8 (fun _ -> new_drive ()); clk = false; active = false }

let length d = d.sectors * block_len
let next d = d.head <- d.head + 1; if d.head >= length d then d.head <- 0
let block d = d.head / block_len + (if d.max_bytes = head_len then 0 else 256)

(* after a control access: each head on the start of a header or of a
   record, the count of bytes done again *)
let restart t =
  Array.iter (fun d ->
      if d.inserted && d.sectors > 0 then begin
        while d.head mod block_len <> 0 && d.head mod block_len <> head_len do next d done;
        d.transferred <- 0;
        d.max_bytes <- (if d.head mod block_len = 0 then head_len else head_len + data_len + 1)
      end) t.drives

(* a cartridge written back to its file *)
let to_mdr d = Bytes.to_string d.data ^ (if d.wp then "\001" else "\000")
let save d =
  if d.modified && d.file <> "" then begin
    (try Out_channel.with_open_bin d.file (fun oc -> output_string oc (to_mdr d)) with Sys_error _ -> ());
    d.modified <- false
  end

(* ---- the ports ---- *)

let status t =
  let r = ref 0xFF in
  Array.iter (fun d ->
      if d.motor && d.inserted && d.sectors > 0 then begin
        if d.pream.(block d) = formatted then begin
          if d.gap > 0 then d.gap <- d.gap - 1
          else begin
            r := !r land 0xF9;                            (* GAP and SYNC low *)
            if d.sync > 0 then d.sync <- d.sync - 1 else begin d.gap <- 15; d.sync <- 15 end
          end
        end;
        if d.wp then r := !r land 0xFE
      end) t.drives;
  r := !r land 0xEF;                                      (* (BUSY: no network) *)
  restart t;
  !r

let control t v =
  let clk = v land 2 <> 0 in
  if (not clk) && t.clk then begin
    for m = 7 downto 1 do t.drives.(m).motor <- t.drives.(m - 1).motor done;
    t.drives.(0).motor <- v land 1 = 0;
    (* a drive stopped: what it was given kept *)
    Array.iter (fun d -> if not d.motor then save d) t.drives
  end;
  t.clk <- clk;
  restart t

let data_in t =
  let r = ref 0xFF in
  Array.iter (fun d ->
      if d.motor && d.inserted && d.sectors > 0 then begin
        if d.transferred < d.max_bytes then begin d.last <- Bytes.get_uint8 d.data d.head; next d end;
        d.transferred <- d.transferred + 1;
        r := !r land d.last
      end) t.drives;
  !r

let data_out t v =
  Array.iter (fun d ->
      if d.motor && d.inserted && d.sectors > 0 then begin
        let b = block d in
        if d.transferred = 0 && v = 0x00 then d.pream.(b) <- 1
        else if d.transferred > 0 && d.transferred < 10 && v = 0x00 then d.pream.(b) <- d.pream.(b) + 1
        else if d.transferred > 9 && d.transferred < 12 && v = 0xFF then d.pream.(b) <- d.pream.(b) + 1
        else if d.transferred = 12 && d.pream.(b) = 12 then d.pream.(b) <- formatted;
        if d.transferred > 11 && d.transferred < d.max_bytes + 12 then begin
          Bytes.set_uint8 d.data d.head v; next d; d.modified <- true
        end;
        d.transferred <- d.transferred + 1
      end) t.drives

(* ---- cartridges ---- *)

(* drive n (0-7): a .mdr's bytes, written back to [file]; formatted, its
   blocks' syncs given *)
let insert t n ~file s =
  let d = t.drives.(n) in
  save d;
  let len = String.length s in
  let sectors = min 254 ((len - 1) / block_len) in
  if sectors <= 0 then failwith "mdr: not a Microdrive cartridge (543 bytes a sector, a byte after)";
  t.drives.(n) <- { (new_drive ()) with data = Bytes.of_string (String.sub s 0 (sectors * block_len));
                                        sectors; wp = s.[len - 1] <> '\000'; file; inserted = true };
  let d = t.drives.(n) in
  Array.fill d.pream 0 sectors formatted;
  Array.fill d.pream 256 sectors formatted;
  restart t

(* a new cartridge, unformatted (FORMAT gives it its sectors), in drive n *)
let blank t n ~file =
  let d = t.drives.(n) in
  save d;
  t.drives.(n) <- { (new_drive ()) with data = Bytes.make (254 * block_len) '\000'; sectors = 254;
                                        file; inserted = true; modified = true };
  restart t

let eject t n = save t.drives.(n); t.drives.(n) <- new_drive ()

(* drive n's cartridge: its file's name, write protected *)
let status_of t n =
  let d = t.drives.(n) in
  if d.inserted then Some (Filename.basename d.file, d.wp) else None

let save_all t = Array.iter save t.drives
