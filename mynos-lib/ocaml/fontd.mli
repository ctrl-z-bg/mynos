(** Fonts, over typed IPC with the service [font] (fontd, services/font,
    in C with stb_truetype, zlib and Brotli's decoder;
    doc/decisions/fontd.md): TrueType, OpenType (TrueType or CFF outlines),
    WOFF and WOFF2 kept as faces; their metrics, character maps, advances
    and kerning given at once (text measured by the program, no call per
    measurement), their glyphs drawn on request, in batches. Protocol
    ["font/1"]. *)

type _ request =
  | Load : string -> (int * (int * int * int * int * int) * (string * string * string)) request
      (** a font's bytes: its face, (units per em, ascent, descent, line
          gap, glyphs), (the character map's runs, the advances, the
          kerning pairs), packed big-endian *)
  | Glyphs : int * int * string -> string request
      (** [(face, size, ids)]: glyphs (2 bytes each) drawn at [size] pixels
          to the em, packed: left, top, width, height (2 bytes, signed),
          then the coverage, 0 full ink, 255 none *)
  | Unload : int -> unit request
  | Ligatures : int -> string request
      (** a face's ligatures (GSUB's ligature substitutions for liga, clig,
          rlig), 2 bytes each: lookup rank, first glyph, component count,
          the other components, the ligature *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
val call : t -> 'a request -> 'a

type face = {
  id : int;
  upem : int; ascent : int; descent : int; line_gap : int; glyphs : int;
  cmap : (int * int * int) array;    (** runs: first code point, how many, first glyph; in order *)
  advances : int array;              (** by glyph *)
  kerning : (int, int) Hashtbl.t;    (** [left lsl 16 lor right] -> adjustment *)
}

type bitmap = { left : int; top : int; width : int; height : int; grey : string }

val load : ?fontd:t -> string -> face
(** @raise Ipc.Remote_error for a font fontd cannot read *)

val glyph_index : face -> int -> int
(** a code point's glyph (0: none) *)

val glyphs : ?fontd:t -> face -> size:int -> int list -> bitmap list

val ligatures : ?fontd:t -> face -> (int, (int array * int) list) Hashtbl.t array
(** the face's ligatures by lookup, in their order: a first glyph's (the
    other components, the ligature), the font's order; none from a fontd
    without the request *)
