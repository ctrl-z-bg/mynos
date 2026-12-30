(* Drawing on buffers of 32-bit pixels: see gfx.mli. *)

type t = {
  pixels : (int32, Bigarray.int32_elt, Bigarray.c_layout) Bigarray.Array1.t;
  width : int;
  height : int;
  stride : int;
}

external alloc : int -> int -> (int32, Bigarray.int32_elt, Bigarray.c_layout) Bigarray.Array1.t
  = "caml_gfx_alloc"
external fill_raw : t -> int -> int -> int -> int -> int -> unit = "caml_gfx_fill_byte" "caml_gfx_fill"
external text_raw : t -> int -> int -> string -> int -> bool -> int -> int
  = "caml_gfx_text_byte" "caml_gfx_text"
external line_raw : t -> int -> int -> int -> int -> int -> unit = "caml_gfx_line_byte" "caml_gfx_line"
external blit_raw : t -> int -> int -> t -> int -> int -> int -> int -> unit
  = "caml_gfx_blit_byte" "caml_gfx_blit"
external get_raw : t -> int -> int -> int = "caml_gfx_get"
external send_shared : int -> t -> unit = "caml_gfx_send_shared"
external draw_mask_raw : t -> int -> int -> string -> int -> int -> int -> int -> unit
  = "caml_gfx_draw_mask_byte" "caml_gfx_draw_mask"
external set_clip : int -> int -> int -> int -> unit = "caml_gfx_set_clip"
external no_clip : unit -> unit = "caml_gfx_no_clip"

(* ---- the scale (mynos-69ff): a buffer's coordinates are its program's
   pixels times pct / 100 (75 to 200, steps of 25: a cell of 8 x 16 is
   whole pixels at each). Kept beside the buffers (the record is the C
   stubs' and the runtime's, four fields), and asked only while one is
   scaled: at 100% each primitive costs one test more ---- *)

let scales : (t * int) list ref = ref []
let scaled = ref false

let scale_of g =
  if not !scaled then 100
  else match List.assq_opt g !scales with Some p -> p | None -> 100

