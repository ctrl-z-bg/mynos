(* xz files decompressed, by pieces (mynos-36y6.2: a release's image,
   NAME-pc.img.xz, made by xz -9). MyNOS has no xz nor LZMA of its own, in
   OCaml or in C: this is the format's decoder (the .xz file format 1.1.0,
   LZMA2, after xz-embedded's), in OCaml. Streams one after another, any
   number of blocks (xz -T0's), LZMA2 as their only filter; each block's
   check (none, CRC-32, CRC-64, SHA-256) taken, its sizes and the index
   compared with what came. A run of 64 KB of zeros (most of an image)
   goes through CRC-64 at once (its effect on the sum, worked out the first
   time). The dictionary is one buffer (xz -9's: 64 MB). Ints of 63 bits:
   on an i386 it says it cannot (Sha256.wide). *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

let m32 = Sha256.m32
let hexn s = int_of_string ("0x" ^ s)

(* {1 Input} *)

type input = { ic : in_channel; buf : Bytes.t; mutable pos : int; mutable len : int; mutable base : int }

let input ic = { ic; buf = Bytes.create 65536; pos = 0; len = 0; base = 0 }

let byte inp =
  if inp.pos >= inp.len then begin
    inp.base <- inp.base + inp.len;
    inp.len <- In_channel.input inp.ic inp.buf 0 65536;
    inp.pos <- 0;
    if inp.len = 0 then bad "the file is cut short"
  end;
  let c = Char.code (Bytes.unsafe_get inp.buf inp.pos) in
  inp.pos <- inp.pos + 1;
  c

let position inp = inp.base + inp.pos

let at_end inp =
  inp.pos >= inp.len && begin
    inp.base <- inp.base + inp.len;
    inp.len <- In_channel.input inp.ic inp.buf 0 65536;
    inp.pos <- 0;
    inp.len = 0
  end

let bytes inp n = String.init n (fun _ -> Char.chr (byte inp))

let le s off n =
  let v = ref 0 in
  for i = n - 1 downto 0 do v := (!v lsl 8) lor Char.code s.[off + i] done;
  !v

(* {1 Sums} *)

let crc32_table = lazy (
  let poly = hexn "EDB88320" in
  Array.init 256 (fun n ->
      let c = ref n in
      for _ = 1 to 8 do c := if !c land 1 = 1 then (!c lsr 1) lxor poly else !c lsr 1 done;
      !c))

let crc32_update crc s off len =
  let t = Lazy.force crc32_table and c = ref (crc lxor m32) in
  for i = off to off + len - 1 do
    c := Array.unsafe_get t ((!c lxor Char.code (Bytes.unsafe_get s i)) land 0xFF) lxor (!c lsr 8)
  done;
  !c lxor m32

let crc32 s = crc32_update 0 (Bytes.unsafe_of_string s) 0 (String.length s)

(* CRC-64 (ECMA-182, xz's), a register of 64 bits in two halves of 32 *)
let crc64_tables = lazy (
  let ph = hexn "C96C5795" and pl = hexn "D7870F42" in
  let th = Array.make 256 0 and tl = Array.make 256 0 in
  for n = 0 to 255 do
    let h = ref 0 and l = ref n in
    for _ = 1 to 8 do
      let carry = !l land 1 in
      l := (!l lsr 1) lor ((!h land 1) lsl 31);
      h := !h lsr 1;
      if carry = 1 then (l := !l lxor pl; h := !h lxor ph)
    done;
    th.(n) <- !h; tl.(n) <- !l
  done;
  (th, tl))

type crc64 = { mutable hi : int; mutable lo : int }

let crc64_bytes r s off len =
  let th, tl = Lazy.force crc64_tables in
  let h = ref r.hi and l = ref r.lo in
  for i = off to off + len - 1 do
    let x = (!l lxor Char.code (Bytes.unsafe_get s i)) land 0xFF in
    l := ((!l lsr 8) lor ((!h land 0xFF) lsl 24)) lxor Array.unsafe_get tl x;
    h := (!h lsr 8) lxor Array.unsafe_get th x
  done;
  r.hi <- !h; r.lo <- !l

(* 64 KB of zeros through the register: linear, so a table of what each of
   its 64 bits becomes (made once: 64 runs of 64 KB) *)
let zero_run = 65536
let zeros = Bytes.make zero_run '\000'
let zero_columns = lazy (
  Array.init 64 (fun i ->
      let r = { hi = (if i >= 32 then 1 lsl (i - 32) else 0); lo = (if i < 32 then 1 lsl i else 0) } in
      crc64_bytes r zeros 0 zero_run;
      (r.hi, r.lo)))

let crc64_zero_run r =
  let cols = Lazy.force zero_columns in
  let h = ref 0 and l = ref 0 in
  for i = 0 to 63 do
    let bit = if i < 32 then (r.lo lsr i) land 1 else (r.hi lsr (i - 32)) land 1 in
    if bit = 1 then (let ch, cl = cols.(i) in h := !h lxor ch; l := !l lxor cl)
  done;
  r.hi <- !h; r.lo <- !l

(* a block's check, fed with what it decompresses to *)
type check = {
  size : int;                        (* its bytes in the file *)
  feed : Bytes.t -> int -> int -> unit;
  value : unit -> string;            (* as the file has it *)
}

let check_of id =
  match id with
  | 0 -> { size = 0; feed = (fun _ _ _ -> ()); value = (fun () -> "") }
  | 1 ->
    let c = ref 0 in
    { size = 4; feed = (fun b o n -> c := crc32_update !c b o n);
      value = (fun () -> String.init 4 (fun i -> Char.chr ((!c lsr (8 * i)) land 0xFF))) }
  | 4 ->
    let r = { hi = m32; lo = m32 } in
    (* (whole runs of zeros at once; what is short of a run, byte by byte) *)
    let stage = Bytes.create zero_run and fill = ref 0 in
    let drain () =
      if !fill = zero_run && Bytes.equal stage zeros then crc64_zero_run r
      else crc64_bytes r stage 0 !fill;
      fill := 0 in
    let feed b o n =
      let o = ref o and n = ref n in
      while !n > 0 do
        let k = min !n (zero_run - !fill) in
        Bytes.blit b !o stage !fill k;
        fill := !fill + k; o := !o + k; n := !n - k;
        if !fill = zero_run then drain ()
      done in
    { size = 8; feed;
      value = (fun () ->
          drain ();
          let h = r.hi lxor m32 and l = r.lo lxor m32 in
          String.init 8 (fun i -> Char.chr (((if i < 4 then l lsr (8 * i) else h lsr (8 * (i - 4)))) land 0xFF))) }
  | 10 ->
    let s = Sha256.init () in
    { size = 32; feed = Sha256.feed s;
      value = (fun () ->
          let h = Sha256.hex s in
          String.init 32 (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2)))) }
  | n -> bad "a check this decoder does not know (%d): xz --check=crc64 makes one it does" n

(* {1 The range decoder} *)

type rc = { mutable range : int; mutable code : int; rin : input }

let top = 1 lsl 24

let rc_init rc =
  if byte rc.rin <> 0 then bad "LZMA: a range coder's first byte is not 0";
  rc.code <- 0;
  for _ = 1 to 4 do rc.code <- (rc.code lsl 8) lor byte rc.rin done;
  rc.range <- m32;
  if rc.code = m32 then bad "LZMA: a range coder that cannot start"

let normalize rc =
  if rc.range < top then begin
    rc.range <- rc.range lsl 8;
    rc.code <- (rc.code lsl 8) lor byte rc.rin
  end

let bit rc (p : int array) i =
  normalize rc;
  let prob = Array.unsafe_get p i in
  let bound = (rc.range lsr 11) * prob in
  if rc.code < bound then begin
    rc.range <- bound;
    Array.unsafe_set p i (prob + ((2048 - prob) lsr 5));
    0
  end else begin
    rc.range <- rc.range - bound;
    rc.code <- rc.code - bound;
    Array.unsafe_set p i (prob - (prob lsr 5));
    1
  end

(* a symbol of [limit] (a power of 2), its bits from the highest: 0 to limit - 1 *)
let bittree rc p base limit =
  let s = ref 1 in
  while !s < limit do s := (!s lsl 1) lor bit rc p (base + !s) done;
  !s - limit

let reverse rc p base n =
  let s = ref 1 and r = ref 0 in
  for i = 0 to n - 1 do
    let b = bit rc p (base + !s) in
    s := (!s lsl 1) lor b;
    r := !r lor (b lsl i)
  done;
  !r

let direct rc n =
  let r = ref 0 in
  for _ = 1 to n do
    normalize rc;
    rc.range <- rc.range lsr 1;
    let b = if rc.code >= rc.range then (rc.code <- rc.code - rc.range; 1) else 0 in
    r := (!r lsl 1) lor b
  done;
  !r

(* {1 The dictionary}: a buffer longer than the dictionary by an LZMA2
   chunk's most (2 MB), so that what a chunk makes is given out after it,
   before anything it may need is written over *)

type dict = {
  buf : Bytes.t;
  bsize : int;
  dsize : int;
  mutable w : int;            (* where the next byte goes *)
  mutable total : int;        (* bytes since its reset *)
  mutable out : int;          (* where what is not given out yet starts *)
  emit : Bytes.t -> int -> int -> unit;
}

let dict_make dsize emit =
  let bsize = dsize + (1 lsl 21) + 16 in
  if bsize > Sys.max_string_length then bad "a dictionary of %d MB: more than this MyNOS can hold" (dsize lsr 20);
  { buf = Bytes.create bsize; bsize; dsize; w = 0; total = 0; out = 0; emit }

let flush d =
  if d.w > d.out then d.emit d.buf d.out (d.w - d.out)
  else if d.w < d.out then (d.emit d.buf d.out (d.bsize - d.out); if d.w > 0 then d.emit d.buf 0 d.w);
  d.out <- d.w

let dict_reset d = flush d; d.total <- 0

let put d c =
  Bytes.unsafe_set d.buf d.w (Char.unsafe_chr c);
  d.w <- (if d.w + 1 = d.bsize then 0 else d.w + 1);
  d.total <- d.total + 1

(* the byte [dist] + 1 back *)
let get d dist =
  let i = d.w - dist - 1 in
  Char.code (Bytes.unsafe_get d.buf (if i < 0 then i + d.bsize else i))

let copy d dist len =
  if dist >= d.total || dist >= d.dsize then bad "LZMA: a match from before the dictionary's start";
  let src = let i = d.w - dist - 1 in if i < 0 then i + d.bsize else i in
  if src + len <= d.bsize && d.w + len <= d.bsize && src < d.w then begin
    (* without the buffer's end: by blits, an overlapping one (a run)
       doubling its distance at each *)
    let left = ref len and dst = ref d.w in
    while !left > 0 do
      let n = min !left (!dst - src) in
      Bytes.blit d.buf src d.buf !dst n;
      dst := !dst + n; left := !left - n
    done;
    d.w <- (if !dst = d.bsize then 0 else !dst);
    d.total <- d.total + len
  end else begin
    let s = ref src in
    for _ = 1 to len do
      put d (Char.code (Bytes.unsafe_get d.buf !s));
      s := (if !s + 1 = d.bsize then 0 else !s + 1)
    done
  end

(* {1 LZMA} *)

type lzma = {
  mutable lc : int; mutable lp : int; mutable pb : int; mutable props : bool;
  mutable state : int;
  mutable rep0 : int; mutable rep1 : int; mutable rep2 : int; mutable rep3 : int;
  is_match : int array;       (* state * 16 + pos state *)
  is_rep : int array; is_rep0 : int array; is_rep1 : int array; is_rep2 : int array;
  is_rep0_long : int array;
  dist_slot : int array;      (* 4 * 64 *)
  dist_special : int array;   (* 114 *)
  dist_align : int array;     (* 16 *)
  match_len : int array;      (* choice, choice2, low 16 * 8, mid 16 * 8, high 256 *)
  rep_len : int array;
  literal : int array;        (* 0x300 * 16 *)
}

let lzma_make () =
  let a n = Array.make n 1024 in
  { lc = 0; lp = 0; pb = 0; props = false; state = 0; rep0 = 0; rep1 = 0; rep2 = 0; rep3 = 0;
    is_match = a (12 * 16); is_rep = a 12; is_rep0 = a 12; is_rep1 = a 12; is_rep2 = a 12;
    is_rep0_long = a (12 * 16); dist_slot = a (4 * 64); dist_special = a 114; dist_align = a 16;
    match_len = a 514; rep_len = a 514; literal = a (0x300 * 16) }

let lzma_reset z =
  List.iter (fun p -> Array.fill p 0 (Array.length p) 1024)
    [ z.is_match; z.is_rep; z.is_rep0; z.is_rep1; z.is_rep2; z.is_rep0_long; z.dist_slot;
      z.dist_special; z.dist_align; z.match_len; z.rep_len; z.literal ];
  z.state <- 0; z.rep0 <- 0; z.rep1 <- 0; z.rep2 <- 0; z.rep3 <- 0

let lzma_props z b =
  if b > (4 * 5 + 4) * 9 + 8 then bad "LZMA: properties %d" b;
  z.pb <- b / 45;
  z.lp <- (b mod 45) / 9;
  z.lc <- b mod 9;
  if z.lc + z.lp > 4 then bad "LZMA2: lc + lp is more than 4";
  z.props <- true;
  lzma_reset z

let length rc p ps =
  if bit rc p 0 = 0 then 2 + bittree rc p (2 + ps * 8) 8
  else if bit rc p 1 = 0 then 10 + bittree rc p (130 + ps * 8) 8
  else 18 + bittree rc p 258 256

(* a chunk: [unpacked] bytes *)
let lzma_chunk z rc d unpacked =
  let goal = d.total + unpacked in
  let pb_mask = (1 lsl z.pb) - 1 and lp_mask = (1 lsl z.lp) - 1 and lc = z.lc in
  while d.total < goal do
    let ps = d.total land pb_mask and st = z.state in
    if bit rc z.is_match ((st lsl 4) + ps) = 0 then begin
      let prev = if d.total = 0 then 0 else get d 0 in
      let base = 0x300 * (((d.total land lp_mask) lsl lc) + (prev lsr (8 - lc))) in
      let lit = z.literal in
      let s = ref 1 in
      if st < 7 then
        while !s < 0x100 do s := (!s lsl 1) lor bit rc lit (base + !s) done
      else begin
        if z.rep0 >= d.total then bad "LZMA: a literal after a match from nowhere";
        let mb = ref (get d z.rep0 lsl 1) and off = ref 0x100 in
        while !s < 0x100 do
          let match_bit = !mb land !off in
          mb := !mb lsl 1;
          let b = bit rc lit (base + !off + match_bit + !s) in
          s := (!s lsl 1) lor b;
          if b = 1 then off := match_bit else off := !off land lnot match_bit
        done
      end;
      put d (!s land 0xFF);
      z.state <- (if st < 4 then 0 else if st < 10 then st - 3 else st - 6)
    end else begin
      let len =
        if bit rc z.is_rep st = 0 then begin
          z.rep3 <- z.rep2; z.rep2 <- z.rep1; z.rep1 <- z.rep0;
          let len = length rc z.match_len ps in
          z.state <- (if st < 7 then 7 else 10);
          let slot = bittree rc z.dist_slot ((if len < 6 then len - 2 else 3) * 64) 64 in
          if slot < 4 then z.rep0 <- slot
          else begin
            let limit = (slot lsr 1) - 1 in
            let r = (2 lor (slot land 1)) lsl limit in
            if slot < 14 then z.rep0 <- r + reverse rc z.dist_special (r - slot - 1) limit
            else begin
              let high = direct rc (limit - 4) in
              z.rep0 <- r + (high lsl 4) + reverse rc z.dist_align 0 4
            end
          end;
          len
        end else if bit rc z.is_rep0 st = 0 then begin
          if bit rc z.is_rep0_long ((st lsl 4) + ps) = 0 then begin
            z.state <- (if st < 7 then 9 else 11);
            1
          end else begin
            z.state <- (if st < 7 then 8 else 11);
            length rc z.rep_len ps
          end
        end else begin
          let d' =
            if bit rc z.is_rep1 st = 0 then z.rep1
            else begin
              let t = if bit rc z.is_rep2 st = 0 then z.rep2 else (let t = z.rep3 in z.rep3 <- z.rep2; t) in
              z.rep2 <- z.rep1;
              t
            end in
          z.rep1 <- z.rep0;
          z.rep0 <- d';
          z.state <- (if st < 7 then 8 else 11);
          length rc z.rep_len ps
        end in
      if len > goal - d.total then bad "LZMA2: a match past its chunk";
      copy d z.rep0 len
    end
  done

let be16 inp = let hi = byte inp in let lo = byte inp in (hi lsl 8) lor lo

(* {1 LZMA2}: chunks until the control byte 0 *)
let lzma2 inp d z =
  let rc = { range = 0; code = 0; rin = inp } in
  let need_dict = ref true and need_props = ref true in
  let rec go () =
    let c = byte inp in
    if c = 0 then flush d
    else begin
      if c >= 0xE0 || c = 1 then (dict_reset d; need_dict := false; need_props := true)
      else if !need_dict then bad "LZMA2: no dictionary reset first";
      if c >= 0x80 then begin
        (* (each byte read in its own let: OCaml reads an expression's
           operands right to left) *)
        let unpacked = ((c land 0x1F) lsl 16) + be16 inp + 1 in
        let packed = be16 inp + 1 in
        if c >= 0xC0 then (lzma_props z (byte inp); need_props := false)
        else if !need_props then bad "LZMA2: no properties first"
        else if c >= 0xA0 then lzma_reset z;
        let start = position inp in
        rc_init rc;
        lzma_chunk z rc d unpacked;
        normalize rc;                     (* (as after each bit: the chunk's last byte) *)
        if position inp <> start + packed || rc.code <> 0 then bad "LZMA2: a chunk not of its size";
        flush d
      end else begin
        if c > 2 then bad "LZMA2: a control byte %d" c;
        let n = be16 inp + 1 in
        for _ = 1 to n do put d (byte inp) done;
        flush d
      end;
      go ()
    end in
  go ()

(* {1 The file} *)

let magic = "\xFD7zXZ\000"

let vli inp =
  let rec go v shift n =
    if n = 9 then bad "a number of more than 9 bytes"
    else
      let b = byte inp in
      let v = v lor ((b land 0x7F) lsl shift) in
      if b land 0x80 = 0 then (if b = 0 && n > 0 then bad "a number not in its shortest form"; v)
      else go v (shift + 7) (n + 1) in
  go 0 0 0

let vli_of s pos =
  let rec go v shift =
    if !pos >= String.length s then bad "a block's header cut short";
    let b = Char.code s.[!pos] in
    incr pos;
    let v = v lor ((b land 0x7F) lsl shift) in
    if b land 0x80 = 0 then v else if shift >= 56 then bad "a number of more than 9 bytes" else go v (shift + 7) in
  go 0 0

let skip_padding inp n what = for _ = 1 to (4 - n land 3) land 3 do if byte inp <> 0 then bad "%s: padding not zero" what done

(* the stream's blocks and index, after its header; flags: the header's *)
let stream inp flags out =
  let check_id = Char.code flags.[1] in
  let records = ref [] and dicts = ref None in
  let rec blocks () =
    let start = position inp in
    let first = byte inp in
    if first <> 0 then begin
      let hsize = (first + 1) * 4 in
      let h = String.make 1 (Char.chr first) ^ bytes inp (hsize - 1) in
      if crc32 (String.sub h 0 (hsize - 4)) <> le h (hsize - 4) 4 then bad "a block's header: its CRC-32 is wrong";
      let bflags = Char.code h.[1] in
      if bflags land 0x3C <> 0 then bad "a block's header: flags this decoder does not know";
      let pos = ref 2 in
      let csize = if bflags land 0x40 <> 0 then Some (vli_of h pos) else None in
      let usize = if bflags land 0x80 <> 0 then Some (vli_of h pos) else None in
      if bflags land 3 <> 0 then bad "a block with filters before LZMA2 (BCJ...): xz without them";
      let id = vli_of h pos in
      if id <> 0x21 then bad "a block of filter %d: LZMA2 only" id;
      if vli_of h pos <> 1 then bad "LZMA2's properties are one byte";
      let p = Char.code h.[!pos] in
      incr pos;
      if p > 40 then bad "LZMA2: a dictionary of more than 4 GB";
      for i = !pos to hsize - 5 do if h.[i] <> '\000' then bad "a block's header: padding not zero" done;
      let dsize = if p = 40 then m32 else (2 lor (p land 1)) lsl (p / 2 + 11) in
      let check = check_of check_id in
      let got = ref 0 in
      let emit b o n = check.feed b o n; got := !got + n; out b o n in
      let d, z = match !dicts with
        | Some (d, z) when d.dsize = dsize -> { d with emit; w = 0; total = 0; out = 0 }, z
        | _ -> let d = dict_make dsize emit in d, lzma_make () in
      dicts := Some (d, z);
      let data = position inp in
      lzma2 inp d z;
      let compressed = position inp - data in
      (match csize with Some c when c <> compressed -> bad "a block not of the size its header says" | _ -> ());
      (match usize with Some u when u <> !got -> bad "a block that does not make the size its header says" | _ -> ());
      skip_padding inp compressed "a block";
      let want = check.value () in
      if bytes inp check.size <> want then bad "a block's check (%s) is wrong: the file is damaged"
          (match check_id with 1 -> "CRC-32" | 4 -> "CRC-64" | _ -> "SHA-256");
      records := (hsize + compressed + check.size, !got) :: !records;
      blocks ()
    end else begin
      (* the index: its records the blocks' *)
      let n = vli inp in
      let rs = ref [] in
      for _ = 1 to n do let u = vli inp in let s = vli inp in rs := (u, s) :: !rs done;
      let rs = List.rev !rs in
      if rs <> List.rev !records then bad "the index is not the blocks'";
      let isize = position inp - start in
      skip_padding inp isize "the index";
      let isize = (isize + 3) land lnot 3 in
      let _crc = bytes inp 4 in
      let foot = bytes inp 12 in
      if String.sub foot 10 2 <> "YZ" then bad "no stream footer";
      if String.sub foot 8 2 <> flags then bad "the stream footer's flags are not its header's";
      if (le foot 4 4 + 1) * 4 <> isize + 4 then bad "the stream footer's index size is wrong";
      if crc32 (String.sub foot 4 6) <> le foot 0 4 then bad "the stream footer's CRC-32 is wrong"
    end in
  blocks ()

(* the file's bytes, decompressed, given to [out] by pieces *)
let decode ic out =
  if not Sha256.wide then bad "not on this MyNOS, whose OCaml ints have 31 bits (an i386): on a 64-bit one";
  let inp = input ic in
  let rec streams first =
    if at_end inp then (if first then bad "an empty file")
    else begin
      let h4 = bytes inp 4 in
      if h4 = "\000\000\000\000" && not first then streams false      (* stream padding *)
      else begin
        let h = h4 ^ bytes inp 8 in
        if String.sub h 0 6 <> magic then bad "not an xz file";
        let flags = String.sub h 6 2 in
        if flags.[0] <> '\000' || Char.code flags.[1] land 0xF0 <> 0 then bad "stream flags this decoder does not know";
        if crc32 flags <> le h 8 4 then bad "the stream header's CRC-32 is wrong";
        stream inp flags out;
        streams false
      end
    end in
  streams true

(* how many bytes it decompresses to, from its indexes (at the end of each
   stream: read backwards), without decompressing it *)
let size ic =
  let len = In_channel.length ic |> Int64.to_int in
  let read at n = In_channel.seek ic (Int64.of_int at); really_input_string ic n in
  let rec back e total =
    if e = 0 then total
    else if e < 32 then bad "not an xz file"
    else
      if read (e - 4) 4 = "\000\000\000\000" then back (e - 4) total     (* stream padding *)
      else begin
        let foot = read (e - 12) 12 in
        if String.sub foot 10 2 <> "YZ" then bad "not an xz file (no stream footer)";
        let isize = (le foot 4 4 + 1) * 4 in
        let istart = e - 12 - isize in
        if istart < 12 then bad "an index past the file's start";
        let idx = read istart isize in
        if idx.[0] <> '\000' then bad "no index where the footer says";
        let pos = ref 1 in
        let n = vli_of idx pos in
        let blocks = ref 0 and sum = ref 0 in
        for _ = 1 to n do
          let u = vli_of idx pos in
          let s = vli_of idx pos in
          blocks := !blocks + ((u + 3) land lnot 3);
          sum := !sum + s
        done;
        let sstart = istart - !blocks - 12 in
        if sstart < 0 || read sstart 6 <> magic then bad "the index does not lead to a stream's start";
        back sstart (total + !sum)
      end in
  let r = back len 0 in
  In_channel.seek ic 0L;
  r
