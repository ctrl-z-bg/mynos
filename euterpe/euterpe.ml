(* Euterpe, a digital audio workstation (doc/decisions/daw.md): its
   window. The core (Wav, Edit, Mix, Meter, Peaks) has no input or output;
   this draws the project and takes the user's hands on it.

     euterpe                 a demo project (a gig's recording, made up)
     euterpe FILE.wav ...    those files, a track each *)

open Edit

(* ---- colours: a dark studio's ---- *)
let c_bg = 0x16191D
let c_panel = 0x22272E
let c_panel_hi = 0x2C323A
let c_line = 0x0E1013
let c_text = 0xD8DEE6
let c_dim = 0x8A95A3
let c_lane = 0x1C2026
let c_lane_alt = 0x1F242A
let c_clip = 0x2B4F75
let c_clip_sel = 0x3F6E9E
let c_clip_head = 0x3A6EA5
let c_wave = 0x9CC9F5
let c_wave_sel = 0xE4F1FF
let c_play = 0xF29B38
let c_region = [| 0x5B8C5A; 0x8C6B5B; 0x5B6F8C; 0x8C5B85; 0x7F8C5B |]
let c_mute = 0xC9A227
let c_solo = 0x3FA34D
let c_meter_ok = 0x3FA34D
let c_meter_hot = 0xD9B23B
let c_meter_clip = 0xD94B3B

(* ---- sources: what the clips read ---- *)
type source = {
  sname : string;
  schannels : int;
  srate : int;
  sframes : int;
  peaks : Peaks.t;
  read : int -> int -> float array * int;
}

(* ---- the window's state ---- *)
type st = {
  mutable hist : history;
  sources : (int, source) Hashtbl.t;
  mutable zoom : float;              (* frames a pixel *)
  mutable first : int;               (* the frame at the timeline's left edge *)
  mutable sel : (int * int) option;  (* the selection: [a, b) *)
  mutable sel_tracks : int list;
  mutable selecting : int option;    (* a drag's start frame *)
  mutable playhead : int;
  mutable playing : float option;    (* when it started, and from where: [playhead] *)
  mutable play_from : int;
  mutable status : string;
  meter : Meter.t;
}

let project st = st.hist.now

(* ---- layout ---- *)
let header_w = 210
let transport_h = 46
let ruler_h = 22
let regions_h = 22
let track_h = 104
let status_h = 20

let timeline_y () = Gui.menu_bar_height + transport_h
let tracks_y () = timeline_y () + ruler_h + regions_h

(* ---- times ---- *)
let time_text rate f =
  let s = float f /. float rate in
  let h = int_of_float (s /. 3600.) and m = int_of_float (Float.rem (s /. 60.) 60.) in
  let sec = Float.rem s 60. in
  if h > 0 then Printf.sprintf "%d:%02d:%06.3f" h m sec else Printf.sprintf "%d:%06.3f" m sec

let short_time rate f =
  let s = f / rate in
  if s >= 3600 then Printf.sprintf "%d:%02d:%02d" (s / 3600) (s / 60 mod 60) (s mod 60)
  else Printf.sprintf "%d:%02d" (s / 60) (s mod 60)

(* a ruler's step: the first of these (seconds) at least 90 pixels apart *)
let ruler_step rate zoom =
  let steps = [ 0.1; 0.25; 0.5; 1.; 2.; 5.; 10.; 15.; 30.; 60.; 120.; 300.; 600.; 900.; 1800.; 3600. ] in
  let px s = s *. float rate /. zoom in
  match List.find_opt (fun s -> px s >= 90.) steps with Some s -> s | None -> 3600.

(* ---- drawing helpers ---- *)
let text ?(bold = false) ?(c = c_text) (g : Gfx.t) x y s = ignore (Gfx.text ~bold g x y s c)

(* a flat button of ours: [true] when clicked *)
let button ?(on = false) ?(on_colour = c_clip_head) (ui : Gui.ui) x y w h label =
  let hov = Gui.hovered ui x y w h in
  Gfx.fill ui.g x y w h (if on then on_colour else if hov then c_panel_hi else c_panel);
  Gfx.rect ui.g x y w h c_line;
  let tw = Gfx.cells label * Gfx.char_w in
  text ~bold:on ui.g (x + (w - tw) / 2) (y + (h - Gfx.char_h) / 2) label;
  hov && ui.clicked

(* a horizontal slider: its value in [lo, hi], changed while dragged *)
let slider (ui : Gui.ui) x y w ~lo ~hi ~centre v =
  let h = 10 in
  Gfx.fill ui.g x (y + 3) w 4 c_line;
  let px v = x + int_of_float ((v -. lo) /. (hi -. lo) *. float (w - 1)) in
  if centre then Gfx.fill ui.g (px ((lo +. hi) /. 2.)) (y + 1) 1 8 c_dim;
  Gfx.fill ui.g (px v - 3) y 7 h c_text;
  let px0, py0 = ui.press in
  if ui.buttons land 1 <> 0 && px0 >= x - 4 && px0 < x + w + 4 && py0 >= y - 2 && py0 < y + h + 2 then
    lo +. (hi -. lo) *. Float.max 0. (Float.min 1. (float (ui.mx - x) /. float (w - 1)))
  else v

let db_of g = if g <= 0. then neg_infinity else 20. *. log10 g
let gain_of_db d = 10. ** (d /. 20.)

(* ---- the transport and the meters ---- *)
let draw_transport ui st =
  let g = ui.Gui.g and w = Gui.width ui and y = Gui.menu_bar_height in
  let p = project st in
  Gfx.fill g 0 y w transport_h c_panel;
  Gfx.fill g 0 (y + transport_h - 1) w 1 c_line;
  let by = y + 8 and bh = 30 in
  if button ui 10 by 40 bh "|<" then (st.playhead <- 0; st.playing <- None);
  let playing = st.playing <> None in
  if button ~on:playing ~on_colour:c_solo ui 54 by 64 bh (if playing then "Stop" else "Play") then begin
    if playing then st.playing <- None
    else (st.playing <- Some (Unix.gettimeofday ()); st.play_from <- st.playhead)
  end;
  (* the time *)
  Gfx.fill g 128 by 150 bh c_bg;
  Gfx.rect g 128 by 150 bh c_line;
  text ~bold:true ~c:c_play g 140 (by + 7) (time_text p.rate st.playhead);
  (* the zoom *)
  if button ui 292 by 30 bh "-" then st.zoom <- Float.min 1e6 (st.zoom *. 2.);
  if button ui 326 by 30 bh "+" then st.zoom <- Float.max 1. (st.zoom /. 2.);
  if button ui 360 by 46 bh "Fit" then begin
    let len = max 1 (length p) in
    st.zoom <- float len /. float (max 100 (w - header_w - 20)); st.first <- 0
  end;
  (* the master's meters: peak (L, R) and loudness *)
  let mx = w - 470 in
  let bar yy v =
    let bw = 220 in
    Gfx.fill g mx yy bw 8 c_bg;
    let d = db_of v in
    let frac = if d = neg_infinity then 0. else Float.max 0. (Float.min 1. ((d +. 60.) /. 60.)) in
    let n = int_of_float (frac *. float bw) in
    for i = 0 to n - 1 do
      let di = -60. +. 60. *. float i /. float bw in
      Gfx.fill g (mx + i) yy 1 8 (if di > -1. then c_meter_clip else if di > -9. then c_meter_hot else c_meter_ok)
    done;
    List.iter (fun db -> Gfx.fill g (mx + int_of_float ((db +. 60.) /. 60. *. float bw)) (yy - 2) 1 12 c_line) [ -48.; -36.; -24.; -18.; -12.; -6.; -3. ] in
  text ~c:c_dim g (mx - 18) (by - 2) "L";
  text ~c:c_dim g (mx - 18) (by + 14) "R";
  bar (by + 2) st.meter.Meter.peak_l;
  bar (by + 18) st.meter.Meter.peak_r;
  let fmt v = if v = neg_infinity then "  -- " else Printf.sprintf "%5.1f" v in
  let lx = mx + 234 in
  text ~c:c_dim g lx (by - 2) "M";
  text ~bold:true g (lx + 12) (by - 2) (fmt (Meter.momentary st.meter));
  text ~c:c_dim g (lx + 70) (by - 2) "S";
  text ~bold:true g (lx + 82) (by - 2) (fmt (Meter.short_term st.meter));
  text ~c:c_dim g (lx + 140) (by - 2) "I";
  text ~bold:true g (lx + 152) (by - 2) (fmt (Meter.integrated st.meter));
  text ~c:c_dim g lx (by + 16) "LUFS";
  text ~c:c_dim g (lx + 70) (by + 16) (Printf.sprintf "peak %s dB" (fmt (Meter.peak_db st.meter)))

(* ---- the ruler and the regions ---- *)
let frame_at st x = st.first + int_of_float (float (x - header_w) *. st.zoom)
let x_of st f = header_w + int_of_float (float (f - st.first) /. st.zoom)

let draw_ruler ui st =
  let g = ui.Gui.g and w = Gui.width ui and y = timeline_y () in
  let p = project st in
  Gfx.fill g 0 y w ruler_h c_panel;
  Gfx.fill g 0 (y + ruler_h - 1) w 1 c_line;
  text ~c:c_dim g 10 (y + 3) "Time";
  let step = ruler_step p.rate st.zoom in
  let step_f = max 1 (int_of_float (step *. float p.rate)) in
  let f = ref (st.first / step_f * step_f) in
  while x_of st !f < w do
    let x = x_of st !f in
    if x >= header_w then begin
      Gfx.fill g x (y + 12) 1 (ruler_h - 12) c_dim;
      text ~c:c_dim g (x + 3) (y + 3) (short_time p.rate !f)
    end;
    f := !f + step_f
  done;
  (* a click on the ruler: the playhead there *)
  if ui.clicked && Gui.hovered ui header_w y (w - header_w) ruler_h then st.playhead <- max 0 (frame_at st ui.mx);
  (* the regions' lane *)
  let ry = y + ruler_h in
  Gfx.fill g 0 ry w regions_h c_lane_alt;
  Gfx.fill g 0 (ry + regions_h - 1) w 1 c_line;
  text ~c:c_dim g 10 (ry + 3) "Regions";
  List.iteri (fun i r ->
      let x0 = max header_w (x_of st r.rstart) and x1 = min w (x_of st r.rend) in
      if x1 > x0 then begin
        let c = c_region.(i mod Array.length c_region) in
        Gfx.fill g x0 (ry + 2) (x1 - x0) (regions_h - 4) c;
        Gfx.with_clip x0 ry (x1 - x0) regions_h (fun () -> text ~bold:true g (x0 + 5) (ry + 3) r.rname)
      end)
    p.regions

(* ---- the tracks ---- *)
let draw_waveform g st (src : source) (c : clip) x0 x1 top h selected_cols =
  let chans = min 2 src.schannels in
  let lane_h = h / chans in
  for x = x0 to x1 - 1 do
    let fa = frame_at st x and fb = frame_at st (x + 1) in
    let a = c.src_start + (fa - c.at) and b = c.src_start + (fb - c.at) in
    let sel = selected_cols x in
    if sel then Gfx.fill g x top 1 h c_clip_sel;
    for ch = 0 to chans - 1 do
      let lo, hi = Peaks.range src.peaks ch a (max b (a + 1)) in
      let lo = lo *. c.gain and hi = hi *. c.gain in
      let mid = top + ch * lane_h + lane_h / 2 and half = float (lane_h / 2 - 1) in
      let clampf v = Float.max (-1.) (Float.min 1. v) in
      let y0 = mid - int_of_float (clampf hi *. half) and y1 = mid - int_of_float (clampf lo *. half) in
      Gfx.fill g x y0 1 (max 1 (y1 - y0 + 1)) (if sel then c_wave_sel else c_wave)
    done;
    if chans = 2 then Gfx.fill g x (top + lane_h) 1 1 c_clip_head
  done

let draw_tracks ui st =
  let g = ui.Gui.g and w = Gui.width ui and hgt = Gui.height ui in
  let p = project st in
  let y0 = tracks_y () in
  let bottom = hgt - status_h in
  let hist = ref st.hist in
  List.iteri (fun i tr ->
      let y = y0 + i * track_h in
      if y < bottom then begin
        Gfx.fill g header_w y (w - header_w) track_h (if i mod 2 = 0 then c_lane else c_lane_alt);
        (* its header *)
        Gfx.fill g 0 y header_w track_h c_panel;
        Gfx.fill g (header_w - 1) y 1 track_h c_line;
        Gfx.fill g 0 (y + track_h - 1) w 1 c_line;
        text ~bold:true g 10 (y + 8) tr.name;
        let set p' = hist := apply !hist p' in
        if button ~on:tr.mute ~on_colour:c_mute ui 10 (y + 30) 26 22 "M" then set (toggle_mute (!hist).now tr.tid);
        if button ~on:tr.solo ~on_colour:c_solo ui 40 (y + 30) 26 22 "S" then set (toggle_solo (!hist).now tr.tid);
        let d = Float.max (-60.) (db_of tr.volume) in
        text ~c:c_dim g 74 (y + 34) (Printf.sprintf "%+5.1f dB" d);
        let d' = slider ui 10 (y + 62) 186 ~lo:(-60.) ~hi:12. ~centre:false d in
        if d' <> d then hist := { !hist with now = set_volume (!hist).now tr.tid (gain_of_db d') };
        let pn = slider ui 10 (y + 82) 186 ~lo:(-1.) ~hi:1. ~centre:true tr.pan in
        if pn <> tr.pan then hist := { !hist with now = set_pan (!hist).now tr.tid pn };
        text ~c:c_dim g 150 (y + 34) (if Float.abs tr.pan < 0.01 then "C" else if tr.pan < 0. then Printf.sprintf "L%d" (int_of_float (-. tr.pan *. 100.)) else Printf.sprintf "R%d" (int_of_float (tr.pan *. 100.)));
        (* its clips *)
        Gfx.with_clip header_w y (w - header_w) (track_h - 1) (fun () ->
            List.iter (fun c ->
                let x0 = max header_w (x_of st c.at) and x1 = min w (x_of st (clip_end c)) in
                if x1 > x0 then begin
                  let top = y + 3 and h = track_h - 7 in
                  Gfx.fill g x0 top (x1 - x0) h c_clip;
                  Gfx.fill g x0 top (x1 - x0) 14 c_clip_head;
                  (match Hashtbl.find_opt st.sources c.source with
                   | Some src ->
                     text g (x0 + 4) (top - 1) src.sname;
                     let selected x = match st.sel with
                       | Some (a, b) -> List.mem tr.tid st.sel_tracks && frame_at st x >= a && frame_at st x < b
                       | None -> false in
                     draw_waveform g st src c x0 x1 (top + 14) (h - 14) selected
                   | None -> ());
                  Gfx.rect g x0 top (x1 - x0) h c_line
                end)
              tr.clips)
      end)
    p.tracks;
  st.hist <- !hist;
  (* selecting: a drag across the tracks *)
  let n = List.length p.tracks in
  let px, py = ui.press in
  let in_tracks x y = x >= header_w && y >= y0 && y < y0 + n * track_h in
  if ui.buttons land 1 <> 0 && in_tracks px py then begin
    let a = max 0 (frame_at st px) and b = max 0 (frame_at st ui.mx) in
    let t0 = (py - y0) / track_h and t1 = max 0 (min (n - 1) ((ui.my - y0) / track_h)) in
    let lo = min t0 t1 and hi = max t0 t1 in
    st.sel <- Some (min a b, max a b);
    st.sel_tracks <- List.filteri (fun i _ -> i >= lo && i <= hi) p.tracks |> List.map (fun t -> t.tid);
    st.playhead <- min a b
  end;
  (match st.sel with Some (a, b) when b - a < 2 -> st.sel <- None | _ -> ());
  (* the playhead *)
  let x = x_of st st.playhead in
  if x >= header_w && x < w then Gfx.fill g x (timeline_y ()) 1 (bottom - timeline_y ()) c_play

let draw_status ui st =
  let g = ui.Gui.g and w = Gui.width ui and h = Gui.height ui in
  let p = project st in
  Gfx.fill g 0 (h - status_h) w status_h c_panel;
  Gfx.fill g 0 (h - status_h) w 1 c_line;
  let sel = match st.sel with
    | Some (a, b) -> Printf.sprintf "Selection %s - %s (%s)" (time_text p.rate a) (time_text p.rate b) (time_text p.rate (b - a))
    | None -> "No selection: drag across a track" in
  text ~c:c_dim g 10 (h - status_h + 2) sel;
  let right = Printf.sprintf "%d Hz  %d tracks  %s" p.rate (List.length p.tracks) (if st.status = "" then "" else "  " ^ st.status) in
  text ~c:c_dim g (w - 10 - Gfx.cells right * Gfx.char_w) (h - status_h + 2) right

(* ---- the demo: a gig made up (its waveform only: no sound yet) ---- *)
let demo_source ~rate ~secs =
  let frames = rate * secs in
  let nb = (frames + Peaks.block - 1) / Peaks.block in
  let fine = Bigarray.Array1.create Bigarray.float32 Bigarray.c_layout (nb * 2 * 2) in
  (* songs: (start s, length s, loudness) with pauses and applause between *)
  let songs = [ (20, 245, 0.55); (290, 212, 0.7); (528, 301, 0.6); (860, 188, 0.8); (1075, 276, 0.5); (1380, 330, 0.75); (1735, 60, 0.3) ] in
  let rnd = Random.State.make [| 7 |] in
  for j = 0 to nb - 1 do
    let t = float (j * Peaks.block) /. float rate in
    let env = List.fold_left (fun e (s, l, a) ->
        let s = float s and l = float l in
        if t >= s && t < s +. l then
          let x = (t -. s) /. l in
          let shape = Float.min 1. (Float.min (x *. 12.) ((1. -. x) *. 20.)) in
          let beat = 0.75 +. 0.25 *. Float.abs (sin (t *. 7.3)) in
          let verse = 0.8 +. 0.2 *. sin (t /. 9.) in
          Float.max e (a *. shape *. beat *. verse)
        else if t >= s +. l && t < s +. l +. 6. then Float.max e 0.12 *. (1. -. (t -. s -. l) /. 6.)   (* applause *)
        else e) 0.004 songs in
    for c = 0 to 1 do
      let r = 0.55 +. 0.45 *. Random.State.float rnd 1. in
      let r' = 0.55 +. 0.45 *. Random.State.float rnd 1. in
      fine.{(j * 2 + c) * 2} <- -. env *. r;
      fine.{(j * 2 + c) * 2 + 1} <- env *. r'
    done
  done;
  let peaks = Peaks.of_fine ~channels:2 ~frames fine in
  { sname = "gig-2026-11-28.wav"; schannels = 2; srate = rate; sframes = frames; peaks;
    read = (fun _ n -> (Array.make (2 * n) 0., 2)) }

let demo () =
  let rate = 48000 in
  let sources = Hashtbl.create 4 in
  let gig = demo_source ~rate ~secs:1800 in
  Hashtbl.replace sources 1 gig;
  let p = empty rate in
  let p, t1 = add_track ~name:"Gig (stereo)" p in
  let p, _ = add_track ~name:"Audience" p in
  let p, _ = add_clip p t1 ~source:1 ~src_start:0 ~len:gig.sframes ~at:0 in
  let songs = Peaks.sounds ~gap:(rate * 4) ~min:(rate * 30) gig.peaks in
  let p = List.fold_left (fun (p, i) (a, b) -> (fst (add_region p ~name:(Printf.sprintf "Song %d" i) a b), i + 1)) (p, 1) songs |> fst in
  (p, sources)

(* ---- the window ---- *)
let menus = [ ("File", [ "Open audio..."; "Save project"; "Render selection..."; "Export regions..."; "Quit" ]);
              ("Edit", [ "Undo"; "Redo"; "Cut"; "Copy"; "Paste"; "Delete"; "Split at playhead" ]);
              ("Regions", [ "Find songs"; "Region from selection"; "Clear regions" ]);
              ("View", [ "Zoom in"; "Zoom out"; "Zoom to fit" ]) ]

let () =
  let p, sources = demo () in
  let st = { hist = start p; sources; zoom = 1.; first = 0; sel = None; sel_tracks = []; selecting = None;
             playhead = 0; playing = None; play_from = 0; status = "demo"; meter = Meter.create p.rate } in
  st.zoom <- float (length p) /. 1050.;
  Gui.run ~title:"Euterpe" ~tick:0.05 ~resizable:(900, 520) 1280 720 st (fun ui st ->
      Gfx.fill ui.g 0 0 (Gui.width ui) (Gui.height ui) c_bg;
      (match st.playing with
       | Some t0 -> st.playhead <- st.play_from + int_of_float ((Unix.gettimeofday () -. t0) *. float (project st).rate)
       | None -> ());
      if ui.wheel <> 0 then begin
        let shift, ctrl = Gui.modifiers ui in
        if ctrl || shift then begin
          let anchor = frame_at st ui.mx in
          st.zoom <- (if ui.wheel < 0 then Float.max 1. (st.zoom /. 1.25) else Float.min 1e6 (st.zoom *. 1.25));
          st.first <- max 0 (anchor - int_of_float (float (ui.mx - header_w) *. st.zoom))
        end else st.first <- max 0 (st.first + int_of_float (float (ui.wheel * 60) *. st.zoom))
      end;
      draw_transport ui st;
      draw_ruler ui st;
      draw_tracks ui st;
      draw_status ui st;
      (match Gui.menu_bar ui 1 menus with
       | Some (0, 4) -> raise Gui.Quit
       | Some (1, 0) -> st.hist <- undo st.hist
       | Some (1, 1) -> st.hist <- redo st.hist
       | Some (3, 0) -> st.zoom <- Float.max 1. (st.zoom /. 2.)
       | Some (3, 1) -> st.zoom <- Float.min 1e6 (st.zoom *. 2.)
       | Some (3, 2) -> st.zoom <- float (max 1 (length (project st))) /. float (max 100 (Gui.width ui - header_w - 20)); st.first <- 0
       | Some (_, _) -> st.status <- "not yet"
       | None -> ());
      st)
