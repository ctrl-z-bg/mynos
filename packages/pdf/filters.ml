(* The standard filters of streams (ISO 32000-1, 7.4): FlateDecode (zlib
   or raw DEFLATE, RFC 1950/1951), LZWDecode, ASCIIHexDecode,
   ASCII85Decode, RunLengthDecode, and the predictors of the first two
   (TIFF 2, PNG's). The image filters (DCTDecode, JPXDecode, CCITTFax,
   JBIG2) are left to their readers. Damaged data gives what was decoded
   before the damage, as readers do: a page with half a picture beats an
   error. No input or output. *)

exception Error of string

(* ---- an output buffer of bytes ---- *)

type out = { mutable b : Bytes.t; mutable n : int; limit : int }

let out_create ?(limit = 512 * 1024 * 1024) size = { b = Bytes.create (max 64 size); n = 0; limit }

let grow o need =
  if o.n + need > Bytes.length o.b then begin
    let size = max (o.n + need) (2 * Bytes.length o.b) in
    if size > o.limit then raise (Error "too large");
    let nb = Bytes.create size in
    Bytes.blit o.b 0 nb 0 o.n;
    o.b <- nb
  end

let put o c =
  if o.n >= Bytes.length o.b then grow o 1;
  Bytes.unsafe_set o.b o.n c; o.n <- o.n + 1

let contents o = Bytes.sub_string o.b 0 o.n

(* ---- inflate ---- *)

type bits = { d : string; mutable p : int; mutable buf : int; mutable cnt : int; lim : int }

exception Ended

let need s n =
  while s.cnt < n do
    if s.p >= s.lim then raise Ended;
    s.buf <- s.buf lor (Char.code (String.unsafe_get s.d s.p) lsl s.cnt);
    s.p <- s.p + 1; s.cnt <- s.cnt + 8
  done

let getbits s n =
  need s n;
  let v = s.buf land ((1 lsl n) - 1) in
  s.buf <- s.buf lsr n; s.cnt <- s.cnt - n; v

(* a Huffman code as a table of 2^maxlen entries: symbol lsl 4 lor length *)
type huff = { table : int array; maxlen : int }

