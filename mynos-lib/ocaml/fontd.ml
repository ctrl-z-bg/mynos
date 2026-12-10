(* Fonts over typed IPC: see fontd.mli. The service is fontd
   (services/font/fontd.c), which follows the case numbers below. *)

type _ request =
  | Load : string -> (int * (int * int * int * int * int) * (string * string * string)) request
  | Glyphs : int * int * string -> string request
  | Unload : int -> unit request
  | Ligatures : int -> string request

let data_f = Wire.(field "data" string)
let load_reply = Wire.(triple (field "face" int)
                         (conv (fun (a, b, c, d, e) -> ((a, b, c), (d, e))) (fun ((a, b, c), (d, e)) -> (a, b, c, d, e))
                            (pair (triple (field "upem" int) (field "ascent" int) (field "descent" int))
                               (pair (field "line_gap" int) (field "glyphs" int))))
                         (triple (field "cmap" string) (field "advances" string) (field "kerning" string)))
let glyphs_args = Wire.(triple (field "face" int) (field "size" int) (field "ids" string))
let bitmaps_r = Wire.(field "bitmaps" string)
let face_f = Wire.(field "face" int)
let ligatures_r = Wire.(field "ligatures" string)

module Protocol = struct
  let id = "font/1"
  let summary =
    "Fonts (fontd, in C, with stb_truetype, zlib and Brotli's decoder): TrueType, OpenType, WOFF and \
     WOFF2 kept as faces, their metrics given, their glyphs drawn, for Ariadne and any program."
  let requests = Ipc.[
      request ~safe:true 0 "load"
        "A font (TrueType, OpenType, WOFF, WOFF2) kept as a face: its sizes in font units; its character map \
         as runs (start, count, first glyph: 3 x 4 bytes each), its glyphs' advances (2 bytes each), its \
         kerning pairs (left, right, adjustment: 2 bytes each), big-endian."
        data_f load_reply;
      request ~safe:true 1 "glyphs"
        "Glyphs (2 bytes each) drawn at size pixels to the em: for each, left, top (from the baseline up), \
         width, height (2 bytes each, signed) and width x height bytes, 0 full ink, 255 none."
        glyphs_args bitmaps_r;
      request ~safe:true 2 "unload" "A face no longer needed." face_f Wire.unit;
      request ~safe:true 3 "ligatures"
        "A face's ligatures (OpenType GSUB's ligature substitutions, for liga, clig and rlig), 2 bytes each, big-endian: the lookup's rank, the first glyph, the component count, the other components, the ligature; the lookups in their order."
        face_f ligatures_r ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Load d -> Wire.write w Wire.int 0; Wire.write w data_f d
    | Glyphs (f, s, ids) -> Wire.write w Wire.int 1; Wire.write w glyphs_args (f, s, ids)
    | Unload f -> Wire.write w Wire.int 2; Wire.write w face_f f
    | Ligatures f -> Wire.write w Wire.int 3; Wire.write w face_f f

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Load (Wire.read r data_f))
    | 1 -> let f, s, ids = Wire.read r glyphs_args in Request (Glyphs (f, s, ids))
    | 2 -> Request (Unload (Wire.read r face_f))
    | 3 -> Request (Ligatures (Wire.read r face_f))
    | n -> raise (Wire.Error (Printf.sprintf "font: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Load _ -> load_reply
    | Glyphs _ -> bitmaps_r
    | Unload _ -> Wire.unit
    | Ligatures _ -> ligatures_r
end

module F = Ipc.Make (Protocol)

type t = F.client

let connect () = F.connect "font"
let call = F.call

type face = {
  id : int;
  upem : int; ascent : int; descent : int; line_gap : int; glyphs : int;
  cmap : (int * int * int) array;
  advances : int array;
  kerning : (int, int) Hashtbl.t;
}

type bitmap = { left : int; top : int; width : int; height : int; grey : string }

let u8 s i = Char.code (String.unsafe_get s i)
let u16 s i = (u8 s i lsl 8) lor u8 s (i + 1)
let s16 s i = let v = u16 s i in if v >= 0x8000 then v - 0x10000 else v
let u32 s i = (u16 s i lsl 16) lor u16 s (i + 2)

let get = function Some c -> c | None -> connect ()

let load ?fontd data =
  let id, (upem, ascent, descent, line_gap, glyphs), (cm, adv, kern) = call (get fontd) (Load data) in
  let cmap = Array.init (String.length cm / 12) (fun k -> (u32 cm (12 * k), u32 cm (12 * k + 4), u32 cm (12 * k + 8))) in
  let advances = Array.init (String.length adv / 2) (fun k -> u16 adv (2 * k)) in
  let kerning = Hashtbl.create (String.length kern / 6 + 1) in
  for k = 0 to String.length kern / 6 - 1 do
    Hashtbl.replace kerning ((u16 kern (6 * k) lsl 16) lor u16 kern (6 * k + 2)) (s16 kern (6 * k + 4))
  done;
  { id; upem; ascent; descent; line_gap; glyphs; cmap; advances; kerning }

(* a code point's glyph: the run holding it (binary search) *)
let glyph_index f cp =
  let a = f.cmap in
  let lo = ref 0 and hi = ref (Array.length a - 1) and r = ref 0 in
  while !lo <= !hi do
    let mid = (!lo + !hi) / 2 in
    let s, n, g = a.(mid) in
    if cp < s then hi := mid - 1
    else if cp >= s + n then lo := mid + 1
    else (r := g + (cp - s); lo := !hi + 1)
  done;
  !r

let glyphs ?fontd f ~size ids =
  let b = Buffer.create (2 * List.length ids) in
  List.iter (fun g -> Buffer.add_char b (Char.chr ((g lsr 8) land 255)); Buffer.add_char b (Char.chr (g land 255))) ids;
  let s = call (get fontd) (Glyphs (f.id, size, Buffer.contents b)) in
  let pos = ref 0 in
  List.map (fun _ ->
      let p = !pos in
      let left = s16 s p and top = s16 s (p + 2) and width = u16 s (p + 4) and height = u16 s (p + 6) in
      let grey = String.sub s (p + 8) (width * height) in
      pos := p + 8 + width * height;
      { left; top; width; height; grey }) ids

(* a face's ligatures, by lookup (in their order): the first glyph's
   (the other components, the ligature) list, the font's order; none from
   a fontd that predates the request *)
let ligatures ?fontd face =
  match call (get fontd) (Ligatures face.id) with
  | exception _ -> [||]
  | l ->
    let n = String.length l / 2 in
    let at k = u16 l (2 * k) in
    let lookups = ref [] and k = ref 0 in
    let table rank =
      match List.assoc_opt rank !lookups with
      | Some t -> t
      | None -> let t = Hashtbl.create 64 in lookups := (rank, t) :: !lookups; t in
    while !k + 3 <= n do
      let rank = at !k and first = at (!k + 1) and comps = at (!k + 2) in
      if comps < 1 || !k + 3 + comps > n then k := n
      else begin
        let rest = Array.init (comps - 1) (fun i -> at (!k + 3 + i)) and lig = at (!k + 2 + comps) in
        let t = table rank in
        Hashtbl.replace t first ((match Hashtbl.find_opt t first with Some l -> l | None -> []) @ [ (rest, lig) ]);
        k := !k + 3 + comps
      end
    done;
    Array.of_list (List.map snd (List.sort (fun (a, _) (b, _) -> compare a b) !lookups))
