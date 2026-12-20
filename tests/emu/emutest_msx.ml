(* msx driven through emu/1: msx<pid> (msx --headless westen, the game
   named as a user names it), its info, registers, the cartridge in the
   CPU's memory, the VRAM, a breakpoint on the interrupt's entry (0x0038)
   hit by frames, a watchpoint on the BIOS's JIFFY (0xFC9E, counted at
   each interrupt), keys, a disassembly, a screenshot, a state saved and
   loaded, and screen_text refused in Graphics II. A line per check,
   "emu-msx: ... ok".
   With msx2: msx2<pid> (msx --msx2 --headless vdp.rom, a test ROM of
   tests/msx/rom), run until the ROM's results are there, compared with
   openMSX's (vdp.expect: the V9938's frames, fields, command flags,
   Graphics 7's VRAM; mynos-ccb.4); "emu-msx2: ... ok". *)
module E = Emu_proto
module C = Emu_proto.I

let rec service tries =
  match E.find "msx" with
  | name :: _ -> name
  | [] -> if tries = 0 then failwith "no msx<pid>" else (Mynos.sleep 0.5; service (tries - 1))

(* msx2<pid>: the MSX2 among the msx services (msx<pid> starts so too) *)
let rec service2 tries =
  let mine = List.filter (fun n ->
      match C.call (C.connect n) E.Info with i -> i.E.machine = "MSX2" | exception _ -> false)
      (E.find "msx") in
  match mine with
  | name :: _ -> name
  | [] -> if tries = 0 then failwith "no msx2<pid>" else (Mynos.sleep 0.5; service2 (tries - 1))

let read f = In_channel.with_open_bin f In_channel.input_all

