(* ata: the driver of the first ATA (IDE) disk, written in OCaml. It runs
   as an ordinary MyNOS process: it talks to the controller through the I/O
   ports (init gives it the io privilege: "driver ata.byte" in init.rc) and serves sectors to other
   processes over IPC, as the block service "ata0".

   The disk is the first found on the primary channel (ports 0x1F0-0x1F7
   and 0x3F6) or the secondary (0x170-0x177, 0x376), master or slave,
   addressed with 28-bit LBA, in PIO mode, polling the status
   register: the controller's interrupts are turned off. The drive's
   cache is flushed half a second after the last write (a domain watches),
   and when asked (Block.Flush: init, before the power goes), not after
   every write: each flush made QEMU sync the disk's file on the host.

   Protocol: Block.Protocol ("block/1", typed IPC: mynos-lib/ocaml/block.mli). *)

(* ---- the controller ---- *)

(* the channel and drive the disk was found on (identify, below): the
   primary channel's ports, or the secondary's (0x170-0x177, 0x376); the
   master (0) or the slave (0x10, the drive register's bit 4). Legacy
   ("compatibility") ports, as an IDE controller has them, and a SATA one
   in its IDE mode. Until 2026-12 only the primary's master was looked
   at: the Aspire One (an ICH7-M's SATA in IDE mode) showed nothing there *)
let base = ref 0x1F0 and ctl = ref 0x3F6 and dev = ref 0

let data () = !base
let error () = !base + 1
let sector_count () = !base + 2
let lba_low () = !base + 3
let lba_mid () = !base + 4
let lba_high () = !base + 5
let drive () = !base + 6
let command () = !base + 7       (* written: command; read: status *)
let control () = !ctl            (* written: control; read: alternate status *)

let st_err = 0x01 and st_drq = 0x08 and st_df = 0x20 and st_bsy = 0x80

let cmd_read = 0x20 and cmd_write = 0x30 and cmd_flush = 0xE7
and cmd_identify = 0xEC and cmd_write_multiple = 0xC5 and cmd_set_multiple = 0xC6

(* sectors written per data block (WRITE MULTIPLE), if the disk can: the
   disk takes a block, and is waited for, once for several sectors (QEMU
   writes each block to its file at once, and waiting for each of 32
   sectors made a write 25 times slower than a read). 1: one at a time *)
let multiple = ref 1

(* a request that failed; its message says how *)
exception Device of string

(* the 400 ns the controller needs after a command: four status reads *)
let delay () = for _ = 1 to 4 do ignore (Mynos.inb (control ())) done

(* how long a drive may be busy: 30 s, by the clock. A disk that spins up
   takes some 20; under QEMU the drive is a file of the host's, and a host
   whose own disk is busy kept one write waiting for more than the 10 million
   reads of the status there were here (8 s or so): the write failed in the
   middle of a rename, and the file system was broken (mynos-mii0).
   [patience]: less while looking for drives, where there may be none *)
let patience = ref 30.

let wait_not_busy () =
  let rec loop n until =
    let s = Mynos.inb (command ()) in
    if s land st_bsy = 0 then s
    else if n land 1023 <> 0 then loop (n + 1) until
    else begin
      let now = Mynos.uptime () in
      let until = if n = 0 then now +. !patience else until in
      if now > until then raise (Device "timeout (busy)");
      (* (long already: the processor to the others) *)
      if n > 20_000 then Mynos.sleep 0.01;
      loop (n + 1) until
    end in
  loop 0 0.

(* wait until the controller wants data (DRQ), or fails *)
let wait_data () =
  let s = wait_not_busy () in
  if s land (st_err lor st_df) <> 0 then
    raise (Device (Printf.sprintf "error %02x" (Mynos.inb (error ()))))
  else if s land st_drq = 0 then raise (Device "no data")

(* the end of a command: the drive ready, and what it says of it *)
let finished () =
  let s = wait_not_busy () in
  if s land (st_err lor st_df) <> 0 then
    raise (Device (Printf.sprintf "error %02x" (Mynos.inb (error ()))))

let select lba count =
  ignore (wait_not_busy ());
  Mynos.outb (drive ()) (0xE0 lor !dev lor ((lba lsr 24) land 0x0F));
  Mynos.outb (sector_count ()) (count land 0xFF);
  Mynos.outb (lba_low ()) (lba land 0xFF);
  Mynos.outb (lba_mid ()) ((lba lsr 8) land 0xFF);
  Mynos.outb (lba_high ()) ((lba lsr 16) land 0xFF)

let read_sectors lba count =
  select lba count;
  Mynos.outb (command ()) cmd_read;
  delay ();
  String.concat ""
    (List.init count (fun _ -> wait_data (); Mynos.insw (data ()) 256))

let write_sectors lba count bytes =
  select lba count;
  let m = !multiple in
  Mynos.outb (command ()) (if m > 1 then cmd_write_multiple else cmd_write);
  delay ();
  let i = ref 0 in
  while !i < count do
    let k = min m (count - !i) in
    wait_data ();
    Mynos.outsw (data ()) (String.sub bytes (512 * !i) (512 * k));
    i := !i + k
  done;
  (* (the last block's outcome: until 2026-12-24 it was not looked at, and a
     write that the drive refused was taken for done; mynos-mii0) *)
  finished ()

(* the drive's cache to the disk: when the drive is ready, its result
   checked *)
let flush_cache () =
  ignore (wait_not_busy ());
  Mynos.outb (command ()) cmd_flush;
  delay ();
  finished ()

let set_multiple most =
  ignore (wait_not_busy ());
  Mynos.outb (drive ()) (0xE0 lor !dev);
  Mynos.outb (sector_count ()) most;
  Mynos.outb (command ()) cmd_set_multiple;
  delay ();
  let s = wait_not_busy () in
  s land (st_err lor st_df) = 0

(* a request that failed leaves the drive nobody knows where, in the middle
   of a command: reset (both of the channel's drives), and asked again, twice.
   The same sectors with the same bytes: once more does no harm *)
let reset () =
  Mynos.outb (control ()) 0x06;                         (* SRST, no interrupts *)
  Mynos.sleep 0.001;
  Mynos.outb (control ()) 0x02;
  Mynos.sleep 0.01;
  Mynos.outb (drive ()) (0xE0 lor !dev);
  delay ();
  ignore (wait_not_busy ());
  (* (the reset may forget it) *)
  if !multiple > 1 && not (set_multiple !multiple) then multiple := 1

let again what f =
  let rec go n =
    match f () with
    | x -> patience := 30.; x
    | exception Device e when n < 3 ->
      Mynos.log (Printf.sprintf "ata: %s: %s; the drive reset, and asked again" what e);
      (try reset () with Device e -> Mynos.log ("ata: reset: " ^ e));
      go (n + 1)
    | exception e ->
      (* (a drive that is gone: the next requests, and there is one a second,
         do not wait minutes each; one that answers has its 30 s again) *)
      patience := 1.;
      raise e in
  go 1

(* the ports belong to one domain at a time: the requests' and the
   flusher's. [dirty]: written since the last flush *)
let lock = Mutex.create ()
let dirty = ref false and last_write = ref 0.

let flush_now () =
  if !dirty then begin
    again "flush" flush_cache;
    dirty := false
  end

(* half a second without writes: the cache flushed *)
let flusher () =
  while true do
    Mynos.sleep 0.2;
    Mutex.protect lock (fun () ->
        if !dirty && Mynos.uptime () -. !last_write >= 0.5 then
          try flush_now () with Device e ->
            Mynos.log ("ata: flush: " ^ e);
            last_write := Mynos.uptime () +. 5.)        (* (again, not at once) *)
  done

(* the disk's model (IDENTIFY's words 27 to 46, two characters a word, the
   first in the high byte), for Block.Model *)
let model = ref ""

(* the number of sectors, or None if there is no ATA disk *)
let identify () =
  Mynos.outb (control ()) 0x02;                         (* no interrupts *)
  Mynos.outb (drive ()) (0xA0 lor !dev);
  delay ();
  List.iter (fun p -> Mynos.outb (p ()) 0) [ sector_count; lba_low; lba_mid; lba_high ];
  Mynos.outb (command ()) cmd_identify;
  delay ();
  let s = Mynos.inb (command ()) in
  if s = 0 || s = 0xFF || s = 0x7F then None   (* no device; 0xFF, 0x7F: nothing on the bus *)
  else begin
    ignore (wait_not_busy ());
    if Mynos.inb (lba_mid ()) <> 0 || Mynos.inb (lba_high ()) <> 0 then None (* ATAPI... *)
    else begin
      wait_data ();
      let id = Mynos.insw (data ()) 256 in
      let word n = Char.code id.[2 * n] lor (Char.code id.[2 * n + 1] lsl 8) in
      model := String.trim (String.init 40 (fun i ->
          let w = word (27 + i / 2) in
          let c = if i land 1 = 0 then w lsr 8 else w land 0xFF in
          if c >= 32 && c < 127 then Char.chr c else ' '));
      (* the largest block WRITE MULTIPLE takes (word 47), up to 16 *)
      let most = min 16 (word 47 land 0xFF) in
      if most >= 2 && set_multiple most then multiple := most;
      Some (word 60 lor (word 61 lsl 16))           (* LBA28 sectors *)
    end
  end

(* ---- the block service (typed IPC: Block.Protocol) ---- *)

let handle sectors : Block.handler = {
  Block.handle = fun (type a) _caller (r : a Block.request) : a ->
    let check lba count =
      if count < 1 || count > Block.max_count then
        invalid_arg (Printf.sprintf "%d sectors: 1 to %d per request" count
                       Block.max_count);
      if lba < 0 || lba + count > sectors then
        invalid_arg (Printf.sprintf "sectors %d..%d: the disk has %d" lba
                       (lba + count - 1) sectors) in
    let device what f =
      try f () with Device e ->
        Mynos.log (Printf.sprintf "ata: %s: %s" what e);
        failwith ("I/O error: " ^ e) in
    Mutex.protect lock @@ fun () : a ->
    match r with
    | Block.Info -> sectors
    | Block.Flush -> device "flush" flush_now
    | Block.Model -> !model
    | Block.Read (lba, count) ->
      check lba count;
      device "read" (fun () -> again "read" (fun () -> read_sectors lba count))
    | Block.Write (lba, bytes) ->
      if String.length bytes mod Block.sector <> 0 then
        invalid_arg "write: not a whole number of sectors";
      let count = String.length bytes / Block.sector in
      check lba count;
      device "write" (fun () -> again "write" (fun () -> write_sectors lba count bytes));
      dirty := true;
      last_write := Mynos.uptime ()
}

let () =
  (* a driver: without the io privilege (started from sh, not by a driver
     line of init.rc) the first port access would end it *)
  (match Mynos.process_info (Mynos.getpid ()) with
   | Some { Mynos.io = false; _ } ->
     prerr_endline "ata: a driver: init starts it (a driver line of init.rc)";
     exit 1
   | _ -> ());
  (* the first ATA disk: the primary's master, its slave, the secondary's *)
  let places = [ (0x1F0, 0x3F6, 0, "the primary channel's master");
                 (0x1F0, 0x3F6, 0x10, "the primary channel's slave");
                 (0x170, 0x376, 0, "the secondary channel's master");
                 (0x170, 0x376, 0x10, "the secondary channel's slave") ] in
  patience := 10.;
  let found = List.find_map (fun (b, c, d, where) ->
      base := b; ctl := c; dev := d;
      match (try identify () with Device _ -> None) with
      | Some sectors -> Some (sectors, where)
      | None -> None) places in
  patience := 30.;
  match found with
  | None -> Mynos.log "ata: no ATA disk on the primary or the secondary channel"; exit Supervisor.exit_no_device
  | Some (sectors, where) ->
    Mynos.log (Printf.sprintf "ata: disk of %d sectors (%d MB) on %s, service ata0"
                 sectors (sectors / 2048) where);
    if !multiple > 1 then
      Mynos.log (Printf.sprintf "ata: writes %d sectors at a time (WRITE MULTIPLE)" !multiple);
    ignore (Domain.spawn flusher);
    let h = handle sectors in
    (* (the system's only: under the files; mynos_fromSystem's, in OCaml) *)
    Block.serve "ata0" { Block.handle = fun caller r ->
        if (Identity.of_pid caller.Ipc.pid).user <> 0 then failwith "denied: a disk's sectors are for the system";
        h.handle caller r }
