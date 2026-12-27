(* What differs by OCaml's word size in Euterpe (mynos-dchy.31): this file
   on a 64-bit OCaml (63-bit ints), wide_32.ml on a 32-bit one (31-bit
   ints); the build's copied to wide.ml (the Makefile; pkg on install). *)

(* a value's low 32 bits, unsigned (where an int holds them) *)
let u32 v = v land 0xFFFFFFFF

(* FLAC's linear prediction: [s.(i)] += the sum of [coefs.(j) * s.(i-1-j)]
   shifted right by [shift]; the sum needs up to some 45 bits (24-bit
   samples, 15-bit coefficients, 32 of them): an int holds it here *)
let predict (s : int array) order (coefs : int array) shift n =
  for i = order to n - 1 do
    let acc = ref 0 in
    for j = 0 to order - 1 do acc := !acc + coefs.(j) * s.(i - 1 - j) done;
    s.(i) <- s.(i) + (!acc asr shift)
  done
