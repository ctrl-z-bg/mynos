(* vt: the Terminal window's terminal (mynos-17kh): a VT100, with what
   xterm added that its terminfo entry, xterm-256color, says a terminal has
   (TERM, as the Terminal sets it). No window here: gui/terminal.ml draws
   the grid and passes on the keys; tests/vt runs it on the host, against
   another emulator.

   What it does, by the bytes a program writes:
   - C0: BEL, BS, HT, LF, VT, FF (as LF), CR, SO, SI (the character sets),
     CAN and SUB (a sequence given up), ESC; anywhere, inside a sequence too.
   - ESC: 7 and 8 (the cursor saved, with its rendition, character sets,
     wrap and origin modes), D (index), E (next line), M (reverse index),
     H (a tab stop), c (all reset), = and > (the keypad), ( ) * + and a
     set (B ASCII, 0 the line drawing, A the UK's), # 8 (the screen of E's).
   - CSI: the cursor (A B C D E F G H f a d e ` I Z), erasing (J K X),
     inserting and deleting (@ P L M), scrolling (S T), the scrolling region
     (r), tab stops (g), repeating (b), the rendition (m: bold, dim, italic,
     underline, blink, reverse, invisible, crossed out; 8 colours and their
     bright ones, 256, and 24-bit ones), modes (h l: insert, LF as CR LF;
     ? : cursor keys, reverse screen, origin, wrap, the cursor shown, the
     alternate screen 47 1047 1048 1049, the mouse 1000 1002 1003 1006,
     bracketed paste 2004), the device's state and kind (n c, answered),
     the soft reset (! p), the cursor saved (s u).
   - OSC 0 and 2: the window's title. Other strings (OSC, DCS, APC, PM,
     SOS) up to BEL or ST, ignored. *)

(* ---- cells ---- *)

(* a colour: -1 the default, 0-255 the palette, 0x1000000 + RGB *)
let rgb r g b = 0x1000000 lor (r lsl 16) lor (g lsl 8) lor b

let bold = 1 and dim = 2 and italic = 4 and underline = 8 and blink = 16
and reverse = 32 and invisible = 64 and crossed = 128

type cell = { mutable c : string; mutable fg : int; mutable bg : int; mutable attrs : int }

let blank () = { c = " "; fg = -1; bg = -1; attrs = 0 }
let copy_cell d s = d.c <- s.c; d.fg <- s.fg; d.bg <- s.bg; d.attrs <- s.attrs

(* ---- the state ---- *)

let cols = ref 80
let rows = ref 25
let screen = ref (Array.init !rows (fun _ -> Array.init !cols (fun _ -> blank ())))
let dirty = ref (Array.make !rows true)
let all_dirty = ref true
let row = ref 0 and col = ref 0 and wrap_pending = ref false

(* the pen: what the next character is drawn with *)
let cur_fg = ref (-1) and cur_bg = ref (-1) and cur_attrs = ref 0

(* the scrolling region, its first and last lines *)
let top = ref 0 and bottom = ref (!rows - 1)

(* modes *)
let insert_mode = ref false
let newline_mode = ref false          (* LNM: LF goes to the line's start too *)
(* the tty's output processing (termios's ONLCR): LF written as CR LF.
   MyNOS has no tty between a program and its terminal, and its C library
   tells programs that ONLCR is on (tcgetattr): the Terminal sets it, as a
   tty would do it. Not a VT100's: off in tests/vt *)
let onlcr = ref false
let origin_mode = ref false
let autowrap = ref true
let cursor_on = ref true
let app_cursor = ref false            (* DECCKM: the arrows send ESC O x *)
let app_keypad = ref false
let reverse_screen = ref false
let bracketed_paste = ref false
let mouse_mode = ref 0                (* 0, 1000 clicks, 1002 and drags, 1003 and moves *)
let mouse_sgr = ref false             (* 1006: ESC [ < b ; x ; y M/m *)

(* character sets: G0 to G3 ('B' ASCII, '0' the line drawing, 'A' the
   UK's); SO and SI choose G1 or G0 *)
let charsets = [| 'B'; 'B'; 'B'; 'B' |]
let shifted = ref false

let tabs = ref (Array.init !cols (fun c -> c > 0 && c mod 8 = 0))
let last_char = ref " "               (* for REP *)

type saved = { s_row : int; s_col : int; s_fg : int; s_bg : int; s_attrs : int;
               s_charsets : char array; s_shifted : bool; s_origin : bool; s_wrap : bool;
               s_autowrap : bool }
let saved = ref None

(* what the terminal answers (DSR, DA): to the program's input *)
let reply : (string -> unit) ref = ref (fun _ -> ())
let set_title : (string -> unit) ref = ref (fun _ -> ())
(* the window's own colours, 0xRRGGBB, foreground and background: told to
   a program that asks (OSC 10 and 11 with ?, as xterm: GNU Emacs picks
   its colours for a dark background so) *)
let colours = ref (0xD8DEE4, 0x0F1419)

(* the alternate screen: the main one kept meanwhile, with its cursor *)
let alternate : (cell array array * int * int) option ref = ref None

let mark r = if r >= 0 && r < !rows then !dirty.(r) <- true

let clear_cell x = x.c <- " "; x.fg <- -1; x.bg <- !cur_bg; x.attrs <- 0

let erase r c0 c1 =
  for c = max 0 c0 to min !cols c1 - 1 do clear_cell !screen.(r).(c) done;
  mark r

(* ---- scrollback: the lines scrolled off the top of the main screen ---- *)

let history_max = 1000
let history : cell array array = Array.make history_max [||]
let hist_len = ref 0 and hist_next = ref 0
let view = ref 0                       (* lines looked back; 0: the screen *)
let scrolled = ref 0                   (* lines gone to the scrollback so far *)

let push_history r =
  incr scrolled;
  history.(!hist_next) <- Array.map (fun x -> { x with c = x.c }) !screen.(r);
  hist_next := (!hist_next + 1) mod history_max;
  if !hist_len < history_max then incr hist_len;
  (* looking back: the same lines stay in view *)
  if !view > 0 then (view := min !hist_len (!view + 1); all_dirty := true)

(* the k-th line above the screen (1: the last scrolled off) *)
let history_line k = history.((!hist_next - k + history_max) mod history_max)

let set_view v =
  let v = max 0 (min !hist_len v) in
  if v <> !view then (view := v; all_dirty := true)

(* ---- the selection, with the mouse: lines by number (the first ever
   is 0; the screen's top is !scrolled), so that it stays on its text
   while the screen scrolls; a column is a boundary between cells ---- *)

let line_of id =
  let k = id - !scrolled in
  if k >= 0 && k < !rows then !screen.(k)
  else if k < 0 && - k <= !hist_len then history_line (- k)
  else [||]

let sel_a : (int * int) option ref = ref None   (* where the drag began *)
let sel_b = ref (0, 0)                           (* where it is *)
let sel_shown = ref false

let sel_range () =
  match !sel_a with
  | Some a when !sel_shown -> Some (if compare a !sel_b <= 0 then (a, !sel_b) else (!sel_b, a))
  | _ -> None

let is_selected id c =
  match sel_range () with
  | Some (p1, p2) -> compare (id, c) p1 >= 0 && compare (id, c) p2 < 0
  | None -> false

let selection_text () =
  match sel_range () with
  | None -> ""
  | Some ((i1, c1), (i2, c2)) ->
    String.concat "\n" (List.init (i2 - i1 + 1) (fun k ->
        let id = i1 + k in
        let line = line_of id in
        let a = if id = i1 then c1 else 0 and b = if id = i2 then c2 else Array.length line in
        let b = min b (Array.length line) in
        let s = String.concat "" (List.init (max 0 (b - a)) (fun j -> line.(a + j).c)) in
        let n = ref (String.length s) in
        while !n > 0 && s.[!n - 1] = ' ' do decr n done;
        String.sub s 0 !n))

(* ---- moving lines ---- *)

(* lines from..bottom move up by n (the region's top: to the scrollback,
   on the main screen) *)
let scroll_up from n =
  let n = min n (!bottom - from + 1) in
  if n > 0 then begin
    if from = 0 && !alternate = None then
      for r = 0 to n - 1 do push_history r done;
    for r = from to !bottom do
      if r + n <= !bottom then Array.iteri (fun c x -> copy_cell x !screen.(r + n).(c)) !screen.(r)
      else erase r 0 !cols;
      mark r
    done
  end

(* lines from..bottom move down by n *)
let scroll_down from n =
  let n = min n (!bottom - from + 1) in
  for r = !bottom downto from do
    if r - n >= from then Array.iteri (fun c x -> copy_cell x !screen.(r - n).(c)) !screen.(r)
    else erase r 0 !cols;
    mark r
  done

(* down a line: at the region's bottom, the region scrolls *)
let index () =
  if !row = !bottom then scroll_up !top 1
  else if !row < !rows - 1 then incr row

let reverse_index () =
  if !row = !top then scroll_down !top 1
  else if !row > 0 then decr row

let newline () = col := 0; wrap_pending := false; index ()

(* ---- the cursor ---- *)

let clamp () =
  row := max 0 (min (!rows - 1) !row);
  col := max 0 (min (!cols - 1) !col)

(* the cursor at a line of the screen, or of the region in origin mode *)
let goto r c =
  wrap_pending := false;
  if !origin_mode then row := max !top (min !bottom (!top + r))
  else row := r;
  col := c;
  clamp ()

let home () = goto 0 0

(* ---- characters ---- *)

(* the DEC special graphics (line drawing), for 0x5F-0x7E *)
let graphics = [|
  " "; "\xe2\x97\x86"; "\xe2\x96\x92"; "\xe2\x90\x89"; "\xe2\x90\x8c"; "\xe2\x90\x8d"; "\xe2\x90\x8a";
  "\xc2\xb0"; "\xc2\xb1"; "\xe2\x90\xa4"; "\xe2\x90\x8b"; "\xe2\x94\x98"; "\xe2\x94\x90"; "\xe2\x94\x8c";
  "\xe2\x94\x94"; "\xe2\x94\xbc"; "\xe2\x8e\xba"; "\xe2\x8e\xbb"; "\xe2\x94\x80"; "\xe2\x8e\xbc";
  "\xe2\x8e\xbd"; "\xe2\x94\x9c"; "\xe2\x94\xa4"; "\xe2\x94\xb4"; "\xe2\x94\xac"; "\xe2\x94\x82";
  "\xe2\x89\xa4"; "\xe2\x89\xa5"; "\xcf\x80"; "\xe2\x89\xa0"; "\xc2\xa3"; "\xc2\xb7" |]

let translate s =
  if String.length s <> 1 then s
  else
    match charsets.(if !shifted then 1 else 0), s.[0] with
    | '0', ch when ch >= '\x5F' && ch <= '\x7E' -> graphics.(Char.code ch - 0x5F)
    | 'A', '#' -> "\xc2\xa3"
    | _ -> s

let put s =
  let s = translate s in
  if !wrap_pending && !autowrap then newline ();
  let line = !screen.(!row) in
  if !insert_mode then
    for c = !cols - 1 downto !col + 1 do copy_cell line.(c) line.(c - 1) done;
  let x = line.(!col) in
  x.c <- s; x.fg <- !cur_fg; x.bg <- !cur_bg; x.attrs <- !cur_attrs;
  last_char := s;
  mark !row;
  if !col = !cols - 1 then wrap_pending := !autowrap else incr col

let tab n =
  for _ = 1 to n do
    let c = ref (!col + 1) in
    while !c < !cols - 1 && not !tabs.(!c) do incr c done;
    col := min (!cols - 1) !c
  done

let back_tab n =
  for _ = 1 to n do
    let c = ref (!col - 1) in
    while !c > 0 && not !tabs.(!c) do decr c done;
    col := max 0 !c
  done

(* ---- resets ---- *)

let save_cursor () =
  saved := Some { s_row = !row; s_col = !col; s_fg = !cur_fg; s_bg = !cur_bg; s_attrs = !cur_attrs;
                  s_charsets = Array.copy charsets; s_shifted = !shifted; s_origin = !origin_mode;
                  s_wrap = !wrap_pending; s_autowrap = !autowrap }

let restore_cursor () =
  match !saved with
  | Some s ->
    row := s.s_row; col := s.s_col; cur_fg := s.s_fg; cur_bg := s.s_bg; cur_attrs := s.s_attrs;
    Array.blit s.s_charsets 0 charsets 0 4; shifted := s.s_shifted; origin_mode := s.s_origin;
    autowrap := s.s_autowrap; clamp (); wrap_pending := s.s_wrap
  | None ->
    (* none saved: the home, the defaults *)
    row := 0; col := 0; cur_fg := -1; cur_bg := -1; cur_attrs := 0; origin_mode := false;
    Array.fill charsets 0 4 'B'; shifted := false; wrap_pending := false

let default_tabs () = tabs := Array.init !cols (fun c -> c > 0 && c mod 8 = 0)

(* DECSTR, CSI ! p *)
let soft_reset () =
  insert_mode := false; origin_mode := false; autowrap := true; cursor_on := true;
  app_cursor := false; app_keypad := false;
  top := 0; bottom := !rows - 1;
  cur_fg := -1; cur_bg := -1; cur_attrs := 0;
  Array.fill charsets 0 4 'B'; shifted := false;
  saved := None; wrap_pending := false

(* RIS, ESC c *)
let full_reset () =
  soft_reset ();
  newline_mode := false; reverse_screen := false; bracketed_paste := false;
  mouse_mode := 0; mouse_sgr := false;
  if !alternate <> None then alternate := None;
  for r = 0 to !rows - 1 do erase r 0 !cols done;
  default_tabs ();
  row := 0; col := 0;
  all_dirty := true

(* ---- the alternate screen ---- *)

let set_alternate on =
  match on, !alternate with
  | true, None ->
    alternate := Some (Array.map (Array.map (fun x -> { x with c = x.c })) !screen, !row, !col);
    for r = 0 to !rows - 1 do erase r 0 !cols done
  | false, Some (s, r, c) ->
    (* saved at another size, maybe: what fits *)
    for r = 0 to !rows - 1 do erase r 0 !cols done;
    Array.iteri (fun i line ->
        if i < !rows then
          Array.iteri (fun j x -> if j < !cols then copy_cell !screen.(i).(j) x) line) s;
    Array.fill !dirty 0 !rows true;
    row := r; col := c; clamp (); alternate := None
  | _ -> ()

(* a new size of the grid (the window resized). Lines that no longer fit
   above the cursor go to the scrollback, so that the cursor's line stays
   in view; a line keeps the cells that fit *)
let resize nc nr =
  let nc = max 20 nc and nr = max 5 nr in
  if nc <> !cols || nr <> !rows then begin
    let shift = max 0 (!row + 1 - nr) in
    if !alternate = None then for r = 0 to shift - 1 do push_history r done;
    let old = !screen and oldr = !rows and oldc = !cols in
    screen := Array.init nr (fun r ->
        Array.init nc (fun c ->
            let o = r + shift in
            if o < oldr && c < oldc then { (old.(o).(c)) with c = old.(o).(c).c } else blank ()));
    let oldtabs = !tabs in
    tabs := Array.init nc (fun c -> if c < oldc then oldtabs.(c) else c mod 8 = 0);
    rows := nr; cols := nc;
    dirty := Array.make nr true;
    row := !row - shift;
    top := 0; bottom := nr - 1;
    wrap_pending := false;
    clamp ();
    all_dirty := true
  end

(* ---- the rendition ---- *)

(* 38 and 48: ;5;n or ;2;r;g;b; what follows them *)
let extended_colour = function
  | 5 :: n :: rest -> (if n >= 0 && n < 256 then Some n else None), rest
  | 2 :: r :: g :: b :: rest -> Some (rgb (r land 255) (g land 255) (b land 255)), rest
  | rest -> None, rest

let sgr params =
  let rec go = function
    | [] -> ()
    | 38 :: rest -> let c, rest = extended_colour rest in Option.iter (( := ) cur_fg) c; go rest
    | 48 :: rest -> let c, rest = extended_colour rest in Option.iter (( := ) cur_bg) c; go rest
    | p :: rest ->
      let on a = cur_attrs := !cur_attrs lor a and off a = cur_attrs := !cur_attrs land lnot a in
      (match p with
       | 0 -> cur_fg := -1; cur_bg := -1; cur_attrs := 0
       | 1 -> on bold | 2 -> on dim | 3 -> on italic | 4 | 21 -> on underline
       | 5 | 6 -> on blink | 7 -> on reverse | 8 -> on invisible | 9 -> on crossed
       | 22 -> off (bold lor dim) | 23 -> off italic | 24 -> off underline | 25 -> off blink
       | 27 -> off reverse | 28 -> off invisible | 29 -> off crossed
       | p when p >= 30 && p <= 37 -> cur_fg := p - 30
       | 39 -> cur_fg := -1
       | p when p >= 40 && p <= 47 -> cur_bg := p - 40
       | 49 -> cur_bg := -1
       | p when p >= 90 && p <= 97 -> cur_fg := p - 90 + 8
       | p when p >= 100 && p <= 107 -> cur_bg := p - 100 + 8
       | _ -> ());
      go rest in
  go (if params = [] then [ 0 ] else params)

(* ---- control sequences ---- *)

(* modes, set or reset; private: CSI ? ... *)
let set_mode priv on v =
  if not priv then
    (match v with 4 -> insert_mode := on | 20 -> newline_mode := on | _ -> ())
  else
    match v with
    | 1 -> app_cursor := on
    | 5 -> if !reverse_screen <> on then (reverse_screen := on; all_dirty := true)
    | 6 -> origin_mode := on; home ()
    | 7 -> autowrap := on; if not on then wrap_pending := false
    | 25 -> cursor_on := on
    | 47 | 1047 ->
      if on then set_alternate true
      else (if !alternate <> None then (for r = 0 to !rows - 1 do erase r 0 !cols done); set_alternate false)
    | 1048 -> if on then save_cursor () else restore_cursor ()
    | 1049 ->
      if on then (save_cursor (); set_alternate true)
      else (set_alternate false; restore_cursor ())
    | 9 | 1000 | 1002 | 1003 -> mouse_mode := if on then (if v = 9 then 1000 else v) else 0
    | 1006 -> mouse_sgr := on
    | 2004 -> bracketed_paste := on
    | _ -> ()

let csi marker inter params final =
  let p i d = match List.nth_opt params i with Some v when v > 0 -> v | _ -> d in
  let n = p 0 1 in
  let priv = marker = '?' in
  (match marker, inter, final with
   | '?', "", ('h' | 'l') -> List.iter (set_mode true (final = 'h')) params
   | '\000', "", ('h' | 'l') -> List.iter (set_mode false (final = 'h')) params
   | '\000', "!", 'p' -> soft_reset ()
   (* xterm's answer, a recent one's (41: a VT420; version 279): what
      xterm-256color is; GNU Emacs then asks the colours (OSC 11) *)
   | '>', "", 'c' -> !reply "\027[>41;279;0c"
   | '\000', "", 'c' -> if p 0 0 = 0 then !reply "\027[?1;2c"   (* a VT100 with AVO *)
   | '\000', "", 'n' ->
     (match p 0 0 with
      | 5 -> !reply "\027[0n"
      | 6 ->
        let r = if !origin_mode then !row - !top else !row in
        !reply (Printf.sprintf "\027[%d;%dR" (r + 1) (!col + 1))
      | _ -> ())
   | _ when priv || marker <> '\000' || inter <> "" -> ()     (* not ours: ignored *)
   | _ ->
     (* the cursor's moves leave the wrap pending behind *)
     (match final with
      | 'A' ->
        let limit = if !row >= !top then !top else 0 in
        row := max limit (!row - n); wrap_pending := false
      | 'B' | 'e' ->
        let limit = if !row <= !bottom then !bottom else !rows - 1 in
        row := min limit (!row + n); wrap_pending := false
      | 'C' | 'a' -> col := min (!cols - 1) (!col + n); wrap_pending := false
      | 'D' -> col := max 0 (!col - n); wrap_pending := false
      | 'E' ->
        let limit = if !row <= !bottom then !bottom else !rows - 1 in
        row := min limit (!row + n); col := 0; wrap_pending := false
      | 'F' ->
        let limit = if !row >= !top then !top else 0 in
        row := max limit (!row - n); col := 0; wrap_pending := false
      | 'G' | '`' -> col := min (!cols - 1) (n - 1); wrap_pending := false
      | 'd' -> goto (n - 1) !col
      | 'H' | 'f' -> goto (p 0 1 - 1) (p 1 1 - 1)
      | 'I' -> tab n; wrap_pending := false
      | 'Z' -> back_tab n; wrap_pending := false
      | 'J' ->
        (match p 0 0 with
         | 0 -> erase !row !col !cols; for r = !row + 1 to !rows - 1 do erase r 0 !cols done
         | 1 -> for r = 0 to !row - 1 do erase r 0 !cols done; erase !row 0 (!col + 1)
         | 2 -> for r = 0 to !rows - 1 do erase r 0 !cols done
         | _ -> ())
      | 'K' ->
        (match p 0 0 with
         | 0 -> erase !row !col !cols
         | 1 -> erase !row 0 (!col + 1)
         | 2 -> erase !row 0 !cols
         | _ -> ())
      | 'X' -> erase !row !col (!col + n)
      | 'L' -> if !row >= !top && !row <= !bottom then (scroll_down !row n; col := 0)
      | 'M' -> if !row >= !top && !row <= !bottom then (scroll_up !row n; col := 0)
      | 'P' ->
        let line = !screen.(!row) in
        for c = !col to !cols - 1 do
          if c + n < !cols then copy_cell line.(c) line.(c + n) else clear_cell line.(c)
        done;
        mark !row; wrap_pending := false
      | '@' ->
        let line = !screen.(!row) in
        for c = !cols - 1 downto !col do
          if c - n >= !col then copy_cell line.(c) line.(c - n) else clear_cell line.(c)
        done;
        mark !row; wrap_pending := false
      | 'S' -> scroll_up !top n
      | 'T' -> if List.length params <= 1 then scroll_down !top n
      | 'b' -> for _ = 1 to min n 65535 do put !last_char done
      | 'g' ->
        (match p 0 0 with
         | 0 -> !tabs.(!col) <- false
         | 3 -> Array.fill !tabs 0 !cols false
         | _ -> ())
      | 'r' ->
        let t = p 0 1 - 1 and b = min (!rows - 1) (p 1 !rows - 1) in
        if t < b then (top := t; bottom := b; home ())
      | 'm' -> sgr params
      | 's' -> save_cursor ()
      | 'u' -> restore_cursor ()
      | _ -> ()));
  clamp ()

