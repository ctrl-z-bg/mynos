(* ntfsfs: the NTFS file system of a drive, read only, a service in OCaml
   speaking fs/1 (module Fs), as exfatfs and ext2fs (doc/decisions/ntfs.md,
   mynos-e35k.14): what Windows gives its external disks.
     ntfsfs.byte DEVICE   the NTFS volume of that block service, as the service
   ntfs-DEVICE, mounted at /mnt/DEVICE, read only, while the drive is there
   (started by Drives.watch). Nothing is ever written to the drive.

   On the disk: everything is a file, each a record (1 KB) of the master file
   table, the MFT, itself file 0. A record has attributes: the dates, the
   names, the data. A short one is in the record; a long one is elsewhere, and
   the record says in which runs of clusters. What does not fit goes on in
   other records, which a list (an attribute too) names. A folder is an index
   of its names: a tree, its first node in the record, the others in blocks of
   4 KB, of which a bitmap says the ones in use. Every sector of a record or of
   such a block ends with two bytes that say whether it was written whole.

   All that the disk says is checked before it is used: a damaged disk, or one
   made on purpose, gets an error for the file, and the service goes on. *)

exception Broken of string
exception Too_large
let broken fmt = Printf.ksprintf (fun s -> raise (Broken s)) fmt

let device = if Array.length Sys.argv > 1 then Sys.argv.(1) else (prerr_endline "usage: ntfsfs DEVICE"; exit 2)
let service_name = "ntfs-" ^ device
let say fmt = Printf.ksprintf (fun s -> Mynos.log ("ntfsfs: " ^ s ^ "\n")) fmt
let give_up fmt = Printf.ksprintf (fun s -> say "%s: %s: not mounted" device s; exit 0) fmt

(* ---- little-endian fields (an OCaml int has 31 bits on an i386) ---- *)

