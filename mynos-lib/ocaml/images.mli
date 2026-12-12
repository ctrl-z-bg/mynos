(** Pictures, over typed IPC with the service [image] (imaged,
    services/image, in C with stb_image and NanoSVG): JPEG, PNG, GIF (the
    first frame), BMP and SVG decoded, at their own size or scaled; PNG and
    JPEG encoded (stb_image_write), from pixels or from another picture made
    smaller. Protocol ["image/1"]. The pixels come as {!Picture.draw} draws
    them.

    {[
      let p = Images.decode (In_channel.with_open_bin "/home/user/a.png" In_channel.input_all) in
      Picture.draw g 10 10 p.Images.image
    ]} *)

type _ request =
  | Decode : string * int * int -> ((int * int) * (int * int * string)) request
      (** [(data, width, height)] (0, 0: its own size): its own size, then
          the pixels' width, height and bytes *)
  | Size : string -> (int * int) request
      (** a picture's own size, without decoding it *)
  | Encode : (string * int * int) * (string * int) -> string request
      (** [((pixels, width, height), (format, quality))]: the pixels (as
          {!Gfx.image}'s) as a file of [format], ["png"] or ["jpeg"]
          (quality 1 to 100, 0: 85) *)
  | Recode : (string * int) * (string * int) -> (int * int * string) request
      (** [((data, max_side), (format, quality))]: the picture no larger
          than [max_side] on its longer side (0: its own size), encoded:
          its width, height and bytes *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** The picture service; [Mynos.Error] if there is none. *)

val call : t -> 'a request -> 'a

type picture = {
  natural_width : int;
  natural_height : int;   (** the picture's own size *)
  image : Gfx.image;      (** its pixels, at the size asked for *)
}

val decode : ?images:t -> ?width:int -> ?height:int -> string -> picture
(** A picture's bytes decoded, at [width] x [height] (by default its own
    size). [Ipc.Remote_error] if it is not a picture imaged reads. *)

val size : ?images:t -> string -> int * int
(** A picture's own size, without decoding it. *)

val encode : ?images:t -> ?quality:int -> [ `Png | `Jpeg ] -> Gfx.image -> string
(** The pixels as a PNG or JPEG file's bytes (JPEG's [quality] 1 to 100,
    by default 85; transparent pixels laid on white). A PNG is compressed
    (deflate, level 9), and RGB when nothing is transparent. *)

val recode :
  ?images:t -> ?max_side:int -> ?quality:int -> [ `Png | `Jpeg ] -> string -> int * int * string
(** A picture's bytes (any type {!decode} reads) made no larger than
    [max_side] on its longer side (by default its own size; never made
    larger), its proportions kept, and encoded: its width, height and the
    new file's bytes. For a picture sent to a language model:
    [recode ~max_side:1568 `Jpeg data]. *)
