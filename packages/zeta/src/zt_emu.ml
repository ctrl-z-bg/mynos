(* zt run, zt test, zt profile: a game built, then played by the msx
   package's emulator, driven over its service emu/1 (msx<pid>,
   packages/retro/emu_proto.mli). MyNOS only: the host's tests use
   tests/zeta/run_rom.ml, the same rules. *)

module E = Emu_proto

let die fmt = Printf.ksprintf (fun m -> prerr_endline ("zt: " ^ m); exit 1) fmt

let absolute f = if Filename.is_relative f then Filename.concat (Sys.getcwd ()) f else f

(* the game built; its cartridge beside it *)
let build src =
  let o = Zt.compile src in
  let rom = absolute (Filename.remove_extension src ^ ".rom") in
  Out_channel.with_open_bin rom (fun oc -> output_string oc o.Gen.rom);
  o, rom

(* the msx program (its native build if pkg optimize made one), as the
   command msx starts it: [program; /disk/bin/msx; args] *)
let spawn_msx args =
  let env = Array.of_list (List.filter (fun kv -> not (String.starts_with ~prefix:"OCAMLLIB=" kv))
                             (Array.to_list (Mynos.environment ())) @ [ "OCAMLLIB=/" ]) in
  let script = "/disk/bin/msx" in
  if Sys.file_exists "/disk/bin/msx.opt" then
    Mynos.spawn ~env "/disk/bin/msx.opt" (Array.of_list ("/disk/bin/msx.opt" :: script :: args))
  else if Sys.file_exists "/disk/bin/msx.byte" then
    Mynos.spawn ~env "ocamlrun" (Array.of_list ("ocamlrun" :: "/disk/bin/msx.byte" :: script :: args))
  else die "the msx package is not installed (pkg install msx)"

(* its service, once it has registered (a few seconds at most) *)
let connect pid =
  let name = Printf.sprintf "msx%d" pid in
  let rec go k =
    match E.I.connect name with
    | c -> c
    | exception Mynos.Error _ when k > 0 -> Mynos.sleep 0.1; go (k - 1)
    | exception Mynos.Error _ -> die "%s did not start its service" name in
  go 200

let call c r =
  try E.I.call c r with
  | Ipc.Remote_error (_, m) -> die "%s: %s" (E.I.service c) m
  | Ipc.Protocol_error m -> die "%s: %s" (E.I.service c) m

(* the screen as text: the emulator's, or (screen 2, the font at its
   codes) the name table read as characters *)
let screen_lines c =
  let text = try E.I.call c E.Screen_text with Ipc.Remote_error _ ->
    let b = call c (E.Peek (E.Vram, 0x1800, 768)) in
    String.concat "\n" (List.init 24 (fun row ->
        String.init 32 (fun col -> let v = List.nth b (row * 32 + col) in
                         if v >= 32 && v < 127 then Char.chr v else ' '))) in
  List.filter_map (fun l -> let l = String.trim l in if l = "" then None else Some ("screen: " ^ l))
    (String.split_on_char '\n' text)

(* the sprites shown: the attribute table's entries before y = 208 *)
let sprites c =
  let b = Array.of_list (call c (E.Peek (E.Vram, 0x1B00, 128))) in
  let rec count i = if i >= 32 || b.(4 * i) = 208 then i else count (i + 1) in
  count 0

(* a scenario on the machine: the cartridge again, frame by frame to each
   key and poke (applied before its frame, as run_rom does), then what it
   shows *)
let play c (o : Gen.output) rom (s : Zt.scenario) =
  ignore (call c E.Pause);
  ignore (call c (E.Load rom));
  call c (E.Hold "");
  ignore (call c E.Debug_text);
  let events = List.sort_uniq compare (List.map fst s.keys @ List.map fst s.inputs @ List.map (fun (f, _, _) -> f) s.pokes) in
  let cur = ref 0 in
  let run_to f = if f > !cur then (ignore (call c (E.Frames (f - !cur))); cur := f) in
  List.iter (fun f ->
      if f <= s.frames then begin
        run_to (f - 1);
        List.iter (fun (at, k) -> if at = f then call c (E.Hold k)) s.inputs;
        List.iter (fun (at, k) -> if at = f then call c (E.Queue_keys k)) s.keys;
        List.iter (fun (at, sym, v) ->
            if at = f then
              match List.assoc_opt sym o.Gen.symbols with
              | Some a -> call c (E.Poke (E.Cpu, a, [ v land 0xFF ]))
              | None -> die "poke: no symbol %s" sym) s.pokes
      end) events;
  run_to s.frames;
  let logs = List.filter_map (fun l -> if l = "" then None else Some ("log: " ^ l))
      (String.split_on_char '\n' (call c E.Debug_text)) in
  screen_lines c @ [ Printf.sprintf "sprites: %d" (sprites c) ] @ logs

let with_headless f =
  let pid = spawn_msx [ "--headless" ] in
  let c = connect pid in
  Fun.protect ~finally:(fun () -> try Mynos.kill pid with Mynos.Error _ -> ()) (fun () -> f c)

let test src =
  let o, rom = build src in
  let text = In_channel.with_open_bin src In_channel.input_all in
  let failed = ref 0 in
  with_headless (fun c ->
      List.iter (fun (s : Zt.scenario) ->
          let name = Filename.basename (Filename.remove_extension src) ^ (if s.name = "" then "" else ":" ^ s.name) in
          let shown = play c o rom s in
          match List.find_opt (fun w ->
              not (List.exists (fun l -> let n = String.length w in
                                 let rec has i = i + n <= String.length l && (String.sub l i n = w || has (i + 1)) in
                                 has 0) shown)) s.expects with
          | None -> Printf.printf "ok   %s\n%!" name
          | Some w ->
            incr failed;
            Printf.printf "FAIL %s: no \"%s\" in what it showed:\n" name w;
            List.iter (fun l -> Printf.printf "    %s\n" l) shown) (Zt.scenarios text));
  if !failed > 0 then exit 1

(* where the time goes: each instruction's T-states to the routine (the
   symbol at or below it) *)
