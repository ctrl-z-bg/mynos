(* SHA-1 (FIPS 180-4) on a 32-bit OCaml (the i386): its 32-bit words in
   Int32s, whose arithmetic wraps as the standard's does (sha1.mli) *)
let sha1 s =
  let open Int32 in
  let rol x n = logor (shift_left x n) (shift_right_logical x (32 - n)) in
  let ml = String.length s in
  let padded = Buffer.create (ml + 72) in
  Buffer.add_string padded s;
  Buffer.add_char padded '\x80';
  while (Buffer.length padded + 8) mod 64 <> 0 do Buffer.add_char padded '\x00' done;
  (* (the length in bits, 64 bits big-endian) *)
  let bits = Int64.mul (Int64.of_int ml) 8L in
  for i = 7 downto 0 do
    Buffer.add_char padded (Char.chr (Int64.to_int (Int64.logand (Int64.shift_right_logical bits (8 * i)) 255L)))
  done;
  let m = Buffer.contents padded in
  let h = [| 0x67452301l; 0xEFCDAB89l; 0x98BADCFEl; 0x10325476l; 0xC3D2E1F0l |] in
  let w = Array.make 80 0l in
  let byte o = of_int (Char.code m.[o]) in
  for blk = 0 to String.length m / 64 - 1 do
    for i = 0 to 15 do
      let o = blk * 64 + 4 * i in
      w.(i) <- logor (shift_left (byte o) 24)
          (logor (shift_left (byte (o + 1)) 16) (logor (shift_left (byte (o + 2)) 8) (byte (o + 3))))
    done;
    for i = 16 to 79 do w.(i) <- rol (logxor (logxor w.(i - 3) w.(i - 8)) (logxor w.(i - 14) w.(i - 16))) 1 done;
    let a = ref h.(0) and b = ref h.(1) and c = ref h.(2) and d = ref h.(3) and e = ref h.(4) in
    for i = 0 to 79 do
      let f, k =
        if i < 20 then logor (logand !b !c) (logand (lognot !b) !d), 0x5A827999l
        else if i < 40 then logxor (logxor !b !c) !d, 0x6ED9EBA1l
        else if i < 60 then logor (logor (logand !b !c) (logand !b !d)) (logand !c !d), 0x8F1BBCDCl
        else logxor (logxor !b !c) !d, 0xCA62C1D6l in
      let t = add (add (add (add (rol !a 5) f) !e) k) w.(i) in
      e := !d; d := !c; c := rol !b 30; b := !a; a := t
    done;
    h.(0) <- add h.(0) !a; h.(1) <- add h.(1) !b; h.(2) <- add h.(2) !c; h.(3) <- add h.(3) !d; h.(4) <- add h.(4) !e
  done;
  String.init 20 (fun i -> Char.chr (to_int (logand (shift_right_logical h.(i / 4) (8 * (3 - i mod 4))) 255l)))
