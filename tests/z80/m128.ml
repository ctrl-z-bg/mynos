(* The Spectrum 128K without a window (ROOT: the repository): its menu;
   the eight banks paged at 0xC000 and written, the state saved as a .z80
   and loaded in another machine, each bank read back; the ROM and the
   AY's registers kept; bank 5 paged at 0xC000 written in both of its
   places; GLAZX's tape loaded through the menu's Tape Loader, its title
   screen the one the 48K shows; and the same tape as a .tzx of turbo
   blocks in the ROM's own timing (no trap: the ROM reads the tape's
   signal on EAR, edge by edge, in real time), the same title. *)
let () =
  let root = Sys.argv.(1) in
  let rd n = In_channel.with_open_bin (Filename.concat root ("packages/zxspectrum/" ^ n)) In_channel.input_all in
  let rom = rd "128-0.rom" ^ rd "128-1.rom" in
  let fails = ref 0 in
  let check what ok = Printf.printf "%s %s\n" (if ok then "ok  " else "FAIL") what; if not ok then incr fails in
  let run m prog at =
    List.iteri (fun i v -> Spectrum.poke m Emu_proto.Cpu (at + i) v) prog;
    Z80.set (Spectrum.z80 m) Z80.PC at;
    ignore (Spectrum.run_fast m) in
  let m = Spectrum.create ~rom () in
  for _ = 1 to 100 do ignore (Spectrum.run_fast m) done;
  let text = Spectrum.screen_text m in
  let has w l = let n = String.length w in
    let rec go i = i + n <= String.length l && (String.sub l i n = w || go (i + 1)) in go 0 in
  check "the menu" (has "128 BASIC" text && has "1986 Sinclair" text);
  (* bank b at 0xC000 (ROM 1), its first byte 0x40+b; then bank 3, the
     second screen, AY register 13 = 9 *)
  run m [ 0xF3; 0x06; 0x00;
          0x78; 0xF6; 0x10; 0x01; 0xFD; 0x7F; 0xED; 0x79;
          0x47; 0xE6; 0x07; 0x47; 0xC6; 0x40; 0x32; 0x00; 0xC0;
          0x04; 0x78; 0xFE; 0x08; 0x20; 0xE9;
          0x3E; 0x1B; 0x01; 0xFD; 0x7F; 0xED; 0x79;
          0x3E; 0x0D; 0x01; 0xFD; 0xFF; 0xED; 0x79;
          0x3E; 0x09; 0x01; 0xFD; 0xBF; 0xED; 0x79;
          0x18; 0xFE ] 0x8000;
  let f = Filename.temp_file "m128" ".z80" in
  Spectrum.save_state m f;
  let n = Spectrum.create ~rom () in
  let loaded = Spectrum.load n f in
  Sys.remove f;
  check ("loaded: " ^ loaded) (has "128K" loaded);
  ignore (Spectrum.run_fast n);
  let cpu a = Spectrum.peek n Emu_proto.Cpu a in
  check "bank 3 at 0xC000" (cpu 0xC000 = 0x43);
  check "ROM 1 paged" (cpu 1 = 0xAF);
  (* AY register 13 read back: select 13, in from 0xFFFD *)
  run n [ 0x3E; 0x0D; 0x01; 0xFD; 0xFF; 0xED; 0x79; 0xED; 0x78; 0x32; 0x00; 0x91; 0x18; 0xFE ] 0x8100;
  check "the AY's register 13" (cpu 0x9100 = 9);
  let banks = List.init 8 (fun k ->
      run n [ 0x3E; 0x10 lor k; 0x01; 0xFD; 0x7F; 0xED; 0x79; 0x3A; 0x00; 0xC0; 0x32; 0x00; 0x90; 0x18; 0xFE ] 0x8100;
      cpu 0x9000) in
  check ("the banks: " ^ String.concat " " (List.map (Printf.sprintf "%02X") banks))
    (banks = List.init 8 (fun k -> 0x40 + k));
  (* bank 5 at 0xC000: 0x99 at 0xC010, 0x77 at 0x4020; bank 0 again *)
  let m = Spectrum.create ~rom () in
  run m [ 0x3E; 0x15; 0x01; 0xFD; 0x7F; 0xED; 0x79; 0x3E; 0x99; 0x32; 0x10; 0xC0; 0x3E; 0x77; 0x32; 0x20; 0x40;
          0x3E; 0x10; 0x01; 0xFD; 0x7F; 0xED; 0x79; 0x18; 0xFE ] 0x8000;
  check "bank 5 in its two places"
    (Spectrum.peek m Emu_proto.Cpu 0x4010 = 0x99 && Spectrum.peek m Emu_proto.Cpu 0x4020 = 0x77);
  (* a tape: the same picture as on a 48K, 700 frames on *)
  let tape = Filename.concat root "third_party/glazx/glazx48.tap" in
  let title r =
    let m = Spectrum.create ~rom:r () in
    ignore (Spectrum.load m tape);
    for _ = 1 to 700 do ignore (Spectrum.run_fast m) done;
    Spectrum.screen m in
  let t48 = title (rd "48.rom") in
  check "GLAZX's tape, as on a 48K" (title rom = t48);
  (* the .tap as a .tzx: each block a turbo block (0x11) in the ROM's timing *)
  let tap = In_channel.with_open_bin tape In_channel.input_all in
  let b = Buffer.create (String.length tap + 512) in
  Buffer.add_string b "ZXTape!\x1A\x01\x14";
  let le16 v = Buffer.add_char b (Char.chr (v land 0xFF)); Buffer.add_char b (Char.chr ((v lsr 8) land 0xFF)) in
  let rec blocks i =
    if i < String.length tap then begin
      let n = Char.code tap.[i] lor (Char.code tap.[i + 1] lsl 8) in
      Buffer.add_char b '\x11';
      List.iter le16 [ 2168; 667; 735; 855; 1710; (if Char.code tap.[i + 2] < 128 then 8063 else 3223) ];
      Buffer.add_char b '\x08'; le16 1000;
      le16 n; Buffer.add_char b '\x00';
      Buffer.add_string b (String.sub tap (i + 2) n);
      blocks (i + 2 + n)
    end in
  blocks 0;
  let tzx = Filename.temp_file "glazx" ".tzx" in
  Out_channel.with_open_bin tzx (fun oc -> Out_channel.output_string oc (Buffer.contents b));
  let m = Spectrum.create ~rom:(rd "48.rom") () in
  ignore (Spectrum.load m tzx);
  let rec wait k = k < 14000 && (Spectrum.screen m = t48 || (ignore (Spectrum.run_fast m); wait (k + 1))) in
  let seen = wait 0 in
  Sys.remove tzx;
  check "GLAZX's tape as a .tzx, its signal read by the ROM" seen;
  exit (if !fails = 0 then 0 else 1)
