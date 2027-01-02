(* exfatfs: the exFAT file system of a drive, a service in OCaml speaking fs/1
   (module Fs), as fatfs and ext2fs (doc/decisions/exfat.md, mynos-e35k.13):
   what most USB sticks over 32 GB and external disks come with.
     exfatfs.byte DEVICE   the exFAT volume of that block service, as the
   service exfat-DEVICE, mounted at /mnt/DEVICE while the drive is there
   (started by Drives.watch). Never the system's disk.

   On the disk: a bitmap says which clusters are in use; a file whose
   clusters follow each other has no chain in the FAT, only its first one and
   its length (most files); a name is a set of 32-byte slots with a checksum.
   The bitmap is kept whole in memory (1 MB for 1 TB), the FAT is not: it is
   read where a file is in pieces.

   Written: a file's data at once; the bitmap, the FAT and the entries of the
   files written before any request but a read, a write or a seek, during
   writes once a second, and a second after the last one. In that order: an
   entry never gives a cluster that the bitmap says is free. Before the first
   change the volume is marked "dirty", and no longer after two quiet
   seconds, as Windows and Linux do. One found dirty (pulled out while it was
   written) is walked at the start: the clusters its files have and the
   bitmap says are free are marked, so that no new file gets them; it stays
   dirty, for its own system to look at. Clusters of two files, or a chain
   that leads nowhere: read only. *)

exception Broken of string
exception Too_large

let device = if Array.length Sys.argv > 1 then Sys.argv.(1) else (prerr_endline "usage: exfatfs DEVICE"; exit 2)
let service_name = "exfat-" ^ device
let say fmt = Printf.ksprintf (fun s -> Mynos.log ("exfatfs: " ^ s ^ "\n")) fmt
let give_up fmt = Printf.ksprintf (fun s -> say "%s: %s: not mounted" device s; exit 0) fmt

(* ---- little-endian fields (an OCaml int has 31 bits on an i386) ---- *)

let u8 b i = Char.code (Bytes.get b i)
let u16 = Bytes.get_uint16_le
let fits v = if Int64.compare v 0L < 0 || Int64.compare v (Int64.of_int max_int) > 0 then raise Too_large else Int64.to_int v
let u64 b i = fits (Bytes.get_int64_le b i)
let long32 b i = Int64.logand (Int64.of_int32 (Bytes.get_int32_le b i)) 0xFFFFFFFFL
let u32 b i = fits (long32 b i)
let set_u8 b i v = Bytes.set b i (Char.unsafe_chr (v land 0xFF))
let set_u16 b i v = Bytes.set_uint16_le b i (v land 0xFFFF)
let set_u32 b i v = Bytes.set_int32_le b i (Int32.of_int v)
let set_u64 b i v = Bytes.set_int64_le b i (Int64.of_int v)

(* ---- the volume ---- *)

let dev = match Block.connect ~service:device () with
  | d -> d | exception _ -> give_up "no such drive"
let base = match Drives.exfat_start dev with
  | Some n -> n | None -> give_up "no exFAT volume"
let sectors = Sectors.make dev ~base
let boot = Sectors.read sectors 0 1

(* (all below in sectors of 512 bytes, the block services'; the volume's own
   may be up to 4096) *)
let shift = u8 boot 108 and cluster_shift = u8 boot 109
let () =
  if shift < 9 || shift > 12 || shift + cluster_shift > 25 then give_up "sectors or clusters of a size that exFAT has not";
  if u8 boot 105 <> 1 then give_up "a revision of exFAT that is not 1"
let cluster_bytes = 1 lsl (shift + cluster_shift)
let cluster_sectors = cluster_bytes / 512
let fat_at, heap, clusters, root =
  let per = 1 lsl (shift - 9) in
  match
    let number o = Int64.to_float (long32 boot o) in
    if number 88 *. float per +. number 92 *. float cluster_sectors +. float base >= float max_int then raise Too_large;
    u32 boot 80 * per, u32 boot 88 * per, u32 boot 92, u32 boot 96
  with
  | x -> x
  | exception Too_large -> give_up "too large for this machine"
let () =
  if clusters < 1 || root < 2 || root > clusters + 1 || fat_at < 1 || fat_at + (clusters + 2 + 127) / 128 > heap then
    give_up "its boot sector makes no sense";
  if base + heap + clusters * cluster_sectors > Block.sectors dev then give_up "a volume longer than the drive"

let flags = u16 boot 106
let found_dirty = flags land 2 <> 0
let writable = ref true
(* said once: from there nothing is written *)
let only_read why = if !writable then begin
    writable := false;
    say "%s: %s: read only from here" device why
  end
let () =
  if u8 boot 110 <> 1 then only_read "two FATs (TexFAT)";
  if flags land 4 <> 0 then only_read "it says that its medium fails"

let in_range c = c >= 2 && c <= clusters + 1
let sector_of c = heap + (c - 2) * cluster_sectors
let clusters_for bytes = bytes / cluster_bytes + (if bytes mod cluster_bytes > 0 then 1 else 0)

(* the tables (bitmap, FAT, folders): what the disk does not take is owed to
   it. Consecutive ones of these sectors, in one write *)
let write_table = Sectors.write_owing sectors
let write_sorted at (l : (int * Bytes.t) list) =
  let rec go = function
    | [] -> ()
    | (first, b) :: rest ->
      let rec same n acc = function
        | (i, b) :: rest when i = first + n && n < 128 -> same (n + 1) (b :: acc) rest
        | rest -> List.rev acc, rest in
      let run, rest = same 1 [ b ] rest in
      write_table (at first) (Bytes.concat Bytes.empty run);
      go rest in
  go (List.sort (fun (a, _) (b, _) -> compare a b) l)

(* ---- the FAT: the sectors changed are kept until they are written ---- *)

let fat_changed : (int, Bytes.t) Hashtbl.t = Hashtbl.create 16
let fat_last = ref (-1, Bytes.empty)          (* (a chain walked: the same sector 128 times) *)
let fat_sector i =
  if fst !fat_last = i then snd !fat_last
  else begin
    let b = match Hashtbl.find_opt fat_changed i with Some b -> b | None -> Sectors.read sectors (fat_at + i) 1 in
    fat_last := (i, b);
    b
  end
let the_end = -1
let fat_next c =
  let v = long32 (fat_sector (c / 128)) (4 * (c mod 128)) in
  if Int64.compare v 0xFFFFFFF7L >= 0 then the_end else try fits v with Too_large -> raise (Broken "a chain that leads nowhere")
let fat_set c v =
  let b = fat_sector (c / 128) in
  Bytes.set_int32_le b (4 * (c mod 128)) (if v = the_end then -1l else Int32.of_int v);
  Hashtbl.replace fat_changed (c / 128) b

(* ---- where things are: runs of clusters ---- *)

type run = { at : int; start : int; mutable len : int }      (* its cluster [at] and the next are at [start]... *)

(* a file's or a folder's data *)
type body = {
  mutable first : int;          (* 0: no clusters *)
  mutable size : int;
  mutable valid : int;          (* what was written of it: the rest is zeros, whatever the disk has there *)
  mutable whole : bool;         (* its clusters follow each other: nothing in the FAT *)
  mutable runs : run array;     (* (the first [n] of them; once walked) *)
  mutable n : int;
  mutable count : int;          (* the clusters in them; -1: not walked yet *)
}

let body first size valid whole = { first; size; valid; whole; runs = [||]; n = 0; count = (if first = 0 then 0 else -1) }

let add_run b c =
  if b.n > 0 && b.runs.(b.n - 1).start + b.runs.(b.n - 1).len = c then b.runs.(b.n - 1).len <- b.runs.(b.n - 1).len + 1
  else begin
    if b.n = Array.length b.runs then
      b.runs <- Array.append b.runs (Array.make (max 2 b.n) { at = 0; start = 0; len = 0 });
    b.runs.(b.n) <- { at = b.count; start = c; len = 1 };
    b.n <- b.n + 1
  end;
  b.count <- b.count + 1