let set_scale g pct =
  let others = List.filter (fun (h, _) -> h != g) !scales in
  (* (a program's buffers, the last few: a resize makes new ones) *)
  let others = List.filteri (fun i _ -> i < 7) others in
  scales := (if pct = 100 then others else (g, pct) :: others);
  scaled := !scales <> []

let forget_scale g = set_scale g 100

(* a coordinate at pct, rounded to the nearest (the same edge for the end
   of one rectangle and the start of the next) *)
let sc pct v = if v >= 0 then (v * pct + 50) / 100 else - ((- v * pct + 50) / 100)

(* the clips' scale: the window being drawn's, set by Gui for its frames *)
let clip_scale_key : int ref Domain.DLS.key = Domain.DLS.new_key (fun () -> ref 100)
let set_clip_scale pct = (Domain.DLS.get clip_scale_key) := pct

(* the clips in force, innermost first: each the intersection with the
   one around it. Each domain has its own (as the C side has, per thread):
   a domain drawing a window does not clip another's drawing. In the
   program's pixels: applied at the clips' scale *)
let clips_key : (int * int * int * int) list ref Domain.DLS.key =
  Domain.DLS.new_key (fun () -> ref [])

let apply () = let clips = Domain.DLS.get clips_key in match !clips with
  | [] -> no_clip ()
  | (x, y, w, h) :: _ ->
    let p = !(Domain.DLS.get clip_scale_key) in
    if p = 100 then set_clip x y w h
    else let x0 = sc p x and y0 = sc p y in set_clip x0 y0 (sc p (x + w) - x0) (sc p (y + h) - y0)

let with_clip x y w h f =
  let clips = Domain.DLS.get clips_key in
  let x0, y0, x1, y1 = match !clips with
    | [] -> (x, y, x + w, y + h)
    | (cx, cy, cw, ch) :: _ ->
      (max x cx, max y cy, min (x + w) (cx + cw), min (y + h) (cy + ch)) in
  clips := (x0, y0, max 0 (x1 - x0), max 0 (y1 - y0)) :: !clips;
  apply ();
  Fun.protect ~finally:(fun () -> clips := List.tl !clips; apply ()) f

let clip () = match !(Domain.DLS.get clips_key) with [] -> None | c :: _ -> Some c

(* f () with no clip in force (drawing on a surface of one's own, inside a
   clip meant for another): the clips restored after *)
let without_clip f =
  let clips = Domain.DLS.get clips_key in
  let saved = !clips in
  clips := []; apply ();
  Fun.protect ~finally:(fun () -> clips := saved; apply ()) f

let create width height = { pixels = alloc width height; width; height; stride = width }

(* the buffer's size in its program's pixels *)
let width_of g = let p = scale_of g in if p = 100 then g.width else g.width * 100 / p
let height_of g = let p = scale_of g in if p = 100 then g.height else g.height * 100 / p

(* Talo, the open hood (mynos-mnd8): who draws a point. While [probe] is a
   point (Gui.run's, for one frame) each call that covers it leaves its name
   and the addresses it was called from; the last one is what is seen there.
   Addresses only: the program needs no debug information, a build of the
   same source with it says their lines *)
let probe : (int * int) option ref = ref None
let probed : (string * int array) list ref = ref []
let addresses n : int array =
  if Sys.backend_type = Sys.Bytecode then Obj.magic (Printexc.get_callstack n) else [||]
let seen what x y w h = match !probe with
  | None -> ()
  | Some (px, py) ->
    if px >= x && py >= y && px < x + w && py < y + h then
      match clip () with
      | Some (cx, cy, cw, ch) when px < cx || py < cy || px >= cx + cw || py >= cy + ch -> ()
      | _ -> probed := (what, addresses 60) :: !probed
(* (a line: within 3 pixels of it) *)
let seen_line x0 y0 x1 y1 = match !probe with
  | None -> ()
  | Some (px, py) ->
    let f = float in
    let dx = f (x1 - x0) and dy = f (y1 - y0) in
    let l = dx *. dx +. dy *. dy in
    let t = if l = 0. then 0. else Float.max 0. (Float.min 1. ((f (px - x0) *. dx +. f (py - y0) *. dy) /. l)) in
    let ex = f x0 +. t *. dx -. f px and ey = f y0 +. t *. dy -. f py in
    if ex *. ex +. ey *. ey <= 9. then seen "line" px py 1 1

(* (each first asks whether any buffer is scaled: at 100% the rest is
   skipped, the primitive called as before) *)
let fill g x y w h c =
  if !probe <> None then seen "fill" x y w h;
  if not !scaled then fill_raw g x y w h c
  else
    let p = scale_of g in
    if p = 100 then fill_raw g x y w h c
    else let x0 = sc p x and y0 = sc p y in fill_raw g x0 y0 (sc p (x + w) - x0) (sc p (y + h) - y0) c

(* a line, as thick as a pixel is (2 at 200%) *)
let line g x0 y0 x1 y1 c =
  if !probe <> None then seen_line x0 y0 x1 y1;
  let p = if !scaled then scale_of g else 100 in
  if p = 100 then line_raw g x0 y0 x1 y1 c
  else begin
    let a = sc p x0 and b = sc p y0 and a' = sc p x1 and b' = sc p y1 in
    let t = max 1 ((p + 50) / 100) in
    let across = abs (a' - a) >= abs (b' - b) in
    for k = 0 to t - 1 do
      if across then line_raw g a (b + k) a' (b' + k) c else line_raw g (a + k) b (a' + k) b' c
    done
  end

let get g x y =
  if not !scaled then get_raw g x y
  else let p = scale_of g in if p = 100 then get_raw g x y else get_raw g (sc p x) (sc p y)

(* a copy from [src] to [dst]: at one scale (the same buffer, scrolling;
   a back buffer), the pixels as they are; else each of dst's pixels its
   nearest in src (an image of a program's, unscaled, into a scaled
   window) *)
let blit src sx sy dst dx dy w h =
  if !probe <> None then seen "picture" dx dy w h;
  if not !scaled then blit_raw src sx sy dst dx dy w h else
  let ps = scale_of src and pd = scale_of dst in
  if ps = 100 && pd = 100 then blit_raw src sx sy dst dx dy w h
  else if ps = pd then
    let p = pd in
    let x0 = sc p sx and y0 = sc p sy and dx0 = sc p dx and dy0 = sc p dy in
    blit_raw src x0 y0 dst dx0 dy0 (sc p (sx + w) - x0) (sc p (sy + h) - y0)
  else begin
    let dx0 = sc pd dx and dy0 = sc pd dy in
    let dw = sc pd (dx + w) - dx0 and dh = sc pd (dy + h) - dy0 in
    for j = 0 to dh - 1 do
      let y = dy0 + j and syp = sc ps (sy + j * 100 / pd) in
      if y >= 0 && y < dst.height && syp >= 0 && syp < src.height then
        for i = 0 to dw - 1 do
          let x = dx0 + i and sxp = sc ps (sx + i * 100 / pd) in
          if x >= 0 && x < dst.width && sxp >= 0 && sxp < src.width then
            Bigarray.Array1.unsafe_set dst.pixels (y * dst.stride + x)
              (Bigarray.Array1.unsafe_get src.pixels (syp * src.stride + sxp))
        done
    done
  end

(* the pixel (x, y)'s index in [pixels] *)
let index g x y = y * g.stride + x

let char_w = 8
let char_h = 16

(* a tab, to the next multiple of 8 cells from the string's start (the
   font has no glyph for it: it showed as a diamond, mynos-1cz) *)
let expand_tabs s =
  if not (String.contains s '\t') then s
  else begin
    let b = Buffer.create (String.length s + 16) and col = ref 0 in
    String.iter (fun c ->
        if c = '\t' then begin
          let n = 8 - !col mod 8 in
          Buffer.add_string b (String.make n ' '); col := !col + n
        end else begin
          Buffer.add_char b c;
          if Char.code c land 0xC0 <> 0x80 then incr col
        end) s;
    Buffer.contents b
  end

(* the drawer of text: Terminus's bitmaps (in C), or one installed (Uifont's
   antialiased TrueType glyphs, by Gui.run: mynos-uqow), the same cells *)
let text_hook : (t -> int -> int -> string -> int -> bool -> int -> int) option ref = ref None

(* at a scale: the drawer given pct, the cell's top left in the buffer's
   pixels (Uifont's, which draws in cells of 8 x 16 times pct / 100) *)
let scaled_text_hook : (int -> t -> int -> int -> string -> int -> bool -> int -> int) option ref = ref None

let bitmap_text ?(bold = false) ?(max = max_int / 2) g x y s colour = text_raw g x y s colour bold max

let text ?(bold = false) ?(max = max_int / 2) g x y s colour =
  let s = expand_tabs s in
  if !probe <> None then seen "text" x y (8 * min max (String.length s)) 16;
  let p = if !scaled then scale_of g else 100 in
  if p = 100 then
    match !text_hook with
    | Some f -> f g x y s colour bold max
    | None -> text_raw g x y s colour bold max
  else match !scaled_text_hook with
    | Some f -> f p g (sc p x) (sc p y) s colour bold max
    | None -> text_raw g (sc p x) (sc p y) s colour bold max

(* labels: text measured, in a proportional face when one is installed
   (Uifont's, by Gui.run: mynos-uqow step 2), else in the cells *)
let label_hook : ((t -> int -> int -> string -> int -> bool -> int -> int) * (string -> bool -> int)) option ref = ref None

(* at a scale: the drawer given pct, its top left and its widest in the
   buffer's pixels, answering the program's pixels drawn *)
let scaled_label_hook : (int -> t -> int -> int -> string -> int -> bool -> int -> int) option ref = ref None

let cells s =
  String.fold_left (fun n c -> if Char.code c land 0xC0 = 0x80 then n else n + 1) 0
    (expand_tabs s)

let rect g x y w h c =
  fill g x y w 1 c; fill g x (y + h - 1) w 1 c;
  fill g x y 1 h c; fill g (x + w - 1) y 1 h c

let rgb r g b = (r lsl 16) lor (g lsl 8) lor b

let mix a b t =
  let ch c s = (c lsr s) land 255 in
  let m s = int_of_float (float (ch a s) *. (1. -. t) +. float (ch b s) *. t) in
  rgb (m 16) (m 8) (m 0)

(* masks: grey images, drawn as ink of one colour *)
type mask = { mask_width : int; mask_height : int; grey : string }

let mask_of_pgm data =
  (* P5, then width, height and the maximum (255), each after blanks or
     comments, then one byte a pixel *)
  let n = String.length data in
  let pos = ref 2 in
  let rec blank () =
    if !pos < n then
      match data.[!pos] with
      | ' ' | '\t' | '\n' | '\r' -> incr pos; blank ()
      | '#' -> while !pos < n && data.[!pos] <> '\n' do incr pos done; blank ()
      | _ -> () in
  let number () =
    blank ();
    let start = !pos in
    while !pos < n && data.[!pos] >= '0' && data.[!pos] <= '9' do incr pos done;
    match int_of_string_opt (String.sub data start (!pos - start)) with
    | Some v -> v
    | None -> failwith "Gfx.load_mask: not a PGM" in
  if n < 2 || String.sub data 0 2 <> "P5" then failwith "Gfx.load_mask: not a PGM (P5)";
  let w = number () in
  let h = number () in
  if number () <> 255 then failwith "Gfx.load_mask: not 8 bits";
  incr pos;                                   (* the one blank after it *)
  if n - !pos < w * h then failwith "Gfx.load_mask: cut";
  { mask_width = w; mask_height = h; grey = String.sub data !pos (w * h) }

let load_mask path = mask_of_pgm (In_channel.with_open_bin path In_channel.input_all)

(* a mask at pct: each pixel the mean of those it covers (smaller) or a
   blend of the nearest four (larger); kept by mask, the last few *)
let resample_grey src sw sh dw dh =
  String.init (dw * dh) (fun i ->
      let x = i mod dw and y = i / dw in
      if dw <= sw && dh <= sh then begin
        let x0 = x * sw / dw and x1 = max (x * sw / dw + 1) ((x + 1) * sw / dw)
        and y0 = y * sh / dh and y1 = max (y * sh / dh + 1) ((y + 1) * sh / dh) in
        let sum = ref 0 in
        for yy = y0 to y1 - 1 do
          for xx = x0 to x1 - 1 do sum := !sum + Char.code (String.unsafe_get src (yy * sw + xx)) done
        done;
        Char.unsafe_chr (!sum / ((x1 - x0) * (y1 - y0)))
      end else begin
        let fx = max 0. ((float x +. 0.5) *. float sw /. float dw -. 0.5)
        and fy = max 0. ((float y +. 0.5) *. float sh /. float dh -. 0.5) in
        let x0 = min (sw - 1) (int_of_float fx) and y0 = min (sh - 1) (int_of_float fy) in
        let x1 = min (sw - 1) (x0 + 1) and y1 = min (sh - 1) (y0 + 1) in
        let ax = fx -. float x0 and ay = fy -. float y0 in
        let v xx yy = float (Char.code (String.unsafe_get src (yy * sw + xx))) in
        let top = v x0 y0 *. (1. -. ax) +. v x1 y0 *. ax and bot = v x0 y1 *. (1. -. ax) +. v x1 y1 *. ax in
        Char.unsafe_chr (int_of_float (top *. (1. -. ay) +. bot *. ay +. 0.5))
      end)

let scaled_masks : (string * int * mask) list ref = ref []

let scaled_mask m p =
  match List.find_opt (fun (g, q, _) -> g == m.grey && q = p) !scaled_masks with
  | Some (_, _, s) -> s
  | None ->
    let dw = max 1 (sc p m.mask_width) and dh = max 1 (sc p m.mask_height) in
    let s = { mask_width = dw; mask_height = dh; grey = resample_grey m.grey m.mask_width m.mask_height dw dh } in
    scaled_masks := (m.grey, p, s) :: List.filteri (fun i _ -> i < 31) !scaled_masks;
    s

let draw_mask_unscaled ?(opacity = 255) g x y m colour =
  draw_mask_raw g x y m.grey m.mask_width m.mask_height colour (max 0 (min 255 opacity))

let draw_mask ?(opacity = 255) g x y m colour =
  let p = if !scaled then scale_of g else 100 in
  let opacity = max 0 (min 255 opacity) in
  if p = 100 then draw_mask_raw g x y m.grey m.mask_width m.mask_height colour opacity
  else let s = scaled_mask m p in draw_mask_raw g (sc p x) (sc p y) s.grey s.mask_width s.mask_height colour opacity


(* pictures: 4 bytes a pixel, blue, green, red, alpha *)
type image = { image_width : int; image_height : int; bgra : string }

(* (drawn by Picture.draw: a module of its own, see picture.mli) *)

let label_width ?(bold = false) s =
  match !label_hook with
  | Some (_, w) -> w s bold
  | None -> cells s * char_w

let label ?(bold = false) ?(max_w = max_int / 2) g x y s colour =
  if !probe <> None then seen "text" x y (min max_w (8 * String.length s)) 16;
  let p = if !scaled then scale_of g else 100 in
  if p <> 100 && !scaled_label_hook <> None then
    match !scaled_label_hook with
    | Some d -> d p g (sc p x) (sc p y) s colour bold max_w
    | None -> 0
  else match !label_hook with
    | Some (d, _) when p = 100 -> d g x y s colour bold max_w
    | _ -> char_w * text ~bold ~max:(max_w / char_w) g x y s colour

(* the primitives without the scale's test, as before it (mynos-69ff): for
   a program that asks for no scale (Gui.run ~scale:false) and draws much
   (a browser's pages): [module Gfx = struct include Gfx include Gfx.Raw end] *)
module Raw = struct
  let fill = fill_raw
  let blit = blit_raw
  let get = get_raw
  let line = line_raw
  let draw_mask = draw_mask_unscaled
end
