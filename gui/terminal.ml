(* terminal: a terminal window (doc/decisions/gui.md, phase 3).

   It is a console service of its own (console/1, module Console;
   registered as "term<pid>"), and starts sh with MYNOS_CONSOLE naming it:
   libmynos then sends the shell's (and its programs') reads, terminal
   modes and output here instead of to consoled and the kernel's screen.
   The output goes through a VT100 emulator (as the kernel's terminal, in
   OCaml) onto an 80 x 25 grid, drawn with Gfx in Liberation Mono at a
   size the user chooses (Ctrl+=, Ctrl+-, Ctrl+0; Uifont.cells). Typed keys come from the
   display: edited into lines here in line mode, passed on in raw mode.

   Two domains: the service (requests; never waits for input: a read with
   nothing to give stays pending) and the window (keys, ticks). One lock. *)

open Vt

let margin = 4
(* the font: Liberation Mono at the size chosen (Ctrl+= larger, Ctrl+-
   smaller, Ctrl+0 the default), kept in ~/.terminal for the next
   terminals (mynos-qmih); its cells' size in pixels *)
let font_file = Filename.concat (Users.home ()) ".terminal"
let sizes = [| 8; 9; 10; 11; 12; 13; 14; 15; 16; 17; 18; 20; 22; 24; 26; 28; 32; 36; 40; 48; 56; 64 |]
let saved_size () =
  match In_channel.with_open_bin font_file In_channel.input_all with
  | exception Sys_error _ -> Uifont.default_size
  | s -> (match Scanf.sscanf_opt (String.trim s) "font %d%!" Fun.id with
      | Some n when n >= sizes.(0) && n <= sizes.(Array.length sizes - 1) -> n
      | _ -> Uifont.default_size)
let font = ref (Uifont.cells (saved_size ()))
let cw = ref (Uifont.cell_w !font)
let ch = ref (Uifont.cell_h !font)

(* ---- colours ---- *)

let default_fg = 0xD8DEE4
let default_bg = 0x0F1419
let palette = [|
  0x1C2329; 0xE0605A; 0x7FC96B; 0xE2C15F; 0x5C9EE0; 0xC07ADB; 0x5EC4CF; 0xC8CED4;
  0x4A5560; 0xFF7B73; 0x9BE28A; 0xF5D77A; 0x7FB6F0; 0xD69BEA; 0x80DCE6; 0xF4F6F8 |]

(* a cell's colour (Vt's: -1, the palette's 256, or 24 bits) as RGB: the
   first 16 MyNOS's, then xterm's cube of 6 x 6 x 6 and its 24 greys *)
let colour i default =
  if i < 0 then default
  else if i >= 0x1000000 then i land 0xFFFFFF
  else if i < 16 then palette.(i)
  else if i < 232 then
    let k = i - 16 in
    let v x = if x = 0 then 0 else 55 + 40 * x in
    Gfx.rgb (v (k / 36)) (v (k / 6 mod 6)) (v (k mod 6))
  else let g = 8 + 10 * (i - 232) in Gfx.rgb g g g

(* ---- drawing ---- *)

let window = ref None
let focused = ref true
let drawn_cursor = ref (-1, -1)


let draw_row g r =
  let y = margin + r * !ch in
  let k = r - !view in                 (* < 0: a line of the scrollback *)
  let line = if k >= 0 then !screen.(k) else history_line (- k) in
  let id = !scrolled + k in
  let sel i = is_selected id i in
  let (cr, cc) = if !view = 0 then (!row, !col) else (-1, -1) in
  let c = ref 0 in
  (* a line of the scrollback keeps the width it had: the rest is blank *)
  let n = min !cols (Array.length line) in
  if n < !cols then Gfx.fill g (margin + n * !cw) y ((!cols - n) * !cw) !ch default_bg;
  while !c < n do
    (* a run of cells of the same attributes *)
    let x0 = !c in
    let a = line.(x0) in
    let is_cursor i = !cursor_on && r = cr && i = cc in
    let b = Buffer.create 80 in
    while !c < n && line.(!c).fg = a.fg && line.(!c).bg = a.bg && line.(!c).attrs = a.attrs
          && sel !c = sel x0
          && not (is_cursor !c) && (not (is_cursor x0) || !c = x0) do
      Buffer.add_string b line.(!c).c; incr c
    done;
    if !c = x0 then (Buffer.add_string b line.(x0).c; incr c);
    let fg = colour a.fg default_fg and bg = colour a.bg default_bg in
    (* bold in the first 8 colours: their bright ones, as xterm *)
    let fg = if a.attrs land Vt.bold <> 0 && a.fg >= 0 && a.fg < 8 then palette.(a.fg + 8) else fg in
    let fg, bg = if (a.attrs land Vt.reverse <> 0) <> !reverse_screen then (bg, fg) else (fg, bg) in
    let fg = if a.attrs land Vt.dim <> 0 then Gfx.mix fg bg 0.45 else fg in
    let bg = if sel x0 then 0x2F5F96 else bg in          (* selected *)
    let fg, bg = if is_cursor x0 && !focused then (bg, 0xE8EEF2) else (fg, bg) in
    let x = margin + x0 * !cw and w = (!c - x0) * !cw in
    Gfx.fill g x y w !ch bg;
    if is_cursor x0 && not !focused then Gfx.rect g x y !cw !ch 0xE8EEF2;
    if a.attrs land Vt.invisible = 0 then begin
      ignore (Uifont.draw_cells ~bold:(a.attrs land Vt.bold <> 0) !font g x y (Buffer.contents b) fg);
      let t = max 1 (!ch / 16) in                       (* a line's thickness *)
      if a.attrs land Vt.underline <> 0 then Gfx.fill g x (y + !ch - 2 * t) w t fg;
      if a.attrs land Vt.crossed <> 0 then Gfx.fill g x (y + !ch / 2) w t fg
    end
  done

(* the scrollbar, right of the grid *)
let bar_x () = !cols * !cw + 2 * margin
let bar_w = 12
let height () = !rows * !ch + 2 * margin
let drawn_bar = ref (-1, -1)

let draw_bar g =
  let total = !rows + !hist_len in
  let th = max 24 (height () * !rows / total) in
  let ty = if !hist_len = 0 then 0
    else (height () - th) * (!hist_len - !view) / !hist_len in
  if (ty, th) <> !drawn_bar then begin
    Gfx.fill g (bar_x ()) 0 bar_w (height ()) 0x1A2026;
    if !hist_len > 0 then Gfx.fill g (bar_x () + 3) (ty + 2) (bar_w - 6) (th - 4) 0x5A6670;
    drawn_bar := (ty, th);
    true
  end else false

let render () =
  match !window with
  | None -> ()
  | Some w ->
    let g = w.Display.pixels in
    if !all_dirty then (Array.fill !dirty 0 !rows true; all_dirty := false);
    (* looking back, screen rows show lower down: anything changed, all again *)
    if !view > 0 && Array.exists Fun.id !dirty then Array.fill !dirty 0 !rows true;
    (* rows on screen move down by view: a screen row r shows at r + view *)
    let (pr, _) = !drawn_cursor in
    if pr >= 0 && pr < !rows then !dirty.(pr) <- true;
    if !row + !view < !rows then !dirty.(!row + !view) <- true;
    let top = ref !rows and bottom = ref (-1) in
    for r = 0 to !rows - 1 do
      if !dirty.(r) then begin
        draw_row g r; !dirty.(r) <- false;
        top := min !top r; bottom := max !bottom r
      end
    done;
    drawn_cursor := (if !view = 0 then (!row, !col) else (-1, -1));
    let bar = draw_bar g in
    (try
       if bar then Display.damage w
       else if !bottom >= 0 then
         Display.damage ~y:(margin + !top * !ch) ~h:((!bottom - !top + 1) * !ch) w
     with _ -> ())

(* ---- the console service ---- *)

let lock = Mutex.create ()
let canon = ref true and echo = ref true and vmin = ref 1 and vtime = ref 0
let isig = ref true                    (* Ctrl-C ends the foreground program, Ctrl-Z stops it *)
let foreground = ref 0                 (* the program sh waits for *)
let line = ref ""                                (* being typed, line mode *)
let cur = ref 0                       (* the cursor in it: a byte offset *)
let input = Buffer.create 256                    (* ready for readers *)
let eof = ref false
(* the reads waiting: channel, max, deadline, and who reads. One whose
   program is stopped is held, until that program is in the foreground
   again *)
type read = { chn : int; max : int; deadline : float; caller : int; mutable held : bool }
let pending : read list ref = ref []
(* Ctrl-Z: the programs stopped, each with the input mode it had *)
let stopped : (int * (bool * bool * bool * int * int)) list ref = ref []

(* an answer sent, the channel freed; false if it could not be sent (its
   program has ended) *)
let sent ch s =
  let ok = (try Mynos.send ch s; true with Mynos.Error _ -> false) in
  (try Mynos.free_channel ch with Mynos.Error _ -> ());
  ok

let reply ch s = ignore (sent ch s)

let read_reply s = Console.reply (Console.Read 0) s

(* a change of mode (under the lock). To raw mode, what was typed of a line
   not ended yet is input, as on a Unix terminal: a command typed while a
   program runs is found by the shell's editor at its next prompt
   (mynos-8nx6). A line typed unseen (a password) is not handed on *)
let set_canon on =
  if not on && !canon then begin
    if !echo then Buffer.add_string input !line;
    line := ""; cur := 0
  end;
  canon := on

(* give waiting reads what there is (under the lock) *)
let serve_reads () =
  let now = Mynos.uptime () in
  (* a group put in front is continued after that: its reads go on then *)
  if !foreground < 0 then
    List.iter (fun p -> if p.held && Jobs.in_front ~foreground:!foreground p.caller
                           && not (Jobs.is_stopped p.caller) then p.held <- false) !pending;
  pending := List.filter (fun { chn; max; deadline; held; caller } ->
      if held || not (Jobs.in_front ~foreground:!foreground caller) then true
      else if Buffer.length input > 0 then begin
        let n = min max (Buffer.length input) in
        let s = Buffer.sub input 0 n in
        (* taken only if its reader is still there: a read left waiting by
           a program that ended must not eat the next keys *)
        if sent chn (read_reply s) then begin
          let rest = Buffer.sub input n (Buffer.length input - n) in
          Buffer.clear input; Buffer.add_string input rest
        end;
        false
      end else if !eof then (eof := false; reply chn (read_reply ""); false)
      else if deadline > 0. && now >= deadline then (reply chn (read_reply ""); false)
      else true) !pending

let handle chn msg =
  match Console.decode msg with
  | Error answer -> reply chn answer                (* describe, or an error *)
  | Ok (Console.Protocol.Request req) ->
    Mutex.lock lock;
    Fun.protect ~finally:(fun () -> Mutex.unlock lock) (fun () ->
        let ok (type a) (r : a Console.request) (v : a) = reply chn (Console.reply r v) in
        match req with
        | Console.Read len ->
          let deadline =
            if not !canon && !vmin = 0 && !vtime > 0
            then Mynos.uptime () +. float !vtime /. 10. else 0. in
          let caller = try Mynos.channel_peer chn with Mynos.Error _ -> 0 in
          pending := !pending @ [ { chn; max = max 1 len; deadline; caller;
                                    held = Jobs.is_stopped caller } ];
          (* from behind the group in front: stopped, till it is there (fg) *)
          if not (Jobs.in_front ~foreground:!foreground caller) then
            Jobs.signal_group (Jobs.group caller) 21;
          serve_reads ()
        | Console.Mode (mode, vm, vt) as r ->
          set_canon (mode land Console.canon <> 0); echo := mode land Console.echo <> 0;
          isig := mode land Console.nosig = 0;
          Vt.onlcr := mode land Console.rawout = 0;
          vmin := vm; vtime := vt;
          if !canon then (line := ""; cur := 0);
          ok r ()
        | Console.Keymap _ as r -> ok r Console.layout_us
        | Console.Foreground pid as r when pid < 0 ->            (* a group: tcsetpgrp *)
          let caller = try Mynos.channel_peer chn with Mynos.Error _ -> -1 in
          if Jobs.has_group ~session:(Jobs.session caller) (- pid) then begin
            foreground := pid;
            List.iter (fun p -> if p.held && not (Jobs.is_stopped p.caller) then p.held <- false)
              !pending;
            ok r ();
            serve_reads ()
          end else reply chn (Console.error_reply "no such group")
        | Console.Foreground pid as r ->
          let caller = try Mynos.channel_peer chn with Mynos.Error _ -> -1 in
          let child = List.exists (fun (p : Mynos.process) ->
              p.p_pid = pid && p.parent = caller)
              (try Mynos.processes () with Mynos.Error _ -> []) in
          if pid = 0 then foreground := 0
          else if child then begin
            foreground := pid;
            (* stopped by Ctrl-Z: it goes on (fg), in the mode it had *)
            (match List.assoc_opt pid !stopped with
             | Some (c, e, i, vm, vt) ->
               set_canon c; echo := e; isig := i; vmin := vm; vtime := vt;
               stopped := List.remove_assoc pid !stopped
             | None -> ());
            (try Jobs.continue pid with Mynos.Error _ -> ());
            List.iter (fun p -> if p.held && not (Jobs.is_stopped p.caller) then p.held <- false)
              !pending
          end;
          ok r ();
          serve_reads ()
        | Console.Write data as r ->
          output data;
          serve_reads ();                 (* the terminal's answers (DSR, DA) *)
          ok r ();
          render ()
        | Console.Size as r -> ok r (!cols, !rows)
        | Console.Ready as r -> ok r (Buffer.length input > 0 || !eof)
        | Console.Front as r -> ok r !foreground)

let serve port =
  while true do
    match Mynos.listen port with
    | chn ->
      (match Mynos.recv ~timeout:1.0 chn with
       | msg -> handle chn msg
       | exception Mynos.Error _ -> (try Mynos.free_channel chn with Mynos.Error _ -> ()))
    | exception Mynos.Error _ -> ()
  done

(* ---- keys ---- *)

(* the lines typed in line mode, as consoled keeps them: Up and Down (or
   Ctrl-P and Ctrl-N) bring them back; they are shared with the console
   through its file, read at the first Up and appended to *)
let history_file = Filename.concat (Users.home ()) ".history"
let lines_max = 64
let lines : string array = Array.make lines_max ""
let lines_count = ref 0               (* lines entered so far, all time *)
let lines_pos = ref 0                 (* the one shown while browsing *)
let lines_loaded = ref false
let draft = ref ""                    (* the new line, kept while browsing *)

let remember s =
  if s <> "" && not (!lines_count > 0
                     && lines.((!lines_count - 1) mod lines_max) = s) then begin
    lines.(!lines_count mod lines_max) <- s;
    incr lines_count;
    true
  end else false

let load_history () =
  if not !lines_loaded then begin
    lines_loaded := true;
    let typed = List.init (min !lines_count lines_max) (fun i ->
        lines.((!lines_count - min !lines_count lines_max + i) mod lines_max)) in
    lines_count := 0;
    (try
       In_channel.with_open_bin history_file (fun ic ->
           let n = In_channel.length ic in
           let skip = Int64.(max 0L (sub n 65536L)) in
           In_channel.seek ic skip;
           let all = String.split_on_char '\n' (In_channel.input_all ic) in
           (* a line cut by the seek is dropped *)
           let all = if skip > 0L then List.tl all else all in
           List.iter (fun l -> ignore (remember l)) all)
     with Sys_error _ | End_of_file -> ());
    List.iter (fun l -> ignore (remember l)) typed
  end;
  lines_pos := !lines_count

let append_history s =
  try Save.with_open_gen [ Open_wronly; Open_append; Open_creat ] 0o644
        history_file (fun oc -> output_string oc (s ^ "\n"))
  with Sys_error _ -> ()

(* ---- line mode: editing the line ---- *)

(* the cells of a piece of the line: its characters, not its bytes *)
let cells s = String.fold_left (fun n c -> if Char.code c land 0xC0 <> 0x80 then n + 1 else n) 0 s

let echo_out s = if !echo then output s

(* the line from the cursor on drawn again, [blank] cells cleared after
   it (what a deletion left), the cursor back in its place *)
let redraw_tail blank =
  let tail = String.sub !line !cur (String.length !line - !cur) in
  echo_out (tail ^ String.make blank ' ' ^ String.make (cells tail + blank) '\b')

(* the first byte of the character before or after byte [i] *)
let char_before i =
  let i = ref (max 0 (i - 1)) in
  while !i > 0 && Char.code !line.[!i] land 0xC0 = 0x80 do decr i done;
  !i
let char_after i =
  let n = String.length !line in
  let i = ref (min n (i + 1)) in
  while !i < n && Char.code !line.[!i] land 0xC0 = 0x80 do incr i done;
  !i

let insert t =
  let l = !line in
  line := String.sub l 0 !cur ^ t ^ String.sub l !cur (String.length l - !cur);
  echo_out t;
  cur := !cur + String.length t;
  if !cur < String.length !line then redraw_tail 0

(* the bytes from..upto taken out, the cursor at [from] (on the screen it
   is there already) *)
let delete_range from upto =
  if upto > from then begin
    let l = !line in
    line := String.sub l 0 from ^ String.sub l upto (String.length l - upto);
    cur := from;
    redraw_tail 1
  end

(* the line being typed replaced by [s], on the screen too *)
let show_line s =
  let l = !line in
  echo_out (String.sub l !cur (String.length l - !cur));   (* to its end *)
  echo_out (String.concat "" (List.init (cells l) (fun _ -> "\b \b")));
  echo_out s;
  line := s; cur := String.length s

let browse dir =
  if not !lines_loaded then load_history ();
  let oldest = max 0 (!lines_count - lines_max) in
  let pos = !lines_pos + dir in
  if pos >= oldest && pos <= !lines_count then begin
    if !lines_pos = !lines_count then draft := !line;
    lines_pos := pos;
    show_line (if pos = !lines_count then !draft else lines.(pos mod lines_max))
  end

(* a line typed, or what there is of it (Ctrl-D), to the readers *)
let give ~newline =
  Buffer.add_string input !line;
  if newline then Buffer.add_char input '\n';
  line := ""; cur := 0

let last_int = ref (0, 0.)              (* the last Ctrl-C a program handled *)

(* what sh started here and is another user's by now (sudo), a signal of ours
   does not reach: userd sends it, for the terminal it runs in *)
let others pid s =
  let me = (Identity.of_pid 0).user in
  if me <> 0 then
    ignore (Domain.spawn (fun () ->
        let ps = try Mynos.processes () with Mynos.Error _ -> [] in
        let rec tree p = p :: List.concat_map (fun (q : Mynos.process) -> if q.parent = p then tree q.p_pid else []) ps in
        List.iter (fun p -> if (Identity.of_pid p).user <> me then
                      try Users.call (Users.Signal (p, s)) with _ -> ()) (tree pid)))

let key k =
  if (k = "\003" || k = "\026" || k = "\028") && !isig && !foreground < 0 then begin
    (* a group: it stays in front, and its shell does the rest *)
    if k <> "\028" then output (if k = "\003" then "^C\r\n" else "^Z\r\n");
    line := ""; cur := 0; Buffer.clear input;
    (* a read of one that handles SIGINT ends: EINTR *)
    if k = "\003" then
      pending := List.filter (fun p ->
          not (Jobs.group p.caller = - !foreground && Mynos.process_flags p.caller land 0x800 <> 0
               && (sent p.chn (Console.error_reply "interrupted"); true))) !pending;
    Jobs.signal_group (- !foreground) (match k with "\003" -> 2 | "\026" -> 20 | _ -> 3)
  end else
  if (k = "\003" || k = "\026") && !isig && !foreground > 0 then begin
    (* Ctrl-C, Ctrl-Z: the program sh waits for, and all it started, end or
       stop *)
    let pid = !foreground in
    (* a program that handles SIGINT goes on, its reads ended (EINTR), and is
       still the one in front; a second Ctrl-C within a second ends it *)
    let own = k = "\003" && Mynos.process_flags pid land 0x800 <> 0 in
    let again = own && fst !last_int = pid && Mynos.uptime () -. snd !last_int < 1. in
    if own then last_int := (pid, Mynos.uptime ());
    if not own || again then foreground := 0;
    output (if k = "\003" then "^C\r\n" else "^Z\r\n");
    line := ""; cur := 0; Buffer.clear input;
    if k = "\003" then begin
      if own && not again then
        pending := List.filter (fun p ->
            not (p.caller = pid && (sent p.chn (Console.error_reply "interrupted"); true))) !pending;
      (try if again then Jobs.kill pid else Jobs.interrupt pid with Mynos.Error _ -> ());
      (* what runs here as another user (sudo): the system sends it *)
      others pid 2
    end
    else begin
      stopped := (pid, (!canon, !echo, !isig, !vmin, !vtime))
                 :: List.filter (fun (p, _) -> p <> pid && Mynos.process_info p <> None) !stopped;
      canon := true; echo := true; vmin := 1; vtime := 0;
      (try Jobs.stop pid with Mynos.Error _ -> ());
      others pid 19;
      (* those that ended while held go *)
      pending := List.filter (fun p ->
          if Jobs.is_stopped p.caller then p.held <- true;
          not (p.held && Mynos.process_flags p.caller land 0x100 = 0 && (reply p.chn ""; true))) !pending
    end
  end else
  if not !canon then begin
    (* as the program's modes say: the cursor keys' application mode *)
    Buffer.add_string input (Vt.key k);
    if !echo && k <> "" && k.[0] >= ' ' then output k
  end else
    match k with
    | "\027[A" | "\027OA" | "\016" -> browse (-1)          (* Up, Ctrl-P *)
    | "\027[B" | "\027OB" | "\014" -> browse 1             (* Down, Ctrl-N *)
    | "\027[D" | "\027OD" ->                               (* Left *)
      if !cur > 0 then (cur := char_before !cur; echo_out "\b")
    | "\027[C" | "\027OC" ->                               (* Right *)
      let upto = char_after !cur in
      echo_out (String.sub !line !cur (upto - !cur)); cur := upto
    | "\027[H" | "\027OH" | "\027[1~" | "\027[7~" | "\001" ->  (* Home, Ctrl-A *)
      echo_out (String.make (cells (String.sub !line 0 !cur)) '\b'); cur := 0
    | "\027[F" | "\027OF" | "\027[4~" | "\027[8~" | "\005" ->  (* End, Ctrl-E *)
      echo_out (String.sub !line !cur (String.length !line - !cur));
      cur := String.length !line
    | "\027[3~" -> delete_range !cur (char_after !cur)     (* Delete *)
    | _ when k <> "" && k.[0] = '\027' -> ()   (* no other editing keys *)
    | _ ->
      (* typed or pasted: whole characters at a time *)
      let n = String.length k in
      let i = ref 0 in
      while !i < n do
        let c = k.[!i] in
        let len =
          let b = Char.code c in
          if b land 0xE0 = 0xC0 then 2 else if b land 0xF0 = 0xE0 then 3
          else if b land 0xF8 = 0xF0 then 4 else 1 in
        let len = min len (n - !i) in
        (match c with
         | '\r' | '\n' ->
           echo_out (String.sub !line !cur (String.length !line - !cur));
           echo_out "\r\n";
           let typed = !line in
           if !echo && remember typed then append_history typed;
           lines_pos := !lines_count;
           give ~newline:true
         | '\127' | '\b' ->
           if !cur > 0 then begin
             let from = char_before !cur in
             echo_out "\b";
             delete_range from !cur
           end
         | '\004' -> if !line = "" then eof := true else give ~newline:false
         | c when Char.code c < 0x20 -> ()
         | _ -> insert (String.sub k !i len));
        i := !i + len
      done

let () =
  let me = Mynos.getpid () in
  let name = Printf.sprintf "term%d" me in
  let port = Mynos.register name in
  let display = Display.connect () in
  (* the grid, as much of 80 x 25 as the screen has room for in this font *)
  let room () = match Display.screen_size display with
    | sw, sh -> ((sw - 2 * margin - bar_w) / !cw, (sh - 46 - 2 * margin) / !ch)
    | exception _ -> (max_int / 4, max_int / 4) in
  (* the grid wanted (80 x 25, or the user's last resize): given back when
     a smaller font makes room again *)
  let wanted = ref (!cols, !rows) in
  (let rc, rr = room () in resize (min !cols rc) (min !rows rr));
  let w = Display.window ~display ~title:"Terminal" (!cols * !cw + 2 * margin + bar_w) (height ()) in
  window := Some w;
  (* resizable, down to 20 x 5 *)
  (try Display.set_resizable w (20 * !cw + 2 * margin + bar_w) (5 * !ch + 2 * margin)
   with Ipc.Remote_error _ -> ());
  Gfx.fill w.Display.pixels 0 0 w.pixels.Gfx.width w.pixels.Gfx.height default_bg;
  (* the terminal's answers (DSR, DA) are the program's input; OSC 0 and 2
     name the window (under the lock: the service's domain writes) *)
  Vt.reply := (fun s -> Buffer.add_string input s);
  Vt.onlcr := true;                    (* as MyNOS's tcgetattr says, until a mode says otherwise *)
  Vt.set_title := (fun t ->
      match !window with
      | Some w -> (try Display.set_title w (if t = "" then "Terminal" else t) with _ -> ())
      | None -> ());
  Mutex.lock lock; render (); Mutex.unlock lock;
  ignore (Domain.spawn (fun () -> serve port));
  let env = Array.append
      (Array.of_list (List.filter (fun kv ->
           not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv)
                  [ "MYNOS_CONSOLE"; "MYNOS_STDIN"; "MYNOS_STDOUT"; "MYNOS_STDERR" ]))
           (Array.to_list (Mynos.environment ()))))
      [| "MYNOS_CONSOLE=" ^ name; "PATH=/usr/local/bin:/bin:/sbin"; "HOME=" ^ Users.home (); "OCAMLLIB=/lib/ocaml";
         (* what this terminal is (gui/vt.ml): its terminfo entry *)
         "TERM=xterm-256color" |] in
  (* a login shell: it starts in the user's home *)
  let child = Mynos.spawn ~env "ocamlrun" [| "ocamlrun"; "/bin/sh.byte"; "-l" |] in
  let alive () = match Mynos.process_info child with
    | Some i -> i.Mynos.alive | None -> false | exception Mynos.Error _ -> false in
  let current () = match !window with Some w -> w | None -> w in
  (* the window made the grid's size again; the program in front, and all
     it started, told if the grid changed (SIGWINCH) *)
  let refit nc nr =
    let before = (!cols, !rows) in
    resize nc nr;
    if (!cols, !rows) <> before && !foreground <> 0 then (try Jobs.resized !foreground with Mynos.Error _ -> ());
    match Display.resize (current ()) (!cols * !cw + 2 * margin + bar_w) (height ()) with
    | w' ->
      window := Some w';
      Gfx.fill w'.Display.pixels 0 0 w'.pixels.Gfx.width w'.pixels.Gfx.height default_bg;
      drawn_bar := (-1, -1);
      drawn_cursor := (-1, -1);
      all_dirty := true
    | exception (Ipc.Remote_error _ | Mynos.Error _) -> () in
  (* the font a size larger (1), smaller (-1), the default (0): the grid
     wanted, as far as the screen allows, the window resized; kept for the
     next terminals *)
  let zoom dir =
    let now = Uifont.size !font in
    let target =
      if dir = 0 then Uifont.default_size
      else if dir > 0 then Option.value ~default:now (Array.find_opt (fun s -> s > now) sizes)
      else Option.value ~default:now (List.find_opt (fun s -> s < now) (List.rev (Array.to_list sizes))) in
    if target <> now then begin
      font := Uifont.cells target;
      cw := Uifont.cell_w !font; ch := Uifont.cell_h !font;
      (try Display.set_resizable (current ()) (20 * !cw + 2 * margin + bar_w) (5 * !ch + 2 * margin)
       with Ipc.Remote_error _ | Mynos.Error _ -> ());
      let rc, rr = room () and wc, wr = !wanted in
      refit (min wc rc) (min wr rr);
      (try Save.file font_file (fun oc -> Printf.fprintf oc "font %d\n" target) with Sys_error _ -> ())
    end in
  let right_was = ref false in
  (* the left button: a drag selects, a double click a word; copied when
     let go *)
  let left_was = ref false and dragging = ref false and word = ref false in
  let press_xy = ref (0, 0) and last_press = ref 0. in
  let point x y =
    let r = max 0 (min (!rows - 1) ((y - margin) / !ch)) in
    let c = max 0 (min !cols ((x - margin + !cw / 2) / !cw)) in
    (!scrolled + r - !view, c) in
  (* a program that asked for the mouse (Vt.mouse_mode) gets it: presses,
     releases, drags, the wheel; selecting is then not ours *)
  let reported = ref 0 in
  let to_program () = !mouse_mode > 0 && not !canon && !view = 0 in
  let cell x y = (max 0 (min (!rows - 1) ((y - margin) / !ch)), max 0 (min (!cols - 1) ((x - margin) / !cw))) in
  let report x y buttons =
    let r, c = cell x y in
    let send ~button ~release ~motion =
      Option.iter (Buffer.add_string input) (Vt.mouse_report ~button ~release ~motion r c) in
    let pressed = buttons land lnot !reported and let_go = !reported land lnot buttons in
    let id b = match b with 1 -> 0 | 4 -> 1 | _ -> 2 in
    List.iter (fun b -> if pressed land b <> 0 then send ~button:(id b) ~release:false ~motion:false) [ 1; 4; 2 ];
    List.iter (fun b -> if let_go land b <> 0 then send ~button:(id b) ~release:true ~motion:false) [ 1; 4; 2 ];
    if pressed = 0 && let_go = 0 then
      send ~button:(if buttons land 1 <> 0 then 0 else if buttons land 4 <> 0 then 1
                    else if buttons land 2 <> 0 then 2 else 3) ~release:false ~motion:true;
    reported := buttons;
    serve_reads () in
  let mouse x y buttons =
    if to_program () && x < bar_x () then report x y buttons else
    let down = buttons land 1 <> 0 in
    if down && not !left_was && x < bar_x () then begin
      let now = Mynos.uptime () and (lx, ly) = !press_xy in
      let double = now -. !last_press < 0.4 && abs (x - lx) < 5 && abs (y - ly) < 5 in
      last_press := now; press_xy := (x, y);
      dragging := false; word := false;
      if !sel_shown then (sel_shown := false; all_dirty := true);
      let (id, _) = point x y in
      if double then begin
        (* the word under the pointer: what is not a space nor a bracket *)
        let line = line_of id in
        let i = max 0 ((x - margin) / !cw) in
        let is_word j = j < Array.length line
                        && not (List.mem line.(j).c [ " "; "("; ")"; "["; "]"; "{"; "}"; "<"; ">";
                                                      "\""; "'"; ","; ";"; "`" ]) in
        if is_word i then begin
          let a = ref i and b = ref (i + 1) in
          while !a > 0 && is_word (!a - 1) do decr a done;
          while is_word !b do incr b done;
          sel_a := Some (id, !a); sel_b := (id, !b); sel_shown := true; word := true;
          all_dirty := true;
          Clipboard.set (selection_text ())
        end
      end else begin
        sel_a := Some (point x y); sel_b := point x y
      end
    end else if down && !left_was && not !word && !sel_a <> None then begin
      let (px, py) = !press_xy in
      if abs (x - px) >= 4 || abs (y - py) >= 4 then begin
        (* above or below the grid: the view follows *)
        if y < margin then set_view (!view + 1)
        else if y >= height () - margin then set_view (!view - 1);
        dragging := true; sel_shown := true;
        sel_b := point x y; all_dirty := true
      end
    end else if not down && !left_was && !dragging then begin
      dragging := false;
      let s = selection_text () in
      if s <> "" then Clipboard.set s
    end;
    left_was := down in
  let rec loop () =
    match Display.next_event ~timeout:0.1 (current ()) with
    | Display.Close -> ()
    | ev ->
      Mutex.lock lock;
      (match ev with
       (* Ctrl+= (Ctrl++), Ctrl+-, Ctrl+0, as consoled sends them (CSI u):
          the font's size, whatever the program's mode *)
       | Display.Key ("\027[61;5u" | "\027[61;6u" | "\027[43;5u" | "\027[43;6u") -> zoom 1
       | Display.Key "\027[45;5u" -> zoom (-1)
       | Display.Key "\027[48;5u" -> zoom 0
       | Display.Key "\027[45;6u" -> set_view 0; key "\031"    (* Ctrl+Shift+-: Ctrl-_, as xterm's *)
       | Display.Key k -> set_view 0; key k
       | Display.Focus f -> focused := f
       | Display.Wheel n when to_program () ->
         (* the wheel's notches, to the program: buttons 64 (up) and 65 *)
         let r, c = (!row, !col) in
         for _ = 1 to abs n do
           Option.iter (Buffer.add_string input)
             (Vt.mouse_report ~button:(if n < 0 then 64 else 65) ~release:false ~motion:false r c)
         done
       | Display.Wheel n -> set_view (!view - 3 * n)
       | Display.Mouse { buttons; _ } when buttons land 2 <> 0 && not !right_was && not (to_program ()) ->
         (* a right click pastes the clipboard (the system's), as if typed;
            bracketed, if the program asked *)
         right_was := true;
         let s = Clipboard.get () in
         if s <> "" then begin
           set_view 0;
           if !canon then key s else Buffer.add_string input (Vt.paste s)
         end
       | Display.Resize (nw, nh) ->
         (* the grid that fits, and the window at its exact size *)
         refit ((nw - 2 * margin - bar_w) / !cw) ((nh - 2 * margin) / !ch);
         wanted := (!cols, !rows)
       | Display.Mouse { x; y; buttons } when buttons land 1 <> 0 && x >= bar_x () && !hist_len > 0 ->
         (* the bar: the thumb follows the pointer *)
         let th = max 24 (height () * !rows / (!rows + !hist_len)) in
         let room = max 1 (height () - th) in
         set_view (!hist_len - (y - th / 2) * !hist_len / room)
       | _ -> ());
      (match ev with Display.Mouse { buttons; _ } when buttons land 2 = 0 -> right_was := false | _ -> ());
      (match ev with Display.Mouse { x; y; buttons } -> mouse x y buttons | _ -> ());
      serve_reads ();
      render ();
      Mutex.unlock lock;
      if ev = Display.Tick && not (alive ()) then () else loop ()
    | exception _ -> () in
  loop ();
  (* closed with sh still running: a hang-up. sh and what it started (a
     program in the foreground, jobs started with &) end with the
     terminal; what has left the tree (a service an agent started, whose
     parent has ended) stays *)
  if alive () then begin
    let ps = try Mynos.processes () with Mynos.Error _ -> [] in
    let rec tree pid =
      pid :: List.concat_map (fun (p : Mynos.process) ->
          if p.parent = pid then tree p.p_pid else []) ps in
    List.iter (fun pid -> try Mynos.kill pid with Mynos.Error _ -> ()) (tree child)
  end;
  Display.destroy (current ());
  exit 0
