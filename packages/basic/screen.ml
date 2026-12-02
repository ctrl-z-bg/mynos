(* MyNOS BASIC's screen (doc/decisions/basic.md, "The look", and phase
   4's "The screen"): in SCREEN 1, 256x192 pixels of 16 colours with 32x24
   cells of text in an 8x8 font over them; in SCREEN 2, 512x384 of 256
   colours, 64x48 cells. The text is drawn into the pixels, as on the
   Spectrum: a graphic and a character are on the same picture, and a
   scroll moves both. Each cell keeps its character too, for the screen
   editor, and whether its row goes on from the row above (a logical
   line, longer than a row).

   The sprites (32, of 64 patterns, as the MSX's) are not in the pixels:
   the window draws them over its copy of the picture, so POINT sees the
   picture under them. The 256 colours are a palette PALETTE changes.

   Nothing here draws on a window: the window (window.ml) asks which
   cells changed, and the tests read the cells and the pixels. The
   machine's drawing statements are here too ([command]), so that the
   tests run them as the window does. *)

(* {1 The font and the palette, from their files} *)

type font = (int, string) Hashtbl.t      (* a code point: its 8 rows, a byte each *)

let parse_font text : font =
  let t = Hashtbl.create 256 in
  let lines = Array.of_list (String.split_on_char '\n' text) in
  let n = Array.length lines in
  let i = ref 0 in
  while !i < n do
    let l = lines.(!i) in
    if String.length l > 2 && String.sub l 0 2 = "U+" then begin
      let hex = match String.index_opt l ' ' with Some k -> String.sub l 2 (k - 2) | None -> String.sub l 2 (String.length l - 2) in
      match int_of_string_opt ("0x" ^ hex) with
      | Some code when !i + 8 < n ->
        let b = Bytes.create 8 in
        for r = 0 to 7 do
          let row = lines.(!i + 1 + r) in
          let v = ref 0 in
          for x = 0 to 7 do
            if x < String.length row && row.[x] = '#' then v := !v lor (0x80 lsr x)
          done;
          Bytes.set b r (Char.chr !v)
        done;
        Hashtbl.replace t code (Bytes.to_string b);
        i := !i + 9
      | _ -> incr i
    end else incr i
  done;
  t

type palette = {
  colours : int array;                  (* 16, 0xRRGGBB *)
  text : int;
  background : int;
  border : int;
  errors : int;
}

let parse_palette text =
  let colours = Array.make 16 0 in
  let p = ref { colours; text = 1; background = 0; border = 0; errors = 1 } in
  List.iter (fun l ->
      let l = String.trim l in
      if l <> "" && l.[0] <> '#' then
        match List.filter (fun w -> w <> "") (String.split_on_char ' ' l) with
        | n :: c :: _ when String.length c = 7 && c.[0] = '#' ->
          (match int_of_string_opt n, int_of_string_opt ("0x" ^ String.sub c 1 6) with
           | Some k, Some rgb when k >= 0 && k < 16 -> colours.(k) <- rgb
           | _ -> ())
        | [ key; v ] ->
          (match int_of_string_opt v with
           | Some k when k >= 0 && k < 16 ->
             (match key with
              | "text" -> p := { !p with text = k }
              | "background" -> p := { !p with background = k }
              | "border" -> p := { !p with border = k }
              | "errors" -> p := { !p with errors = k }
              | _ -> ())
           | _ -> ())
        | _ -> ()) (String.split_on_char '\n' text);
  !p

(* the 256 colours: 0 to 15 the palette's, 16 to 231 a cube of 6 x 6 x 6
   (16 + 36 r + 6 g + b), 232 to 255 24 greys: the terminals' *)
let colours_256 (p : palette) =
  let level k = if k = 0 then 0 else 55 + 40 * k in
  Array.init 256 (fun c ->
      if c < 16 then p.colours.(c)
      else if c < 232 then
        let k = c - 16 in
        (level (k / 36) lsl 16) lor (level (k / 6 mod 6) lsl 8) lor level (k mod 6)
      else let g = 8 + 10 * (c - 232) in (g lsl 16) lor (g lsl 8) lor g)

(* {1 The screen} *)

type pattern = { pw : int; ph : int; cells : int array }   (* -1 clear, -2 the sprite's colour, 0-15 *)
type sprite = { sx : int; sy : int; sp : int; scol : int }

type t = {
  font : font;
  palette : palette;
  base : int array;                     (* the 256 colours, 0xRRGGBB, as the machine has them *)
  rgb : int array;                      (* as PALETTE made them *)
  mutable palette_changed : bool;       (* the whole picture to draw again *)
  mutable mode : int;                   (* SCREEN 1 or 2 *)
  mutable width : int;
  mutable height : int;
  mutable cols : int;
  mutable rows : int;
  mutable mode_changed : bool;          (* the window's layout to make again *)
  mutable pixels : Bytes.t;             (* width x height, a colour each *)
  mutable chars : int array;            (* cols x rows, code points *)
  mutable linked : bool array;          (* a row that goes on from the one above *)
  mutable dirty : bool array;           (* cells whose pixels changed *)
  mutable any_dirty : bool;
  mutable border_changed : bool;
  mutable cx : int;                     (* the cursor: column and row, from 0 *)
  mutable cy : int;
  mutable fg : int;
  mutable bg : int;
  mutable border : int;
  patterns : pattern option array;      (* 64 *)
  sprites : sprite option array;        (* 32: the lower number above *)
}

let size mode = if mode = 2 then (512, 384) else (256, 192)

let create font palette =
  let w, h = size 1 in
  let base = colours_256 palette in
  {
    font; palette; base; rgb = Array.copy base; palette_changed = true;
    mode = 1; width = w; height = h; cols = w / 8; rows = h / 8; mode_changed = true;
    pixels = Bytes.make (w * h) (Char.chr palette.background);
    chars = Array.make (w / 8 * (h / 8)) 32;
    linked = Array.make (h / 8) false;
    dirty = Array.make (w / 8 * (h / 8)) true;
    any_dirty = true; border_changed = true;
    cx = 0; cy = 0; fg = palette.text; bg = palette.background; border = palette.border;
    patterns = Array.make 64 None; sprites = Array.make 32 None;
  }

let mark s col row = s.dirty.(row * s.cols + col) <- true; s.any_dirty <- true
let mark_all s = Array.fill s.dirty 0 (s.cols * s.rows) true; s.any_dirty <- true

(* the cells under a rectangle of pixels (a sprite's, which moved) *)
let mark_rect s x y w h =
  let c0 = max 0 (x / 8) and c1 = min (s.cols - 1) ((x + w - 1) / 8)
  and r0 = max 0 (y / 8) and r1 = min (s.rows - 1) ((y + h - 1) / 8) in
  if x + w > 0 && y + h > 0 then
    for r = r0 to r1 do for c = c0 to c1 do mark s c r done done

let pixel s x y = Char.code (Bytes.unsafe_get s.pixels (y * s.width + x))

let set_pixel s x y c =
  if x >= 0 && x < s.width && y >= 0 && y < s.height then begin
    Bytes.unsafe_set s.pixels (y * s.width + x) (Char.unsafe_chr c);
    mark s (x lsr 3) (y lsr 3)
  end

let glyph s code =
  match Hashtbl.find_opt s.font code with
  | Some g -> g
  | None -> (match Hashtbl.find_opt s.font 63 with Some g -> g | None -> String.make 8 '\000')

(* a character in a cell, in colours *)
let draw_cell s col row code fg bg =
  s.chars.(row * s.cols + col) <- code;
  let g = glyph s code in
  for r = 0 to 7 do
    let bits = Char.code g.[r] in
    let base = (row * 8 + r) * s.width + col * 8 in
    for x = 0 to 7 do
      Bytes.unsafe_set s.pixels (base + x)
        (Char.unsafe_chr (if bits land (0x80 lsr x) <> 0 then fg else bg))
    done
  done;
  mark s col row

let char_at s col row = s.chars.(row * s.cols + col)

let clear s =
  Bytes.fill s.pixels 0 (s.width * s.height) (Char.chr s.bg);
  Array.fill s.chars 0 (s.cols * s.rows) 32;
  Array.fill s.linked 0 s.rows false;
  s.cx <- 0; s.cy <- 0;
  mark_all s

(* the sprites taken away (their cells drawn again) *)
let no_sprites s =
  Array.iteri (fun n sp ->
      match sp with
      | Some sp ->
        (match s.patterns.(sp.sp) with Some p -> mark_rect s sp.sx sp.sy p.pw p.ph | None -> ());
        s.sprites.(n) <- None
      | None -> ()) s.sprites

(* SCREEN n: the mode, the screen cleared, the sprites away *)
let set_mode s mode =
  let w, h = size mode in
  s.mode <- mode; s.width <- w; s.height <- h; s.cols <- w / 8; s.rows <- h / 8;
  s.pixels <- Bytes.make (w * h) (Char.chr s.bg);
  s.chars <- Array.make (s.cols * s.rows) 32;
  s.linked <- Array.make s.rows false;
  s.dirty <- Array.make (s.cols * s.rows) true;
  Array.fill s.sprites 0 32 None;
  if mode = 1 then begin
    (* colours past 15 have no meaning there: the palette's own *)
    if s.fg > 15 then s.fg <- s.palette.text;
    if s.bg > 15 then s.bg <- s.palette.background;
    if s.border > 15 then s.border <- s.palette.border
  end;
  clear s;
  s.mode_changed <- true;
  s.border_changed <- true

let reset_palette s =
  if s.rgb <> s.base then begin
    Array.blit s.base 0 s.rgb 0 256;
    s.palette_changed <- true;
    mark_all s
  end

(* the screen as it is now; the function puts it back (the debugger's
   stops, run again) *)
let snapshot s =
  let pixels = Bytes.copy s.pixels and chars = Array.copy s.chars and linked = Array.copy s.linked in
  let cx = s.cx and cy = s.cy and fg = s.fg and bg = s.bg and border = s.border in
  let mode = s.mode and rgb = Array.copy s.rgb in
  let patterns = Array.copy s.patterns and sprites = Array.copy s.sprites in
  fun () ->
    if s.mode <> mode then set_mode s mode;
    Bytes.blit pixels 0 s.pixels 0 (Bytes.length pixels);
    Array.blit chars 0 s.chars 0 (Array.length chars);
    Array.blit linked 0 s.linked 0 (Array.length linked);
    Array.blit rgb 0 s.rgb 0 256;
    Array.blit patterns 0 s.patterns 0 64;
    Array.blit sprites 0 s.sprites 0 32;
    s.palette_changed <- true;
    s.cx <- cx; s.cy <- cy; s.fg <- fg; s.bg <- bg;
    if s.border <> border then (s.border <- border; s.border_changed <- true);
    mark_all s

(* everything up a row: the top one lost, a blank one at the bottom *)
let scroll_up s =
  let w = s.width and h = s.height and cols = s.cols and rows = s.rows in
  Bytes.blit s.pixels (8 * w) s.pixels 0 ((h - 8) * w);
  Bytes.fill s.pixels ((h - 8) * w) (8 * w) (Char.chr s.bg);
  Array.blit s.chars cols s.chars 0 ((rows - 1) * cols);
  Array.fill s.chars ((rows - 1) * cols) cols 32;
  Array.blit s.linked 1 s.linked 0 (rows - 1);
  s.linked.(rows - 1) <- false;
  s.linked.(0) <- false;
  mark_all s

(* a blank row at [row], the ones below moved down (the last lost) *)
let insert_row s row =
  let w = s.width and cols = s.cols and rows = s.rows in
  if row < rows - 1 then begin
    Bytes.blit s.pixels (row * 8 * w) s.pixels ((row + 1) * 8 * w) ((rows - 1 - row) * 8 * w);
    Array.blit s.chars (row * cols) s.chars ((row + 1) * cols) ((rows - 1 - row) * cols);
    Array.blit s.linked row s.linked (row + 1) (rows - 1 - row)
  end;
  Bytes.fill s.pixels (row * 8 * w) (8 * w) (Char.chr s.bg);
  Array.fill s.chars (row * cols) cols 32;
  s.linked.(row) <- false;
  mark_all s

(* the cursor to the next row, scrolling at the bottom *)
let newline s =
  s.cx <- 0;
  if s.cy = s.rows - 1 then scroll_up s else s.cy <- s.cy + 1

(* a character at the cursor; at the end of a row the line goes on in
   the next one *)
let put s code =
  if s.cx >= s.cols then begin
    newline s;
    s.linked.(s.cy) <- true
  end;
  draw_cell s s.cx s.cy code s.fg s.bg;
  s.cx <- s.cx + 1

(* text as PRINT writes it: \n a new line *)
let print s str =
  let n = String.length str in
  let i = ref 0 in
  while !i < n do
    let d = String.get_utf_8_uchar str !i in
    let c = Uchar.to_int (Uchar.utf_decode_uchar d) in
    i := !i + Uchar.utf_decode_length d;
    if c = 10 then newline s
    else if c = 13 then s.cx <- 0
    else if c = 9 then (let t = (s.cx / 8 + 1) * 8 in while s.cx < t && s.cx < s.cols do put s 32 done)
    else put s c
  done

(* the column as PRINT counts it: within the logical line *)
let column s =
  let r = ref s.cy and k = ref 0 in
  while !r > 0 && s.linked.(!r) do decr r; incr k done;
  !k * s.cols + s.cx

(* {1 Logical lines} *)

let line_start s row =
  let r = ref row in
  while !r > 0 && s.linked.(!r) do decr r done;
  !r

let line_end s row =
  let r = ref row in
  while !r < s.rows - 1 && s.linked.(!r + 1) do incr r done;
  !r

(* the text of the logical line at [row], from the column [from] of its
   first row, the spaces at its end dropped *)
let line_text ?(from = 0) s row =
  let a = line_start s row and b = line_end s row in
  let buf = Buffer.create 64 in
  for r = a to b do
    for c = (if r = a then from else 0) to s.cols - 1 do
      Buffer.add_utf_8_uchar buf (Uchar.of_int (char_at s c r))
    done
  done;
  let t = Buffer.contents buf in
  let n = ref (String.length t) in
  while !n > 0 && t.[!n - 1] = ' ' do decr n done;
  String.sub t 0 !n

(* {1 Graphics} *)

let line s x0 y0 x1 y1 c =
  let dx = abs (x1 - x0) and dy = - (abs (y1 - y0)) in
  let sx = if x0 < x1 then 1 else -1 and sy = if y0 < y1 then 1 else -1 in
  let err = ref (dx + dy) and x = ref x0 and y = ref y0 in
  let fin = ref false in
  let steps = ref 0 in
  while not !fin do
    set_pixel s !x !y c;
    incr steps;
    if (!x = x1 && !y = y1) || !steps > 8192 then fin := true
    else begin
      let e2 = 2 * !err in
      if e2 >= dy then (err := !err + dy; x := !x + sx);
      if e2 <= dx then (err := !err + dx; y := !y + sy)
    end
  done

let rect s x0 y0 x1 y1 c filled =
  let x0, x1 = min x0 x1, max x0 x1 and y0, y1 = min y0 y1, max y0 y1 in
  if filled then begin
    for y = max 0 y0 to min (s.height - 1) y1 do
      for x = max 0 x0 to min (s.width - 1) x1 do set_pixel s x y c done
    done
  end else begin
    line s x0 y0 x1 y0 c; line s x1 y0 x1 y1 c; line s x1 y1 x0 y1 c; line s x0 y1 x0 y0 c
  end

let circle s cx cy r c =
  (* the midpoint circle *)
  let x = ref r and y = ref 0 and err = ref (1 - r) in
  while !x >= !y do
    List.iter (fun (a, b) -> set_pixel s (cx + a) (cy + b) c)
      [ (!x, !y); (!y, !x); (- !y, !x); (- !x, !y); (- !x, - !y); (- !y, - !x); (!y, - !x); (!x, - !y) ];
    incr y;
    if !err < 0 then err := !err + 2 * !y + 1
    else (decr x; err := !err + 2 * (!y - !x) + 1)
  done

(* the region of the colour at (x, y), painted: a scan-line fill *)
let paint s x y c =
  if x >= 0 && x < s.width && y >= 0 && y < s.height then begin
    let old = pixel s x y in
    if old <> c then begin
      let stack = Stack.create () in
      Stack.push (x, y) stack;
      while not (Stack.is_empty stack) do
        let (x, y) = Stack.pop stack in
        if pixel s x y = old then begin
          let l = ref x in
          while !l > 0 && pixel s (!l - 1) y = old do decr l done;
          let r = ref x in
          while !r < s.width - 1 && pixel s (!r + 1) y = old do incr r done;
          for i = !l to !r do set_pixel s i y c done;
          List.iter (fun ny ->
              if ny >= 0 && ny < s.height then begin
                let i = ref !l in
                while !i <= !r do
                  if pixel s !i ny = old then begin
                    Stack.push (!i, ny) stack;
                    while !i <= !r && pixel s !i ny = old do incr i done
                  end else incr i
                done
              end) [ y - 1; y + 1 ]
        end
      done
    end
  end

(* {1 Sprites} *)

(* SPRITE p, rows: up to 16 texts of up to 16 characters *)
let pattern_of rows =
  let rows = Array.of_list rows in
  let ph = Array.length rows in
  let pw = Array.fold_left (fun a r -> max a (String.length r)) 0 rows in
  if ph < 1 || ph > 16 || pw > 16 then None
  else begin
    let cells = Array.make (max 1 (pw * ph)) (-1) in
    let ok = ref true in
    Array.iteri (fun y r ->
        String.iteri (fun x c ->
            cells.(y * pw + x) <- (match Char.uppercase_ascii c with
                | '.' | ' ' -> -1
                | '#' -> -2
                | '0' .. '9' -> Char.code c - 48
                | 'A' .. 'F' as c -> Char.code c - 55
                | _ -> ok := false; -1)) r) rows;
    if !ok then Some { pw; ph; cells } else None
  end

(* a sprite's colour at a pixel of the screen, if it covers it *)
let sprite_at s sp x y =
  match s.patterns.(sp.sp) with
  | None -> None
  | Some p ->
    let dx = x - sp.sx and dy = y - sp.sy in
    if dx < 0 || dy < 0 || dx >= p.pw || dy >= p.ph then None
    else match p.cells.(dy * p.pw + dx) with
      | -1 -> None
      | -2 -> Some sp.scol
      | c -> Some c

let put_sprite s n sp =
  (match s.sprites.(n) with
   | Some old -> (match s.patterns.(old.sp) with Some p -> mark_rect s old.sx old.sy p.pw p.ph | None -> ())
   | None -> ());
  s.sprites.(n) <- sp;
  match sp with
  | Some sp -> (match s.patterns.(sp.sp) with Some p -> mark_rect s sp.sx sp.sy p.pw p.ph | None -> ())
  | None -> ()

(* HIT(n): the sprites whose pixels touch sprite n's *)
let hit s n =
  match s.sprites.(n) with
  | None -> []
  | Some a ->
    match s.patterns.(a.sp) with
    | None -> []
    | Some pa ->
      List.filter (fun m ->
          m <> n &&
          match s.sprites.(m) with
          | None -> false
          | Some b ->
            match s.patterns.(b.sp) with
            | None -> false
            | Some pb ->
              let x0 = max a.sx b.sx and x1 = min (a.sx + pa.pw) (b.sx + pb.pw)
              and y0 = max a.sy b.sy and y1 = min (a.sy + pa.ph) (b.sy + pb.ph) in
              let found = ref false in
              for y = y0 to y1 - 1 do
                for x = x0 to x1 - 1 do
                  if not !found && sprite_at s a x y <> None && sprite_at s b x y <> None then found := true
                done
              done;
              !found) (List.init 32 Fun.id)

(* {1 The machine's statements} *)

let fail m = raise (Value.Error m)
let num v = match v with Value.Num n -> n | _ -> Value.type_mismatch ()
let int_of v = Number.to_int_round (num v)
let truth = function
  | Value.Bool b -> b
  | Value.Num n -> not (Number.is_zero n)
  | _ -> Value.type_mismatch ()

let colour_arg s what v =
  let c = Number.to_int what (num v) in
  if c < 0 || c > (if s.mode = 2 then 255 else 15) then fail ("Out of domain in " ^ what);
  c

(* the drawing statements: [true] if [k] is one of them *)
let command s k args =
  let arity lo hi =
    let n = List.length args in
    if n < lo || n > hi then
      fail (Printf.sprintf "%s takes %s" k
              (if lo = hi then Printf.sprintf "%d arguments" lo else Printf.sprintf "%d to %d arguments" lo hi)) in
  let arg i = List.nth args i in
  let opt_colour i default = if List.length args > i then colour_arg s k (arg i) else default in
  match k with
  | "CLS" -> arity 0 0; clear s; true
  | "LOCATE" ->
    arity 2 2;
    let c = Number.to_int "Column" (num (arg 0)) and r = Number.to_int "Row" (num (arg 1)) in
    if c < 1 || c > s.cols || r < 1 || r > s.rows then fail "Out of domain in LOCATE";
    s.cx <- c - 1; s.cy <- r - 1; true
  | "COLOR" ->
    arity 1 2;
    s.fg <- colour_arg s k (arg 0);
    if List.length args > 1 then s.bg <- colour_arg s k (arg 1);
    true
  | "BORDER" -> arity 1 1; s.border <- colour_arg s k (arg 0); s.border_changed <- true; true
  | "PSET" -> arity 2 3; set_pixel s (int_of (arg 0)) (int_of (arg 1)) (opt_colour 2 s.fg); true
  | "PRESET" -> arity 2 2; set_pixel s (int_of (arg 0)) (int_of (arg 1)) s.bg; true
  | "LINE" ->
    arity 4 5;
    line s (int_of (arg 0)) (int_of (arg 1)) (int_of (arg 2)) (int_of (arg 3)) (opt_colour 4 s.fg); true
  | "RECT" ->
    arity 4 6;
    let filled = List.length args > 5 && truth (arg 5) in
    rect s (int_of (arg 0)) (int_of (arg 1)) (int_of (arg 2)) (int_of (arg 3)) (opt_colour 4 s.fg) filled;
    true
  | "CIRCLE" ->
    arity 3 4;
    let r = int_of (arg 2) in
    if r < 0 then fail "Out of domain in CIRCLE";
    circle s (int_of (arg 0)) (int_of (arg 1)) r (opt_colour 3 s.fg); true
  | "PAINT" -> arity 2 3; paint s (int_of (arg 0)) (int_of (arg 1)) (opt_colour 2 s.fg); true
  | "SCREEN" ->
    arity 1 1;
    (match Number.to_int "SCREEN" (num (arg 0)) with
     | 1 | 2 as m -> set_mode s m
     | _ -> fail "Out of domain in SCREEN");
    true
  | "PALETTE" ->
    if args = [] then reset_palette s
    else begin
      arity 4 4;
      let n = Number.to_int "PALETTE" (num (arg 0)) in
      let part i = let v = Number.to_int "PALETTE" (num (arg i)) in
        if v < 0 || v > 255 then fail "Out of domain in PALETTE"; v in
      if n < 0 || n > 255 then fail "Out of domain in PALETTE";
      let rgb = (part 1 lsl 16) lor (part 2 lsl 8) lor part 3 in
      if s.rgb.(n) <> rgb then (s.rgb.(n) <- rgb; s.palette_changed <- true; mark_all s)
    end;
    true
  | "SPRITE" ->
    arity 2 2;
    let p = Number.to_int "SPRITE" (num (arg 0)) in
    if p < 0 || p > 63 then fail "Out of domain in SPRITE";
    let rows = match arg 1 with
      | Value.List l -> List.map (function Value.Str r -> r | _ -> Value.type_mismatch ()) (Array.to_list (Value.list_items l))
      | _ -> Value.type_mismatch () in
    (match pattern_of rows with
     | Some pat ->
       s.patterns.(p) <- Some pat;
       (* the sprites showing it, drawn again *)
       Array.iteri (fun n sp -> match sp with Some sp when sp.sp = p -> put_sprite s n (Some sp) | _ -> ()) s.sprites
     | None -> fail "A sprite: up to 16 rows of up to 16 of . # 0-9 A-F");
    true
  | "PUT SPRITE" ->
    arity 4 5;
    let n = Number.to_int "PUT SPRITE" (num (arg 0)) and p = Number.to_int "PUT SPRITE" (num (arg 3)) in
    if n < 0 || n > 31 || p < 0 || p > 63 then fail "Out of domain in PUT SPRITE";
    if s.patterns.(p) = None then fail (Printf.sprintf "No sprite %d (SPRITE %d, ...)" p p);
    let col = if List.length args > 4 then colour_arg s k (arg 4) else 15 in
    put_sprite s n (Some { sx = int_of (arg 1); sy = int_of (arg 2); sp = p; scol = col });
    true
  | "SPRITE OFF" ->
    arity 1 1;
    let n = Number.to_int "PUT SPRITE" (num (arg 0)) in
    if n < 0 || n > 31 then fail "Out of domain in PUT SPRITE";
    put_sprite s n None;
    true
  | _ -> false

(* the machine's functions: XSIZE, YSIZE, HIT *)
let query s k args =
  match k, args with
  | "XSIZE", [] -> Value.Num (Number.of_int s.width)
  | "YSIZE", [] -> Value.Num (Number.of_int s.height)
  | "HIT", [ v ] ->
    let n = Number.to_int "HIT" (num v) in
    if n < 0 || n > 31 then fail "Out of domain in HIT";
    Value.new_list (Array.of_list (List.map (fun m -> Value.Num (Number.of_int m)) (hit s n)))
  | _ -> fail ("No function " ^ k)

(* RUN: the machine's colours back, no sprites *)
let at_run s = reset_palette s; no_sprites s