(* (size -1: the root folder, as long as its chain) *)
let walk b =
  if b.count < 0 then begin
    let want = if b.size < 0 then clusters else clusters_for b.size in
    if not (in_range b.first) then raise (Broken "a first cluster that is not there");
    if b.whole then begin
      if want > clusters || not (in_range (b.first + max 0 (want - 1))) then raise (Broken "a file past the end of the disk");
      b.runs <- [| { at = 0; start = b.first; len = want } |]; b.n <- (if want > 0 then 1 else 0); b.count <- want
    end else begin
      b.runs <- [||]; b.n <- 0; b.count <- 0;
      let rec go c =
        if b.count < want && c <> the_end then begin
          if not (in_range c) then raise (Broken "a chain that leads nowhere");
          add_run b c;
          go (fat_next c)
        end in
      (try go b.first with e -> b.count <- -1; raise e);
      if b.size >= 0 && b.count < want then (b.count <- -1; raise (Broken "a chain shorter than its file"))
    end
  end

(* cluster number i of it, and how many follow on the disk, itself counted *)
let locate b i =
  let rec find lo hi =
    if lo >= hi then lo
    else let m = (lo + hi + 1) / 2 in if b.runs.(m).at <= i then find m hi else find lo (m - 1) in
  let r = b.runs.(find 0 (b.n - 1)) in
  (r.start + i - r.at, r.len - (i - r.at))

let last_cluster b = let r = b.runs.(b.n - 1) in r.start + r.len - 1

(* the pieces of bytes pos to pos + n (whole sectors, or the sectors they are
   in): f SECTOR SECTORS, in order *)
let pieces b pos n f =
  let a = pos / 512 and z = (pos + n + 511) / 512 in
  let rec go s =
    if s < z then begin
      let inside = s mod cluster_sectors in
      let c, follow = locate b (s / cluster_sectors) in
      let wanted = z - s in
      let k = if follow > wanted / cluster_sectors + 1 then wanted else min wanted (follow * cluster_sectors - inside) in
      f (sector_of c + inside) k;
      go (s + k)
    end in
  go a

let raw b pos n =
  let buf = Buffer.create n in
  pieces b pos n (fun s k -> Buffer.add_bytes buf (Sectors.read sectors s k));
  Buffer.to_bytes buf

let read_body b pos n =
  walk b;
  let out = Bytes.make n '\000' in
  let there = min n (b.valid - pos) in
  if there > 0 then Bytes.blit (raw b pos there) (pos mod 512) out 0 there;
  out

(* data at pos, not past what was written before, its clusters there *)
let write_body write b pos data =
  let n = String.length data in
  let a = pos / 512 * 512 and z = (pos + n + 511) / 512 * 512 in
  let buf = Bytes.make (z - a) '\000' in
  let old s =                                  (* a sector written in part *)
    let k = min 512 (b.valid - s) in
    if k > 0 then Bytes.blit (raw b s 512) 0 buf (s - a) k in
  if a < pos then old a;
  if pos + n < z && (z - 512 > a || a = pos) then old (z - 512);
  Bytes.blit_string data 0 buf (pos - a) n;
  let o = ref 0 in
  pieces b a (z - a) (fun s k -> write s (Bytes.sub buf !o (k * 512)); o := !o + k * 512);
  b.valid <- max b.valid (pos + n)

