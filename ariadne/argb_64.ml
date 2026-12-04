(* Argb on a 64-bit OCaml: the int it always was (argb.mli) *)
type t = int
let none = -1
let transparent = 0
let is_none c = c < 0
let of_rgb rgb = rgb
let opaque rgb = 0xFF000000 lor rgb
let make a rgb = (a lsl 24) lor rgb
let alpha c = (c lsr 24) land 255
let rgb c = c land 0xFFFFFF
let equal (a : int) b = a = b
let to_hex c = if c < 0 then "-1" else Printf.sprintf "%08x" c
