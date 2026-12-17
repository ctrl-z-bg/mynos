(* zt run, zt test, zt profile: a game built, then played by an emulator
   driven over its service emu/1 (packages/retro/emu_proto.mli): the msx
   package's for msx1 (msx<pid>), zxspectrum's for zx48 (zx<pid>) and
   zx128 (zx128<pid>). MyNOS only: the host's tests use tests/zeta's
   run_rom.ml and run_zx.ml, the same rules. *)

module E = Emu_proto

let die fmt = Printf.ksprintf (fun m -> prerr_endline ("zt: " ^ m); exit 1) fmt

let absolute f = if Filename.is_relative f then Filename.concat (Sys.getcwd ()) f else f

(* a machine: its emulator's command and program, its service's prefix,
   its frame in T-states *)
type machine = { target : string; command : string; program : string; service : string; frame : int }

let machine t = match t with
  | "msx1" -> { target = t; command = "msx"; program = "msx"; service = "msx"; frame = 59736 }
  | "msx2" -> { target = t; command = "msx2"; program = "msx"; service = "msx2"; frame = 59736 }
  | "zx48" -> { target = t; command = "zxspectrum"; program = "zxspectrum"; service = "zx"; frame = 69888 }
  | "zx128" -> { target = t; command = "zx128"; program = "zxspectrum"; service = "zx128"; frame = 70908 }
  | t -> die "%s: zt run, test and profile play msx1, zx48 and zx128" t

let zx m = String.starts_with ~prefix:"zx" m.target

(* the machines: --target T, or those of the game line zt builds (all of
   them, or the first) *)
let targets src args ~all =
  (* an empty one (the agent's tool, tool.json, with no machine) is none *)
  let rec opt = function "--target" :: t :: _ when t <> "" -> Some t | _ :: r -> opt r | [] -> None in
  match opt args with
  | Some t -> [ machine t ]
  | None ->
    let named = List.filter (fun t -> List.mem t [ "msx1"; "msx2"; "zx48"; "zx128" ]) (Zt.targets_of src) in
    let named = if named = [] then [ "msx1" ] else named in
    List.map machine (if all then named else [ List.hd named ])

let rec drop_target = function "--target" :: _ :: r -> r | a :: r -> a :: drop_target r | [] -> []

(* the game built for the machine; its image beside it, named as zt build
   names it *)
let build src m =
  (* run, test and profile: a debug build (log writes the debug port) *)
  Check.debug := true;
  let o = Zt.compile ~target:m.target src in
  let named = Zt.targets_of src in
  let first = match List.find_opt (fun t -> Zt.image_ext t = Zt.image_ext m.target) named with
    | Some t -> t = m.target | None -> true in
  let img = absolute (Filename.remove_extension src ^ (if first then "" else "-" ^ m.target) ^ Zt.image_ext m.target) in
  Out_channel.with_open_bin img (fun oc -> output_string oc (Zt.image m.target o));
  o, img

(* the emulator's program (its native build if pkg optimize made one), as
   its command starts it: [program; /usr/local/bin/COMMAND; args] *)
let spawn ?out m args =
  (* [out]: its output there, not in ours (a headless one says "no window") *)
  let set = "OCAMLLIB=/lib/ocaml" :: (match out with Some f -> [ "MYNOS_STDOUT=" ^ f ] | None -> []) in
  let env = Array.of_list (List.filter (fun kv ->
      not (List.exists (fun s -> String.starts_with ~prefix:(String.sub s 0 (String.index s '=' + 1)) kv) set))
      (Array.to_list (Mynos.environment ())) @ set) in
  let script = "/usr/local/bin/" ^ m.command in
  let opt = "/usr/local/bin/" ^ m.program ^ ".opt" and byte = "/usr/local/bin/" ^ m.program ^ ".byte" in
  (* a native package's command (2.1's msx, zxspectrum on a Pi): a
     script whose #! names its program, /usr/local/pkg/NAME/bin/NAME *)
  let native = match In_channel.with_open_bin script In_channel.input_line with
    | Some l when String.length l > 2 && String.sub l 0 2 = "#!" ->
      let p = String.trim (String.sub l 2 (String.length l - 2)) in
      let p = match String.index_opt p ' ' with Some i -> String.sub p 0 i | None -> p in
      if Filename.basename p <> "ocamlrun" && Sys.file_exists p then Some p else None
    | _ -> None
    | exception Sys_error _ -> None in
  if Sys.file_exists opt then Mynos.spawn ~env opt (Array.of_list (opt :: script :: args))
  else if Sys.file_exists byte then Mynos.spawn ~env "ocamlrun" (Array.of_list ("ocamlrun" :: byte :: script :: args))
  else match native with
    | Some p -> Mynos.spawn ~env p (Array.of_list (p :: script :: args))
    | None -> die "the %s package is not installed (pkg install %s)" m.program m.program

(* its service, once it has registered (a few seconds at most) *)
let connect m pid =
  let name = Printf.sprintf "%s%d" m.service pid in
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
   codes) the name table read as characters; the Spectrum's cells that
   are not characters ("?") blanks, as tests/zeta/run_zx.ml reads them *)