(* ---- the root folder's own entries: the bitmap and the table of capitals ---- *)

let root_body = body root (-1) max_int false
let root_data () =
  walk root_body;
  root_body.size <- root_body.count * cluster_bytes;
  root_body.valid <- root_body.size;
  read_body root_body 0 root_body.size

let bitmap_body, upcase_body, upcase_sum =
  match
    let d = root_data () in
    let rec find i bitmap upcase =
      if i + 32 > Bytes.length d || u8 d i = 0 then bitmap, upcase
      else match u8 d i with
        | 0x81 when u8 d (i + 1) land 1 = 0 -> find (i + 32) (Some (body (u32 d (i + 20)) (u64 d (i + 24)) max_int false)) upcase
        | 0x82 -> find (i + 32) bitmap (Some (body (u32 d (i + 20)) (u64 d (i + 24)) max_int false, Bytes.get_int32_le d (i + 4)))
        | _ -> find (i + 32) bitmap upcase in
    find 0 None None
  with
  | Some b, Some (u, sum) when b.size >= (clusters + 7) / 8 && u.size <= 131072 -> b, u, sum
  | _ -> give_up "no bitmap of its clusters, or no table of capitals"
  | exception (Broken why | Failure why) -> give_up "its root folder: %s" why
  | exception Too_large -> give_up "its root folder makes no sense"

(* (whole sectors, as they are written) *)
let bitmap = try read_body bitmap_body 0 (((clusters + 7) / 8 + 511) / 512 * 512) with
  | Broken why | Failure why -> give_up "its bitmap: %s" why
let bitmap_changed : (int, unit) Hashtbl.t = Hashtbl.create 16

let used c = let i = c - 2 in u8 bitmap (i lsr 3) land (1 lsl (i land 7)) <> 0
let free_count = ref 0
let () =
  let ones = Array.init 256 (fun v -> let rec n v = if v = 0 then 0 else (v land 1) + n (v lsr 1) in n v) in
  let taken = ref 0 in
  for i = 0 to clusters / 8 - 1 do taken := !taken + ones.(u8 bitmap i) done;
  for c = clusters / 8 * 8 + 2 to clusters + 1 do if used c then incr taken done;
  free_count := clusters - !taken

let mark c yes =
  if used c <> yes then begin
    let i = c - 2 in
    set_u8 bitmap (i lsr 3) (u8 bitmap (i lsr 3) lxor (1 lsl (i land 7)));
    free_count := !free_count + (if yes then -1 else 1);
    Hashtbl.replace bitmap_changed (i lsr 12) ()
  end

(* 65536 units of UTF-16, each one's capital *)
let capitals = Bytes.create 131072
let () =
  for i = 0 to 65535 do set_u16 capitals (2 * i) i done;
  match read_body upcase_body 0 upcase_body.size with
  | exception (Broken why | Failure why) -> give_up "its table of capitals: %s" why
  | t ->
    let sum = ref 0l in
    Bytes.iter (fun c ->
        sum := Int32.add (Int32.logor (Int32.shift_left !sum 31) (Int32.shift_right_logical !sum 1)) (Int32.of_int (Char.code c))) t;
    if !sum <> upcase_sum then only_read "its table of capitals is damaged";
    let n = Bytes.length t / 2 in
    let rec go i at =                       (* 0xFFFF, n: the next n are their own *)
      if i < n && at < 65536 then
        let v = u16 t (2 * i) in
        if v = 0xFFFF && i + 1 < n then go (i + 2) (at + u16 t (2 * i + 2))
        else (set_u16 capitals (2 * at) v; go (i + 1) (at + 1)) in
    go 0 0

(* ---- the tables written; the volume's "dirty" mark ---- *)

let flush_tables () =
  if Hashtbl.length bitmap_changed > 0 then begin
    let l = Hashtbl.fold (fun i () l ->
        let b = Bytes.make 512 '\000' in
        Bytes.blit bitmap (512 * i) b 0 512;
        (i, b) :: l) bitmap_changed [] in
    Hashtbl.reset bitmap_changed;
    (* (the bitmap's own clusters may be in pieces: a sector at a time then) *)
    if bitmap_body.n = 1 then write_sorted (fun i -> sector_of bitmap_body.first + i) l
    else List.iter (fun (i, b) -> pieces bitmap_body (512 * i) 512 (fun s _ -> write_table s b)) l
  end;
  if Hashtbl.length fat_changed > 0 then begin
    let l = Hashtbl.fold (fun i b l -> (i, b) :: l) fat_changed [] in
    write_sorted (fun i -> fat_at + i) l;
    Hashtbl.reset fat_changed;
    fat_last := (-1, Bytes.empty)
  end

let marked = ref false and last_change = ref 0.
let mark_volume yes =
  let b = Sectors.read sectors 0 1 in
  set_u16 b 106 (if yes then u16 b 106 lor 2 else u16 b 106 land lnot 2);
  write_table 0 b;
  marked := yes
(* before any change *)
let changing () =
  if not !writable then Fs.fail Fs.read_only;
  last_change := Mynos.uptime ();
  if not !marked && not found_dirty then mark_volume true

(* ---- clusters taken and given back ---- *)

let next_free = ref 2
let find_free () =
  if !free_count <= 0 then Fs.fail Fs.no_space;
  let rec go i left =
    if left < 0 then Fs.fail Fs.no_space
    else if i >= clusters then go 0 left
    else if i land 7 = 0 && u8 bitmap (i lsr 3) = 0xFF then go (i + 8) (left - 8)
    else if not (used (i + 2)) then i + 2
    else go (i + 1) (left - 1) in
  go (!next_free - 2) (clusters + 8)

(* one more at its end: the next on the disk if it is free; if not, a body
   without a chain gets one from here *)
let grow b =
  walk b;
  let c =
    if b.count > 0 && in_range (last_cluster b + 1) && not (used (last_cluster b + 1)) then last_cluster b + 1
    else find_free () in
  if b.count = 0 then begin b.first <- c; b.whole <- true end
  else begin
    let last = last_cluster b in
    if b.whole && c <> last + 1 then begin
      for i = b.first to last - 1 do fat_set i (i + 1) done;
      b.whole <- false
    end;
    if not b.whole then begin fat_set last c; fat_set c the_end end
  end;
  mark c true;
  next_free := c + 1;
  add_run b c

(* its clusters from number n on given back, once [between] has put on the
   disk an entry without them *)
let trim b n ~between =
  walk b;
  let cut = ref [] in
  while b.count > n do
    let r = b.runs.(b.n - 1) in
    let keep = max 0 (n - r.at) in
    cut := (r.start + keep, r.len - keep) :: !cut;
    b.count <- r.at + keep;
    if keep = 0 then b.n <- b.n - 1 else r.len <- keep
  done;
  if b.count = 0 then begin b.first <- 0; b.whole <- false end
  else if !cut <> [] && not b.whole then fat_set (last_cluster b) the_end;
  between ();
  List.iter (fun (s, k) -> for c = s to s + k - 1 do mark c false done) !cut

(* ---- names ---- *)

let bad_in_name = function '\000' .. '\031' | '"' | '*' | '/' | ':' | '<' | '>' | '?' | '\\' | '|' -> true | _ -> false

(* one that a damaged disk, or one made on purpose, may have and no program may
   see: cut by C at its NUL it is the folder itself, or it leads elsewhere *)
let misleading name = Fs.misleading name || String.exists (fun c -> c < ' ') name

(* UTF-16, as on the disk *)
let units name =
  let b = Buffer.create 64 in
  let rec go i = if i < String.length name then begin
      let d = String.get_utf_8_uchar name i in
      if not (Uchar.utf_decode_is_valid d) then Fs.fail Fs.invalid;
      Buffer.add_utf_16le_uchar b (Uchar.utf_decode_uchar d);
      go (i + Uchar.utf_decode_length d)
    end in
  go 0;
  Buffer.to_bytes b

let text u =
  let b = Buffer.create 64 in
  let rec go i = if i < Bytes.length u then begin
      let d = Bytes.get_utf_16le_uchar u i in
      Buffer.add_utf_8_uchar b (Uchar.utf_decode_uchar d);
      go (i + Uchar.utf_decode_length d)
    end in
  go 0;
  Buffer.contents b

(* in capitals, by the disk's own table: two names are one if these are *)
let capital u =
  let r = Bytes.create (Bytes.length u) in
  for i = 0 to Bytes.length u / 2 - 1 do set_u16 r (2 * i) (u16 capitals (2 * u16 u (2 * i))) done;
  Bytes.to_string r

let turned s v = ((((s land 1) lsl 15) lor (s lsr 1)) + v) land 0xFFFF
let name_hash cap = String.fold_left (fun s c -> turned s (Char.code c)) 0 cap
let set_sum b off n =
  let s = ref 0 in
  for i = 0 to 32 * n - 1 do if i <> 2 && i <> 3 then s := turned !s (u8 b (off + i)) done;
  !s

(* ---- dates: FAT's, a byte of hundredths, and the quarters of an hour from
   UTC (written here: UTC) ---- *)

let stamp t =
  (* (days and seconds while still a float: 31 bits on an i386) *)
  let t = Float.min (Float.max t 315532800.) 4354819198. in
  let days = int_of_float (t /. 86400.) in
  let rest = t -. Float.of_int days *. 86400. in
  let secs = int_of_float rest in
  (* days since 1970 to a date (Howard Hinnant's algorithm) *)
  let z = days + 719468 in
  let era = z / 146097 in
  let doe = z - era * 146097 in
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 in
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100) in
  let mp = (5 * doy + 2) / 153 in
  let d = doy - (153 * mp + 2) / 5 + 1 in
  let m = if mp < 10 then mp + 3 else mp - 9 in
  let y = yoe + era * 400 + (if m <= 2 then 1 else 0) in
  (((y - 1980) lsl 9) lor (m lsl 5) lor d,
   ((secs / 3600) lsl 11) lor ((secs / 60 mod 60) lsl 5) lor (secs mod 60 / 2),
   secs mod 2 * 100 + int_of_float ((rest -. Float.of_int secs) *. 100.))

let date_of b off ~hundredths ~zone =
  let date = u16 b (off + 2) and time = u16 b off in
  let y = 1980 + date lsr 9 and m = (date lsr 5) land 15 and d = date land 31 in
  let y = if m <= 2 then y - 1 else y in
  let era = y / 400 in
  let yoe = y - era * 400 in
  let doy = (153 * (if m > 2 then m - 3 else m + 9) + 2) / 5 + d - 1 in
  let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468 in
  let quarters = if zone land 0x80 = 0 then 0 else if zone land 0x40 <> 0 then (zone land 0x7F) - 128 else zone land 0x7F in
  float days *. 86400. +. float ((time lsr 11) * 3600 + ((time lsr 5) land 63) * 60 + (time land 31) * 2)
  +. float hundredths /. 100. -. float quarters *. 900.

(* in a file's first slot at [off] *)
let set_modified b off t =
  let date, time, h = stamp t in
  set_u16 b (off + 12) time; set_u16 b (off + 14) date; set_u8 b (off + 21) h; set_u8 b (off + 23) 0x80
let set_read b off t =
  let date, time, _ = stamp t in
  set_u16 b (off + 16) time; set_u16 b (off + 18) date; set_u8 b (off + 24) 0x80
let set_created b off t =
  let date, time, h = stamp t in
  set_u16 b (off + 8) time; set_u16 b (off + 10) date; set_u8 b (off + 20) h; set_u8 b (off + 22) 0x80

(* ---- folders ---- *)

let attr_dir = 0x10

type entry = {
  name : string;
  cap : string;                 (* its name in capitals *)
  slot : int;                   (* its first slot *)
  slots : int;
  mutable e : body;             (* (an open file's too) *)
  more : body list;             (* clusters that other slots of the set have (a maker's extensions) *)
}

(* a folder, known by its first cluster: as it is on the disk, with its
   entries decoded. Every change goes to the disk, to [data] and to the tables
   at once *)
type folder = {
  key : int;
  place : body;
  mutable data : Bytes.t;
  by_slot : (int, entry) Hashtbl.t;
  by_name : (string, entry) Hashtbl.t;       (* by [cap] *)
  mutable listed : entry list option;
  from : int array;             (* no run of k free slots begins before slot from.(k) *)
}
let longest = 19                (* a file's slot, its data's, 17 of its name *)

(* the entry whose set begins at slot i, if it is whole *)
let decode b i =
  let n = Bytes.length b / 32 and off = 32 * i in
  let count = u8 b (off + 1) + 1 in
  if count < 3 || count > 255 || i + count > n || u8 b (off + 32) <> 0xC0 || set_sum b off count <> u16 b (off + 2) then None
  else
    let length = u8 b (off + 35) in
    let named = (length + 14) / 15 in
    let rec right k = k >= count || (let t = u8 b (off + 32 * k) in (if k < 2 + named then t = 0xC1 else t >= 0xC0) && right (k + 1)) in
    if length = 0 || named > count - 2 || not (right 2) then None
    else
      let data o = let f = u8 b (o + 1) in
        body (u32 b (o + 20)) (u64 b (o + 24)) 0 (f land 2 <> 0) in
      match
        let u = Bytes.create (2 * length) in
        for k = 0 to length - 1 do set_u16 u (2 * k) (u16 b (off + 32 * (2 + k / 15) + 2 + 2 * (k mod 15))) done;
        let e = data (off + 32) in
        e.valid <- min e.size (u64 b (off + 40));
        let more = List.filter_map (fun k ->
            let o = off + 32 * k in
            if u8 b o = 0xE1 && u8 b (o + 1) land 1 <> 0 && u32 b (o + 20) <> 0 then Some (data o) else None)
            (List.init (count - 2) (fun k -> k + 2)) in
        { name = text u; cap = capital u; slot = i; slots = count; e; more }
      with
      | e -> if misleading e.name then None else Some e
      | exception Too_large -> None

let decode_all b f =
  let n = Bytes.length b / 32 in
  let rec go i =
    if i < n then
      match u8 b (32 * i) with
      | 0 -> i
      | 0x85 -> (match decode b i with Some e -> f e; go (i + e.slots) | None -> go (i + 1))
      | _ -> go (i + 1)
    else n in
  go 0

let indexed l e = Hashtbl.replace l.by_slot e.slot e; Hashtbl.add l.by_name e.cap e; l.listed <- None
let unindexed l e =
  Hashtbl.remove l.by_slot e.slot;
  let same = Hashtbl.find_all l.by_name e.cap in
  List.iter (fun _ -> Hashtbl.remove l.by_name e.cap) same;
  List.iter (fun x -> if x.slot <> e.slot then Hashtbl.add l.by_name e.cap x) (List.rev same);
  l.listed <- None

let folders : (int, folder) Hashtbl.t = Hashtbl.create 64
(* where each folder seen has its entry: the folder above, its slot there *)
let places : (int, int * int) Hashtbl.t = Hashtbl.create 64

let rec load key = match Hashtbl.find_opt folders key with
  | Some l -> l
  | None ->
    let place =
      if key = root then root_body
      else if key = 0 then body 0 0 0 false                       (* (a folder without a cluster: empty) *)
      else match Hashtbl.find_opt places key with
        | None -> Fs.fail Fs.not_found
        | Some (above, slot) -> (match Hashtbl.find_opt (load above).by_slot slot with Some e -> e.e | None -> Fs.fail Fs.not_found) in
    place.valid <- place.size;
    let data = read_body place 0 place.size in
    let l = { key; place; data; by_slot = Hashtbl.create 64; by_name = Hashtbl.create 64; listed = None; from = Array.make (longest + 1) 0 } in
    let stop = decode_all data (indexed l) in
    (* (after the end's mark nothing counts, whatever is there) *)
    Bytes.fill data (32 * stop) (Bytes.length data - 32 * stop) '\000';
    if key <> 0 then Hashtbl.replace folders key l;
    l

let entries l = match l.listed with
  | Some es -> es
  | None ->
    let es = List.sort (fun a b -> compare a.slot b.slot) (Hashtbl.fold (fun _ e es -> e :: es) l.by_slot []) in
    l.listed <- Some es;
    es

let attributes l e = u16 l.data (32 * e.slot + 4)
let is_folder l e = attributes l e land attr_dir <> 0

let store l first last =                       (* bytes [first] to [last] of it, by sectors *)
  let a = first / 512 * 512 and z = (last / 512 + 1) * 512 in
  let o = ref a in
  pieces l.place a (z - a) (fun s k -> write_table s (Bytes.sub l.data !o (k * 512)); o := !o + k * 512)

(* a set changed: its checksum, and to the disk *)
let summed l slot n = set_u16 l.data (32 * slot + 2) (set_sum l.data (32 * slot) n)
let seal l slot n =
  summed l slot n;
  store l (32 * slot) (32 * (slot + n) - 1)

let put_body d off b =
  set_u8 d (off + 1) (1 lor (if b.whole then 2 else 0));
  set_u64 d (off + 8) b.valid;
  set_u32 d (off + 20) b.first;
  set_u64 d (off + 24) b.size

(* a name looked for. What differs only by the capitals of letters that are
   not ASCII is not found (and cannot be made beside it): what a fence hides
   is so for a name as Fsguard compares them *)
let find l name =
  match Hashtbl.find_all l.by_name (capital (units name)) with
  | [] -> None
  | es ->
    let low = String.lowercase_ascii name in
    List.fold_left (fun best e -> if String.lowercase_ascii e.name <> low then best else
                         match best with Some b when b.slot < e.slot -> best | _ -> Some e) None es

let zero_cluster c =
  let z = Bytes.make (min cluster_bytes 65536) '\000' in
  let k = Bytes.length z / 512 in
  for i = 0 to cluster_sectors / k - 1 do write_table (sector_of c + i * k) z done

(* a new folder's data: a cluster of zeros *)
let new_folder () =
  let b = body 0 0 0 false in
  grow b;
  b.size <- cluster_bytes; b.valid <- cluster_bytes;
  zero_cluster b.first;
  b

(* into folder e of l (make: something is to be made there) *)
let enter ?(make = false) l e =
  if not (is_folder l e) then Fs.fail Fs.not_dir;
  if e.e.first = 0 && make then begin
    changing ();
    e.e <- new_folder ();
    flush_tables ();
    put_body l.data (32 * e.slot + 32) e.e;
    seal l e.slot e.slots
  end;
  if e.e.first <> 0 then Hashtbl.replace places e.e.first (l.key, e.slot);
  e.e.first

let parts path = List.filter (fun s -> s <> "") (String.split_on_char '/' path)

(* the same, on a way down through these folders. One of them again (a damaged
   disk, or one made on purpose): cp -r, find would go round in it for ever, so
   nobody goes in (mynos-9rep) *)
let into ?make above l e =
  if e.e.first <> 0 && is_folder l e && List.mem e.e.first above then Fs.fail Fs.io;
  enter ?make l e

(* the folders on the way to a path, its own first, and its last name *)
let way_to ?make path =
  match List.rev (parts path) with
  | [] -> Fs.fail Fs.invalid
  | last :: names ->
    (List.fold_left (fun above name ->
         let l = load (List.hd above) in
         match find l name with
         | Some e -> into ?make above l e :: above
         | None -> Fs.fail Fs.not_found) [ root ] (List.rev names), last)
let parent ?make path = let way, last = way_to ?make path in (List.hd way, last)

let directory path =
  if parts path = [] then root
  else
    let way, name = way_to path in
    let l = load (List.hd way) in
    match find l name with Some e -> into way l e | None -> Fs.fail Fs.not_found

(* the way to a path goes through this folder *)
let through key path =
  let rec go d = function
    | [] | [ _ ] -> false
    | name :: rest ->
      let l = load d in
      match find l name with
      | Some e when is_folder l e -> let k = enter l e in k = key || go k rest
      | _ -> false in
  key <> 0 && go root (parts path)

(* the first k free slots in a row; the folder one cluster longer if there
   are none. Not from the last slot of a sector: the file's slot has the
   checksum of the next one, its data's, and both change with every write to
   it, which must be one sector's *)
let rec free_slots l k =
  let n = Bytes.length l.data / 32 in
  let rec scan i run =
    if i >= n then None
    else if u8 l.data (32 * i) land 0x80 = 0 then (if run + 1 >= k && (i - k + 1) land 15 <> 15 then Some (i - k + 1) else scan (i + 1) (run + 1))
    else scan (i + 1) 0 in
  match scan l.from.(k) 0 with
  | Some s -> s
  | None ->
    l.from.(k) <- max l.from.(k) (n - k + 1);
    if n * 32 + cluster_bytes > 0x10000000 then Fs.fail Fs.no_space;    (* (a folder's most: 256 MB) *)
    let was = last_cluster l.place in
    grow l.place;
    zero_cluster (last_cluster l.place);
    (* (the root is as long as its chain: the new end of it on the disk first) *)
    if l.key = root then (fat_set was the_end; flush_tables (); fat_set was (last_cluster l.place));
    l.place.size <- l.place.size + cluster_bytes;
    l.place.valid <- l.place.size;
    flush_tables ();
    (match Hashtbl.find_opt places l.key with
     | Some (above, slot) when l.key <> root ->
       let a = load above in
       let e = Hashtbl.find a.by_slot slot in
       put_body a.data (32 * slot + 32) l.place;
       e.e <- l.place;
       seal a slot e.slots
     | _ -> ());
    l.data <- Bytes.cat l.data (Bytes.make cluster_bytes '\000');
    free_slots l k

let slots_taken l s k =
  for j = 1 to longest do
    if j >= k || (l.from.(j) >= s && l.from.(j) < s + k) then l.from.(j) <- max l.from.(j) (s + k)
  done
let slots_freed l s = for j = 1 to longest do l.from.(j) <- min l.from.(j) (max 0 (s - j + 1)) done

(* a name put in a folder, with these two slots (the file's, its data's), and
   not written yet. renaming: the slot of an entry that does not count, as it is
   the same *)
let new_entry ?(renaming = -1) l name (two : Bytes.t) =
  if name = "." || name = ".." || String.exists bad_in_name name then Fs.fail Fs.invalid;
  let u = units name in
  let length = Bytes.length u / 2 in
  if length = 0 || length > 255 then Fs.fail Fs.invalid;
  let cap = capital u in
  if List.exists (fun e -> e.slot <> renaming) (Hashtbl.find_all l.by_name cap) then Fs.fail Fs.exists;
  let named = (length + 14) / 15 in
  let n = 2 + named in
  let s = free_slots l n in
  let b = l.data and off = 32 * s in
  (* (the slot passed over: a 0 there would be the folder's end) *)
  if s > 0 && u8 b (off - 32) = 0 then (set_u8 b (off - 32) 0x05; store l (off - 32) (off - 1));
  Bytes.fill b off (32 * n) '\000';
  Bytes.blit two 0 b off 64;
  set_u8 b (off + 1) (n - 1);
  set_u8 b (off + 35) length;
  set_u16 b (off + 36) (name_hash cap);
  for k = 0 to named - 1 do
    let o = off + 32 * (2 + k) in
    set_u8 b o 0xC1;
    Bytes.blit u (30 * k) b (o + 2) (min 30 (2 * length - 30 * k))
  done;
  summed l s n;
  slots_taken l s n;
  match decode b s with Some e -> indexed l e; e | None -> raise (Broken "an entry just made")

(* the same, written *)
let add_entry d name two =
  let l = load d in
  let e = new_entry l name two in
  store l (32 * e.slot) (32 * (e.slot + e.slots) - 1);
  e.slot

(* the two slots of something new *)
let two_slots attr b =
  let two = Bytes.make 64 '\000' in
  set_u8 two 0 0x85;
  set_u16 two 4 attr;
  let now = Mynos.time () in
  set_created two 0 now; set_modified two 0 now; set_read two 0 now;
  set_u8 two 32 0xC0;
  put_body two 32 b;
  two

(* not written: what was its set is to be stored *)
let delete_entry l e =
  unindexed l e;
  slots_freed l e.slot;
  for i = e.slot to e.slot + e.slots - 1 do set_u8 l.data (32 * i) (u8 l.data (32 * i) land 0x7F) done
let store_set l e = store l (32 * e.slot) (32 * (e.slot + e.slots) - 1)

(* a file moved (mynos-9hl9): its new set is written, then the old one deleted.
   One write, if they are in one sector; else a machine that stops between the
   two leaves two names with the same clusters. So the new one says that it is
   the new one meanwhile, in a byte that exFAT does not use (the 26th of the
   file's slot), and the next time the volume is mounted, as it was not left
   clean, the other goes (check) *)
let moved_mark = 0x4D

(* ---- a volume found dirty: what its files have is marked ---- *)

let check () =
  let t0 = Mynos.uptime () in
  let seen = Bytes.make ((clusters + 7) / 8) '\000' in
  let twice = ref 0 and unmarked = ref 0 and things = ref 0 in
  (* each file's place, by its first cluster; those to change *)
  let firsts : (int, body * Bytes.t * entry) Hashtbl.t = Hashtbl.create 256 in
  let gone = ref [] and moved = ref [] in
  let take b =                              (* whether none of it was anybody's *)
    walk b;
    let before = !twice in
    for k = 0 to b.n - 1 do
      let r = b.runs.(k) in
      for c = r.start to r.start + r.len - 1 do
        let i = c - 2 in
        if u8 seen (i lsr 3) land (1 lsl (i land 7)) <> 0 then incr twice
        else set_u8 seen (i lsr 3) (u8 seen (i lsr 3) lor (1 lsl (i land 7)));
        if not (used c) then begin incr unmarked; if !writable then mark c true end
      done
    done;
    !twice = before in
  let rec folder b =
    b.valid <- b.size;
    let data = read_body b 0 b.size in
    let inside = ref [] in
    ignore (decode_all data (fun e ->
        incr things;
        let is_new (_, data, e) = u8 data (32 * e.slot + 25) = moved_mark in
        let here = (b, data, e) in
        if is_new here then moved := here :: !moved;
        let twin = match Hashtbl.find_opt firsts e.e.first with
          | Some ((_, _, o) as other) when e.e.first <> 0 && o.e.size = e.e.size && o.e.whole = e.e.whole && is_new other <> is_new here ->
            gone := (if is_new here then other else here) :: !gone; true
          | _ -> Hashtbl.replace firsts e.e.first here; false in
        let mine = not twin && take e.e in
        List.iter (fun m -> ignore (take m)) e.more;
        if mine && e.e.first <> 0 && u16 data (32 * e.slot + 4) land attr_dir <> 0 then inside := e.e :: !inside));
    List.iter folder !inside in
  (try
     ignore (take bitmap_body); ignore (take upcase_body); ignore (take root_body);
     folder root_body
   with Broken why -> only_read why);
  let put (b, data, e) =
    let at = 32 * e.slot / 512 * 512 and z = (32 * (e.slot + e.slots) + 511) / 512 * 512 in
    let o = ref at in
    pieces b at (z - at) (fun s k -> write_table s (Bytes.sub data !o (k * 512)); o := !o + k * 512) in
  if !writable && !twice = 0 then begin
    List.iter (fun ((_, data, e) as it) ->
        say "%s: %s: its move to another name, interrupted, brought to its end" device e.name;
        for i = e.slot to e.slot + e.slots - 1 do set_u8 data (32 * i) (u8 data (32 * i) land 0x7F) done;
        put it) !gone;
    List.iter (fun ((_, data, e) as it) ->
        let off = 32 * e.slot in
        set_u8 data (off + 25) 0;
        set_u16 data (off + 2) (set_sum data off e.slots);
        put it) !moved
  end;
  if !twice > 0 then only_read (Printf.sprintf "%d clusters of two files" !twice);
  say "%s: it was not left clean: %d files and folders looked at in %.1f s%s" device !things (Mynos.uptime () -. t0)
    (if !unmarked = 0 then "" else Printf.sprintf ", %d clusters of theirs were marked free" !unmarked)
let () = if found_dirty then (try check () with Failure why -> only_read why)

(* ---- open files (as fatfs's) ---- *)

type ident = { id : int; mutable version : int }

type file = {                   (* once for all who have it open *)
  mutable fdir : int;           (* the folder it is in *)
  mutable fslot : int;          (* -1: removed, or replaced, while open *)
  b : body;
  held : Fsguard.held;
  mutable locks : Fslock.t;
  mutable ident : ident option; (* (a nameless file's) *)
}

type desc = {
  client : int;
  file : file;
  pos : int ref;                (* one for those a fork shares *)
  writes : bool;
  append : bool;
  look : bool;                  (* Fs.o_look *)
  mapped : bool;                (* Fs.o_mapped *)
  lender : int;                 (* the pager's: who lent it *)
  mutable holds : bool;         (* the pager's: the file mapped *)
}

let descs : (int, desc) Hashtbl.t = Hashtbl.create 16
let next_fd = ref (Fs.pipe_fd - 200)        (* (as fatfs's, and why) *)
let rec new_fd () =
  let n = !next_fd in
  next_fd := if n + 1 >= Fs.pipe_fd then 3 else n + 1;
  if Hashtbl.mem descs n then new_fd () else n

let alive pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive
  | None -> false
  | exception Mynos.Error _ -> false

(* the file of an entry, if someone has it open; those who ended forgotten *)
let opened d slot =
  let dead = ref [] in
  let f = Hashtbl.fold (fun fd x acc ->
      if x.file.fdir = d && x.file.fslot = slot then
        (if alive x.client then Some x.file else (dead := fd :: !dead; acc))
      else acc) descs None in
  List.iter (Hashtbl.remove descs) !dead;
  f

let idents : (int * int, ident) Hashtbl.t = Hashtbl.create 16
let numbers = ref 0
let new_number () = incr numbers; !numbers
let ident_at f = if f.fslot >= 0 then Hashtbl.find_opt idents (f.fdir, f.fslot) else f.ident
let ident_of f = match ident_at f with
  | Some i -> i
  | None ->
    let i = { id = new_number (); version = new_number () } in
    if f.fslot >= 0 then Hashtbl.replace idents (f.fdir, f.fslot) i else f.ident <- Some i;
    i
let touched f = Option.iter (fun i -> i.version <- new_number ()) (ident_at f)

(* the files without a name that somebody has open; free once nobody has *)
let nameless : file list ref = ref []
let sweep () =
  let held f = Hashtbl.fold (fun _ x yes -> yes || (x.file == f && alive x.client)) descs false in
  let keep, drop = List.partition held !nameless in
  if drop <> [] then begin
    nameless := keep;
    let dead = Hashtbl.fold (fun fd x l -> if List.memq x.file drop then fd :: l else l) descs [] in
    List.iter (Hashtbl.remove descs) dead;
    List.iter (fun f -> trim f.b 0 ~between:ignore) drop;
    flush_tables ()
  end

(* an open file's entry as the file is now *)
let update_entry ?(date = true) f =
  if f.fslot >= 0 then begin
    let l = load f.fdir in
    match Hashtbl.find_opt l.by_slot f.fslot with
    | None -> ()
    | Some e ->
      let off = 32 * f.fslot in
      put_body l.data (off + 32) f.b;
      if date then begin
        let now = Mynos.time () in
        set_modified l.data off now; set_read l.data off now;
        set_u16 l.data (off + 4) (u16 l.data (off + 4) lor 0x20)
      end;
      e.e <- f.b;
      seal l f.fslot e.slots
  end

let pending : file list ref = ref []
let last_sync = ref 0.
let sync () =
  flush_tables ();
  let l = List.rev !pending in
  pending := [];
  List.iter update_entry l;
  last_sync := Mynos.uptime ()

(* the volume said to be clean: nothing left to write, nothing owed *)
let say_clean () =
  if !marked && !pending = [] && !nameless = [] && Hashtbl.length bitmap_changed = 0 && Hashtbl.length fat_changed = 0
     && Sectors.owes sectors = 0 then mark_volume false

let open_ me name fl =
  let has f = fl land f <> 0 in
  let writes = has Fs.o_write in
  let d, last = parent ~make:(has Fs.o_creat) name in
  let l = load d in
  let file = match find l last with
    | Some e when is_folder l e -> Fs.fail Fs.is_dir
    | Some _ when has Fs.o_creat && has Fs.o_excl -> Fs.fail Fs.exists
    | Some e ->
      if writes && not !writable then Fs.fail Fs.read_only;
      let f = match opened d e.slot with
        | Some f -> f
        | None -> { fdir = d; fslot = e.slot; b = e.e; locks = []; held = Fsguard.not_held (); ident = None } in
      if writes && has Fs.o_trunc then begin
        if has Fs.o_mapped && Fsguard.held f.held then Fs.fail Fs.mapped;
        if f.b.size > 0 || f.b.first <> 0 then begin
          changing ();
          touched f;
          walk f.b;                          (* (while its length is the one its clusters are for) *)
          f.b.size <- 0; f.b.valid <- 0;
          trim f.b 0 ~between:(fun () -> update_entry f);
          flush_tables ()
        end
      end;
      f
    | None when has Fs.o_creat ->
      changing ();
      let b = body 0 0 0 false in
      let slot = add_entry d last (two_slots (if Fs.new_mode fl land 0o222 = 0 then 0x21 else 0x20) b) in
      { fdir = d; fslot = slot; b; locks = []; held = Fsguard.not_held (); ident = None }
    | None -> Fs.fail Fs.not_found in
  let fd = new_fd () in
  Hashtbl.replace descs fd { client = me; file; pos = ref 0; writes; append = has Fs.o_append; look = has Fs.o_look;
                             mapped = has Fs.o_mapped; lender = 0; holds = false };
  fd

let owned me fd = match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d when d.client <> me -> Fs.fail Fs.denied
  | Some d -> d

(* room for this many bytes in it, then f; what was there before if it fails *)
let with_room b bytes f =
  walk b;
  let had = b.count in
  let back () =
    trim b had ~between:ignore;
    b.valid <- min b.valid b.size in
  match
    while b.count < clusters_for bytes do grow b done;
    f ()
  with
  | () -> ()
  | exception Mynos.Error _ -> back (); Fs.fail Fs.io           (* (Block's own: Failure "io: ...") *)
  | exception e -> back (); raise e

let leave_pending f =
  touched f;
  if not (List.memq f !pending) then pending := f :: !pending;
  if Mynos.uptime () -. !last_sync >= 1.0 then sync ()

let write_data = Sectors.write sectors
let write_file d data =
  let f = d.file in
  if data = "" then 0
  else begin
    changing ();
    if d.append then d.pos := f.b.size;
    let pos = !(d.pos) in
    if pos > max_int - String.length data then Fs.fail Fs.no_space;
    (* (on a disk nearly full, what there is room for) *)
    walk f.b;
    let data =
      if clusters_for (pos + String.length data) <= f.b.count + !free_count then data
      else
        let room = f.b.count + !free_count - pos / cluster_bytes in
        if room <= 0 then Fs.fail Fs.no_space
        else String.sub data 0 (min (String.length data) (room * cluster_bytes - pos mod cluster_bytes)) in
    let n = String.length data in
    with_room f.b (pos + n) (fun () ->
        (* what was never written before it: zeros *)
        while f.b.valid < pos do
          let k = min (pos - f.b.valid) (65536 - f.b.valid mod 65536) in
          write_body write_data f.b f.b.valid (String.make k '\000')
        done;
        write_body write_data f.b pos data);
    d.pos := pos + n;
    f.b.size <- max f.b.size (pos + n);
    leave_pending f;
    n
  end

let truncate f size =
  if size < 0 then Fs.fail Fs.invalid;
  if size > f.b.size then begin
    changing ();
    with_room f.b size ignore;
    f.b.size <- size;                        (* (not written: zeros, by [valid]) *)
    leave_pending f;
    sync ()
  end else if size < f.b.size then begin
    changing ();
    walk f.b;                                (* (as in open_) *)
    f.b.size <- size;
    f.b.valid <- min f.b.valid size;
    trim f.b (clusters_for size) ~between:(fun () -> update_entry f);
    touched f;
    sync ()
  end

let do_mkdir name =
  let d, last = parent ~make:true name in
  if find (load d) last <> None then Fs.fail Fs.exists;
  changing ();
  let b = new_folder () in
  Hashtbl.remove folders b.first;
  flush_tables ();
  match add_entry d last (two_slots attr_dir b) with
  | slot -> Hashtbl.replace places b.first (d, slot)
  | exception e -> trim b 0 ~between:ignore; flush_tables (); raise e

let remove name ~want_dir =
  let d, last = parent name in
  let l = load d in
  match find l last with
  | None -> Fs.fail Fs.not_found
  | Some e ->
    let dir = is_folder l e in
    if want_dir && not dir then Fs.fail Fs.not_dir;
    if not want_dir && dir then Fs.fail Fs.is_dir;
    if dir && Hashtbl.length (load (enter l e)).by_slot > 0 then Fs.fail Fs.not_empty;
    changing ();
    let key = e.e.first in
    (match if dir then None else opened d e.slot with
     | Some f ->
       delete_entry l e; store_set l e;
       f.ident <- Hashtbl.find_opt idents (d, e.slot);
       f.fslot <- -1;
       nameless := f :: !nameless
     | None ->
       walk e.e;
       delete_entry l e; store_set l e;
       if dir then begin Hashtbl.remove folders key; Hashtbl.remove places key end;
       trim e.e 0 ~between:ignore);
    Hashtbl.remove idents (d, e.slot);
    List.iter (fun m -> trim m 0 ~between:ignore) e.more;
    flush_tables ()

let do_rename name target =
  let d, last = parent name in
  let d2, last2 = parent ~make:true target in
  let l = load d in
  match find l last with
  | None -> Fs.fail Fs.not_found
  | Some e when d = d2 && last2 = e.name -> ()
  | Some e ->
    let dir = is_folder l e in
    if dir then ignore (directory name);
    if dir && through e.e.first target then Fs.fail Fs.invalid;    (* (into itself: lost with all it has) *)
    let over = match find (load d2) last2 with
      | Some t when d = d2 && t.slot = e.slot -> None              (* only the capitals *)
      | Some t ->
        let there = is_folder (load d2) t in
        if there && not dir then Fs.fail Fs.is_dir;
        if dir && not there then Fs.fail Fs.not_dir;
        (* (a file in the place of another: in its set, so that the name is
           there all the time, the old file's or the new one's) *)
        if not dir && t.name = last2 && t.more = [] && t.slot land 15 <> 15 then Some t
        else (remove target ~want_dir:there; None)
      | None -> None in
    changing ();
    let l2 = load d2 in
    (* (an open file's data, or a folder's that grew, is [e]'s own record) *)
    let open_ = opened d e.slot in
    let two = Bytes.sub l.data (32 * e.slot) 64 in
    let t, freed = match over with
      | None -> new_entry ~renaming:(if d = d2 then e.slot else -1) l2 last2 two, None
      | Some t ->
        let freed = match opened d2 t.slot with
          | Some f ->
            f.ident <- Hashtbl.find_opt idents (d2, t.slot);
            f.fslot <- -1;
            nameless := f :: !nameless;
            None
          | None -> walk t.e; Some t.e in
        (* (the set's length, its name's and its hash are this name's) *)
        let off = 32 * t.slot in
        Bytes.blit two 4 l2.data (off + 4) 28;
        set_u8 l2.data (off + 33) (u8 two 33);
        Bytes.blit two 40 l2.data (off + 40) 24;
        summed l2 t.slot t.slots;
        t, freed in
    t.e <- e.e;
    (* (what other slots of the old set had, a maker's own, is not carried to
       the new name) *)
    let new_set () =
      if over = None then store_set l2 t else store l2 (32 * t.slot) (32 * t.slot + 63) in
    let sector l slot = fst (locate l.place (32 * slot / cluster_bytes)), 32 * slot mod cluster_bytes / 512 in
    let at = sector l e.slot in
    let last_new = if over = None then t.slot + t.slots - 1 else t.slot + 1 in
    if at = sector l (e.slot + e.slots - 1) && at = sector l2 t.slot && at = sector l2 last_new then begin
      delete_entry l e;
      store_set l e
    end else begin
      let off = 32 * t.slot in
      let mark v = set_u8 l2.data (off + 25) v; summed l2 t.slot t.slots in
      mark moved_mark;
      new_set ();
      delete_entry l e;
      store_set l e;
      mark 0;
      store l2 off (off + 31)
    end;
    let i = Hashtbl.find_opt idents (d, e.slot) in
    Hashtbl.remove idents (d, e.slot);
    Hashtbl.remove idents (d2, t.slot);
    Option.iter (Hashtbl.replace idents (d2, t.slot)) i;
    Option.iter (fun f -> f.fdir <- d2; f.fslot <- t.slot) open_;
    if dir && e.e.first <> 0 then Hashtbl.replace places e.e.first (d2, t.slot);
    Option.iter (fun b -> trim b 0 ~between:ignore) freed;
    List.iter (fun m -> trim m 0 ~between:ignore) e.more;
    flush_tables ()

let lock_alive = function
  | Fslock.Process p -> alive p
  | Fslock.Opened pos -> Hashtbl.fold (fun _ d yes -> yes || (d.pos == pos && alive d.client)) descs false

let close me fd d =
  Hashtbl.remove descs fd;
  let f = d.file in
  if d.holds then Fsguard.let_go f.held d.client;
  if f.locks <> [] then begin
    if not d.look then f.locks <- Fslock.drop f.locks (Fslock.Process me);
    if not (lock_alive (Fslock.Opened d.pos)) then f.locks <- Fslock.drop f.locks (Fslock.Opened d.pos)
  end;
  if f.fslot < 0 then sweep ()

let elsewhere d = if d.mapped && Fsguard.held d.file.held then Fs.fail Fs.mapped

(* (no owners, and of the permissions one bit, "read only", that stops nobody:
   as fatfs says them) *)
let folder_info = { Fs.mode = 0o040755; uid = 0; gid = 0; size = 0.; links = 1; ino = 0; atime = 0.; mtime = 0.; ctime = 0. }
let info d slot (f : file option) =
  if slot < 0 then { folder_info with Fs.mode = 0o100755; links = 0; size = (match f with Some f -> float f.b.size | None -> 0.) }
  else begin
    let l = load d in
    let e = match Hashtbl.find_opt l.by_slot slot with Some e -> e | None -> Fs.fail Fs.not_found in
    let f = match f with Some _ -> f | None -> List.find_opt (fun f -> f.fdir = d && f.fslot = slot) !pending in
    let b = l.data and off = 32 * slot in
    let attr = u16 b (off + 4) in
    let mtime = match f with
      | Some f when List.memq f !pending -> Mynos.time ()
      | _ -> date_of b (off + 12) ~hundredths:(u8 b (off + 21)) ~zone:(u8 b (off + 23)) in
    let dir = attr land attr_dir <> 0 in
    { folder_info with
      Fs.mode = (if dir then 0o040755 else 0o100755) land (if attr land 1 <> 0 then lnot 0o222 else -1);
      size = (if dir then 0. else float (match f with Some f -> f.b.size | None -> e.e.size));
      atime = date_of b (off + 16) ~hundredths:0 ~zone:(u8 b (off + 24)); mtime; ctime = mtime }
  end

let entry_of path =
  if parts path = [] then None
  else
    let d, name = parent path in
    match find (load d) name with Some e -> Some (d, e.slot) | None -> Fs.fail Fs.not_found

let set d slot (c : Fs.change) =
  if slot >= 0 then begin
    changing ();
    let l = load d in
    let e = Hashtbl.find l.by_slot slot in
    let b = l.data and off = 32 * slot in
    let attr = u16 b (off + 4) in
    if c.Fs.to_mode >= 0 && attr land attr_dir = 0 then
      set_u16 b (off + 4) (attr land lnot 1 lor (if c.Fs.to_mode land 0o222 = 0 then 1 else 0));
    let at v = if v = -2. then Mynos.time () else v in
    if c.Fs.to_atime <> -1. then set_read b off (at c.Fs.to_atime);
    if c.Fs.to_mtime <> -1. then set_modified b off (at c.Fs.to_mtime);
    seal l slot e.slots
  end

(* ---- the service ---- *)

let changes (type a) (q : a Fs.request) = match q with
  | Fs.Open (_, flags) -> flags land (Fs.o_creat lor Fs.o_trunc) <> 0
  | Fs.Write _ | Fs.Truncate _ | Fs.Remove _ | Fs.Mkdir _ | Fs.Rmdir _ | Fs.Rename _ | Fs.Set _ -> true
  | _ -> false
let answers_for (type a) (q : a Fs.request) = match q with
  | Fs.Open _ -> false
  | Fs.Close _ | Fs.List "/" -> true
  | q -> changes q

(* something owed to the disk: tried again, every two seconds at most *)
let last_try = ref 0. and said = ref false
let owing () =
  if Sectors.owes sectors > 0 && not !said then begin
    said := true;
    say "%s: the disk does not take what is written (%s): nothing is changed till it does" device (Sectors.why sectors)
  end;
  if Sectors.owes sectors > 0 && Mynos.uptime () -. !last_try > 2. then begin
    ignore (Sectors.settle sectors);
    last_try := Mynos.uptime ()
  end;
  if !said && Sectors.owes sectors = 0 then begin
    said := false;
    say "%s: the disk takes what is written again: all of it is there" device
  end;
  Sectors.owes sectors > 0

(* the drive ejected (Drives.let_go), as fatfs's *)
let ended : [ `No | `Waits | `Ejected ] ref = ref `No
let eject caller =
  if not (Drives.may_eject caller ~service:service_name) then Fs.fail Fs.denied;
  Drives.not_busy (Hashtbl.fold (fun _ d l ->
      if d.client = Fsguard.pager () then (if d.holds then d.lender :: l else l)
      else if alive d.client then d.client :: l else l) descs []);
  sweep ();
  sync ();
  say_clean ();
  if Sectors.owes sectors > 0 then Fs.fail Fs.io;
  ended := if Drives.let_go ~eject:(not (Drives.from_disks caller)) ~say:(say "%s") ~at:("/mnt/" ^ device) device then `Ejected else `Waits

let self = Mynos.getpid ()

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (q : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    if !ended <> `No then failwith "not_found: the drive was ejected";
    let caller = match q with
      | Fs.Access (_, _, pid) when pid <> 0 ->
        if (Identity.of_pid me).Identity.user <> 0 then Fs.fail Fs.denied;
        { caller with pid }
      | _ -> caller in
    Fsguard.guard caller ~service:service_name q;
    if owing () && changes q then Fs.fail Fs.io;
    (* (between requests only: nobody has one of them in hand) *)
    if Hashtbl.length folders > 64 then Hashtbl.reset folders;
    let answer : a = try
      (match q with
       | Fs.Read _ | Fs.Write _ | Fs.Seek _ | Fs.Ready _ | Fs.Wait _ | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
       | Fs.Lend _ | Fs.Lent _ | Fs.Stat _ | Fs.Fstat _ | Fs.Access _ -> ()
       | _ -> if !pending <> [] || Hashtbl.length bitmap_changed > 0 || Hashtbl.length fat_changed > 0 then sync ());
      match q with
      | Fs.Open (name, flags) -> open_ me name flags
      | Fs.Close fd -> close me fd (owned me fd)
      | Fs.Read (fd, max) ->
        let d = owned me fd in
        elsewhere d;
        let n = Stdlib.max 0 (min (min max Fs.io_max) (d.file.b.size - !(d.pos))) in
        let s = if n = 0 then "" else Bytes.unsafe_to_string (read_body d.file.b !(d.pos) n) in
        d.pos := !(d.pos) + n;
        s
      | Fs.Write (fd, data) ->
        let d = owned me fd in
        if not d.writes then Fs.fail Fs.denied;
        elsewhere d;
        write_file d data
      | Fs.Seek (fd, offset, whence) ->
        let d = owned me fd in
        let from = match whence with 0 -> 0 | 1 -> !(d.pos) | 2 -> d.file.b.size | _ -> Fs.fail Fs.invalid in
        if from + offset < 0 then Fs.fail Fs.invalid;
        d.pos := from + offset;
        !(d.pos)
      | Fs.List name ->
        if me = self then begin
          if !nameless <> [] then sweep ();
          if Mynos.uptime () -. !last_change > 2. then say_clean ()
        end;
        let l = load (directory name) in
        List.map (fun e -> (e.name, if is_folder l e then -1 else e.e.size)) (entries l)
      | Fs.Remove name -> if not !writable then Fs.fail Fs.read_only; remove name ~want_dir:false
      | Fs.Rmdir name -> if not !writable then Fs.fail Fs.read_only; remove name ~want_dir:true
      | Fs.Mkdir name -> if not !writable then Fs.fail Fs.read_only; do_mkdir name
      | Fs.Rename (name, target) -> if not !writable then Fs.fail Fs.read_only; do_rename name target
      | Fs.Space ->
        if !nameless <> [] then sweep ();
        let kb n = if cluster_bytes >= 1024 then n * (cluster_bytes / 1024) else n / 2 in
        (kb clusters, if !writable then kb !free_count else 0)
      | Fs.Truncate (fd, size) ->
        let d = owned me fd in
        if not d.writes then Fs.fail Fs.denied;
        elsewhere d;
        truncate d.file size
      | Fs.Ready fd -> ignore (owned me fd); Fs.can_read + Fs.can_write
      | Fs.Wait _ -> Fs.fail Fs.invalid                   (* (tmpfs's pipes') *)
      | Fs.Share (fd, own) ->
        let d = owned me fd in
        let n = new_fd () in
        Hashtbl.replace descs n { d with holds = false; pos = if own then ref !(d.pos) else d.pos };
        n
      | Fs.Take (fd, pid) ->
        (match Hashtbl.find_opt descs fd with
         | None -> Fs.fail Fs.not_open
         | Some d -> Hashtbl.replace descs fd { d with client = Fsguard.heir ~fd ~caller:me ~owner:d.client pid })
      | Fs.Identity fd ->
        let d = owned me fd in
        elsewhere d;
        let i = ident_of d.file in
        (i.id, i.version)
      | Fs.Stat (name, _) -> (match entry_of name with None -> folder_info | Some (d, slot) -> info d slot None)
      | Fs.Fstat fd -> let f = (owned me fd).file in info f.fdir f.fslot (Some f)
      | Fs.Set ((-1, name, _), c) -> Option.iter (fun (d, slot) -> set d slot c) (entry_of name)
      | Fs.Set ((fd, _, _), c) ->
        let d = owned me fd in
        Fsguard.may_set caller ~service:service_name ~writable:d.writes;
        set d.file.fdir d.file.fslot c
      | Fs.Link _ | Fs.Symlink _ | Fs.Readlink _ -> Fs.fail Fs.invalid
      | Fs.Access (name, what, _) ->
        ignore (entry_of name);
        if what land Fs.a_write <> 0 && not !writable then Fs.fail Fs.read_only
      | Fs.Finish -> if me <> 1 then eject caller else (sweep (); flush_tables (); say_clean ())
      | Fs.Lend fd ->
        let d = owned me fd in
        let client = Fsguard.pager () in
        if client < 0 then Fs.fail Fs.invalid;
        let n = new_fd () in
        Hashtbl.replace descs n { d with client; lender = me; mapped = false; append = false; look = true; holds = false; pos = ref 0 };
        n
      | Fs.Lent (fd, hold) ->
        let d = owned me fd in
        if me <> Fsguard.pager () then Fs.fail Fs.denied;
        if hold && not d.holds then (d.holds <- true; Fsguard.hold d.file.held me);
        (d.lender, d.writes)
      | Fs.Lock (fd, how, bytes) ->
        let d = owned me fd in
        let locks, reply = Fslock.ask d.file.locks ~alive:lock_alive ~pid:me ~opened:d.pos how bytes in
        Option.iter (fun l -> d.file.locks <- l) locks;
        reply
    with
    (* (a change left midway: nothing more is written over it) *)
    | Broken why -> Hashtbl.reset folders; only_read why; Fs.fail Fs.io
    | Too_large -> Fs.fail Fs.invalid
    | (Invalid_argument _ | Not_found | Stack_overflow | Out_of_memory) as e ->
      Hashtbl.reset folders; if changes q then only_read (Printexc.to_string e); Fs.fail Fs.io in
    if Sectors.owes sectors > 0 && (ignore (owing ()); answers_for q) then Fs.fail Fs.io;
    answer }

(* a request to ourselves once a second while something is left to write or to
   say: the root listed *)
let ticker () =
  let client = ref None in
  while true do
    Mynos.sleep 1.;
    if !pending <> [] || !marked || !nameless <> [] || Sectors.owes sectors > 0 then
      try
        let c = match !client with Some c -> c | None -> let c = Fs.connect service_name in client := Some c; c in
        ignore (Fs.call c (Fs.List "/"))
      with _ -> client := None
  done

let mount_and_watch () =
  let at = "/mnt/" ^ device in
  let rec ours n =
    match List.find_opt (fun (name, _, _) -> name = service_name) (Mynos.registered ()) with
    | Some (_, _, pid) -> pid = self
    | None -> n > 0 && (Mynos.sleep 0.05; ours (n - 1)) in
  if not (ours 200) then begin
    say "%s: served by another already: this one ends" device;
    exit 0
  end;
  Drives.mount ~say:(say "%s") at service_name ~ro:(not !writable);
  let d = Block.connect ~service:device () in
  let rec gone n =
    n = 0 || match Block.read d 0 1 with _ -> false | exception _ -> Mynos.sleep 0.5; gone (n - 1) in
  while not (!ended = `Ejected || gone 3) do Mynos.sleep 2. done;
  if !ended = `No then begin
    (try Mount.call (Mount.Umount at) with _ -> ());
    say "%s gone: %s unmounted" device at
  end;
  Mynos.sleep 0.2;                             (* (the answer to who ejected it gone out) *)
  exit 0

let () =
  (match load root with
   | _ -> ()
   | exception (Broken why | Failure why) -> give_up "its root folder: %s" why);
  say "%s: exFAT, %d clusters of %d KB, a cache of %d KB, service fs/1 as %s" device clusters (cluster_bytes / 1024)
    (Sectors.kb sectors) service_name;
  ignore (Thread.create ticker ());
  ignore (Domain.spawn mount_and_watch);
  Fs.serve service_name handle
