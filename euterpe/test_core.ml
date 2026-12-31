(* Euterpe's core, checked on the host (make test): Wav, Edit, Mix, Meter *)
let failures = ref 0
let check name ok = if not ok then begin incr failures; Printf.printf "FAIL %s\n%!" name end
let near ?(eps = 1e-6) a b = Float.abs (a -. b) <= eps

(* ---- Wav ---- *)
(* (the mixing checks below count exact frames at clips' edges: the
   short fades of clickless edges off, but where they are checked) *)
let () = Mix.clickless := false

let () =
  let a = [| 0.; 0.5; -0.5; 1.; -1.; 0.25 |] in
  List.iter (fun (depth, name, eps) ->
      let body = Wav.encode ~dither:(fun () -> 0.5) depth a 0 6 in
      let file = Wav.header ~depth ~channels:2 ~rate:48000 ~frames:3 () ^ body in
      let read o l = if o >= String.length file then "" else String.sub file o (min l (String.length file - o)) in
      match Wav.parse ~read ~size:(Int64.of_int (String.length file)) with
      | Error e -> check (name ^ ": parsed (" ^ e ^ ")") false
      | Ok i ->
        check (name ^ ": channels, rate, frames") (i.channels = 2 && i.rate = 48000 && i.frames = 3);
        let out = Array.make 6 9. in
        Wav.decode i file i.data_offset 3 out 0;
        check (name ^ ": samples back") (Array.for_all2 (fun x y -> near ~eps x y) a out))
    [ (Wav.Pcm16, "16-bit", 1. /. 16000.); (Wav.Pcm24, "24-bit", 1. /. 4000000.); (Wav.Float32, "float", 0.) ];
  (* an RF64 header: its data size in ds64 *)
  let h = Wav.header ~depth:Wav.Pcm24 ~channels:2 ~rate:48000 ~frames:800_000_000 () in
  check "rf64: past 4 GB" (String.sub h 0 4 = "RF64");
  let read o l = if o >= String.length h then "" else String.sub h o (min l (String.length h - o)) in
  (match Wav.parse ~read ~size:(Int64.add (Int64.of_int (String.length h)) 4_800_000_000L) with
   | Ok i -> check "rf64: its frames from ds64" (i.frames = 800_000_000 && i.bits = 24)
   | Error e -> check ("rf64: parsed (" ^ e ^ ")") false);
  check "not a wav" (Result.is_error (Wav.parse ~read:(fun _ _ -> "hello world!") ~size:12L));
  let h = Wav.header ~rf64:true ~depth:Wav.Pcm16 ~channels:1 ~rate:8000 ~frames:4 () ^ "\001\000\002\000\003\000\004\000" in
  check "rf64 forced: small, read" (String.sub h 0 4 = "RF64" &&
    match Wav.parse ~read:(fun o l -> String.sub h o (min l (String.length h - o))) ~size:(Int64.of_int (String.length h)) with
    | Ok i -> i.frames = 4 | Error _ -> false)

(* ---- resampling (mynos-dchy.12) ---- *)
let () =
  let sine rate hz n = Array.init n (fun i -> sin (2. *. Float.pi *. hz *. float i /. float rate)) in
  let through from_rate to_rate inp =
    let r = Resample.make ~from_rate ~to_rate in
    let total = Resample.frames_out ~from_rate ~to_rate (Array.length inp) in
    (* in blocks, as Source does *)
    let out = Array.make total 0. in
    let o = ref 0 in
    while !o < total do
      let n = min 1000 (total - !o) in
      let a, k = Resample.needs r !o n in
      let part = Array.init k (fun i -> let j = a + i in if j >= 0 && j < Array.length inp then inp.(j) else 0.) in
      Array.blit (Resample.run r ~ch:1 ~inp:part ~in_start:a !o n) 0 out !o n;
      o := !o + n
    done;
    out in
  let rms a lo hi = sqrt (Array.fold_left ( +. ) 0. (Array.map (fun x -> x *. x) (Array.sub a lo (hi - lo))) /. float (hi - lo)) in
  (* 1 kHz from 44.1 to 48 kHz: its level, and the sine it should be *)
  let out = through 44100 48000 (sine 44100 1000. 44100) in
  check (Printf.sprintf "resample: 44.1 to 48 kHz, %d frames" (Array.length out)) (Array.length out = 48000);
  let want = sine 48000 1000. 48000 in
  let err = Array.mapi (fun i x -> x -. want.(i)) out in
  check (Printf.sprintf "resample: the same sine (error %.1f dB)" (20. *. log10 (rms err 2000 46000)))
    (20. *. log10 (rms err 2000 46000) < -60.);
  (* 30 kHz at 96 kHz, down to 48 kHz: gone, not folded to 18 kHz *)
  let out = through 96000 48000 (sine 96000 30000. 96000) in
  check (Printf.sprintf "resample: 96 to 48 kHz, 30 kHz filtered out (%.1f dB)" (20. *. log10 (rms out 2000 46000 /. 0.7071)))
    (20. *. log10 (rms out 2000 46000 /. 0.7071) < -60.);
  let out = through 96000 48000 (sine 96000 5000. 96000) in
  check (Printf.sprintf "resample: 96 to 48 kHz, 5 kHz kept (%.2f dB)" (20. *. log10 (rms out 2000 46000 /. 0.7071)))
    (Float.abs (20. *. log10 (rms out 2000 46000 /. 0.7071)) < 0.1)

(* ---- the grid, markers and regions moved (mynos-dchy.14) ---- *)
let () =
  let open Edit in
  let p = empty 48000 in
  check "grid: a beat at 120 BPM is 24000 frames" (near (beat_frames p) 24000.);
  check "grid: frame 96000 is bar 2, beat 1 (4/4)" (bar_beat p 96000 = (2, 1));
  check "grid: frame 120000 is bar 2, beat 2" (bar_beat p 120000 = (2, 2));
  check "grid: the nearest beat" (nearest_beat p 35000 = 24000 && nearest_beat p 37000 = 48000);
  let p68 = { p with meter = (6, 8) } in
  check "grid: 6/8, an eighth a beat, six a bar" (near (beat_frames p68) 12000. && near (bar_frames p68) 72000.);
  let q, m = add_marker p ~name:"m" 1000 in
  check "a marker moved" (List.map (fun m -> m.mat) (move_marker q m 5000).markers = [ 5000 ]);
  let q, r = add_region q ~name:"r" 100 900 in
  let reg q = List.map (fun r -> (r.rstart, r.rend)) q.regions in
  check "a region's edges set" (reg (set_region q r 200 800) = [ (200, 800) ]);
  check "a region's edges kept in order" (reg (set_region q r 900 100) = [ (100, 900) ]);
  let q = { q with tempo = 97.5; meter = (3, 4) } in
  check "tempo and meter in a project"
    (match Project.of_string (Project.to_string q []) with (r, _, _) -> r.tempo = 97.5 && r.meter = (3, 4))

(* ---- crossfades where clips overlap (mynos-dchy.13) ---- *)
let () =
  let open Edit in
  let ones _ _ n = (Array.make (2 * n) 1., 2) in
  let level q f = let o = Array.make 2 0. in Mix.render q ones f 1 o; o.(0) in
  let p, t = add_track (empty 48000) in
  let p1, _ = add_clip p t ~source:1 ~src_start:0 ~len:1000 ~at:0 in
  let p1, _ = add_clip p1 t ~source:1 ~src_start:0 ~len:1000 ~at:600 in
  check (Printf.sprintf "crossfade: the first alone before (%.3f)" (level p1 300)) (near (level p1 300) 1.);
  check (Printf.sprintf "crossfade: its start, the first (%.3f)" (level p1 600)) (near (level p1 600) 1.);
  check (Printf.sprintf "crossfade: half way, equal power (%.3f)" (level p1 800)) (Float.abs (level p1 800 -. sqrt 2.) < 0.01);
  check (Printf.sprintf "crossfade: after, the second alone (%.3f)" (level p1 1200)) (near (level p1 1200) 1.);
  (* one within another: 10 ms (480 frames) each way at its ends, the outer silent between *)
  let p2, _ = add_clip p t ~source:1 ~src_start:0 ~len:3000 ~at:0 in
  let p2, _ = add_clip p2 t ~source:1 ~src_start:0 ~len:1500 ~at:500 in
  check (Printf.sprintf "crossfade within: the inner alone (%.3f)" (level p2 1200)) (near (level p2 1200) 1.);
  check (Printf.sprintf "crossfade within: the outer back after (%.3f)" (level p2 2500)) (near (level p2 2500) 1.);
  check (Printf.sprintf "crossfade within: half way in (%.3f)" (level p2 740)) (Float.abs (level p2 740 -. sqrt 2.) < 0.02);
  check "crossfade: none without overlap" (Mix.crossfades 48000 [] = [])

(* ---- clickless edges: joins crossfaded, free edges faded ---- *)
let () =
  let open Edit in
  let sine _ start n = (Array.init (2 * n) (fun i -> sin (2. *. Float.pi *. 440. *. float (start + i / 2) /. 48000.)), 2) in
  let block q a n = let o = Array.make (2 * n) 0. in Mix.render q sine a n o; Array.init n (fun f -> o.(2 * f)) in
  let worst x = let w = ref 0. in for f = 1 to Array.length x - 1 do w := Float.max !w (Float.abs (x.(f) -. x.(f - 1))) done; !w in
  let own = 2. *. Float.pi *. 440. /. 48000. in       (* (the sine's own largest step) *)
  let p, t = add_track (empty 48000) in
  let p, _ = add_clip p t ~source:1 ~src_start:0 ~len:2400 ~at:0 in
  let joined, _ = add_clip p t ~source:1 ~src_start:1118 ~len:2400 ~at:2400 in   (* (a quarter cycle off: a jump of about 1) *)
  Mix.clickless := false;
  let hard = worst (block joined 2000 800) in
  Mix.clickless := true;
  let soft = worst (block joined 2000 800) in
  Fun.protect ~finally:(fun () -> Mix.clickless := false) @@ fun () ->
  check (Printf.sprintf "clickless: a join off phase jumps without (%.3f), not with (%.3f, the sine's own %.3f)" hard soft own)
    (hard > 3. *. own && soft < 1.5 *. own);
  let w, wt = add_track (empty 48000) in
  let whole, _ = add_clip w wt ~source:1 ~src_start:0 ~len:4800 ~at:0 in
  let cut = split whole wt 2400 in
  check "clickless: a split that left the file continuous sounds the same" (block cut 2300 200 = block whole 2300 200);
  let late, _ = add_clip w wt ~source:1 ~src_start:1000 ~len:4800 ~at:0 in
  let b = block late 0 200 in
  check (Printf.sprintf "clickless: a free start fades in (%.3f, then %.3f)" b.(0) (worst b)) (Float.abs b.(0) < 0.01 && worst b < 1.5 *. own)

(* ---- clips stretched and transposed: the counts follow, projects keep them ---- *)
let () =
  let open Edit in
  let p, t = add_track (empty 48000) in
  let p, c = add_clip p t ~source:3 ~src_start:1000 ~len:4000 ~at:500 in
  let q = set_stretch p c ~stretch:1.5 ~pitch:(-3.5) in
  let cl q = match find_clip q c with Some (_, x) -> x | None -> failwith "clip" in
  let x = cl q in
  check (Printf.sprintf "stretch: start and length by the ratio (%d, %d)" x.src_start x.len) (x.src_start = 1500 && x.len = 6000 && x.at = 500);
  let y = cl (set_stretch q c ~stretch:0.75 ~pitch:(-3.5)) in
  check (Printf.sprintf "stretch again: from the last ratio (%d, %d)" y.src_start y.len) (y.src_start = 750 && y.len = 3000);
  (match Project.of_string (Project.to_string q []) with
   | (r, _, _) -> let z = match find_clip r c with Some (_, z) -> z | None -> failwith "clip" in
     check "a project keeps a clip's stretch and pitch" (z.stretch = 1.5 && z.pitch = -3.5 && z.len = 6000))

(* ---- a denoiser's learning: the track alone rendered, its profile ---- *)
let () =
  let open Edit in
  let p, t = add_track (empty 48000) in
  let p, _ = add_clip p t ~source:1 ~src_start:0 ~len:96000 ~at:0 in
  let p, eid = add_effect p (Some t) Fx.Denoise in
  ignore eid;
  let read _ start k = (Array.init (2 * k) (fun i -> 0.1 *. sin (float (start + i / 2) *. 0.05)), 2) in
  let p' = { p with master_fx = [];
                    tracks = List.map (fun tr -> { tr with fx = []; sends = []; volume = 1.; pan = 0.; mute = false; solo = false; auto = [] }) p.tracks } in
  let out = Array.make (2 * 48000) 0. in
  (match Mix.render ~master:1. ~st:(Mix.state 48000) p' read 24000 48000 out with
   | () -> check "a denoiser learns: the track rendered alone" (Array.exists (fun x -> x <> 0.) out && Fx.learn_profile out 48000 <> None)
   | exception e -> check ("a denoiser learns: " ^ Printexc.to_string e) false)

(* ---- MIDI tracks in projects: the instrument, the clips, the notes ---- *)
let () =
  let open Edit in
  let p, t = add_midi_track ~name:"Keys" (empty 48000) { font = "/home/user/x.sf2"; bank = 0; program = 4 } in
  let notes = [ { key = 60; vel = 100; tick = 0; dur = 480 }; { key = 67; vel = 70; tick = 960; dur = 240 } ] in
  let p, c = add_mclip p t ~at:24000 ~len:96000 notes in
  match Project.of_string (Project.to_string p []) with
  | (q, _, _) ->
    check "a project keeps a MIDI track: its instrument, clip and notes"
      ((match find_track q t with Some tr -> tr.instr = Some { font = "/home/user/x.sf2"; bank = 0; program = 4 } | None -> false)
       && (match find_mclip q c with Some (_, mc) -> mc.m_at = 24000 && mc.m_len = 96000 && mc.notes = notes | None -> false))

(* ---- drum patterns: a clip's loop repeats its notes, the swing on the off-beats ---- *)
let () =
  let open Edit in
  let p = { (empty 48000) with tempo = 120. } in                     (* (a quarter: 24000 frames) *)
  let p, t = add_midi_track p { font = ""; bank = 128; program = 0 } in
  let p, c = add_mclip p t ~at:0 ~len:96000 [ { key = 36; vel = 100; tick = 0; dur = 240 }; { key = 42; vel = 80; tick = 240; dur = 240 } ] in
  let p = update_mclip p c (fun c -> { c with loop = 960 }) in
  let mc q = match find_mclip q c with Some (_, x) -> x | None -> failwith "clip" in
  let kicks = List.filter (fun (_, _, k, _) -> k = 36) (sounding p (mc p) ~from:0 ~upto:96000) |> List.map (fun (s, _, _, _) -> s) |> List.sort compare in
  check (Printf.sprintf "a pattern repeated every beat (%s)" (String.concat " " (List.map string_of_int kicks))) (kicks = [ 0; 24000; 48000; 72000 ]);
  let p2 = update_mclip p c (fun c -> { c with swing = 50 }) in
  let hats = List.filter (fun (_, _, k, _) -> k = 42) (sounding p2 (mc p2) ~from:0 ~upto:24000) |> List.map (fun (s, _, _, _) -> s) in
  check (Printf.sprintf "swing 50%%: the off-beat sixteenth a quarter of a sixteenth late (%s)" (String.concat " " (List.map string_of_int hats))) (hats = [ 6000 + 1500 ]);
  match Project.of_string (Project.to_string p2 []) with
  | (q, _, _) -> check "a project keeps a clip's loop and swing" ((mc q).loop = 960 && (mc q).swing = 50)

(* ---- polarity and shifts (aligning) ---- *)
let () =
  let open Edit in
  let p, t = add_track (empty 48000) in
  let p, _ = add_clip p t ~source:1 ~src_start:0 ~len:1000 ~at:100 in
  let cl q = match find_track q t with Some tr -> List.map (fun c -> (c.at, c.src_start, c.len)) tr.clips | None -> [] in
  check "a track shifted later" (cl (shift_track p t 50) = [ (150, 0, 1000) ]);
  check "a track shifted earlier, cut at 0" (cl (shift_track p t (-300)) = [ (0, 200, 800) ]);
  let q = toggle_invert p t in
  (match Project.of_string (Project.to_string q []) with
   | (r, _, _) -> check "a project keeps a track's polarity" (match find_track r t with Some tr -> tr.invert | None -> false));
  let read _ _ k = (Array.make (2 * k) 0.25, 2) in
  let o1 = Array.make 64 0. and o2 = Array.make 64 0. in
  Mix.render p read 200 32 o1; Mix.render q read 200 32 o2;
  check (Printf.sprintf "polarity: the mix of the track inverted (%.3f, %.3f)" o1.(10) o2.(10)) (o1.(10) > 0.1 && Float.abs (o1.(10) +. o2.(10)) < 1e-9)

(* ---- chains saved by themselves: settings, bypass, a plugin's state ---- *)
let () =
  let st = String.init 300 (fun i -> Char.chr ((i * 31) land 255)) in
  let l = [ { Project.skind = Fx.Compressor; svalues = [| -21.5; 4.; 6.; 10.; 150.; 2.; 0. |]; sbypass = false; sstate = None };
            { skind = Fx.Maximizer; svalues = Fx.defaults Fx.Maximizer; sbypass = true; sstate = None };
            { skind = Fx.Plugin "/x.clap#id"; svalues = [| 0.25; 0.5 |]; sbypass = false; sstate = Some st } ] in
  let back = Project.chain_of_string (Project.chain_to_string l) in
  check "a chain saved and read back (settings, bypass, a plugin's state)" (back = l);
  check "not a chain: refused" (try ignore (Project.chain_of_string "hello\n"); false with Project.Bad _ -> true)

(* ---- plugins' states in projects (base64) ---- *)
let () =
  let bytes = String.init 1000 (fun i -> Char.chr ((i * 7919) land 255)) in
  List.iter (fun s -> check (Printf.sprintf "base64: %d bytes back" (String.length s)) (Project.of_base64 (Project.to_base64 s) = s))
    [ ""; "a"; "ab"; "abc"; "abcd"; bytes ];
  let p = Edit.empty 48000 in
  let p, t = Edit.add_track p in
  let p, eid = Edit.add_effect p (Some t) (Fx.Plugin "/x.clap#id") in
  let text = Project.to_string ~states:(fun e -> if e = eid then Some bytes else None) p [] in
  check "a plugin's state saved and read back" (Project.states_of_string text = [ (eid, bytes) ]);
  check "a project with states still reads" (match Project.of_string text with (q, _, _) -> List.length q.tracks = 1)

(* ---- Edit ---- *)
let () =
  let open Edit in
  let p = empty 48000 in
  let p, t1 = add_track p in
  let p, t2 = add_track p in
  let p, c = add_clip p t1 ~source:7 ~src_start:0 ~len:1000 ~at:0 in
  let clips p tid = match find_track p tid with Some t -> List.map (fun c -> (c.at, c.src_start, c.len)) t.clips | None -> [] in
  let q = split p t1 400 in
  check "split" (clips q t1 = [ (0, 0, 400); (400, 400, 600) ]);
  check "delete: a gap" (clips (delete q [ t1 ] 100 200) t1 = [ (0, 0, 100); (200, 200, 200); (400, 400, 600) ]);
  check "delete: ripple" (clips (delete ~ripple:true p [ t1 ] 100 200) t1 = [ (0, 0, 100); (100, 200, 800) ]);
  let cb = copy p [ t1 ] 100 300 in
  check "copy" (cb.span = 200 && List.map (List.map (fun c -> (c.at, c.src_start, c.len))) cb.parts = [ [ (0, 100, 200) ] ]);
  check "paste over" (clips (paste p [ t1 ] 500 cb) t1 = [ (0, 0, 500); (500, 100, 200); (700, 700, 300) ]);
  check "paste ripple" (clips (paste ~ripple:true p [ t1 ] 500 cb) t1 = [ (0, 0, 500); (500, 100, 200); (700, 500, 500) ]);
  check "paste to an empty track" (clips (paste p [ t2 ] 50 cb) t2 = [ (50, 100, 200) ]);
  (* ripple across all tracks: the other track's clip after the cut moved
     back, a marker and a region with it; automation of the cut track too *)
  let pa, c2 = add_clip p t2 ~source:8 ~src_start:0 ~len:100 ~at:600 in
  ignore c2;
  let pa, _ = add_marker pa ~name:"m" 700 in
  let pa = set_point pa t1 Volume 500 (-6.) in
  let pa = set_point pa t1 Volume 150 (-3.) in
  let d = delete ~all:true pa [ t1 ] 100 200 in
  check "delete: ripple all tracks" (clips d t1 = [ (0, 0, 100); (100, 200, 800) ] && clips d t2 = [ (500, 0, 100) ]
                                     && List.map (fun m -> m.mat) d.markers = [ 600 ]);
  check "delete: ripple moves automation" (match find_track d t1 with
      | Some t -> (match t.auto with [ l ] -> l.points = [ (400, -6.) ] | _ -> false) | None -> false);
  check "delete: ripple off leaves the other track" (clips (delete ~ripple:true pa [ t1 ] 100 200) t2 = [ (600, 0, 100) ]);
  let pp = paste ~all:true pa [ t1 ] 500 cb in
  check "paste: ripple all tracks" (clips pp t1 = [ (0, 0, 500); (500, 100, 200); (700, 500, 500) ] && clips pp t2 = [ (800, 0, 100) ]
                                    && List.map (fun m -> m.mat) pp.markers = [ 900 ]);
  (* several clips moved together, one track down, none before 0 *)
  let pm, c3 = add_clip p t1 ~source:9 ~src_start:0 ~len:50 ~at:2000 in
  let mm = move_many pm [ c; c3 ] ~dtrack:1 (-100) in
  check "move several: together, a track down, not before 0" (clips mm t1 = [] && clips mm t2 = [ (0, 0, 1000); (2000, 0, 50) ]);
  check "move" (clips (move p c ~to_tid:t2 250) t2 = [ (250, 0, 1000) ] && clips (move p c ~to_tid:t2 250) t1 = []);
  check "move: not before 0" (clips (move p c (-50)) t1 = [ (0, 0, 1000) ]);
  check "remove a clip" (clips (remove_clip p c) t1 = []);
  check "trim" (clips (trim p c ~source_len:1000 ~start_by:100 ~end_by:(-200)) t1 = [ (100, 100, 700) ]);
  check "trim: within the source" (clips (trim p c ~source_len:1000 ~start_by:(-50) ~end_by:500) t1 = [ (0, 0, 1000) ]);
  let n = normalize p c ~peak:0.5 ~target:1.0 in
  check "normalize" (match find_clip n c with Some (_, c) -> near c.gain 2. | None -> false);
  let ids = List.concat_map (fun t -> List.map (fun c -> c.cid) t.clips) (split q t1 700).tracks in
  check "clips' numbers unique" (List.length ids = List.length (List.sort_uniq compare ids));
  let p2, _ = add_region p ~name:"Song 1" 900 100 in
  check "region: its ends in order" (match p2.regions with [ r ] -> r.rstart = 100 && r.rend = 900 | _ -> false);
  let h = start p in
  let h = apply h q in
  let h = apply h (delete h.now [ t1 ] 0 100) in
  check "undo" ((undo h).now == q && (undo (undo h)).now == p);
  check "redo" ((redo (undo h)).now == h.now);
  check "undo then an edit: no redo" ((apply (undo h) p2).after = [])

(* ---- Mix ---- *)
let () =
  let open Edit in
  let p = empty 1000 in
  let p, t1 = add_track p in
  let p, t2 = add_track p in
  let p, _ = add_clip p t1 ~source:1 ~src_start:0 ~len:10 ~at:0 in      (* mono, 0.5 *)
  let p, c2 = add_clip p t2 ~source:2 ~src_start:0 ~len:10 ~at:5 in     (* stereo, 0.25 / -0.25 *)
  let read src _ n = if src = 1 then (Array.make n 0.5, 1) else (Array.init (2 * n) (fun i -> if i mod 2 = 0 then 0.25 else -0.25), 2) in
  let out = Array.make 40 0. in
  Mix.render p read 0 20 out;
  check "mix: mono both sides" (near out.(0) 0.5 && near out.(1) 0.5);
  check "mix: summed" (near out.(10) 0.75 && near out.(11) 0.25);
  check "mix: after the clips" (near out.(30) 0. && near out.(31) 0.);
  Mix.render (set_pan p t1 (-1.)) read 0 1 out;
  check "pan: left" (near out.(0) 0.5 && near out.(1) 0.);
  Mix.render (set_pan p t1 0.5) read 0 1 out;
  check "pan: balance" (near out.(0) 0.25 && near out.(1) 0.5);
  Mix.render (toggle_mute p t1) read 0 1 out;
  check "mute" (near out.(0) 0.);
  (* a stereo track split: its clips' channel (mynos-dchy.52) *)
  let only ch p = map_track p t2 (fun t -> { t with clips = List.map (fun c -> { c with chan = ch }) t.clips }) in
  let alone = toggle_mute p t1 in
  Mix.render (only 1 alone) read 5 1 out;
  check "split: the left alone, in the middle" (near out.(0) 0.25 && near out.(1) 0.25);
  Mix.render (only 2 alone) read 5 1 out;
  check "split: the right alone, in the middle" (near out.(0) (-0.25) && near out.(1) (-0.25));
  (match Project.of_string (Project.to_string (only 2 p) []) with
   | (r, _, _) -> check "split: the channel kept in the project"
                    (match find_track r t2 with Some t -> List.for_all (fun c -> c.chan = 2) t.clips && t.clips <> [] | None -> false));
  (* the tempo map (mynos-dchy.62): 120 4/4, then from bar 2 (the third)
     60 BPM, bar 4 alone 2/4 *)
  let pt = set_tchange (set_tchange (set_tchange (empty 48000) 2 60. (4, 4)) 4 60. (2, 4)) 5 60. (4, 4) in
  check "tempo map: bar 3 begins at 4 s (two bars of 2 s)" (frame_of_bar pt 2 = 192000.);
  check "tempo map: bar 4 4 s long at 60" (frame_of_bar pt 3 = 384000.);
  check "tempo map: the short bar 2 s" (frame_of_bar pt 5 -. frame_of_bar pt 4 = 96000.);
  check "tempo map: bar.beat after the change" (bar_beat pt 192000 = (3, 1) && bar_beat pt 240000 = (3, 2));
  check "tempo map: ticks follow it" (frames_of_ticks_at pt 0 (8 * ppq) = 192000 && frames_of_ticks_at pt 0 (9 * ppq) = 240000);
  check "tempo map: beats across a change" (List.map (fun (f, b, _) -> (f, b)) (beats_between pt 168000 264000)
                                            = [ (168000, false); (192000, true); (240000, false) ]);
  (match Project.of_string (Project.to_string pt []) with
   | (r, _, _) -> check "tempo map: kept in the project" (List.length r.tmap = 3 && frame_of_bar r 5 = frame_of_bar pt 5));
  (* a send's pre/post chosen while it is off, kept when it is turned up (mynos-dchy.69) *)
  let ps, ts = add_track (empty 48000) in
  let ps, bs = add_bus ps in
  let send p = match find_track p ts with Some t -> List.find_opt (fun sd -> sd.to_bus = bs) t.sends | None -> None in
  let ps = set_send ~pre:true ps ts bs 0. in
  check "send: pre chosen while off" (match send ps with Some sd -> sd.pre && sd.level = 0. | None -> false);
  let ps = set_send ~pre:true ps ts bs 0.5 in
  check "send: turned up, still pre" (match send ps with Some sd -> sd.pre && sd.level = 0.5 | None -> false);
  check "send: off and post, none kept" (send (set_send ~pre:false ps ts bs 0.) = None);
  (* a clip's peak exactly over its frames (mynos-dchy.80): a click in a
     take's first frames, the clip after it; range takes the overlapping
     blocks (the click in), range_exact the blocks inside (it out); and on
     noise, range_exact over any stretch of whole blocks is a scan's *)
  (let frames = 300000 in
   let b = Peaks.builder ~channels:1 ~frames in
   let a = Array.init frames (fun f -> if f < 144 then 0.84 else 0.012 *. sin (float f *. 0.05)) in
   Peaks.feed b a 0 frames;
   let p = Peaks.finish b in
   let _, hi_r = Peaks.range p 0 256 250000 and _, hi_x = Peaks.range_exact p 0 256 250000 in
   check (Printf.sprintf "peaks: the click before the clip: range %.3f, range_exact %.3f" hi_r hi_x) (hi_r > 0.8 && hi_x < 0.02);
   Random.init 3;
   let n = 200000 in
   let b2 = Peaks.builder ~channels:1 ~frames:n in
   let x = Array.init n (fun _ -> Random.float 2. -. 1.) in
   Peaks.feed b2 x 0 n;
   let p2 = Peaks.finish b2 in
   let ok = ref true in
   for _ = 1 to 200 do
     let a0 = Random.int (n / 256) * 256 in
     let b0 = min n (a0 + 256 * (1 + Random.int 600)) in
     let lo, hi = Peaks.range_exact p2 0 a0 b0 in
     let l = ref infinity and h = ref neg_infinity in
     for f = a0 to b0 - 1 do if x.(f) < !l then l := x.(f); if x.(f) > !h then h := x.(f) done;
     if Float.abs (lo -. !l) > 1e-6 || Float.abs (hi -. !h) > 1e-6 then ok := false
   done;
   check "peaks: range_exact, a scan's min and max over 200 stretches" !ok);
  (* a split removed: the clip as it was (the owner's, 2026-12-29) *)
  let p0, tj = add_track (empty 1000) in
  let p0, cj = add_clip p0 tj ~source:1 ~src_start:0 ~len:100 ~at:10 in
  let ps = split p0 tj 60 in
  let cids = match find_track ps tj with Some t -> List.map (fun c -> c.cid) t.clips | None -> [] in
  let pj, nj = join_clips ps cids in
  check "join: two clips, one again, as before" (List.length cids = 2 && nj = 1
    && (match find_track pj tj, find_track p0 tj with
        | Some a, Some b -> List.map (fun c -> (c.at, c.len, c.src_start)) a.clips = List.map (fun c -> (c.at, c.len, c.src_start)) b.clips
        | _ -> false));
  let pm = move_many ps [ List.nth cids 1 ] 5 in
  check "join: not when moved apart" (snd (join_clips pm cids) = 0);
  ignore cj;
  (* tracks moved and duplicated (mynos-dchy.51, .52) *)
  let order p = List.map (fun t -> t.tid) p.tracks in
  check "move: the first last" (order (move_track p t1 5) = [ t2; t1 ]);
  check "move: back first" (order (move_track (move_track p t1 5) t1 0) = [ t1; t2 ]);
  (match duplicate_track p t2 with
   | q, Some d ->
     let cids t = match find_track q t with Some t -> List.map (fun c -> c.cid) t.clips | None -> [] in
     check "duplicate: under it, clips of its own" (order q = [ t1; t2; d ] && cids d <> [] && cids d <> cids t2)
   | _ -> check "duplicate" false);
  Mix.render (toggle_solo p t2) read 5 1 out;
  check "solo" (near out.(0) 0.25 && near out.(1) (-0.25));
  Mix.render (set_volume p t1 0.5) read 0 1 out;
  check "volume" (near out.(0) 0.25);
  let f = set_fades p c2 ~fade_in:4 ~fade_out:0 in
  Mix.render (toggle_solo f t2) read 5 4 out;
  check "fade in" (near out.(0) 0. && near out.(2) 0.0625 && near out.(6) 0.1875);
  (* effects: a track's (width 0: its stereo clip mono) and the master's (a
     limiter's ceiling) *)
  let q, _ = add_effect p (Some t2) Fx.Width in
  let q = match find_track q t2 with Some tr -> (match tr.fx with [ e ] -> set_param q e.eid 0 0. | _ -> q) | None -> q in
  Mix.render (toggle_solo q t2) read 5 1 out;
  check "a track's effect: width 0, mono" (near out.(0) 0. && near out.(1) 0.);
  let q, lim = add_effect p None Fx.Limiter in
  let q = set_param q lim 0 (-6.) in
  let buf = Array.make 40 0. in
  Mix.render ~st:(Mix.state 1000) q read 0 20 buf;
  check "the master's effect: under its ceiling" (Array.for_all (fun v -> Float.abs v <= Fx.db_to (-6.) +. 1e-12) buf);
  check "bypassed: heard without it" (let q = toggle_bypass q lim in Mix.render q read 6 1 out; near out.(0) 0.75);
  check "an effect removed" (let q = remove_effect q lim in q.master_fx = []);
  (* buses: track 1 (mono 0.5) sends -6 dB post-fader to a bus; the bus
     heard, its own fader too; the track muted: nothing sent *)
  let q, bus = add_bus p in
  let q = set_send q t1 bus 0.5 in
  Mix.render q read 0 1 out;
  check (Printf.sprintf "a bus: the track and its send (%.3f)" out.(0)) (near out.(0) 0.75);
  Mix.render (set_volume q bus 0.) read 0 1 out;
  check "a bus's fader" (near out.(0) 0.5);
  Mix.render (set_volume q t1 0.) read 0 1 out;
  check "post-fader: the track's fader down, nothing sent" (near out.(0) 0.);
  Mix.render (set_volume (set_send ~pre:true q t1 bus 0.5) t1 0.) read 0 1 out;
  check "pre-fader: sent with its fader down" (near out.(0) 0.25);
  check "a bus removed: the sends to it too" (match find_track (remove_track q bus) t1 with Some t -> t.sends = [] | None -> false);
  (* automation: the volume from silent to 0 dB over 128 frames, read
     every 64 frames on the timeline; any blocks, the same samples *)
  let a0, ta = add_track (empty 1000) in
  let a0, _ = add_clip a0 ta ~source:1 ~src_start:0 ~len:1000 ~at:0 in
  let q = set_point (set_point a0 ta Volume 0 (-60.)) ta Volume 128 0. in
  check "automation: the value between points" (near (value_at [ (0, -60.); (128, 0.) ] 64) (-30.));
  check "automation: before and after the points" (value_at [ (10, 1.); (20, 2.) ] 0 = 1. && value_at [ (10, 1.); (20, 2.) ] 99 = 2.);
  let whole = Array.make 600 0. in
  Mix.render q read 0 300 whole;
  check "automation: silent at first" (whole.(0) = 0. && whole.(2 * 63) = 0.);
  check (Printf.sprintf "automation: -30 dB from 64 (%.4f)" whole.(2 * 64)) (near whole.(2 * 64) (0.5 *. 10. ** (-1.5)));
  check "automation: 0 dB from 128" (near whole.(2 * 200) 0.5);
  let pieces = Array.make 600 0. in
  List.iter (fun (a, n) -> let o = Array.make (2 * n) 0. in Mix.render ~st:(Mix.state 1000) q read a n o; Array.blit o 0 pieces (2 * a) (2 * n))
    [ (0, 37); (37, 50); (87, 1); (88, 100); (188, 112) ];
  let first_diff = let r = ref (-1) in Array.iteri (fun i v -> if !r < 0 && v <> whole.(i) then r := i) pieces; !r in
  check (Printf.sprintf "automation: rendered in other blocks, the same (%d: %g %g)" first_diff
           (if first_diff >= 0 then pieces.(first_diff) else 0.) (if first_diff >= 0 then whole.(first_diff) else 0.)) (first_diff < 0);
  check "automation: an effect removed, its lanes too"
    (let q, e = add_effect q (Some t1) Fx.Eq in
     let q = set_point q t1 (Param (e, 2)) 0 3. in
     match find_track (remove_effect q e) t1 with Some t -> List.for_all (fun a -> a.target = Volume) t.auto | None -> false);
  check "automation: a lane emptied, gone" (match find_track (remove_point (set_point p t1 Pan 5 0.3) t1 Pan 5) t1 with Some t -> t.auto = [] | None -> false);
  (* a plugin (as Euterpe's Clap runs one: here a handle that doubles the
     sound and says it was closed); its settings, the project's key *)
  let closed = ref 0 and seen = ref [||] in
  Hashtbl.replace Fx.plugins "/x/t.clap#org.test.double"
    { Fx.p_name = "Double"; p_params = [ { Fx.pname = "amount"; lo = 0.; hi = 4.; def = 2.; unit_ = ""; log = false; stepped = false } ] };
  Fx.plugin_open := (fun _ _ _ -> Some { Fx.run = (fun a n v -> seen := Array.copy v; for i = 0 to 2 * n - 1 do a.(i) <- a.(i) *. v.(0) done);
                                       close = (fun () -> incr closed); latency = 0 });
  let q, pe = add_effect p (Some t1) (Fx.Plugin "/x/t.clap#org.test.double") in
  Mix.render (toggle_solo q t1) read 0 1 out;
  check (Printf.sprintf "a plugin in the chain (%.3f)" out.(0)) (near out.(0) 1.0 && !seen = [| 2. |]);
  Mix.render_range (toggle_solo q t1) read 0 4 (fun _ _ -> ());
  check "a plugin closed when the render ends" (!closed = 1);
  check "a plugin's name" (Fx.name (Fx.Plugin "/x/t.clap#org.test.double") = "Double" && Fx.name (Fx.Plugin "/y/u.clap#org.other") = "org.other");
  (match Project.of_string (Project.to_string (set_param q pe 0 3.) []) with
   | r, _, _ -> check "a plugin in a project, read back" (r = set_param q pe 0 3.)
   | exception Project.Bad e -> check ("a plugin in a project: " ^ e) false);
  Hashtbl.reset Fx.plugins;
  (match Project.of_string (Project.to_string (set_param q pe 0 3.) []) with
   | r, _, _ -> check "a plugin not found: its settings kept" (match find_effect r pe with Some (_, e) -> e.values = [| 3. |] | None -> false)
   | exception Project.Bad e -> check ("a plugin not found: " ^ e) false);
  (* A/B: a chain bypassed whole (its inserts' own bypass kept), back *)
  Hashtbl.replace Fx.plugins "/x/t.clap#org.test.double"
    { Fx.p_name = "Double"; p_params = [ { Fx.pname = "amount"; lo = 0.; hi = 4.; def = 2.; unit_ = ""; log = false; stepped = false } ] };
  let q2, e1 = add_effect p (Some t1) (Fx.Plugin "/x/t.clap#org.test.double") in
  let q2, e2 = add_effect q2 (Some t1) (Fx.Plugin "/x/t.clap#org.test.double") in
  let q2 = toggle_solo (toggle_bypass q2 e2) t1 in
  let level q = Mix.render q read 0 1 out; out.(0) in
  check (Printf.sprintf "A/B: one insert on (%.2f)" (level q2)) (near (level q2) 1.0);
  let off = toggle_chain q2 (Some t1) in
  check "A/B: the chain off" (near (level off) 0.5 && chain_off off (Some t1));
  let back = toggle_chain off (Some t1) in
  check "A/B: back, its insert's bypass as it was" (near (level back) 1.0 && (match find_effect back e2 with Some (_, e) -> e.bypass | None -> false));
  let mq, _ = add_effect q2 None (Fx.Plugin "/x/t.clap#org.test.double") in
  check "A/B: the master's chain off" (near (level mq) 2.0 && near (level (toggle_chain mq None)) 1.0);
  (match Project.of_string (Project.to_string (toggle_chain (toggle_chain mq None) (Some t1)) []) with
   | r, _, _ -> check "A/B: in a project" (r = toggle_chain (toggle_chain mq None) (Some t1))
   | exception Project.Bad e -> check ("A/B in a project: " ^ e) false);
  ignore e1;
  (* latency compensation: an impulse at frame 1000 on two tracks, one
     through a plugin that is 100 frames late and says so: both come out
     together, at 1000, the timeline's place; also through a bus *)
  Hashtbl.replace Fx.plugins "/x/t.clap#org.test.late"
    { Fx.p_name = "Late"; p_params = [ { Fx.pname = "x"; lo = 0.; hi = 1.; def = 0.; unit_ = ""; log = false; stepped = false } ] };
  Fx.plugin_open := (fun _ _ key ->
      if key <> "/x/t.clap#org.test.late" then None
      else
        let ring = Array.make 200 0. and pos = ref 0 in
        Some { Fx.run = (fun a n _ -> for f = 0 to n - 1 do
                 let l = a.(2 * f) and r = a.(2 * f + 1) in
                 a.(2 * f) <- ring.(2 * !pos); a.(2 * f + 1) <- ring.(2 * !pos + 1);
                 ring.(2 * !pos) <- l; ring.(2 * !pos + 1) <- r; pos := (!pos + 1) mod 100 done);
               close = (fun () -> ()); latency = 100 });
  let imp _ start n = (Array.init (2 * n) (fun i -> if start + i / 2 = 1000 then 1. else 0.), 2) in
  let l0, la = add_track (empty 48000) in
  let l0, lb = add_track l0 in
  let l0, _ = add_clip l0 la ~source:1 ~src_start:0 ~len:4000 ~at:0 in
  let l0, _ = add_clip l0 lb ~source:1 ~src_start:0 ~len:4000 ~at:0 in
  let l1, _ = add_effect l0 (Some la) (Fx.Plugin "/x/t.clap#org.test.late") in
  let peaks q =
    let st = Mix.state 48000 and whole = Array.make 8192 0. and o = Array.make 1024 0. in
    let k = ref 0 in
    while !k < 4000 do Mix.render ~st q imp !k 512 o; Array.blit o 0 whole (2 * !k) 1024; k := !k + 512 done;
    List.filter_map (fun f -> if Float.abs whole.(2 * f) > 0.01 then Some (f, whole.(2 * f)) else None) (List.init 4000 Fun.id) in
  let pk = peaks l1 in
  check (Printf.sprintf "latency: two tracks together at 1000 (%s)" (String.concat " " (List.map (fun (f, v) -> Printf.sprintf "%d:%.2f" f v) pk)))
    (match pk with [ (1000, v) ] -> near v 2.0 | _ -> false);
  let l2, bus = add_bus l1 in
  let l2 = set_send l2 lb bus 1.0 in
  let l2 = set_send l2 la bus 1.0 in
  let pk2 = peaks l2 in
  check (Printf.sprintf "latency: through a bus too (%s)" (String.concat " " (List.map (fun (f, v) -> Printf.sprintf "%d:%.2f" f v) pk2)))
    (match pk2 with [ (1000, v) ] -> near v 4.0 | _ -> false);
  Hashtbl.reset Fx.plugins;
  Fx.plugin_open := (fun _ _ _ -> None);
  (* effects reordered within their chain *)
  let q, ea = add_effect p (Some t1) Fx.Eq in
  let q, eb = add_effect q (Some t1) Fx.Compressor in
  let q, ec = add_effect_with q (Some t1) Fx.Limiter [ (0, -3.) ] in
  let order q = match find_track q t1 with Some t -> List.map (fun e -> e.eid) t.fx | None -> [] in
  check "effects: reordered" (order (move_effect q ec 0) = [ ec; ea; eb ] && order (move_effect q ea 2) = [ eb; ec; ea ]
                             && order (move_effect q eb 1) = [ ea; eb; ec ]);
  check "effects: added with settings" (match find_effect q ec with Some (_, e) -> e.values.(0) = -3. && e.values.(1) = 0. | None -> false);
  let total = ref 0 in
  Mix.render_range ~block:3 p read 0 10 (fun _ n -> total := !total + n);
  check "render_range: every frame" (!total = 10)

(* ---- Meter ---- *)
let () =
  let rate = 48000 in
  let m = Meter.create rate in
  let amp = 10. ** (-23. /. 20.) in
  let secs = 20 in
  let n = rate * secs in
  let buf = Array.make (2 * 4800) 0. in
  let t = ref 0 in
  while !t < n do
    for f = 0 to 4799 do
      let v = amp *. sin (2. *. Float.pi *. 1000. *. float (!t + f) /. float rate) in
      buf.(2 * f) <- v; buf.(2 * f + 1) <- v
    done;
    Meter.feed m buf 0 4800;
    t := !t + 4800
  done;
  let i = Meter.integrated m and s = Meter.short_term m and mo = Meter.momentary m in
  check (Printf.sprintf "EBU: a 1 kHz stereo sine at -23 dBFS is -23 LUFS integrated (%.2f)" i) (near ~eps:0.1 i (-23.));
  check (Printf.sprintf "short-term (%.2f), momentary (%.2f)" s mo) (near ~eps:0.1 s (-23.) && near ~eps:0.1 mo (-23.));
  check (Printf.sprintf "peak (%.2f dB)" (Meter.peak_db m)) (near ~eps:0.01 (Meter.peak_db m) (-23.));
  check (Printf.sprintf "rms (%.2f dB)" (Meter.rms_db m)) (near ~eps:0.01 (Meter.rms_db m) (-26.0103));
  (* true peak: a sine at a quarter of the rate, 45 degrees off: its
     samples at -3 dB, its peaks at 0 *)
  let t = Meter.create rate in
  let n = 48000 in
  let a = Array.init (2 * n) (fun i -> sin (Float.pi /. 2. *. float (i / 2) +. Float.pi /. 4.)) in
  Meter.feed t a 0 n;
  check (Printf.sprintf "true peak: samples %.2f dB, true %.2f dBTP" (Meter.peak_db t) (Meter.true_peak_db t))
    (Float.abs (Meter.peak_db t +. 3.01) < 0.05 && Float.abs (Meter.true_peak_db t) < 0.3);
  check (Printf.sprintf "true peak: a 1 kHz sine the same as its samples (%.3f)" (Meter.true_peak_db m -. Meter.peak_db m))
    (Float.abs (Meter.true_peak_db m -. Meter.peak_db m) < 0.05);
  let q = Meter.create rate in
  Meter.feed q (Array.make (2 * 48000) 0.) 0 48000;
  check "silence: gated out" (Meter.integrated q = neg_infinity)

(* ---- a render at unity: the same bytes ---- *)
let () =
  let n = 5000 in
  let rnd = Random.State.make [| 5 |] in
  let pcm = String.init (n * 6) (fun _ -> Char.chr (Random.State.int rnd 256)) in
  let file = Wav.header ~depth:Wav.Pcm24 ~channels:2 ~rate:48000 ~frames:n () ^ pcm in
  let read o l = String.sub file o (min l (String.length file - o)) in
  match Wav.parse ~read ~size:(Int64.of_int (String.length file)) with
  | Error e -> check ("unity: parsed " ^ e) false
  | Ok i ->
    let src = Array.make (2 * n) 0. in
    Wav.decode i file i.data_offset n src 0;
    let p = Edit.empty 48000 in
    let p, t = Edit.add_track p in
    let p, _ = Edit.add_clip p t ~source:1 ~src_start:0 ~len:n ~at:0 in
    let reader _ start k = (Array.init (2 * k) (fun j -> let f = start + j / 2 in if f < n then src.(2 * f + j mod 2) else 0.), 2) in
    let b = Buffer.create (n * 6) in
    Mix.render_range ~block:777 p reader 0 n (fun buf k -> Buffer.add_string b (Wav.encode Wav.Pcm24 buf 0 (2 * k)));
    check "a 24-bit file rendered at unity: the same bytes" (Buffer.contents b = pcm);
    let w16 = Wav.encode ~dither:(fun () -> 0.5) Wav.Pcm16 [| -1.; 0.5; 32767. /. 32768. |] 0 3 in
    check "16 bits: -1, 0.5, the largest" (w16 = "\000\128\000\064\255\127")

(* ---- a project saved and read back: the same ---- *)
let () =
  let open Edit in
  let p = empty 44100 in
  let p, t1 = add_track ~name:"Lead \"vox\"" p in
  let p, bus = add_bus p in
  let p, c = add_clip p t1 ~source:3 ~src_start:100 ~len:5000 ~at:250 in
  let p = set_gain p c 0.7123456789012345 in
  let p = set_fades p c ~fade_in:44 ~fade_out:99 in
  let p = set_pan (set_volume p t1 0.5) t1 (-0.25) in
  let p, e = add_effect p (Some t1) Fx.Eq in
  let p = set_param p e 2 4.5 in
  let p, l = add_effect p None Fx.Limiter in
  let p = toggle_bypass p l in
  let p = set_send ~pre:true p t1 bus 0.3 in
  let p, _ = add_region p ~name:"Song 1" 0 4000 in
  let p, _ = add_marker p ~name:"drop" 1234 in
  let p = toggle_mute p bus in
  let p = set_point (set_point p t1 Volume 0 (-6.)) t1 Volume 4410 0.5 in
  let p = set_point p t1 (Param (e, 2)) 100 (-3.) in
  let sources = [ (3, "/home/user/my gig.wav") ] in
  let text = Project.to_string ~master:0.8 p sources in
  (match Project.of_string text with
   | q, m, srcs ->
     check "project: read back the same" (q = p);
     check "project: the master's gain, the sources" (m = 0.8 && srcs = sources);
     check "project: written again the same text" (Project.to_string ~master:m q srcs = text)
   | exception Project.Bad e -> check ("project: read back (" ^ e ^ ")") false);
  check "project: not one" (match Project.of_string "hello" with _ -> false | exception Project.Bad _ -> true)

(* ---- Peaks ---- *)
let () =
  let rate = 1000 in
  (* a gig: 10 s of sound, 3 s of silence, 0.5 s of a cough, 3 s of
     silence, 20 s of sound, 3 s of silence, 15 s of sound *)
  let parts = [ (10000, 0.5); (3000, 0.); (500, 0.3); (3000, 0.); (20000, 0.8); (3000, 0.); (15000, 0.4) ] in
  let frames = List.fold_left (fun a (n, _) -> a + n) 0 parts in
  let b = Peaks.builder ~channels:2 ~frames in
  List.iter (fun (n, amp) ->
      let a = Array.init (2 * n) (fun i -> if i mod 2 = 0 then amp else -. amp *. 0.5) in
      Peaks.feed b a 0 n) parts;
  let p = Peaks.finish b in
  check "peaks: a range's min and max" (Peaks.range p 0 0 1000 = (0.5, 0.5) && Peaks.range p 1 0 1000 = (-0.25, -0.25));
  check "peaks: coarse over the loud part" (Float.abs (Peaks.peak p 0 frames -. 0.8) < 1e-6);
  check "peaks: silence" (Peaks.peak p 10500 12700 = 0.);
  let songs = Peaks.sounds ~gap:(2 * rate) ~min:(5 * rate) p in
  check (Printf.sprintf "silences: three songs, the cough left out (%s)"
           (String.concat " " (List.map (fun (a, b) -> Printf.sprintf "%d-%d" a b) songs)))
    (match songs with
     | [ (a1, b1); (a2, b2); (a3, b3) ] ->
       a1 = 0 && abs (b1 - 10000) <= 256 && abs (a2 - 16500) <= 256 && abs (b2 - 36500) <= 256
       && abs (a3 - 39500) <= 256 && abs (b3 - frames) <= 256
     | _ -> false);
  (match Peaks.of_string (Peaks.to_string p) with
   | Some q -> check "peaks: saved and loaded" (q.frames = frames && Peaks.range q 0 20000 20256 = Peaks.range p 0 20000 20256)
   | None -> check "peaks: loaded" false);
  check "peaks: not a peaks file" (Peaks.of_string "hello" = None);
  (* through a channel, a piece at a time (a 32-bit OCaml's strings) *)
  let f = Filename.temp_file "eut" ".peaks" in
  Out_channel.with_open_bin f (fun oc -> Peaks.save oc p);
  (match In_channel.with_open_bin f Peaks.load with
   | Some q -> check "peaks: saved and loaded through a channel" (q.frames = frames && Peaks.range q 0 20000 20256 = Peaks.range p 0 20000 20256)
   | None -> check "peaks: loaded through a channel" false);
  Sys.remove f

(* ---- what differs by word size (mynos-dchy.31): FLAC's prediction, 24-bit
   samples and 32 coefficients of 15 bits (a 45-bit sum), against Int64 ---- *)
let () =
  Random.init 31;
  let n = 4096 and order = 32 and shift = 14 in
  let coefs = Array.init order (fun _ -> Random.int 32768 - 16384) in
  let s = Array.init n (fun _ -> Random.int (1 lsl 24) - (1 lsl 23)) in
  (* (each step from a history of 24-bit samples, as a real stream's: one
     output against the sum made in Int64) *)
  let ok = ref true in
  for i = order to n - 1 do
    let w = Array.sub s (i - order) (order + 1) in
    let acc = ref 0L in
    for j = 0 to order - 1 do acc := Int64.add !acc (Int64.mul (Int64.of_int coefs.(j)) (Int64.of_int w.(order - 1 - j))) done;
    let want = s.(i) + Int64.to_int (Int64.shift_right !acc shift) in
    Wide.predict w order coefs shift (order + 1);
    if w.(order) <> want then ok := false
  done;
  check (Printf.sprintf "FLAC prediction (%d-bit ints): 45-bit sums as Int64's" Sys.int_size) !ok;
  (* a real 24-bit stream (the package's York Minster): its samples' sum the
     same on either word size (25-bit side channels once overflowed the
     bit reader's cache on 31-bit ints) *)
  let f = "../../packages/euterpe/irs/york-minster.flac" in
  if Sys.file_exists f then begin
    let ic = open_in_bin f in
    let n = ref 0 and peak = ref 0 and sum = ref 0 in
    ignore (Flac.decode (fun b o l -> input ic b o l) (fun chans k ->
        for fr = 0 to k - 1 do
          Array.iter (fun c -> let v = c.(fr) in if abs v > !peak then peak := abs v; sum := (!sum * 31 + v) land 0xFFFFFF) chans;
          incr n
        done));
    close_in ic;
    check (Printf.sprintf "FLAC 24-bit (%d-bit ints): %d frames, peak %d, sum %06x (476730, 7465861, a33420)" Sys.int_size !n !peak !sum)
      (!n = 476730 && !peak = 7465861 && !sum = 0xa33420)
  end

let () =
  if !failures = 0 then print_endline "euterpe core: all checks passed"
  else (Printf.printf "euterpe core: %d failed\n" !failures; exit 1)
