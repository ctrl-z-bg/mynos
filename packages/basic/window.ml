(* MyNOS BASIC in a window (doc/decisions/basic.md, "The look"): the
   screen (screen.ml) at an integer scale with its border, the cursor
   that blinks, the screen editor of the C64 (move onto a line, change
   it, Enter), Esc, and the machine's statements (CLS, COLOR, PSET...).

   Keys at Ready.: the arrows move over the whole screen; a character
   is written over the one under the cursor; Backspace deletes the one
   before it and Delete the one under it, the rest of the line moving
   left; Insert turns the MSX's insert mode on and off (the cursor its
   cell's lower half; a character typed pushes the rest of the line
   right; Enter and the arrows turn it off); Home goes to the top left,
   Ctrl-L clears the screen; Enter gives the logical line under the
   cursor (all its rows) to BASIC. *)

let border_x = 32
let border_y = 24
let full_w = Screen.width + 2 * border_x      (* 320 *)
let full_h = Screen.height + 2 * border_y     (* 240 *)

type t = {
  mutable win : Display.window;
  screen : Screen.t;
  mutable canvas : Gfx.t;                     (* the screen at the scale *)
  mutable scale : int;
  mutable ox : int;                           (* where the picture is in the window *)
  mutable oy : int;
  keys : string Queue.t;                      (* typed while a program runs: INKEY$ *)
  mutable last_render : float;
  mutable cursor_on : bool;                   (* the editor shows it *)
  mutable insert : bool;                      (* Insert: the MSX's insert mode *)
  mutable full : bool;                        (* everything to draw again *)
  mutable sound : Sound_play.t option;
}

exception Closed

let colour w c = w.screen.Screen.palette.Screen.colours.(c land 15)

let layout w =
  let ww = w.win.Display.pixels.Gfx.width and wh = w.win.Display.pixels.Gfx.height in
  let scale = max 1 (min (ww / full_w) (wh / full_h)) in
  if scale <> w.scale || w.canvas.Gfx.width <> Screen.width * scale then begin
    w.scale <- scale;
    w.canvas <- Gfx.create (Screen.width * scale) (Screen.height * scale);
    Screen.mark_all w.screen
  end;
  w.ox <- (ww - Screen.width * scale) / 2;
  w.oy <- (wh - Screen.height * scale) / 2;
  w.full <- true

(* the cells that changed, from the screen's pixels to the canvas *)
let draw_cells w =
  let s = w.screen and k = w.scale and g = w.canvas in
  if s.Screen.any_dirty then begin
    for row = 0 to Screen.rows - 1 do
      for col = 0 to Screen.cols - 1 do
        if s.Screen.dirty.(row * Screen.cols + col) then begin
          s.Screen.dirty.(row * Screen.cols + col) <- false;
          for y = row * 8 to row * 8 + 7 do
            (* runs of one colour, one fill each *)
            let x = ref (col * 8) in
            while !x < col * 8 + 8 do
              let c = Screen.pixel s !x y in
              let st = !x in
              while !x < col * 8 + 8 && Screen.pixel s !x y = c do incr x done;
              Gfx.fill g (st * k) (y * k) ((!x - st) * k) k (colour w c)
            done
          done
        end
      done
    done;
    s.Screen.any_dirty <- false
  end

let blink () = int_of_float (Mynos.uptime () /. 0.4) mod 2 = 0

let render w =
  let s = w.screen and k = w.scale in
  let g = w.win.Display.pixels in
  draw_cells w;
  if w.full || s.Screen.border_changed then begin
    Gfx.fill g 0 0 g.Gfx.width g.Gfx.height (colour w s.Screen.border);
    s.Screen.border_changed <- false;
    w.full <- false
  end;
  Gfx.blit w.canvas 0 0 g w.ox w.oy w.canvas.Gfx.width w.canvas.Gfx.height;
  (* the cursor: its cell in reverse; in insert mode its lower half *)
  if w.cursor_on && blink () && s.Screen.cx < Screen.cols then begin
    let x = w.ox + s.Screen.cx * 8 * k and y = w.oy + s.Screen.cy * 8 * k in
    let code = Screen.char_at s s.Screen.cx s.Screen.cy in
    let gl = Screen.glyph s code in
    let top = if w.insert then 4 else 0 in
    Gfx.fill g x (y + top * k) (8 * k) ((8 - top) * k) (colour w s.Screen.fg);
    for r = top to 7 do
      let bits = Char.code gl.[r] in
      for c = 0 to 7 do
        if bits land (0x80 lsr c) <> 0 then Gfx.fill g (x + c * k) (y + r * k) k k (colour w s.Screen.bg)
      done
    done
  end;
  (try Display.damage w.win with Ipc.Remote_error _ | Mynos.Error _ -> ());
  w.last_render <- Mynos.uptime ()

let resize w nw nh =
  match Display.resize w.win nw nh with
  | win -> w.win <- win; layout w; render w
  | exception (Ipc.Remote_error _ | Mynos.Error _) -> ()

(* {1 Events} *)

let stop_sound w = match w.sound with Some p -> Sound_play.stop p | None -> ()

(* the events waiting, while a program runs: Esc says so, the other keys
   wait for INKEY$ and INPUT *)
let poll w =
  let esc = ref false in
  let rec go () =
    match Display.poll w.win with
    | Display.Tick -> ()
    | Display.Key "\027" -> esc := true; go ()
    | Display.Key k -> if Queue.length w.keys < 64 then Queue.add k w.keys; go ()
    | Display.Close -> raise Closed
    | Display.Resize (nw, nh) -> resize w nw nh; go ()
    | _ -> go ()
    | exception (Ipc.Remote_error _ | Mynos.Error _) -> raise Closed in
  go ();
  if Mynos.uptime () -. w.last_render > 0.04 then render w;
  if !esc then stop_sound w;
  (* a task's Break or error, for the program; the program's stop, for a task *)
  !esc || Interp.tasks_wanted ()

(* {1 Waiting: ASK$, HTTP$, CALL}

   The call runs in a thread; meanwhile the window goes on (drawn, the
   music playing), the waiting sign turns where the cursor is, and Esc
   is heard. Past the timeout, or at Esc, the call is left to end by
   itself: its answer is dropped. *)

let await w ~what ~timeout f =
  let result = ref None and lock = Mutex.create () in
  ignore (Thread.create (fun () ->
      let r = try Ok (f ()) with e -> Error e in
      Mutex.protect lock (fun () -> result := Some r)) ());
  let s = w.screen in
  let cx = min s.Screen.cx (Screen.cols - 1) and cy = s.Screen.cy in
  let under = Screen.char_at s cx cy in
  let restore () = Screen.draw_cell s cx cy under s.Screen.fg s.Screen.bg in
  let signs = [| 0x25D0; 0x25D3; 0x25D1; 0x25D2 |] in
  let start = Mynos.uptime () in
  let rec wait () =
    match Mutex.protect lock (fun () -> !result) with
    | Some r -> restore (); render w; (match r with Ok v -> v | Error e -> raise e)
    | None ->
      let now = Mynos.uptime () in
      if now -. start > timeout then begin
        restore ();
        raise (Value.Error (Printf.sprintf "No answer from %s (%g s)" what timeout))
      end;
      if poll w then (restore (); raise Interp.Interrupted);
      Screen.draw_cell s cx cy signs.(int_of_float (now /. 0.15) mod 4) s.Screen.fg s.Screen.bg;
      render w;
      Interp.released (fun () -> Thread.delay 0.05);
      wait () in
  wait ()

(* a question answered by a key: Y, N or A (Esc stops the program) *)
let confirm w question =
  let s = w.screen in
  Screen.print s question;
  w.cursor_on <- true;
  render w;
  Queue.clear w.keys;
  let rec key () =
    match Interp.released (fun () -> Display.next_event ~timeout:0.1 w.win) with
    | Display.Key "\027" -> w.cursor_on <- false; Screen.print s "\n"; raise Interp.Interrupted
    | Display.Key k when String.length k = 1 && String.contains "yYnNaA" k.[0] ->
      let c = Char.uppercase_ascii k.[0] in
      w.cursor_on <- false;
      Screen.print s (String.make 1 c ^ "\n");
      render w;
      c
    | Display.Close -> raise Closed
    | Display.Resize (nw, nh) -> resize w nw nh; key ()
    | _ -> render w; key ()
    | exception (Ipc.Remote_error _ | Mynos.Error _) -> raise Closed in
  key ()

(* {1 The screen editor} *)

let s_of w = w.screen

(* the characters of the logical line [a..b] *)
let line_chars s a b =
  Array.init ((b - a + 1) * Screen.cols) (fun i -> Screen.char_at s (i mod Screen.cols) (a + i / Screen.cols))

(* the logical line starting at [a] written again from [chars]; more rows
   linked below if it grew *)
let write_line s a chars =
  let n = Array.length chars in
  let rows_needed = max 1 ((n + Screen.cols - 1) / Screen.cols) in
  let b = ref (Screen.line_end s a) in
  let a = ref a in
  while !b - !a + 1 < rows_needed do
    if !b = Screen.rows - 1 then begin
      Screen.scroll_up s;
      s.Screen.cy <- s.Screen.cy - 1;
      decr a; decr b
    end;
    Screen.insert_row s (!b + 1);
    s.Screen.linked.(!b + 1) <- true;
    incr b
  done;
  for r = !a to !b do
    for c = 0 to Screen.cols - 1 do
      let i = (r - !a) * Screen.cols + c in
      Screen.draw_cell s c r (if i < n then chars.(i) else 32) s.Screen.fg s.Screen.bg
    done
  done;
  !a

let cursor_offset s =
  let a = Screen.line_start s s.Screen.cy in
  (a, (s.Screen.cy - a) * Screen.cols + s.Screen.cx)

let set_cursor_offset s a off =
  s.Screen.cy <- a + off / Screen.cols;
  s.Screen.cx <- off mod Screen.cols

(* insert mode: [c] at the cursor, the rest of the logical line pushed
   right (into a new row if it does not fit) *)
let insert_char s c =
  let a, off = cursor_offset s in
  let b = Screen.line_end s a in
  let chars = line_chars s a b in
  let chars = Array.concat [ Array.sub chars 0 off; [| c |]; Array.sub chars off (Array.length chars - off) ] in
  let n = Array.length chars in
  (* the line grows only if its end is not blank *)
  let chars = if n - 1 > off && chars.(n - 1) = 32 then Array.sub chars 0 (n - 1) else chars in
  let a = write_line s a chars in
  let off = off + 1 in
  (* at a row's end the cursor waits there, as when overwriting *)
  if off mod Screen.cols = 0 then (s.Screen.cy <- a + off / Screen.cols - 1; s.Screen.cx <- Screen.cols)
  else set_cursor_offset s a off

let key_edit w k =
  let s = s_of w in
  let cx = s.Screen.cx and cy = s.Screen.cy in
  (* the arrows, Home and End end the insert mode, as on the MSX *)
  (match k with
   | "\027[A" | "\027[B" | "\027[C" | "\027[D" | "\027[H" | "\027[F" -> w.insert <- false
   | _ -> ());
  match k with
  | "\027[A" -> if cy > 0 then s.Screen.cy <- cy - 1
  | "\027[B" ->
    if cy < Screen.rows - 1 then s.Screen.cy <- cy + 1
    else (Screen.scroll_up s)
  | "\027[C" ->
    if cx < Screen.cols - 1 then s.Screen.cx <- cx + 1
    else if cy < Screen.rows - 1 then (s.Screen.cx <- 0; s.Screen.cy <- cy + 1)
  | "\027[D" ->
    if cx > 0 then s.Screen.cx <- cx - 1
    else if cy > 0 then (s.Screen.cx <- Screen.cols - 1; s.Screen.cy <- cy - 1)
  | "\027[H" -> s.Screen.cx <- 0; s.Screen.cy <- 0
  | "\027[F" ->
    (* after the last character of the line *)
    let a, _ = cursor_offset s in
    let b = Screen.line_end s a in
    let chars = line_chars s a b in
    let n = ref (Array.length chars) in
    while !n > 0 && chars.(!n - 1) = 32 do decr n done;
    set_cursor_offset s a (min !n (Array.length chars - 1))
  | "\012" -> Screen.clear s
  | "\127" | "\b" ->
    let a, off = cursor_offset s in
    if off > 0 then begin
      let b = Screen.line_end s a in
      let chars = line_chars s a b in
      let chars = Array.append (Array.sub chars 0 (off - 1)) (Array.sub chars off (Array.length chars - off)) in
      let a = write_line s a (Array.append chars [| 32 |]) in
      set_cursor_offset s a (off - 1)
    end
  | "\027[3~" ->
    let a, off = cursor_offset s in
    let b = Screen.line_end s a in
    let chars = line_chars s a b in
    let chars = Array.append (Array.sub chars 0 off) (Array.sub chars (off + 1) (Array.length chars - off - 1)) in
    let a = write_line s a (Array.append chars [| 32 |]) in
    set_cursor_offset s a off
  | "\027[2~" -> w.insert <- not w.insert
  | k when String.length k > 0 && Char.code k.[0] >= 32 && k.[0] <> '\127' ->
    (* a character (or several, pasted), written over the cursor's *)
    let n = String.length k in
    let i = ref 0 in
    while !i < n do
      let d = String.get_utf_8_uchar k !i in
      let c = Uchar.to_int (Uchar.utf_decode_uchar d) in
      i := !i + Uchar.utf_decode_length d;
      if c >= 32 && w.insert then insert_char s c
      else if c >= 32 then begin
        if s.Screen.cx >= Screen.cols then begin
          (* the line goes on in the next row *)
          if s.Screen.cy = Screen.rows - 1 then (Screen.scroll_up s; s.Screen.cy <- s.Screen.cy - 1);
          if not s.Screen.linked.(s.Screen.cy + 1) then Screen.insert_row s (s.Screen.cy + 1);
          s.Screen.linked.(s.Screen.cy + 1) <- true;
          s.Screen.cx <- 0;
          s.Screen.cy <- s.Screen.cy + 1
        end;
        Screen.draw_cell s s.Screen.cx s.Screen.cy c s.Screen.fg s.Screen.bg;
        s.Screen.cx <- s.Screen.cx + 1
      end
    done
  | _ -> ()

(* a line typed: at Ready. ([from] None), or for INPUT from where its
   prompt ends. None: Esc in an INPUT *)
let read_line w ~input =
  let s = s_of w in
  let from = (s.Screen.cy, s.Screen.cx) in
  (* the keys typed while the program ran come first *)
  let pending = Queue.create () in
  Queue.transfer w.keys pending;
  w.cursor_on <- true;
  render w;
  let result = ref None and fin = ref false in
  let enter () =
    let a = Screen.line_start s s.Screen.cy and b = Screen.line_end s s.Screen.cy in
    let fr, fc = from in
    let text =
      if input && fr >= a && fr <= b then begin
        (* from the prompt's end, in its logical line *)
        let t = Screen.line_text s a in
        let skip = (fr - a) * Screen.cols + fc in
        let chars = Value.Utf8.length t in
        if skip >= chars then "" else Value.Utf8.sub t skip (chars - skip)
      end else Screen.line_text s a in
    s.Screen.cy <- b;
    Screen.newline s;
    result := Some text;
    fin := true in
  while not !fin do
    let ev =
      if not (Queue.is_empty pending) then Display.Key (Queue.pop pending)
      else begin
        let now = Mynos.uptime () in
        let next = (Float.of_int (int_of_float (now /. 0.4) + 1)) *. 0.4 in
        match Interp.released (fun () -> Display.next_event ~timeout:(max 0.01 (next -. now)) w.win) with
        | e -> e
        | exception (Ipc.Remote_error _ | Mynos.Error _) -> raise Closed
      end in
    (match ev with
     | Display.Key ("\r" | "\n") -> enter ()
     | Display.Key "\027" -> if input then (result := None; fin := true)
     | Display.Key k -> key_edit w k
     | Display.Close -> raise Closed
     | Display.Resize (nw, nh) -> resize w nw nh
     | _ -> ());
    render w
  done;
  w.cursor_on <- false;
  w.insert <- false;
  render w;
  !result

(* {1 EDIT: the whole page}

   For programs without numbers: the program's lines on rows 2 to 23, the
   file and the line on the first row, the keys on the last. Typing
   inserts; Enter splits a line, Backspace at its start joins it to the
   one above; Esc goes back to Ready. with the program changed; F5 (or
   Ctrl-R) runs it. *)

let edit w (r : Repl.t) =
  let s = w.screen in
  let lines = ref (Array.of_list (List.map (fun l -> Array.of_list (List.map (fun c ->
      Uchar.to_int (Uchar.utf_decode_uchar (String.get_utf_8_uchar c 0))) (Value.Utf8.chars l))) r.Repl.lines)) in
  if Array.length !lines = 0 then lines := [| [||] |];
  let cy = ref 0 and cx = ref 0 and top = ref 0 and left = ref 0 in
  let view = Screen.rows - 2 in
  let saved_fg = s.Screen.fg and saved_bg = s.Screen.bg in
  (* what each cell shows, so that only the changed ones are drawn
     again (a whole page is slow in bytecode) *)
  let shown = Array.make (Screen.cols * Screen.rows) (-1) in
  let cell c row code fg bg =
    let k = row * Screen.cols + c in
    let key = (code lsl 8) lor (fg lsl 4) lor bg in
    if shown.(k) <> key then begin
      shown.(k) <- key;
      Screen.draw_cell s c row code fg bg
    end in
  let bar row text =
    let codes = Array.of_list (List.map (fun c -> Uchar.to_int (Uchar.utf_decode_uchar (String.get_utf_8_uchar c 0)))
                                 (Value.Utf8.chars text)) in
    for c = 0 to Screen.cols - 1 do
      cell c row (if c < Array.length codes then codes.(c) else 32) saved_bg saved_fg
    done in
  let draw () =
    (* the cursor in sight *)
    if !cy < !top then top := !cy;
    if !cy >= !top + view then top := !cy - view + 1;
    if !cx < !left then left := !cx;
    if !cx >= !left + Screen.cols then left := !cx - Screen.cols + 1;
    let name = match r.Repl.file with Some f -> Filename.basename f | None -> "(new)" in
    let where = Printf.sprintf "line %d" (!cy + 1) in
    let head = " EDIT " ^ name in
    let pad = Screen.cols - Value.Utf8.length head - String.length where - 1 in
    bar 0 (head ^ String.make (max 1 pad) ' ' ^ where);
    for row = 0 to view - 1 do
      let i = !top + row in
      for c = 0 to Screen.cols - 1 do
        let code =
          if i < Array.length !lines && !left + c < Array.length !lines.(i) then !lines.(i).(!left + c) else 32 in
        cell c (row + 1) code saved_fg saved_bg
      done
    done;
    bar (Screen.rows - 1) " Esc Ready.  F5 RUN";
    Array.fill s.Screen.linked 0 Screen.rows false;
    s.Screen.cx <- !cx - !left;
    s.Screen.cy <- !cy - !top + 1 in
  let line () = !lines.(!cy) in
  let set_line l = !lines.(!cy) <- l in
  let insert_lines at ls =
    lines := Array.concat [ Array.sub !lines 0 at; ls; Array.sub !lines at (Array.length !lines - at) ] in
  let remove_line at =
    lines := Array.append (Array.sub !lines 0 at) (Array.sub !lines (at + 1) (Array.length !lines - at - 1)) in
  let clamp () = cx := min !cx (Array.length (line ())) in
  let finish () =
    (* the lines back into the program, the empty ones at the end dropped *)
    let ls = Array.to_list (Array.map (fun l ->
        let b = Buffer.create (Array.length l) in
        Array.iter (fun c -> Buffer.add_utf_8_uchar b (Uchar.of_int c)) l;
        Buffer.contents b) !lines) in
    let rec drop = function "" :: rest -> drop rest | l -> l in
    let ls = List.rev (drop (List.rev ls)) in
    if ls <> r.Repl.lines then Repl.set_program r ls;
    (try Display.raw_keys w.win false with Ipc.Remote_error _ | Mynos.Error _ -> ());
    s.Screen.fg <- saved_fg; s.Screen.bg <- saved_bg;
    Screen.clear s in
  (* F5 comes only as a key's scan code *)
  (try Display.raw_keys w.win true with Ipc.Remote_error _ | Mynos.Error _ -> ());
  Screen.clear s;
  w.cursor_on <- true;
  let edit_key k =
    (match k with
     | "\027[A" -> if !cy > 0 then (decr cy; clamp ())
     | "\027[B" -> if !cy < Array.length !lines - 1 then (incr cy; clamp ())
     | "\027[C" ->
       if !cx < Array.length (line ()) then incr cx
       else if !cy < Array.length !lines - 1 then (incr cy; cx := 0)
     | "\027[D" ->
       if !cx > 0 then decr cx
       else if !cy > 0 then (decr cy; cx := Array.length (line ()))
     | "\027[H" -> cx := 0
     | "\027[F" -> cx := Array.length (line ())
     | "\027[5~" -> cy := max 0 (!cy - view); clamp ()
     | "\027[6~" -> cy := min (Array.length !lines - 1) (!cy + view); clamp ()
     | "\r" | "\n" ->
       let l = line () in
       (* the new line keeps the indentation *)
       let indent = ref 0 in
       while !indent < Array.length l && l.(!indent) = 32 && !indent < !cx do incr indent done;
       set_line (Array.sub l 0 !cx);
       insert_lines (!cy + 1) [| Array.append (Array.make !indent 32) (Array.sub l !cx (Array.length l - !cx)) |];
       incr cy; cx := !indent
     | "\127" | "\b" ->
       if !cx > 0 then begin
         let l = line () in
         set_line (Array.append (Array.sub l 0 (!cx - 1)) (Array.sub l !cx (Array.length l - !cx)));
         decr cx
       end else if !cy > 0 then begin
         let l = line () in
         remove_line !cy;
         decr cy;
         cx := Array.length (line ());
         set_line (Array.append (line ()) l)
       end
     | "\027[3~" ->
       let l = line () in
       if !cx < Array.length l then
         set_line (Array.append (Array.sub l 0 !cx) (Array.sub l (!cx + 1) (Array.length l - !cx - 1)))
       else if !cy < Array.length !lines - 1 then begin
         let next = !lines.(!cy + 1) in
         remove_line (!cy + 1);
         set_line (Array.append l next)
       end
     | "\t" ->
       let l = line () in
       set_line (Array.concat [ Array.sub l 0 !cx; [| 32; 32 |]; Array.sub l !cx (Array.length l - !cx) ]);
       cx := !cx + 2
     | k when String.length k > 0 && Char.code k.[0] >= 32 && k.[0] <> '\127' ->
       List.iter (fun ch ->
           let c = Uchar.to_int (Uchar.utf_decode_uchar (String.get_utf_8_uchar ch 0)) in
           let l = line () in
           set_line (Array.concat [ Array.sub l 0 !cx; [| c |]; Array.sub l !cx (Array.length l - !cx) ]);
           incr cx) (Value.Utf8.chars k)
     | _ -> ())
  in
  let result = ref None in
  let handle ev =
    match ev with
    | Display.Close -> finish (); raise Closed
    | Display.Resize (nw, nh) -> resize w nw nh
    | Display.Key "\018" | Display.Scan 0x3F -> result := Some `Run      (* Ctrl-R, F5 *)
    | Display.Key "\027" -> result := Some `Ready
    | Display.Key k -> edit_key k
    | _ -> () in
  while !result = None do
    draw ();
    render w;
    let now = Mynos.uptime () in
    let next = (Float.of_int (int_of_float (now /. 0.4) + 1)) *. 0.4 in
    (match Display.next_event ~timeout:(max 0.01 (next -. now)) w.win with
     | exception (Ipc.Remote_error _ | Mynos.Error _) -> finish (); raise Closed
     | ev -> handle ev);
    (* the keys typed meanwhile, before the page is drawn again *)
    let rec drain () =
      if !result = None then
        match Display.poll w.win with
        | Display.Tick -> ()
        | ev -> handle ev; drain ()
        | exception (Ipc.Remote_error _ | Mynos.Error _) -> finish (); raise Closed in
    drain ()
  done;
  w.cursor_on <- false;
  finish ();
  match !result with
  | Some `Run -> raise (Repl.Restart "RUN")
  | _ -> ()

(* {1 The machine's statements} *)

let fail m = raise (Value.Error m)
let num what v = match v with Value.Num n -> n | _ -> ignore what; Value.type_mismatch ()
let int_of what v = Number.to_int_round (num what v)
let colour_arg what v =
  let c = Number.to_int what (num what v) in
  if c < 0 || c > 15 then fail ("Out of domain in " ^ what);
  c

let command w k args =
  let s = w.screen in
  let arity lo hi =
    let n = List.length args in
    if n < lo || n > hi then
      fail (Printf.sprintf "%s takes %s" k
              (if lo = hi then Printf.sprintf "%d arguments" lo else Printf.sprintf "%d to %d arguments" lo hi)) in
  let arg i = List.nth args i in
  let opt_colour i default = if List.length args > i then colour_arg k (arg i) else default in
  match k with
  | "CLS" -> arity 0 0; Screen.clear s
  | "LOCATE" ->
    arity 2 2;
    let c = Number.to_int "Column" (num k (arg 0)) and r = Number.to_int "Row" (num k (arg 1)) in
    if c < 1 || c > Screen.cols || r < 1 || r > Screen.rows then fail "Out of domain in LOCATE";
    s.Screen.cx <- c - 1; s.Screen.cy <- r - 1
  | "COLOR" ->
    arity 1 2;
    s.Screen.fg <- colour_arg k (arg 0);
    if List.length args > 1 then s.Screen.bg <- colour_arg k (arg 1)
  | "BORDER" -> arity 1 1; s.Screen.border <- colour_arg k (arg 0); s.Screen.border_changed <- true
  | "PSET" -> arity 2 3; Screen.set_pixel s (int_of k (arg 0)) (int_of k (arg 1)) (opt_colour 2 s.Screen.fg)
  | "PRESET" -> arity 2 2; Screen.set_pixel s (int_of k (arg 0)) (int_of k (arg 1)) s.Screen.bg
  | "LINE" ->
    arity 4 5;
    Screen.line s (int_of k (arg 0)) (int_of k (arg 1)) (int_of k (arg 2)) (int_of k (arg 3)) (opt_colour 4 s.Screen.fg)
  | "RECT" ->
    arity 4 6;
    let filled = List.length args > 5 && (match arg 5 with Value.Bool b -> b | v -> Interp.truth v) in
    Screen.rect s (int_of k (arg 0)) (int_of k (arg 1)) (int_of k (arg 2)) (int_of k (arg 3))
      (opt_colour 4 s.Screen.fg) filled
  | "CIRCLE" ->
    arity 3 4;
    let r = int_of k (arg 2) in
    if r < 0 then fail "Out of domain in CIRCLE";
    Screen.circle s (int_of k (arg 0)) (int_of k (arg 1)) r (opt_colour 3 s.Screen.fg)
  | "PAINT" -> arity 2 3; Screen.paint s (int_of k (arg 0)) (int_of k (arg 1)) (opt_colour 2 s.Screen.fg)
  | "WAIT" ->
    arity 1 1;
    let t = Number.to_float (num k (arg 0)) in
    if t < 0. then fail "Out of domain in WAIT";
    let until = Mynos.uptime () +. t in
    render w;
    while Mynos.uptime () < until do
      if poll w then raise Interp.Interrupted;
      Interp.released (fun () -> Mynos.sleep (min 0.02 (max 0. (until -. Mynos.uptime ()))))
    done
  | "BEEP" | "SOUND" | "PLAY" ->
    (match w.sound with
     | None -> ()                              (* no sound card: silence *)
     | Some p ->
       match k with
       | "BEEP" -> arity 0 0; Sound_play.tone p 880. 0.1
       | "SOUND" ->
         arity 2 2;
         let hz = Number.to_float (num k (arg 0)) and ms = Number.to_float (num k (arg 1)) in
         if hz < 0. || ms < 0. then fail "Out of domain in SOUND";
         Sound_play.tone p hz (ms /. 1000.)
       | _ ->
         arity 1 3;
         let strings = List.map (function Value.Str m -> m | _ -> Value.type_mismatch ()) args in
         (match Sound_play.play p strings with
          | Ok () -> ()
          | Error e -> fail e))
  | _ -> fail (k ^ " is not here yet")

let playing w k = match w.sound with Some p -> Sound_play.playing p k | None -> false

let point w x y =
  if x < 0 || x >= Screen.width || y < 0 || y >= Screen.height then -1 else Screen.pixel w.screen x y

(* INKEY$: a key typed, as the old machines gave them: the arrows
   CHR$(28) to CHR$(31), Enter CHR$(13), Backspace CHR$(8) *)
let inkey w =
  ignore (poll w);
  if Queue.is_empty w.keys then ""
  else match Queue.pop w.keys with
    | "\027[C" -> "\028" | "\027[D" -> "\029" | "\027[A" -> "\030" | "\027[B" -> "\031"
    | "\r" | "\n" -> "\r" | "\127" -> "\b"
    | k when String.length k > 0 && k.[0] = '\027' -> ""
    | k -> k

(* {1 The window} *)

(* [full]: the whole screen (the full-screen start, basic --full): the
   graphical session started if it is not, the window given the whole
   screen; [started] says whether this program started the session, to
   end it when it ends *)
let started = ref false

let open_window ?(full = false) ~title font palette =
  let scale = 2 in
  let make () = Display.window ~title (full_w * scale) (full_h * scale) in
  let win =
    try
      if not full then make ()
      else
        match make () with
        | w -> w
        | exception Ipc.Remote_error _ ->
          (* no session yet: this program starts it *)
          let d = Display.connect () in
          Display.call d Display.Start;
          started := true;
          make ()
    with
    | Ipc.Remote_error (_, m) | Failure m ->
      Printf.eprintf "basic: %s.\nMyNOS BASIC opens a window: start the graphical session (gui), \
                      then run it from a Terminal window, or with &. basic -e runs a line here.\n%!" m;
      exit 2
    | Mynos.Error _ -> prerr_endline "basic: no display service (displayd)"; exit 2 in
  (try Display.set_resizable win full_w full_h with Ipc.Remote_error _ | Mynos.Error _ -> ());
  (* the whole screen: a resize event follows, answered as the user's *)
  if full then (try Display.fullscreen win true with Ipc.Remote_error _ | Mynos.Error _ -> ());
  let screen = Screen.create font palette in
  let w = { win; screen; canvas = Gfx.create 1 1; scale = 0; ox = 0; oy = 0; keys = Queue.create ();
            last_render = 0.; cursor_on = false; insert = false; full = true; sound = Sound_play.create () } in
  layout w;
  w

let close w =
  stop_sound w;
  (try Display.destroy w.win with Ipc.Remote_error _ | Mynos.Error _ -> ());
  if !started then
    (try Display.call w.win.Display.display Display.Stop with Ipc.Remote_error _ | Mynos.Error _ -> ())
