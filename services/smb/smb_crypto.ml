(* The hashes SMB and NTLM need (mynos-iydl.1): MD4 (the NT hash, RFC
   1320), MD5 (the standard library's Digest), SHA-256 (FIPS 180-4) and
   HMAC over either (RFC 2104); UTF-16LE, NTLM's and SMB's text. In plain
   OCaml (Int32, for i386's 31-bit ints): no I/O, so that the host's tests
   (tests/smb) check them against the specs' vectors. *)

(* (Int32: OCaml's int has 31 bits on i386) *)
let ( +: ) = Int32.add
let ( &: ) = Int32.logand
let ( |: ) = Int32.logor
let ( ^: ) = Int32.logxor
let lnot32 = Int32.lognot
let rotl x n = Int32.logor (Int32.shift_left x n) (Int32.shift_right_logical x (32 - n))
let rotr x n = Int32.logor (Int32.shift_right_logical x n) (Int32.shift_left x (32 - n))

(* the message padded to 64-byte blocks: a 1 bit, zeros, its length in
   bits (little-endian for MD4, big-endian for SHA-256) *)
let pad ~big s =
  let len = String.length s in
  let n = (len + 9 + 63) / 64 * 64 in
  let b = Bytes.make n '\000' in
  Bytes.blit_string s 0 b 0 len;
  Bytes.set b len '\x80';
  let bits = Int64.mul (Int64.of_int len) 8L in
  if big then Bytes.set_int64_be b (n - 8) bits else Bytes.set_int64_le b (n - 8) bits;
  b

let md4 s =
  let b = pad ~big:false s in
  let a = ref 0x67452301l and bb = ref 0xefcdab89l and c = ref 0x98badcfel and d = ref 0x10325476l in
  let x = Array.make 16 0l in
  let f x y z = (x &: y) |: (lnot32 x &: z) in
  let g x y z = (x &: y) |: (x &: z) |: (y &: z) in
  let h x y z = x ^: y ^: z in
  for blk = 0 to Bytes.length b / 64 - 1 do
    for i = 0 to 15 do x.(i) <- Bytes.get_int32_le b (blk * 64 + 4 * i) done;
    let aa = !a and bbb = !bb and cc = !c and dd = !d in
    let r1 a b c d k s = rotl (a +: f b c d +: x.(k)) s in
    let r2 a b c d k s = rotl (a +: g b c d +: x.(k) +: 0x5a827999l) s in
    let r3 a b c d k s = rotl (a +: h b c d +: x.(k) +: 0x6ed9eba1l) s in
    List.iter (fun i ->
        a := r1 !a !bb !c !d i 3; d := r1 !d !a !bb !c (i + 1) 7;
        c := r1 !c !d !a !bb (i + 2) 11; bb := r1 !bb !c !d !a (i + 3) 19) [ 0; 4; 8; 12 ];
    List.iter (fun i ->
        a := r2 !a !bb !c !d i 3; d := r2 !d !a !bb !c (i + 4) 5;
        c := r2 !c !d !a !bb (i + 8) 9; bb := r2 !bb !c !d !a (i + 12) 13) [ 0; 1; 2; 3 ];
    List.iter (fun i ->
        a := r3 !a !bb !c !d i 3; d := r3 !d !a !bb !c (i + 8) 9;
        c := r3 !c !d !a !bb (i + 4) 11; bb := r3 !bb !c !d !a (i + 12) 15) [ 0; 2; 1; 3 ];
    a := !a +: aa; bb := !bb +: bbb; c := !c +: cc; d := !d +: dd
  done;
  let out = Bytes.create 16 in
  List.iteri (fun i v -> Bytes.set_int32_le out (4 * i) v) [ !a; !bb; !c; !d ];
  Bytes.to_string out

let md5 s = Digest.string s

let k256 = Array.map Int32.of_string [|
  "0x428a2f98"; "0x71374491"; "0xb5c0fbcf"; "0xe9b5dba5"; "0x3956c25b"; "0x59f111f1"; "0x923f82a4"; "0xab1c5ed5";
  "0xd807aa98"; "0x12835b01"; "0x243185be"; "0x550c7dc3"; "0x72be5d74"; "0x80deb1fe"; "0x9bdc06a7"; "0xc19bf174";
  "0xe49b69c1"; "0xefbe4786"; "0x0fc19dc6"; "0x240ca1cc"; "0x2de92c6f"; "0x4a7484aa"; "0x5cb0a9dc"; "0x76f988da";
  "0x983e5152"; "0xa831c66d"; "0xb00327c8"; "0xbf597fc7"; "0xc6e00bf3"; "0xd5a79147"; "0x06ca6351"; "0x14292967";
  "0x27b70a85"; "0x2e1b2138"; "0x4d2c6dfc"; "0x53380d13"; "0x650a7354"; "0x766a0abb"; "0x81c2c92e"; "0x92722c85";
  "0xa2bfe8a1"; "0xa81a664b"; "0xc24b8b70"; "0xc76c51a3"; "0xd192e819"; "0xd6990624"; "0xf40e3585"; "0x106aa070";
  "0x19a4c116"; "0x1e376c08"; "0x2748774c"; "0x34b0bcb5"; "0x391c0cb3"; "0x4ed8aa4a"; "0x5b9cca4f"; "0x682e6ff3";
  "0x748f82ee"; "0x78a5636f"; "0x84c87814"; "0x8cc70208"; "0x90befffa"; "0xa4506ceb"; "0xbef9a3f7"; "0xc67178f2" |]

let sha256 s =
  let b = pad ~big:true s in
  let h = Array.map Int32.of_string
      [| "0x6a09e667"; "0xbb67ae85"; "0x3c6ef372"; "0xa54ff53a"; "0x510e527f"; "0x9b05688c"; "0x1f83d9ab"; "0x5be0cd19" |] in
  let w = Array.make 64 0l in
  for blk = 0 to Bytes.length b / 64 - 1 do
    for t = 0 to 15 do w.(t) <- Bytes.get_int32_be b (blk * 64 + 4 * t) done;
    for t = 16 to 63 do
      let x = w.(t - 15) and y = w.(t - 2) in
      let s0 = rotr x 7 ^: rotr x 18 ^: Int32.shift_right_logical x 3 in
      let s1 = rotr y 17 ^: rotr y 19 ^: Int32.shift_right_logical y 10 in
      w.(t) <- w.(t - 16) +: s0 +: w.(t - 7) +: s1
    done;
    let a = ref h.(0) and bb = ref h.(1) and c = ref h.(2) and d = ref h.(3)
    and e = ref h.(4) and f = ref h.(5) and g = ref h.(6) and hh = ref h.(7) in
    for t = 0 to 63 do
      let s1 = rotr !e 6 ^: rotr !e 11 ^: rotr !e 25 in
      let ch = (!e &: !f) ^: (lnot32 !e &: !g) in
      let t1 = !hh +: s1 +: ch +: k256.(t) +: w.(t) in
      let s0 = rotr !a 2 ^: rotr !a 13 ^: rotr !a 22 in
      let maj = (!a &: !bb) ^: (!a &: !c) ^: (!bb &: !c) in
      let t2 = s0 +: maj in
      hh := !g; g := !f; f := !e; e := !d +: t1;
      d := !c; c := !bb; bb := !a; a := t1 +: t2
    done;
    List.iteri (fun i v -> h.(i) <- h.(i) +: v) [ !a; !bb; !c; !d; !e; !f; !g; !hh ]
  done;
  let out = Bytes.create 32 in
  Array.iteri (fun i v -> Bytes.set_int32_be out (4 * i) v) h;
  Bytes.to_string out

(* HMAC with a hash of 64-byte blocks *)
let hmac hash key msg =
  let key = if String.length key > 64 then hash key else key in
  let key = key ^ String.make (64 - String.length key) '\000' in
  let x c = String.map (fun k -> Char.chr (Char.code k lxor c)) key in
  hash (x 0x5c ^ hash (x 0x36 ^ msg))

let hmac_md5 = hmac md5
let hmac_sha256 = hmac sha256

(* RC4 (NTLM's key exchange: the session key sent sealed) *)
let rc4 key data =
  let s = Array.init 256 Fun.id in
  let j = ref 0 in
  for i = 0 to 255 do
    j := (!j + s.(i) + Char.code key.[i mod String.length key]) land 255;
    let t = s.(i) in s.(i) <- s.(!j); s.(!j) <- t
  done;
  let i = ref 0 in
  j := 0;
  String.map (fun c ->
      i := (!i + 1) land 255;
      j := (!j + s.(!i)) land 255;
      let t = s.(!i) in s.(!i) <- s.(!j); s.(!j) <- t;
      Char.chr (Char.code c lxor s.((s.(!i) + s.(!j)) land 255))) data

(* UTF-16LE: from UTF-8 (other characters than the BMP's as surrogate
   pairs), and back *)
let utf16le s =
  let b = Buffer.create (2 * String.length s) in
  let add u = Buffer.add_uint16_le b u in
  let i = ref 0 and n = String.length s in
  while !i < n do
    let d = String.get_utf_8_uchar s !i in
    let u = Uchar.to_int (Uchar.utf_decode_uchar d) in
    if u >= 0x10000 then (let v = u - 0x10000 in add (0xD800 lor (v lsr 10)); add (0xDC00 lor (v land 0x3FF)))
    else add u;
    i := !i + max 1 (Uchar.utf_decode_length d)
  done;
  Buffer.contents b

let of_utf16le s =
  let b = Buffer.create (String.length s) in
  let n = String.length s / 2 and i = ref 0 in
  while !i < n do
    let u = String.get_uint16_le s (2 * !i) in
    incr i;
    let u =
      if u >= 0xD800 && u < 0xDC00 && !i < n then begin
        let l = String.get_uint16_le s (2 * !i) in
        if l >= 0xDC00 && l < 0xE000 then (incr i; 0x10000 + ((u - 0xD800) lsl 10) + (l - 0xDC00)) else 0xFFFD
      end else if u >= 0xD800 && u < 0xE000 then 0xFFFD else u in
    Buffer.add_utf_8_uchar b (Uchar.of_int u)
  done;
  Buffer.contents b

let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s)))
let unhex h = String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2)))
