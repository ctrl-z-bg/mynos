(* The MSX's modules on the host (tests/msx/run.sh), without MyNOS: the
   VDP through its ports, the cartridges' mappers on made-up MegaROMs,
   the PSG's pitch, C-BIOS started without a cartridge (its message read
   from the screen), Westen House started (Graphics II, sprites), a state
   saved and loaded; the V9938, C-BIOS's MSX2, Robotron if it is there;
   the test ROMs of tests/msx/rom against openMSX's results. A line per
   check, "msx: ... ok". *)

let read f = let ic = open_in_bin f in let s = really_input_string ic (in_channel_length ic) in close_in ic; s
let all = ref true
let ok n b = Printf.printf "msx: %-56s %s\n%!" n (if b then "ok" else "FAIL"); if not b then all := false

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in go 0

(* a MegaROM of [banks] banks of 8 KB, "AB" at its start, bank i's first
   byte i, and [writes] LD (nnnn),A in its code: their addresses *)
let megarom banks writes =
  let b = Bytes.make (banks * 0x2000) '\000' in
  Bytes.blit_string "AB\x10\x40" 0 b 0 4;
  List.iteri (fun i a ->
      Bytes.set b (16 + 3 * i) '\x32';
      Bytes.set b (17 + 3 * i) (Char.chr (a land 0xFF));
      Bytes.set b (18 + 3 * i) (Char.chr (a lsr 8))) writes;
  for i = 1 to banks - 1 do Bytes.set b (i * 0x2000) (Char.chr i) done;
  Bytes.to_string b

let first c i = match Cartridge.block c i with Some (b, o) -> Char.code (Bytes.get b o) | None -> -1

