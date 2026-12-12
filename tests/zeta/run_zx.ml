(* tests/zeta: a Zeta game built for the ZX Spectrum (a .z80 snapshot) run
   in packages/zxspectrum's emulator, as run_rom.ml runs an MSX cartridge:
   ROOT FILE.z80 FRAMES [N]. What it shows: the screen's text (the cells
   that are the ROM's characters), the debug port's log (port 0x2F); with
   N, N frames' costs. KEYS, INPUT, POKES with SYM, PNG as run_rom's;
   SOUND: the frames that made a sound (the beeper, a 128K's AY); WAV:
   the run's sound in this file (22050 Hz, 16-bit, stereo); TORN: the
   cells the beam caught while they were being drawn (Spectrum.torn),
   over the run's frames; with SYM and sprites masked (zxbeam.asm's
   zbm_work), the clusters drawn while the beam was on their lines, the
   picture's own check (a cluster put off and redrawn in the next frame
   shows a whole, older picture, which TORN counts). *)

let () =
  let root = Sys.argv.(1) and file = Sys.argv.(2) and frames = int_of_string Sys.argv.(3) in
  (* MODEL=128: a 128K (its two ROMs); FILE "-": none loaded *)
  let rd n = In_channel.with_open_bin (Filename.concat root ("packages/zxspectrum/" ^ n)) In_channel.input_all in
  let rom = if Sys.getenv_opt "MODEL" = Some "128" then rd "128-0.rom" ^ rd "128-1.rom" else rd "48.rom" in
  let m = Spectrum.create ~rom in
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
  let run_frame () =
    match zbm with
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
  for f = 1 to frames do
    apply_input f;
    List.iter (fun (at, k) -> if at = f then Spectrum.queue_keys m (Keyboard.parse k)) keys;
    List.iter (fun (at, a, v) -> if at = f then Spectrum.poke m Emu_proto.Cpu a v) pokes;
    run_frame ();
    watch f;
    if tearing && Spectrum.torn m > 0 then begin
      torn := !torn + Spectrum.torn m; incr torn_frames; if !torn_first = 0 then torn_first := f end;
    if sound then begin
      let a = Spectrum.audio_samples m in
      let peak = ref 0 in
      for k = 0 to String.length a / 2 - 1 do peak := max !peak (abs (String.get_int16_le a (2 * k))) done;
      if !peak > 500 then incr loud;
      Buffer.add_string wav a
    end;
    Buffer.add_string dbg (Spectrum.debug_output m)
  done;
  if tearing then
    Printf.printf "torn: %d cells in %d frames%s\n" !torn !torn_frames
      (if !torn_first > 0 then Printf.sprintf " (the first: %d)" !torn_first else "");
  if zbm <> None then
    Printf.printf "beam: %d clusters of %d caught%s\n" !caught !clusters
      (if !caught > 0 then Printf.sprintf " (the first in frame %d)" !caught_first else "");
  if env "SOUND" <> "" then
    Printf.printf "sound: %s, %d frames of %d\n" (if !loud > 0 then "yes" else "none") !loud frames;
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
  String.split_on_char '\n' (Buffer.contents dbg) |> List.iter (fun l -> if l <> "" then print_endline ("log: " ^ l))
