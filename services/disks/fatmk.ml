(* An empty FAT16 or FAT32 volume, made (doc/decisions/disks.md 3,
   mynos-onhm.3): what `disk format VOLUME fat32` writes, through the disks
   service. No I/O of its own: the layout is planned, then given as sectors
   to write and runs of zeros, relative to the volume's first sector.

   Written from Microsoft's "FAT: General Overview of On-Disk Format"
   (1.03, 2000): the boot sector and its fields, FAT32's FSInfo and the
   copies at 6 and 7, the FATs' first entries, the root folder (FAT16's
   fixed region, FAT32's cluster 2) with the volume's label in it. The
   cluster sizes are the specification's table; the data region starts on a
   cluster's boundary, as mkfs.fat puts it, so that clusters are aligned
   on a partition aligned to 1 MB.

   FAT16 below 512 MB, FAT32 from there (or as asked): FAT32 needs 65525
   clusters at least, FAT16 has 65524 at most. *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

type kind = Fat16 | Fat32

type layout = {
  kind : kind;
  total : int;            (* the volume's sectors *)
  hidden : int;           (* the sectors before it on the disk (its partition's start) *)
  spc : int;              (* sectors a cluster *)
  reserved : int;
  nfats : int;
  fat_sectors : int;      (* each FAT's *)
  root_entries : int;     (* FAT16's root: 512; FAT32: 0 *)
  clusters : int;
}

let root_sectors l = (l.root_entries * 32 + 511) / 512
let first_data l = l.reserved + l.nfats * l.fat_sectors + root_sectors l

let set_u8 b i v = Bytes.set b i (Char.chr (v land 0xFF))
let set_u16 b i v = set_u8 b i v; set_u8 b (i + 1) (v lsr 8)
let set_u32 b i v = set_u16 b i (v land 0xFFFF); set_u16 b (i + 2) ((v lsr 16) land 0xFFFF)

(* the specification's cluster sizes, in sectors, by the volume's size *)
let default_spc kind total =
  match kind with
  | Fat32 ->
    if total <= 532480 then 1                 (* 260 MB *)
    else if total <= 16777216 then 8          (* 8 GB: 4 KB *)
    else if total <= 33554432 then 16         (* 16 GB *)
    else if total <= 67108864 then 32         (* 32 GB *)
    else 64                                   (* 32 KB *)
  | Fat16 ->
    if total <= 32680 then 2                  (* 16 MB *)
    else if total <= 262144 then 4            (* 128 MB *)
    else if total <= 524288 then 8            (* 256 MB *)
    else if total <= 1048576 then 16          (* 512 MB *)
    else if total <= 2097152 then 32          (* 1 GB *)
    else 64                                   (* 2 GB, FAT16's most *)

(* the FATs' size for [reserved], and the clusters left *)
let fit kind ~total ~spc ~reserved ~nfats ~root =
  let per = match kind with Fat16 -> 2 | Fat32 -> 4 in
  let rec go fat n =
    let clusters = (total - reserved - nfats * fat - root) / spc in
    let need = ((clusters + 2) * per + 511) / 512 in
    if need <= fat || n > 16 then (fat, clusters) else go need (n + 1) in
  go 1 0

let plan ?kind ?spc ~total ~hidden () =
  let kind = match kind with Some k -> k | None -> if total < 1048576 then Fat16 else Fat32 in
  let nfats = 2 in
  let root_entries = match kind with Fat16 -> 512 | Fat32 -> 0 in
  let root = (root_entries * 32 + 511) / 512 in
  let spc = match spc with
    | Some s when List.mem s [ 1; 2; 4; 8; 16; 32; 64; 128 ] -> s
    | Some s -> bad "a cluster of %d sectors: 1, 2, 4... 128" s
    | None -> default_spc kind total in
  let base = match kind with Fat16 -> 4 | Fat32 -> 32 in
  (* the reserved sectors grown until the data region starts on a cluster *)
  let rec align reserved n =
    let fat, clusters = fit kind ~total ~spc ~reserved ~nfats ~root in
    let pad = (spc - (reserved + nfats * fat + root) mod spc) mod spc in
    if pad = 0 || n > 8 then (reserved, fat, clusters) else align (reserved + pad) (n + 1) in
  let reserved, fat, clusters = align base 0 in
  let l = { kind; total; hidden; spc; reserved; nfats; fat_sectors = fat; root_entries; clusters } in
  (match kind with
   | Fat32 ->
     if clusters < 65525 then
       bad "%d MB is too small for FAT32 with clusters of %d KB (%d clusters, 65525 at least): FAT16"
         (total / 2048) (spc / 2) clusters;
     if clusters >= 0x0FFFFFF5 then bad "too many clusters for FAT32: larger clusters"
   | Fat16 ->
     if clusters < 4085 then bad "%d KB is too small for FAT16 (%d clusters, 4085 at least)" (total / 2) clusters;
     if clusters > 65524 then
       bad "%d MB is too large for FAT16 with clusters of %d KB (%d clusters, 65524 at most): FAT32"
         (total / 2048) (spc / 2) clusters);
  if first_data l + spc > total then bad "%d sectors: too small for a FAT volume" total;
  l

(* a label as the boot sector and the root hold it: 11 characters, capitals *)
let label_field label =
  let l = String.uppercase_ascii label in
  if String.length l > 11 then bad "a FAT volume's label has 11 characters at most: %S" label;
  String.iter (fun c ->
      if not ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || String.contains " _-!#$%&'()@^`{}~" c) then
        bad "a FAT volume's label of letters, digits, spaces and _-!#$%%&'()@^`{}~: %S" label) l;
  if l = "" then "NO NAME    " else l ^ String.make (11 - String.length l) ' '

(* not a boot disk: the code a BIOS would run says so and asks the next
   device (int 18h) *)
let boot_code b at =
  let msg = "This is not a boot disk: MyNOS made it for data.\r\n" in
  (* xor ax,ax; mov ds,ax; mov si,msg; loop: lodsb; or al,al; jz done;
     mov ah,0Eh; int 10h; jmp loop; done: int 18h; hlt *)
  let code_len = 21 in
  let msg_at = 0x7C00 + at + code_len in
  let code = [ 0x31; 0xC0; 0x8E; 0xD8; 0xBE; msg_at land 0xFF; msg_at lsr 8; 0xAC; 0x08; 0xC0;
               0x74; 0x06; 0xB4; 0x0E; 0xCD; 0x10; 0xEB; 0xF5; 0xCD; 0x18; 0xF4 ] in
  List.iteri (fun i v -> set_u8 b (at + i) v) code;
  Bytes.blit_string msg 0 b (at + code_len) (String.length msg);
  set_u8 b (at + code_len + String.length msg) 0

let boot_sector l ~label ~serial =
  let b = Bytes.make 512 '\000' in
  let fat32 = l.kind = Fat32 in
  let code_at = if fat32 then 0x5A else 0x3E in
  set_u8 b 0 0xEB; set_u8 b 1 (code_at - 2); set_u8 b 2 0x90;
  Bytes.blit_string "MYNOS   " 0 b 3 8;
  set_u16 b 11 512;
  set_u8 b 13 l.spc;
  set_u16 b 14 l.reserved;
  set_u8 b 16 l.nfats;
  set_u16 b 17 l.root_entries;
  if (not fat32) && l.total < 65536 then set_u16 b 19 l.total else set_u32 b 32 l.total;
  set_u8 b 21 0xF8;
  if not fat32 then set_u16 b 22 l.fat_sectors;
  set_u16 b 24 63; set_u16 b 26 255;
  set_u32 b 28 l.hidden;
  let ext = if fat32 then begin
      set_u32 b 36 l.fat_sectors;
      set_u16 b 40 0; set_u16 b 42 0;
      set_u32 b 44 2;                         (* the root's cluster *)
      set_u16 b 48 1; set_u16 b 50 6;         (* FSInfo, the boot sector's copy *)
      64
    end else 36 in
  set_u8 b ext 0x80;
  set_u8 b (ext + 2) 0x29;
  Bytes.blit_string serial 0 b (ext + 3) 4;
  Bytes.blit_string (label_field label) 0 b (ext + 7) 11;
  Bytes.blit_string (if fat32 then "FAT32   " else "FAT16   ") 0 b (ext + 18) 8;
  boot_code b code_at;
  set_u16 b 510 0xAA55;
  Bytes.to_string b

let fsinfo l =
  let b = Bytes.make 512 '\000' in
  set_u32 b 0 0x41615252;
  set_u32 b 484 0x61417272;
  set_u32 b 488 (l.clusters - 1);             (* free: all but the root's *)
  set_u32 b 492 3;                            (* where to look first *)
  set_u16 b 510 0xAA55;
  Bytes.to_string b

(* the root folder's first sector: the volume's label *)
let root_sector ~label ~stamp:(date, time) =
  let b = Bytes.make 512 '\000' in
  Bytes.blit_string (label_field label) 0 b 0 11;
  set_u8 b 11 0x08;
  set_u16 b 22 time; set_u16 b 24 date;
  Bytes.to_string b

type op = Data of int * string | Zeros of int * int
(* (a volume's sector, whole sectors) and (a volume's sector, a count) *)

let ops l ~label ~serial ?(stamp = (0x0021, 0)) () =
  if String.length serial <> 4 then bad "a volume's serial has 4 bytes";
  ignore (label_field label);
  let bs = boot_sector l ~label ~serial in
  let reserved = Bytes.make (l.reserved * 512) '\000' in
  Bytes.blit_string bs 0 reserved 0 512;
  if l.kind = Fat32 then begin
    let fi = fsinfo l in
    Bytes.blit_string fi 0 reserved 512 512;
    Bytes.blit_string bs 0 reserved (6 * 512) 512;
    Bytes.blit_string fi 0 reserved (7 * 512) 512
  end;
  let fat0 = Bytes.make 512 '\000' in
  (match l.kind with
   | Fat32 -> set_u32 fat0 0 0x0FFFFFF8; set_u32 fat0 4 0x0FFFFFFF; set_u32 fat0 8 0x0FFFFFFF
   | Fat16 -> set_u16 fat0 0 0xFFF8; set_u16 fat0 2 0xFFFF);
  let fats = List.concat_map (fun k ->
      let at = l.reserved + k * l.fat_sectors in
      [ Data (at, Bytes.to_string fat0); Zeros (at + 1, l.fat_sectors - 1) ]) (List.init l.nfats Fun.id) in
  let root_at = l.reserved + l.nfats * l.fat_sectors in
  let root_len = match l.kind with Fat16 -> root_sectors l | Fat32 -> l.spc in
  let root = [ Data (root_at, root_sector ~label ~stamp); Zeros (root_at + 1, root_len - 1) ] in
  (* the volume's last sectors: another file system's copy of its boot
     sector (NTFS keeps one there) found no more *)
  let tail = if l.total - 8 > root_at + root_len then [ Zeros (l.total - 8, 8) ] else [] in
  List.filter (function Zeros (_, 0) -> false | _ -> true)
    ([ Data (0, Bytes.to_string reserved) ] @ fats @ root @ tail)

let kind_name = function Fat16 -> "FAT16" | Fat32 -> "FAT32"

let describe l =
  Printf.sprintf "%s, %d MB: %d clusters of %d KB, %d reserved sectors, 2 FATs of %d sectors"
    (kind_name l.kind) (l.total / 2048) l.clusters (l.spc / 2) l.reserved l.fat_sectors