let msx2 () =
  let c = C.connect (service2 60) in
  (* the MSX1 left running by the test before: paused, the CPU the MSX2's *)
  List.iter (fun n ->
      let d = C.connect n in
      match C.call d E.Info with
      | i when i.E.machine = "MSX1" -> ignore (C.call d E.Pause)
      | _ | exception _ -> ()) (E.find "msx");
  let all = ref true in
  let ok n b = Printf.printf "emu-msx2: %-48s %s\n%!" n (if b then "ok" else "FAIL"); if not b then all := false in
  let info = C.call c E.Info in
  ok ("info: " ^ info.E.machine ^ ", " ^ info.E.rom) (info.E.machine = "MSX2");
  let done_ () = C.call c (E.Peek (E.Cpu, 0xC0FE, 1)) = [ 0xA5 ] in
  let rec wait n = if n > 0 && not (done_ ()) then (ignore (C.call c (E.Frames 30)); wait (n - 1)) in
  wait 40;
  ok "vdp.rom: its results there" (done_ ());
  (* as tests/msx/msxtest.ml: 4 words within 1%, then 22 bytes *)
  let expect = match String.split_on_char '\n' (read "/home/user/msx/vdp.expect") with
    | _ :: hex :: _ -> Array.of_list (List.map (fun h -> int_of_string ("0x" ^ h))
                                        (String.split_on_char ' ' (String.trim hex)))
    | _ -> [||] in
  let got = Array.of_list (C.call c (E.Peek (E.Cpu, 0xC000, 30))) in
  let w a i = a.(2 * i) lor (a.(2 * i + 1) lsl 8) in
  let frames_ok = Array.length expect >= 30 && List.for_all (fun i ->
      abs (w got i - w expect i) * 100 <= w expect i) [ 0; 1; 2; 3 ] in
  ok (Printf.sprintf "vdp.rom: frames NTSC %d, PAL %d (openMSX's)" (w got 0) (w got 1)) frames_ok;
  let same a b = Array.length expect >= 30 && Array.sub got a b = Array.sub expect a b in
  ok "vdp.rom: S#2's EO, TR, BD, CE as openMSX's" (same 8 11);
  ok "vdp.rom: Graphics 7's VRAM interleaved, as openMSX's" (same 19 11);
  C.call c E.Resume;
  print_endline (if !all then "emu-msx2: all checks passed" else "emu-msx2: some checks FAILED");
  exit (if !all then 0 else 1)

let () =
  if Array.length Sys.argv > 1 && Sys.argv.(1) = "msx2" then msx2 ();
  let c = C.connect (service 60) in
  let all = ref true in
  let ok n b = Printf.printf "emu-msx: %-49s %s\n%!" n (if b then "ok" else "FAIL"); if not b then all := false in
  let info = C.call c E.Info in
  ok ("info: " ^ info.E.machine ^ ", " ^ info.E.rom) (info.E.machine = "MSX1");
  ok ("loaded: " ^ info.E.loaded)
    (String.length info.E.loaded > 9 && String.sub info.E.loaded 0 9 = "cartridge");
  ok "regs: PC and SP" (let r = C.call c E.Regs in List.mem_assoc "PC" r && List.mem_assoc "SP" r);
  ignore (C.call c (E.Frames 240));          (* the cartridge from frame 138 *)
  ok "peek cpu 0x4000: the cartridge's AB"
    (match C.call c (E.Peek (E.Cpu, 0x4000, 2)) with [ 0x41; 0x42 ] -> true | _ -> false);
  ok "peek vram: something drawn"
    (List.exists (( <> ) 0) (C.call c (E.Peek (E.Vram, 0x1800, 768))));
  let id = C.call c (E.Break (E.Exec, 0x0038, 1)) in
  ok "break 0038, frames 3: the interrupt"
    (match C.call c (E.Frames 3) with E.Hit (i, 0x38, _) -> i = id | _ -> false);
  ok "disasm 0038" (String.length (C.call c (E.Disasm (0x38, 2))) > 0);
  C.call c (E.Unbreak id);
  let w = C.call c (E.Break (E.Write, 0xFC9E, 2)) in
  ok "watch write FC9E (JIFFY), frames 3"
    (match C.call c (E.Frames 3) with E.Hit (i, _, a) -> i = w && (a = 0xFC9E || a = 0xFC9F) | _ -> false);
  C.call c (E.Unbreak w);
  C.call c (E.Save_state "/tmp/emutest.state");
  let jiffy () = match C.call c (E.Peek (E.Ram, 0xFC9E, 1)) with [ v ] -> v | _ -> -1 in
  let before = jiffy () in
  ignore (C.call c (E.Frames 30));
  C.call c (E.Load_state "/tmp/emutest.state");
  ok "state saved, 30 frames, loaded: JIFFY back" (jiffy () = before);
  C.call c E.Resume;
  C.call c (E.Keys "SPACE");
  ok "keys: SPACE typed" true;
  let png = C.call c E.Screenshot in
  ok ("screenshot: " ^ png) (Sys.file_exists png);
  let refused r = match C.call c r with _ -> false | exception Ipc.Remote_error _ -> true in
  ok "screen_text: refused in Graphics II" (refused E.Screen_text);
  (* a cassette (a .cas, mynos-tfjd), made here: a binary file (at C000:
     text mode, "CAS OK ", then the tape's next block through the BIOS's
     TAPION and TAPIN, five bytes printed) and a block of "TAPE!". C-BIOS
     has no BASIC: the binary put in memory and run (Msx's loader), the
     BIOS's tape routines answered from the tape *)
  let marker = "\x1F\xA6\xDE\xBA\xCC\x13\x7D\x74" in
  let code = String.init (String.length "cd6c002124c07eb72806cda2002318f6cde1000605c5cde400cda200c110f6cde70018fe434153204f4b2000" / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub "cd6c002124c07eb72806cda2002318f6cde1000605c5cde400cda200c110f6cde70018fe434153204f4b2000" (2 * i) 2))) in
  let w v = String.init 2 (fun i -> Char.chr ((v lsr (8 * i)) land 255)) in
  let pad s = s ^ String.make ((8 - String.length s mod 8) mod 8) '\000' in
  let cas = marker ^ String.make 10 '\xD0' ^ "CASTST" ^ marker
            ^ pad (w 0xC000 ^ w (0xC000 + String.length code - 1) ^ w 0xC000 ^ code)
            ^ marker ^ pad "TAPE!" in
  Out_channel.with_open_bin "/tmp/emutest.cas" (fun oc -> output_string oc cas);
  let what = C.call c (E.Load "/tmp/emutest.cas") in
  ok ("load a .cas: " ^ what) (String.length what > 4 && String.sub what 0 4 = "tape");
  ignore (C.call c (E.Frames 20));
  let text = try C.call c E.Screen_text with _ -> "" in
  let has s = let n = String.length s in
    let rec go i = i + n <= String.length text && (String.sub text i n = s || go (i + 1)) in go 0 in
  ok "a .cas: its binary run, TAPION and TAPIN read" (has "CAS OK TAPE!");
  print_endline (if !all then "emu-msx: all checks passed" else "emu-msx: some checks FAILED");
  exit (if !all then 0 else 1)