(* ---- the parser ---- *)

type state =
  | Text
  | Esc of string                      (* its intermediates so far *)
  | Csi of char * Buffer.t * Buffer.t  (* marker, parameters, intermediates *)
  | Osc of Buffer.t * bool             (* the string, ESC seen *)
  | Ignored of bool                    (* DCS, APC, PM, SOS: ESC seen *)

let state = ref Text
let utf8 = Buffer.create 4
let utf8_left = ref 0

(* C0, wherever they come *)
let control b =
  match b with
  | '\007' -> ()
  | '\b' -> if !col > 0 then decr col; wrap_pending := false
  | '\t' -> tab 1
  | '\n' | '\011' | '\012' ->
    if !newline_mode || (!onlcr && b = '\n') then col := 0;
    wrap_pending := false; index ()
  | '\r' -> col := 0; wrap_pending := false
  | '\014' -> shifted := true
  | '\015' -> shifted := false
  | _ -> ()

let osc s =
  let rgb c =                           (* xterm's form: 16 bits a channel *)
    let h v = Printf.sprintf "%02x%02x" v v in
    "rgb:" ^ h (c lsr 16) ^ "/" ^ h ((c lsr 8) land 0xFF) ^ "/" ^ h (c land 0xFF) in
  match String.index_opt s ';' with
  | Some i when (String.sub s 0 i = "0" || String.sub s 0 i = "2") ->
    !set_title (String.sub s (i + 1) (String.length s - i - 1))
  | _ when s = "10;?" -> !reply ("\027]10;" ^ rgb (fst !colours) ^ "\027\\")
  | _ when s = "11;?" -> !reply ("\027]11;" ^ rgb (snd !colours) ^ "\027\\")
  | _ -> ()

let esc inter b =
  match inter, b with
  | "", '7' -> save_cursor ()
  | "", '8' -> restore_cursor ()
  | "", 'D' -> wrap_pending := false; index ()
  | "", 'E' -> newline ()
  | "", 'M' -> wrap_pending := false; reverse_index ()
  | "", 'H' -> !tabs.(!col) <- true
  | "", 'c' -> full_reset ()
  | "", '=' -> app_keypad := true
  | "", '>' -> app_keypad := false
  | "#", '8' ->
    (* DECALN: the screen full of E's, to align it *)
    top := 0; bottom := !rows - 1;
    Array.iteri (fun r line -> Array.iter (fun x -> x.c <- "E"; x.fg <- -1; x.bg <- -1; x.attrs <- 0) line;
                  mark r) !screen;
    home ()
  | ("(" | ")" | "*" | "+"), set ->
    charsets.(match inter with "(" -> 0 | ")" -> 1 | "*" -> 2 | _ -> 3) <- set
  | _ -> ()

let output_byte b =
  let c = Char.code b in
  match !state with
  | Osc (buf, esc_seen) ->
    if b = '\007' || (esc_seen && b = '\\') then (state := Text; osc (Buffer.contents buf))
    else if b = '\x18' || b = '\x1A' then state := Text
    else if b = '\027' then state := Osc (buf, true)
    else (Buffer.add_char buf b; state := Osc (buf, false))
  | Ignored esc_seen ->
    if b = '\007' || b = '\x18' || b = '\x1A' || (esc_seen && b = '\\') then state := Text
    else state := Ignored (b = '\027')
  | _ when b = '\x18' || b = '\x1A' -> state := Text       (* CAN, SUB: given up *)
  | (Esc _ | Csi _) when b = '\027' -> state := Esc ""
  | (Esc _ | Csi _) when c < 0x20 -> control b              (* C0 inside: done, and on *)
  | Esc inter ->
    if c >= 0x20 && c <= 0x2F then state := Esc (inter ^ String.make 1 b)
    else begin
      state := Text;
      match inter, b with
      | "", '[' -> state := Csi ('\000', Buffer.create 8, Buffer.create 2)
      | "", ']' -> state := Osc (Buffer.create 16, false)
      | "", ('P' | '_' | '^' | 'X') -> state := Ignored false
      | _ -> esc inter b
    end
  | Csi (marker, params, inter) ->
    (match b with
     | '0' .. '9' | ';' | ':' when Buffer.length inter = 0 ->
       Buffer.add_char params (if b = ':' then ';' else b)
     | '<' .. '?' when Buffer.length params = 0 && marker = '\000' -> state := Csi (b, params, inter)
     | '\x20' .. '\x2F' -> Buffer.add_char inter b
     | '\x40' .. '\x7E' ->
       state := Text;
       let ps = if Buffer.length params = 0 then []
         else List.map (fun s -> Option.value (int_of_string_opt s) ~default:0)
             (String.split_on_char ';' (Buffer.contents params)) in
       csi marker (Buffer.contents inter) ps b
     | _ -> state := Text)                                  (* malformed: given up *)
  | Text ->
    if !utf8_left > 0 && c land 0xC0 = 0x80 then begin
      Buffer.add_char utf8 b; decr utf8_left;
      if !utf8_left = 0 then put (Buffer.contents utf8)
    end else begin
      if !utf8_left > 0 then (utf8_left := 0; put "\xef\xbf\xbd");
      if b = '\027' then state := Esc ""
      else if c < 0x20 then control b
      else if c = 0x7F then ()
      else if c >= 0xC0 && c < 0xF8 then begin
        Buffer.clear utf8; Buffer.add_char utf8 b;
        utf8_left := if c >= 0xF0 then 3 else if c >= 0xE0 then 2 else 1
      end else if c >= 0x80 then put "\xef\xbf\xbd"
      else put (String.make 1 b)
    end

let output s = String.iter output_byte s

(* ---- keys and the mouse, as the program asked for them ---- *)

(* a key as the display gives it (ESC [ x for the cursor keys), as this
   terminal's modes send it *)
let key k =
  (* the console's F1 to F4 (ESC [ 11..14 ~, with Shift ;2), as
     xterm-256color has them: ESC O P..S, ESC [ 1 ; 2 P..S *)
  let k = match k with
    | "\027[11~" -> "\027OP" | "\027[12~" -> "\027OQ" | "\027[13~" -> "\027OR" | "\027[14~" -> "\027OS"
    | "\027[11;2~" -> "\027[1;2P" | "\027[12;2~" -> "\027[1;2Q"
    | "\027[13;2~" -> "\027[1;2R" | "\027[14;2~" -> "\027[1;2S"
    | k -> k in
  if !app_cursor then
    match k with
    | "\027[A" -> "\027OA" | "\027[B" -> "\027OB" | "\027[C" -> "\027OC" | "\027[D" -> "\027OD"
    | "\027[H" -> "\027OH" | "\027[F" -> "\027OF"
    | k -> k
  else k

(* text pasted: bracketed, if the program asked *)
let paste s = if !bracketed_paste then "\027[200~" ^ s ^ "\027[201~" else s

(* the mouse, for a program that asked (mouse_mode): button 0 left, 1
   middle, 2 right, 3 released; 64, 65 the wheel; 32 added: moving. The
   cell, from 0. None: not to be told *)
let mouse_report ~button ~release ~motion r c =
  let wanted = match !mouse_mode with
    | 1000 -> not motion
    | 1002 -> not motion || button <> 3
    | 1003 -> true
    | _ -> false in
  if not wanted then None
  else
    let b = button + (if motion then 32 else 0) in
    if !mouse_sgr then
      Some (Printf.sprintf "\027[<%d;%d;%d%c" b (c + 1) (r + 1) (if release then 'm' else 'M'))
    else
      let b = if release then 3 else b in
      if c + 33 > 255 || r + 33 > 255 then None
      else Some (Printf.sprintf "\027[M%c%c%c" (Char.chr (32 + b)) (Char.chr (33 + c)) (Char.chr (33 + r)))
