(* A Spectrum driven through emu/1 (doc/decisions/retro-emulators.md,
   section 8): the zx<pid> running (zxspectrum --headless), its info; the
   ROM's message on its screen; PRINT 2+2 typed (P 2 SS+K 2 ENTER), its 4
   read back; then the rest of the protocol: registers, memory, the
   disassembly, a screenshot, a poke, a breakpoint hit by frames, the
   waits, a state saved and loaded. A line per check, "emu: ... ok". *)

module E = Emu_proto
module C = Emu_proto.I

let check name ok =
  Printf.printf "emu: %-58s %s\n%!" name (if ok then "ok" else "FAIL");
  ok

let has text sub =
  let n = String.length sub in
  let rec f i = i + n <= String.length text && (String.sub text i n = sub || f (i + 1)) in
  f 0

let rec service tries =
  match E.find "zx" with
  | name :: _ -> name
  | [] -> if tries = 0 then failwith "no zx<pid>" else (Mynos.sleep 0.5; service (tries - 1))

let () =
  let name = service 60 in
  let c = C.connect name in
  let all = ref true in
  let ok n b = if not (check n b) then all := false in
  let info = C.call c E.Info in
  ok ("info: " ^ info.E.machine) (info.E.machine = "ZX Spectrum 48K");
  (* the ROM ready: its message *)
  let rec ready k =
    let t = C.call c E.Screen_text in
    if has t "Sinclair Research" || k = 0 then t else (Mynos.sleep 0.5; ready (k - 1)) in
  let t = ready 60 in
  ok "screen_text: the ROM's message" (has t "\u{a9} 1982 Sinclair Research Ltd");
  C.call c (E.Keys "P 2 SS+K 2 ENTER");
  let t = C.call c E.Screen_text in
  let lines = String.split_on_char '\n' t in
  ok "keys: P 2 SS+K 2 ENTER, then 4 on the screen" (List.exists (fun l -> String.trim l = "4") lines);
  ok "screen_text: 0 OK" (has t "0 OK, 0:1");
  let regs = C.call c E.Regs in
  ok "regs: PC and SP" (List.mem_assoc "PC" regs && List.mem_assoc "SP" regs);
  let rom = C.call c (E.Peek (E.Rom, 0, 4)) in
  ok "peek rom 0: F3 AF 11 FF (DI, XOR A, LD DE,...)" (rom = [ 0xF3; 0xAF; 0x11; 0xFF ]);
  let d = C.call c (E.Disasm (0, 3)) in
  ok "disasm 0: DI, XOR A, LD DE,$FFFF" (has d "DI" && has d "XOR A" && has d "LD DE,$FFFF");
  let png = C.call c E.Screenshot in
  ok ("screenshot: " ^ png) (Sys.file_exists png && String.length png > 5);
  (* a poke into the screen's attributes, read back *)
  C.call c (E.Poke (E.Ram, 0x1800, [ 0x38 ]));
  ok "poke ram, peek cpu" (C.call c (E.Peek (E.Cpu, 0x5800, 1)) = [ 0x38 ]);
  (* the ROM's keyboard scan (KEYBOARD, 0x02BF), called by every
     interrupt: a breakpoint there is hit within a frame *)
  let id = C.call c (E.Break (E.Exec, 0x02BF, 1)) in
  let stop = C.call c (E.Frames 5) in
  ok "break 02BF, frames 5: hit there"
    (match stop with E.Hit (i, pc, _) -> i = id && pc = 0x02BF | _ -> false);
  ok "breaks: one" (List.length (C.call c E.Breaks) = 1);
  ok "wait, paused: at once" (match C.call c (E.Wait 5.) with E.Paused _ | E.Hit _ -> true | _ -> false);
  ok "keys, paused: an error"
    (match C.call c (E.Keys "A") with () -> false | exception Ipc.Remote_error _ -> true);
  C.call c (E.Unbreak id);
  ok "step 3: paused" (match C.call c (E.Step 3) with E.Paused _ -> true | _ -> false);
  (* a watchpoint on FRAMES (0x5C78), which the interrupt writes *)
  let w = C.call c (E.Break (E.Write, 0x5C78, 1)) in
  C.call c E.Resume;
  ok "watch write 5C78, wait: hit"
    (match C.call c (E.Wait 5.) with E.Hit (i, _, a) -> i = w && a = 0x5C78 | _ -> false);
  C.call c (E.Unbreak w);
  C.call c E.Resume;
  ok "wait 0.3, running: running" (C.call c (E.Wait 0.3) = E.Running);
  (* a state saved, the screen changed, the state back *)
  let f = "/tmp/emutest.z80" in
  C.call c (E.Save_state f);
  C.call c (E.Keys "C");                 (* CLS *)
  C.call c (E.Keys "ENTER");
  C.call c (E.Load_state f);
  ignore (C.call c (E.Frames 2));
  ok "save_state, load_state: the 4 back" (has (C.call c E.Screen_text) "0 OK, 0:1");
  C.call c E.Resume;
  (* the Interface 1 and a Microdrive (mynos-sae0): a blank cartridge made
     here (254 sectors of zeros, not protected), loaded (the Interface on,
     the machine started again); FORMAT "m";1;"t"; 10 PRINT "mdr ok";
     SAVE *"m";1;"p"; NEW; LOAD *"m";1;"p"; RUN: its words on the
     screen, the cartridge written back to its file *)
  let mdr = "/tmp/emutest.mdr" in
  Out_channel.with_open_bin mdr (fun oc -> output_string oc (String.make (254 * 543 + 1) '\000'));
  let what = C.call c (E.Load mdr) in
  ok ("load a blank .mdr: " ^ what) (has what "Microdrive 1");
  ignore (ready 60);
  (* a command typed, then run (at the machine's pace) till BASIC's
     report shows on the bottom line ("0 OK, 0:1"), at most [limit]
     frames; the screen's text then (shown when a check fails) *)
  let last_line t =
    List.fold_left (fun acc l -> if String.trim l <> "" then l else acc) "" (String.split_on_char '\n' t) in
  let typed keys limit =
    C.call c (E.Keys keys);
    ignore (C.call c (E.Frames 100));
    let rec wait n =
      let t = C.call c E.Screen_text in
      if has (last_line t) ":1" || n <= 0 then t
      else (ignore (C.call c (E.Frames 50)); wait (n - 50)) in
    let t = wait limit in
    C.call c E.Resume; t in
  let shown name t b = if not b then Printf.printf "emu: (the screen, %s:)\n%s\n%!" name t; b in
  let t = typed "CS+SS SS+0 SS+P M SS+P SS+O 1 SS+O SS+P T SS+P ENTER" 9000 in   (* FORMAT (E mode, SS+0) "m";1;"t" *)
  ok "FORMAT \"m\";1;\"t\": 0 OK" (shown "FORMAT" t (has (last_line t) "0 OK"));
  ignore (typed "1 0 P 1 1 1 SS+B 3 ENTER" 0);                              (* 10 PRINT 111*3 *)
  let t = typed "S SS+B SS+P M SS+P SS+O 1 SS+O SS+P P SS+P ENTER" 3000 in   (* SAVE *"m";1;"p" *)
  ignore (shown "SAVE" t (has (last_line t) "0 OK"));
  ignore (typed "A ENTER" 0);                                               (* NEW *)
  let t = typed "J SS+B SS+P M SS+P SS+O 1 SS+O SS+P P SS+P ENTER" 3000 in   (* LOAD *"m";1;"p" *)
  ignore (shown "LOAD" t (has (last_line t) "0 OK"));
  let t = typed "R ENTER" 200 in                                            (* RUN *)
  ok "SAVE *, NEW, LOAD *, RUN: the program back" (shown "RUN" t (has t "333"));
  let written = In_channel.with_open_bin mdr In_channel.input_all in
  ok "the cartridge written back to its file" (String.exists (( <> ) '\000') written);
  (* the DivIDE (mynos-dlo6), without its firmware: a raw disk of 64
     sectors made here, its sector 1 a pattern, loaded (the DivIDE on, the
     machine started again); a program poked at 0x8000 and run (RANDOMIZE
     USR 32768): CONMEM on, a byte through its RAM at 0x2000; sector 1 read
     by the IDE registers (LBA) into 0x9100, written to sector 2; CONMEM
     off, the ROM back at 0 *)
  let img = "/tmp/emutest.img" in
  let pattern = String.init 512 (fun i -> if i < 15 then "DIVIDE SECTOR 1".[i] else Char.chr ((i * 7) land 0xFF)) in
  Out_channel.with_open_bin img (fun oc ->
      output_string oc (String.make 512 '\000'); output_string oc pattern;
      output_string oc (String.make (62 * 512) '\000'));
  let what = C.call c (E.Load img) in
  ok ("load a raw disk: " ^ what) (has what "DivIDE");
  ignore (ready 60);
  C.call c (E.Poke (E.Ram, 0x8000 - 0x4000, [ 0xF3; 0x3E; 0x80; 0xD3; 0xE3; 0x3E; 0x5A; 0x32; 0x00; 0x20; 0x3A; 0x00; 0x20; 0x32; 0x00; 0x90; 0x3E; 0xE0; 0xD3; 0xBB; 0x3E; 0x01; 0xD3; 0xAB; 0xD3; 0xAF; 0xAF; 0xD3; 0xB3; 0xD3; 0xB7; 0x3E; 0x20; 0xD3; 0xBF; 0xDB; 0xBF; 0x32; 0x01; 0x90; 0x21; 0x00; 0x91; 0x06; 0x00; 0xDB; 0xA3; 0x77; 0x23; 0xDB; 0xA3; 0x77; 0x23; 0x10; 0xF6; 0x3E; 0x02; 0xD3; 0xAF; 0x3E; 0x01; 0xD3; 0xAB; 0x3E; 0x30; 0xD3; 0xBF; 0xDB; 0xBF; 0x32; 0x02; 0x90; 0x21; 0x00; 0x91; 0x06; 0x00; 0x7E; 0xD3; 0xA3; 0x23; 0x7E; 0xD3; 0xA3; 0x23; 0x10; 0xF6; 0xDB; 0xBF; 0x32; 0x03; 0x90; 0xAF; 0xD3; 0xE3; 0x3A; 0x00; 0x00; 0x32; 0x04; 0x90; 0xFB; 0xC9 ]));
  ignore (typed "T CS+SS L 3 2 7 6 8 ENTER" 200);                                  (* RANDOMIZE USR 32768 *)
  let r = C.call c (E.Peek (E.Cpu, 0x9000, 5)) in
  ok "conmem: a byte through its RAM at 0x2000" (List.nth r 0 = 0x5A);
  let read = Array.of_list (C.call c (E.Peek (E.Cpu, 0x9100, 512))) in
  ok "READ SECTORS: DRQ, the sector's 512 bytes" (List.nth r 1 = 0x58
    && Array.length read = 512 && String.init 512 (fun i -> Char.chr read.(i)) = pattern);
  ok "WRITE SECTORS: done, the ROM back at 0" (List.nth r 2 = 0x58 && List.nth r 3 = 0x50 && List.nth r 4 = 0xF3);
  let disk = In_channel.with_open_bin img In_channel.input_all in
  ok "the disk's sector 2 written to its file" (String.sub disk 1024 512 = pattern);
  (* ESXDOS, if the owner's tests gave it (tools/run-tests.sh: never
     shipped): its firmware put where the user puts it, its disk opened (the
     firmware found, the machine started again: ESXDOS boots); .ls lists
     its folders; .tapein glazx.tap, LOAD "": the tape's program *)
  if Sys.file_exists "/home/user/zx/fw/esxdisk.img" then begin
    (try Sys.mkdir "/home/user/roms" 0o755 with Sys_error _ -> ());
    (try Sys.mkdir "/home/user/roms/zx" 0o755 with Sys_error _ -> ());
    Out_channel.with_open_bin "/home/user/roms/zx/esxide.bin" (fun oc ->
        output_string oc (In_channel.with_open_bin "/home/user/zx/fw/ESXIDE.BIN" In_channel.input_all));
    ignore (C.call c (E.Load "/home/user/zx/fw/esxdisk.img"));
    ignore (ready 120);
    let low t = String.lowercase_ascii t in
    let t = low (typed "SS+M L S ENTER" 1500) in                              (* .ls *)
    ok "ESXDOS: booted from the DivIDE, .ls: its folders" (shown ".ls" t (has t "sys" && has t "bin"));
    ignore (typed "SS+M T A P E I N SPACE G L A Z X SS+M T A P ENTER" 500);    (* .tapein glazx.tap *)
    C.call c (E.Keys "J SS+P SS+P ENTER");                                    (* LOAD "" *)
    (* loaded: the game's picture on the screen (no text: its cells
       read back as "?"; ESXDOS loads at once, the header's line gone) *)
    let picture t = List.length (String.split_on_char '?' t) > 300 in
    let rec seen n =
      ignore (C.call c (E.Frames 25));
      let t = C.call c E.Screen_text in
      if picture t || n = 0 then t else seen (n - 1) in
    let t = seen 60 in
    C.call c E.Resume;
    ok "ESXDOS: .tapein, LOAD \"\": the tape's program" (shown "LOAD" t (picture t))
  end;
  print_endline (if !all then "emu: all checks passed" else "emu: some checks FAILED");
  exit (if !all then 0 else 1)
