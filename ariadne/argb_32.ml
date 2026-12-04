(* Argb on a 32-bit OCaml (the i386): an Int64, the values the 64-bit
   int has (argb.mli; an Int32's -1 would be opaque white) *)
type t = int64
let none = -1L
let transparent = 0L
let is_none c = Int64.compare c 0L < 0
let of_rgb rgb = Int64.of_int rgb
let opaque rgb = Int64.logor 0xFF000000L (Int64.of_int rgb)
let make a rgb = Int64.logor (Int64.shift_left (Int64.of_int a) 24) (Int64.of_int rgb)
let alpha c = Int64.to_int (Int64.logand (Int64.shift_right_logical c 24) 255L)
let rgb c = Int64.to_int (Int64.logand c 0xFFFFFFL)
let equal = Int64.equal
let to_hex c = if Int64.compare c 0L < 0 then "-1" else Printf.sprintf "%08Lx" c
