(* SHA-256 (FIPS 180-4) by pieces, for a release's image (its .sha256): on
   OCaml's ints of 63 bits, 32-bit words masked. No literal past 30 bits
   in the program (a 64-bit build's bytecode then starts on an i386 too,
   where OCaml's ints have 31): the constants are read from text when
   first wanted, and an i386 is told the sum cannot be taken there. *)

let wide = Sys.int_size >= 63

let m32 = if wide then (1 lsl 32) - 1 else 0

let words text = Array.init (String.length text / 8) (fun i -> int_of_string ("0x" ^ String.sub text (8 * i) 8))

let k = lazy (words
  ("428a2f9871374491b5c0fbcfe9b5dba53956c25b59f111f1923f82a4ab1c5ed5"
 ^ "d807aa9812835b01243185be550c7dc372be5d7480deb1fe9bdc06a7c19bf174"
 ^ "e49b69c1efbe47860fc19dc6240ca1cc2de92c6f4a7484aa5cb0a9dc76f988da"
 ^ "983e5152a831c66db00327c8bf597fc7c6e00bf3d5a7914706ca635114292967"
 ^ "27b70a852e1b21384d2c6dfc53380d13650a7354766a0abb81c2c92e92722c85"
 ^ "a2bfe8a1a81a664bc24b8b70c76c51a3d192e819d6990624f40e3585106aa070"
 ^ "19a4c1161e376c082748774c34b0bcb5391c0cb34ed8aa4a5b9cca4f682e6ff3"
 ^ "748f82ee78a5636f84c878148cc7020890befffaa4506cebbef9a3f7c67178f2"))

let iv = lazy (words "6a09e667bb67ae853c6ef372a54ff53a510e527f9b05688c1f83d9ab5be0cd19")

type t = { h : int array; block : Bytes.t; mutable fill : int; mutable total : int; w : int array }

let init () =
  if not wide then failwith "SHA-256: not on this MyNOS, whose OCaml ints have 31 bits (an i386): on a 64-bit one";
  { h = Array.copy (Lazy.force iv); block = Bytes.create 64; fill = 0; total = 0; w = Array.make 64 0 }

let rotr x n = ((x lsr n) lor (x lsl (32 - n))) land m32

let compress t b off =
  let w = t.w and k = Lazy.force k in
  for i = 0 to 15 do
    let o = off + 4 * i in
    w.(i) <- (Char.code (Bytes.unsafe_get b o) lsl 24) lor (Char.code (Bytes.unsafe_get b (o + 1)) lsl 16)
             lor (Char.code (Bytes.unsafe_get b (o + 2)) lsl 8) lor Char.code (Bytes.unsafe_get b (o + 3))
  done;
  for i = 16 to 63 do
    let x = w.(i - 15) and y = w.(i - 2) in
    let s0 = rotr x 7 lxor rotr x 18 lxor (x lsr 3) and s1 = rotr y 17 lxor rotr y 19 lxor (y lsr 10) in
    w.(i) <- (w.(i - 16) + s0 + w.(i - 7) + s1) land m32
  done;
  let h = t.h in
  let a = ref h.(0) and bb = ref h.(1) and c = ref h.(2) and d = ref h.(3)
  and e = ref h.(4) and f = ref h.(5) and g = ref h.(6) and hh = ref h.(7) in
  for i = 0 to 63 do
    let e' = !e in
    let s1 = rotr e' 6 lxor rotr e' 11 lxor rotr e' 25 in
    let ch = (e' land !f) lxor ((e' lxor m32) land !g) in
    let t1 = !hh + s1 + ch + k.(i) + w.(i) in
    let a' = !a in
    let s0 = rotr a' 2 lxor rotr a' 13 lxor rotr a' 22 in
    let maj = (a' land !bb) lxor (a' land !c) lxor (!bb land !c) in
    hh := !g; g := !f; f := e'; e := (!d + t1) land m32;
    d := !c; c := !bb; bb := a'; a := (t1 + s0 + maj) land m32
  done;
  h.(0) <- (h.(0) + !a) land m32; h.(1) <- (h.(1) + !bb) land m32;
  h.(2) <- (h.(2) + !c) land m32; h.(3) <- (h.(3) + !d) land m32;
  h.(4) <- (h.(4) + !e) land m32; h.(5) <- (h.(5) + !f) land m32;
  h.(6) <- (h.(6) + !g) land m32; h.(7) <- (h.(7) + !hh) land m32

let feed t b off len =
  t.total <- t.total + len;
  let off = ref off and len = ref len in
  if t.fill > 0 then begin
    let n = min !len (64 - t.fill) in
    Bytes.blit b !off t.block t.fill n;
    t.fill <- t.fill + n; off := !off + n; len := !len - n;
    if t.fill = 64 then (compress t t.block 0; t.fill <- 0)
  end;
  while !len >= 64 do compress t b !off; off := !off + 64; len := !len - 64 done;
  if !len > 0 then (Bytes.blit b !off t.block 0 !len; t.fill <- !len)

let feed_string t s = feed t (Bytes.unsafe_of_string s) 0 (String.length s)

(* the sum, in hexadecimal (the state is spent) *)
let hex t =
  let bits = t.total * 8 in
  let pad = Bytes.make (if t.fill < 56 then 64 - t.fill else 128 - t.fill) '\000' in
  Bytes.set pad 0 '\x80';
  let n = Bytes.length pad in
  for i = 0 to 7 do Bytes.set pad (n - 1 - i) (Char.chr ((bits lsr (8 * i)) land 0xFF)) done;
  t.total <- t.total - n;
  feed t pad 0 n;
  String.concat "" (Array.to_list (Array.map (Printf.sprintf "%08x") t.h))

let file path =
  let t = init () in
  let b = Bytes.create 65536 in
  In_channel.with_open_bin path (fun ic ->
      let rec go () = match In_channel.input ic b 0 65536 with
        | 0 -> () | n -> feed t b 0 n; go () in
      go ());
  hex t
