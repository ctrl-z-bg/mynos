(* A disk's partition table, MBR or GPT (parttab.mli). *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

type scheme = Mbr | Gpt

type part = {
  slot : int; first : int; last : int;
  mbr_type : int; type_guid : string; guid : string; name : string;
  active : bool; attrs : string; logical : bool; raw : string;
}

type t = {
  scheme : scheme; sectors : int; parts : part list;
  boot_code : string; signature : string; disk_guid : string;
  first_usable : int; last_usable : int; notes : string list;
}

let sector = 512
let align = 2048

(* ---- numbers ---- *)

let u8 s i = Char.code s.[i]
let u16 s i = u8 s i lor (u8 s (i + 1) lsl 8)
let u32 s i = u16 s i lor (u16 s (i + 2) lsl 16)
let u64 s i = if Sys.int_size > 32 then u32 s i lor ((u32 s (i + 4) land 0x3FFFFFFF) lsl 32) else u32 s i

let set_u8 b i v = Bytes.set b i (Char.chr (v land 0xFF))
let set_u16 b i v = set_u8 b i v; set_u8 b (i + 1) (v lsr 8)
let set_u32 b i v = set_u16 b i (v land 0xFFFF); set_u16 b (i + 2) ((v lsr 16) land 0xFFFF)
let set_u64 b i v = set_u32 b i v; set_u32 b (i + 4) ((v lsr 16) lsr 16)

let get_i32 s i = Int32.logor (Int32.of_int (u16 s i)) (Int32.shift_left (Int32.of_int (u16 s (i + 2))) 16)
let set_i32 b i v =
  set_u16 b i (Int32.to_int (Int32.logand v 0xFFFFl));
  set_u16 b (i + 2) (Int32.to_int (Int32.shift_right_logical v 16))

(* the largest sector count an MBR's entry holds (an i386's int has 31 bits) *)
let mbr_max = if Sys.int_size > 32 then (1 lsl 32) - 1 else max_int

(* zlib's CRC-32, in Int32 *)
let crc_table = lazy (Array.init 256 (fun n ->
    let c = ref (Int32.of_int n) in
    for _ = 0 to 7 do
      c := if Int32.logand !c 1l = 1l then Int32.logxor 0xEDB88320l (Int32.shift_right_logical !c 1)
        else Int32.shift_right_logical !c 1
    done;
    !c))

let crc32 s =
  let t = Lazy.force crc_table in
  let c = ref (-1l) in
  String.iter (fun ch ->
      let i = Int32.to_int (Int32.logand (Int32.logxor !c (Int32.of_int (Char.code ch))) 0xFFl) in
      c := Int32.logxor t.(i) (Int32.shift_right_logical !c 8)) s;
  Int32.lognot !c

let random_bytes n =
  try In_channel.with_open_bin "/dev/urandom" (fun ic -> really_input_string ic n)
  with _ -> Random.self_init (); String.init n (fun _ -> Char.chr (Random.int 256))

let new_guid () =
  let b = Bytes.of_string (random_bytes 16) in
  set_u8 b 7 ((Char.code (Bytes.get b 7) land 0x0F) lor 0x40);
  set_u8 b 8 ((Char.code (Bytes.get b 8) land 0x3F) lor 0x80);
  Bytes.to_string b

(* ---- GUIDs: the first three groups little-endian on the disk ---- *)

let order = [| 3; 2; 1; 0; 5; 4; 7; 6; 8; 9; 10; 11; 12; 13; 14; 15 |]

let guid_of_text s =
  let h = String.concat "" (String.split_on_char '-' s) in
  if String.length h <> 32 then invalid_arg ("Parttab.guid_of_text: " ^ s);
  String.init 16 (fun k -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * order.(k)) 2)))

let guid_text g =
  let h i = Printf.sprintf "%02X" (u8 g i) in
  String.concat "" [ h 3; h 2; h 1; h 0; "-"; h 5; h 4; "-"; h 7; h 6; "-"; h 8; h 9; "-";
                     h 10; h 11; h 12; h 13; h 14; h 15 ]

let esp = guid_of_text "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
let basic_data = guid_of_text "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
let ms_reserved = guid_of_text "E3C9E316-0B5C-4DB8-817D-F92DF00215AE"
let ms_recovery = guid_of_text "DE94BBA4-06D1-4D40-A16A-BFD50179D6AC"
let linux_fs = guid_of_text "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
let linux_swap = guid_of_text "0657FD6D-A4AB-43C4-84E5-0933C84B4F4F"
let linux_lvm = guid_of_text "E6D6D379-F507-44C2-A23C-238F2A3DF928"
let bios_boot = guid_of_text "21686148-6449-6E6F-744E-656564454649"