let () =
  let dir = Sys.argv.(1) in
  (* the VDP *)
  let v = Vdp.create () in
  Vdp.write_ctrl v 0x00; Vdp.write_ctrl v (0x40 lor 0x18);      (* write at 0x1800 *)
  List.iter (Vdp.write_data v) [ 1; 2; 3 ];
  Vdp.write_ctrl v 0x00; Vdp.write_ctrl v 0x18;               (* read from 0x1800 *)
  let r = List.init 3 (fun _ -> Vdp.read_data v) in
  ok "vdp: three bytes written at 0x1800, read back" (r = [ 1; 2; 3 ]);
  Vdp.write_ctrl v 0xF4; Vdp.write_ctrl v 0x87;               (* register 7 *)
  ok "vdp: register 7 written" (Vdp.register v 7 = 0xF4);
  Vdp.write_ctrl v 0x20; Vdp.write_ctrl v 0x81;               (* interrupts on *)
  for y = 0 to 191 do Vdp.line v y done;
  ok "vdp: no interrupt before line 192" (not (Vdp.irq v));
  Vdp.line v 192;
  ok "vdp: line 192, the interrupt" (Vdp.irq v);
  ok "vdp: status read: F, then cleared" (Vdp.read_status v land 0x80 <> 0 && not (Vdp.irq v));
  (* a split: the backdrop changed at line 100, the screen off (backdrop) *)
  let reg r x = Vdp.write_ctrl v x; Vdp.write_ctrl v (0x80 lor r) in
  reg 7 0x04; for y = 0 to 99 do Vdp.line v y done;
  reg 7 0x06; for y = 100 to 192 do Vdp.line v y done;
  let px = Vdp.pixels v in
  let at y = px.(y * Vdp.width v + 100) in
  ok "vdp: the backdrop changed at line 100 shows from there (a split)"
    (at (12 + 50) <> at (12 + 150) && at (12 + 99) = at (12 + 50) && at (12 + 100) = at (12 + 150));
  (* the mappers *)
  let c = Cartridge.of_string (megarom 16 [ 0x6000; 0x6800; 0x7000; 0x7800 ]) in
  ok ("ascii8 guessed: " ^ Cartridge.describe c) (Cartridge.kind c = Cartridge.Ascii8);
  ignore (Cartridge.write c 0x7000 5);
  ok "ascii8: bank 5 at 0x8000" (first c 4 = 5);
  let c = Cartridge.of_string (megarom 16 [ 0x5000; 0x7000; 0x9000; 0xB000 ]) in
  ok ("konami scc guessed: " ^ Cartridge.describe c) (Cartridge.kind c = Cartridge.Konami_scc);
  ignore (Cartridge.write c 0x9000 7);
  ok "konami scc: bank 7 at 0x8000, 3 at 0xA000" (first c 4 = 7 && first c 5 = 3);
  let c = Cartridge.of_string (megarom 16 [ 0x6000; 0x7000; 0x77FF; 0x77FF ]) in
  ok ("ascii16 guessed: " ^ Cartridge.describe c) (Cartridge.kind c = Cartridge.Ascii16);
  ignore (Cartridge.write c 0x7000 3);
  ok "ascii16: bank 3 (16 KB) at 0x8000" (first c 4 = 6 && first c 5 = 7);
  let c = Cartridge.of_string (megarom 16 [ 0x8000; 0xA000; 0x8000 ]) in
  ok ("konami guessed: " ^ Cartridge.describe c) (Cartridge.kind c = Cartridge.Konami);
  ignore (Cartridge.write c 0x4000 9);
  ok "konami: 0x4000 fixed, a write there changes nothing" (first c 2 = Char.code 'A');
  (* the PSG: register 0 at 254, a square of 1789772 / (16 x 254) *)
  let a = Ay8910.create ~clock:1789772 ~cpu_clock:3579545 in
  Ay8910.reset a; Ay8910.set_on a true;
  let w r x = Ay8910.select a r; Ay8910.write a ~tstate:0 x in
  w 0 254; w 1 0; w 7 0b111110; w 8 15;
  let b = Buffer.create 200000 in
  for _ = 1 to 120 do Buffer.add_string b (Ay8910.samples a ~frame_tstates:59736) done;
  let s = Buffer.contents b in
  let n = String.length s / 4 in
  let sample i = let x = Char.code s.[4 * i] lor (Char.code s.[4 * i + 1] lsl 8) in
    if x >= 32768 then x - 65536 else x in
  let cross = ref 0 in
  for i = 1 to n - 1 do if sample (i - 1) < 0 && sample i >= 0 then incr cross done;
  let hz = float !cross /. (float n /. 22050.) in
  ok (Printf.sprintf "psg: 120 frames, %d samples, %.1f Hz (440.4)" n hz)
    (abs (n - 44156) < 3 && abs_float (hz -. 440.4) < 2.);
  let rms a =
    let n = float (Array.length a) in
    let m = Array.fold_left (fun s x -> s +. float x) 0. a /. n in
    sqrt (Array.fold_left (fun s x -> s +. (float x -. m) ** 2.) 0. a /. n) in
  let psg_rms = rms (Array.init n sample) in
  (* C-BIOS without a cartridge *)
  let bios = read (Filename.concat dir "third_party/cbios/cbios_main_msx1.rom")
  and logo = read (Filename.concat dir "third_party/cbios/cbios_logo_msx1.rom") in
  let m = Msx.create ~bios ~logo () in
  for _ = 1 to 300 do ignore (Msx.run_fast m) done;
  ok "c-bios, no cartridge: \"No cartridge found.\" on the screen"
    (contains (Msx.screen_text m) "No cartridge found.");
  (* the SCC: a square waveform on channel 1, f = 99: a tone of
     3579545 / (32 x 100) = 1118.6 Hz; channel 5 plays channel 4's *)
  let pitch samples =
    let n = Array.length samples in
    let cross = ref 0 in
    for i = 1 to n - 1 do if samples.(i - 1) < 0 && samples.(i) >= 0 then incr cross done;
    float !cross /. (float n /. 22050.) in
  let tone ch wave_at =
    let sc = Scc.create () in
    Scc.reset sc; Scc.set_on sc true;
    let w o v = Scc.write sc ~tstate:0 o v in
    for i = 0 to 31 do w (wave_at + i) (if i < 16 then 127 else 128) done;
    w (0x80 + 2 * ch) 99; w (0x81 + 2 * ch) 0; w (0x8A + ch) 15; w 0x8F (1 lsl ch);
    let all = Array.concat (List.init 60 (fun _ -> Scc.render sc ~frame_tstates:59736 368)) in
    pitch all, Array.fold_left (fun a x -> max a (abs x)) 0 all in
  let hz, peak = tone 0 0 in
  ok (Printf.sprintf "scc: channel 1, %.1f Hz (1118.6), peak %d" hz peak)
    (abs_float (hz -. 1118.6) < 3. && peak > 3000 && peak < 6000);
  (* as loud as openMSX makes it: the same square at full volume, 0.795
     of the PSG's (RMS; openMSX 18's recordings of the same programs) *)
  let sq = let sc = Scc.create () in
    Scc.reset sc; Scc.set_on sc true;
    let w o v = Scc.write sc ~tstate:0 o v in
    for i = 0 to 31 do w i (if i < 16 then 127 else 128) done;
    w 0x80 99; w 0x81 0; w 0x8A 15; w 0x8F 1;
    Array.concat (List.init 60 (fun _ -> Scc.render sc ~frame_tstates:59736 368)) in
  let ratio = rms sq /. psg_rms in
  ok (Printf.sprintf "scc: as loud against the PSG as in openMSX, %.3f (0.795)" ratio)
    (abs_float (ratio -. 0.795) < 0.03);
  let hz5, _ = tone 4 0x60 in
  ok (Printf.sprintf "scc: channel 5 with channel 4's waveform, %.1f Hz" hz5) (abs_float (hz5 -. 1118.6) < 3.);
  let sc = Scc.create () in
  Scc.reset sc;
  Scc.write sc ~tstate:0 0x105 0x42;                       (* a mirror of 0x05 *)
  ok "scc: a waveform read back, at its mirrors" (Scc.read sc 0x05 = 0x42 && Scc.read sc 0x705 = 0x42
                                                  && Scc.read sc 0x88 = 0xFF);
  (* the SCC in the machine: a Konami SCC MegaROM whose code puts slot 1
     at 0x8000 and its bank 0x3F there, then waits; the SCC's registers
     written and read through the bus *)
  let rom = Bytes.make (16 * 0x2000) '\000' in
  Bytes.blit_string "AB\x10\x40" 0 rom 0 4;
  Bytes.blit_string ("\xF3\xDB\xA8\xE6\xCF\xF6\x10\xD3\xA8"      (* DI; IN A,(A8); slot 1 at page 2 *)
                     ^ "\x3E\x3F\x32\x00\x90"                     (* LD A,3F; LD (9000),A *)
                     ^ "\x18\xFE") 0 rom 0x10 16;                   (* JR $ *)
  Bytes.blit_string "\x32\x00\x50\x32\x00\x70\x32\x00\xB0" 0 rom 0x30 9;  (* Konami SCC's writes, for the guess *)
  for i = 1 to 15 do Bytes.set rom (i * 0x2000) (Char.chr i) done;
  let romf = Filename.concat (Sys.getcwd ()) "scc.rom" in
  Out_channel.with_open_bin romf (fun oc -> Out_channel.output_bytes oc rom);
  let m = Msx.create ~bios ~logo () in
  let what = Msx.load m romf in
  ok ("scc cartridge: " ^ what) (what = "cartridge scc.rom, MegaROM Konami SCC, 128 KB");
  for _ = 1 to 600 do ignore (Msx.run_fast m) done;
  let pk a v = Msx.poke m Emu_proto.Cpu a v and pe a = Msx.peek m Emu_proto.Cpu a in
  ok "scc cartridge: bank 0x3F (15 of 16) at 0x8000" (pe 0x8000 = 15);
  pk 0x9813 0x55;
  ok "scc cartridge: a waveform written at 0x9813, read there and at 0x9F13" (pe 0x9813 = 0x55 && pe 0x9F13 = 0x55);
  Msx.set_audio m true;
  for i = 0 to 31 do pk (0x9800 + i) (if i < 16 then 127 else 128) done;
  pk 0x9880 99; pk 0x9881 0; pk 0x988A 15; pk 0x988F 1;
  let b = Buffer.create 200000 in
  for _ = 1 to 60 do ignore (Msx.run_fast m); Buffer.add_string b (Msx.audio_samples m) done;
  let s = Buffer.contents b in
  let sm = Array.init (String.length s / 4) (fun i ->
      let x = Char.code s.[4 * i] lor (Char.code s.[4 * i + 1] lsl 8) in if x >= 32768 then x - 65536 else x) in
  let hz = pitch sm in
  ok (Printf.sprintf "scc cartridge: its tone in the machine's sound, %.1f Hz" hz) (abs_float (hz -. 1118.6) < 3.);
  let st = Filename.concat (Sys.getcwd ()) "scc.state" in
  Msx.save_state m st;
  pk 0x9813 0x11;
  ignore (Msx.load m st);
  ok "scc cartridge: a state keeps the waveforms" (pe 0x9813 = 128);
  (* Westen House *)
  let m = Msx.create ~bios ~logo () in
  let what = Msx.load m (Filename.concat dir "third_party/westen/westen.rom") in
  ok ("westen: " ^ what) (what = "cartridge westen.rom, 48 KB at 0x0000");
  let t0 = Sys.time () in
  for _ = 1 to 1500 do ignore (Msx.run_fast m) done;
  let dt = Sys.time () -. t0 in
  ok "westen, 1500 frames: Graphics II, sprites on"
    ((match Msx.screen_text m with _ -> false | exception Failure _ -> true)
     && List.exists (fun a -> Msx.peek m Emu_proto.Vram a <> 0) (List.init 128 (fun i -> 0x1B00 + i)));
  Printf.printf "msx: (%.0f frames a second, bytecode)\n" (1500. /. dt);
  let png = Filename.concat (Sys.getcwd ()) "westen.png" in
  Png.save png ~width:288 ~height:216 (Msx.screen m);
  (* a state *)
  let st = Filename.concat (Sys.getcwd ()) "westen.state" in
  Msx.save_state m st;
  let ram () = List.init 0x10000 (Msx.peek m Emu_proto.Ram)
  and vram () = List.init 0x4000 (Msx.peek m Emu_proto.Vram) in
  let r0 = ram () and v0 = vram () and pc0 = Z80.get (Msx.z80 m) Z80.PC in
  for _ = 1 to 60 do ignore (Msx.run_fast m) done;
  ignore (Msx.load m st);
  ok "state saved, 60 frames, loaded: RAM, VRAM, PC back"
    (ram () = r0 && vram () = v0 && Z80.get (Msx.z80 m) Z80.PC = pc0);
  (* the run after a load is the one a fresh machine makes from the state,
     whatever the machine did before it (mynos-kwex): a state taken
     outside a HALT, loaded into a machine that played on with other keys
     and stopped in one *)
  let rom = Filename.concat dir "third_party/westen/westen.rom" in
  let steps m p = let n = ref 0 in while not (p ()) && !n < 100000 do ignore (Msx.step m); incr n done in
  steps m (fun () -> Z80.halted (Msx.z80 m));
  steps m (fun () -> not (Z80.halted (Msx.z80 m)));
  let st2 = Filename.concat (Sys.getcwd ()) "westen2.state" in
  Msx.save_state m st2;
  let run300 m = for _ = 1 to 300 do ignore (Msx.run_fast m) done; List.init 0x10000 (Msx.peek m Emu_proto.Ram) in
  let fresh = Msx.create ~bios ~logo () in
  ignore (Msx.load fresh rom); ignore (Msx.load fresh st2);
  let straight = run300 fresh in
  let space = Msx_keys.of_name "SPACE" and right = Msx_keys.of_name "RIGHT" in
  Msx.press m space true; Msx.press m right true;
  for _ = 1 to 16 do ignore (Msx.run_fast m) done;
  steps m (fun () -> Z80.halted (Msx.z80 m));
  Msx.press m space false; Msx.press m right false;
  let halted_then = Z80.halted (Msx.z80 m) in
  ignore (Msx.load m st2);
  (* still halted after the load, an interrupt would resume after the HALT
     it thinks it is in, a byte past the state's PC *)
  let halted_after = Z80.halted (Msx.z80 m) in
  ok "a state loaded: the run a fresh machine makes from it"
    (halted_then && not halted_after && run300 m = straight);
  (* the V9938 *)
  let v = Vdp.create ~v9938:true () in
  let reg r x = Vdp.write_ctrl v x; Vdp.write_ctrl v (0x80 lor r) in
  reg 16 4; Vdp.write_palette v 0x70; Vdp.write_palette v 0x07;   (* entry 4: R 7, G 7, B 0 *)
  reg 0 0x06; reg 1 0x40; reg 2 0x1F; reg 7 0x00;                 (* SCREEN 5, page 0 *)
  (* HMMV: a rectangle of colour 4 (both nibbles) at (10, 20), 8 x 4 *)
  let cmd regs = List.iter (fun (r, x) -> reg r x) regs in
  cmd [ 36, 10; 37, 0; 38, 20; 39, 0; 40, 8; 41, 0; 42, 4; 43, 0; 44, 0x44; 45, 0; 46, 0xC0 ];
  for y = 0 to 212 do Vdp.line v y done;
  let px = Vdp.pixels v in
  (* 192 lines: the picture's top border is 18 *)
  let at x y = px.((18 + y) * Vdp.width v + 32 + 2 * x) in
  ok "v9938: palette entry 4 written, HMMV filled with it (SCREEN 5)"
    (at 12 21 = 0xFFFF00 && at 9 21 <> 0xFFFF00 && at 12 24 <> 0xFFFF00);
  (* LMMV with OR: colour 2 over 4 is 6 *)
  cmd [ 36, 12; 38, 21; 40, 1; 42, 1; 44, 2; 46, 0x82 ];
  ok "v9938: LMMV, OR: 4 or 2 = 6" (Char.code (Bytes.get (Vdp.vram v) (21 * 128 + 6)) = 0x64);
  (* HMMC: two bytes from the CPU, the first in register 44 *)
  cmd [ 36, 0; 38, 50; 40, 4; 42, 1; 44, 0x12; 46, 0xF0 ];
  reg 15 2;
  let busy = Vdp.read_status v land 1 <> 0 in
  reg 44 0x34;
  let done_ = Vdp.read_status v land 1 = 0 in
  reg 15 0;
  ok "v9938: HMMC, 2 bytes: busy after the first, done after the second"
    (busy && done_ && Char.code (Bytes.get (Vdp.vram v) (50 * 128)) = 0x12
     && Char.code (Bytes.get (Vdp.vram v) (50 * 128 + 1)) = 0x34);
  (* the line interrupt: at line 100; not while it is off (IE1) *)
  reg 19 100; reg 0 0x06;
  for y = 0 to 212 do Vdp.line v y done;
  ok "v9938: no line interrupt while IE1 is off, nor FH (Space Manbow)"
    (not (Vdp.irq v) && (reg 15 1; Vdp.read_status v land 1 = 0));
  reg 15 0; reg 0 (0x06 lor 0x10);
  for y = 0 to 99 do Vdp.line v y done;
  let before = Vdp.irq v in
  Vdp.line v 100;
  ok "v9938: the line interrupt at line 100, FH cleared by S1" (not before && Vdp.irq v
    && (reg 15 1; Vdp.read_status v land 1 = 1) && not (Vdp.irq v));
  reg 15 0;
  (* C-BIOS's MSX2 *)
  let cb f = read (Filename.concat dir ("third_party/cbios/" ^ f)) in
  let msx2 () = Msx.create ~sub:(cb "cbios_sub.rom") ~bios:(cb "cbios_main_msx2.rom")
      ~logo:(cb "cbios_logo_msx2.rom") () in
  let m = msx2 () in
  for _ = 1 to 300 do ignore (Msx.run_fast m) done;
  let drawn m =
    let px = Msx.screen m in
    let bd = px.(0) in
    Array.fold_left (fun n c -> if c <> bd then n + 1 else n) 0 px in
  ok "msx2: C-BIOS without a cartridge, its message drawn (bitmap, commands)" (drawn m > 2000);
  (* Robotron, the user's, if it is here (tests/msx/run.sh copies it) *)
  let rob = Filename.concat dir "tests/msx/_rom/robotron.rom" in
  if Sys.file_exists rob then begin
    let m = msx2 () in
    ok ("robotron: " ^ Msx.load m rob) true;
    let t0 = Sys.time () in
    for i = 1 to 900 do
      ignore (Msx.run_fast m);
      if i = 600 then Msx.queue_keys m (Msx_keys.parse "SPACE")
    done;
    let dt = Sys.time () -. t0 in
    Png.save (Filename.concat (Sys.getcwd ()) "robotron.png") ~width:576 ~height:228 (Msx.screen m);
    ok "robotron, 900 frames, SPACE: SCREEN 4, sprites drawn" (drawn m > 1500);
    Printf.printf "msx: (MSX2: %.0f frames a second, bytecode)\n" (900. /. dt);
    let st = Filename.concat (Sys.getcwd ()) "robotron.state" in
    Msx.save_state m st;
    let vram () = List.init 0x20000 (Msx.peek m Emu_proto.Vram)
    and pc0 = Z80.get (Msx.z80 m) Z80.PC in
    let v0 = vram () in
    for _ = 1 to 60 do ignore (Msx.run_fast m) done;
    ignore (Msx.load m st);
    ok "msx2: state saved, 60 frames, loaded: VRAM, PC back" (vram () = v0 && Z80.get (Msx.z80 m) Z80.PC = pc0)
  end else print_endline "msx: (no tests/msx/_rom/robotron.rom: Robotron not tried)";
  (* the test ROMs (tests/msx/rom, mynos-ccb.5): each run on the MSX2
     until it marks its results done, compared with openMSX's (NAME.expect,
     made by tests/msx/rom/openmsx.sh): its "; check: W words, B bytes
     (... within P% ...)" line says how, the words within P%, the bytes
     the same *)
  let romdir = Filename.concat dir "tests/msx/rom" in
  let roms = List.sort compare (List.filter (fun f -> Filename.check_suffix f ".asm")
                                  (Array.to_list (Sys.readdir romdir))) in
  List.iter (fun asm ->
      let n = Filename.chop_suffix asm ".asm" in
      let f x = Filename.concat romdir (n ^ x) in
      let lines = String.split_on_char '\n' (read (f ".asm")) in
      let spec = List.find (fun l -> String.length l > 8 && String.sub l 0 8 = "; check:") lines in
      let words, bytes, pct =
        Scanf.sscanf spec "; check: %d words, %d bytes (the words within %d%%" (fun w b p -> w, b, p) in
      let expect = match String.split_on_char '\n' (read (f ".expect")) with
        | _ :: hex :: _ -> Array.of_list (List.map (fun h -> int_of_string ("0x" ^ h))
                                            (String.split_on_char ' ' (String.trim hex)))
        | _ -> failwith (n ^ ".expect: no results") in
      let m = msx2 () in
      Msx.set_draw m false;
      ignore (Msx.load m (f ".rom"));
      let pe a = Msx.peek m Emu_proto.Cpu a in
      let frames = ref 0 in
      while pe 0xC0FE <> 0xA5 && !frames < 3600 do ignore (Msx.run_fast m); incr frames done;
      let got = Array.init 128 (fun i -> pe (0xC000 + i)) in
      let w a i = a.(2 * i) lor (a.(2 * i + 1) lsl 8) in
      let bad = ref [] in
      for i = 0 to words - 1 do
        let e = w expect i and g = w got i in
        if abs (g - e) * 100 > pct * e then bad := Printf.sprintf "word %d: %d (openMSX %d)" i g e :: !bad
      done;
      for i = 2 * words to 2 * words + bytes - 1 do
        if got.(i) <> expect.(i) then
          bad := Printf.sprintf "byte %d: %02X (openMSX %02X)" (i - 2 * words) got.(i) expect.(i) :: !bad
      done;
      List.iter (fun b -> Printf.printf "msx: (%s: %s)\n" n b) (List.rev !bad);
      ok (Printf.sprintf "rom %s: %d words, %d bytes as openMSX's" n words bytes)
        (!frames < 3600 && !bad = [])) roms;
  print_endline (if !all then "msx: all checks passed" else "msx: some checks FAILED");
  exit (if !all then 0 else 1)