let profile src args =
  let from = ref 300 and frames = ref 100 in
  let rec opts = function
    | "--from" :: n :: r -> from := int_of_string n; opts r
    | "--frames" :: n :: r -> frames := int_of_string n; opts r
    | [] -> ()
    | a :: _ -> die "profile: %s?" a in
  opts args;
  let o, rom = build src in
  let text = In_channel.with_open_bin src In_channel.input_all in
  let keys, inputs = match Zt.scenarios text with s :: _ -> s.keys, s.inputs | [] -> [], [] in
  let syms = List.filter (fun (n, a) -> a >= 0x4000 && a < 0xC000 && not (String.contains n '.')
                                         && not (String.ends_with ~suffix:"_end" n)) o.Gen.symbols
             |> List.map (fun (n, a) -> a, n) |> List.sort compare |> Array.of_list in
  let owner pc =
    if pc < 0 then "(halt)" else if pc < 0x4000 then "(bios)"
    else begin
      let lo = ref 0 and hi = ref (Array.length syms - 1) in
      if !hi < 0 || pc < fst syms.(0) then "(below)"
      else begin
        while !lo < !hi do let mid = (!lo + !hi + 1) / 2 in if fst syms.(mid) <= pc then lo := mid else hi := mid - 1 done;
        snd syms.(!lo)
      end
    end in
  with_headless (fun c ->
      let s = { Zt.name = ""; frames = !from; keys; pokes = []; inputs; expects = [] } in
      ignore (play c o rom s);
      let samples = call c (E.Profile !frames) in
      let by = Hashtbl.create 64 in
      List.iter (fun (a, t) -> let n = owner a in Hashtbl.replace by n (t + try Hashtbl.find by n with Not_found -> 0)) samples;
      let rows = Hashtbl.fold (fun n t acc -> (t, n) :: acc) by [] |> List.sort compare |> List.rev in
      let frame = 59736 in
      let busy = List.fold_left (fun acc (t, n) -> if n = "(halt)" then acc else acc + t) 0 rows / !frames in
      Printf.printf "%s, frames %d to %d: %d T a frame of %d (%d%%)\n" (Filename.basename src) !from (!from + !frames)
        busy frame (100 * busy / frame);
      List.iter (fun (t, n) -> if n <> "(halt)" && t / !frames > 0 then Printf.printf "  %-28s %7d T\n" n (t / !frames)) rows)

(* zt run: an msx already open loads it; else one in a window *)
let run src =
  let _, rom = build src in
  match E.find "msx" with
  | name :: _ ->
    let c = E.I.connect name in
    Printf.printf "%s: %s\n%!" name (call c (E.Load rom));
    (try ignore (E.I.call c E.Resume) with _ -> ())
  | [] -> ignore (spawn_msx [ rom ]); Printf.printf "msx: %s\n%!" rom

let () =
  Zt.tools := Some (fun cmd args ->
      match cmd, args with
      | "run", [ src ] -> run src
      | "test", [ src ] -> test src
      | "profile", src :: rest -> profile src rest
      | _ -> Zt.usage ())