let gpt_names = [
  esp, "EFI system"; basic_data, "Microsoft basic data"; ms_reserved, "Microsoft reserved";
  ms_recovery, "Windows recovery"; linux_fs, "Linux"; linux_swap, "Linux swap"; linux_lvm, "Linux LVM";
  bios_boot, "BIOS boot";
  guid_of_text "4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709", "Linux root (x86-64)";
  guid_of_text "933AC7E1-2EB4-4F13-B844-0E14E2AEF915", "Linux home";
  guid_of_text "7C3457EF-0000-11AA-AA11-00306543ECAC", "Apple APFS";
  guid_of_text "48465300-0000-11AA-AA11-00306543ECAC", "Apple HFS+" ]

let mbr_names = [
  0x01, "FAT12"; 0x04, "FAT16 (small)"; 0x05, "extended"; 0x06, "FAT16"; 0x07, "NTFS or exFAT";
  0x0B, "FAT32"; 0x0C, "FAT32 (LBA)"; 0x0E, "FAT16 (LBA)"; 0x0F, "extended (LBA)"; 0x27, "recovery";
  0x82, "Linux swap"; 0x83, "Linux"; 0x85, "Linux extended"; 0x8E, "Linux LVM"; 0xA5, "FreeBSD";
  0xEE, "GPT (protective)"; 0xEF, "EFI system"; 0xFD, "Linux RAID" ]

let fat_types = [ 0x01; 0x04; 0x06; 0x0B; 0x0C; 0x0E ]
let extended_types = [ 0x05; 0x0F; 0x85 ]

let type_name p =
  if p.type_guid <> "" then
    (match List.assoc_opt p.type_guid gpt_names with Some n -> n | None -> guid_text p.type_guid)
  else match List.assoc_opt p.mbr_type mbr_names with
    | Some n -> n
    | None -> Printf.sprintf "type 0x%02X" p.mbr_type

let mbr_type_of_gpt g =
  if g = esp then 0xEF else if g = basic_data then 0x07 else if g = linux_swap then 0x82
  else if g = linux_lvm then 0x8E else if g = linux_fs then 0x83 else 0x07

(* ---- reading ---- *)

let is_bpb b =
  String.length b >= 512 && u16 b 11 = 512 && List.mem (u8 b 13) [ 1; 2; 4; 8; 16; 32; 64; 128 ]
  && (u8 b 16 = 1 || u8 b 16 = 2)

let mbr_entry s i =
  let e = 446 + 16 * i in
  let t = u8 s (e + 4) in
  if t = 0 then None
  else
    let first = u32 s (e + 8) and count = u32 s (e + 12) in
    Some { slot = i; first; last = first + count - 1; mbr_type = t; type_guid = ""; guid = ""; name = "";
           active = u8 s e land 0x80 <> 0; attrs = ""; logical = false; raw = String.sub s e 16 }

let mbr_entries s0 =
  if String.length s0 < 512 || u16 s0 510 <> 0xAA55 then []
  else List.filter_map (mbr_entry s0) [ 0; 1; 2; 3 ]

(* the logical partitions of the extended one [ext]: a chain of EBRs, each
   with the partition (relative to itself) and the next (relative to [ext]) *)
let logicals r ~sectors ext =
  let rec go lba slot n acc =
    if n >= 128 || lba <= 0 || lba >= sectors then List.rev acc
    else match r lba 1 with
      | s when String.length s >= 512 && u16 s 510 = 0xAA55 ->
        let acc = match mbr_entry s 0 with
          | Some p when p.last >= p.first ->
            { p with slot; first = lba + p.first; last = lba + p.last; logical = true; raw = "" } :: acc
          | _ -> acc in
        (match mbr_entry s 1 with
         | Some nx when nx.first > 0 && ext.first + nx.first > lba -> go (ext.first + nx.first) (slot + 1) (n + 1) acc
         | _ -> List.rev acc)
      | _ | exception _ -> List.rev acc in
  go ext.first 4 0 []

let is_gpt_header h = String.length h >= 92 && String.sub h 0 8 = "EFI PART"

let header_ok h =
  is_gpt_header h
  && (let size = u32 h 12 in
      size >= 92 && size <= 512
      && (let b = Bytes.of_string (String.sub h 0 size) in
          Bytes.fill b 16 4 '\000';
          Int32.equal (crc32 (Bytes.to_string b)) (get_i32 h 16)))

