(* What differs by OCaml's word size in Euterpe (mynos-dchy.31): this file
   on a 32-bit OCaml (31-bit ints), wide_64.ml on a 64-bit one; the
   build's copied to wide.ml (the Makefile; pkg on install). *)

(* a value's low 32 bits, unsigned: not held by a 31-bit int; the values
   given here (plugins' sizes and numbers, counters) stay under 2^30 *)
let u32 v = v

(* FLAC's linear prediction: the sum needs up to some 45 bits, more than a
   31-bit int; a float holds it exactly (53 bits), and so its shift: a
   multiplication by a power of 2, floored as asr *)
let predict (s : int array) order (coefs : int array) shift n =
  let k = Float.ldexp 1. (- shift) in
  for i = order to n - 1 do
    let acc = ref 0. in
    for j = 0 to order - 1 do acc := !acc +. float coefs.(j) *. float s.(i - 1 - j) done;
    s.(i) <- s.(i) + int_of_float (Float.floor (!acc *. k))
  done
