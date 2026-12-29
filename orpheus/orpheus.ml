(* Orpheus: MyNOS's media player (doc/decisions/media.md, choice 12).
   Music and the videos mediad decodes, from the disks.

     orpheus FILE          FILE, playing, its folder the list
     orpheus LIST.m3u      a playlist (M3U), played from its first
     orpheus [FOLDER]      the folder's media (your home by default), to choose
     orpheus --check FILE  FILE played without a window: its format, a
                           picture of its video, its end (the tests)

   Space plays or pauses, S stops, N and P (or Page Down and Up) the next
   and the previous, Left and Right go five seconds back or on, Up and
   Down change the volume, L shows the list, F the video alone, O opens a
   file or a playlist, Q quits. At its end, the next of the list plays. *)

(* the home of who runs this program (login's HOME); /home/user on a MyNOS
   of one user, from before *)
let home = match Sys.getenv_opt "HOME" with
  | Some h when h <> "" && h.[0] = '/' -> h
  | _ -> "/home/user"

let width = 720 and height = 480
let bar = 76                 (* the controls, below *)
let list_w = 260             (* the folder's list, at the left, beside a video *)

type state = {
  p : Player.t;
  mutable folder : string;              (* the list's: its folder's, or its playlist's *)
  mutable list_name : string;           (* what the list is: the folder, or the playlist *)
  mutable items : (string * string) list;  (* the list: each file's path and its label *)
  mutable advance : bool;               (* at its end, the next of the list *)
  mutable show_list : bool;
  mutable full : bool;                  (* the video alone, no controls *)
  mutable picker_asked : bool;
  bars : float array;                   (* the spectrum's bars, as drawn: they fall slowly *)
}

let load_folder st dir =
  st.folder <- dir;
  st.list_name <- dir;
  st.items <- List.map (fun n -> (Gui.join dir n, n))
      (Core.media_of (List.map (fun e -> (e.Gui.name, e.Gui.is_dir)) (try Gui.entries dir with _ -> [])))

(* a playlist (M3U): its entries, labelled by their titles, else their
   files' names *)
let load_playlist st path =
  match In_channel.with_open_bin path In_channel.input_all with
  | text ->
    st.folder <- Filename.dirname path;
    st.list_name <- path;
    st.items <- List.map (fun (f, t) -> (f, match t with Some t -> t | None -> Filename.basename f))
        (Core.parse_m3u ~dir:(Filename.dirname path) text)
  | exception Sys_error m -> st.p.Player.error <- m

let rec play_file st path =
  if Core.is_playlist path then begin
    load_playlist st path;
    match st.items with (f, _) :: _ -> play_file st f | [] -> ()
  end else begin
    Player.open_file st.p path;
    st.advance <- true;
    (* (its folder the list, unless it is in the list already) *)
    if not (List.exists (fun (f, _) -> f = path) st.items) then load_folder st (Filename.dirname path)
  end

(* the next (d 1) or the previous (d -1) of the list: true if there is one *)
let neighbour st d =
  match Core.step (List.map fst st.items) st.p.Player.path d with
  | Some f -> play_file st f; true
  | None -> false

let state_text = function
  | Media.Idle -> "Ready" | Media.Playing -> "Playing" | Media.Paused -> "Paused"
  | Media.Ended -> "Ended" | Media.Seeking -> "Seeking" | Media.Failed m -> m

(* ---- the window ---- *)

(* (another machine's screen: its pictures are seen later) *)
let far = Display.name () <> "display"

let frame ui st =
  let g = ui.Gui.g in
  let w = Gui.width ui and h = Gui.height ui in
  let p = st.p in
  let status = Player.status p in
  let playing = match status with Some (Media.Playing, _, _) -> true | _ -> false in
  (* (play: from the start again once it has ended) *)
  let replay () =
    (match status with Some (Media.Ended, _, _) -> Player.seek p 0. | _ -> ());
    st.advance <- true;
    Player.play p in
  (* (at its end, once: the next of the list, if there is one) *)
  (match status with
   | Some (Media.Ended, _, _) when st.advance -> st.advance <- false; ignore (neighbour st 1)
   | _ -> ());
  let is_video = match p.Player.video with Some (c, _, _) -> c <> "" | None -> false in
  let controls = not (st.full && is_video) in
  let bar_h = if controls then bar else 0 in
  let main_h = h - bar_h in
  let list_on = st.show_list && st.items <> [] && controls in
  let lx = if list_on then list_w else 0 in
  (* the picture, or the file's name *)
  Gfx.fill g lx 0 (w - lx) main_h (if is_video then 0x000000 else 0x23272B);
  (* (a video in a display layer: shown by the display controller, the
     window drawn for its time and controls only) *)
  let in_layer = ref false in
  if is_video then begin
    match p.Player.video with
    | Some (_, vw, vh) ->
      let x, y, fw, fh = Core.fit ~w:vw ~h:vh ~bw:(w - lx) ~bh:main_h in
      let layered = Player.layer p ui.Gui.window ~x:(lx + x) ~y ~w:fw ~h:fh in
      (* (the ring kept with a layer too: mediad says in it where each
         picture went; one in the ring, the layer having failed, drawn) *)
      (match Player.picture p ~w:fw ~h:fh with
       | Some (ring, row, rw, rh, _) when not (layered && Player.picture_in_layer p) ->
         if far then Media.vring_drawn ring;
         Gfx.blit ring 0 row g (lx + x) y (min rw fw) (min rh fh)
       | _ -> ());
      if layered && Player.picture_in_layer p then in_layer := true
    | None -> ()
  end else ignore (Player.layer p ui.Gui.window ~x:0 ~y:0 ~w:0 ~h:0);
  (* (a video playing: a frame every 60th of a second, unless the display
     controller shows it; else four a second) *)
  Gui.set_tick (if playing && is_video && not !in_layer then Some (1. /. 60.)
                else if playing && not !in_layer then Some (1. /. 30.) else Some 0.25);
  if not is_video then begin
    let cx = lx + 24 in
    if p.Player.path = "" then
      ignore (Gfx.text g cx 40 "No file: choose one (O, or the list)" 0xB0BEC5)
    else begin
      (* its title (its tags', else its file's name), its artist and album *)
      let tags = match p.Player.tags with Some t -> t | None -> { Media.title = ""; artist = ""; album = "" } in
      let title = if tags.Media.title <> "" then tags.Media.title
        else Filename.remove_extension (Filename.basename p.Player.path) in
      let max = (w - cx - 16) / Gfx.char_w in
      ignore (Gfx.text ~bold:true ~max g cx 40 title 0xFFFFFF);
      let by = String.concat " — " (List.filter (( <> ) "") [ tags.Media.artist; tags.Media.album ]) in
      if by <> "" then ignore (Gfx.text ~max g cx 62 by 0xE0E0E0);
      let dy = if by <> "" then 22 else 0 in
      let fmt = match p.Player.info with
        | Some i ->
          let c = String.uppercase_ascii i.Media.container and k = String.uppercase_ascii i.Media.codec in
          Printf.sprintf "%s, %d Hz, %s" (if c = k then c else c ^ ", " ^ k) i.Media.rate
                      (match i.Media.channels with 1 -> "mono" | 2 -> "stereo" | n -> string_of_int n ^ " channels")
        | None -> "" in
      ignore (Gfx.text ~max g cx (64 + dy) fmt 0xB0BEC5);
      ignore (Gfx.text ~max g cx (84 + dy) (Filename.dirname p.Player.path) 0x78909C);
      (* the spectrum (Orpheus 4): mediad's bands, each bar falling slowly *)
      let bands = if playing then Player.spectrum p else "" in
      let n = Array.length st.bars in
      Array.iteri (fun i v ->
          let x = if i < String.length bands then float (Char.code bands.[i]) /. 255. else 0. in
          st.bars.(i) <- Float.max x (v *. 0.86)) st.bars;
      let top = 120 + dy and bottom = main_h - 20 in
      let bw = (w - cx - 24) / n in
      if bottom - top > 40 && bw >= 3 then
        Array.iteri (fun i v ->
            let hh = int_of_float (v *. float (bottom - top)) in
            let x = cx + i * bw in
            (* (low bars blue, high ones lighter) *)
            let c = Gfx.mix 0x2E7DB8 0x9FD3FF (float i /. float n) in
            if hh > 0 then Gfx.fill g x (bottom - hh) (bw - 2) hh c) st.bars
    end
  end;
  (* the folder's list *)
  if list_on then begin
    Gfx.fill g 0 0 list_w main_h Gui.background;
    ignore (Gfx.text ~max:((list_w - 16) / Gfx.char_w) g 8 6 st.list_name Gui.muted);
    Gui.scroll ui 1 0 26 list_w (main_h - 26) (fun top ->
        List.iteri (fun i (path, label) ->
            if Gui.list_item ui 0 (top + i * 22) (list_w - 10) ~selected:(path = p.Player.path) label then
              play_file st path) st.items;
        List.length st.items * 22)
  end;
  (* the controls: the position, then the buttons *)
  if controls then begin
    let y0 = main_h in
    Gfx.fill g 0 y0 w bar_h Gui.panel_colour;
    let st_, t, dur = match status with Some (s, t, d) -> (s, t, d) | None -> (Media.Idle, 0., None) in
    (* the position's bar: a click goes there *)
    let px = 12 and pw = w - 24 and py = y0 + 10 in
    Gfx.fill g px py pw 8 0xCFD8DC;
    (match dur with
     | Some d when d > 0. ->
       let fw = int_of_float (float pw *. Float.min 1. (t /. d)) in
       Gfx.fill g px py fw 8 Gui.accent;
       if ui.Gui.clicked && Gui.hovered ui px (py - 4) pw 16 then
         Player.seek p (d *. float (ui.Gui.mx - px) /. float pw)
     | _ -> ());
    let by = y0 + 30 in
    if Gui.button ui 12 by 64 "Open" then
      Gui.open_file_picker ~title:"A media file, or a playlist" ~dir:(if p.Player.path <> "" then p.Player.path else st.folder)
        ~filter:(fun n -> Core.is_media n || Core.is_playlist n) 1;
    (* (Pause while it plays, or is about to: asked, its bytes not in yet) *)
    let label = if playing || (p.Player.want_play && (st_ = Media.Idle || st_ = Media.Seeking) && p.Player.session <> None)
      then "Pause" else "Play" in
    if Gui.button ui 82 by 34 "|<" then ignore (neighbour st (-1));
    if Gui.button ui 122 by 70 label then (if label = "Pause" then Player.pause p else replay ());
    if Gui.button ui 198 by 34 ">|" then ignore (neighbour st 1);
    if Gui.button ui 238 by 60 "Stop" then Player.stop p;
    if Gui.button ui 304 by 54 "List" then st.show_list <- not st.show_list;
    let msg = if p.Player.error <> "" then p.Player.error else state_text st_ in
    let times = Printf.sprintf "%s / %s" (Core.time_text (Some t)) (Core.time_text dur) in
    let tx = 370 in
    ignore (Gfx.text g tx (by + 5) times Gui.foreground);
    let vx = w - 150 in
    ignore (Gfx.text ~max:(max 0 ((vx - tx - 16) / Gfx.char_w - String.length times - 2)) g
              (tx + (String.length times + 2) * Gfx.char_w) (by + 5) msg
              (if p.Player.error <> "" then 0xC62828 else Gui.muted));
    (* the volume *)
    if Gui.button ui vx by 26 "-" then Player.set_volume p (Core.volume_step p.Player.volume (-10));
    Gfx.fill g (vx + 32) (by + 9) 80 8 0xCFD8DC;
    Gfx.fill g (vx + 32) (by + 9) (p.Player.volume * 80 / 100) 8 Gui.accent;
    if ui.Gui.clicked && Gui.hovered ui (vx + 32) by 80 26 then
      Player.set_volume p (max 0 (min 100 ((ui.Gui.mx - vx - 32) * 100 / 80)));
    if Gui.button ui (vx + 118) by 26 "+" then Player.set_volume p (Core.volume_step p.Player.volume 10)
  end;
  (* the keys *)
  let pos () = match status with Some (_, t, _) -> t | None -> 0. in
  List.iter (function
      | "q" | "Q" -> Player.close p; raise Gui.Quit
      | " " -> if playing then Player.pause p else replay ()
      | "s" | "S" -> Player.stop p
      | "l" | "L" -> st.show_list <- not st.show_list
      | "f" | "F" -> st.full <- not st.full
      | "o" | "O" -> Gui.open_file_picker ~title:"A media file, or a playlist" ~dir:st.folder
                       ~filter:(fun n -> Core.is_media n || Core.is_playlist n) 1
      | "n" | "N" | "\027[6~" -> ignore (neighbour st 1)
      | "p" | "P" | "\027[5~" -> ignore (neighbour st (-1))
      | "\027[D" -> Player.seek p (Float.max 0. (pos () -. 5.))
      | "\027[C" -> Player.seek p (pos () +. 5.)
      | "\027[A" -> Player.set_volume p (Core.volume_step p.Player.volume 10)
      | "\027[B" -> Player.set_volume p (Core.volume_step p.Player.volume (-10))
      | _ -> ()) ui.Gui.keys;
  (match Gui.file_picker ui 1 with
   | Some (Gui.Picked path) -> play_file st path
   | Some Gui.Cancelled | None -> ());
  st

(* ---- without a window: the tests ---- *)

let check path =
  let p = Player.create () in
  Player.open_file p path;
  let say fmt = Printf.ksprintf (fun s -> print_endline ("orpheus: " ^ s)) fmt in
  let t0 = Unix.gettimeofday () in
  let told_info = ref false and told_picture = ref false and told_spectrum = ref false in
  let rec loop () =
    if p.Player.error <> "" then (say "%s: %s" (Filename.basename path) p.Player.error; exit 1);
    match Player.status p with
    | None -> say "%s: no session" (Filename.basename path); exit 1
    | Some (st, t, dur) ->
      (match p.Player.info with
       | Some i when not !told_info ->
         told_info := true;
         say "%s: %s %d Hz, %d channels, %s" (Filename.basename path) i.Media.codec i.Media.rate i.Media.channels
           (match dur with Some d -> Printf.sprintf "%.2f s" d | None -> "duration unknown");
         (match p.Player.video with
          | Some (c, w, h) when c <> "" -> say "video %s %dx%d" c w h
          | _ -> ());
         (match p.Player.tags with
          | Some { Media.title; artist; album } when title ^ artist ^ album <> "" ->
            say "%s by %s, from %s" title artist album
          | _ -> ())
       | _ -> ());
      (match p.Player.video with
       | Some (c, w, h) when c <> "" && not !told_picture ->
         let _, _, fw, fh = Core.fit ~w ~h ~bw:160 ~bh:120 in
         (match Player.picture p ~w:fw ~h:fh with
          | Some (_, _, _, _, seq) when seq > 0 -> told_picture := true; say "a picture shown (%dx%d)" fw fh
          | _ -> ())
       | _ -> ());
      (* (the spectrum a moment in: its loudest band) *)
      (if st = Media.Playing && t >= 0.2 && not !told_spectrum then begin
         let b = Player.spectrum p in
         if String.length b = 32 && String.exists (fun c -> c <> '\000') b then begin
           told_spectrum := true;
           let best = ref 0 in
           String.iteri (fun i c -> if Char.code c > Char.code b.[!best] then best := i) b;
           say "spectrum: the loudest band %d of 32" !best
         end
       end);
      match st with
      | Media.Ended -> say "ended at %.1f s" t; Player.close p
      | Media.Failed m -> say "failed: %s" m; exit 1
      | _ when Unix.gettimeofday () -. t0 > 60. -> say "still %s at %.1f s after a minute" (state_text st) t; exit 1
      | _ -> Thread.delay 0.1; loop () in
  loop ()

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "--check"; path ] -> check path
  | args ->
    let p = Player.create () in
    let st = { p; folder = home; list_name = home; items = []; advance = false; show_list = true; full = false;
               picker_asked = false; bars = Array.make 32 0. } in
    (match args with
     | [ a ] when (try Sys.is_directory a with Sys_error _ -> false) -> load_folder st a
     | [ a ] -> play_file st a; st.show_list <- Core.is_playlist a
     | [] ->
       (* (no media in the home: the package's sample, to play at once) *)
       load_folder st home;
       if st.items = [] && (try Sys.is_directory "/usr/local/pkg/orpheus/samples" with Sys_error _ -> false) then
         load_folder st "/usr/local/pkg/orpheus/samples"
     | _ -> prerr_endline "usage: orpheus [FILE | FOLDER] | orpheus --check FILE"; exit 2);
    if far then Gui.frame_hook := Some (fun _ _ shown -> Media.vrings_seen shown);
    Gui.run ~scale:false ~title:"Orpheus" ~tick:0.25 ~resizable:(460, 260) width height st frame;
    Player.close p
