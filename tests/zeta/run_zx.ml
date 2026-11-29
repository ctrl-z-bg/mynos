(* tests/zeta: a Zeta game built for the ZX Spectrum (a .z80 snapshot) run
   in packages/zxspectrum's emulator, as run_rom.ml runs an MSX cartridge:
   ROOT FILE.z80 FRAMES [N]. What it shows: the screen's text (the cells
   that are the ROM's characters), the debug port's log (port 0x2F); with
   N, N frames' costs. KEYS, INPUT, POKES with SYM, PNG as run_rom's. *)

let () =
  let root = Sys.argv.(1) and file = Sys.argv.(2) and frames = int_of_string Sys.argv.(3) in
  let rom = In_channel.with_open_bin (Filename.concat root "packages/zxspectrum/48.rom") In_channel.input_all in
  let m = Spectrum.create ~rom in
  print_endline ("loaded: " ^ Spectrum.load m file);
  let pairs v = List.filter_map (fun w ->
      match String.index_opt w ':' with
      | Some i -> Some (int_of_string (String.sub w 0 i), String.sub w (i + 1) (String.length w - i - 1))
      | None -> None) (List.filter (( <> ) "") (String.split_on_char ' ' v)) in
  let env k = Option.value (Sys.getenv_opt k) ~default:"" in
  let keys = pairs (env "KEYS") and input = pairs (env "INPUT") in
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
        let addr = match int_of_string_opt a with Some n -> n | None ->
          (match List.assoc_opt a syms with Some n -> n | None -> failwith ("POKES: no symbol " ^ a)) in
        Some (int_of_string f, addr, int_of_string v)
      | _ -> None) (List.filter (( <> ) "") (String.split_on_char ' ' (env "POKES"))) in
  let dbg = Buffer.create 256 in
  let held = ref [] in
  for f = 1 to frames do
    List.iter (fun (at, k) ->
        if at = f then begin
          let ks = if k = "" then [] else List.concat_map fst (Keyboard.parse k) in
          List.iter (fun x -> if not (List.mem x ks) then Spectrum.press m x false) !held;
          List.iter (fun x -> Spectrum.press m x true) ks;
          held := ks
        end) input;
    List.iter (fun (at, k) -> if at = f then Spectrum.queue_keys m (Keyboard.parse k)) keys;
    List.iter (fun (at, a, v) -> if at = f then Spectrum.poke m Emu_proto.Cpu a v) pokes;
    ignore (Spectrum.run_fast m);
    Buffer.add_string dbg (Spectrum.debug_output m)
  done;
  (match env "PNG" with
   | "" -> ()
   | f -> Out_channel.with_open_bin f (fun oc -> output_string oc (Png.to_string ~width:320 ~height:240 (Spectrum.screen m))));
  String.split_on_char '\n' (Spectrum.screen_text m)
  |> List.iter (fun l ->
      (* the cells that are not characters ("?"): blanks here *)
      let l = String.trim (String.map (fun c -> if c = '?' then ' ' else c) l) in
      if l <> "" then print_endline ("screen: " ^ l));
  (* N more frames: each one's cost in T-states (the frame's 69888 less
     the time in halt) *)
  if Array.length Sys.argv > 4 then begin
    let n = int_of_string Sys.argv.(4) and z = Spectrum.z80 m in
    let costs = List.init n (fun _ ->
        let last = ref (Spectrum.cycles m) and idle = ref 0 and halted = ref (Z80.halted z) in
        ignore (Spectrum.run_checked m ~check:(fun _ ->
            let c = Spectrum.cycles m in
            if !halted then idle := !idle + (c - !last);
            last := c; halted := Z80.halted z; false));
        Buffer.add_string dbg (Spectrum.debug_output m);
        69888 - !idle) in
    let sorted = List.sort compare costs in
    Printf.printf "cost: mean %d T, worst %d T, over %d frames\n" (List.fold_left ( + ) 0 costs / n) (List.nth sorted (n - 1)) n
  end;
  String.split_on_char '\n' (Buffer.contents dbg) |> List.iter (fun l -> if l <> "" then print_endline ("log: " ^ l))