let build lengths n =
  let maxlen = ref 0 in
  for i = 0 to n - 1 do if lengths.(i) > !maxlen then maxlen := lengths.(i) done;
  let maxlen = max 1 !maxlen in
  let table = Array.make (1 lsl maxlen) 0 in
  let count = Array.make 16 0 in
  for i = 0 to n - 1 do count.(lengths.(i)) <- count.(lengths.(i)) + 1 done;
  count.(0) <- 0;
  let next = Array.make 16 0 in
  let code = ref 0 in
  for len = 1 to 15 do code := (!code + count.(len - 1)) lsl 1; next.(len) <- !code done;
  for sym = 0 to n - 1 do
    let len = lengths.(sym) in
    if len > 0 then begin
      let c = next.(len) in
      next.(len) <- c + 1;
      (* the code's bits reversed: DEFLATE sends them from the top *)
      let r = ref 0 in
      for i = 0 to len - 1 do if c land (1 lsl i) <> 0 then r := !r lor (1 lsl (len - 1 - i)) done;
      let step = 1 lsl len in
      let e = (sym lsl 4) lor len in
      let j = ref !r in
      while !j < Array.length table do table.(!j) <- e; j := !j + step done
    end
  done;
  { table; maxlen }

let decode s h =
  (* at the end of the data, fewer bits than maxlen may be left *)
  (try need s h.maxlen with Ended -> ());
  let e = Array.unsafe_get h.table (s.buf land ((1 lsl h.maxlen) - 1)) in
  let len = e land 15 in
  if len = 0 || len > s.cnt then raise Ended;
  s.buf <- s.buf lsr len; s.cnt <- s.cnt - len;
  e lsr 4

let lbase = [| 3; 4; 5; 6; 7; 8; 9; 10; 11; 13; 15; 17; 19; 23; 27; 31; 35; 43; 51; 59;
               67; 83; 99; 115; 131; 163; 195; 227; 258 |]
let lext = [| 0; 0; 0; 0; 0; 0; 0; 0; 1; 1; 1; 1; 2; 2; 2; 2; 3; 3; 3; 3; 4; 4; 4; 4; 5; 5; 5; 5; 0 |]
let dbase = [| 1; 2; 3; 4; 5; 7; 9; 13; 17; 25; 33; 49; 65; 97; 129; 193; 257; 385; 513; 769;
               1025; 1537; 2049; 3073; 4097; 6145; 8193; 12289; 16385; 24577 |]
let dext = [| 0; 0; 0; 0; 1; 1; 2; 2; 3; 3; 4; 4; 5; 5; 6; 6; 7; 7; 8; 8; 9; 9; 10; 10;
              11; 11; 12; 12; 13; 13 |]

let fixed = lazy (
  let l = Array.make 288 0 in
  for i = 0 to 143 do l.(i) <- 8 done; for i = 144 to 255 do l.(i) <- 9 done;
  for i = 256 to 279 do l.(i) <- 7 done; for i = 280 to 287 do l.(i) <- 8 done;
  (build l 288, build (Array.make 30 5) 30))

let codes s o lc dc =
  let rec loop () =
    let sym = decode s lc in
    if sym < 256 then (put o (Char.unsafe_chr sym); loop ())
    else if sym > 256 then begin
      let sym = sym - 257 in
      if sym >= 29 then raise (Error "bad length code");
      let len = lbase.(sym) + getbits s lext.(sym) in
      let ds = decode s dc in
      if ds >= 30 then raise (Error "bad distance code");
      let dist = dbase.(ds) + getbits s dext.(ds) in
      if dist > o.n then raise (Error "distance too far");
      grow o len;
      let b = o.b and from = o.n - dist in
      for i = 0 to len - 1 do Bytes.unsafe_set b (o.n + i) (Bytes.unsafe_get b (from + i)) done;
      o.n <- o.n + len;
      loop ()
    end in
  loop ()

let order = [| 16; 17; 18; 0; 8; 7; 9; 6; 10; 5; 11; 4; 12; 3; 13; 2; 14; 1; 15 |]

let dynamic s o =
  let nlen = getbits s 5 + 257 in
  let ndist = getbits s 5 + 1 in
  let ncode = getbits s 4 + 4 in
  let lengths = Array.make 320 0 in
  for i = 0 to ncode - 1 do lengths.(order.(i)) <- getbits s 3 done;
  let lencode = build lengths 19 in
  let i = ref 0 in
  Array.fill lengths 0 320 0;
  while !i < nlen + ndist do
    let sym = decode s lencode in
    if sym < 16 then (lengths.(!i) <- sym; incr i)
    else begin
      let v, rep =
        if sym = 16 then (if !i = 0 then raise (Error "repeat with no length"); (lengths.(!i - 1), 3 + getbits s 2))
        else if sym = 17 then (0, 3 + getbits s 3)
        else (0, 11 + getbits s 7) in
      if !i + rep > nlen + ndist then raise (Error "too many lengths");
      for _ = 1 to rep do lengths.(!i) <- v; incr i done
    end
  done;
  let lc = build (Array.sub lengths 0 nlen) nlen in
  let dc = build (Array.sub lengths nlen ndist) ndist in
  codes s o lc dc

let stored s o =
  s.buf <- 0; s.cnt <- 0;
  if s.p + 4 > s.lim then raise Ended;
  let len = Char.code s.d.[s.p] lor (Char.code s.d.[s.p + 1] lsl 8) in
  s.p <- s.p + 4;
  let len = min len (s.lim - s.p) in
  grow o len;
  Bytes.blit_string s.d s.p o.b o.n len;
  o.n <- o.n + len; s.p <- s.p + len

(* raw DEFLATE from [pos]; what was decoded if the data is damaged or cut *)
let inflate_raw ?(pos = 0) ?lim d =
  let s = { d; p = pos; buf = 0; cnt = 0; lim = (match lim with Some l -> l | None -> String.length d) } in
  let o = out_create (4 * (s.lim - pos)) in
  (try
     let last = ref false in
     while not !last do
       last := getbits s 1 = 1;
       match getbits s 2 with
       | 0 -> stored s o
       | 1 -> let lc, dc = Lazy.force fixed in codes s o lc dc
       | 2 -> dynamic s o
       | _ -> raise (Error "bad block type")
     done
   with Ended | Error _ | Invalid_argument _ -> ());
  contents o

(* zlib's wrapping (a 2-byte header, which some writers leave out) *)
let flate ?(off = 0) ?len d =
  let lim = match len with Some l -> off + l | None -> String.length d in
  let zlib = lim - off >= 2 &&
             (let a = Char.code d.[off] and b = Char.code d.[off + 1] in
              a land 15 = 8 && ((a lsl 8) lor b) mod 31 = 0) in
  inflate_raw ~pos:(if zlib then off + 2 else off) ~lim d

(* ---- LZW (TIFF's, the codes' width growing one code early by default) ---- *)

let lzw ?(early = 1) ?(off = 0) ?len d =
  let lim = match len with Some l -> off + l | None -> String.length d in
  let o = out_create (3 * (lim - off)) in
  let prefix = Array.make 4096 0 and suffix = Bytes.create 4096 and length = Array.make 4096 0 in
  for i = 0 to 255 do Bytes.set suffix i (Char.chr i); length.(i) <- 1; prefix.(i) <- -1 done;
  let next = ref 258 and width = ref 9 in
  let p = ref off and buf = ref 0 and cnt = ref 0 in
  let read () =
    while !cnt < !width && !p < lim do
      buf := ((!buf lsl 8) lor Char.code d.[!p]) land 0xFFFFFF; incr p; cnt := !cnt + 8
    done;
    if !cnt < !width then -1
    else begin cnt := !cnt - !width; (!buf lsr !cnt) land ((1 lsl !width) - 1) end in
  let emit code =
    let l = length.(code) in
    grow o l;
    let c = ref code in
    for i = l - 1 downto 0 do Bytes.set o.b (o.n + i) (Bytes.get suffix !c); c := prefix.(!c) done;
    o.n <- o.n + l in
  let first code = let c = ref code in while prefix.(!c) >= 0 do c := prefix.(!c) done; Bytes.get suffix !c in
  let prev = ref (-1) in
  (try
     let continue = ref true in
     while !continue do
       let code = read () in
       if code < 0 || code = 257 then continue := false
       else if code = 256 then begin next := 258; width := 9; prev := -1 end
       else begin
         if !prev < 0 then (if code > 255 then raise Exit; emit code)
         else begin
           let k = if code < !next then first code else if code = !next then first !prev else raise Exit in
           if !next < 4096 then begin
             prefix.(!next) <- !prev; Bytes.set suffix !next k; length.(!next) <- length.(!prev) + 1; incr next
           end;
           emit code
         end;
         prev := code;
         if !next + early >= (1 lsl !width) && !width < 12 then incr width
       end
     done
   with Exit | Invalid_argument _ -> ());
  contents o

(* ---- the ASCII filters, run length ---- *)

let ascii_hex ?(off = 0) ?len d =
  let lim = match len with Some l -> off + l | None -> String.length d in
  let o = out_create ((lim - off) / 2) in
  let hi = ref (-1) and i = ref off in
  while !i < lim do
    let c = d.[!i] in
    if c = '>' then i := lim
    else begin
      let v = Pdfobj.hexval c in
      if v >= 0 then
        (if !hi < 0 then hi := v else (put o (Char.chr ((!hi lsl 4) lor v)); hi := -1))
    end;
    incr i
  done;
  if !hi >= 0 then put o (Char.chr (!hi lsl 4));
  contents o

let ascii85 ?(off = 0) ?len d =
  let lim = match len with Some l -> off + l | None -> String.length d in
  let o = out_create (lim - off) in
  let group = Array.make 5 0 and n = ref 0 in
  let flush k =
    (* k digits (2..5): k-1 bytes *)
    for j = k to 4 do group.(j) <- 84 done;
    (* 85^5 > 2^31: Int64 (31-bit integers on i386) *)
    let v = Array.fold_left (fun a x -> Int64.add (Int64.mul a 85L) (Int64.of_int x)) 0L group in
    for j = 0 to k - 2 do put o (Char.chr (Int64.to_int (Int64.logand (Int64.shift_right_logical v (24 - 8 * j)) 255L))) done in
  let i = ref off in
  (* "<~" may open it *)
  if !i + 1 < lim && d.[!i] = '<' && d.[!i + 1] = '~' then i := !i + 2;
  (try
     while !i < lim do
       let c = d.[!i] in
       incr i;
       if c = '~' then raise Exit
       else if c = 'z' && !n = 0 then (put o '\000'; put o '\000'; put o '\000'; put o '\000')
       else if c >= '!' && c <= 'u' then begin
         group.(!n) <- Char.code c - 33; incr n;
         if !n = 5 then (flush 5; n := 0)
       end
     done
   with Exit -> ());
  if !n > 1 then flush !n;
  contents o

let run_length ?(off = 0) ?len d =
  let lim = match len with Some l -> off + l | None -> String.length d in
  let o = out_create (2 * (lim - off)) in
  let i = ref off in
  (try
     while !i < lim do
       let l = Char.code d.[!i] in
       incr i;
       if l = 128 then raise Exit
       else if l < 128 then begin
         let n = min (l + 1) (lim - !i) in
         for j = 0 to n - 1 do put o d.[!i + j] done; i := !i + n
       end else begin
         if !i >= lim then raise Exit;
         let c = d.[!i] in incr i;
         for _ = 1 to 257 - l do put o c done
       end
     done
   with Exit -> ());
  contents o

(* ---- predictors (7.4.4.4) ---- *)

let predict ~predictor ~colors ~bpc ~columns data =
  if predictor < 2 then data
  else begin
    let bpp = max 1 ((colors * bpc + 7) / 8) in
    let row = (colors * bpc * columns + 7) / 8 in
    if predictor = 2 then begin
      (* TIFF: each sample less its left neighbour's (8 bits; others left alone) *)
      if bpc <> 8 then data
      else begin
        let b = Bytes.of_string data in
        let rows = Bytes.length b / row in
        for r = 0 to rows - 1 do
          let o = r * row in
          for i = bpp to row - 1 do
            Bytes.set b (o + i) (Char.unsafe_chr ((Char.code (Bytes.get b (o + i)) + Char.code (Bytes.get b (o + i - bpp))) land 255))
          done
        done;
        Bytes.to_string b
      end
    end else begin
      (* PNG: each row's first byte says its filter *)
      let n = String.length data in
      let rows = (n + row) / (row + 1) in
      let o = Bytes.make (rows * row) '\000' in
      let prev = Bytes.make row '\000' in
      let cur = Bytes.make row '\000' in
      let src = ref 0 in
      for r = 0 to rows - 1 do
        if !src < n then begin
          let ft = Char.code data.[!src] in
          incr src;
          let avail = min row (n - !src) in
          Bytes.fill cur 0 row '\000';
          Bytes.blit_string data !src cur 0 avail;
          src := !src + avail;
          for i = 0 to row - 1 do
            let x = Char.code (Bytes.unsafe_get cur i) in
            let a = if i >= bpp then Char.code (Bytes.unsafe_get cur (i - bpp)) else 0 in
            let b = Char.code (Bytes.unsafe_get prev i) in
            let c = if i >= bpp then Char.code (Bytes.unsafe_get prev (i - bpp)) else 0 in
            let v = match ft with
              | 1 -> x + a
              | 2 -> x + b
              | 3 -> x + (a + b) / 2
              | 4 ->
                let p = a + b - c in
                let pa = abs (p - a) and pb = abs (p - b) and pc = abs (p - c) in
                x + (if pa <= pb && pa <= pc then a else if pb <= pc then b else c)
              | _ -> x in
            Bytes.unsafe_set cur i (Char.unsafe_chr (v land 255))
          done;
          Bytes.blit cur 0 o (r * row) row;
          Bytes.blit cur 0 prev 0 row
        end
      done;
      Bytes.to_string o
    end
  end
