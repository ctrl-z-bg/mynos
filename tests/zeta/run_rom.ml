(* A ROM in packages/msx's emulator (C-BIOS, MSX1), headless: N frames,
   then its screen's text and what it printed on the debugdevice.
     run_rom.byte ROOT ROM FRAMES *)

let read f = In_channel.with_open_bin f In_channel.input_all

let () =
  let root = Sys.argv.(1) and rom = Sys.argv.(2) and frames = int_of_string Sys.argv.(3) in
  let cb f = read (Filename.concat root ("third_party/cbios/" ^ f)) in
  (* MODEL=msx2: an MSX2 (C-BIOS's, its SUB-ROM) *)
  let msx2 = Sys.getenv_opt "MODEL" = Some "msx2" in
  let machine two = if two then
      Msx.create ~sub:(cb "cbios_sub.rom") ~bios:(cb "cbios_main_msx2.rom") ~logo:(cb "cbios_logo_msx2.rom") ()
    else Msx.create ~bios:(cb "cbios_main_msx1.rom") ~logo:(cb "cbios_logo_msx1.rom") () in
  let m = machine msx2 in
  (* a scenario's frames are the MSX1's; the MSX2's C-BIOS takes longer
     to start a cartridge, and its screen 4 longer to set up: on the MSX2
     the events come later by the difference between the frames at which
     the game counts its first (sys_frame, in its symbols: REF="ROM SYM",
     the MSX1's image and symbols, and SYM, this one's), else at which its
     INIT (the header's bytes 2-3) runs *)
  let sym_of file name =
    try In_channel.with_open_bin file In_channel.input_lines |> List.find_map (fun l ->
        match String.index_opt l ':' with
        | Some i when String.sub l 0 i = name ->
          int_of_string_opt (List.nth (List.filter (( <> ) "") (String.split_on_char ' ' (String.sub l (i + 1) (String.length l - i - 1)))) 1)
        | _ -> None)
    with _ -> None in
  (* (the INIT's frame, and the frame the counter reaches 1, if it does) *)
  let start two rom sym =
    let m = machine two in
    ignore (Msx.load m rom);
    let r = read rom in
    let init = Char.code r.[2] lor (Char.code r.[3] lsl 8) in
    (* its INIT *)
    let rec boot f = if f > 2000 then f else
        match Msx.run_checked m ~check:(fun pc -> pc = init) with
        | Msx.Breakpoint _ -> f
        | _ -> boot (f + 1) in
    let f0 = boot 0 in
    match Option.bind sym (fun f -> sym_of f "sys_frame") with
    | Some a ->
      (* then the frame its counter, cleared by the game, reaches 1 *)
      let is v = Msx.peek m Emu_proto.Cpu a = v && Msx.peek m Emu_proto.Cpu (a + 1) = 0 in
      let rec until v f = if f > f0 + 2000 || is v then f else (ignore (Msx.run_fast m); until v (f + 1)) in
      let f1 = until 1 (until 0 f0) in
      f0, (if f1 <= f0 + 2000 then Some f1 else None)
    | None -> f0, None in
  (* both counters seen at 1: their difference; else the INITs' (a build
     whose counter skips 1, a slow first frame: 0, then 2) *)
  let diff (a0, a1) (b0, b1) = match a1, b1 with Some x, Some y -> x - y | _ -> a0 - b0 in
  let offset =
    if not msx2 then 0
    else match Option.map (String.split_on_char ' ') (Sys.getenv_opt "REF") with
      | Some [ r; s ] -> diff (start true rom (Sys.getenv_opt "SYM")) (start false r (Some s))
      | _ -> diff (start true rom None) (start false rom None) in
  if Sys.getenv_opt "OFFSET" <> None then Printf.printf "offset %d\n" offset;
  let loaded = Msx.load m rom in
  print_endline ("loaded: " ^ loaded);
  (* stray writes into the cartridge (a program in ROM writing its own
     code or data: on a MegaROM a write between 0x6000 and 0x7FFF switches
     a bank; Knossos's port, mynos-4zav.77): every write but Zeta's to an
     ASCII16 MegaROM's page 2 register (0x7000-0x77FF); a Konami's not
     looked at. "rom write: N writes, the first at PC … to … in frame …" *)
  let romw = ref [] and romw_n = ref 0 and cur_frame = ref 0 and rvb = ref (-1) in
  let musatt = ref None and sndch = ref None and mute = Array.make 3 0 and muted = ref [] in
  let has s sub = let n = String.length s and k = String.length sub in
    let rec go i = i + k <= n && (String.sub s i k = sub || go (i + 1)) in go 0 in
  if not (has loaded "Konami") then
    Msx.set_cart_hook m (Some (fun pc a _ ->
        (* (the BIOS's, below 0x4000: its RAM sought at the boot, in every slot) *)
        let legit = pc < 0x4000 || (has loaded "ASCII16" && a >= 0x7000 && a < 0x7800) in
        if not legit then begin
          incr romw_n;
          let bk = if !rvb >= 0 && pc >= 0x8000 then Printf.sprintf " (bank %d)" (Msx.peek m Emu_proto.Cpu !rvb) else "" in
          if List.length !romw < 6 && not (List.exists (fun (p, b, _, _) -> p = pc && b = bk) !romw) then romw := (pc, bk, a, !cur_frame) :: !romw
        end));
  Msx.set_vram_check m true;
  let dbg = Buffer.create 256 in
  let dpend = ref "" in
  (* KEYS="250:SPACE 420:SPACE": keys pressed at those frames *)
  let keys = match Sys.getenv_opt "KEYS" with
    | Some k -> List.filter_map (fun w ->
        match String.index_opt w ':' with
        | Some i -> Some (int_of_string (String.sub w 0 i), String.sub w (i + 1) (String.length w - i - 1))
        | None -> None) (String.split_on_char ' ' k)
    | None -> [] in
  (* POKES="400:g_zt_next:4 …" with SYM=GAME.sym: a byte written into the
     memory at that frame (a test's shortcut to a state) *)
  let syms = match Sys.getenv_opt "SYM" with
    | Some f when f <> "" && Sys.file_exists f ->
      In_channel.with_open_bin f In_channel.input_lines |> List.filter_map (fun l ->
          match String.index_opt l ':' with
          | Some i -> (try Some (String.sub l 0 i, int_of_string (String.trim (List.nth (String.split_on_char ' ' (String.trim (String.sub l (i + 1) (String.length l - i - 1)))) 1)))
                       with _ -> None)
          | None -> None)
    | _ -> [] in
  (* (page 2's code: its bank at a stray write, rv_bank, with SYM) *)
  (match List.assoc_opt "rv_bank" syms with Some a -> rvb := a | None -> ());
  (match List.assoc_opt "rv_snd_ch" syms, List.assoc_opt "rv_mus_on" syms with
   | Some c, Some o -> sndch := Some (c, o) | _ -> ());
  musatt := List.assoc_opt "rv_mus_att" syms;
  let pokes = match Sys.getenv_opt "POKES" with
    | Some p -> List.filter_map (fun w ->
        match String.split_on_char ':' w with
        | [ f; a; v ] ->
          (* an address, a symbol, or symbol+N (a field's high bytes: +256) *)
          let sym a = match List.assoc_opt a syms with Some n -> n | None -> failwith ("POKES: no symbol " ^ a) in
          let addr = match int_of_string_opt a, String.index_opt a '+' with
            | Some n, _ -> n
            | None, Some i -> sym (String.sub a 0 i) + int_of_string (String.sub a (i + 1) (String.length a - i - 1))
            | None, None -> sym a in
          (* (the byte a number, or a symbol's value: a scene's, zt_scene_NAME, as run_zx's) *)
          let v = match int_of_string_opt v with Some n -> n | None -> sym v in
          Some (int_of_string f, addr, v)
        | _ -> None) (String.split_on_char ' ' p)
    | None -> [] in
  (* PEEKS="SYMBOL[+N][&MASK] …" (run_zx's): those bytes each time they
     change, "peek: SYMBOL… V at FRAME"; SOUND=1: whether the PSG sounded *)
  let peeks = match Sys.getenv_opt "PEEKS" with
    | Some p -> List.filter (( <> ) "") (String.split_on_char ' ' p) |> List.map (fun w0 ->
        let cut c w = match String.index_opt w c with
          | Some i -> String.sub w 0 i, Some (int_of_string (String.sub w (i + 1) (String.length w - i - 1))) | None -> w, None in
        let w, mask = cut '&' w0 in
        let a, off = cut '+' w in
        let a = match int_of_string_opt a, List.assoc_opt a syms with
          | Some n, _ | None, Some n -> n | None, None -> failwith ("PEEKS: no symbol " ^ a) in
        w0, a + Option.value off ~default:0, Option.value mask ~default:0xFF, ref (-1))
    | None -> [] in
  let sounded = ref false in
  (* (g_zt_scene: the scene's name, "scene: NAME at FRAME", as run_zx's:
     the build's zt_scene_NAME) *)
  let scene_names = List.filter_map (fun (n, v) ->
      if String.length n > 9 && String.sub n 0 9 = "zt_scene_" then Some (v, String.sub n 9 (String.length n - 9)) else None) syms in
  let watch f =
    List.iter (fun (w, a, mask, last) ->
        let v = Msx.peek m Emu_proto.Cpu a land mask in
        if v <> !last then begin
          last := v;
          if w = "g_zt_scene" then
            Printf.printf "scene: %s at %d\n" (match List.assoc_opt v scene_names with Some n -> n | None -> string_of_int v) f
          else Printf.printf "peek: %s %d at %d\n" w v f
        end) peeks;
    let r = Msx.psg_registers m in
    if List.exists (fun k -> r.(8 + k) land 15 > 0 && (r.(7) lsr k) land 9 <> 9) [ 0; 1; 2 ] then sounded := true in
  (* INPUT="F:KEY+KEY F: …": the keys held from frame F on, exactly (a
     recorded play: msx --record) *)
  let input = match Sys.getenv_opt "INPUT" with
    | Some k -> List.filter_map (fun w ->
        match String.index_opt w ':' with
        | Some i -> Some (int_of_string (String.sub w 0 i), String.sub w (i + 1) (String.length w - i - 1))
        | None -> None) (List.filter (( <> ) "") (String.split_on_char ' ' k))
    | None -> [] in
  let held = ref [] in
  (* PNGS="F1 F2 …" with PNG=out_%d.png: a picture at each of those frames,
     in one run (a comparison's many points without starting again) *)
  let pngs = match Sys.getenv_opt "PNGS" with
    | Some l -> List.filter_map int_of_string_opt (String.split_on_char ' ' l)
    | None -> [] in
  let snap f =
    match Sys.getenv_opt "PNG" with
    | Some pat when pat <> "" ->
      let px = Msx.screen m in
      let width = if Array.length px = 576 * 228 then 576 else 288 in
      let name = Printf.sprintf (Scanf.format_from_string pat "%d") f in
      Out_channel.with_open_bin name (fun oc ->
          output_string oc (Png.to_string ~width ~height:(Array.length px / width) px))
    | _ -> () in
  (* the keys of INPUT at frame f (in the measured frames too) *)
  let apply_input f =
    List.iter (fun (at, k) ->
        if at + offset = f then begin
          let ks = if k = "" then [] else List.concat_map fst (Msx_keys.parse k) in
          List.iter (fun x -> if not (List.mem x ks) then Msx.press m x false) !held;
          List.iter (fun x -> Msx.press m x true) ks;
          held := ks
        end) input in
  let scc_last = ref None in
  for f = 1 to frames + offset do
    cur_frame := f - offset;
    apply_input f;
    List.iter (fun (at, k) -> if at + offset = f then Msx.queue_keys m (Msx_keys.parse k)) keys;
    List.iter (fun (at, a, v) -> if at + offset = f then Msx.poke m Emu_proto.Cpu a v) pokes;
    (* HITS=FILE.sym:l1,l2,…: the frames where those labels run (two ROMs'
       timings compared, a step at a time) *)
    (* WATCH=ADDR[:FROM] (hex): each change of that byte, "watch: V at FRAME pc
       PC", from frame FROM (a stray write found) *)
    (match Option.map (String.split_on_char ':') (Sys.getenv_opt "WATCH") with
     | Some (a :: rest) when a <> "" && f >= (match rest with fr :: _ -> int_of_string fr | [] -> 0) ->
       let addr = int_of_string ("0x" ^ a) in
       let last = ref (Msx.peek m Emu_proto.Cpu addr) and prev = ref 0 in
       (* (WATCHBANK=ADDR: the bank byte shown with the last 48 PCs before it) *)
       let bk = Option.map (fun b -> int_of_string ("0x" ^ b)) (Sys.getenv_opt "WATCHBANK") in
       let ring = Array.make 48 (0, 0) and ri = ref 0 in
       ignore (Msx.run_checked m ~check:(fun pc ->
           let v = Msx.peek m Emu_proto.Cpu addr in
           if v <> !last then begin
             Printf.printf "watch: %d at %d pc %04X\n" v f !prev; last := v;
             if bk <> None then
               for k = 0 to 47 do let (p, b) = ring.((!ri + k) mod 48) in Printf.printf "  %04X b%d\n" p b done
           end;
           ring.(!ri) <- (pc, (match bk with Some b -> Msx.peek m Emu_proto.Cpu b | None -> 0)); ri := (!ri + 1) mod 48;
           prev := pc; false))
     | _ ->
    match Sys.getenv_opt "HITS" with
     | Some h when h <> "" ->
       let f_sym, ls = match String.split_on_char ':' h with [ a; b ] -> a, String.split_on_char ',' b | _ -> failwith "HITS=FILE:labels" in
       let syms = In_channel.with_open_bin f_sym In_channel.input_lines |> List.filter_map (fun l ->
           try Scanf.sscanf l "%s@: EQU 0x%x" (fun n a -> if List.mem n ls then Some (a, n) else None) with _ -> None) in
       ignore (Msx.run_checked m ~check:(fun pc ->
           (match List.assoc_opt pc syms with
            | Some n ->
              Printf.printf "hit %d %s" f n;
              (match Sys.getenv_opt "HITMEM" with
               | Some r -> let a, b = Scanf.sscanf r "%x..%x" (fun a b -> a, b) in
                 for k = a to b do Printf.printf " %02X" (Msx.peek m Emu_proto.Cpu k) done
               | None -> ());
              print_newline ()
            | None -> ()); false))
     | _ -> ignore (Msx.run_fast m));
    (* the music muted: a channel no effect has (rv_snd_ch's +0 clear), the
       music on, sounding there (its volume +1 past rv_mus_att's, a tone
       +2, +3), the PSG's silent, or that tone off in the mixer, 25 frames
       on end (a game's sound left wrong: Knossos's lyre silent after a
       close-up). With SYM *)
    (match !sndch with
     | Some (ch, on) when Msx.peek m Emu_proto.Cpu on <> 0 ->
       let r = Msx.psg_registers m in
       for c = 0 to 2 do
         let b = ch + 14 * c in
         let pk o = Msx.peek m Emu_proto.Cpu (b + o) in
         let att = match !musatt with Some a -> Msx.peek m Emu_proto.Cpu (a + c) | None -> 0 in
         let v = pk 1 and per = (pk 2 lsl 8) lor pk 3 in
         let pv = r.(8 + c) land 15 and toff = r.(7) land (1 lsl c) <> 0 in
         if pk 0 = 0 && v > att && per <> 0 && (pv = 0 || toff) then begin
           mute.(c) <- mute.(c) + 1;
           if mute.(c) = 25 && List.length !muted < 6 then
             muted := Printf.sprintf "channel %c from frame %d (the music's volume %d, the PSG's %d%s)"
                 (Char.chr (65 + c)) (f - offset - 24) v pv (if toff then ", its tone off" else "") :: !muted
         end else mute.(c) <- 0
       done
     | _ -> ());
    (* PSG=1: the PSG's tone periods, mixer and volumes after each frame *)
    if Sys.getenv_opt "PSG" <> None then begin
      let r = Msx.psg_registers m in
      Printf.printf "psg %d: %03X %03X %03X n%02X m%02X v%X %X %X\n" f
        ((r.(1) land 15) lsl 8 lor r.(0)) ((r.(3) land 15) lsl 8 lor r.(2)) ((r.(5) land 15) lsl 8 lor r.(4))
        (r.(6) land 31) (r.(7) land 63) (r.(8) land 15) (r.(9) land 15) (r.(10) land 15)
    end;
    (* a Konami SCC cartridge: the SCC's registers when they change (the
       periods, the volumes, the channels on, samples 0 and 8 of each
       wave), the frame last: "# expect scc: per …" *)
    (match Msx.scc_registers m with
     | Some r when Some r <> !scc_last ->
       scc_last := Some r;
       Printf.printf "scc: per %s vol %s on %02X w %s (frame %d)\n"
         (String.concat " " (List.init 5 (fun c -> Printf.sprintf "%03X" r.(c))))
         (String.concat " " (List.init 5 (fun c -> Printf.sprintf "%X" r.(5 + c)))) r.(10)
         (String.concat " " (List.init 4 (fun w -> Printf.sprintf "%d,%d" r.(11 + 32 * w) r.(11 + 32 * w + 8)))) f
     | _ -> ());
    (* SAT=a..b: the sprite attribute table's first entries (y, x, pattern)
       after each frame of that range: two ROMs' positions compared *)
    (match Sys.getenv_opt "SAT" with
     | Some r when String.contains r '.' ->
       let a, b = Scanf.sscanf r "%d..%d" (fun a b -> a, b) in
       if f >= a && f <= b then begin
         let at = Msx.peek m Emu_proto.Cpu 0xF928 lor (Msx.peek m Emu_proto.Cpu 0xF929 lsl 8) in
         Printf.printf "sat %d:" f;
         for k = 0 to 15 do
           Printf.printf " %d,%d,%d" (Msx.peek m Emu_proto.Vram (at + 4 * k)) (Msx.peek m Emu_proto.Vram (at + 4 * k + 1))
             (Msx.peek m Emu_proto.Vram (at + 4 * k + 2))
         done;
         print_newline ()
       end
     | _ -> ());
    (* MEM=AAAA..BBBB (hex): those bytes of the CPU's memory after each frame *)
    (match Sys.getenv_opt "MEM" with
     | Some r when r <> "" ->
       let a, b = Scanf.sscanf r "%x..%x" (fun a b -> a, b) in
       Printf.printf "mem %d:" f;
       for k = a to b do Printf.printf " %02X" (Msx.peek m Emu_proto.Cpu k) done;
       print_newline ()
     | _ -> ());
    watch f;
    let said = Msx.debug_output m in
    Buffer.add_string dbg said;
    (* (whole lines: one a frame may end halfway) *)
    let said = !dpend ^ said in
    let said = match String.rindex_opt said '\n' with
      | Some i -> dpend := String.sub said (i + 1) (String.length said - i - 1); String.sub said 0 i
      | None -> dpend := said; "" in
    (* "vram NAME" logged by the game: the sum of screen 2's tables (the
       patterns, names and colours) after that frame, "vram: NAME MD5" *)
    String.split_on_char '\n' said |> List.iter (fun l ->
        let l = String.trim l in
        if String.starts_with ~prefix:"vram " l then
          Printf.printf "vram: %s %s\n" (String.sub l 5 (String.length l - 5))
            (Digest.to_hex (Digest.string (String.init 0x3800 (fun i -> Char.chr (Msx.peek m Emu_proto.Vram i)))));
        (* "dump NAME" (DUMP=DIR): screen 2's bitmap in DIR/NAME.bits, its
           lines in order (192 of 32 bytes), as run_zx's *)
        match Sys.getenv_opt "DUMP" with
        | Some dir when dir <> "" && String.starts_with ~prefix:"dump " l ->
          Out_channel.with_open_bin (Filename.concat dir (String.sub l 5 (String.length l - 5) ^ ".bits")) (fun oc ->
              output_string oc (String.init 6144 (fun i ->
                  let y = i / 32 and c = i mod 32 in
                  Char.chr (Msx.peek m Emu_proto.Vram ((y / 8) * 256 + c * 8 + y mod 8)))))
        | _ -> ());
    if List.mem (f - offset) pngs then snap (f - offset)
  done;
  if Sys.getenv_opt "SOUND" = Some "1" then print_endline (if !sounded then "sound: yes" else "sound: none");
  (* PNG=file: the last frame's picture *)
  (match Sys.getenv_opt "PNG" with
   | Some f when f <> "" && pngs = [] ->
     let px = Msx.screen m in
     let width = if Array.length px = 576 * 228 then 576 else 288 in
     Out_channel.with_open_bin f (fun oc ->
         output_string oc (Png.to_string ~width ~height:(Array.length px / width) px))
   | _ -> ());
  (match Msx.screen_text m with
   | s -> String.split_on_char '\n' s |> List.iter (fun l -> if String.trim l <> "" then print_endline ("screen: " ^ String.trim l))
   | exception Failure _ when (let m = Msx.peek m Emu_proto.Cpu 0xFCAF in m = 2 || m = 4) ->
     (* screen 2 with the font loaded: the name table's bytes are the
        characters (the pattern of code c is the font's c); not in the
        bitmap screens *)
     (* the table shown: NAMBAS (0xF922), which a Scroller cells moves
        between 0x1800 and 0x1C00 *)
     let nb = Msx.peek m Emu_proto.Cpu 0xF922 lor (Msx.peek m Emu_proto.Cpu 0xF923 lsl 8) in
     let base = if nb = 0x1C00 then 0x1C00 else 0x1800 in
     for row = 0 to 23 do
       let l = String.init 32 (fun col ->
           let c = Msx.peek m Emu_proto.Vram (base + row * 32 + col) in
           if c >= 32 && c < 127 then Char.chr c else ' ') in
       if String.trim l <> "" then print_endline ("screen: " ^ String.trim l)
     done
   | exception Failure _ -> ());
  (* with a 4th argument N: N more frames, each one's cost in T-states (the
     frame's 59736 less those spent in halt: the game's work, the interrupt
     included), as msxdsl's --profile counts it *)
  if Array.length Sys.argv > 4 then begin
    let n = int_of_string Sys.argv.(4) in
    let z = Msx.z80 m in
    (* PROF=FILE.sym: the T-states of each routine (the symbol at or below
       the instruction's address, local labels left out), over the N frames *)
    let prof = match Sys.getenv_opt "PROF" with
      | Some f when f <> "" ->
        let syms = In_channel.with_open_bin f In_channel.input_lines |> List.filter_map (fun l ->
            match String.index_opt l ':' with
            | Some i when not (String.contains (String.sub l 0 i) '.')
                          && not (String.ends_with ~suffix:"_end" (String.sub l 0 i)) ->
              (try Some (int_of_string (String.trim (List.nth (String.split_on_char ' ' (String.trim (String.sub l (i + 1) (String.length l - i - 1)))) 1)), String.sub l 0 i)
               with _ -> None)
            | _ -> None) in
        let syms = Array.of_list (List.sort compare (List.filter (fun (a, _) -> a >= 0x4000 && a < 0xC000) syms)) in
        Some (syms, Hashtbl.create 64)
      | _ -> None in
    let owner syms pc =
      let lo = ref 0 and hi = ref (Array.length syms - 1) in
      if !hi < !lo || pc < fst syms.(0) then "(below)" else begin
        while !lo < !hi do let mid = (!lo + !hi + 1) / 2 in if fst syms.(mid) <= pc then lo := mid else hi := mid - 1 done;
        snd syms.(!lo) end in
    (* PROFASM=FILE.asm (Zeta's --asm, with PROF its .sym): the MegaROM's
       banked code told apart, page 2's bank read from rv_bank *)
    let banked = match Sys.getenv_opt "PROFASM", prof with
      | Some f, Some (syms, _) when f <> "" ->
        let addr = Hashtbl.create 1024 in
        Array.iter (fun (a, n) -> Hashtbl.replace addr n a) syms;
        let tbl = Hashtbl.create 16 and cur = ref 0 in
        In_channel.with_open_bin f In_channel.input_lines |> List.iter (fun l ->
            if String.starts_with ~prefix:"; ---- bank " l || String.starts_with ~prefix:"; ==== bank " l then
              (* Zeta's "; ---- bank N", msxdsl's "; ==== bank N (…)" *)
              cur := (match String.split_on_char ' ' (String.sub l 12 (String.length l - 12)) with
                  | n :: _ -> (try int_of_string n with _ -> 0) | [] -> 0)
            else if !cur >= 2 && String.length l > 1 && l.[String.length l - 1] = ':' && l.[0] <> ' ' then begin
              let n = String.sub l 0 (String.length l - 1) in
              match Hashtbl.find_opt addr n with
              | Some a -> Hashtbl.replace tbl !cur ((a, n) :: (try Hashtbl.find tbl !cur with Not_found -> []))
              | None -> ()
            end);
        let tbl = Hashtbl.fold (fun b l acc -> (b, Array.of_list (List.sort compare l)) :: acc) tbl [] in
        let rv = match List.find_opt (fun (_, n) -> n = "rv_bank") (Array.to_list syms) with
          | Some (a, _) -> a | None -> 0 in
        ignore rv;
        Some tbl
      | _ -> None in
    let rv_bank = match Sys.getenv_opt "PROFASM", Option.bind (Sys.getenv_opt "PROF") (fun f ->
        List.find_map (fun l -> try Scanf.sscanf l "rv_bank: EQU 0x%x" (fun a -> Some a) with _ -> None)
          (In_channel.with_open_bin f In_channel.input_lines)) with
      | Some _, Some a -> a | _ -> 0 in
    let owner syms pc = match banked with
      | Some tbl when pc >= 0x8000 && pc < 0xC000 && rv_bank > 0 ->
        let b = Msx.peek m Emu_proto.Cpu rv_bank in
        (match List.assoc_opt b tbl with
         | Some a when Array.length a > 0 && pc >= fst a.(0) -> Printf.sprintf "%s@%d" (owner a pc) b
         | _ -> owner syms pc)
      | _ -> owner syms pc in
    (* PROFWORST=1 (with PROF): the worst frame's own routines too *)
    let worst = ref (-1, Hashtbl.create 1) in
    let costs = List.init n (fun i ->
        (* a recorded play goes on in the measured frames *)
        apply_input (frames + offset + 1 + i);
        let hf = Hashtbl.create 64 in
        let last = ref (Msx.cycles m) and idle = ref 0 and halted = ref (Z80.halted z) and lpc = ref (-1) in
        ignore (Msx.run_checked m ~check:(fun pc ->
            let c = Msx.cycles m in
            if !halted then idle := !idle + (c - !last)
            else (match prof with
                | Some (syms, h) when !lpc >= 0 ->
                  let o = if !lpc < 0x4000 then "(bios)" else owner syms !lpc in
                  Hashtbl.replace h o ((try Hashtbl.find h o with Not_found -> 0) + (c - !last));
                  Hashtbl.replace hf o ((try Hashtbl.find hf o with Not_found -> 0) + (c - !last))
                | _ -> ());
            last := c; lpc := pc; halted := Z80.halted z; false));
        let cost = 59736 - !idle in
        if cost > fst !worst then worst := (cost, hf);
        cost) in
    let sorted = List.sort compare costs in
    (* the mean: C-BIOS scans the keyboard in some frames' interrupts, a
       step a median can land on *)
    Printf.printf "cost: mean %d T, worst %d T, over %d frames\n" (List.fold_left ( + ) 0 costs / n) (List.nth sorted (n - 1)) n;
    (match prof with
     | Some (_, h) ->
       Hashtbl.fold (fun k v acc -> (v, k) :: acc) h [] |> List.sort compare |> List.rev
       |> List.iter (fun (v, k) -> Printf.printf "prof: %-24s %8d T a frame\n" k (v / n));
       if Sys.getenv_opt "PROFWORST" <> None then
         Hashtbl.fold (fun k v acc -> (v, k) :: acc) (snd !worst) [] |> List.sort compare |> List.rev
         |> List.iter (fun (v, k) -> Printf.printf "worst: %-24s %8d T\n" k v)
     | None -> ());
    if Sys.getenv_opt "COSTS" <> None then
      Printf.printf "costs: %s\n" (String.concat " " (List.map string_of_int costs))
  end;
  if !muted <> [] then Printf.printf "music muted: %s\n" (String.concat "; " (List.rev !muted));
  if !romw_n > 0 then
    Printf.printf "rom write: %d writes, at %s\n" !romw_n
      (String.concat ", " (List.rev_map (fun (pc, bk, a, f) ->
           Printf.sprintf "PC 0x%04X%s to 0x%04X in frame %d" pc bk a f) !romw));
  (match Msx.vram_too_fast m with
   | [] -> ()
   | (pc, f) :: _ as l -> Printf.printf "vram too fast: %d accesses, the first at PC 0x%04X in frame %d\n" (List.length l) pc f);
  (* the sprites shown: the SAT's entries (ATRBAS: screen 1 and 2 0x1B00,
     screen 4 0x1E00) up to the terminator, y = 208 (sprite mode 2: 216) *)
  let peek a = Msx.peek m Emu_proto.Cpu a in
  let sat = peek 0xF928 lor (peek 0xF929 lsl 8) and stop = if peek 0xFCAF >= 4 then 216 else 208 in
  let rec count i = if i >= 32 || Msx.peek m Emu_proto.Vram (sat + 4 * i) = stop then i else count (i + 1) in
  Printf.printf "sprites: %d\n" (count 0);
  String.split_on_char '\n' (Buffer.contents dbg) |> List.iter (fun l -> if l <> "" then print_endline ("log: " ^ l))