let screen_lines m c =
  let text = try E.I.call c E.Screen_text with Ipc.Remote_error _ ->
    let b = call c (E.Peek (E.Vram, 0x1800, 768)) in
    String.concat "\n" (List.init 24 (fun row ->
        String.init 32 (fun col -> let v = List.nth b (row * 32 + col) in
                         if v >= 32 && v < 127 then Char.chr v else ' '))) in
  let text = if zx m then String.map (fun c -> if c = '?' then ' ' else c) text else text in
  List.filter_map (fun l -> let l = String.trim l in if l = "" then None else Some ("screen: " ^ l))
    (String.split_on_char '\n' text)

(* the sprites shown: the attribute table's entries (ATRBAS: 0x1B00,
   screen 4's 0x1E00) before the terminator, y = 208 (sprite mode 2: 216) *)
let sprites c =
  let ram a = List.hd (call c (E.Peek (E.Cpu, a, 1))) in
  let sat = ram 0xF928 lor (ram 0xF929 lsl 8) and stop = if ram 0xFCAF >= 4 then 216 else 208 in
  let b = Array.of_list (call c (E.Peek (E.Vram, sat, 128))) in
  let rec count i = if i >= 32 || b.(4 * i) = stop then i else count (i + 1) in
  count 0

(* the frame at which the game counts its first (sys_frame, cleared by
   it, at 1): a scenario's frames are the MSX1's, and the MSX2's C-BIOS
   takes longer to start a cartridge. As tests/zeta/run_rom.ml: first the
   frame its INIT (the header's bytes 2-3) runs, then the counter at 0,
   then at 1; before the INIT the counter's RAM holds what the BIOS, or
   the game loaded before, left there (Robotron's MSX1 build: a counter
   never seen at 0, the 2000 frames' limit reached, the MSX2's scenarios
   run 1779 frames early) *)
let first_tick c (o : Gen.output) rom =
  ignore (call c E.Pause);
  ignore (call c (E.Load rom));
  let r = In_channel.with_open_bin rom In_channel.input_all in
  let init = Char.code r.[2] lor (Char.code r.[3] lsl 8) in
  let id = call c (E.Break (E.Exec, init, 1)) in
  let rec boot f = if f > 2000 then f else
      match call c (E.Frames 1) with E.Hit _ -> f | _ -> boot (f + 1) in
  let f0 = boot 0 in
  call c (E.Unbreak id);
  match List.assoc_opt "sys_frame" o.Gen.symbols with
  | None -> f0
  | Some a ->
    let is v = call c (E.Peek (E.Cpu, a, 2)) = [ v; 0 ] in
    let rec until v f = if f > f0 + 2000 || is v then f else (ignore (call c (E.Frames 1)); until v (f + 1)) in
    until 1 (until 0 f0)

(* a test's keys are the default controls', named as on the MSX: on the
   Spectrum the directions are its cursor keys 7 6 5 8 (run_zx.ml's rule) *)
let keys_for m k =
  if not (zx m) then k
  else String.concat "+" (List.map (fun n ->
      let n, rest = match String.index_opt n ':' with
        | Some i -> String.sub n 0 i, String.sub n i (String.length n - i) | None -> n, "" in
      (match n with "UP" -> "7" | "DOWN" -> "6" | "LEFT" -> "5" | "RIGHT" -> "8" | n -> n) ^ rest)
      (String.split_on_char '+' k))

(* a scenario on the machine: the image again, frame by frame to each
   key and poke (applied before its frame, as run_rom does), then what it
   shows *)
let play ?(offset = 0) m c (o : Gen.output) rom (s : Zt.scenario) =
  ignore (call c E.Pause);
  ignore (call c (E.Load rom));
  call c (E.Hold "");
  ignore (call c E.Debug_text);
  let events = List.sort_uniq compare (List.map fst s.keys @ List.map fst s.inputs @ List.map (fun (f, _, _) -> f) s.pokes) in
  let cur = ref 0 in
  let run_to f = let f = f + offset in if f > !cur then (ignore (call c (E.Frames (f - !cur))); cur := f) in
  List.iter (fun f ->
      if f <= s.frames then begin
        run_to (f - 1);
        List.iter (fun (at, k) -> if at = f then call c (E.Hold (keys_for m k))) s.inputs;
        List.iter (fun (at, k) -> if at = f then call c (E.Queue_keys (keys_for m k))) s.keys;
        List.iter (fun (at, sym, v) ->
            if at = f then
              match List.assoc_opt sym o.Gen.symbols with
              | Some a -> call c (E.Poke (E.Cpu, a, [ v land 0xFF ]))
              | None -> die "poke: no symbol %s" sym) s.pokes
      end) events;
  run_to s.frames;
  let logs = List.filter_map (fun l -> if l = "" then None else Some ("log: " ^ l))
      (String.split_on_char '\n' (call c E.Debug_text)) in
  (* the sprites line: the MSX's VDP's (the Spectrum's are in software) *)
  screen_lines m c @ (if zx m then [] else [ Printf.sprintf "sprites: %d" (sprites c) ]) @ logs

let with_headless m f =
  let out = Printf.sprintf "/tmp/zt-%s-%d.txt" m.target (Mynos.getpid ()) in
  let pid = spawn ~out m [ "--headless" ] in
  let c = connect m pid in
  Fun.protect ~finally:(fun () ->
      (try Mynos.kill pid with Mynos.Error _ -> ());
      try Sys.remove out with Sys_error _ -> ()) (fun () -> f c)

let test src args =
  let text = In_channel.with_open_bin src In_channel.input_all in
  let failed = ref 0 in
  List.iter (fun m ->
  let o, rom = build src m in
  let suffix = if m.target = "msx1" then "" else "@" ^ m.target in
  (* the MSX2: its scenarios later by its start's frames more than the
     MSX1's (when the game is for both) *)
  let reference = if m.target = "msx2" && List.mem "msx1" (Zt.targets_of src) then
      let m1 = machine "msx1" in
      let o1, rom1 = build src m1 in
      Some (with_headless m1 (fun c -> first_tick c o1 rom1))
    else None in
  with_headless m (fun c ->
      let offset = match reference with Some f1 -> first_tick c o rom - f1 | None -> 0 in
      List.iter (fun (s : Zt.scenario) -> if Zt.scenario_for s m.target then
          let name = Filename.basename (Filename.remove_extension src) ^ (if s.name = "" then "" else ":" ^ s.name) ^ suffix in
          let shown = play ~offset m c o rom s in
          let expects = if zx m then List.filter (fun w -> not (String.starts_with ~prefix:"sprites:" w)) s.expects else s.expects in
          match List.find_opt (fun w ->
              not (List.exists (fun l -> let n = String.length w in
                                 let rec has i = i + n <= String.length l && (String.sub l i n = w || has (i + 1)) in
                                 has 0) shown)) expects with
          | None -> Printf.printf "ok   %s\n%!" name
          | Some w ->
            incr failed;
            Printf.printf "FAIL %s: no \"%s\" in what it showed:\n" name w;
            List.iter (fun l -> Printf.printf "    %s\n" l) shown) (Zt.scenarios text))) (targets src args ~all:true);
  if !failed > 0 then exit 1

(* where the time goes: each instruction's T-states to the routine (the
   symbol at or below it) *)
let profile src args =
  let m = List.hd (targets src args ~all:false) in
  let from = ref 300 and frames = ref 100 in
  let rec opts = function
    | "--from" :: n :: r -> from := int_of_string n; opts r
    | "--frames" :: n :: r -> frames := int_of_string n; opts r
    | [] -> ()
    | a :: _ -> die "profile: %s?" a in
  opts (drop_target args);
  let o, rom = build src m in
  let text = In_channel.with_open_bin src In_channel.input_all in
  let keys, inputs = match Zt.scenarios text with s :: _ -> s.keys, s.inputs | [] -> [], [] in
  let lo, hi = if zx m then 0x8000, 0x10000 else 0x4000, 0xC000 in
  let syms = List.filter (fun (n, a) -> a >= lo && a < hi && not (String.contains n '.')
                                         && not (String.ends_with ~suffix:"_end" n)) o.Gen.symbols
             |> List.map (fun (n, a) -> a, n) |> List.sort compare |> Array.of_list in
  let owner pc =
    if pc < 0 then "(halt)" else if pc < 0x4000 then (if zx m then "(rom)" else "(bios)")
    else begin
      let lo = ref 0 and hi = ref (Array.length syms - 1) in
      if !hi < 0 || pc < fst syms.(0) then "(below)"
      else begin
        while !lo < !hi do let mid = (!lo + !hi + 1) / 2 in if fst syms.(mid) <= pc then lo := mid else hi := mid - 1 done;
        snd syms.(!lo)
      end
    end in
  with_headless m (fun c ->
      let s = { Zt.name = ""; frames = !from; keys; pokes = []; inputs; expects = []; on = [] } in
      ignore (play m c o rom s);
      let samples = call c (E.Profile !frames) in
      let by = Hashtbl.create 64 in
      List.iter (fun (a, t) -> let n = owner a in Hashtbl.replace by n (t + try Hashtbl.find by n with Not_found -> 0)) samples;
      let rows = Hashtbl.fold (fun n t acc -> (t, n) :: acc) by [] |> List.sort compare |> List.rev in
      let frame = m.frame in
      let busy = List.fold_left (fun acc (t, n) -> if n = "(halt)" then acc else acc + t) 0 rows / !frames in
      Printf.printf "%s (%s), frames %d to %d: %d T a frame of %d (%d%%)\n" (Filename.basename src) m.target !from (!from + !frames)
        busy frame (100 * busy / frame);
      List.iter (fun (t, n) -> if n <> "(halt)" && t / !frames > 0 then Printf.printf "  %-28s %7d T\n" n (t / !frames)) rows)

(* zt run: the machine's emulator already open loads it; else one in a
   window. find "zx" also finds the zx128s, find "msx" the msx2s: the
   service's name is checked *)
let run src args =
  let m = List.hd (targets src args ~all:false) in
  let _, rom = build src m in
  let mine name =
    let n = String.length m.service in
    String.length name > n && String.for_all (fun ch -> ch >= '0' && ch <= '9') (String.sub name n (String.length name - n))
    && (m.service <> "zx" || not (String.starts_with ~prefix:"zx128" name))
    && (m.service <> "msx" || not (String.starts_with ~prefix:"msx2" name)) in
  match List.filter mine (E.find m.service) with
  | name :: _ ->
    let c = E.I.connect name in
    Printf.printf "%s: %s\n%!" name (call c (E.Load rom));
    (try ignore (E.I.call c E.Resume) with _ -> ())
  | [] -> ignore (spawn m [ rom ]); Printf.printf "%s: %s\n%!" m.command rom

let () =
  Zt.tools := Some (fun cmd args ->
      match cmd, args with
      | "run", src :: rest -> run src rest
      | "test", src :: rest -> test src rest
      | "profile", src :: rest -> profile src rest
      | _ -> Zt.usage ())
