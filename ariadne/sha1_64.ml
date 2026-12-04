(* SHA-1 (FIPS 180-4) on a 64-bit OCaml: its 32-bit words in ints (the
   code it always was; sha1.mli) *)
let sha1 s =
  let ( +% ) a b = (a + b) land 0xFFFFFFFF in
  let rol x n = ((x lsl n) lor (x lsr (32 - n))) land 0xFFFFFFFF in
  let ml = String.length s in
  let padded = Buffer.create (ml + 72) in
  Buffer.add_string padded s;
  Buffer.add_char padded '\x80';
  while (Buffer.length padded + 8) mod 64 <> 0 do Buffer.add_char padded '\x00' done;
  let bits = ml * 8 in
  for i = 7 downto 0 do Buffer.add_char padded (Char.chr ((bits lsr (8 * i)) land 255)) done;
  let m = Buffer.contents padded in
  let h = [| 0x67452301; 0xEFCDAB89; 0x98BADCFE; 0x10325476; 0xC3D2E1F0 |] in
  let w = Array.make 80 0 in
  for blk = 0 to String.length m / 64 - 1 do
    for i = 0 to 15 do
      let o = blk * 64 + 4 * i in
      w.(i) <- (Char.code m.[o] lsl 24) lor (Char.code m.[o + 1] lsl 16) lor (Char.code m.[o + 2] lsl 8) lor Char.code m.[o + 3]
    done;
    for i = 16 to 79 do w.(i) <- rol (w.(i - 3) lxor w.(i - 8) lxor w.(i - 14) lxor w.(i - 16)) 1 done;
    let a = ref h.(0) and b = ref h.(1) and c = ref h.(2) and d = ref h.(3) and e = ref h.(4) in
    for i = 0 to 79 do
      let f, k =
        if i < 20 then ((!b land !c) lor ((lnot !b) land !d)) land 0xFFFFFFFF, 0x5A827999
        else if i < 40 then !b lxor !c lxor !d, 0x6ED9EBA1
        else if i < 60 then (!b land !c) lor (!b land !d) lor (!c land !d), 0x8F1BBCDC
        else !b lxor !c lxor !d, 0xCA62C1D6 in
      let t = rol !a 5 +% f +% !e +% k +% w.(i) in
      e := !d; d := !c; c := rol !b 30; b := !a; a := t
    done;
    h.(0) <- h.(0) +% !a; h.(1) <- h.(1) +% !b; h.(2) <- h.(2) +% !c; h.(3) <- h.(3) +% !d; h.(4) <- h.(4) +% !e
  done;
  String.init 20 (fun i -> Char.chr ((h.(i / 4) lsr (8 * (3 - i mod 4))) land 255))
