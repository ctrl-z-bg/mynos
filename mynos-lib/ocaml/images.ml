(* Pictures over typed IPC: see images.mli. The service is imaged
   (services/image/imaged.c), which follows the case numbers below. *)

type _ request =
  | Decode : string * int * int -> ((int * int) * (int * int * string)) request
  | Size : string -> (int * int) request
  | Encode : (string * int * int) * (string * int) -> string request
  | Recode : (string * int) * (string * int) -> (int * int * string) request

let decode_args = Wire.(triple (field "data" string) (field "width" int) (field "height" int))
let decode_reply = Wire.(pair (pair (field "natural_width" int) (field "natural_height" int))
                          (triple (field "width" int) (field "height" int) (field "pixels" string)))
let size_reply = Wire.(pair (field "width" int) (field "height" int))
let data_f = Wire.(field "data" string)
let format_f = Wire.(pair (field "format" string) (field "quality" int))
let encode_args =
  Wire.(pair (triple (field "pixels" string) (field "width" int) (field "height" int)) format_f)
let recode_args = Wire.(pair (pair (field "data" string) (field "max_side" int)) format_f)
let recode_reply = Wire.(triple (field "width" int) (field "height" int) (field "data" string))

module Protocol = struct
  let id = "image/1"
  let summary =
    "Pictures (imaged, in C, with stb_image, NanoSVG and stb_image_write): JPEG, PNG, GIF, BMP \
     and SVG decoded and scaled, for Ariadne and any program; PNG and JPEG encoded."
  let requests = Ipc.[
      request ~safe:true 0 "decode"
        "A picture (JPEG, PNG, GIF, BMP, SVG) decoded at width x height (0 x 0: its own size; an \
         SVG drawn at it): its own size, and the pixels, 4 bytes each (blue, green, red, alpha)."
        decode_args decode_reply;
      request ~safe:true 1 "size" "A picture's own size, without decoding it." data_f size_reply;
      request ~safe:true 2 "encode"
        "Pixels (4 bytes each: blue, green, red, alpha) encoded as format, png or jpeg (quality \
         1 to 100, 0: 85; transparent pixels on white): the file's bytes."
        encode_args data_f;
      request ~safe:true 3 "recode"
        "A picture made no larger than max_side on its longer side (0: as it is), its proportions \
         kept, and encoded as format (png or jpeg, quality as encode's): its size and bytes."
        recode_args recode_reply ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Decode (d, x, y) -> Wire.write w Wire.int 0; Wire.write w decode_args (d, x, y)
    | Size d -> Wire.write w Wire.int 1; Wire.write w data_f d
    | Encode (p, f) -> Wire.write w Wire.int 2; Wire.write w encode_args (p, f)
    | Recode (d, f) -> Wire.write w Wire.int 3; Wire.write w recode_args (d, f)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> let d, x, y = Wire.read r decode_args in Request (Decode (d, x, y))
    | 1 -> Request (Size (Wire.read r data_f))
    | 2 -> let p, f = Wire.read r encode_args in Request (Encode (p, f))
    | 3 -> let d, f = Wire.read r recode_args in Request (Recode (d, f))
    | n -> raise (Wire.Error (Printf.sprintf "image: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Decode _ -> decode_reply
    | Size _ -> size_reply
    | Encode _ -> data_f
    | Recode _ -> recode_reply
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect () = I.connect "image"
let call = I.call

type picture = { natural_width : int; natural_height : int; image : Gfx.image }

let get = function Some c -> c | None -> connect ()

let size ?images data = call (get images) (Size data)

let decode ?images ?(width = 0) ?(height = 0) data =
  let c = match images with Some c -> c | None -> connect () in
  let (natural_width, natural_height), (w, h, px) = call c (Decode (data, width, height)) in
  { natural_width; natural_height; image = { Gfx.image_width = w; image_height = h; bgra = px } }

let format_name = function `Png -> "png" | `Jpeg -> "jpeg"

let encode ?images ?(quality = 0) format (img : Gfx.image) =
  call (get images)
    (Encode ((img.bgra, img.image_width, img.image_height), (format_name format, quality)))

let recode ?images ?(max_side = 0) ?(quality = 0) format data =
  call (get images) (Recode ((data, max_side), (format_name format, quality)))
