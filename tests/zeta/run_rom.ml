(* A ROM in packages/msx's emulator (C-BIOS, MSX1), headless: N frames,
   then its screen's text and what it printed on the debugdevice.
     run_rom.byte ROOT ROM FRAMES *)

let read f = In_channel.with_open_bin f In_channel.input_all

let () =
  let root = Sys.argv.(1) and rom = Sys.argv.(2) and frames = int_of_string Sys.argv.(3) in
  let cb f = read (Filename.concat root ("third_party/cbios/" ^ f)) in
  let m = Msx.create ~bios:(cb "cbios_main_msx1.rom") ~logo:(cb "cbios_logo_msx1.rom") () in
  print_endline ("loaded: " ^ Msx.load m rom);
  let dbg = Buffer.create 256 in
  for _ = 1 to frames do
    ignore (Msx.run_fast m);
    Buffer.add_string dbg (Msx.debug_output m)
  done;
  (match Msx.screen_text m with
   | s -> String.split_on_char '\n' s |> List.iter (fun l -> if String.trim l <> "" then print_endline ("screen: " ^ String.trim l))
   | exception Failure _ ->
     (* screen 2 with the font loaded: the name table's bytes are the
        characters (the pattern of code c is the font's c) *)
     for row = 0 to 23 do
       let l = String.init 32 (fun col ->
           let c = Msx.peek m Emu_proto.Vram (0x1800 + row * 32 + col) in
           if c >= 32 && c < 127 then Char.chr c else ' ') in
       if String.trim l <> "" then print_endline ("screen: " ^ String.trim l)
     done);
  (* the sprites shown: the SAT's entries (screen 1 and 2: 0x1B00) up to
     the terminator, y = 208 *)
  let rec count i = if i >= 32 || Msx.peek m Emu_proto.Vram (0x1B00 + 4 * i) = 208 then i else count (i + 1) in
  Printf.printf "sprites: %d\n" (count 0);
  String.split_on_char '\n' (Buffer.contents dbg) |> List.iter (fun l -> if l <> "" then print_endline ("log: " ^ l))
