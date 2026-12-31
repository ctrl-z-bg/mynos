(* tests/zeta: a Zeta game built for the ZX Spectrum (a .z80 snapshot) run
   in packages/zxspectrum's emulator, as run_rom.ml runs an MSX cartridge:
   ROOT FILE.z80 FRAMES [N] (or a .sna, a .szx, or an .rzx: a recording
   played, Spectrum.rzx_report at the end). What it shows: the screen's text (the cells
   that are the ROM's characters), the debug port's log (port 0x2F); with
   N, N frames' costs. KEYS, INPUT, POKES with SYM, PNG as run_rom's;
   SOUND: the frames that made a sound (the beeper, a 128K's AY); WAV:
   the run's sound in this file (22050 Hz, 16-bit, stereo); TORN: the
   cells the beam caught while they were being drawn (Spectrum.torn),
   over the run's frames; with SYM and sprites masked (zxbeam.asm's
   zbm_work), the clusters drawn while the beam was on their lines, the
   picture's own check (a cluster put off and redrawn in the next frame
   shows a whole, older picture, which TORN counts). CONTENTION=0: the
   Spectrum without its contention (mynos-frmu), to compare. With
   ULAplus's palette on at the end, the colours shown ("ulaplus colour:
   RRGGBB", mynos-4zav.10). *)

