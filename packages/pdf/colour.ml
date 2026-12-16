(* Colour spaces (ISO 32000-1, 8.6) to the screen's RGB: the device ones,
   CIE-based ones taken as their device counterparts (CalGray, CalRGB,
   ICCBased by its number of components; Lab converted), Indexed,
   Separation and DeviceN through their tint transforms, Pattern. No
   colour management: as most screen readers. *)

open Pdfobj

type t =
  | Gray
  | Rgb
  | Cmyk
  | Lab of float array            (* the white point *)
  | Indexed of t * int * string   (* base, hival, lookup *)
  | Tint of t * int * Fn.t        (* Separation or DeviceN: the alternate, the inputs, the transform *)
  | Pattern of t option           (* an uncoloured pattern's underlying space *)

let rec components = function
  | Gray -> 1 | Rgb -> 3 | Cmyk -> 4 | Lab _ -> 3 | Indexed _ -> 1 | Tint (_, n, _) -> n
  | Pattern (Some b) -> components b | Pattern None -> 1

let clamp01 v = if v < 0. then 0. else if v > 1. then 1. else v
let byte v = int_of_float (clamp01 v *. 255. +. 0.5)
let rgb r g b = (byte r lsl 16) lor (byte g lsl 8) lor byte b

let cmyk_rgb c m y k =
  (* the simple complement, with black (as poppler's and pdf.js's) *)
  rgb ((1. -. c) *. (1. -. k)) ((1. -. m) *. (1. -. k)) ((1. -. y) *. (1. -. k))

let lab_rgb (wp : float array) l a b =
  let xw = if Array.length wp > 0 then wp.(0) else 0.9505 and zw = if Array.length wp > 2 then wp.(2) else 1.089 in
  let fy = (l +. 16.) /. 116. in
  let fx = fy +. a /. 500. and fz = fy -. b /. 200. in
  let g x = if x > 6. /. 29. then x *. x *. x else 3. *. (6. /. 29.) ** 2. *. (x -. 4. /. 29.) in
  let x = xw *. g fx and y = g fy and z = zw *. g fz in
  let r = 3.2406 *. x -. 1.5372 *. y -. 0.4986 *. z
  and gg = -0.9689 *. x +. 1.8758 *. y +. 0.0415 *. z
  and bb = 0.0557 *. x -. 0.2040 *. y +. 1.0570 *. z in
  let gamma c = if c <= 0.0031308 then 12.92 *. c else 1.055 *. Float.pow c (1. /. 2.4) -. 0.055 in
  rgb (gamma r) (gamma gg) (gamma bb)

(* components (as in the content stream) to 0xRRGGBB *)
let rec to_rgb cs (c : float array) =
  let at i = if i < Array.length c then c.(i) else 0. in
  match cs with
  | Gray -> let v = byte (at 0) in (v lsl 16) lor (v lsl 8) lor v
  | Rgb -> rgb (at 0) (at 1) (at 2)
  | Cmyk -> cmyk_rgb (at 0) (at 1) (at 2) (at 3)
  | Lab wp -> lab_rgb wp (at 0) (at 1) (at 2)
  | Indexed (base, hival, lookup) ->
    let i = max 0 (min hival (int_of_float (at 0))) in
    let n = components base in
    to_rgb base (Array.init n (fun k ->
        let o = i * n + k in
        let v = if o < String.length lookup then float (Char.code lookup.[o]) /. 255. else 0. in
        match base with Lab _ -> (if k = 0 then v *. 100. else v *. 255. -. 128.) | _ -> v))
  | Tint (alt, _, f) -> to_rgb alt (f c)
  | Pattern (Some b) -> to_rgb b c
  | Pattern None -> 0

(* the initial colour of a space (8.6.5) *)
let initial = function
  | Cmyk -> [| 0.; 0.; 0.; 1. |]
  | Lab _ -> [| 0.; 0.; 0. |]
  | Tint (_, n, _) -> Array.make n 1.
  | cs -> Array.make (components cs) 0.

let rec load f v depth =
  if depth > 8 then Gray
  else
    match Pdffile.resolve f v with
    | Name ("DeviceGray" | "G" | "CalGray") -> Gray
    | Name ("DeviceRGB" | "RGB" | "CalRGB") -> Rgb
    | Name ("DeviceCMYK" | "CMYK") -> Cmyk
    | Name "Pattern" -> Pattern None
    | Name ("Indexed" | "I") -> Gray
    | Array a when Array.length a >= 1 ->
      let arg i = if i < Array.length a then a.(i) else Null in
      (match Pdffile.resolve f a.(0) with
       | Name ("DeviceGray" | "G" | "CalGray") -> Gray
       | Name ("DeviceRGB" | "RGB" | "CalRGB") -> Rgb
       | Name ("DeviceCMYK" | "CMYK") -> Cmyk
       | Name "Lab" -> Lab (Pdffile.nums f (find (Pdffile.dict f (arg 1)) "WhitePoint"))
       | Name "ICCBased" ->
         let d = Pdffile.dict f (arg 1) in
         (match Pdffile.get_int f d "N" 0 with
          | 1 -> Gray | 3 -> Rgb | 4 -> Cmyk
          | _ -> (match find d "Alternate" with Null -> Rgb | alt -> load f alt (depth + 1)))
       | Name ("Indexed" | "I") ->
         let base = load f (arg 1) (depth + 1) in
         let hival = int (Pdffile.resolve f (arg 2)) in
         let lookup = match Pdffile.resolve f (arg 3) with
           | Str s -> s
           | Stream s -> Pdffile.decode f s
           | _ -> "" in
         Indexed (base, hival, lookup)
       | Name "Separation" ->
         (match Pdffile.resolve f (arg 1) with
          | Name "None" -> Tint (Gray, 1, (fun _ -> [| 1. |]))   (* paints nothing: white *)
          | Name "All" -> Tint (Gray, 1, (fun c -> [| 1. -. (if Array.length c > 0 then c.(0) else 0.) |]))
          | _ -> Tint (load f (arg 2) (depth + 1), 1, Fn.load f (arg 3) 0))
       | Name "DeviceN" ->
         let n = match Pdffile.resolve f (arg 1) with Array names -> Array.length names | _ -> 1 in
         Tint (load f (arg 2) (depth + 1), n, Fn.load f (arg 3) 0)
       | Name "Pattern" -> Pattern (if Array.length a > 1 then Some (load f (arg 1) (depth + 1)) else None)
       | _ -> Gray)
    | _ -> Gray

(* ---- images (8.9): their samples decoded to RGB, and an alpha ---- *)

type image = {
  iw : int;
  ih : int;
  px : int array;               (* 0xRRGGBB *)
  alpha : Bytes.t option;       (* 0..255 a pixel *)
}

(* the samples of an image's data, [n] components of [bpc] bits a pixel,
   each row from a byte's start *)
let samples data w h n bpc =
  let row = (w * n * bpc + 7) / 8 in
  let out = Array.make (w * h * n) 0 in
  let len = String.length data in
  (match bpc with
   | 8 ->
     for y = 0 to h - 1 do
       let o = y * row and q = y * w * n in
       for i = 0 to w * n - 1 do
         if o + i < len then Array.unsafe_set out (q + i) (Char.code (String.unsafe_get data (o + i)))
       done
     done
   | 16 ->
     for y = 0 to h - 1 do
       let o = y * row and q = y * w * n in
       for i = 0 to w * n - 1 do
         if o + 2 * i < len then Array.unsafe_set out (q + i) (Char.code (String.unsafe_get data (o + 2 * i)))
       done
     done
   | 1 | 2 | 4 ->
     let maxv = (1 lsl bpc) - 1 in
     for y = 0 to h - 1 do
       let o = y * row and q = y * w * n in
       for i = 0 to w * n - 1 do
         let bit = i * bpc in
         let byte = o + bit / 8 in
         if byte < len then begin
           let v = (Char.code (String.unsafe_get data byte) lsr (8 - bpc - bit mod 8)) land maxv in
           (* scaled to 0..255 for the colour spaces; Indexed takes the raw value *)
           Array.unsafe_set out (q + i) v
         end
       done
     done
   | _ -> ());
  out

(* decoded pixels to RGB, through the space and the Decode array *)
let to_pixels cs w h bpc (raw : int array) (decode : float array) =
  let n = components cs in
  let maxv = float ((1 lsl (if bpc = 16 then 8 else bpc)) - 1) in
  let dmin i = if 2 * i + 1 < Array.length decode then decode.(2 * i) else (match cs with Indexed _ -> 0. | _ -> 0.) in
  let dmax i = if 2 * i + 1 < Array.length decode then decode.(2 * i + 1) else (match cs with Indexed _ -> maxv | _ -> 1.) in
  let identity = Array.length decode = 0 in
  let px = Array.make (w * h) 0 in
  (match cs with
   | (Gray | Rgb) when identity && bpc = 8 ->
     if cs = Gray then
       for i = 0 to w * h - 1 do let v = raw.(i) in px.(i) <- (v lsl 16) lor (v lsl 8) lor v done
     else
       for i = 0 to w * h - 1 do px.(i) <- (raw.(3 * i) lsl 16) lor (raw.(3 * i + 1) lsl 8) lor raw.(3 * i + 2) done
   | Indexed (base, hival, lookup) when identity ->
     (* a table of the palette's colours *)
     let pal = Array.init (hival + 1) (fun i -> to_rgb cs [| float i |]) in
     ignore base; ignore lookup;
     for i = 0 to w * h - 1 do let v = raw.(i) in px.(i) <- if v <= hival then pal.(v) else 0 done
   | _ when n > 3 ->
     (* (no cache: four components overflow i386's integers as a key) *)
     let c = Array.make n 0. in
     for i = 0 to w * h - 1 do
       for k = 0 to n - 1 do c.(k) <- dmin k +. float raw.(n * i + k) *. (dmax k -. dmin k) /. maxv done;
       px.(i) <- to_rgb cs c
     done
   | _ ->
     (* a cache of colours: many images have few *)
     let cache = Hashtbl.create 256 in
     let c = Array.make n 0. in
     for i = 0 to w * h - 1 do
       let key = ref 0 in
       for k = 0 to n - 1 do key := (!key * 257) + raw.(n * i + k) done;
       px.(i) <- (match Hashtbl.find_opt cache !key with
           | Some v -> v
           | None ->
             for k = 0 to n - 1 do
               c.(k) <- dmin k +. float raw.(n * i + k) *. (dmax k -. dmin k) /. maxv
             done;
             let v = to_rgb cs c in
             if Hashtbl.length cache < 65536 then Hashtbl.replace cache !key v; v)
     done);
  px