let u8 b i = Char.code (Bytes.get b i)
let u16 = Bytes.get_uint16_le
let fits v = if Int64.compare v 0L < 0 || Int64.compare v (Int64.of_int max_int) > 0 then raise Too_large else Int64.to_int v
let u64 b i = fits (Bytes.get_int64_le b i)
let u32 b i = fits (Int64.logand (Int64.of_int32 (Bytes.get_int32_le b i)) 0xFFFFFFFFL)
(* a file's number, and how many times its record was used before *)
let reference b i = fits (Int64.logand (Bytes.get_int64_le b i) 0xFFFFFFFFFFFFL), u16 b (i + 6)

(* UTF-16, as on the disk *)
let text b off units =
  let u = Bytes.sub b off (2 * units) and out = Buffer.create 64 in
  let rec go i = if i < Bytes.length u then begin
      let d = Bytes.get_utf_16le_uchar u i in
      Buffer.add_utf_8_uchar out (Uchar.utf_decode_uchar d);
      go (i + Uchar.utf_decode_length d)
    end in
  go 0;
  Buffer.contents out

(* ---- the volume ---- *)

let dev = match Block.connect ~service:device () with
  | d -> d | exception _ -> give_up "no such drive"
let base = match Drives.ntfs_start dev with
  | Some n -> n | None -> give_up "no NTFS volume"
let sectors = Sectors.make dev ~base                   (* (of 512 bytes, the block services') *)
let boot = Sectors.read sectors 0 1

let is_power n = n > 0 && n land (n - 1) = 0
(* a size said in so many of a unit, or, by a number over 0x80 (one less than
   0), as a power of two: of the unit for a cluster, of a byte for a record *)
let size_of v unit ~of_ = if v <= 0x80 then v * unit else if v >= 0xE0 then of_ * (1 lsl (256 - v)) else 0

let cluster, clusters, mft_at, record_size =
  let sector = u16 boot 11 in
  if not (is_power sector) || sector < 512 || sector > 4096 then give_up "sectors of a size that NTFS has not";
  let cluster = size_of (u8 boot 13) sector ~of_:sector in
  if not (is_power cluster) || cluster < sector || cluster > 2097152 then give_up "clusters of a size that NTFS has not";
  match
    let total = Int64.mul (Bytes.get_int64_le boot 40) (Int64.of_int (sector / 512)) in
    if Int64.compare total 0L <= 0 || Int64.compare total (Int64.of_int (Block.sectors dev - base)) > 0 then give_up "a volume longer than the drive";
    fits total / (cluster / 512), u64 boot 48
  with
  | exception Too_large -> give_up "too large for this machine"
  | clusters, mft ->
    let record = size_of (u8 boot 64) cluster ~of_:1 in
    if not (is_power record) || record < 512 || record > 65536 || mft >= clusters then give_up "its boot sector makes no sense";
    cluster, clusters, mft, record
let per = cluster / 512

(* the two bytes at the end of each sector of a record or an index block, put
   back where they were: they are those of its last writing, or it is one that
   was cut off *)
let whole what b =
  let at = u16 b 4 and n = u16 b 6 and size = Bytes.length b in
  if n <> size / 512 + 1 || at + 2 * n > 510 then broken "%s: its sectors' marks" what;
  let mark = u16 b at in
  for i = 1 to n - 1 do
    if u16 b (512 * i - 2) <> mark then broken "%s: written in part" what;
    Bytes.blit b (at + 2 * i) b (512 * i - 2) 2
  done

(* ---- attributes, and where their bytes are ---- *)

type run = { at : int; start : int; len : int }        (* its clusters [at]... are the disk's [start]...; -1: a hole *)

type stream = {
  size : int;
  valid : int;                  (* written up to there: the rest is zeros, whatever the disk has *)
  inside : Bytes.t option;      (* in the record *)
  runs : run array;
  unit : int;                   (* compressed, by so many clusters; 0: not *)
  encrypted : bool;
}

(* a run's number: n bytes, with a sign or without *)
let number b i n ~signed =
  let v = ref 0L in
  for k = n - 1 downto 0 do v := Int64.logor (Int64.shift_left !v 8) (Int64.of_int (u8 b (i + k))) done;
  if signed && n < 8 && u8 b (i + n - 1) >= 0x80 then v := Int64.sub !v (Int64.shift_left 1L (8 * n));
  !v

let runs_of b i stop ~from ~upto =
  let rec go i at lcn acc =
    let h = if i < stop then u8 b i else 0 in
    if h = 0 then (if at <> upto then broken "its runs are not as long as they say"; List.rev acc)
    else begin
      let n = h land 15 and m = h lsr 4 in
      if n = 0 || n > 8 || m > 8 || i + 1 + n + m > stop then broken "a run that makes no sense";
      let len = fits (number b (i + 1) n ~signed:false) in
      if len = 0 || len > upto - at then broken "a run that makes no sense";
      if m = 0 then go (i + 1 + n) (at + len) lcn ({ at; start = -1; len } :: acc)
      else begin
        let lcn = Int64.add lcn (number b (i + 1 + n) m ~signed:true) in
        let start = fits lcn in
        if start > clusters - len then broken "a run past the end of the disk";
        go (i + 1 + n + m) (at + len) lcn ({ at; start; len } :: acc)
      end
    end in
  go i from 0L []

type attribute = { kind : int; name : string; b : Bytes.t; off : int; stop : int; from : int }

let a_dates = 0x10 and a_list = 0x20 and a_name = 0x30 and a_volume = 0x70 and a_data = 0x80 and a_root = 0x90
and a_blocks = 0xA0 and a_bitmap = 0xB0 and a_reparse = 0xC0

(* those of one record *)
let attributes b =
  let used = min (u32 b 24) (Bytes.length b) in
  let rec go i acc =
    if i + 8 > used || Bytes.get_int32_le b i = -1l then List.rev acc
    else begin
      let kind = u32 b i and len = u32 b (i + 4) in
      if len < 24 || len land 7 <> 0 || len > used - i then broken "an attribute that makes no sense";
      let units = u8 b (i + 9) and at = u16 b (i + 10) in
      if at + 2 * units > len then broken "an attribute's name";
      if u8 b (i + 8) <> 0 && len < 64 then broken "an attribute that makes no sense";
      go (i + len) ({ kind; name = text b (i + at) units; b; off = i; stop = i + len; from = (if u8 b (i + 8) = 0 then 0 else u64 b (i + 16)) } :: acc)
    end in
  go (u16 b 20) []

let value a =                                          (* of one in the record *)
  let n = u32 a.b (a.off + 16) and at = u16 a.b (a.off + 20) in
  if u8 a.b (a.off + 8) <> 0 || at + n > a.stop - a.off then broken "an attribute's bytes";
  Bytes.sub a.b (a.off + at) n

let runs_in a =
  let last = Bytes.get_int64_le a.b (a.off + 24) in
  runs_of a.b (a.off + u16 a.b (a.off + 32)) a.stop ~from:a.from ~upto:(if last = -1L then a.from else fits last + 1)

(* an attribute, whole: its pieces may be in several records *)
let stream_of pieces =
  match List.sort (fun a b -> compare a.from b.from) pieces with
  | [] -> broken "an attribute that is not there"
  | a :: rest ->
    let flags = u16 a.b (a.off + 12) in
    let encrypted = flags land 0x4000 <> 0 in
    if u8 a.b (a.off + 8) = 0 then
      let v = value a in
      { size = Bytes.length v; valid = Bytes.length v; inside = Some v; runs = [||]; unit = 0; encrypted }
    else begin
      if a.from <> 0 then broken "an attribute without its beginning";
      let runs, _ = List.fold_left (fun (l, next) p ->
          if p.from <> next || u8 p.b (p.off + 8) = 0 then broken "an attribute with a piece missing";
          let r = runs_in p in
          (List.rev_append r l, List.fold_left (fun n r -> n + r.len) next r)) ([], 0) (a :: rest) in
      let size = u64 a.b (a.off + 48) in
      let unit = if flags land 0xFF = 0 then 0 else 1 lsl min 20 (u16 a.b (a.off + 34)) in
      if unit = 1 || unit * cluster > 1048576 then broken "a compression that NTFS has not";
      { size; valid = min size (u64 a.b (a.off + 56)); inside = None; runs = Array.of_list (List.rev runs); unit; encrypted }
    end

(* cluster number i of it: where on the disk (-1: in a hole), and how many
   follow there, itself counted *)
let locate s i =
  let n = Array.length s.runs in
  let rec find lo hi =
    if lo >= hi then lo
    else let m = (lo + hi + 1) / 2 in if s.runs.(m).at <= i then find m hi else find lo (m - 1) in
  if n = 0 then broken "a file longer than its clusters";
  let r = s.runs.(find 0 (n - 1)) in
  let k = i - r.at in
  if k >= r.len then broken "a file longer than its clusters";
  ((if r.start < 0 then -1 else r.start + k), r.len - k)

(* ---- compressed data: LZNT1, in chunks of 4 KB ---- *)

let unpack b size =
  let out = Bytes.make size '\000' and n = Bytes.length b in
  let rec chunk i o =
    if o < size && i + 2 <= n then begin
      let h = u16 b i in
      if h <> 0 then begin
        let i = i + 2 in
        let stop = i + (h land 0xFFF) + 1 in
        if stop > n then broken "compressed data cut short";
        let last = min size (o + 4096) in
        if h land 0x8000 = 0 then Bytes.blit b i out o (min (stop - i) (last - o))
        else begin
          let i = ref i and p = ref o in
          while !i < stop && !p < last do
            let flags = u8 b !i in
            incr i;
            for k = 0 to 7 do
              if !i < stop && !p < last then
                if flags land (1 lsl k) = 0 then (Bytes.set out !p (Bytes.get b !i); incr i; incr p)
                else begin
                  if !i + 2 > stop || !p = o then broken "compressed data that makes no sense";
                  (* (the further in the chunk, the more bits say how far back) *)
                  let v = u16 b !i in
                  let rec bits d n = if d >= 16 then bits (d lsr 1) (n + 1) else n in
                  let far = bits (!p - o - 1) 4 in
                  let back = v lsr (16 - far) + 1 and len = v land (0xFFFF lsr far) + 3 in
                  if back > !p - o then broken "compressed data that makes no sense";
                  for q = !p to min last (!p + len) - 1 do Bytes.set out q (Bytes.get out (q - back)) done;
                  p := min last (!p + len);
                  i := !i + 2
                end
            done
          done
        end;
        chunk stop (o + 4096)
      end
    end in
  chunk 0 0;
  out

(* unit number u of a compressed stream: all in holes, zeros; no hole in it, as
   it is; else what is there is the unit compressed. The last ones kept *)
let units : (stream * int * Bytes.t) list ref = ref []
let unit_of s u =
  match List.find_opt (fun (t, v, _) -> t == s && v = u) !units with
  | Some (_, _, b) -> b
  | None ->
    let buf = Buffer.create 65536 in
    let rec go i left =
      if left > 0 then
        match locate s i with
        | c, k when c >= 0 ->
          let k = min k left in
          Buffer.add_bytes buf (Sectors.read sectors (c * per) (k * per));
          go (i + k) (left - k)
        | _ -> () in
    let r = s.runs.(Array.length s.runs - 1) in
    go (u * s.unit) (min s.unit (r.at + r.len - u * s.unit));
    let size = s.unit * cluster in
    let b =
      if Buffer.length buf = size then Buffer.to_bytes buf
      else if Buffer.length buf = 0 then Bytes.make size '\000'
      else unpack (Buffer.to_bytes buf) size in
    units := (s, u, b) :: List.filteri (fun i _ -> i < 7) !units;
    b

(* n bytes from pos, all of them in it *)
let read s pos n =
  let out = Bytes.make n '\000' in
  let stop = min (pos + n) s.valid in
  (match s.inside with
   | Some b -> if stop > pos then Bytes.blit b pos out 0 (stop - pos)
   | None ->
     let rec go p =
       if p < stop then begin
         let k =
           if s.unit > 0 then begin
             let size = s.unit * cluster in
             let b = unit_of s (p / size) in
             let k = min (stop - p) (size - p mod size) in
             Bytes.blit b (p mod size) out (p - pos) k;
             k
           end else begin
             let c, follow = locate s (p / cluster) in
             let inside = p mod cluster in
             (* (follow clusters may be more bytes than an int of 31 bits has) *)
             let k = if follow > (stop - p) / cluster + 1 then stop - p else min (stop - p) (follow * cluster - inside) in
             if c >= 0 then begin
               let first = inside / 512 in
               let b = Sectors.read sectors (c * per + first) ((inside + k + 511) / 512 - first) in
               Bytes.blit b (inside mod 512) out (p - pos) k
             end;
             k
           end in
         go (p + k)
       end in
     go pos);
  out

(* ---- the MFT, and its records ---- *)

let record_of b what =
  if Bytes.sub_string b 0 4 <> "FILE" then broken "%s: no record" what;
  whole what b;
  b

let mft = ref { size = 0; valid = 0; inside = None; runs = [||]; unit = 0; encrypted = false }

let record n =
  if n < 0 || n >= !mft.size / record_size then broken "file %d: past the end of the table" n;
  record_of (read !mft (n * record_size) record_size) (Printf.sprintf "file %d" n)

(* the other records with this one's attributes, in the order of the list *)
let listed b ~base attrs f =
  match List.find_opt (fun a -> a.kind = a_list) attrs with
  | None -> ()
  | Some a ->
    let s = stream_of [ a ] in
    if s.size > 1048576 then broken "file %d: a list too long" base;
    let l = read s 0 s.size in
    let rec go i =
      if i + 26 <= s.size then begin
        let len = u16 l (i + 4) in
        if len < 26 || len > s.size - i then broken "file %d: its list" base;
        let n, _ = reference l (i + 16) in
        if n <> base then f n;
        go (i + len)
      end in
    ignore b;
    go 0

let extension n ~base =
  let b = record n in
  if u16 b 22 land 1 = 0 || fst (reference b 32) <> base then broken "file %d: its record %d is another's" base n;
  attributes b

(* a file's attributes, from all its records *)
let all_attributes n b =
  let own = attributes b in
  let seen = Hashtbl.create 4 and more = ref [] in
  listed b ~base:n own (fun m ->
      if not (Hashtbl.mem seen m) then begin
        if Hashtbl.length seen > 4096 then broken "file %d: too many records" n;
        Hashtbl.replace seen m ();
        more := extension m ~base:n :: !more
      end);
  List.concat (own :: List.rev !more)

let find_all attrs kind name = List.filter (fun a -> a.kind = kind && a.name = name) attrs

(* file 0 says where the MFT goes on, in records that may be in the parts that
   it says so: one after the other *)
let () =
  try
    let size = (record_size + 511) / 512 in
    let b = record_of (Bytes.sub (Sectors.read sectors (mft_at * per) size) 0 record_size) "the table of files" in
    let attrs = attributes b in
    let first = List.filter (fun a -> a.from = 0) (find_all attrs a_data "") in
    let pieces = ref first in
    mft := stream_of !pieces;
    if !mft.unit > 0 || !mft.inside <> None then broken "the table of files is compressed";
    let seen = Hashtbl.create 4 in
    listed b ~base:0 attrs (fun m ->
        if not (Hashtbl.mem seen m) then begin
          Hashtbl.replace seen m ();
          match find_all (extension m ~base:0) a_data "" with
          | [] -> ()
          | more -> pieces := !pieces @ more; mft := stream_of !pieces
        end);
    if !mft.size > 0 then ignore (locate !mft ((!mft.size - 1) / cluster))
  with
  | Broken why | Failure why -> give_up "%s" why
  | Too_large -> give_up "too large for this machine"
  | Invalid_argument _ | Not_found -> give_up "its table of files makes no sense"

(* ---- files ---- *)

type kind = Dir | File | Link of string

type inode = {
  n : int;
  seq : int;
  kind : kind;
  attrs : attribute list;
  dates : Bytes.t;
  links : int;
  length : float;
  data : stream Lazy.t;
  why_not : string;             (* its data cannot be had: why ("": they can) *)
}

let dates_of attrs = match find_all attrs a_dates "" with
  | a :: _ -> let v = value a in if Bytes.length v < 36 then broken "a file's dates" else v
  | [] -> broken "a file without its dates"

(* Windows' paths as ours: what is relative leads there; C:\... is C:/...,
   which is nowhere here *)
let path_of s =
  let s = if String.starts_with ~prefix:"\\??\\" s then String.sub s 4 (String.length s - 4) else s in
  String.map (function '\\' -> '/' | c -> c) s

(* what a reparse point is (a symbolic link, a folder that is another's, files
   that a part of Windows keeps its own way): a link's text, or why the data
   cannot be had *)
let reparse attrs ~flags =
  match find_all attrs a_reparse "" with
  | [] -> None, ""
  | l ->
    let s = stream_of l in
    if s.size < 8 || s.size > 65536 then broken "a reparse point";
    let v = read s 0 s.size in
    let tag = Bytes.get_int32_le v 0 in
    let names at =
      let name o = let from = at + u16 v o and len = u16 v (o + 2) in
        if from + len > s.size then broken "a link" else text v from (len / 2) in
      name 8 in
    if tag = 0xA000000Cl && s.size >= 20 then Some (path_of (names 20)), ""
    else if tag = 0xA0000003l && s.size >= 16 then Some (path_of (names 16)), ""
    else if tag = 0xA000001Dl && s.size > 12 then Some (Bytes.sub_string v 12 (s.size - 12)), ""       (* (WSL's: in UTF-8) *)
    else if tag = 0x80000017l then None, "compressed by Windows in a way of its own (WOF)"
    else if Int32.logand tag 0xFFFF0FFFl = 0x9000001Al && flags land 0x401000 = 0 then None, ""        (* (OneDrive's, and here) *)
    else None, Printf.sprintf "kept by a part of Windows in a way of its own (reparse point %lx)" tag

let load_inode n =
  let b = record n in
  if u16 b 22 land 1 = 0 then broken "file %d: not in use" n;
  if fst (reference b 32) <> 0 || Bytes.get_int64_le b 32 <> 0L then broken "file %d: a part of another" n;
  let attrs = all_attributes n b in
  let dates = dates_of attrs in
  let flags = u32 dates 32 land 0xFFFFFF in
  let folder = u16 b 22 land 2 <> 0 in
  let link, why_not = reparse attrs ~flags in
  let pieces = find_all attrs a_data "" in
  let length =
    if folder || pieces = [] then 0.
    else
      let a = List.fold_left (fun a b -> if b.from < a.from then b else a) (List.hd pieces) pieces in
      if u8 a.b (a.off + 8) = 0 then float (Bytes.length (value a)) else Int64.to_float (Bytes.get_int64_le a.b (a.off + 48)) in
  let data = lazy (stream_of pieces) in
  let link =
    if link = None && not folder && flags land 4 <> 0 && length > 8. && length < 8200. then
      (* (a link as Interix made them, and Linux's ntfs-3g does) *)
      let s = Lazy.force data in
      if s.encrypted then None
      else
        let v = read s 0 s.size in
        if Bytes.sub_string v 0 8 = "IntxLNK\001" then Some (text v 8 ((s.size - 8) / 2)) else None
    else link in
  (match link with Some "" -> broken "a link that leads nowhere" | Some l when String.contains l '\000' -> broken "a link with a NUL" | _ -> ());
  (* (a name for DOS beside the real one is no other link) *)
  let links = List.length (List.filter (fun a -> let v = value a in Bytes.length v >= 66 && u8 v 65 <> 2) (find_all attrs a_name "")) in
  { n; seq = u16 b 16; attrs; dates; links = max 1 links; length; data; why_not;
    kind = (match link with Some l -> Link l | None -> if folder then Dir else File) }

let inodes : (int, inode) Hashtbl.t = Hashtbl.create 64
let inode n = match Hashtbl.find_opt inodes n with
  | Some f -> f
  | None ->
    let f = load_inode n in
    if Hashtbl.length inodes >= 512 then Hashtbl.reset inodes;
    Hashtbl.replace inodes n f;
    f

(* ---- folders ---- *)

type entry = { name : string; file : int; used : int; folder : bool; special : bool; bytes : float }

let root = 5

(* the names in a node of the index: its header at h, the whole in b up to stop *)
let names_in b h stop f =
  if h + 16 > stop then broken "an index";
  let first = u32 b h and used = u32 b (h + 4) in
  if used > stop - h || first > used then broken "an index";
  let stop = h + used in
  let rec go i =
    if i + 16 > stop then broken "an index without an end";
    let len = u16 b (i + 8) and key = u16 b (i + 10) and flags = u16 b (i + 12) in
    if flags land 2 = 0 then begin
      if len < 16 || len > stop - i || key + 16 > len || key < 66 then broken "a name in an index";
      let k = i + 16 in
      let units = u8 b (k + 64) in
      if 66 + 2 * units > key then broken "a name in an index";
      if u8 b (k + 65) <> 2 then begin           (* (not a name for DOS) *)
        let file, used = reference b i in
        let attr = Bytes.get_int32_le b (k + 56) in
        let has bit = Int32.logand attr bit <> 0l in
        f { name = text b (k + 66) units; file; used; folder = has 0x10000000l; special = has 0x400l;
            bytes = Int64.to_float (Bytes.get_int64_le b (k + 48)) }
      end;
      go (i + len)
    end in
  go (h + first)

type folder = { by_name : (string, entry) Hashtbl.t; all : entry list }       (* (by its name in small letters) *)

let load_folder d =
  let index = "$I30" in
  let all = ref [] in
  (* (the file system's own files are not shown, nor a name that leads elsewhere: .., a/b) *)
  let keep e = if e.file >= 16 && not (Fs.misleading e.name) then all := e :: !all in
  let b = match find_all d.attrs a_root index with
    | a :: _ -> value a | [] -> broken "folder %d: no index" d.n in
  if Bytes.length b < 32 then broken "folder %d: its index" d.n;
  names_in b 16 (Bytes.length b) keep;
  (match find_all d.attrs a_blocks index with
   | [] -> ()
   | pieces ->
     let size = u32 b 8 in
     if not (is_power size) || size < 512 || size > 65536 then broken "folder %d: its index's blocks" d.n;
     let s = stream_of pieces and map = stream_of (find_all d.attrs a_bitmap index) in
     if s.size / size > 1048576 then broken "folder %d: its index too long" d.n;
     let map = read map 0 (min map.size (s.size / size / 8 + 1)) in
     for i = 0 to s.size / size - 1 do
       if i / 8 < Bytes.length map && u8 map (i / 8) land (1 lsl (i land 7)) <> 0 then begin
         let b = read s (i * size) size in
         if Bytes.sub_string b 0 4 <> "INDX" then broken "folder %d: block %d of its index" d.n i;
         whole (Printf.sprintf "folder %d: block %d of its index" d.n i) b;
         names_in b 24 size keep
       end
     done);
  let by_name = Hashtbl.create 64 in
  List.iter (fun e -> Hashtbl.add by_name (String.lowercase_ascii e.name) e) !all;
  { by_name; all = !all }

let folders : (int, folder) Hashtbl.t = Hashtbl.create 64
let folder d = match Hashtbl.find_opt folders d.n with
  | Some l -> l
  | None ->
    let l = load_folder d in
    if Hashtbl.length folders >= 64 then Hashtbl.reset folders;
    Hashtbl.replace folders d.n l;
    l

(* a name in a folder. Its own capitals first (Linux may have made two that
   differ by them alone), else any, of ASCII's letters: as Fsguard compares them *)
let step d name =
  let e = match Hashtbl.find_all (folder d).by_name (String.lowercase_ascii name) with
    | [] -> Fs.fail Fs.not_found
    | l -> (match List.find_opt (fun e -> e.name = name) l with Some e -> e | None -> List.hd l) in
  let f = inode e.file in
  if e.used <> 0 && f.seq <> e.used then broken "file %d: the name %s is of one that was there before" e.file e.name;
  f

let parts path = List.filter (fun s -> s <> "") (String.split_on_char '/' path)

(* a path's file, as ext2fs: a link on the way, or at the end if it is to be
   followed, is an error that says how much of the path is behind and what the
   link says; a folder that is again on its own way down is not entered (into:
   who asks is about to) *)
let lookup ?(into = false) ?(follow = true) path =
  let rec go above d behind = function
    | [] -> d
    | name :: rest ->
      if d.kind <> Dir then Fs.fail Fs.not_dir;
      let f = step d name in
      let above = d.n :: above in
      if f.kind = Dir && (into || rest <> []) && List.mem f.n above then Fs.fail Fs.io;
      let behind = behind + String.length name + (if behind > 0 then 1 else 0) in
      match f.kind with
      | Link text when follow || rest <> [] -> Fs.fail_link behind text
      | _ -> go above f behind rest in
  go [] (inode root) 0 (parts path)

let list path =
  let d = lookup ~into:true path in
  if d.kind <> Dir then Fs.fail Fs.not_dir;
  List.sort compare (List.map (fun e ->
      (* (a folder that is a link is no folder: asked of the file) *)
      let folder = e.folder && not (e.special && (match inode e.file with f -> f.kind <> Dir | exception (Broken _ | Too_large) -> true)) in
      (e.name, if folder then -1 else int_of_float (Float.min (Float.max 0. e.bytes) (float (max_int / 2))))) (folder d).all)

(* hundreds of nanoseconds since 1601 *)
let time b i = Int64.to_float (Bytes.get_int64_le b i) /. 1e7 -. 11644473600.

let info f =
  let flags = u32 f.dates 32 land 0xFFFFFF in
  { Fs.mode = (match f.kind with Dir -> 0o040755 | Link _ -> 0o120777 | File -> if flags land 1 <> 0 then 0o100555 else 0o100755);
    uid = 0; gid = 0; links = f.links; ino = f.n;
    size = (match f.kind with Dir -> 0. | Link l -> float (String.length l) | File -> f.length);
    atime = time f.dates 24; mtime = time f.dates 8; ctime = time f.dates 16 }

(* ---- open files ---- *)

type desc = {
  client : int;
  file : inode;
  data : stream;
  pos : int ref;                (* one for those a fork shares *)
  lender : int;                 (* the pager's: who lent it *)
  mutable holds : bool;         (* the pager's: the file mapped *)
  locks : Fslock.t ref;         (* one for all who have the file open *)
  look : bool;                  (* Fs.o_look *)
}

let descs : (int, desc) Hashtbl.t = Hashtbl.create 16
let next_fd = ref (Fs.pipe_fd - 200)        (* (as fatfs's, and why) *)
let rec new_fd () =
  let n = !next_fd in
  next_fd := if n + 1 >= Fs.pipe_fd then 3 else n + 1;
  if Hashtbl.mem descs n then new_fd () else n
let new_desc d = let fd = new_fd () in Hashtbl.replace descs fd d; fd

let alive pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive
  | None -> false
  | exception Mynos.Error _ -> false

(* (those of programs that ended without closing them) *)
let last_look = ref 0.
let forget_dead () =
  if Hashtbl.length descs > 32 && Mynos.uptime () -. !last_look > 10. then begin
    last_look := Mynos.uptime ();
    let dead = Hashtbl.fold (fun fd d l -> if alive d.client then l else fd :: l) descs [] in
    List.iter (Hashtbl.remove descs) dead
  end

let said = Hashtbl.create 8
let open_ me name flags =
  let has f = flags land f <> 0 in
  match lookup name with
  | exception Failure m when has Fs.o_creat && Fs.error_of m = Fs.not_found -> Fs.fail Fs.read_only
  | f ->
    if has Fs.o_creat && has Fs.o_excl then Fs.fail Fs.exists;
    if f.kind = Dir then Fs.fail Fs.is_dir;
    if has Fs.o_write || has Fs.o_trunc then Fs.fail Fs.read_only;
    let cannot why error =
      if not (Hashtbl.mem said f.n) && Hashtbl.length said < 100 then begin
        Hashtbl.replace said f.n ();
        say "%s: %s: not read: %s" device name why
      end;
      Fs.fail error in
    if f.why_not <> "" then cannot f.why_not Fs.io;
    let data = Lazy.force f.data in
    if data.encrypted then cannot "encrypted by Windows, for its user alone" Fs.denied;
    forget_dead ();
    let locks = match Hashtbl.fold (fun _ d l -> if d.file.n = f.n then Some d.locks else l) descs None with
      | Some l -> l | None -> ref [] in
    new_desc { client = me; file = f; data; pos = ref 0; lender = 0; holds = false; locks; look = has Fs.o_look }

let owned me fd = match Hashtbl.find_opt descs fd with
  | None -> Fs.fail Fs.not_open
  | Some d when d.client <> me -> Fs.fail Fs.denied
  | Some d -> d

let lock_alive = function
  | Fslock.Process p -> alive p
  | Fslock.Opened pos -> Hashtbl.fold (fun _ d yes -> yes || (d.pos == pos && alive d.client)) descs false

let close me fd d =
  Hashtbl.remove descs fd;
  if !(d.locks) <> [] then begin
    if not d.look then d.locks := Fslock.drop !(d.locks) (Fslock.Process me);
    if not (lock_alive (Fslock.Opened d.pos)) then d.locks := Fslock.drop !(d.locks) (Fslock.Opened d.pos)
  end

(* ---- the service ---- *)

(* the drive ejected (Drives.let_go), as fatfs's *)
let ended : [ `No | `Waits | `Ejected ] ref = ref `No
let eject caller =
  if not (Drives.may_eject caller ~service:service_name) then Fs.fail Fs.denied;
  Drives.not_busy (Hashtbl.fold (fun _ d l ->
      if d.client = Fsguard.pager () then (if d.holds then d.lender :: l else l)
      else if alive d.client then d.client :: l else l) descs []);
  ended := if Drives.let_go ~say:(say "%s") ~at:("/mnt/" ^ device) device then `Ejected else `Waits

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (q : a Fs.request) : a ->
    let me = caller.Ipc.pid in
    if !ended <> `No then failwith "not_found: the drive was ejected";
    let caller = match q with
      | Fs.Access (_, _, pid) when pid <> 0 ->
        if (Identity.of_pid me).Identity.user <> 0 then Fs.fail Fs.denied;
        { caller with pid }
      | _ -> caller in
    Fsguard.guard caller ~service:service_name q;
    try
      match q with
      | Fs.Open (name, flags) -> open_ me name flags
      | Fs.Close fd -> close me fd (owned me fd)
      | Fs.Read (fd, max) ->
        let d = owned me fd in
        let n = Stdlib.max 0 (min (min max Fs.io_max) (d.data.size - !(d.pos))) in
        let s = if n = 0 then "" else Bytes.unsafe_to_string (read d.data !(d.pos) n) in
        d.pos := !(d.pos) + n;
        s
      | Fs.Seek (fd, offset, whence) ->
        let d = owned me fd in
        let from = match whence with 0 -> 0 | 1 -> !(d.pos) | 2 -> d.data.size | _ -> Fs.fail Fs.invalid in
        if from + offset < 0 then Fs.fail Fs.invalid;
        d.pos := from + offset;
        !(d.pos)
      | Fs.List name -> list name
      | Fs.Stat (name, follow) -> info (lookup name ~follow)
      | Fs.Fstat fd -> info (owned me fd).file
      | Fs.Readlink name -> (match (lookup name ~follow:false).kind with Link l -> l | _ -> Fs.fail Fs.invalid)
      | Fs.Access (name, what, _) ->
        ignore (lookup name);
        if what land Fs.a_write <> 0 then Fs.fail Fs.read_only
      | Fs.Space -> ((if cluster >= 1024 then clusters * (cluster / 1024) else clusters / 2), 0)
      | Fs.Ready fd -> ignore (owned me fd); Fs.can_read
      | Fs.Wait _ -> Fs.fail Fs.invalid                   (* (tmpfs's pipes') *)
      | Fs.Share (fd, own) ->
        let d = owned me fd in
        new_desc { d with holds = false; pos = if own then ref !(d.pos) else d.pos }
      | Fs.Take (fd, pid) ->
        (match Hashtbl.find_opt descs fd with
         | None -> Fs.fail Fs.not_open
         | Some d -> Hashtbl.replace descs fd { d with client = Fsguard.heir ~fd ~caller:me ~owner:d.client pid })
      | Fs.Identity fd -> ((owned me fd).file.n, 1)       (* (nothing changes) *)
      | Fs.Lend fd ->
        let d = owned me fd in
        (match Fsguard.pager () with
         | -1 -> Fs.fail Fs.invalid
         | client -> new_desc { d with client; lender = me; look = true; holds = false; pos = ref 0 })
      | Fs.Lent (fd, hold) ->
        let d = owned me fd in
        if me <> Fsguard.pager () then Fs.fail Fs.denied;
        if hold then d.holds <- true;
        (d.lender, false)
      | Fs.Lock (fd, how, bytes) ->
        let d = owned me fd in
        let locks, reply = Fslock.ask !(d.locks) ~alive:lock_alive ~pid:me ~opened:d.pos how bytes in
        Option.iter (fun l -> d.locks := l) locks;
        reply
      | Fs.Finish -> if me <> 1 then eject caller
      | Fs.Write (fd, _) -> ignore (owned me fd); Fs.fail Fs.denied
      | Fs.Truncate (fd, _) -> ignore (owned me fd); Fs.fail Fs.denied
      | Fs.Remove _ | Fs.Rmdir _ | Fs.Mkdir _ | Fs.Rename _ | Fs.Set _ | Fs.Link _ | Fs.Symlink _ -> Fs.fail Fs.read_only
    with
    | Broken why -> say "%s: %s" device why; Fs.fail Fs.io
    | Too_large -> say "%s: a number too large for this machine" device; Fs.fail Fs.invalid
    | (Invalid_argument _ | Not_found | Stack_overflow | Out_of_memory) as e ->
      say "%s: %s" device (Printexc.to_string e); Fs.fail Fs.io }

let mount_and_watch () =
  let at = "/mnt/" ^ device in
  let rec ours n =
    match List.find_opt (fun (name, _, _) -> name = service_name) (Mynos.registered ()) with
    | Some (_, _, pid) -> pid = Mynos.getpid ()
    | None -> n > 0 && (Mynos.sleep 0.05; ours (n - 1)) in
  if not (ours 200) then begin
    say "%s: served by another already: this one ends" device;
    exit 0
  end;
  Drives.mount ~say:(say "%s") at service_name ~ro:true;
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
  (match ignore (folder (inode root)) with
   | () -> ()
   | exception (Broken why | Failure why) -> give_up "its root folder: %s" why
   | exception (Too_large | Invalid_argument _ | Not_found) -> give_up "its root folder makes no sense");
  (* ($Volume, file 3: whether Windows let go of it well. What its journal has
     and the files have not is not seen) *)
  (match find_all (inode 3).attrs a_volume "" with
   | a :: _ when (let v = value a in Bytes.length v >= 12 && u16 v 10 land 1 <> 0) ->
     say "%s: it was not left clean: what was changed last may not be there" device
   | _ -> ()
   | exception _ -> ());
  say "%s: NTFS, %d clusters of %d bytes, %d records of files, a cache of %d KB, service fs/1 as %s, read only" device clusters cluster
    (!mft.size / record_size) (Sectors.kb sectors) service_name;
  ignore (Domain.spawn mount_and_watch);
  Fs.serve service_name handle
