(* zt: Zeta's compiler from the command line (doc/SPEC.md, Part D).

     zt build GAME.zt [-o OUT] [--target T] [--asm OUT.asm] [--sym OUT.sym] [--report] [--debug] [--tap|--tzx]
                                    a cartridge (msx1: GAME.rom) or a snapshot
                                    (zx48: GAME.z80; zx128: a 128K's) for each machine of its
                                    game line, or for T; --tap: a tape (GAME.tap); --tzx: a
                                    turbo tape (GAME.tzx: its loader's labyrinth)
                                    for the Spectrum instead; --debug: log built
     zt run GAME.zt [--target T]    built, then played in its machine's
                                    window (msx, zxspectrum, zx128; one
                                    already open loads it)
     zt test GAME.zt [--target T]   its scenarios (the # lines on top) run
                                    on each machine of its game line, in a
                                    headless emulator over emu/1
     zt profile GAME.zt [--from F] [--frames N]
                                    T-states a frame by routine

   run, test and profile are MyNOS's (zt_emu.ml); zt_main.ml starts zt.
   The runtime is found beside zt, in /usr/local/pkg/zeta/runtime, or where
   ZETA_RUNTIME says. Errors: FILE:LINE: message, exit status 1. *)

let usage () =
  prerr_endline "usage: zt build GAME.zt [-o OUT] [--target msx1|msx2|zx48|zx128] [--asm OUT.asm] [--sym OUT.sym] [--report] [--debug] [--tap|--tzx]\n       zt run|test GAME.zt [--target T] | zt profile GAME.zt [--target T] [--from F] [--frames N]\n       zt asm SOURCE [--raw=OUT] [--sym=SYM]   (or zasm)";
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

(* the files of the game last read, in their order (--report) *)
let file_order : string list ref = ref []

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
  (* the order (SPEC A1, D51): the root, the other files of its folder
     in alphabetical order, then the use folders, in the order named *)
  let uses = ref [] in
  let rec add f =
    if not (Hashtbl.mem seen f) then begin
      Hashtbl.replace seen f ();
      file_order := !file_order @ [ f ];
      let ds = Syntax.parse ~file:f (text_of f) in
      parsed := !parsed @ ds;
      List.iter (fun (d : Syntax.decl) -> match d.d with
          | Syntax.Use dir ->
            let dir = if Filename.is_relative dir then Filename.concat (Filename.dirname f) dir else dir in
            if not (Sys.file_exists dir && Sys.is_directory dir) then
              Syntax.err d.dline "use \"%s\": no such folder" dir;
            if not (List.mem dir !uses) then uses := !uses @ [ dir ]
          | _ -> ()) ds
    end
  and folder ~root dir =
    Array.to_list (Sys.readdir dir) |> List.sort compare
    |> List.filter (fun n -> Filename.check_suffix n ".zt")
    |> List.iter (fun n ->
        let f = Filename.concat dir n in
        if not (Hashtbl.mem seen f) && (not root || f <> src) && not (has_game_line (read_file f)) then add f) in
  file_order := [];
  add src;
  folder ~root:true (Filename.dirname src);
  let rec drain done_ = match List.filter (fun d -> not (List.mem d done_)) !uses with
    | d :: _ -> folder ~root:false d; drain (d :: done_)
    | [] -> () in
  drain [];
  Syntax.file := src;
  !parsed

(* the game's cheats as a .POK (Fuse's, read by MyNOS's emulators, F2):
   each "N" its name, then its pokes ("M", the last "Z": bank 8 the
   memory as the CPU sees it, the address, the value, 256 asked, the
   original 0 unknown); "Y" the end *)
let pok_file symbols cheats =
  let b = Buffer.create 256 in
  List.iter (fun (title, pokes) ->
      Buffer.add_string b ("N" ^ title ^ "\n");
      let lines = List.concat_map (fun (label, bytes, v) ->
          let a = match List.assoc_opt label symbols with
            | Some a -> a
            | None -> Printf.eprintf "zt: cheat \"%s\": %s is not in the program (never used?)\n" title label; exit 1 in
          match v with
          | None -> [ (a, 256) ]
          | Some v -> List.init bytes (fun i -> (a + i, (v lsr (8 * i)) land 255))) pokes in
      let n = List.length lines in
      List.iteri (fun i (a, v) ->
          Buffer.add_string b (Printf.sprintf "%c%4d %5d %3d %3d\n" (if i = n - 1 then 'Z' else 'M') 8 a v 0)) lines) cheats;
  Buffer.add_string b "Y\n";
  Buffer.contents b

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
    (* a 128K's world or scroller whose code passes 0xC000 (bank 7, the
       second screen): again with the sprites pre-shifted in 4 positions,
       then without the second screen (the 48K's room change, its redraw
       at each step), the sprites in 8 again; a Spectrum's code past the
       memory: again, the sprites in 4 *)
    let full m = has m "the memory is full" || has m "out of range (-32768 to 65535)" in
    let rec attempt () =
      try go () with
      (* (a 128K's code past the memory with the second screen: as past
         0xC000, the assembly failing before its ASSERT) *)
      | Gen.Error m when !Gen.shadow_ok && (has m Gen.shadow_full || (target = "zx128" && full m)) && not !Gen.half_shifts ->
        Gen.half_shifts := true; attempt ()
      | Gen.Error m when !Gen.shadow_ok && (has m Gen.shadow_full || (target = "zx128" && full m)) ->
        Gen.shadow_ok := false; Gen.half_shifts := false; attempt ()
      | Gen.Error m when String.starts_with ~prefix:"zx" target && not !Gen.half_shifts && full m ->
        Gen.half_shifts := true; attempt ()
      (* (bank 7 kept by the game itself, ula.draw_to or a PixelScroll:
         the sprites in 4 positions) *)
      | Gen.Error m when target = "zx128" && not !Gen.half_shifts && has m "bank 7, the second screen, is there" ->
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
  (* game … loading: the screen, shown from the start *)
  Bytes.blit_string !Check.loading 0 mem 0 (String.length !Check.loading);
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
    | 5 -> String.sub ram 0 0x4000 | 2 -> String.sub ram 0x4000 0x4000
    | 0 when not (List.mem_assoc 0 o.Gen.zx_banks) -> String.sub ram 0x8000 0x4000
    | _ -> (match List.assoc_opt b o.Gen.zx_banks with Some d -> d | None -> String.make 0x4000 '\000') in
  Bytes.to_string h ^ String.concat "" (List.init 8 (fun b -> page (b + 3) (bank b)))

(* a tape (.tap) for the 48K or the 128K (SPEC Part D): a BASIC loader
   (CLEAR 24575: LOAD "" CODE: RANDOMIZE USR 24576), the machine-code
   loader it loads at 0x6000 (not the printer buffer: the 128K's BASIC
   keeps its paging code there), then headerless blocks: the program from
   0x8000, and on the 128K each bank the game fills. The loader calls the
   ROM's LD-BYTES (0x0556) with the 48K BASIC's ROM paged in, clears the
   banks 1, 3, 4, 6, 7, and 0 when the program ends under 0xC000 (each
   before its block: bank 0 a program's too, Knossos's), and the RAM past
   the program (to 0xBFFF then: it wiped bank 0's code, Knossos's title
   stuck, mynos-4zav.54), as a snapshot has them, the screen, the border,
   then the RAM under the program (its variables from 0x5C00: zero, as a
   snapshot has them, not what BASIC and the loader left there) by its
   last steps copied to 0x5B00 (the loader is in that RAM), which jump to
   the game's boot. *)
let tap ~name ~m128 (o : Gen.output) =
  let le16 v = String.init 2 (fun i -> Char.chr ((v lsr (8 * i)) land 0xFF)) in
  let block flag data =
    let b = String.make 1 (Char.chr flag) ^ data in
    let sum = String.fold_left (fun a c -> a lxor Char.code c) 0 b in
    le16 (String.length b + 1) ^ b ^ String.make 1 (Char.chr sum) in
  let header kind len p1 p2 =
    let n = String.sub (name ^ String.make 10 ' ') 0 10 in
    block 0x00 (String.make 1 (Char.chr kind) ^ n ^ le16 len ^ le16 p1 ^ le16 p2) in
  (* 10 CLEAR VAL "24575": LOAD "" CODE : RANDOMIZE USR VAL "24576" *)
  let line = "\xFD\xB0\"24575\":\xEF\"\"\xAF:\xF9\xC0\xB0\"24576\"\r" in
  let prog = "\x00\x0A" ^ le16 (String.length line) ^ line in
  let rom = o.Gen.rom in
  let len = String.length rom in
  (* the blocks: (the 0x7FFD value or -1, clear the bank first, where, the data) *)
  let trim d = let n = ref (String.length d) in while !n > 0 && d.[!n - 1] = '\000' do decr n done; String.sub d 0 !n in
  let banks = if not m128 then [] else
      List.map (fun b -> 0x10 lor b, true, 0xC000,
                         match List.assoc_opt b o.Gen.zx_banks with Some d -> trim d | None -> "")
        ((if len <= 0x4000 then [ 0 ] else []) @ [ 1; 3; 4; 6; 7 ]) in
  (* game … loading: the screen first, shown as the rest loads; with
     title, the loading picture first, the title's screen last *)
  let first = if !Check.loading_tape <> "" then !Check.loading_tape else !Check.loading in
  let screen = if first = "" then [] else [ (-1, false, 0x4000, first) ] in
  let last = if !Check.loading_tape <> "" then [ (-1, false, 0x4000, !Check.loading) ] else [] in
  let blocks = screen @ ((if m128 then 0x10 else -1), false, 0x8000, rom) :: banks @ last in
  let table = String.concat "\n" (List.map (fun (pg, clear, at, d) ->
      Printf.sprintf "    db %d, %d\n    dw 0x%04X, %d" (if pg < 0 then 255 else pg) (if clear then 1 else 0) at (String.length d)) blocks) in
  (* a 128K's tape on a 48K: a message, not a game falling over (a 48K
     ignores 0x7FFD: the banks would load on each other) *)
  let need128 = if not m128 then [] else [
      "    ld bc,0x7FFD"; "    ld hl,0xC000"; "    ld (hl),0x55"; "    ld a,0x11"; "    out (c),a";
      "    ld (hl),0xAA"; "    ld a,0x10"; "    out (c),a"; "    ld a,(hl)"; "    cp 0x55"; "    jr z,is128";
      "    xor a"; "    ld hl,0x4000"; "    ld de,0x4001"; "    ld bc,0x1AFF"; "    ld (hl),a"; "    ldir";
      "    ld hl,need"; "    ld de,0x4860";
      "n48a:"; "    ld a,(hl)"; "    or a"; "    jr z,n48c"; "    push hl"; "    push de"; "    ld l,a"; "    ld h,0";
      "    add hl,hl"; "    add hl,hl"; "    add hl,hl"; "    ld bc,0x3C00"; "    add hl,bc"; "    ld b,8";
      "n48b:"; "    ld a,(hl)"; "    ld (de),a"; "    inc hl"; "    inc d"; "    djnz n48b"; "    pop de"; "    pop hl";
      "    inc hl"; "    inc e"; "    jr n48a";
      "n48c:"; "    ld hl,0x5960"; "    ld de,0x5961"; "    ld bc,31"; "    ld (hl),0x47"; "    ldir"; "    di";
      "n48d:"; "    ld a,2"; "    out (0xFE),a"; "    jr n48d";
      "need:"; "    db \"THIS GAME NEEDS A 128K SPECTRUM\", 0";
      "is128:" ] in
  let asm = String.concat "\n" ([ "    org 0x6000" ] @ need128 @ [
      "    ld hl,table";
      "next:";
      "    ld a,(hl)";
      "    inc hl";
      "    cp 0xFE";
      "    jr z,go";
      "    ld c,(hl)";
      "    inc hl";
      "    cp 0xFF";
      "    jr z,place";
      "    push hl";
      "    push bc";
      "    ld bc,0x7FFD";
      "    out (c),a";
      "    pop bc";
      "    ld a,c";
      "    or a";
      "    jr z,paged";
      "    ld hl,0xC000";
      "    ld de,0xC001";
      "    ld bc,0x3FFF";
      "    ld (hl),0";
      "    ldir";
      "paged:";
      "    pop hl";
      "place:";
      "    ld e,(hl)";
      "    inc hl";
      "    ld d,(hl)";
      "    inc hl";
      "    push de";
      "    pop ix";
      "    ld e,(hl)";
      "    inc hl";
      "    ld d,(hl)";
      "    inc hl";
      "    ld a,d";
      "    or e";
      "    jr z,next";
      "    push hl";
      "    ld a,0xFF";
      "    scf";
      "    call 0x0556";
      "    pop hl";
      "    jr c,next";
      "    rst 8";
      "    db 0x1A";
      "go:";
      "    di";
      (if m128 then "    ld a,0x10\n    ld bc,0x7FFD\n    out (c),a" else "");
      (* the RAM past the program: on the 128K to 0xBFFF only (bank 0, at
         0xC000, cleared and loaded as the others: its code, Knossos's,
         wiped here, mynos-4zav.54) *)
      (let top = if m128 && len <= 0x4000 then 0x4000 else 0x8000 in
       (* (a program ending at top - 1: its one byte past, no ldir: one of
          0 bytes would clear 64 KB, the loader with them) *)
       if len = top - 1 then Printf.sprintf "    ld hl,0x%04X\n    ld (hl),0" (0x8000 + len)
       else if len < top then Printf.sprintf "    ld hl,0x%04X\n    ld de,0x%04X\n    ld bc,%d\n    ld (hl),0\n    ldir" (0x8000 + len) (0x8001 + len) (top - 1 - len) else "");
      "    xor a";
      "    out (0xFE),a";
      (if !Check.loading <> "" then "" else String.concat "\n" [
      "    ld hl,0x4000";
      "    ld de,0x4001";
      "    ld bc,0x1AFF";
      "    ld (hl),a";
      "    ldir" ]);
      "    ld hl,tail";
      "    ld de,0x5B00";
      "    ld bc,tail_end - tail";
      "    ldir";
      "    jp 0x5B00";
      "tail:";
      "    ld hl,0x5C00";
      "    ld de,0x5C01";
      "    ld bc,0x23FF";
      "    ld (hl),0";
      "    ldir";
      "    jp 0x8000";
      "tail_end:";
      "table:";
      table;
      "    db 0xFE";
      "" ]) in
  let loader = (Zasm.assemble ~file:"tap" asm).Zasm.bytes in
  header 0 (String.length prog) 10 (String.length prog) ^ block 0xFF prog
  ^ header 3 (String.length loader) 0x6000 0x8000 ^ block 0xFF loader
  ^ String.concat "" (List.filter_map (fun (_, _, _, d) -> if d = "" then None else Some (block 0xFF d)) blocks)

(* the file of a machine's image: a cartridge, or a snapshot *)
(* a .tzx (zt build --tzx; mynos-4zav.57): as the .tap, the BASIC and a
   loader in the ROM's timing, but the loader is Zeta's turbo loader
   (runtime/tzxload.asm: about twice the ROM's speed, a labyrinth drawn
   under the loading screen and Ariadne's thread through it as the game
   loads), the rest a turbo block (0x11) for each part of memory, in its
   timing, read without a stop (the thread drawn beforehand, unseen, its
   squares lit one by one between the bytes: the owner's); an archive
   block (0x32) names the game. The timings: a 0 two
   430 T-state halves, a 1 two 860, the pilot 1600, the sync 450 and 500;
   the loader's counts (its sampling loop 54 T-states, its delay 70)
   split them halfway, a tape 20% fast or slow still read: a 0 some 10,
   a 1 some 26 (17 and more), a pilot pair some 53 against a 1's 26 (39
   and more), a sync half some 5 against a pilot's 27 (13). *)
let tzx ~name ~m128 (o : Gen.output) =
  let le16 v = String.init 2 (fun i -> Char.chr ((v lsr (8 * i)) land 0xFF)) in
  let le24 v = String.init 3 (fun i -> Char.chr ((v lsr (8 * i)) land 0xFF)) in
  let xor_all s = String.fold_left (fun a c -> a lxor Char.code c) 0 s in
  (* a block in the ROM's timing (0x10): its flag, data, XOR; its pause *)
  let std flag data pause =
    let b = String.make 1 (Char.chr flag) ^ data in
    let b = b ^ String.make 1 (Char.chr (xor_all b)) in
    "\x10" ^ le16 pause ^ le16 (String.length b) ^ b in
  let header kind len p1 p2 =
    let n = String.sub (name ^ String.make 10 ' ') 0 10 in
    String.make 1 (Char.chr kind) ^ n ^ le16 len ^ le16 p1 ^ le16 p2 in
  let line = "\xFD\xB0\"24575\":\xEF\"\"\xAF:\xF9\xC0\xB0\"24576\"\r" in
  let prog = "\x00\x0A" ^ le16 (String.length line) ^ line in
  let rom = o.Gen.rom in
  let len = String.length rom in
  let trim d = let n = ref (String.length d) in while !n > 0 && d.[!n - 1] = '\000' do decr n done; String.sub d 0 !n in
  let bank0 = m128 && len <= 0x4000 in
  let banks = if not m128 then [] else
      List.map (fun b -> 0x10 lor b, true, 0xC000,
                         match List.assoc_opt b o.Gen.zx_banks with Some d -> trim d | None -> "")
        ((if bank0 then [ 0 ] else []) @ [ 1; 3; 4; 6; 7 ]) in
  (* the loading screen's top (the picture: its two upper thirds' lines,
     the attributes of its rows 0-11) before the labyrinth *)
  let ls = !Check.loading in
  let top s = [ (-1, false, 0x4000, String.sub s 0 4096); (-1, false, 0x5800, String.sub s 6144 384) ] in
  let first = if !Check.loading_tape <> "" then !Check.loading_tape else ls in
  let screen = if first = "" then [] else top first in
  (* with title: its picture last, over the loading one, the thread done *)
  let last = if !Check.loading_tape <> "" then top ls else [] in
  (* the tape's reading runs at win (tzxcore.asm: memory never contended,
     the stack beside it); the program's bytes there load aside (buf)
     and are put there last *)
  let win = if m128 then 0xBF00 else 0xFF00 and buf = 0x7100 in
  let cut a b = let a = max 0 (min len a) and b = max 0 (min len b) in String.sub rom a (b - a) in
  let pg = if m128 then 0x10 else -1 in
  let below = cut 0 (win - 0x8000) and aside = cut (win - 0x8000) (win - 0x8000 + 0x100)
  and above = cut (win - 0x8000 + 0x100) len in
  let home = (pg, false, 0x8000, below) :: (if aside = "" then [] else [ (pg, false, buf, aside) ])
             @ (if above = "" then [] else [ (pg, false, win + 0x100, above) ]) in
  let after = home @ banks in
  (* the bytes the thread goes with (a quarter, rounded up: 16 bits) *)
  let n_after = List.fold_left (fun n (_, _, _, d) -> n + String.length d) 0 after in
  let entry (pg, clear, at, d) =
    Printf.sprintf "    db %d, %d\n    dw 0x%04X, %d" (if pg < 0 then 255 else pg) (if clear then 1 else 0) at (String.length d) in
  let table = String.concat "\n" (List.map entry screen @ [ "    db 0xFD" ] @ List.map entry after @ [ "    db 0xFC" ]
                                   @ List.map entry last @ [ "    db 0xFE"; "" ]) in
  let top = if bank0 then 0x4000 else 0x8000 in
  let attr = if ls = "" then 0 else Char.code ls.[6144 + 12 * 32] in
  let timing = [ "TL_D", 4; "TL_DB0", 0xA0; "TL_DTHR", 0xA0 + 16;
                 "TL_PB0", 0x80; "TL_PTHR", 0x80 + 38; "TL_PN", 256 - 64;
                 "TL_SB0", 0xC0; "TL_STHR", 0xC0 + 12 ] in
  let equs l = String.concat "\n" (List.map (fun (n, v) -> Printf.sprintf "%s equ %d" n v) l) in
  let rt f = Gen.read (Filename.concat (Gen.find_runtime ()) f) in
  (* ZT_TZX_DEBUG: a loader that shows its state at a tape error (the
     screen's bottom rows: where it was, the odd counts of the chunk's
     bits, each with its number; mynos-4zav.57, read off Fuse's screen) *)
  let debug = [ "TL_DEBUG", (if Sys.getenv_opt "ZT_TZX_DEBUG" <> None then 1 else 0) ] in
  let core = Zasm.assemble ~file:"tzxcore" (equs (timing @ debug) ^ Printf.sprintf "\n    org 0x%04X\n" win ^ rt "tzxcore.asm") in
  let block = List.assoc "tl_block" core.Zasm.symbols in
  let consts = timing @ [ "TL_M128", (if m128 then 1 else 0); "TL_NQ", max 1 ((n_after + 3) / 4);
                 "TL_R", win; "TL_SP", (win + 0x100) land 0xFFFF; "TL_BLOCK", block; "TL_CORE_LEN", String.length core.Zasm.bytes;
                 "TL_BUF", buf; "TL_BUFN", String.length aside;
                 "TL_PAST", (if len < top then 1 else 0); "TL_PASTA", 0x8000 + len; "TL_PASTN", max 0 (top - 1 - len);
                 "TL_CLS", (if ls = "" then 1 else 0); "TL_ATTR", attr ] @ debug in
  let db s = String.concat "\n" (List.init ((String.length s + 15) / 16) (fun i ->
      "    db " ^ String.concat ", " (List.init (min 16 (String.length s - 16 * i)) (fun j -> string_of_int (Char.code s.[16 * i + j]))))) in
  let asm = equs consts ^ "\n" ^ rt "tzxload.asm" ^ "\ntl_core:\n" ^ db core.Zasm.bytes ^ "\ntl_table:\n" ^ table in
  let loader = (Zasm.assemble ~file:"tzxload" asm).Zasm.bytes in
  (* a part: a turbo block, its pilot (longer for the first after the
     labyrinth: its drawing takes a moment), a pause of 1 ms (its last
     bit's closing edge sure: without a pause the next block's first one
     closes it, and Fuse starts a block at its own level: a block misread) *)
  let turbo pilot_n data =
    let b = "\xFF" ^ data in
    let b = b ^ String.make 1 (Char.chr (xor_all b)) in
    "\x11" ^ le16 1600 ^ le16 450 ^ le16 500 ^ le16 430 ^ le16 860 ^ le16 pilot_n ^ "\x08" ^ le16 1
    ^ le24 (String.length b) ^ b in
  let pieces d = if d = "" then [] else [ d ] in
  let first = ref true in
  (* a block's pilot: 400 pulses; 5000 for the first after the labyrinth
     (drawn meanwhile, the thread with it), 3000 for a bank's (cleared
     meanwhile, by code in contended memory: in Fuse a shorter pilot was
     over first, the block missed) *)
  let turbos l ~maze = String.concat "" (List.concat_map (fun (_, clear, _, d) ->
      List.mapi (fun i p ->
          let n = if maze && !first then (first := false; 5000) else if clear && i = 0 then 3000 else 400 in
          turbo n p) (pieces d)) l) in
  let info =
    let e id t = String.make 1 (Char.chr id) ^ String.make 1 (Char.chr (String.length t)) ^ t in
    let es = [ e 0x00 (String.capitalize_ascii name); e 0x01 "the MyNOS team"; e 0x03 "2026";
               e 0x08 "Zeta's turbo loader: Ariadne's thread" ] in
    let body = String.make 1 (Char.chr (List.length es)) ^ String.concat "" es in
    "\x32" ^ le16 (String.length body) ^ body
    (* the machine (0x33): the 128K's, its features used, not a 48K; or
       a 48K's, on it *)
    ^ (if m128 then "\x33\x02\x00\x03\x01\x00\x01\x02" else "\x33\x01\x00\x01\x00") in
  "ZXTape!\x1A\x01\x14" ^ info
  ^ std 0x00 (header 0 (String.length prog) 10 (String.length prog)) 1000 ^ std 0xFF prog 1000
  ^ std 0x00 (header 3 (String.length loader) 0x6000 0x8000) 1000 ^ std 0xFF loader 1000
  ^ turbos screen ~maze:false ^ turbos after ~maze:true
  ^ (String.concat "" (List.map (fun (_, _, _, d) ->
       String.concat "" (List.mapi (fun i p -> turbo (if i = 0 then 6000 else 400) p) (pieces d))) last))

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
  (* in MyNOS a command is a script of one line: zeta.byte /usr/local/bin/zt ARGS *)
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
    let out = ref "" and asm = ref "" and report = ref false and src = ref "" and sym = ref "" and tgt = ref "" and tape = ref "" in
    let rec opts = function
      | "-o" :: f :: r -> out := f; opts r
      | "--asm" :: f :: r -> asm := f; opts r
      | "--sym" :: f :: r -> sym := f; opts r
      | "--target" :: t :: r -> tgt := t; opts r
      | "--report" :: r -> report := true; opts r
      | "--debug" :: r -> Check.debug := true; opts r
      | "--tap" :: r -> tape := ".tap"; opts r
      | "--tzx" :: r -> tape := ".tzx"; opts r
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
    if !tape <> "" then List.iter (fun t -> if image_ext t <> ".z80" then (Printf.eprintf "zt: %s: a tape for the Spectrum (zx48, zx128), not %s\n" !tape t; exit 1)) targets;
    let image_ext t = if !tape <> "" then !tape else image_ext t in
    let image t o =
      let name = Filename.remove_extension (Filename.basename !src) in
      if !tape = ".tap" then tap ~name ~m128:(t = "zx128") o
      else if !tape = ".tzx" then tzx ~name ~m128:(t = "zx128") o
      else image t o in
    List.iter (fun t ->
        let o = compile ~target:t !src in
        let suffix f = if many then Filename.remove_extension f ^ "-" ^ t ^ Filename.extension f else f in
        let first_of_ext = List.find (fun u -> image_ext u = image_ext t) targets = t in
        let out = if !out <> "" then !out
          else Filename.remove_extension !src ^ (if first_of_ext then "" else "-" ^ t) ^ image_ext t in
        (try
           Out_channel.with_open_bin out (fun oc -> output_string oc (image t o));
           if !asm <> "" then Out_channel.with_open_bin (suffix !asm) (fun oc -> output_string oc o.Gen.asm);
           if !sym <> "" then Out_channel.with_open_bin (suffix !sym) (fun oc -> output_string oc (Zasm.sym_file o.Gen.symbols));
           (* its cheats: GAME.pok beside the image (the emulator's F2) *)
           if !Check.cheats <> [] then
             Out_channel.with_open_bin (Filename.remove_extension out ^ ".pok") (fun oc ->
                 output_string oc (pok_file o.Gen.symbols !Check.cheats))
         with Sys_error m -> Printf.eprintf "zt: %s\n" m; exit 1);
        if !report then begin
          Printf.printf "files, in the order of declaration: %s\n" (String.concat ", " (List.map (fun f -> if String.starts_with ~prefix:"./" f then String.sub f 2 (String.length f - 2) else f) !file_order));
          print_string o.Gen.report
        end) targets
  | _ -> usage ()