let () =
  let root = Sys.argv.(1) and file = Sys.argv.(2) and frames = int_of_string Sys.argv.(3) in
  (* MODEL=128: a 128K (its two ROMs); FILE "-": none loaded *)
  let rd n = In_channel.with_open_bin (Filename.concat root ("packages/zxspectrum/" ^ n)) In_channel.input_all in
  let rom = if Sys.getenv_opt "MODEL" = Some "128" then rd "128-0.rom" ^ rd "128-1.rom" else rd "48.rom" in
  (* SNET=FILE: a Spectranet attached, its flash kept in FILE (mynos-rpxa;
     no network here: its sockets fail) *)
  let snet = Option.value (Sys.getenv_opt "SNET") ~default:"" in
  let m : Spectrum.t =
    if snet = "" then Spectrum.create ~rom ()
    else begin
      let rd () = try In_channel.with_open_bin snet In_channel.input_all with _ -> "" in
      let keep s = Out_channel.with_open_bin snet (fun oc -> output_string oc s) in
      let m = Spectrum.create ~spectranet:(rd, keep) ~rom () in
      Spectrum.set_spectranet m true; m
    end in
  (* CONTENTION=0: the machine without contention (as before mynos-frmu),
     to compare *)
  if Sys.getenv_opt "CONTENTION" = Some "0" then Spectrum.set_contention m false;
  if file <> "-" then print_endline ("loaded: " ^ Spectrum.load m file);
  let pairs v = List.filter_map (fun w ->
      match String.index_opt w ':' with
      | Some i -> Some (int_of_string (String.sub w 0 i), String.sub w (i + 1) (String.length w - i - 1))
      | None -> None) (List.filter (( <> ) "") (String.split_on_char ' ' v)) in
  let env k = Option.value (Sys.getenv_opt k) ~default:"" in
  (* a test's keys are the default controls' (SPEC §B4), named as on the
     MSX: the directions become the Spectrum's cursor keys 7 6 5 8 *)
  let zx_names k =
    String.concat "+" (List.map (fun n ->
        let n, rest = match String.index_opt n ':' with
          | Some i -> String.sub n 0 i, String.sub n i (String.length n - i) | None -> n, "" in
        (match n with "UP" -> "7" | "DOWN" -> "6" | "LEFT" -> "5" | "RIGHT" -> "8" | n -> n) ^ rest)
        (String.split_on_char '+' k)) in
  (* KEMPSTON: "FRAME:UDLRF …", the Kempston joystick held so from that
     frame (none of the letters: let go) *)
  let kempston = List.map (fun (f, v) ->
      f, String.fold_left (fun a c -> a lor (match c with
          | 'R' -> 1 | 'L' -> 2 | 'D' -> 4 | 'U' -> 8 | 'F' -> 16 | _ -> 0)) 0 v) (pairs (env "KEMPSTON")) in
  let keys = List.map (fun (f, k) -> f, zx_names k) (pairs (env "KEYS"))
  and input = List.map (fun (f, k) -> f, zx_names k) (pairs (env "INPUT")) in
  let syms = match env "SYM" with
    | f when f <> "" && Sys.file_exists f ->
      In_channel.with_open_bin f In_channel.input_lines |> List.filter_map (fun l ->
          match String.index_opt l ':' with
          | Some i -> (try Some (String.sub l 0 i, int_of_string (String.trim (List.nth (String.split_on_char ' ' (String.trim (String.sub l (i + 1) (String.length l - i - 1)))) 1)))
                       with _ -> None)
          | None -> None)
    | _ -> [] in
  let pokes = List.filter_map (fun w ->
      match String.split_on_char ':' w with
      | [ f; a; v ] ->
        (* SYMBOL+N: N bytes past it (an array's element) *)
        let a, off = match String.index_opt a '+' with
          | Some i -> String.sub a 0 i, int_of_string (String.sub a (i + 1) (String.length a - i - 1))
          | None -> a, 0 in
        let addr = off + match int_of_string_opt a with Some n -> n | None ->
          (match List.assoc_opt a syms with Some n -> n | None -> failwith ("POKES: no symbol " ^ a)) in
        (* the byte a number, or a symbol's value (a scene's number:
           zt_scene_NAME) *)
        let v = match int_of_string_opt v with Some n -> n | None ->
          (match List.assoc_opt v syms with Some n -> n | None -> failwith ("POKES: no symbol " ^ v)) in
        Some (int_of_string f, addr, v)
      | _ -> None) (List.filter (( <> ) "") (String.split_on_char ' ' (env "POKES"))) in
  (* PEEKS (with SYM): "SYMBOL[+N][&MASK] …", bytes of memory watched over
     the run (a test's "expect peek:" lines, the test build then the game
     itself, no log in it): its value after the first frame and each other
     it takes, "peek: SYMBOL… V at FRAME" (the logs' events, read from memory);
     g_zt_scene the scene's name, "scene: NAME at FRAME" (the build's zt_scene_NAME) *)
  let peeks = List.filter (( <> ) "") (String.split_on_char ' ' (env "PEEKS")) |> List.map (fun w ->
      let w0 = w in
      let w, mask = match String.index_opt w '&' with
        | Some i -> String.sub w 0 i, int_of_string (String.sub w (i + 1) (String.length w - i - 1))
        | None -> w, 0xFF in
      let a, off = match String.index_opt w '+' with
        | Some i -> String.sub w 0 i, int_of_string (String.sub w (i + 1) (String.length w - i - 1))
        | None -> w, 0 in
      let addr = off + match int_of_string_opt a with Some n -> n | None ->
        (match List.assoc_opt a syms with Some n -> n | None -> failwith ("PEEKS: no symbol " ^ a)) in
      w0, addr, mask, ref (-1)) in
  let scene_names = List.filter_map (fun (n, v) ->
      if String.length n > 9 && String.sub n 0 9 = "zt_scene_" then Some (v, String.sub n 9 (String.length n - 9)) else None) syms in
  let seen = Buffer.create 256 in
  let watch f =
    List.iter (fun (w, a, mask, last) ->
        let v = Spectrum.peek m Emu_proto.Cpu a land mask in
        if v <> !last then begin
          last := v;
          if w = "g_zt_scene" then
            Printf.bprintf seen "scene: %s at %d\n" (match List.assoc_opt v scene_names with Some n -> n | None -> string_of_int v) f
          else Printf.bprintf seen "peek: %s %d at %d\n" w v f
        end) peeks in
  let dbg = Buffer.create 256 in
  let dpend = ref "" in
  let held = ref [] in
  let wav = Buffer.create (if env "WAV" <> "" then 1 lsl 20 else 0) in
  let sound = env "SOUND" <> "" || env "WAV" <> "" and loud = ref 0 in
  if sound then Spectrum.set_audio m true;
  let tearing = env "TORN" <> "" and torn = ref 0 and torn_frames = ref 0 and torn_first = ref 0 in
  if tearing then Spectrum.count_tears m true;
  (* the keys of INPUT at frame f (in the measured frames too) *)
  let apply_input f =
    List.iter (fun (at, k) ->
        if at = f then begin
          let ks = if k = "" then [] else List.concat_map fst (Keyboard.parse k) in
          List.iter (fun x -> if not (List.mem x ks) then Spectrum.press m x false) !held;
          List.iter (fun x -> Spectrum.press m x true) ks;
          held := ks
        end) input;
    List.iter (fun (at, v) -> if at = f then Spectrum.set_kempston m v) kempston in
  (* the masked sprites' clusters against the beam: zbm_work's start and
     end (its return) against the beam on its lines (IX: the cluster, its
     first and last lines at +6 and +7) in either frame *)
  let zbm = if tearing then List.assoc_opt "zbm_work" syms else None and caught = ref 0 and clusters = ref 0 and caught_first = ref 0 in
  let z = Spectrum.z80 m in
  let flen = if Sys.getenv_opt "MODEL" = Some "128" then 70908 else 69888 in
  let lt, l0 = if flen = 70908 then 228, 63 else 224, 64 in
  let work = ref None in
  (* HITS=l1,l2,… (with SYM): "hit FRAME LABEL" each time one runs, as
     run_rom's (a step's frames, the two machines compared) *)
  let hits = List.filter_map (fun n -> Option.map (fun a -> a, n) (List.assoc_opt n syms))
      (List.filter (( <> ) "") (String.split_on_char ',' (env "HITS"))) in
  let cur_f = ref 0 in
  let run_frame () =
    match zbm with
    | None when hits <> [] ->
      ignore (Spectrum.run_checked m ~check:(fun pc ->
          (match List.assoc_opt pc hits with Some n -> Printf.printf "hit %d %s\n" !cur_f n | None -> ()); false))
    | None -> ignore (Spectrum.run_fast m)
    | Some w ->
      let pk a = Spectrum.peek m Emu_proto.Cpu a in
      ignore (Spectrum.run_checked m ~check:(fun pc ->
          (if pc = w then begin
             let ix = Z80.get z Z80.IX and sp = Z80.get z Z80.SP in
             work := Some (pk sp lor (pk (sp + 1) lsl 8), sp + 2, Spectrum.cycles m, pk (ix + 6), pk (ix + 7))
           end else
             match !work with
             | Some (ret, sp, t0, a, b) when pc = ret && Z80.get z Z80.SP = sp ->
               let t1 = Spectrum.cycles m in
               incr clusters;
               let hit k = let s = k * flen + l0 * lt + lt * a and e = k * flen + l0 * lt + lt * b + 128 in t0 < e && t1 > s in
               if hit (t0 / flen) || hit (t1 / flen) then begin incr caught; if !caught_first = 0 then caught_first := t1 / flen end;
               work := None
             | _ -> ());
          false)) in
  (* BOT (Knossos, with SYM): a player of its own, for many games (the
     owner's beta test): in a room, to its middle along the cross, then out
     by a door (the least visited room's; in the escape, the way it first
     came in: came[]), a jump over spikes or a pit ahead, a jump or another
     door when stuck; SPACE on the screens and cards, at random in the
     duel and now and then. It prints what happens ("bot: …"): scenes,
     rooms, deaths, the axes, the idol, anything amiss (Theseus inside a
     solid block, the frame counter stopped, the PC in the screen) *)
  let bot = env "BOT" <> "" in
  let sym n = match List.assoc_opt n syms with Some a -> a | None -> if bot then failwith ("BOT: no symbol " ^ n) else 0 in
  let pk a = Spectrum.peek m Emu_proto.Cpu a in
  let scene_of v = match List.assoc_opt v scene_names with Some n -> n | None -> string_of_int v in
  let b_scene = ref (-1) and b_room = ref (-1) and b_lives = ref (-1) and b_axes = ref (-1) and b_idol = ref (-1) and b_set = ref (-1) in
  let visits = Hashtbl.create 64 and b_target = ref 0 and b_mid = ref true and b_way = ref [] and b_entered = ref 0 in
  let b_last = ref (-1, -1) and b_still = ref 0 and b_stucks = ref 0 and b_inside = ref 0 and b_frame = ref (-1) and b_frozen = ref 0 in
  let b_rng = ref (Hashtbl.hash (env "POKES") land 0xFFFFFF) in
  let rnd n = b_rng := (!b_rng * 1103 + 12345) land 0xFFFFFF; (!b_rng lsr 8) mod n in
  let blog = Buffer.create 1024 and b_fight = ref 0 in
  let say f fmt = Printf.kbprintf (fun b -> Buffer.add_char b '\n') blog ("bot: %d " ^^ fmt) f in
  let set_keys k =
    let ks = if k = "" then [] else List.concat_map fst (Keyboard.parse k) in
    List.iter (fun x -> if not (List.mem x ks) then Spectrum.press m x false) !held;
    List.iter (fun x -> Spectrum.press m x true) ks;
    held := ks in
  (* a door open: its bit in cell[] (a shut gate's cleared), or a gate
     there whose lever is pulled (gate_of: bits 0-1 the gate here, 6 north;
     2-3 a gate beyond, 7 its room north of the lock's) *)
  let door_open room d =
    let c r = pk (sym "g_cell" + r) in
    let g = pk (sym "g_gate_of" + room) and pulled = pk (sym "g_pulled") in
    let up k = k >= 0 && pulled land (1 lsl k) <> 0 in
    let gate_here = (g land 3) - 1 and beyond = ((g lsr 2) land 3) - 1 in
    (* (a gate's passage bit stays open: the gate shut is its block, drawn
       till its lever is pulled) *)
    if room = 64 then d = 3
    else if gate_here >= 0 && d = (if g land 0x40 <> 0 then 3 else 1) then up gate_here
    else if beyond >= 0 && d = (if g land 0x80 <> 0 then 4 else 2) then up beyond
    else (match d with
      | 1 -> room land 7 <> 0 && c (room - 1) land 64 <> 0
      | 2 -> room land 7 <> 7 && c room land 64 <> 0
      | 3 -> room >= 8 && c (room - 8) land 128 <> 0
      | _ -> (room < 56 && c room land 128 <> 0) || room = 63) in
  let beyond room d = if room = 63 && d = 4 then 64 else match d with 1 -> room - 1 | 2 -> room + 1 | 3 -> room - 8 | _ -> room + 8 in
  let choose room escaping =
    let came = pk (sym "g_came" + room) in
    if escaping && room <> 64 && came <> 0 then came
    else begin
      let ds = List.filter (door_open room) [ 1; 2; 3; 4 ] in
      let ds = if escaping then ds else List.filter (fun d -> not (room = 63 && d = 4)) ds in
      match ds with
      | [] -> 1 + rnd 4
      | _ ->
        let v d = try Hashtbl.find visits (beyond room d) with Not_found -> 0 in
        let best = List.fold_left (fun a d -> min a (v d)) max_int ds in
        let c = List.filter (fun d -> v d = best) ds in
        List.nth c (rnd (List.length c))
    end in
  let bot_step f =
    let z = Spectrum.z80 m in
    let pc = Z80.get z Z80.PC in
    if pc >= 0x4000 && pc < 0x5B00 then say f "CRASH: the PC in the screen (%04X)" pc;
    let fr = pk (sym "sys_frame") in
    if fr = !b_frame then (incr b_frozen; if !b_frozen = 100 then say f "FROZEN: the frame counter stopped") else b_frozen := 0;
    b_frame := fr;
    let sc = pk (sym "g_zt_scene") in
    if sc <> !b_scene then (b_scene := sc; say f "scene %s" (scene_of sc); if scene_of sc = "Fight" then b_fight := f);
    let name = scene_of sc in
    match name with
    | "Play" | "Escape" ->
      let room = pk (sym "g_room") and wx = pk (sym "f_Hero_wx") and wy = pk (sym "f_Hero_wy") and wz = pk (sym "f_Hero_wz") in
      let escaping = name = "Escape" in
      let lives = pk (sym "g_lives") and axes = pk (sym "g_axes") and idol = pk (sym "g_has_idol") and set = pk (sym "g_idol_set") in
      if lives <> !b_lives then begin
        if !b_lives >= 0 && lives < !b_lives then (say f "died in room %d (lives %d)" room lives; b_room := -1);
        b_lives := lives end;
      if axes <> !b_axes then (if !b_axes >= 0 then say f "axe %d in room %d" axes room; b_axes := axes);
      if idol <> !b_idol then (if idol = 1 then say f "idol found in room %d" room; b_idol := idol);
      if set <> !b_set then (if set = 1 then say f "idol set in room %d" room; b_set := set);
      if room <> !b_room then begin
        b_room := room;
        Hashtbl.replace visits room (1 + try Hashtbl.find visits room with Not_found -> 0);
        b_target := choose room escaping; b_mid := true; b_still := 0; b_entered := f;
        (* the room's middle, its lever if one is up (SPACE there), its door *)
        let lk = ((pk (sym "g_gate_of" + room) lsr 4) land 3) - 1 in
        let lever = not escaping && room <> 64 && lk >= 0 && pk (sym "g_pulled") land (1 lsl lk) = 0 in
        b_way := [ `To (50, 50) ] @ (if lever then [ `To (16, 50); `To (16, 64); `Space; `To (16, 50); `To (50, 50) ] else []) @ [ `Door ];
        say f "room %d to door %d%s" room !b_target (if lever then " (its lever first)" else "")
      end;
      (* inside a solid block: the cell under his feet's middle, on the floor *)
      if room <> 64 && wz = 0 && f - !b_entered > 40 then begin
        let cx = (wx + 7) lsr 4 and cy = (wy + 7) lsr 4 in
        if cx < 7 && cy < 7 then begin
          let b = pk (sym "zi_rbuf" + cx + 7 * cy) in
          if List.mem b [ 1; 4; 5; 20; 21; 22 ] then begin
            incr b_inside; if !b_inside <= 5 then say f "INSIDE block %d at cell (%d,%d), room %d (%d,%d)" b cx cy room wx wy end
        end
      end;
      (* toward the next waypoint: along x where y is already right (the
         cross's rows), else along y *)
      let rec next () = match !b_way with
        | `To (tx, ty) :: rest ->
          let dx = tx - wx and dy = ty - wy in
          if abs dx <= 1 && abs dy <= 1 then (b_way := rest; next ())
          else if abs dy <= 1 || (abs dx > 1 && abs dx >= abs dy && (wx < 16 || wx > 82)) then (if dx > 0 then "8" else "5")
          else (if dy > 0 then "6" else "7")
        | `Space :: rest -> b_way := rest; say f "SPACE at the lever, room %d (%d,%d)" room wx wy; "SPACE"
        | `Door :: _ | [] -> (match !b_target with 1 -> "5" | 2 -> "8" | 3 -> "7" | _ -> "6") in
      let dir = next () in
      if dir = "SPACE" then set_keys "SPACE" else begin
      (* a hazard in the cell ahead: jump *)
      let ahead = match dir with
        | "5" -> Some (wx - 4, wy + 7) | "8" -> Some (wx + 18, wy + 7) | "7" -> Some (wx + 7, wy - 4) | "6" -> Some (wx + 7, wy + 18) | _ -> None in
      let hazard = match ahead with
        | Some (x, y) when room <> 64 && x >= 0 && y >= 0 && x < 112 && y < 112 ->
          let b = pk (sym "zi_rbuf" + (x lsr 4) + 7 * (y lsr 4)) in b = 0 || b = 3
        | _ -> false in
      if (wx, wy) = !b_last && dir <> "" then incr b_still else b_still := 0;
      b_last := (wx, wy);
      if !b_still = 120 then begin
        incr b_stucks; say f "stuck in room %d at (%d,%d,%d) heading %s (door %d%s) in %s" room wx wy wz dir !b_target
          (if door_open room !b_target then ", open" else ", shut") name;
        (* stuck off the floor: the picture, the cells round him, layer by layer *)
        if wz > 0 then begin
          let cx = (wx + 7) lsr 4 and cy = (wy + 7) lsr 4 in
          for zz = 0 to 3 do
            let row = Buffer.create 32 in
            for yy = max 0 (cy - 1) to min 6 (cy + 1) do
              for xx = max 0 (cx - 1) to min 6 (cx + 1) do
                Printf.bprintf row "%3d" (pk (sym "zi_rbuf" + xx + 7 * yy + 49 * zz)) done;
              Buffer.add_string row " |" done;
            say f "  layer %d round (%d,%d): %s up %d" zz cx cy (Buffer.contents row) (pk (sym "f_Hero_up"))
          done;
          Out_channel.with_open_bin (Printf.sprintf "stuck-%d.png" f) (fun oc -> output_string oc (Png.to_string ~width:320 ~height:240 (Spectrum.screen m)))
        end;
        (* another open door, by the middle *)
        let others = List.filter (fun d -> d <> !b_target && door_open room d) [ 1; 2; 3; 4 ] in
        (match others with [] -> () | _ -> b_target := List.nth others (rnd (List.length others)));
        b_way := [ `To (50, 50); `Door ]; b_still := 0
      end;
      let jump = hazard || (!b_still > 40 && !b_still mod 40 = 1) || rnd 120 = 0 in
      set_keys (if jump && dir <> "" then "SPACE+" ^ dir else if jump then "SPACE" else dir)
      end
    | "Fight" ->
      (* BOTWIN: the Minotaur down to his last point a second in, the bot's
         blows ending it (the escape played) *)
      if env "BOTWIN" <> "" && !b_fight > 0 && f - !b_fight = 50 then Spectrum.poke m Emu_proto.Cpu (sym "f_Beast_hp") 1;
      if f mod 8 = 0 then set_keys (List.nth [ "SPACE"; "SPACE+5"; "SPACE+8"; "5"; "8"; "6"; "7"; ""; "SPACE+8" ] (rnd 9))
    | _ ->
      b_room := -1;
      set_keys (if f mod 60 < 3 then "SPACE" else "") in
  (* SERVE: the emulator driven a command a line on stdin, each answered
     a line on stdout (a player of the game reading its memory, recording
     its play: the owner's): frames N [KEYS] (N frames run, KEYS held:
     Keyboard's names, "SPACE+8"; "-" none), keys KEYS, peek A [N], poke A
     V (A an address or a symbol of SYM, SYMBOL+N), png FILE, text (the
     screen's, its lines joined by |), log (the debug port's since),
     regs, frame, save FILE / load FILE (a state: Spectrum.save_state's),
     rec start / rec save FILE / rec stop, quit. An error:
     "error: …" *)
  if env "SERVE" <> "" then begin
    let addr w =
      let base, off = match String.index_opt w '+' with
        | Some i -> String.sub w 0 i, int_of_string (String.sub w (i + 1) (String.length w - i - 1))
        | None -> w, 0 in
      (match int_of_string_opt base with
       | Some a -> a
       | None -> (match List.assoc_opt base syms with Some a -> a | None -> failwith ("no symbol " ^ base))) + off in
    let hold k =
      let ks = if k = "-" || k = "" then [] else List.concat_map fst (Keyboard.parse k) in
      List.iter (fun x -> if not (List.mem x ks) then Spectrum.press m x false) !held;
      List.iter (fun x -> Spectrum.press m x true) ks;
      held := ks in
    let pk a = Spectrum.peek m Emu_proto.Cpu (a land 0xFFFF) in
    let one_line s = String.concat "|" (String.split_on_char '\n' (String.trim s)) in
    let rec loop () =
      match In_channel.input_line stdin with
      | None -> ()
      | Some line ->
        let words = List.filter (( <> ) "") (String.split_on_char ' ' (String.trim line)) in
        let go = ref true in
        let reply =
          try match words with
            | [ "frames"; n ] | [ "frames"; n; _ ] ->
              (match words with [ _; _; k ] -> hold k | _ -> ());
              for _ = 1 to int_of_string n do run_frame () done;
              Printf.sprintf "frame %d" (Spectrum.frame m)
            | [ "keys"; k ] -> hold k; "ok"
            | [ "peek"; a ] -> string_of_int (pk (addr a))
            | [ "peek"; a; n ] -> let a = addr a in String.concat " " (List.init (int_of_string n) (fun i -> string_of_int (pk (a + i))))
            | [ "poke"; a; v ] -> Spectrum.poke m Emu_proto.Cpu (addr a) (int_of_string v); "ok"
            | [ "png"; f ] ->
              Out_channel.with_open_bin f (fun oc -> output_string oc (Png.to_string ~width:320 ~height:240 (Spectrum.screen m))); "ok"
            | [ "text" ] -> one_line (Spectrum.screen_text m)
            | [ "log" ] -> one_line (Spectrum.debug_output m)
            | [ "regs" ] -> String.concat " " (List.map (fun (n, v) -> Printf.sprintf "%s=%04X" n v) (Z80.registers z))
            | [ "frame" ] -> string_of_int (Spectrum.frame m)
            | [ "save"; f ] -> Spectrum.save_state m f; "ok"
            | [ "load"; f ] -> held := []; Spectrum.load_state m f
            | [ "rec"; "start" ] -> Spectrum.rzx_record m; "ok"
            | [ "rec"; "save"; f ] -> Spectrum.rzx_record_save m f; Printf.sprintf "ok %d frames" (Spectrum.rzx_recorded m)
            | [ "rec"; "stop" ] -> Spectrum.rzx_record_stop m; "ok"
            | [ "quit" ] -> go := false; "bye"
            | _ -> "error: " ^ line ^ "?"
          with Failure e | Invalid_argument e -> "error: " ^ e in
        print_endline reply; flush stdout;
        if !go then loop () in
    loop ();
    exit 0
  end;
  (* RZXOUT: recorded from frame RZXFROM on (1 by default; after the
     POKES, which a replay cannot make) *)
  let rzx_from = match env "RZXOUT", env "RZXFROM" with "", _ -> 0 | _, "" -> 1 | _, n -> int_of_string n in
  (* SHOTS=N (with PNG): the screen every N frames too, as PNG.FFFFF.png
     (two builds' screens compared: maps, close-ups, cards) *)
  let shots = match env "SHOTS" with "" -> 0 | n -> int_of_string n in
  for f = 1 to frames do
    cur_f := f;
    apply_input f;
    List.iter (fun (at, k) -> if at = f then Spectrum.queue_keys m (Keyboard.parse k)) keys;
    List.iter (fun (at, a, v) -> if at = f then Spectrum.poke m Emu_proto.Cpu a v) pokes;
    if f = rzx_from then Spectrum.rzx_record m;
    run_frame ();
    watch f;
    if shots > 0 && f mod shots = 0 && env "PNG" <> "" then
      Out_channel.with_open_bin (Printf.sprintf "%s.%05d.png" (env "PNG") f) (fun oc ->
        output_string oc (Png.to_string ~width:320 ~height:240 (Spectrum.screen m)));
    if bot && f > 40 then bot_step f;
    if tearing && Spectrum.torn m > 0 then begin
      torn := !torn + Spectrum.torn m; incr torn_frames; if !torn_first = 0 then torn_first := f end;
    if sound then begin
      let a = Spectrum.audio_samples m in
      let peak = ref 0 in
      for k = 0 to String.length a / 2 - 1 do peak := max !peak (abs (String.get_int16_le a (2 * k))) done;
      if !peak > 500 then incr loud;
      Buffer.add_string wav a
    end;
    let said = Spectrum.debug_output m in
    Buffer.add_string dbg said;
    (* (whole lines: one a frame may end halfway) *)
    let said = !dpend ^ said in
    let said = match String.rindex_opt said '\n' with
      | Some i -> dpend := String.sub said (i + 1) (String.length said - i - 1); String.sub said 0 i
      | None -> dpend := said; "" in
    (* "dump NAME" logged by the game (DUMP=DIR): the screen's bitmap in
       DIR/NAME.bits, its lines in order (192 of 32 bytes), as run_rom's
       (two machines' pictures compared: tests/zeta/bits.py) *)
    (match env "DUMP" with
     | "" -> ()
     | dir -> String.split_on_char '\n' said |> List.iter (fun l ->
         let l = String.trim l in
         if String.starts_with ~prefix:"dump " l then
           Out_channel.with_open_bin (Filename.concat dir (String.sub l 5 (String.length l - 5) ^ ".bits")) (fun oc ->
               output_string oc (String.init 6144 (fun i ->
                   let y = i / 32 and c = i mod 32 in
                   Char.chr (Spectrum.peek m Emu_proto.Cpu (0x4000 lor ((y land 0xC0) lsl 5) lor ((y land 7) lsl 8) lor ((y land 0x38) lsl 2) lor c)))))))
  done;
  if tearing then
    Printf.printf "torn: %d cells in %d frames%s\n" !torn !torn_frames
      (if !torn_first > 0 then Printf.sprintf " (the first: %d)" !torn_first else "");
  if zbm <> None then
    Printf.printf "beam: %d clusters of %d caught%s\n" !caught !clusters
      (if !caught > 0 then Printf.sprintf " (the first in frame %d)" !caught_first else "");
  if env "SOUND" <> "" then
    Printf.printf "sound: %s, %d frames of %d\n" (if !loud > 0 then "yes" else "none") !loud frames;
  (* RZXOUT: the run recorded as an .rzx (from its first frame) *)
  (match env "RZXOUT" with
   | "" -> ()
   | f -> Spectrum.rzx_record_save m f; Printf.printf "rzx: %d frames recorded in %s\n" (Spectrum.rzx_recorded m) f);
  (* an .rzx played: how far, how well (the recording kept to: 0 and 0) *)
  (match Spectrum.rzx_report m with Some r -> print_endline r | None -> ());
  (match env "WAV" with
   | "" -> ()
   | f ->
     let n = Buffer.length wav in
     let h = Buffer.create 44 in
     let s4 v = Buffer.add_int32_le h (Int32.of_int v) and s2 v = Buffer.add_int16_le h v in
     Buffer.add_string h "RIFF"; s4 (36 + n); Buffer.add_string h "WAVEfmt "; s4 16; s2 1; s2 2;
     s4 22050; s4 (22050 * 4); s2 4; s2 16; Buffer.add_string h "data"; s4 n;
     Out_channel.with_open_bin f (fun oc -> Buffer.output_buffer oc h; Buffer.output_buffer oc wav));
  (match env "PNG" with
   | "" -> ()
   | f -> Out_channel.with_open_bin f (fun oc -> output_string oc (Png.to_string ~width:320 ~height:240 (Spectrum.screen m))));
  String.split_on_char '\n' (Spectrum.screen_text m)
  |> List.iter (fun l ->
      (* the cells that are not characters ("?"): blanks here *)
      let l = String.trim (String.map (fun c -> if c = '?' then ' ' else c) l) in
      if l <> "" then print_endline ("screen: " ^ l));
  (* ULAplus's palette on (mynos-4zav.10): the colours the screen shows,
     each once, 0xRRGGBB ("# expect ulaplus colour: c86432") *)
  if Spectrum.ulaplus_palette m then begin
    let seen = Hashtbl.create 16 in
    Array.iter (fun c -> Hashtbl.replace seen c ()) (Spectrum.screen m);
    Hashtbl.fold (fun c () acc -> c :: acc) seen [] |> List.sort compare
    |> List.iter (fun c -> Printf.printf "ulaplus colour: %06x\n" c)
  end;
  (* N more frames: each one's cost in T-states (the frame's 69888, a
     128K's 70908, less the time in halt) *)
  if Array.length Sys.argv > 4 then begin
    let n = int_of_string Sys.argv.(4) and z = Spectrum.z80 m in
    (* PROF (with SYM): each routine's T-states a frame, as run_rom's *)
    let prof = Hashtbl.create 64 in
    let table = List.filter (fun (n, a) -> a >= 0x5B00 && not (String.contains n '.') && not (String.ends_with ~suffix:"_end" n)) syms
                |> List.map (fun (n, a) -> a, n) |> List.sort compare |> Array.of_list in
    let owner pc =
      if pc < 0x4000 then "(rom)" else begin
        let lo = ref 0 and hi = ref (Array.length table - 1) in
        if !hi < 0 || pc < fst table.(0) then "(below)" else begin
          while !lo < !hi do let mid = (!lo + !hi + 1) / 2 in if fst table.(mid) <= pc then lo := mid else hi := mid - 1 done;
          snd table.(!lo) end end in
    let profiling = env "PROF" <> "" in
    (* PROFWORST=1: the worst frame's own routines too *)
    let worst = ref (-1, Hashtbl.create 1) in
    let costs = List.init n (fun i ->
        (* a recorded play goes on in the measured frames *)
        apply_input (frames + 1 + i);
        let hf = Hashtbl.create 64 in
        let last = ref (Spectrum.cycles m) and idle = ref 0 and halted = ref (Z80.halted z) and lpc = ref (-1) in
        ignore (Spectrum.run_checked m ~check:(fun pc ->
            let c = Spectrum.cycles m in
            if !halted then idle := !idle + (c - !last)
            else if profiling && !lpc >= 0 then begin
              let o = owner !lpc in Hashtbl.replace prof o ((try Hashtbl.find prof o with Not_found -> 0) + c - !last);
              Hashtbl.replace hf o ((try Hashtbl.find hf o with Not_found -> 0) + c - !last) end;
            last := c; lpc := pc; halted := Z80.halted z; false));
        Buffer.add_string dbg (Spectrum.debug_output m);
        let cost = (if Sys.getenv_opt "MODEL" = Some "128" then 70908 else 69888) - !idle in
        if cost > fst !worst then worst := (cost, hf);
        cost) in
    let sorted = List.sort compare costs in
    Printf.printf "cost: mean %d T, worst %d T, over %d frames\n" (List.fold_left ( + ) 0 costs / n) (List.nth sorted (n - 1)) n;
    Hashtbl.fold (fun k v acc -> (v, k) :: acc) prof [] |> List.sort compare |> List.rev
    |> List.iter (fun (v, k) -> Printf.printf "prof: %-24s %8d T a frame\n" k (v / n));
    if Sys.getenv_opt "PROFWORST" <> None then
      Hashtbl.fold (fun k v acc -> (v, k) :: acc) (snd !worst) [] |> List.sort compare |> List.rev
      |> List.iter (fun (v, k) -> Printf.printf "worst: %-24s %8d T\n" k v);
    if Sys.getenv_opt "COSTS" <> None then
      Printf.printf "costs: %s\n" (String.concat " " (List.map string_of_int costs))
  end;
  print_string (Buffer.contents seen);
  if bot then begin
    print_string (Buffer.contents blog);
    Printf.printf "bot: summary rooms %d, entries %d, stuck %d, inside %d\n" (Hashtbl.length visits)
      (Hashtbl.fold (fun _ v a -> a + v) visits 0) !b_stucks !b_inside
  end;
  String.split_on_char '\n' (Buffer.contents dbg) |> List.iter (fun l -> if l <> "" then print_endline ("log: " ^ l))
