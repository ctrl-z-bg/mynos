(* A small immediate-mode toolkit: see gui.mli. *)

type ui = {
  mutable window : Display.window;
  mutable g : Gfx.t;
  mutable mx : int;
  mutable my : int;
  mutable buttons : int;
  mutable clicked : bool;
  mutable press : int * int;
  mutable presses : int;
  mutable clicks : int;
  mutable keys : string list;
  mutable focused : bool;
  mutable tick : bool;
  mutable field : int;
  mutable wheel : int;
  mutable released : string list;
  mutable held : string list;
  mutable pointer : Display.pointer;  (* this frame's pointer shape (Arrow unless set) *)
}

(* the scale this program's windows are drawn at (mynos-69ff): Guiscale's
   setting, read by run (100 with ~scale:false); its windows' sizes, the
   pointer and everything drawn are in the program's pixels, Gfx scales *)
let pct = ref 100

let width ui = Gfx.width_of ui.g
let height ui = Gfx.height_of ui.g

(* a size or a place in the program's pixels as the window's, and back *)
let to_window v = if !pct = 100 then v else Gfx.sc !pct v
let of_window v = if !pct = 100 then v else v * 100 / !pct

(* the setting read again at the next frame (Settings, which changed it) *)
let rescale_asked = ref false
let follow_scale () = rescale_asked := true

(* a buffer drawn at this program's scale *)
let scaled g = if !pct <> 100 || Gfx.scale_of g <> 100 then Gfx.set_scale g !pct

let background = 0xF4F6F8
let foreground = 0x1A2228
let muted = 0x5F6B76
let accent = 0x2D6CA2
let panel_colour = 0xFFFFFF

(* ---- text the mouse can select: what this frame drew, piece by piece ---- *)

type piece = {
  px : int; py : int;                      (* its first cell's top left *)
  chars : string array;                    (* a cell each (tabs expanded) *)
  pclip : (int * int * int * int) option;  (* the clip it was drawn in *)
}

let pieces : piece list ref = ref []       (* this frame's, last first *)

let utf8_cells s =
  let s = Gfx.expand_tabs s in
  let out = ref [] and i = ref 0 and n = String.length s in
  while !i < n do
    let j = ref (!i + 1) in
    while !j < n && Char.code s.[!j] land 0xC0 = 0x80 do incr j done;
    out := String.sub s !i (!j - !i) :: !out; i := !j
  done;
  Array.of_list (List.rev !out)

let selectable ?max x y s =
  if s <> "" then begin
    let chars = utf8_cells s in
    let chars = match max with
      | Some m when m < Array.length chars -> Array.sub chars 0 (Stdlib.max 0 m)
      | _ -> chars in
    pieces := { px = x; py = y; chars; pclip = Gfx.clip () } :: !pieces
  end

let text ?bold ?max ui x y s colour =
  selectable ?max x y s;
  Gfx.text ?bold ?max ui.g x y s colour

let label ?(colour = foreground) ?(bold = false) ui x y s =
  ignore (text ~bold ui x y s colour)

let paragraph ?(colour = foreground) ui x y width s =
  let per_line = max 1 (width / Gfx.char_w) in
  let words = String.split_on_char ' ' s in
  let lines = List.rev (List.fold_left (fun acc w ->
      match acc with
      | l :: rest when Gfx.cells l + 1 + Gfx.cells w <= per_line -> (l ^ " " ^ w) :: rest
      | _ -> w :: acc) [] words) in
  List.iteri (fun i l -> ignore (text ui x (y + i * 18) l colour)) lines;
  18 * List.length lines

let panel ?(colour = panel_colour) ui x y w h =
  Gfx.fill ui.g x y w h colour;
  Gfx.rect ui.g x y w h 0xD5DBE1

(* a file picker open (a modal panel): the window's other widgets get no
   pointer and no keys until it closes *)
let modals = ref 0
let in_modal = ref false
let blocked () = !modals > 0 && not !in_modal
let modal_open () = !modals > 0

(* ---- the selection: a drag over the pieces, from the point pressed to
   the pointer; a double click, a word. Copied to the clipboard when the
   button is let go, as in a terminal. Kept as points on the window: a
   cell is selected when one of the two points is after it and the other
   not, among the pieces drawn in the same clip as the first. ---- *)

type selection = {
  mutable anchor : (int * int) option;     (* the press, on a piece *)
  mutable focus : int * int;
  mutable region : (int * int * int * int) option;
  mutable dragging : bool;                 (* moved: a selection *)
  mutable shown : bool;                    (* one to draw (until a press) *)
  mutable word : bool;                     (* a double click's: fixed *)
  mutable last_press : float;
  mutable last_point : int * int;
  mutable last_buttons : int;
}

let sel = { anchor = None; focus = (0, 0); region = None; dragging = false; shown = false;
            word = false; last_press = 0.; last_point = (-100, -100); last_buttons = 0 }

let cw = Gfx.char_w and ch = Gfx.char_h

(* a cell is before a point: on a row above it, or on its row and left *)
let before p i (x, y) =
  if p.py + ch <= y then true
  else if p.py > y then false
  else p.px + i * cw + cw / 2 < x

let visible p i =
  match p.pclip with
  | None -> true
  | Some (x, y, w, h) ->
    let cx = p.px + i * cw in
    cx >= x && cx + cw <= x + w && p.py + ch > y && p.py < y + h

let hit p (x, y) =
  y >= p.py && y < p.py + ch && x >= p.px && x < p.px + Array.length p.chars * cw
  && (match p.pclip with
      | None -> true
      | Some (cx, cy, w, h) -> x >= cx && x < cx + w && y >= cy && y < cy + h)

let selected p i =
  match sel.anchor with
  | Some a when sel.shown && p.pclip = sel.region ->
    visible p i && before p i a <> before p i sel.focus
  | _ -> false

(* the selected text: rows top to bottom, pieces on a row left to right *)
let selection_text ps =
  let ps = List.sort (fun a b -> compare (a.py, a.px) (b.py, b.px)) ps in
  let rows = Buffer.create 256 and line = Buffer.create 80 and row_y = ref min_int
  and line_end = ref 0 and first = ref true in
  let end_line () =
    if not !first then begin
      let l = Buffer.contents line in
      let n = ref (String.length l) in
      while !n > 0 && l.[!n - 1] = ' ' do decr n done;
      Buffer.add_string rows (String.sub l 0 !n); Buffer.add_char rows '\n'
    end;
    Buffer.clear line; first := false in
  List.iter (fun p ->
      Array.iteri (fun i c ->
          if selected p i then begin
            let x = p.px + i * cw in
            if p.py <> !row_y then begin end_line (); row_y := p.py; line_end := x end;
            (* a gap between pieces of a row: as spaces *)
            if x > !line_end then Buffer.add_string line (String.make ((x - !line_end) / cw) ' ');
            Buffer.add_string line c; line_end := x + cw
          end) p.chars) ps;
  end_line ();
  let s = Buffer.contents rows in            (* each row ends with a newline *)
  if s = "" then "" else String.sub s 0 (String.length s - 1)

(* the selection colour, mixed into what was drawn *)
let highlight g x y w h =
  let p = Gfx.scale_of g in
  let x, y, w, h = if p = 100 then (x, y, w, h)
    else let x0 = Gfx.sc p x and y0 = Gfx.sc p y in (x0, y0, Gfx.sc p (x + w) - x0, Gfx.sc p (y + h) - y0) in
  let x0 = max 0 x and y0 = max 0 y in
  let x1 = min g.Gfx.width (x + w) and y1 = min g.Gfx.height (y + h) in
  for yy = y0 to y1 - 1 do
    for xx = x0 to x1 - 1 do
      let k = Gfx.index g xx yy in
      let c = Int32.to_int (Bigarray.Array1.unsafe_get g.Gfx.pixels k) land 0xFFFFFF in
      Bigarray.Array1.unsafe_set g.Gfx.pixels k (Int32.of_int (Gfx.mix c 0x3D8FE0 0.38))
    done
  done

let word_at p i =
  let is_word c = String.length c > 1 || (match c.[0] with
      | ' ' | '\t' | '(' | ')' | '[' | ']' | '{' | '}' | '<' | '>' | ',' | ';' | '"' | '\'' | '`' -> false
      | _ -> true) in
  if not (is_word p.chars.(i)) then (i, i + 1)
  else begin
    let a = ref i and b = ref (i + 1) in
    while !a > 0 && is_word p.chars.(!a - 1) do decr a done;
    while !b < Array.length p.chars && is_word p.chars.(!b) do incr b done;
    (!a, !b)
  end

(* after a frame: the mouse's part, then the selection drawn over it *)
let finish_selection ui ps =
  let pressed = ui.buttons land 1 <> 0 && sel.last_buttons land 1 = 0 in
  let released = ui.buttons land 1 = 0 && sel.last_buttons land 1 <> 0 in
  sel.last_buttons <- ui.buttons;
  if pressed then begin
    let now = Mynos.uptime () and (px, py) = ui.press in
    let (lx, ly) = sel.last_point in
    let double = now -. sel.last_press < 0.4 && abs (px - lx) < 5 && abs (py - ly) < 5 in
    sel.last_press <- now; sel.last_point <- (px, py);
    sel.shown <- false; sel.dragging <- false; sel.word <- false; sel.anchor <- None;
    match List.find_opt (fun p -> hit p (px, py)) ps with
    | Some p when not (blocked ()) ->
      sel.region <- p.pclip;
      if double then begin
        let i = min (Array.length p.chars - 1) ((px - p.px) / cw) in
        let a, b = word_at p i in
        sel.anchor <- Some (p.px + a * cw, p.py + ch / 2);
        sel.focus <- (p.px + b * cw, p.py + ch / 2);
        sel.word <- true; sel.shown <- true;
        Clipboard.set (selection_text ps)
      end else begin
        sel.anchor <- Some (px, py); sel.focus <- (px, py)
      end
    | _ -> ()
  end else if ui.buttons land 1 <> 0 && not sel.word then begin
    match sel.anchor with
    | Some (ax, ay) ->
      if abs (ui.mx - ax) >= 4 || abs (ui.my - ay) >= 4 then begin
        sel.dragging <- true; sel.shown <- true
      end;
      sel.focus <- (ui.mx, ui.my)
    | None -> ()
  end;
  if released && sel.dragging then begin
    sel.dragging <- false;
    let s = selection_text ps in
    if s <> "" then Clipboard.set s
  end;
  if sel.shown then
    List.iter (fun p ->
        let n = Array.length p.chars in
        let i = ref 0 in
        while !i < n do
          if selected p !i then begin
            let j = ref !i in
            while !j < n && selected p !j do incr j done;
            let x = p.px + !i * cw and w = (!j - !i) * cw in
            (match p.pclip with
             | None -> highlight ui.g x p.py w ch
             | Some (cx, cy, cw', ch') ->
               let x0 = max x cx and y0 = max p.py cy in
               let x1 = min (x + w) (cx + cw') and y1 = min (p.py + ch) (cy + ch') in
               if x1 > x0 && y1 > y0 then highlight ui.g x0 y0 (x1 - x0) (y1 - y0));
            i := !j
          end else incr i
        done) ps

let hovered ui x y w h =
  not (blocked ()) &&
  ui.mx >= x && ui.my >= y && ui.mx < x + w && ui.my < y + h
  && (match Gfx.clip () with
      | None -> true
      | Some (cx, cy, cw, ch) -> ui.mx >= cx && ui.my >= cy && ui.mx < cx + cw && ui.my < cy + ch)

let button ?(h = 26) ui x y w text =
  let over = hovered ui x y w h in
  let down = over && ui.buttons land 1 <> 0 in
  let bg = if down then 0x1F4F7A else if over then 0x3A7DB8 else accent in
  Gfx.fill ui.g x y w h bg;
  Gfx.fill ui.g x (y + h - 2) w 2 (Gfx.mix bg 0x000000 0.25);
  let tw = Gfx.label_width ~bold:true text in
  ignore (Gfx.label ~bold:true ~max_w:(w - 4) ui.g (x + max 2 ((w - tw) / 2)) (y + (h - Gfx.char_h) / 2) text 0xFFFFFF);
  let px, py = ui.press in
  ui.clicked && over && px >= x && py >= y && px < x + w && py < y + h

(* each field's cursor (a byte offset in its text), its first character
   shown, and the text it gave last: a text the program changed (cleared
   after Enter, a line recalled) puts the cursor at its end *)
(* each text field's state: its cursor, the other end of its selection,
   the first character shown, the value as last drawn, the last press it
   took, and whether a drag is selecting *)
type field = { mutable cur : int; mutable anchor : int option; mutable first : int; mutable last : string;
               mutable press_seen : int; mutable drag : bool }
let field_state : (int, field) Hashtbl.t = Hashtbl.create 8

let utf8_prev s i =
  let i = ref (i - 1) in
  while !i > 0 && Char.code s.[!i] land 0xC0 = 0x80 do decr i done;
  max 0 !i

let utf8_next s i =
  let n = String.length s in
  if i >= n then n
  else begin
    let i = ref (i + 1) in
    while !i < n && Char.code s.[!i] land 0xC0 = 0x80 do incr i done;
    !i
  end

(* the byte offset of the k-th character *)
let utf8_offset s k =
  let i = ref 0 and c = ref 0 in
  while !c < k && !i < String.length s do i := utf8_next s !i; incr c done;
  !i

(* a word's characters, for a double-click: letters, digits, _ and any
   non-ASCII character (as browsers: dots and slashes end a word) *)
let word_char c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' || Char.code c >= 0x80

(* the field [id] given the keys, [value] in it all selected: typing replaces
   it (a name being renamed) *)
let field_select_all ui id value =
  let n = String.length value in
  Hashtbl.replace field_state id { cur = n; anchor = Some 0; first = 0; last = value; press_seen = ui.presses; drag = false };
  ui.field <- id

let text_field ?(select_on_focus = false) ?(secret = false) ui id x y w value =
  let h = 22 in
  let inside (px, py) = px >= x && py >= y && px < x + w && py < y + h in
  if inside (ui.mx, ui.my) && not (blocked ()) then ui.pointer <- Display.Text;
  let room = max 1 ((w - 12) / Gfx.char_w) in
  let f = match Hashtbl.find_opt field_state id with
    | Some f ->
      (* a value the program changed: the cursor at its end *)
      if f.last <> value then (f.cur <- String.length value; f.anchor <- None; f.drag <- false);
      f
    | None ->
      let f = { cur = String.length value; anchor = None; first = 0; last = value; press_seen = ui.presses; drag = false } in
      Hashtbl.replace field_state id f; f in
  (* the byte offset under a pixel of the field *)
  let at_x v px = utf8_offset v (f.first + max 0 ((px - x - 6 + Gfx.char_w / 2) / Gfx.char_w)) in
  (* a press in it: the keys are its; the cursor there (a drag selects);
     two presses select a word, three all of it; the first press in a
     field that selects on focus (an address) selects all of it *)
  if ui.buttons land 1 <> 0 && ui.presses <> f.press_seen && not (blocked ()) then begin
    f.press_seen <- ui.presses;
    if inside ui.press then begin
      let was = ui.field = id in
      ui.field <- id;
      let p = at_x value (fst ui.press) in
      let n = String.length value in
      if select_on_focus && not was then (f.anchor <- Some 0; f.cur <- n; f.drag <- false)
      else match ui.clicks with
        | 1 -> f.cur <- p; f.anchor <- Some p; f.drag <- true
        | 2 ->
          let a = ref p and b = ref p in
          if p < n && word_char value.[p] || p > 0 && word_char value.[p - 1] then begin
            while !a > 0 && word_char value.[!a - 1] do decr a done;
            while !b < n && word_char value.[!b] do incr b done
          end else b := (if p < n then utf8_next value p else p);
          f.anchor <- Some !a; f.cur <- !b; f.drag <- false
        | _ -> f.anchor <- Some 0; f.cur <- n; f.drag <- false
    end
  end;
  if f.drag then begin
    if ui.buttons land 1 <> 0 then f.cur <- at_x value ui.mx
    else f.drag <- false
  end;
  let focused = ui.field = id in
  (* (a text the program put there while the field is not focused, a
     browser's new address: shown from its start) *)
  if not focused && value <> f.last then begin f.cur <- 0; f.first <- 0; f.anchor <- None end;
  let cur = ref (min f.cur (String.length value)) in
  let anchor = ref (match f.anchor with Some a -> Some (min a (String.length value)) | None -> None) in
  let selection () = match !anchor with
    | Some a when a <> !cur -> Some (min a !cur, max a !cur)
    | _ -> None in
  let value =
    if not focused || blocked () then value
    else List.fold_left (fun v k ->
        let n = String.length v and c = !cur in
        (* the selection gone; the text without it *)
        let cut () = match selection () with
          | Some (a, b) -> cur := a; anchor := None; Some (String.sub v 0 a ^ String.sub v b (n - b))
          | None -> anchor := None; None in
        let insert t =
          let v = Option.value (cut ()) ~default:v in
          let c = !cur and n = String.length v in
          cur := c + String.length t; String.sub v 0 c ^ t ^ String.sub v c (n - c) in
        (* a move: with Shift, the selection follows it *)
        let move ~shift target = (if shift then (if !anchor = None then anchor := Some c) else anchor := None); cur := target; v in
        match k with
        | "\127" | "\b" ->               (* Backspace: the selection, or the character before *)
          (match cut () with
           | Some v' -> v'
           | None -> if c = 0 then v else (let p = utf8_prev v c in cur := p; String.sub v 0 p ^ String.sub v c (n - c)))
        | "\027[3~" ->                    (* Delete: the selection, or the character after *)
          (match cut () with
           | Some v' -> v'
           | None -> if c >= n then v else (let q = utf8_next v c in String.sub v 0 c ^ String.sub v q (n - q)))
        | "\027[D" -> (match selection () with Some (a, _) -> anchor := None; cur := a; v
                                             | None -> move ~shift:false (if c = 0 then 0 else utf8_prev v c))
        | "\027[C" -> (match selection () with Some (_, b) -> anchor := None; cur := b; v
                                             | None -> move ~shift:false (utf8_next v c))
        | "\027[1;2D" -> move ~shift:true (if c = 0 then 0 else utf8_prev v c)
        | "\027[1;2C" -> move ~shift:true (utf8_next v c)
        | "\027[H" | "\001" -> move ~shift:false 0                (* Home, Ctrl-A *)
        | "\027[F" | "\005" -> move ~shift:false n                (* End, Ctrl-E *)
        | "\027[1;2H" -> move ~shift:true 0
        | "\027[1;2F" -> move ~shift:true n
        (* the clipboard (the system's): Ctrl-V pastes its first line over
           the selection; Ctrl-C copies the selection (else the field),
           Ctrl-X cuts it (else the field) *)
        | "\022" ->
          (match String.split_on_char '\n' (Clipboard.get ()) with l :: _ -> insert l | [] -> v)
        | "\003" | "\024" when secret -> v          (* (a secret is not copied) *)
        | "\003" -> (match selection () with
            | Some (a, b) -> Clipboard.set (String.sub v a (b - a))
            | None -> Clipboard.set v); v
        | "\024" -> (match selection () with
            | Some (a, b) -> Clipboard.set (String.sub v a (b - a)); Option.value (cut ()) ~default:v
            | None -> Clipboard.set v; cur := 0; anchor := None; "")
        | "\021" -> cur := 0; anchor := None; ""                (* Ctrl-U: all of it gone *)
        | k when String.length k > 0 && (k.[0] = '\027' || k.[0] < ' ') -> v
        | k -> insert k) value ui.keys in
  let cur = min !cur (String.length value) in
  let anchor = match !anchor with Some a -> Some (min a (String.length value)) | None -> None in
  (* the first character shown: the cursor in view, the field full *)
  let at = Gfx.cells (String.sub value 0 cur) and total = Gfx.cells value in
  let first = ref f.first in
  if at < !first then first := at;
  if at > !first + room - 1 then first := at - room + 1;
  if total - !first < room - 1 then first := total - room + 1;
  let first = max 0 !first in
  f.cur <- cur; f.anchor <- anchor; f.first <- first; f.last <- value;
  Gfx.fill ui.g x y w h 0xFFFFFF;
  Gfx.rect ui.g x y w h (if focused then accent else 0xB8C2CC);
  (* the selection, under the text *)
  (match anchor with
   | Some a when a <> cur && focused ->
     let c0 = Gfx.cells (String.sub value 0 (min a cur)) and c1 = Gfx.cells (String.sub value 0 (max a cur)) in
     let c0 = max c0 first and c1 = min c1 (first + room) in
     if c1 > c0 then Gfx.fill ui.g (x + 6 + (c0 - first) * Gfx.char_w) (y + 3) ((c1 - c0) * Gfx.char_w) 16 0xB4D5FE
   | _ -> ());
  let a = utf8_offset value first in
  let b = utf8_offset value (first + room) in
  let shown = String.sub value a (b - a) in
  let shown = if secret then String.make (Gfx.cells shown) '*' else shown in
  ignore (Gfx.text ui.g (x + 6) (y + 3) shown foreground);
  if focused && (anchor = None || anchor = Some cur) then
    Gfx.fill ui.g (x + 6 + (at - first) * Gfx.char_w) (y + 4) 2 14 accent;
  value

let list_item ui x y w ~selected label =
  let h = 22 in
  let over = hovered ui x y w h in
  if selected then Gfx.fill ui.g x y w h accent
  else if over then Gfx.fill ui.g x y w h 0xDCE6EF;
  ignore (Gfx.label ~max_w:(w - 12) ui.g (x + 8) (y + 3) label
            (if selected then 0xFFFFFF else foreground));
  let px, py = ui.press in
  ui.clicked && over && px >= x && py >= y && px < x + w && py < y + h

(* scroll boxes: how far each is scrolled, and its content's height as
   measured at the last frame (immediate mode: known only after drawing) *)
type scroll_state = { mutable offset : int; mutable content : int; mutable to_end : bool }
let scrolls : (int, scroll_state) Hashtbl.t = Hashtbl.create 8
let state id = match Hashtbl.find_opt scrolls id with
  | Some s -> s
  | None -> let s = { offset = 0; content = 0; to_end = false } in Hashtbl.add scrolls id s; s

let scroll_to_end _ui id = (state id).to_end <- true
let scroll_to ?content _ui id offset =
  let s = state id in
  Option.iter (fun h -> s.content <- h) content;
  s.offset <- max 0 offset; s.to_end <- false

let bar_w = 10

let scroll ?(colour = panel_colour) ?(fill = true) ui id x y w h content =
  let s = state id in
  let inner = h - 2 in
  let max_off () = max 0 (s.content - inner) in
  (* to its end: with the content's height measured last time, and again
     below with this time's (new content: its end is further) *)
  let to_end = s.to_end in
  if to_end then (s.offset <- max_off (); s.to_end <- false);
  (* the wheel over it: three lines a notch *)
  if ui.wheel <> 0 && hovered ui x y w h then begin
    s.offset <- s.offset + ui.wheel * 3 * 18;
    ui.wheel <- 0
  end;
  (* the bar: pressed or dragged, the thumb follows the pointer *)
  let thumb_h () = max 24 (inner * inner / max 1 s.content) in
  let bx = x + w - bar_w - 1 in
  let px, py = ui.press in
  if max_off () > 0 && ui.buttons land 1 <> 0
     && px >= bx && px < x + w && py >= y && py < y + h then begin
    let room = inner - thumb_h () in
    if room > 0 then
      s.offset <- (ui.my - y - thumb_h () / 2) * max_off () / room
  end;
  s.offset <- max 0 (min (max_off ()) s.offset);
  if fill then Gfx.fill ui.g x y w h colour;
  let used = Gfx.with_clip (x + 1) (y + 1) (w - 2 - bar_w) inner
      (fun () -> content (y + 1 - s.offset)) in
  s.content <- used;
  if to_end then s.offset <- max_off ();
  s.offset <- max 0 (min (max_off ()) s.offset);
  Gfx.rect ui.g x y w h 0xD5DBE1;
  if max_off () > 0 then begin
    let th = thumb_h () in
    let ty = y + 1 + (inner - th) * s.offset / max_off () in
    Gfx.fill ui.g bx (y + 1) bar_w inner 0xEDF1F4;
    Gfx.fill ui.g (bx + 2) ty (bar_w - 4) th
      (if hovered ui bx y bar_w h || ui.buttons land 1 <> 0 && px >= bx then 0x7F8C98 else 0xA9B4BE)
  end

exception Quit

let last_press_time = ref 0.

(* ---- the right button, Shift and Ctrl with a click ---- *)

let right = ref false                          (* pressed in this frame *)
let right_clicked ui x y w h = !right && hovered ui x y w h

(* Shift and Ctrl alone are no keys, only scan codes: asked of displayd the
   first time a program wants to know *)
let shift_held = ref false and ctrl_held = ref false and codes_asked = ref false
let modifiers ui =
  if not !codes_asked then begin
    codes_asked := true;
    try Display.raw_keys ui.window true with Ipc.Remote_error _ | Mynos.Error _ -> ()
  end;
  (!shift_held, !ctrl_held)
let scan_code c =
  let down = c land 0x80 = 0 in
  match c land lnot 0x80 with
  | 0x2A | 0x36 -> shift_held := down
  | 0x1D | 0xE01D -> ctrl_held := down
  | _ -> ()

(* the tick a frame asked for (set_tick: a video playing), else run's *)
let tick_asked = ref None
let set_tick t = tick_asked := t
(* (run ~settle: the frame says nothing it shows changes by itself) *)
let settled = ref true
(* (a frame's promise, run ~back: in this rectangle only these may differ
   from the last frame; None after each frame) *)
let unchanged : ((int * int * int * int) * (int * int * int * int) list) option ref = ref None
(* (a check: the rows a frame's promise left out that did change, told) *)
let promise_check : (int -> int -> unit) option ref = ref None
(* each frame's start and end (its showing included), and whether it had
   the wheel: a program's measure of its frames *)
let frame_hook : (bool -> float -> float -> unit) option ref = ref None

(* a window drawn in a buffer of its own (run ~back:true): each frame
   copied to the window's pixels, which displayd shows, under this lock,
   then present_hook (the same lock held): another domain may draw in the
   window's pixels between frames, under it (Ariadne's videos) *)
let present_lock = Mutex.create ()
let present_hook : (Display.window -> unit) ref = ref (fun _ -> ())

(* run ~back:true ~direct:true (mynos-b9xa.2): the buffer of displayd's
   shown now, and its number; None: the window's pixels are what it shows *)
let shown_buffer : (Gfx.t * int) option ref = ref None

(* a frame's layer entries (mynos-b9xa: a program's layers shown and
   placed): sent with the window's own show in one present (display/1's
   47: one wait for them all, switched in the same frame); a displayd
   without it, or an entry refused: each on its own, as before, a refused
   one told (entries_failed) *)
let frame_entries : Display.present_entry list ref = ref []
let entries_failed = ref false
let present_ok = ref true
let add_entry e = frame_entries := e :: !frame_entries
(* called as a frame's entries are sent, under present_lock: what another
   domain shows of the same layers (Ariadne's videos' pictures, mynos-b9xa.9)
   follows their places and offsets from then on *)
let entries_hook : (unit -> unit) ref = ref (fun () -> ())
let forget_layer (l : Display.layer) =
  frame_entries := List.filter (fun (e : Display.present_entry) -> match e with
      | Show_layer (x, _, _, _, _) | Place_layer (x, _, _, _, _) -> x.Display.layer_id <> l.Display.layer_id) !frame_entries
(* (a measure: each present's window show and entries, as sent) *)
let entries_seen : ((int * (int * int * int * int) option) option -> Display.present_entry list -> unit) ref =
  ref (fun _ _ -> ())
(* (a measure: the last present's call, sent and returned, Mynos.uptime) *)
let present_called = ref (0., 0.)
(* (a measure: a present refused, why; then its entries sent one by one) *)
let present_fell_back : (string -> unit) ref = ref (fun _ -> ())
let flush_entries ?show (window : Display.window) =
  !entries_hook ();
  let es = List.rev !frame_entries in
  frame_entries := [];
  !entries_seen show es;
  let separately () =
    (match show with
     | Some (k, r) ->
       let x, y, w, h = match r with Some r -> r | None -> (0, 0, window.Display.pixels.Gfx.width, window.pixels.Gfx.height) in
       Display.show window k ~x ~y ~w ~h
     | None -> ());
    List.iter (fun (e : Display.present_entry) ->
        try match e with
          | Show_layer (l, k, ox, oy, Some (x, y, w, h)) -> Display.layer_show l k ~ox ~oy ~x ~y ~w ~h ()
          | Show_layer (l, k, ox, oy, None) -> Display.layer_show l k ~ox ~oy ()
          | Place_layer (l, x, y, w, h) -> Display.layer_place l ~x ~y ~w ~h
        with Ipc.Remote_error _ | Mynos.Error _ -> entries_failed := true) es in
  let t0 = Mynos.uptime () in
  Fun.protect ~finally:(fun () -> present_called := (t0, Mynos.uptime ())) @@ fun () ->
  if es = [] then separately ()
  else if !present_ok then
    (try Display.present ?show window es with
     | (Ipc.Remote_error _ | Mynos.Error _) as e ->
       !present_fell_back (Printexc.to_string e);
       separately ();
       (* (a displayd without request 47: one by one from now on; one
          that refused this present, an entry wrong against the layers as
          they were (it checks them all first), only this one: giving up
          presents for good made every later frame wait for each entry,
          two scans and more, mynos-b9xa.9) *)
       (match e with
        | Ipc.Remote_error (_, m) when m = "unknown request" -> present_ok := false
        | _ -> ()))
  else separately ()

let present_target (window : Display.window) =
  match !shown_buffer with Some (g, _) -> g | None -> window.Display.pixels

let present_damage (window : Display.window) ~x ~y ~w ~h =
  match !shown_buffer with
  | Some (_, k) -> Display.show window k ~x ~y ~w ~h
  | None -> Display.damage ~x ~y ~w ~h window

(* a frame drawn in [g] (run ~back:true), its changes shown: the rows that
   differ from the last one's ([last], a copy of it; None: all), by bands
   of 16, each narrowed to the columns that differ (Frame_rects, mynos-r3lm:
   a playhead's 1-pixel line down the window is a rectangle a few pixels
   wide), copied to the window's pixels, and displayd told of them: most
   frames change little, or nothing (a tick), and it composed the whole
   window for each *)
let whole = ref false
let present_whole () = whole := true
let rec present (window : Display.window) (g : Gfx.t) last =
  let w = g.Gfx.width and h = g.Gfx.height in
  let prev, all = match !last with
    | Some (p : Gfx.t) when p.width = w && p.height = h -> (p, !whole)
    | _ -> let p = Gfx.create w h in last := Some p; (p, true) in
  let changed = if all then [ (0, h) ] else checked_bands g prev in
  let rects = if all then [ (0, 0, w, h) ]
    else Frame_rects.rects ~width:w g.Gfx.pixels g.Gfx.stride prev.Gfx.pixels prev.Gfx.stride changed in
  whole := false;
  unchanged := None;
  if rects <> [] then
    Mutex.protect present_lock (fun () ->
        List.iter (fun (x, y, rw, n) ->
            Gfx.blit_raw g x y window.pixels x y rw n;
            Gfx.blit_raw g x y prev x y rw n) rects;
        !present_hook window);
  List.iter (fun (x, y, rw, n) -> Display.damage ~x ~y ~w:rw ~h:n window) rects;
  if !frame_entries <> [] then Mutex.protect present_lock (fun () -> flush_entries window);
  rects <> []

(* the bands of 16 rows where [g] differs from [prev] (the same size), as
   (y, rows) runs; with the frame's promise (unchanged), only the parts
   that may differ compared *)
and changed_bands (g : Gfx.t) (prev : Gfx.t) =
  let w = g.Gfx.width and h = g.Gfx.height in
  let gs = g.Gfx.stride and ps = prev.Gfx.stride in
  (* (a row's columns x0 .. x1 the same in both) *)
  let same_part y x0 x1 =
    x1 <= x0 || compare (Bigarray.Array1.sub g.pixels (y * gs + x0) (x1 - x0))
                  (Bigarray.Array1.sub prev.pixels (y * ps + x0) (x1 - x0)) = 0 in
  let rows_same y n =
    if gs = w && ps = w then compare (Bigarray.Array1.sub g.pixels (y * w) (n * w))
                               (Bigarray.Array1.sub prev.pixels (y * w) (n * w)) = 0
    else let rec go r = r >= y + n || (same_part r 0 w && go (r + 1)) in go y in
  (* a band of n rows from y the same: all of it compared, or, with the
     frame's promise (unchanged), its parts outside the rectangle and
     those of the rectangle that may differ *)
  let band_same y n = match !unchanged with
    | Some ((ux, uy, uw, uh), parts) when y < uy + uh && y + n > uy ->
      let ux0 = max 0 ux and ux1 = min w (ux + uw) in
      let rec go r = r >= y + n || (
          (if r < uy || r >= uy + uh then same_part r 0 w
           else same_part r 0 ux0 && same_part r ux1 w
                && List.for_all (fun (px, py, pw, ph) ->
                    r < py || r >= py + ph || same_part r (max ux0 px) (min ux1 (px + pw))) parts)
          && go (r + 1)) in
      go y
    | _ -> rows_same y n in
  let rec runs y acc =
    if y >= h then List.rev acc
    else
      let n = min 16 (h - y) in
      if band_same y n then runs (y + n) acc
      else match acc with
        | (y0, n0) :: rest when y0 + n0 = y -> runs (y + n) ((y0, n0 + n) :: rest)
        | _ -> runs (y + n) ((y, n) :: acc) in
  runs 0 []

(* changed_bands, the promise checked (promise_check): the bands compared
   without it too, those it would have missed told *)
and checked_bands g prev =
  let promised = changed_bands g prev in
  (match !promise_check, !unchanged with
   | Some told, Some _ ->
     let u = !unchanged in
     unchanged := None;
     let all = changed_bands g prev in
     unchanged := u;
     List.iter (fun (y, n) ->
         for r = y / 16 to (y + n - 1) / 16 do
           if not (List.exists (fun (py, pn) -> r * 16 >= py && r * 16 < py + pn) promised) then told (r * 16) 16
         done) all
   | _ -> ());
  promised

(* a frame drawn in displayd's buffer [k] of [b] (run ~back:true
   ~direct:true, mynos-b9xa.2): compared with the one shown (the last
   frame), shown with the rows that changed, then those rows copied into
   the other, which the next frame draws in: both keep the last frame's
   pixels, as ~back's buffer does. No copy of the window's (displayd reads
   the buffer itself; on the Pis the controller does). The present_hook
   (another domain's pictures) composes into the buffer before it is
   shown, under present_lock, and into present_target between frames *)
let present_buffers (window : Display.window) (b : Gfx.t array) k =
  let g = b.(k) and prev = b.(1 - k) in
  let w = g.Gfx.width and h = g.Gfx.height in
  let all = !whole || !shown_buffer = None in
  let changed = if all then [ (0, h) ] else checked_bands g prev in
  (* (the columns too: the show is one rectangle, their bounds) *)
  let rects = if all then [ (0, 0, w, h) ]
    else Frame_rects.rects ~width:w g.Gfx.pixels g.Gfx.stride prev.Gfx.pixels prev.Gfx.stride changed in
  whole := false;
  unchanged := None;
  if rects <> [] then begin
    let x0 = List.fold_left (fun a (x, _, _, _) -> min a x) w rects
    and y0 = List.fold_left (fun a (_, y, _, _) -> min a y) h rects
    and x1 = List.fold_left (fun a (x, _, rw, _) -> max a (x + rw)) 0 rects
    and y1 = List.fold_left (fun a (_, y, _, n) -> max a (y + n)) 0 rects in
    Mutex.protect present_lock (fun () ->
        shown_buffer := Some (g, k);
        !present_hook window;
        flush_entries ~show:(k, Some (x0, y0, x1 - x0, y1 - y0)) window);
    (* (the other is the program's again: the changes copied into it) *)
    List.iter (fun (x, y, rw, n) -> Gfx.blit_raw g x y prev x y rw n) rects
  end else if !frame_entries <> [] then Mutex.protect present_lock (fun () -> flush_entries window);
  rects <> [] || not (!frame_entries = [])

(* how run waits for the window's next event (timeout: Display's): a
   program's own, one that its other threads may cut short with a Tick
   (Ariadne's pages, changed) *)
let next_event : (timeout:float -> Display.window -> Display.event) ref =
  ref (fun ~timeout w -> Display.next_event ~timeout w)

(* ---- the second windows' state (their functions after run): see
   open_window ---- *)
type sub = {
  sui : ui;
  mutable q : Display.event list;            (* its events, for its next frame *)
  slast : Gfx.t option ref;                  (* what it showed last *)
  mutable alive : bool;
  mutable sright : bool;                     (* the right button pressed since its last frame *)
  mutable spointer : Display.pointer;        (* the shape displayd shows over it *)
  mutable closing : bool;                    (* its close box clicked *)
}

let subs : sub list ref = ref []
let again = ref false                        (* a second window's frame changed something: one more frame *)
let can_wait_all = ref true                  (* displayd has next_events *)

(* run's wait: the program's own ([next_event], read at each call), and
   with second windows open, all of them at once *)
let wait_all ~timeout (main : Display.window) =
  let base = !next_event in
  let ss = List.filter (fun s -> s.alive) !subs in
  let keep s e = s.q <- s.q @ [ e ] in
  if !again then (again := false; Display.Tick)
  else if ss = [] then base ~timeout main
  else if !can_wait_all then
    match Display.next_events ~timeout (main :: List.map (fun s -> s.sui.window) ss) with
    | (id, e) when id = main.Display.id -> e
    | (id, e) -> (match List.find_opt (fun s -> s.sui.window.Display.id = id) ss with Some s -> keep s e | None -> ()); Display.Tick
    | exception Ipc.Remote_error _ -> can_wait_all := false; Display.Tick
  else begin
    (* (an older displayd: each second window asked, the main one waited on
       50 ms at most) *)
    List.iter (fun s -> match Display.poll s.sui.window with
        | Display.Tick -> ()
        | e -> keep s e
        | exception (Ipc.Remote_error _ | Mynos.Error _) -> ()) ss;
    if List.exists (fun s -> s.q <> []) ss then Display.Tick
    else base ~timeout:(if timeout <= 0. then 0.05 else Float.min timeout 0.05) main
  end


(* a window's buffers from displayd (Display_buffers sets it, linked by the
   system's programs: its primitive is not in 2.0's runtime) *)
let buffers_hook : (Display.window -> Gfx.t array option) ref = ref (fun _ -> None)


(* Talo, the open hood (mynos-mnd8): a Ctrl-Alt-click (displayd's
   HOOD_BUTTON) asks who draws that point. A frame is drawn with Gfx.probe
   there; what covered it, the last first, goes with its addresses in a file
   for /bin/talo.byte. The addresses of a call through three functions of the
   standard library go too: known in any build with debug information, they
   say where the code begins in this process *)
let hood_button = 0x100
let hood : (int * int) option ref = ref None
let open_hood title =
  match !hood with
  | None -> ()
  | Some (x, y) ->
    hood := None;
    Gfx.probe := None;
    let found = !Gfx.probed in
    Gfx.probed := [];
    let known = ref [||] in
    let once = Sys.opaque_identity [ () ] in
    List.iter (fun () -> Array.iter (fun () ->
        List.fold_left (fun () () -> known := Gfx.addresses 10) () once) (Array.of_list once)) once;
    let file = Printf.sprintf "/tmp/talo-%d" (Mynos.getpid ()) in
    try
      Out_channel.with_open_bin file (fun oc ->
          let words a = String.concat " " (Array.to_list (Array.map string_of_int a)) in
          Printf.fprintf oc "program %s\npid %d\ntitle %s\npoint %d %d\nknown %s\n"
            (if Sys.file_exists Sys.executable_name && Filename.check_suffix Sys.executable_name ".byte"
             then Sys.executable_name else Sys.argv.(0))
            (Mynos.getpid ()) title x y (words !known);
          List.iteri (fun i (what, a) -> if i < 12 then Printf.fprintf oc "drawn %s %s\n" what (words a)) found);
      ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/bin/talo.byte"; file |])
    with Sys_error _ | Mynos.Error _ -> ()

let run ?(title = "") ?tick:(tick0 = 0.) ?(settle = 0.) ?(clear = true) ?resizable ?unsaved ?(back = false)
    ?(direct = false) ?(scale = true) w h state frame =
  (* (~settle: the tick as spaced after frames that showed nothing new,
     0. when not; an event since the last frame) *)
  let spaced = ref 0. and stirred = ref false in
  (* (its text in an antialiased face, when fontd is there: mynos-uqow) *)
  Uifont.install ();
  (* (the user's scale: mynos-69ff; a program that draws pixels itself asks
     for none) *)
  let setting = ref (if scale then Guiscale.read () else Guiscale.Percent 100) in
  pct := (if scale then (try Guiscale.percent !setting with _ -> 100) else 100);
  let tick () = match !tick_asked with Some t -> t | None -> if !spaced > 0. then !spaced else tick0 in
  let window =
    try Display.window ~title (to_window w) (to_window h) with
    | Ipc.Remote_error (_, m) | Failure m ->
      (* outside the graphical session: say where it runs, and end *)
      Printf.eprintf "%s: %s.\nA graphical program: start the graphical session (gui), then \
                      run it from a Terminal window, from Files, or with &.\n%!"
        (Filename.basename Sys.argv.(0)) m;
      exit 2
    | Mynos.Error _ ->
      prerr_endline "no display service (displayd)"; exit 2 in
  (* (~direct: frames drawn in displayd's buffers, in turn: no copy; each
     frame drawn whole, as ~clear draws it) *)
  let bufs = ref None and next_buf = ref 0 in
  let get_buffers (win : Display.window) =
    bufs := (if direct && (back || clear) then
               (match !buffers_hook win with Some b when back && Array.length b <> 2 -> None | x -> x)
             else None);
    shown_buffer := None;
    next_buf := 0 in
  get_buffers window;
  let pixels_of (win : Display.window) =
    match !bufs with
    | Some b -> b.(!next_buf)
    | None -> if back then Gfx.create win.pixels.Gfx.width win.pixels.Gfx.height else win.pixels in
  let ui = { window; g = (let g = pixels_of window in scaled g; g); mx = -1; my = -1; buttons = 0;
             clicked = false; press = (-1, -1); presses = 0; clicks = 0; keys = []; focused = true; tick = false;
             field = -1; wheel = 0; released = []; held = []; pointer = Display.Arrow } in
  (* the shape displayd shows: told only when a frame wants another *)
  let shown_pointer = ref Display.Arrow in
  (* the window may be gone already (the session ended: displayd closed
     every window), so its end is quiet *)
  let set_resizable win = match resizable with
    | Some (mw, mh) -> (try Display.set_resizable win (to_window mw) (to_window mh) with Ipc.Remote_error _ -> ())
    | None -> () in
  set_resizable window;
  let destroy () = try Display.destroy ui.window with Ipc.Remote_error _ | Mynos.Error _ -> () in
  (* ticks keep their pace: the wait for the next one is what is left until
     it is due, not a whole period after every event (moving the mouse over
     a window stopped its animation) *)
  let next_tick = ref (Mynos.uptime () +. tick ()) in
  (* the close box with changes not saved: a question over the window,
     which takes the clicks meanwhile (a modal, as the file picker) *)
  let closing = ref false in
  let ask_close () =
    in_modal := true;
    Fun.protect ~finally:(fun () -> in_modal := false) (fun () ->
        let w = width ui and h = height ui in
        let bw = min 440 (w - 16) and bh = 112 in
        let bx = (w - bw) / 2 and by = max 8 ((h - bh) / 2) in
        Gfx.fill ui.g (bx + 5) (by + 5) bw bh 0x55606A;
        Gfx.fill ui.g bx by bw bh 0xFFFFFF;
        Gfx.rect ui.g bx by bw bh 0x1B3A57;
        label ~bold:true ui (bx + 14) (by + 12) "Close without saving?";
        ignore (paragraph ~colour:muted ui (bx + 14) (by + 36) (bw - 28)
                  "The changes that were not saved will be lost.");
        let close = button ui (bx + bw - 262) (by + bh - 38) 148 "Close anyway" in
        let cancel = button ui (bx + bw - 106) (by + bh - 38) 92 "Cancel"
                     || List.mem "\027" ui.keys in
        if cancel && not close then begin closing := false; decr modals end;
        close) in
  let last = ref None in
  (* the scale changed meanwhile (Settings): the window made again at the
     new one, its size in the program's pixels kept *)
  let rescale () =
    rescale_asked := false;
    if scale then begin
      let v = Guiscale.read () in
      if v <> !setting then begin
        setting := v;
        let p = try Guiscale.percent v with _ -> !pct in
        if p <> !pct then begin
          let lw = width ui and lh = height ui in
          pct := p;
          (match Display.resize ui.window (to_window lw) (to_window lh) with
           | win -> ui.window <- win; get_buffers win; ui.g <- pixels_of win; scaled ui.g; last := None;
             set_resizable win
           | exception (Ipc.Remote_error _ | Mynos.Error _) -> ())
        end
      end
    end in
  let first_broken = ref 0. and last_broken = ref neg_infinity in
  let rec loop state =
    if !rescale_asked then rescale ();
    if tick () > 0. && Mynos.uptime () >= !next_tick then begin
      ui.tick <- true;
      next_tick := Mynos.uptime () +. tick ()
    end;
    (match !bufs with Some b -> ui.g <- b.(!next_buf) | None -> ());
    if !pct <> 100 then (scaled ui.g; Gfx.set_clip_scale !pct);
    if clear then Gfx.fill_raw ui.g 0 0 ui.g.Gfx.width ui.g.Gfx.height background;
    pieces := [];
    ui.pointer <- Display.Arrow;
    let wheeled = ui.wheel <> 0 and tf0 = Mynos.uptime () in
    if !hood <> None then (Gfx.probed := []; Gfx.probe := !hood);
    match (match frame ui state with s -> open_hood title; s) with
    | exception Quit -> destroy ()
    | state when !closing && ask_close () -> destroy ()
    | state ->
      finish_selection ui !pieces;
      if ui.pointer <> !shown_pointer then begin
        shown_pointer := ui.pointer;
        try Display.set_pointer ui.window ui.pointer with Ipc.Remote_error _ | Mynos.Error _ -> ()
      end;
      match (match !bufs with
          | Some b when back ->
            let k = !next_buf in
            let shown = present_buffers ui.window b k in
            if shown then next_buf := 1 - k;
            shown
          | Some b ->
            Display.show ui.window !next_buf ~x:0 ~y:0 ~w:ui.g.Gfx.width ~h:ui.g.Gfx.height;
            next_buf := (!next_buf + 1) mod Array.length b;
            true
          | None -> if back then present ui.window ui.g last else (Display.damage ui.window; true)) with
      | exception (Ipc.Remote_error _ | Mynos.Error _) -> ()
      | shown ->
      (match !frame_hook with Some f -> f wheeled tf0 (Mynos.uptime ()) | None -> ());
      (* a frame that showed nothing new, nothing stirred since the last,
         the program settled: the next tick twice as far (a page read on
         a Pi: ten frames a second, 6 ms each, for nothing) *)
      spaced := (if settle > 0. && back && tick0 > 0. && !tick_asked = None && !settled && not shown && not !stirred
                 then Float.min settle (2. *. Float.max tick0 !spaced) else 0.);
      stirred := false;
      (* a click or a key may have changed the state halfway through the
         frame: what was drawn before it shows the old one (a list's old
         selection), so the frame is drawn once more at once *)
      let changed = ui.clicked || ui.keys <> [] || !right in
      ui.clicked <- false; ui.keys <- []; ui.tick <- false; ui.wheel <- 0; ui.released <- [];
      right := false;
      if changed then loop state else
      (* (a faster tick asked: due sooner) *)
      if tick () > 0. && !next_tick -. Mynos.uptime () > tick () then next_tick := Mynos.uptime () +. tick ();
      let timeout = if tick () > 0. then max 0.001 (!next_tick -. Mynos.uptime ()) else tick () in
      (match (let e = wait_all ~timeout ui.window in (match e with Display.Tick -> () | _ -> stirred := true); e) with
       | Display.Close ->
         (match unsaved with
          | Some f when f () ->
            (* asked once: the question shows until it is answered *)
            if not !closing then begin closing := true; incr modals end;
            loop state
          | _ -> destroy ())
       | Display.Mouse { x; y; buttons } when buttons land hood_button <> 0 ->
         hood := Some (of_window x, of_window y);
         loop state
       | Display.Mouse { x; y; buttons } ->
         let x = of_window x and y = of_window y in
         if buttons land 1 <> 0 && ui.buttons land 1 = 0 then begin
           (* a press: the presses in a row at one place (a double click) *)
           let now = Mynos.uptime () and (lx, ly) = ui.press in
           ui.clicks <- (if now -. !last_press_time < 0.4 && abs (x - lx) < 5 && abs (y - ly) < 5 then ui.clicks + 1 else 1);
           last_press_time := now;
           ui.press <- (x, y); ui.presses <- ui.presses + 1
         end;
         if buttons land 1 = 0 && ui.buttons land 1 <> 0 then ui.clicked <- true;
         if buttons land 2 <> 0 && ui.buttons land 2 = 0 then right := true;
         ui.mx <- x; ui.my <- y; ui.buttons <- buttons;
         loop state
       | Display.Key k ->
         ui.keys <- [ k ];
         if not (List.mem k ui.held) then ui.held <- ui.held @ [ k ];
         loop state
       | Display.Key_up k ->
         ui.released <- [ k ];
         ui.held <- List.filter (( <> ) k) ui.held;
         loop state
       | Display.Tick ->
         ui.tick <- true; next_tick := Mynos.uptime () +. tick (); loop state
       | Display.Focus f ->
         (* the keys held go with the focus: their releases come to
            another window *)
         ui.focused <- f;
         if f then rescale ();
         if not f then begin
           ui.released <- ui.held; ui.held <- [];
           shift_held := false; ctrl_held := false
         end;
         loop state
       | Display.Wheel n -> ui.wheel <- ui.wheel + n; loop state   (* notches add up: a slow frame loses none *)
       | Display.Resize (nw, nh) ->
         (* the user's size: new pixels, drawn at once *)
         (match Display.resize ui.window nw nh with
          | win -> ui.window <- win; get_buffers win; ui.g <- pixels_of win; scaled ui.g; last := None
          | exception (Ipc.Remote_error _ | Mynos.Error _) -> ());
         loop state
       | Display.Scan c -> scan_code c; loop state        (* (asked for by modifiers) *)
       | Display.Moved _ | Display.Animation_ended _ -> loop state         (* (a program's keyframes: its own business) *)
       | exception Ipc.Remote_error _ -> ()
       (* a channel to displayd broken now and then (a long run of pages,
          Ariadne's): asked again; failing on, the display is gone *)
       | exception Mynos.Error _ ->
         (* (failing for 5 s on end: given up) *)
         let now = Mynos.uptime () in
         if now -. !last_broken > 2. then first_broken := now;
         last_broken := now;
         if now -. !first_broken < 5. then loop state else destroy ()) in
  loop state

let spawn ?(args = []) program =
  (* a native program (an ELF: pkg optimize's PROG.opt) runs itself; bytecode
     on ocamlrun *)
  let elf = try In_channel.with_open_bin program (fun ic ->
      really_input_string ic 4 = "\x7fELF") with _ -> false in
  try
    if elf then ignore (Mynos.spawn program (Array.of_list (program :: args)))
    else ignore (Mynos.spawn "ocamlrun" (Array.of_list ("ocamlrun" :: program :: args)))
  with Mynos.Error _ -> ()

(* ---- files ---- *)

type entry = { name : string; is_dir : bool; size : int }

let entries dir =
  match Sys.readdir dir with
  | names ->
    let full n = if dir = "/" then "/" ^ n else Filename.concat dir n in
    let es = Array.to_list (Array.map (fun n ->
        let is_dir = try Sys.is_directory (full n) with Sys_error _ -> false in
        let size = if is_dir then 0 else
            try Int64.to_int (In_channel.with_open_bin (full n) In_channel.length)
            with _ -> 0 in
        { name = n; is_dir; size }) names) in
    List.sort (fun a b ->
        if a.is_dir <> b.is_dir then compare b.is_dir a.is_dir
        else compare (String.lowercase_ascii a.name) (String.lowercase_ascii b.name)) es
  | exception Sys_error _ -> []

let size_text n =
  if n < 1024 then Printf.sprintf "%d B" n
  else if n < 1024 * 1024 then Printf.sprintf "%d KB" ((n + 512) / 1024)
  else Printf.sprintf "%.1f MB" (float n /. 1048576.)

let parent dir =
  if dir = "/" then "/" else
    let p = Filename.dirname dir in if p = "." then "/" else p

let join dir n = if dir = "/" then "/" ^ n else dir ^ "/" ^ n

(* ---- the file picker ---- *)

type picked = Picked of string | Cancelled

type picker = {
  title : string;
  filter : string -> bool;
  mutable dir : string;
  mutable listing : entry list;
  mutable chosen : string option;
  mutable all : bool;               (* the files the filter hides, too *)
  multi : bool;                     (* several files may be picked *)
  mutable marked : string list;     (* (multi) the files chosen, in the listing's order *)
}

(* the files of the last answer: several when the picker was opened ~multi *)
let last_picked = ref []
let picked_files () = !last_picked

let pickers : (int, picker) Hashtbl.t = Hashtbl.create 2

let go p dir = p.dir <- dir; p.listing <- entries dir; p.chosen <- None; p.marked <- []

let open_file_picker ?(title = "Open a file") ?(dir = "/") ?(filter = fun _ -> true) ?(multi = false) id =
  let dir, chosen =
    if (try Sys.is_directory dir with Sys_error _ -> false) then dir, None
    else if Sys.file_exists dir then parent dir, Some (Filename.basename dir)
    else "/", None in
  let p = { title; filter; dir; listing = []; chosen = None; all = false; multi; marked = [] } in
  go p dir;
  p.chosen <- chosen;
  p.marked <- Option.to_list chosen;
  if not (Hashtbl.mem pickers id) then incr modals;
  Hashtbl.replace pickers id p

let close id =
  if Hashtbl.mem pickers id then (Hashtbl.remove pickers id; decr modals)

let file_picker ui id =
  match Hashtbl.find_opt pickers id with
  | None -> None
  | Some p ->
    in_modal := true;
    Fun.protect ~finally:(fun () -> in_modal := false) (fun () ->
        let ww = width ui and wh = height ui in
        let w = min (ww - 24) 600 and h = min (wh - 24) 440 in
        let x = (ww - w) / 2 and y = (wh - h) / 2 in
        let result = ref None in
        let pick n =
          (* (multi: the files marked, the one clicked among them; else it alone) *)
          let names = if p.multi && List.mem n p.marked then p.marked else [ n ] in
          last_picked := List.map (join p.dir) names;
          result := Some (Picked (join p.dir (List.hd names))) in
        (* the panel, its shadow, its title *)
        Gfx.fill ui.g (x + 5) (y + 5) w h 0x55606A;
        Gfx.fill ui.g x y w h 0xFFFFFF;
        Gfx.rect ui.g x y w h 0x1B3A57;
        Gfx.fill ui.g x y w 28 0x1B3A57;
        ignore (Gfx.label ~bold:true ui.g (x + 10) (y + 6) p.title 0xFFFFFF);
        (* the places, and up *)
        let by = y + 36 in
        List.iteri (fun i (label, dir) ->
            if button ui (x + 10 + i * 78) by 72 label then go p dir)
          [ "Home", Users.home (); "/", "/"; "/tmp", "/tmp" ];
        if button ui (x + 244) by 56 "Up" then go p (parent p.dir);
        if button ui (x + w - 130) by 120 (if p.all then "All files" else "Filtered") then
          p.all <- not p.all;
        (* where: each part of the path goes there *)
        let cy = by + 34 in
        let parts = List.filter (( <> ) "") (String.split_on_char '/' p.dir) in
        let cx = ref (x + 10) in
        let crumb label dir =
          let wd = Gfx.label_width ~bold:true label + 8 in
          let over = hovered ui !cx cy wd 20 in
          if over then Gfx.fill ui.g !cx cy wd 20 0xDCE6EF;
          ignore (Gfx.label ~bold:true ui.g (!cx + 4) (cy + 2) label accent);
          let px, py = ui.press in
          if ui.clicked && over && px >= !cx && px < !cx + wd && py >= cy && py < cy + 20
          then go p dir;
          cx := !cx + wd in
        crumb "/" "/";
        ignore (List.fold_left (fun acc part ->
            let d = join acc part in
            ignore (Gfx.text ui.g !cx (cy + 2) "\xe2\x80\xba" muted);
            cx := !cx + 10;
            crumb part d; d) "/" parts);
        (* the entries *)
        let ly = cy + 28 and lh = h - (cy + 28 - y) - 48 in
        let shown = List.filter (fun e -> e.is_dir || p.all || p.filter e.name) p.listing in
        let files = List.filter_map (fun e -> if e.is_dir then None else Some e.name) shown in
        let shift, ctrl = if p.multi then modifiers ui else (false, false) in
        (* (multi: marked kept in the listing's order) *)
        let mark l = p.marked <- List.filter (fun n -> List.mem n l) files in
        scroll ui (-1000 - id) (x + 10) ly (w - 20) lh (fun top ->
            List.iteri (fun i e ->
                let ry = top + i * 22 in
                let selected = if p.multi then List.mem e.name p.marked else p.chosen = Some e.name in
                let label = if e.is_dir then e.name ^ "/" else e.name in
                if list_item ui (x + 11) ry (w - 34) ~selected label then begin
                  if e.is_dir then go p (join p.dir e.name)
                  else if p.multi && ctrl then begin       (* Ctrl: one more, or one less *)
                    mark (if selected then List.filter (( <> ) e.name) p.marked else e.name :: p.marked);
                    p.chosen <- Some e.name
                  end else if p.multi && shift then begin  (* Shift: from the last chosen to this *)
                    let idx n = let rec f i = function [] -> -1 | x :: r -> if x = n then i else f (i + 1) r in f 0 files in
                    let a = match p.chosen with Some c -> idx c | None -> -1 in
                    let a = if a < 0 then idx e.name else a and b = idx e.name in
                    mark (List.filteri (fun i _ -> i >= min a b && i <= max a b) files)
                  end
                  else if selected && p.chosen = Some e.name then pick e.name   (* a second click *)
                  else (p.chosen <- Some e.name; if p.multi then mark [ e.name ])
                end;
                if not e.is_dir then begin
                  let s = size_text e.size in
                  ignore (Gfx.label ui.g (x + w - 34 - Gfx.label_width s) (ry + 3) s
                            (if selected then 0xFFFFFF else muted))
                end) shown;
            if shown = [] then
              ignore (Gfx.label ui.g (x + 18) (top + 4)
                        (if p.listing = [] then "(empty, or not readable)"
                         else "(nothing here matches: All files shows the rest)") muted);
            22 * List.length shown + 4);
        (* the choice, and the answer *)
        let fy = y + h - 38 in
        let n_marked = List.length p.marked in
        ignore (Gfx.label ~max_w:(w - 260) ui.g (x + 12) (fy + 5)
                  (if p.multi then
                     (match p.marked with
                      | [] -> "Ctrl or Shift and a click: several files"
                      | [ n ] -> join p.dir n
                      | _ -> Printf.sprintf "%d files chosen" n_marked)
                   else match p.chosen with Some n -> join p.dir n | None -> p.dir)
                  (if (p.multi && n_marked = 0) || (not p.multi && p.chosen = None) then muted else foreground));
        let pick_chosen () =
          if p.multi && p.marked <> [] then pick (List.hd p.marked)
          else match p.chosen with Some n -> pick n | None -> () in
        if button ui (x + w - 236) fy 110 "Cancel" then (last_picked := []; result := Some Cancelled);
        if button ui (x + w - 120) fy 110 "Open" then pick_chosen ();
        (* keys: Enter opens, Escape cancels, Backspace goes up; (multi)
           Ctrl+A chooses all the files shown *)
        List.iter (function
            | "\r" | "\n" -> pick_chosen ()
            | "\001" when p.multi -> mark files
            | "\027" -> last_picked := []; result := Some Cancelled
            | "\127" | "\b" -> go p (parent p.dir)
            | _ -> ()) ui.keys;
        (match !result with Some _ -> close id | None -> ());
        !result)

(* ---- a menu, at the pointer ---- *)

type menu = { mx0 : int; my0 : int; labels : string list; opened : int (* the presses then *) }
let menus : (int, menu) Hashtbl.t = Hashtbl.create 2

let open_menu ui id labels =
  if not (Hashtbl.mem menus id) then incr modals;
  Hashtbl.replace menus id { mx0 = ui.mx; my0 = ui.my; labels; opened = ui.presses }

let menu_open id = Hashtbl.mem menus id

(* menus over the program's layers (the owner's, 2026-12-20, mynos-zkyj):
   an open menu, drawn as ever in the window, copied into a layer of its
   own, made when it opens (layers stack as they are made: over the
   others), shown at each frame, dropped when it closes. Off if a layer
   cannot be made (an older displayd) *)
let menus_over_layers = ref false
let menu_layers : (int, Display.layer * (int * int * int * int)) Hashtbl.t = Hashtbl.create 2

let menu_layer_drop id =
  Option.iter (fun (l, _) -> try Display.layer_drop l with _ -> ()) (Hashtbl.find_opt menu_layers id);
  Hashtbl.remove menu_layers id

let menu_layer_sync ui id x y w h =
  let w = min w (width ui - x) and h = min h (height ui - y) in
  (* (the layer's in the window's pixels) *)
  let x, y, w, h =
    if !pct = 100 then (x, y, w, h)
    else let x0 = to_window x and y0 = to_window y in
      (x0, y0, min (to_window (x + w) - x0) (ui.g.Gfx.width - x0), min (to_window (y + h) - y0) (ui.g.Gfx.height - y0)) in
  if !menus_over_layers && w > 0 && h > 0 then begin
    let l = match Hashtbl.find_opt menu_layers id with
      | Some (l, r) when r = (x, y, w, h) -> Some l
      | _ ->
        menu_layer_drop id;
        match Display.layer ~count:1 ui.window ~x ~y ~w ~h ~bw:w ~bh:h with
        | Some l -> Hashtbl.replace menu_layers id (l, (x, y, w, h)); Some l
        | None -> menus_over_layers := false; None
        | exception _ -> menus_over_layers := false; None in
    Option.iter (fun l ->
        Gfx.blit_raw ui.g x y l.Display.layer_buffers.(0) 0 0 w h;
        try Display.layer_show l 0 ~ox:0 ~oy:0 ~w ~h () with _ -> ()) l
  end

let menu ui id =
  match Hashtbl.find_opt menus id with
  | None -> None
  | Some m ->
    in_modal := true;
    Fun.protect ~finally:(fun () -> in_modal := false) (fun () ->
        let row = 22 in
        let height_of l = if l = "-" then 7 else row in
        let w = 24 + List.fold_left (fun n l -> max n (Gfx.label_width l)) 64 m.labels in
        let h = 4 + List.fold_left (fun n l -> n + height_of l) 0 m.labels in
        (* within the window *)
        let x = max 0 (min m.mx0 (width ui - w - 4))
        and y = max 0 (min m.my0 (height ui - h - 4)) in
        Gfx.fill ui.g (x + 3) (y + 3) w h 0x55606A;
        Gfx.fill ui.g x y w h 0xFFFFFF;
        Gfx.rect ui.g x y w h 0x1B3A57;
        let answer = ref None in
        ignore (List.fold_left (fun (i, ry) l ->
            if l = "-" then Gfx.fill ui.g (x + 6) (ry + 3) (w - 12) 1 0xD5DBE1
            else if list_item ui (x + 2) ry (w - 4) ~selected:false l then answer := Some i;
            (i + 1, ry + height_of l)) (0, y + 2) m.labels);
        menu_layer_sync ui id x y (w + 3) (h + 3);
        (* a press elsewhere, the right button again or Escape: closed *)
        let elsewhere = ui.presses <> m.opened && not (hovered ui x y w h) in
        if !answer <> None || elsewhere || List.mem "\027" ui.keys
           || (!right && (ui.mx, ui.my) <> (m.mx0, m.my0)) then begin
          Hashtbl.remove menus id; decr modals; menu_layer_drop id;
          (* the press that closed it is nothing else *)
          ui.clicked <- false; ui.press <- (-1, -1); ui.keys <- []
        end;
        !answer)

(* ---- a menu bar (the owner's, 2026-12-20: the emulators' first) ----
   its menus Gui's own, opened under their titles, with ids of their
   own: - (id * 64 + m + 1), apart from the program's *)

let menu_bar_height = 22

let bar_menu id m = - (id * 64 + m + 1)

let menu_bar_open id =
  Hashtbl.fold (fun k _ found -> found || (k < 0 && (- k - 1) / 64 = id)) menus false

let menu_bar ui id bar =
  let h = menu_bar_height and w = width ui in
  Gfx.fill ui.g 0 0 w h 0xF1F3F5;
  Gfx.fill ui.g 0 (h - 1) w 1 0xD5DBE1;
  let x = ref 4 in
  List.iteri (fun m (title, items) ->
      let mid = bar_menu id m and tw = 16 + Gfx.label_width title in
      let opened = Hashtbl.mem menus mid and over = hovered ui !x 0 tw (h - 1) in
      if opened || over then Gfx.fill ui.g !x 0 tw (h - 1) (if opened then 0x1B3A57 else 0xDDE3E8);
      ignore (Gfx.label ui.g (!x + 8) ((h - Gfx.char_h) / 2) title (if opened then 0xFFFFFF else 0x1B2A38));
      let px, py = ui.press in
      let open_it () =
        incr modals;
        Hashtbl.replace menus mid { mx0 = !x; my0 = h; labels = items; opened = ui.presses } in
      if ui.clicked && over && px >= !x && py >= 0 && px < !x + tw && py < h then begin
        if not opened then open_it ();
        ui.clicked <- false
      end
      (* a sibling's menu open, the pointer over this title: this one
         opens in its place, without a click (as menu bars do) *)
      else if not opened && menu_bar_open id
              && ui.mx >= !x && ui.mx < !x + tw && ui.my >= 0 && ui.my < h - 1 then begin
        List.iteri (fun m' _ ->
            let k = bar_menu id m' in
            if Hashtbl.mem menus k then (Hashtbl.remove menus k; decr modals; menu_layer_drop k)) bar;
        open_it ()
      end;
      x := !x + tw) bar;
  (* the open one, over the rest: its item chosen *)
  let answer = ref None in
  List.iteri (fun m _ -> match menu ui (bar_menu id m) with Some i -> answer := Some (m, i) | None -> ()) bar;
  !answer

(* ---- second windows (the owner's, 2026-12-29: Euterpe's effect chains in
   windows of their own, mynos-dchy.50) ----
   A program in [run] opens one, and draws it at each of its frames with
   [window_frame]: a [ui] of its own (its pointer, keys, fields), a buffer
   of its own, shown as [run ~back] shows the main one (only the rows and
   rectangles that changed: one not changing sends nothing). The main
   loop waits on all of a program's windows (display/1's next_events,
   wait_all above, around the program's own next_event): an event of a
   second window is kept for it and the main frame runs. A
   displayd without next_events: the second windows looked at between
   the main one's waits, every 50 ms while one is open. *)

let open_window ?(title = "") ?resizable w h =
  let window = Display.window ~title (to_window w) (to_window h) in
  (match resizable with
   | Some (mw, mh) -> (try Display.set_resizable window (to_window mw) (to_window mh) with Ipc.Remote_error _ -> ())
   | None -> ());
  let g = Gfx.create (to_window w) (to_window h) in
  scaled g;
  let sui = { window; g; mx = -1; my = -1; buttons = 0; clicked = false; press = (-1, -1); presses = 0;
              clicks = 0; keys = []; focused = true; tick = false; field = -1; wheel = 0; released = []; held = [];
              pointer = Display.Arrow } in
  let s = { sui; q = []; slast = ref None; alive = true; sright = false; spointer = Display.Arrow; closing = false } in
  subs := s :: List.filter (fun s -> s.alive) !subs;
  s

let window_open s = s.alive

let close_window s =
  if s.alive then begin
    s.alive <- false;
    subs := List.filter (fun x -> x != s) !subs;
    try Display.destroy s.sui.window with Ipc.Remote_error _ | Mynos.Error _ -> ()
  end

let raise_sub s = try Display.raise_window ~focus:true s.sui.window with Ipc.Remote_error _ | Mynos.Error _ -> ()

(* its kept events into its ui (as run's loop does the main one's) *)
let sub_events s =
  let ui = s.sui in
  List.iter (function
      | Display.Mouse { x; y; buttons } ->
        let x = of_window x and y = of_window y in
        if buttons land 1 <> 0 && ui.buttons land 1 = 0 then begin
          let now = Mynos.uptime () and (lx, ly) = ui.press in
          ui.clicks <- (if now -. !last_press_time < 0.4 && abs (x - lx) < 5 && abs (y - ly) < 5 then ui.clicks + 1 else 1);
          last_press_time := now;
          ui.press <- (x, y); ui.presses <- ui.presses + 1
        end;
        if buttons land 1 = 0 && ui.buttons land 1 <> 0 then ui.clicked <- true;
        if buttons land 2 <> 0 && ui.buttons land 2 = 0 then s.sright <- true;
        ui.mx <- x; ui.my <- y; ui.buttons <- buttons
      | Display.Key k -> ui.keys <- ui.keys @ [ k ]; if not (List.mem k ui.held) then ui.held <- ui.held @ [ k ]
      | Display.Key_up k -> ui.released <- ui.released @ [ k ]; ui.held <- List.filter (( <> ) k) ui.held
      | Display.Focus f -> ui.focused <- f; if not f then (ui.released <- ui.held; ui.held <- [])
      | Display.Wheel n -> ui.wheel <- ui.wheel + n
      | Display.Close -> s.closing <- true
      | Display.Resize (nw, nh) ->
        (match Display.resize ui.window nw nh with
         | win -> ui.window <- win; ui.g <- Gfx.create nw nh; scaled ui.g; s.slast := None
         | exception (Ipc.Remote_error _ | Mynos.Error _) -> ())
      | Display.Tick | Display.Scan _ | Display.Animation_ended _ | Display.Moved _ -> ())
    s.q;
  s.q <- []

(* a second window's frame: [draw] given its ui (Gui's widgets on it as on
   the main one's), then what changed shown. False once the user has
   closed it (its close box: the program closes it, or keeps it open) *)
let window_frame s draw =
  if not s.alive then false
  else begin
    sub_events s;
    let ui = s.sui in
    if !pct <> 100 then scaled ui.g;
    Gfx.fill_raw ui.g 0 0 ui.g.Gfx.width ui.g.Gfx.height background;
    ui.pointer <- Display.Arrow;
    (* (the main frame's selection, right press and promise kept aside) *)
    (* (and the hook that draws into the main window's pixels: another
       domain's, Ariadne's videos) *)
    let main_pieces = !pieces and main_right = !right and main_unchanged = !unchanged
    and main_whole = !whole and main_entries = !frame_entries and main_hook = !present_hook in
    pieces := []; right := s.sright; unchanged := None; whole := false; frame_entries := [];
    present_hook := (fun _ -> ());
    Fun.protect ~finally:(fun () ->
        pieces := main_pieces; right := main_right; unchanged := main_unchanged; whole := main_whole;
        frame_entries := main_entries; present_hook := main_hook) (fun () ->
        draw ui;
        finish_selection ui !pieces;
        (try ignore (present ui.window ui.g s.slast) with Ipc.Remote_error _ | Mynos.Error _ -> ()));
    if ui.pointer <> s.spointer then begin
      s.spointer <- ui.pointer;
      try Display.set_pointer ui.window ui.pointer with Ipc.Remote_error _ | Mynos.Error _ -> ()
    end;
    (* (a click or a key may have changed what was drawn before it: once more) *)
    if ui.clicked || ui.keys <> [] || s.sright then again := true;
    ui.clicked <- false; ui.keys <- []; ui.wheel <- 0; ui.released <- []; ui.tick <- false; s.sright <- false;
    let closed = s.closing in
    s.closing <- false;
    not closed
  end
