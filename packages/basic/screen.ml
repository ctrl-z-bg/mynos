(* MyNOS BASIC's screen (doc/decisions/basic.md, "The look"): 256x192
   pixels of 16 colours, and over them 32x24 cells of text in an 8x8
   font. The text is drawn into the pixels, as on the Spectrum: a
   graphic and a character are on the same picture, and a scroll moves
   both. Each cell keeps its character too, for the screen editor, and
   whether its row goes on from the row above (a logical line, longer
   than 32).

   Nothing here draws on a window: the window (window.ml) asks which
   cells changed, and the tests read the cells. *)

let width = 256
let height = 192
let cols = 32
let rows = 24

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

(* {1 The screen} *)

type t = {
  font : font;
  palette : palette;
  pixels : Bytes.t;                     (* width x height, a colour each *)
  chars : int array;                    (* cols x rows, code points *)
  linked : bool array;                  (* a row that goes on from the one above *)
  dirty : bool array;                   (* cells whose pixels changed *)
  mutable any_dirty : bool;
  mutable border_changed : bool;
  mutable cx : int;                     (* the cursor: column and row, from 0 *)
  mutable cy : int;
  mutable fg : int;
  mutable bg : int;
  mutable border : int;
}

let create font palette =
  let s = {
    font; palette;
    pixels = Bytes.make (width * height) (Char.chr palette.background);
    chars = Array.make (cols * rows) 32;
    linked = Array.make rows false;
    dirty = Array.make (cols * rows) true;
    any_dirty = true; border_changed = true;
    cx = 0; cy = 0; fg = palette.text; bg = palette.background; border = palette.border;
  } in
  s

let mark s col row = s.dirty.(row * cols + col) <- true; s.any_dirty <- true
let mark_all s = Array.fill s.dirty 0 (cols * rows) true; s.any_dirty <- true

let pixel s x y = Char.code (Bytes.unsafe_get s.pixels (y * width + x))

let set_pixel s x y c =
  if x >= 0 && x < width && y >= 0 && y < height then begin
    Bytes.unsafe_set s.pixels (y * width + x) (Char.unsafe_chr c);
    mark s (x lsr 3) (y lsr 3)
  end

let glyph s code =
  match Hashtbl.find_opt s.font code with
  | Some g -> g
  | None -> (match Hashtbl.find_opt s.font 63 with Some g -> g | None -> String.make 8 '\000')

(* a character in a cell, in colours *)
let draw_cell s col row code fg bg =
  s.chars.(row * cols + col) <- code;
  let g = glyph s code in
  for r = 0 to 7 do
    let bits = Char.code g.[r] in
    let base = (row * 8 + r) * width + col * 8 in
    for x = 0 to 7 do
      Bytes.unsafe_set s.pixels (base + x)
        (Char.unsafe_chr (if bits land (0x80 lsr x) <> 0 then fg else bg))
    done
  done;
  mark s col row

let char_at s col row = s.chars.(row * cols + col)

let clear s =
  Bytes.fill s.pixels 0 (width * height) (Char.chr s.bg);
  Array.fill s.chars 0 (cols * rows) 32;
  Array.fill s.linked 0 rows false;
  s.cx <- 0; s.cy <- 0;
  mark_all s

(* the screen as it is now; the function puts it back (the debugger's
   stops, run again) *)
let snapshot s =
  let pixels = Bytes.copy s.pixels and chars = Array.copy s.chars and linked = Array.copy s.linked in
  let cx = s.cx and cy = s.cy and fg = s.fg and bg = s.bg and border = s.border in
  fun () ->
    Bytes.blit pixels 0 s.pixels 0 (Bytes.length pixels);
    Array.blit chars 0 s.chars 0 (Array.length chars);
    Array.blit linked 0 s.linked 0 (Array.length linked);
    s.cx <- cx; s.cy <- cy; s.fg <- fg; s.bg <- bg;
    if s.border <> border then (s.border <- border; s.border_changed <- true);
    mark_all s

(* everything up a row: the top one lost, a blank one at the bottom *)
let scroll_up s =
  Bytes.blit s.pixels (8 * width) s.pixels 0 ((height - 8) * width);
  Bytes.fill s.pixels ((height - 8) * width) (8 * width) (Char.chr s.bg);
  Array.blit s.chars cols s.chars 0 ((rows - 1) * cols);
  Array.fill s.chars ((rows - 1) * cols) cols 32;
  Array.blit s.linked 1 s.linked 0 (rows - 1);
  s.linked.(rows - 1) <- false;
  s.linked.(0) <- false;
  mark_all s

(* a blank row at [row], the ones below moved down (the last lost) *)
let insert_row s row =
  if row < rows - 1 then begin
    Bytes.blit s.pixels (row * 8 * width) s.pixels ((row + 1) * 8 * width) ((rows - 1 - row) * 8 * width);
    Array.blit s.chars (row * cols) s.chars ((row + 1) * cols) ((rows - 1 - row) * cols);
    Array.blit s.linked row s.linked (row + 1) (rows - 1 - row)
  end;
  Bytes.fill s.pixels (row * 8 * width) (8 * width) (Char.chr s.bg);
  Array.fill s.chars (row * cols) cols 32;
  s.linked.(row) <- false;
  mark_all s

(* the cursor to the next row, scrolling at the bottom *)
let newline s =
  s.cx <- 0;
  if s.cy = rows - 1 then scroll_up s else s.cy <- s.cy + 1

(* a character at the cursor; at the end of a row the line goes on in
   the next one *)
let put s code =
  if s.cx >= cols then begin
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
    else if c = 9 then (let t = (s.cx / 8 + 1) * 8 in while s.cx < t && s.cx < cols do put s 32 done)
    else put s c
  done

(* the column as PRINT counts it: within the logical line *)
let column s =
  let r = ref s.cy and k = ref 0 in
  while !r > 0 && s.linked.(!r) do decr r; incr k done;
  !k * cols + s.cx

(* {1 Logical lines} *)

let line_start s row =
  let r = ref row in
  while !r > 0 && s.linked.(!r) do decr r done;
  !r

let line_end s row =
  let r = ref row in
  while !r < rows - 1 && s.linked.(!r + 1) do incr r done;
  !r

(* the text of the logical line at [row], from the column [from] of its
   first row, the spaces at its end dropped *)
let line_text ?(from = 0) s row =
  let a = line_start s row and b = line_end s row in
  let buf = Buffer.create 64 in
  for r = a to b do
    for c = (if r = a then from else 0) to cols - 1 do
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
    if (!x = x1 && !y = y1) || !steps > 4096 then fin := true
    else begin
      let e2 = 2 * !err in
      if e2 >= dy then (err := !err + dy; x := !x + sx);
      if e2 <= dx then (err := !err + dx; y := !y + sy)
    end
  done

let rect s x0 y0 x1 y1 c filled =
  let x0, x1 = min x0 x1, max x0 x1 and y0, y1 = min y0 y1, max y0 y1 in
  if filled then begin
    for y = max 0 y0 to min (height - 1) y1 do
      for x = max 0 x0 to min (width - 1) x1 do set_pixel s x y c done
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
  if x >= 0 && x < width && y >= 0 && y < height then begin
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
          while !r < width - 1 && pixel s (!r + 1) y = old do incr r done;
          for i = !l to !r do set_pixel s i y c done;
          List.iter (fun ny ->
              if ny >= 0 && ny < height then begin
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