(* a header's entries: their bytes, their count, the size of one *)
let entries_raw r ~sectors h =
  let at = u64 h 72 and n = u32 h 80 and size = u32 h 84 in
  if size < 128 || size > 512 || 512 mod size <> 0 || n < 1 || n > 1024 || at < 2 then None
  else
    let secs = (n * size + 511) / 512 in
    if at + secs > sectors then None
    else
      let e = r at secs in
      if String.length e < n * size then None else Some (String.sub e 0 (n * size), n, size)

let zero16 = String.make 16 '\000'

let utf16_name s =
  let b = Buffer.create 36 in
  let rec go i =
    if i + 1 < String.length s then
      let c = u16 s i in
      if c <> 0 then begin
        if c < 0xD800 || c > 0xDFFF then Buffer.add_utf_8_uchar b (Uchar.of_int c) else Buffer.add_char b '?';
        go (i + 2)
      end in
  go 0;
  Buffer.contents b

let name_utf16 n =
  let b = Bytes.make 72 '\000' in
  let rec go i k =
    if i < String.length n && k < 36 then begin
      let d = String.get_utf_8_uchar n i in
      let u = Uchar.to_int (Uchar.utf_decode_uchar d) in
      set_u16 b (2 * k) (if u > 0xFFFF then Char.code '?' else u);
      go (i + Uchar.utf_decode_length d) (k + 1)
    end in
  go 0 0;
  Bytes.to_string b

let parts_of_entries e n size =
  List.filter_map (fun i ->
      let o = i * size in
      let t = String.sub e o 16 in
      if t = zero16 then None
      else Some { slot = i; first = u64 e (o + 32); last = u64 e (o + 40); mbr_type = 0; type_guid = t;
                  guid = String.sub e (o + 16) 16; name = utf16_name (String.sub e (o + 56) 72);
                  active = false; attrs = String.sub e (o + 48) 8; logical = false; raw = String.sub e o 128 })
    (List.init n Fun.id)

let gpt_entries r ~sectors h =
  match entries_raw r ~sectors h with
  | Some (e, n, size) -> parts_of_entries e n size
  | None -> []
  | exception _ -> []

let read ?(backup = true) r ~sectors =
  match r 0 1 with
  | exception _ -> None
  | s0 when String.length s0 < 512 || u16 s0 510 <> 0xAA55 || is_bpb s0 -> None
  | s0 ->
    let prim = mbr_entries s0 in
    let mbr_table notes =
      let logs = List.concat_map (fun p ->
          if List.mem p.mbr_type extended_types then logicals r ~sectors p else []) prim in
      Some { scheme = Mbr; sectors; parts = prim @ logs; boot_code = String.sub s0 0 440;
             signature = String.sub s0 440 4; disk_guid = ""; first_usable = 1;
             last_usable = min (sectors - 1) mbr_max; notes } in
    if not (List.exists (fun p -> p.mbr_type = 0xEE) prim) then mbr_table []
    else begin
      let header lba = if lba > 0 && lba < sectors then (try Some (r lba 1) with _ -> None) else None in
      let valid lba = match header lba with
        | Some h when header_ok h && u64 h 24 = lba ->
          (match entries_raw r ~sectors h with
           | Some (e, n, size) when Int32.equal (crc32 e) (get_i32 h 88) -> Some (h, e, n, size)
           | _ -> None
           | exception _ -> None)
        | _ -> None in
      let primary = valid 1 in
      let alt = match header 1 with
        | Some h when is_gpt_header h -> let a = u64 h 32 in if a > 1 && a < sectors then a else sectors - 1
        | _ -> sectors - 1 in
      let chosen, notes = match primary with
        | Some x ->
          Some x, (if backup && valid alt = None then [ "its backup GPT is missing or damaged: written again at the next change" ] else [])
        | None ->
          (match valid alt with
           | Some x -> Some x, [ "its primary GPT is damaged: the backup's read, both written at the next change" ]
           | None when alt <> sectors - 1 ->
             (match valid (sectors - 1) with
              | Some x -> Some x, [ "its primary GPT is damaged: the backup's read, both written at the next change" ]
              | None -> None, [])
           | None -> None, []) in
      match chosen with
      | None -> mbr_table [ "its MBR says GPT (0xEE), but neither GPT header is whole: the MBR as it is" ]
      | Some (h, e, n, size) ->
        let backup_at = match primary with Some _ -> alt | None -> u64 h 24 in
        let last_usable, notes =
          if backup_at < sectors - 1 then
            (sectors - 34, notes @ [ Printf.sprintf "the disk is larger than its GPT says (its backup at sector %d): the room after it is usable" backup_at ])
          else (u64 h 48, notes) in
        Some { scheme = Gpt; sectors; parts = parts_of_entries e n size; boot_code = String.sub s0 0 440;
               signature = String.sub s0 440 4; disk_guid = String.sub h 56 16; first_usable = u64 h 40;
               last_usable; notes }
    end

(* ---- changing ---- *)

let empty scheme ~sectors =
  match scheme with
  | Gpt -> { scheme; sectors; parts = []; boot_code = String.make 440 '\000'; signature = "\000\000\000\000";
             disk_guid = new_guid (); first_usable = 34; last_usable = sectors - 34; notes = [] }
  | Mbr -> { scheme; sectors; parts = []; boot_code = String.make 440 '\000'; signature = random_bytes 4;
             disk_guid = ""; first_usable = 1; last_usable = min (sectors - 1) mbr_max; notes = [] }

let primaries t = List.filter (fun p -> not p.logical) t.parts

let round_up a = (a + align - 1) / align * align

let gaps t =
  let used = List.sort compare (List.map (fun p -> (p.first, p.last)) (primaries t)) in
  let room a b acc = let a = round_up a in if b - a + 1 >= align then (a, b) :: acc else acc in
  let rec go pos acc = function
    | [] -> List.rev (room pos t.last_usable acc)
    | (f, l) :: rest -> go (max pos (l + 1)) (room pos (f - 1) acc) rest in
  go t.first_usable [] used

let find t slot =
  match List.find_opt (fun p -> p.slot = slot) t.parts with
  | Some p -> p
  | None -> bad "there is no partition %d" (slot + 1)

let check_range t ?except first last =
  if first > last then bad "sectors %d to %d: nothing" first last;
  if first < t.first_usable || last > t.last_usable then
    bad "sectors %d to %d are not within the disk's usable ones (%d to %d)" first last t.first_usable t.last_usable;
  if t.scheme = Mbr && last - first + 1 > mbr_max then bad "an MBR's partition is 2 TB at most";
  match List.find_opt (fun p -> Some p.slot <> except && first <= p.last && p.first <= last) (primaries t) with
  | Some p -> bad "sectors %d to %d: partition %d is there (%d to %d)" first last (p.slot + 1) p.first p.last
  | None -> ()

let slots t = match t.scheme with Gpt -> 128 | Mbr -> 4

let sorted parts = List.sort (fun a b -> compare a.slot b.slot) parts

let add t ?slot ~first ~last ?mbr_type ?type_guid ?name ?(active = false) () =
  check_range t first last;
  let free = List.filter (fun s -> not (List.exists (fun p -> p.slot = s) t.parts)) (List.init (slots t) Fun.id) in
  let slot = match slot with
    | Some s -> if not (List.mem s free) then bad "entry %d is taken or not in the table" (s + 1); s
    | None -> (match free with s :: _ -> s | [] -> bad "the table has no free entry (%d of %d taken)" (slots t) (slots t)) in
  let p = match t.scheme with
    | Gpt ->
      let type_guid = Option.value type_guid ~default:basic_data in
      if String.length type_guid <> 16 || type_guid = zero16 then bad "a GPT type is 16 bytes, not all zero";
      { slot; first; last; mbr_type = 0; type_guid; guid = new_guid (); name = Option.value name ~default:"";
        active = false; attrs = String.make 8 '\000'; logical = false; raw = "" }
    | Mbr ->
      let mbr_type = Option.value mbr_type ~default:0x0C in
      if mbr_type <= 0 || mbr_type > 0xFF then bad "an MBR type is 1 to 255";
      { slot; first; last; mbr_type; type_guid = ""; guid = ""; name = ""; active; attrs = "";
        logical = false; raw = "" } in
  let others = if active && t.scheme = Mbr then
      List.map (fun q -> if q.active && not q.logical then { q with active = false; raw = "" } else q) t.parts
    else t.parts in
  ({ t with parts = sorted (others @ [ p ]) }, p)

let changeable t slot =
  let p = find t slot in
  if p.logical then bad "partition %d is a logical one (in an extended partition): not changed here" (slot + 1);
  p

let replace t p = { t with parts = sorted (p :: List.filter (fun q -> q.slot <> p.slot) t.parts) }

let remove t slot =
  let p = changeable t slot in
  let inside q = q.logical && List.mem p.mbr_type extended_types in
  { t with parts = List.filter (fun q -> q.slot <> slot && not (inside q)) t.parts }

let resize t slot ~last =
  let p = changeable t slot in
  check_range t ~except:slot p.first last;
  replace t { p with last; raw = "" }

let set_type t slot ?mbr_type ?type_guid () =
  let p = changeable t slot in
  match t.scheme, mbr_type, type_guid with
  | Gpt, _, Some g when String.length g = 16 && g <> zero16 -> replace t { p with type_guid = g; raw = "" }
  | Mbr, Some m, _ when m > 0 && m <= 0xFF -> replace t { p with mbr_type = m; raw = "" }
  | Gpt, _, _ -> bad "a GPT's type is a GUID"
  | Mbr, _, _ -> bad "an MBR's type is a number, 1 to 255"

let set_name t slot name =
  let p = changeable t slot in
  if t.scheme = Mbr then bad "an MBR's partitions have no names";
  replace t { p with name; raw = "" }

let set_active t slot =
  ignore (changeable t slot);
  if t.scheme = Gpt then bad "a GPT's partitions have no active flag (an MBR's do)";
  { t with parts = List.map (fun q ->
        if q.logical then q
        else if q.slot = slot then (if q.active then q else { q with active = true; raw = "" })
        else if q.active then { q with active = false; raw = "" } else q) t.parts }

(* ---- writing ---- *)

type image = {
  mbr : string; primary : string; entries : string; entries_at : int;
  backup_entries_at : int; backup : string; backup_at : int;
}

let validate t =
  let ps = List.sort (fun a b -> compare a.first b.first) (primaries t) in
  List.iter (fun p ->
      if p.first > p.last || p.first < t.first_usable || p.last > t.last_usable then
        bad "partition %d (sectors %d to %d) is not within the usable sectors (%d to %d)"
          (p.slot + 1) p.first p.last t.first_usable t.last_usable;
      if p.slot >= slots t then bad "partition %d: the table has %d entries" (p.slot + 1) (slots t)) ps;
  let rec pairs = function
    | a :: (b :: _ as rest) ->
      if b.first <= a.last then bad "partitions %d and %d overlap" (a.slot + 1) (b.slot + 1);
      pairs rest
    | _ -> () in
  pairs ps

(* CHS as a BIOS of 255 heads, 63 sectors reads it; past 8 GB the
   customary FE FF FF (LBA only) *)
let chs lba =
  if lba >= 1024 * 255 * 63 then "\xFE\xFF\xFF"
  else
    let c = lba / (255 * 63) and h = (lba / 63) mod 255 and s = lba mod 63 + 1 in
    String.init 3 (function 0 -> Char.chr h | 1 -> Char.chr (s lor ((c lsr 2) land 0xC0)) | _ -> Char.chr (c land 0xFF))

let mbr_entry_bytes p =
  let b = Bytes.make 16 '\000' in
  set_u8 b 0 (if p.active then 0x80 else 0);
  Bytes.blit_string (chs p.first) 0 b 1 3;
  set_u8 b 4 p.mbr_type;
  Bytes.blit_string (chs p.last) 0 b 5 3;
  set_u32 b 8 p.first;
  set_u32 b 12 (p.last - p.first + 1);
  Bytes.to_string b

let gpt_entry_bytes p =
  let b = Bytes.make 128 '\000' in
  Bytes.blit_string p.type_guid 0 b 0 16;
  Bytes.blit_string p.guid 0 b 16 16;
  set_u64 b 32 p.first;
  set_u64 b 40 p.last;
  Bytes.blit_string p.attrs 0 b 48 (min 8 (String.length p.attrs));
  Bytes.blit_string (name_utf16 p.name) 0 b 56 72;
  Bytes.to_string b

let entry_count = 128

let gpt_header t ~current ~other ~entries_at ~entries_crc =
  let b = Bytes.make 512 '\000' in
  Bytes.blit_string "EFI PART" 0 b 0 8;
  set_u32 b 8 0x00010000;
  set_u32 b 12 92;
  set_u64 b 24 current; set_u64 b 32 other;
  set_u64 b 40 t.first_usable; set_u64 b 48 t.last_usable;
  Bytes.blit_string t.disk_guid 0 b 56 16;
  set_u64 b 72 entries_at;
  set_u32 b 80 entry_count; set_u32 b 84 128;
  set_i32 b 88 entries_crc;
  set_i32 b 16 (crc32 (Bytes.sub_string b 0 92));
  Bytes.to_string b

let protective t =
  let b = Bytes.make 512 '\000' in
  Bytes.blit_string t.boot_code 0 b 0 440;
  let e = 446 in
  set_u8 b (e + 1) 0x00; set_u8 b (e + 2) 0x02; set_u8 b (e + 3) 0x00;
  set_u8 b (e + 4) 0xEE;
  set_u8 b (e + 5) 0xFF; set_u8 b (e + 6) 0xFF; set_u8 b (e + 7) 0xFF;
  set_u32 b (e + 8) 1;
  set_u32 b (e + 12) (min (t.sectors - 1) mbr_max);
  set_u16 b 510 0xAA55;
  Bytes.to_string b

let image t =
  match t.scheme with
  | Mbr ->
    validate t;
    let b = Bytes.make 512 '\000' in
    Bytes.blit_string t.boot_code 0 b 0 (min 440 (String.length t.boot_code));
    Bytes.blit_string t.signature 0 b 440 (min 4 (String.length t.signature));
    List.iter (fun p ->
        let raw = if String.length p.raw = 16 then p.raw else mbr_entry_bytes p in
        Bytes.blit_string raw 0 b (446 + 16 * p.slot) 16) (primaries t);
    set_u16 b 510 0xAA55;
    { mbr = Bytes.to_string b; primary = ""; entries = ""; entries_at = 0; backup_entries_at = 0;
      backup = ""; backup_at = 0 }
  | Gpt ->
    let last = t.sectors - 1 in
    if t.sectors < 68 + align then bad "a disk of %d sectors is too small for a GPT" t.sectors;
    let t = { t with first_usable = max t.first_usable 34; last_usable = min t.last_usable (last - 33) } in
    validate t;
    let e = Bytes.make (entry_count * 128) '\000' in
    List.iter (fun p ->
        let raw = if String.length p.raw = 128 then p.raw else gpt_entry_bytes p in
        Bytes.blit_string raw 0 e (p.slot * 128) 128) t.parts;
    let entries = Bytes.to_string e in
    let entries_crc = crc32 entries in
    { mbr = protective t;
      primary = gpt_header t ~current:1 ~other:last ~entries_at:2 ~entries_crc;
      entries; entries_at = 2; backup_entries_at = last - 32;
      backup = gpt_header t ~current:last ~other:1 ~entries_at:(last - 32) ~entries_crc;
      backup_at = last }

let to_write i =
  if i.primary = "" then [ (0, i.mbr) ]
  else [ (i.entries_at, i.entries); (i.backup_entries_at, i.entries); (i.backup_at, i.backup);
         (1, i.primary); (0, i.mbr) ]

(* ---- describing ---- *)

let size_text sectors =
  if sectors >= 2048 * 1024 * 10 then Printf.sprintf "%d GB" (sectors / (2048 * 1024))
  else if sectors >= 2048 * 1024 then Printf.sprintf "%.1f GB" (float sectors /. float (2048 * 1024))
  else if sectors >= 2048 then Printf.sprintf "%d MB" (sectors / 2048)
  else Printf.sprintf "%d KB" (sectors / 2)

let describe t =
  let head = match t.scheme with
    | Gpt -> Printf.sprintf "GPT, disk %s, %s (sectors %d to %d usable)" (guid_text t.disk_guid)
               (size_text t.sectors) t.first_usable t.last_usable
    | Mbr -> Printf.sprintf "MBR, signature %08x, %s" (u32 t.signature 0) (size_text t.sectors) in
  let items =
    List.map (fun p -> (p.first, (if p.logical then 1 else 0), `Part p)) t.parts
    @ List.map (fun (f, l) -> (f, 2, `Gap (f, l))) (gaps t) in
  let items = List.sort (fun (a, x, _) (b, y, _) -> compare (a, x) (b, y)) items in
  let line = function
    | _, _, `Part p ->
      Printf.sprintf "%3d  %11d %11d  %8s  %s%s%s%s" (p.slot + 1) p.first p.last (size_text (p.last - p.first + 1))
        (type_name p) (if p.name <> "" then " \"" ^ p.name ^ "\"" else "")
        (if p.active then ", active" else "") (if p.logical then ", logical" else "")
    | _, _, `Gap (f, l) -> Printf.sprintf "     %11d %11d  %8s  free" f l (size_text (l - f + 1)) in
  head :: List.map line items @ List.map (fun n -> "note: " ^ n) t.notes
