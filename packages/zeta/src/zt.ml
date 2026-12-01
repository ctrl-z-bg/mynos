(* zt: Zeta's compiler from the command line (doc/SPEC.md, Part D).

     zt build GAME.zt [-o OUT] [--target T] [--asm OUT.asm] [--sym OUT.sym] [--report]
                                    a cartridge (msx1: GAME.rom) or a snapshot
                                    (zx48: GAME.z80; zx128: a 128K's) for each machine of its
                                    game line, or for T
     zt run GAME.zt [--target T]    built, then played in its machine's
                                    window (msx, zxspectrum, zx128; one
                                    already open loads it)
     zt test GAME.zt [--target T]   its scenarios (the # lines on top) run
                                    on each machine of its game line, in a
                                    headless emulator over emu/1
     zt profile GAME.zt [--from F] [--frames N]
                                    T-states a frame by routine

   run, test and profile are MyNOS's (zt_emu.ml); zt_main.ml starts zt.
   The runtime is found beside zt, in /disk/pkg/zeta/runtime, or where
   ZETA_RUNTIME says. Errors: FILE:LINE: message, exit status 1. *)

let usage () =
  prerr_endline "usage: zt build GAME.zt [-o OUT] [--target msx1|msx2|zx48|zx128] [--asm OUT.asm] [--sym OUT.sym] [--report]\n       zt run|test GAME.zt [--target T] | zt profile GAME.zt [--target T] [--from F] [--frames N]\n       zt asm SOURCE [--raw=OUT] [--sym=SYM]   (or zasm)";
  exit 2

(* a game compiled: its cartridge, symbols, report; the errors said and
   exit 1 *)
(* the machines a game is for (its game line), and those zt builds *)
let targets_of src =
  let text = try In_channel.with_open_bin src In_channel.input_all with Sys_error m -> Printf.eprintf "zt: %s\n" m; exit 1 in
  match List.find_map (fun (d : Syntax.decl) -> match d.d with Syntax.Game (_, ts, _) -> Some ts | _ -> None)
          (try Syntax.parse ~file:src text with Syntax.Error (f, l, m) -> Printf.eprintf "%s:%d: %s\n" f l m; exit 1) with
  | Some ts -> ts
  | None -> [ "msx1" ]

(* a game compiled for a machine: its image, symbols, report; the errors
   said and exit 1 *)
(* a game's files (SPEC A1): the game line's, then the other .zt files of
   its folder that have no game line of their own (another game's, in a
   folder of several, as the examples), in the order of their names; and
   those of each folder a use "DIR" names, relative to its file's *)
let has_game_line text =
  List.exists (fun l -> String.starts_with ~prefix:"game " l || String.starts_with ~prefix:"game\t" l)
    (String.split_on_char '\n' text)

let read_file f = In_channel.with_open_bin f In_channel.input_all

(* a namespace per file (SPEC A10): a name declared at the top of two of a
   game's files (not the file with the game line, whose names are
   everyone's) is each file's own: written FILE__NAME inside it before the
   parsing, and FILE.NAME reaches it from anywhere. The top-level names of
   a text: the word after const (and the names before its =), var, proc,
   inline proc, fn, actor, scene, sprite, image, song, palette, tiles,
   object, type, map, world, sfx at the start of a line *)
let top_names text =
  let words l = String.split_on_char ' ' (String.map (fun c -> if c = '\t' || c = ',' || c = ':' || c = '=' || c = '(' then ' ' else c) l)
                |> List.filter (( <> ) "") in
  let ident w = w <> "" && (Char.lowercase_ascii w.[0] >= 'a' && Char.lowercase_ascii w.[0] <= 'z' || w.[0] = '_') in
  List.concat_map (fun l ->
      if l = "" || l.[0] = ' ' || l.[0] = '\t' || l.[0] = '#' then []
      else match words l with
        | "const" :: rest ->
          (* const A, B = …: the names before the = *)
          let before = match String.index_opt l '=' with Some i -> String.sub l 0 i | None -> l in
          let before = match String.index_opt before ':' with Some i -> String.sub before 0 i | None -> before in
          ignore rest;
          List.filter ident (List.tl (words before))
        | ("var" | "proc" | "fn" | "actor" | "scene" | "sprite" | "image" | "song" | "palette" | "tiles"
          | "object" | "type" | "map" | "world" | "sfx") :: n :: _ when ident n -> [ n ]
        | "inline" :: "proc" :: n :: _ when ident n -> [ n ]
        | _ -> []) (String.split_on_char '\n' text)

(* the text with the names in [own] written STEM__NAME, and STEM.NAME of any
   file in [stems] written STEM__NAME when [owns STEM NAME] (else NAME):
   identifiers outside strings and comments, not after a '.' (a field) *)
let rename_text ~stem ~own ~stems ~owns text =
  let b = Buffer.create (String.length text) in
  let n = String.length text in
  let is_id c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_' in
  let i = ref 0 in
  while !i < n do
    let c = text.[!i] in
    if c = '"' then begin
      (* a string, as written *)
      Buffer.add_char b c; incr i;
      while !i < n && text.[!i] <> '"' && text.[!i] <> '\n' do
        if text.[!i] = '\\' && !i + 1 < n then (Buffer.add_char b text.[!i]; incr i);
        Buffer.add_char b text.[!i]; incr i
      done;
      if !i < n then (Buffer.add_char b text.[!i]; incr i)
    end else if c = '#' then begin
      while !i < n && text.[!i] <> '\n' do Buffer.add_char b text.[!i]; incr i done
    end else if is_id c && not (c >= '0' && c <= '9') then begin
      let j = ref !i in
      while !j < n && is_id text.[!j] do incr j done;
      let w = String.sub text !i (!j - !i) in
      (* a field (x.NAME), not a range's end (0..NAME) *)
      let after_dot = !i > 0 && text.[!i - 1] = '.' && not (!i > 1 && text.[!i - 2] = '.') in
      if not after_dot && List.mem w stems && !j + 1 < n && text.[!j] = '.' && is_id text.[!j + 1] then begin
        (* FILE.NAME: that file's own name *)
        let k = ref (!j + 1) in
        while !k < n && is_id text.[!k] do incr k done;
        let nm = String.sub text (!j + 1) (!k - !j - 1) in
        Buffer.add_string b (if owns w nm then w ^ "__" ^ nm else nm);
        i := !k
      end else begin
        Buffer.add_string b (if not after_dot && List.mem w own then stem ^ "__" ^ w else w);
        i := !j
      end
    end else (Buffer.add_char b c; incr i)
  done;
  Buffer.contents b

let game_decls src =
  Syntax.files := [];
  let seen = Hashtbl.create 8 in
  let parsed = ref [] in
  (* the files first, their clashing names (two files or more, the game's
     file left out), then each parsed with its own names renamed *)
  let texts = ref [] in
  let rec gather f =
    if not (List.mem_assoc f !texts) then begin
      let t = read_file f in
      texts := !texts @ [ f, t ];
      String.split_on_char '\n' t |> List.iter (fun l ->
          let l = String.trim l in
          if String.starts_with ~prefix:"use \"" l then
            match String.split_on_char '"' l with
            | _ :: d :: _ ->
              let dir = if Filename.is_relative d then Filename.concat (Filename.dirname f) d else d in
              if Sys.file_exists dir && Sys.is_directory dir then folder_g ~root:false dir
            | _ -> ())
    end
  and folder_g ~root dir =
    Array.to_list (Sys.readdir dir) |> List.sort compare
    |> List.filter (fun n -> Filename.check_suffix n ".zt")
    |> List.iter (fun n ->
        let f = Filename.concat dir n in
        if (not root || f <> src) && not (has_game_line (read_file f)) then gather f) in
  gather src;
  folder_g ~root:true (Filename.dirname src);
  let stem f = Filename.remove_extension (Filename.basename f) in
  let others = List.filter (fun (f, _) -> f <> src) !texts in
  let root_names = top_names (read_file src) in
  let count = Hashtbl.create 64 in
  List.iter (fun (_, t) -> List.iter (fun n -> Hashtbl.replace count n (1 + try Hashtbl.find count n with Not_found -> 0))
                (List.sort_uniq compare (top_names t))) others;
  let clash = Hashtbl.fold (fun n k acc -> if k > 1 && not (List.mem n root_names) then n :: acc else acc) count [] in
  let all_names = List.concat_map (fun (_, t) -> top_names t) !texts in
  (* a file's name before a '.': FILE.NAME, unless a declared name (an
     object's fields) *)
  let stems = List.filter (fun s -> not (List.mem s all_names)) (List.map (fun (f, _) -> stem f) others) in
  let own_of t = List.filter (fun n -> List.mem n clash) (top_names t) in
  (* FILE.NAME: FILE's own NAME, or the one everyone sees *)
  let owns st nm = List.exists (fun (f, t) -> stem f = st && List.mem nm (own_of t)) others in
  let text_of f =
    let t = read_file f in
    if f = src then rename_text ~stem:"" ~own:[] ~stems ~owns t
    else rename_text ~stem:(stem f) ~own:(own_of t) ~stems ~owns t in
  let rec add f =
    if not (Hashtbl.mem seen f) then begin
      Hashtbl.replace seen f ();
      let ds = Syntax.parse ~file:f (text_of f) in
      parsed := !parsed @ ds;
      List.iter (fun (d : Syntax.decl) -> match d.d with
          | Syntax.Use dir ->
            let dir = if Filename.is_relative dir then Filename.concat (Filename.dirname f) dir else dir in
            if not (Sys.file_exists dir && Sys.is_directory dir) then
              Syntax.err d.dline "use \"%s\": no such folder" dir;
            folder ~root:false dir
          | _ -> ()) ds
    end
  and folder ~root dir =
    Array.to_list (Sys.readdir dir) |> List.sort compare
    |> List.filter (fun n -> Filename.check_suffix n ".zt")
    |> List.iter (fun n ->
        let f = Filename.concat dir n in
        if not (Hashtbl.mem seen f) && (not root || f <> src) && not (has_game_line (read_file f)) then add f) in
  add src;
  folder ~root:true (Filename.dirname src);
  Syntax.file := src;
  !parsed

let compile ?(target = "msx1") src =
  let go () =
    Check.build_target := target; Gen.target := target;
    let decls = game_decls src in
    let game = Check.check (Lib.expand ~target decls) in
    Gen.build game in
  (* bank auto: a first build measures the groups (each in a bank past the
     MegaROM), then they are packed and the game built again *)
  let go () =
    Check.auto_assign := None;
    let o = go () in
    if !Check.auto_groups = [] then o
    else (Check.auto_pack o.Gen.symbols; go ()) in
  let has m w = let n = String.length w in
    let rec at i = i + n <= String.length m && (String.sub m i n = w || at (i + 1)) in at 0 in
  try
    Gen.shadow_ok := true; Gen.half_shifts := false;
    (* a 128K's world whose code passes 0xC000: again, without the second
       screen (the room change of the 48K); a Spectrum's code past the
       memory: again, the sprites pre-shifted in 4 positions *)
    let rec attempt () =
      try go () with
      | Gen.Error m when !Gen.shadow_ok && has m Gen.shadow_full -> Gen.shadow_ok := false; attempt ()
      | Gen.Error m when String.starts_with ~prefix:"zx" target && not !Gen.half_shifts
                        && (has m "the memory is full" || has m "out of range (-32768 to 65535)") ->
        Gen.half_shifts := true; attempt () in
    attempt ()
  with
  | Syntax.Error (f, l, m) -> Printf.eprintf "%s:%d: %s\n" f l m; exit 1
  | Gen.Error m -> Printf.eprintf "%s: %s\n" src m; exit 1
  | Sys_error m -> Printf.eprintf "zt: %s\n" m; exit 1

(* a ZX Spectrum's snapshot (.z80, version 1, 48K, uncompressed): the
   code at its origin, the registers as at power-on, PC at the boot *)
let z80_snapshot (o : Gen.output) =
  let mem = Bytes.make 0xC000 '\000' in
  Bytes.blit_string o.Gen.rom 0 mem (o.Gen.origin - 0x4000) (String.length o.Gen.rom);
  let h = Bytes.make 30 '\000' in
  let w16 i v = Bytes.set h i (Char.chr (v land 0xFF)); Bytes.set h (i + 1) (Char.chr ((v lsr 8) land 0xFF)) in
  w16 6 o.Gen.origin;              (* PC *)
  w16 8 0x5C00;                    (* SP *)
  Bytes.set h 10 '\x3F';           (* I *)
  Bytes.set h 12 '\x00';           (* R's bit 7, border 0, not compressed *)
  w16 23 0x5C3A;                   (* IY *)
  Bytes.set h 29 '\x01';           (* IM 1, interrupts off *)
  Bytes.to_string h ^ Bytes.to_string mem

(* a 128K's (.z80, version 3, mode 4, pages stored whole): the 48 KB of
   the 48K's in banks 5, 2 and 0, the others empty; port 0x7FFD 0x10 (bank
   0 at 0xC000, the 48 BASIC's ROM, not locked); the AY silent *)
let z80_snapshot_128 (o : Gen.output) =
  let v1 = z80_snapshot o in
  let h = Bytes.make 86 '\000' in
  Bytes.blit_string v1 0 h 0 30;
  let w16 i v = Bytes.set h i (Char.chr (v land 0xFF)); Bytes.set h (i + 1) (Char.chr ((v lsr 8) land 0xFF)) in
  w16 6 0;                         (* version 2 and 3: PC below *)
  w16 30 54;
  w16 32 o.Gen.origin;
  Bytes.set h 34 '\004';           (* a 128K *)
  Bytes.set h 35 '\x10';
  let ram = String.sub v1 30 0xC000 in
  let page n data = "\xFF\xFF" ^ String.make 1 (Char.chr n) ^ data in
  let bank b = match b with
    | 5 -> String.sub ram 0 0x4000 | 2 -> String.sub ram 0x4000 0x4000 | 0 -> String.sub ram 0x8000 0x4000
    | _ -> (match List.assoc_opt b o.Gen.zx_banks with Some d -> d | None -> String.make 0x4000 '\000') in
  Bytes.to_string h ^ String.concat "" (List.init 8 (fun b -> page (b + 3) (bank b)))

(* the file of a machine's image: a cartridge, or a snapshot *)
let image_ext t = if String.length t >= 2 && String.sub t 0 2 = "zx" then ".z80" else ".rom"
let image t (o : Gen.output) =
  if t = "zx128" then z80_snapshot_128 o else if image_ext t = ".z80" then z80_snapshot o else o.Gen.rom

(* a game's scenarios, from the comment lines on its top (tests/zeta's
   harness): # frames: N, # keys: FRAME:KEYS …, # poke: FRAME:SYMBOL:BYTE,
   # expect screen: … / log: … / sprites: N, # scenario: NAME starting
   another *)
type scenario = {
  name : string;
  frames : int;
  keys : (int * string) list;
  pokes : (int * string * int) list;
  inputs : (int * string) list;      (* # input: the keys held from a frame *)
  expects : string list;
  on : string list;                  (* # on: the machines it is for (none: all) *)
}

(* a scenario's machines: msx1, msx2, zx48, zx128, or msx, zx for both *)
let scenario_for (s : scenario) target =
  s.on = [] || List.exists (fun w -> w = target || (w = "msx" && String.starts_with ~prefix:"msx" target)
                                      || (w = "zx" && String.starts_with ~prefix:"zx" target)) s.on

let scenarios text =
  let lines = String.split_on_char '\n' text in
  let header = List.filter (fun l -> String.length l > 2 && String.sub l 0 2 = "# ") lines in
  let after p l = if String.starts_with ~prefix:p l then Some (String.sub l (String.length p) (String.length l - String.length p)) else None in
  let blank = { name = ""; frames = 200; keys = []; pokes = []; inputs = []; expects = []; on = [] } in
  let rec go cur acc = function
    | [] -> List.rev (cur :: acc)
    | l :: rest ->
      match after "# scenario: " l with
      | Some n -> go { blank with name = String.trim n } (cur :: acc) rest
      | None ->
        let cur = match after "# frames: " l, after "# keys: " l, after "# poke: " l, after "# expect " l with
          | Some n, _, _, _ -> { cur with frames = (try int_of_string (String.trim n) with _ -> cur.frames) }
          | _, Some k, _, _ ->
            { cur with keys = cur.keys @ List.filter_map (fun w ->
                  match String.index_opt w ':' with
                  | Some i -> (try Some (int_of_string (String.sub w 0 i), String.sub w (i + 1) (String.length w - i - 1)) with _ -> None)
                  | None -> None) (String.split_on_char ' ' (String.trim k)) }
          | _, _, Some pk, _ ->
            (match String.split_on_char ':' (String.trim pk) with
             | [ f; sym; v ] -> (try { cur with pokes = cur.pokes @ [ int_of_string f, sym, int_of_string v ] } with _ -> cur)
             | _ -> cur)
          | _, _, _, Some e -> { cur with expects = cur.expects @ [ e ] }
          | _ ->
            match after "# on: " l with
            | Some m -> { cur with on = List.filter (( <> ) "") (String.split_on_char ' ' (String.trim m)) }
            | None ->
            match after "# input: " l with
            | Some k ->
              { cur with inputs = cur.inputs @ List.filter_map (fun w ->
                    match String.index_opt w ':' with
                    | Some i -> (try Some (int_of_string (String.sub w 0 i), String.sub w (i + 1) (String.length w - i - 1)) with _ -> None)
                    | None -> None) (List.filter (( <> ) "") (String.split_on_char ' ' (String.trim k))) }
            | None -> cur in
        go cur acc rest in
  go blank [] header

(* run, test, profile: given by zt_emu.ml in MyNOS *)
let tools : (string -> string list -> unit) option ref = ref None

(* zasm (zasm.mli) from the command line *)
let asm args =
  let raw = ref "" and sym = ref "" and files = ref [] in
  let opt a key r =
    let k = key ^ "=" in
    if String.length a > String.length k && String.sub a 0 (String.length k) = k then
      (r := String.sub a (String.length k) (String.length a - String.length k); true)
    else false in
  List.iter (fun a -> if not (opt a "--raw" raw || opt a "--sym" sym) then files := a :: !files) args;
  match !files with
  | [ f ] ->
    let text = try In_channel.with_open_bin f In_channel.input_all
      with Sys_error m -> prerr_endline ("zasm: " ^ m); exit 1 in
    (match Zasm.assemble ~file:f text with
     | o ->
       List.iter print_endline o.Zasm.messages;
       if !raw <> "" then Out_channel.with_open_bin !raw (fun oc -> output_string oc o.Zasm.bytes);
       if !sym <> "" then Out_channel.with_open_bin !sym (fun oc -> output_string oc (Zasm.sym_file o.Zasm.symbols))
     | exception Zasm.Error (file, line, m) -> Printf.eprintf "%s:%d: %s\n" file line m; exit 1)
  | _ -> usage ()

let main () =
  (match Sys.getenv_opt "ZETA_RUNTIME" with Some d -> Gen.runtime_dir := d | None -> ());
  (* in MyNOS a command is a script of one line: zeta.byte /disk/bin/zt ARGS *)
  let args = match List.tl (Array.to_list Sys.argv) with
    | s :: rest when String.contains s '/' && List.mem (Filename.basename s) [ "zt"; "zasm" ] ->
      if Filename.basename s = "zasm" then "asm" :: rest else rest
    | l -> l in
  match args with
  | "asm" :: rest -> asm rest
  | ("run" | "test" | "profile" as c) :: rest ->
    (match !tools with
     | Some f -> f c rest
     | None -> prerr_endline ("zt " ^ c ^ ": in MyNOS, with the msx package (its emulator over emu/1)"); exit 2)
  | "build" :: rest ->
    let out = ref "" and asm = ref "" and report = ref false and src = ref "" and sym = ref "" and tgt = ref "" in
    let rec opts = function
      | "-o" :: f :: r -> out := f; opts r
      | "--asm" :: f :: r -> asm := f; opts r
      | "--sym" :: f :: r -> sym := f; opts r
      | "--target" :: t :: r -> tgt := t; opts r
      | "--report" :: r -> report := true; opts r
      | f :: r when f <> "" && f.[0] <> '-' && !src = "" -> src := f; opts r
      | [] -> ()
      | a :: _ -> prerr_endline ("zt: " ^ a ^ "?"); usage () in
    opts rest;
    if !src = "" then usage ();
    (* --target or -o: one machine (the first the game names that zt
       builds); else each of them, GAME.rom, GAME.z80 (a second machine of
       the same extension: GAME-zx128.z80) *)
    let named = targets_of !src in
    let ours = List.filter (fun t -> List.mem t Check.buildable) named in
    let targets =
      if !tgt <> "" then [ !tgt ]
      else if !out <> "" then (match ours with t :: _ -> [ t ] | [] -> [ List.hd named ])
      else if ours = [] then [ List.hd named ] else ours in
    let many = List.length targets > 1 in
    List.iter (fun t ->
        let o = compile ~target:t !src in
        let suffix f = if many then Filename.remove_extension f ^ "-" ^ t ^ Filename.extension f else f in
        let first_of_ext = List.find (fun u -> image_ext u = image_ext t) targets = t in
        let out = if !out <> "" then !out
          else Filename.remove_extension !src ^ (if first_of_ext then "" else "-" ^ t) ^ image_ext t in
        (try
           Out_channel.with_open_bin out (fun oc -> output_string oc (image t o));
           if !asm <> "" then Out_channel.with_open_bin (suffix !asm) (fun oc -> output_string oc o.Gen.asm);
           if !sym <> "" then Out_channel.with_open_bin (suffix !sym) (fun oc -> output_string oc (Zasm.sym_file o.Gen.symbols))
         with Sys_error m -> Printf.eprintf "zt: %s\n" m; exit 1);
        if !report then print_string o.Gen.report) targets
  | _ -> usage ()
