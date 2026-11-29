(* zt: Zeta's compiler from the command line (doc/SPEC.md, Part D).

     zt build GAME.zt [-o OUT.rom] [--asm OUT.asm] [--sym OUT.sym] [--report]
     zt run GAME.zt                 built, then played in the msx package's
                                    window (one already open loads it)
     zt test GAME.zt                its scenarios (the # lines on top) run
                                    in a headless msx over emu/1
     zt profile GAME.zt [--from F] [--frames N]
                                    T-states a frame by routine

   run, test and profile are MyNOS's (zt_emu.ml); zt_main.ml starts zt.
   The runtime is found beside zt, in /disk/pkg/zeta/runtime, or where
   ZETA_RUNTIME says. Errors: FILE:LINE: message, exit status 1. *)

let usage () =
  prerr_endline "usage: zt build GAME.zt [-o OUT.rom] [--asm OUT.asm] [--sym OUT.sym] [--report]\n       zt run GAME.zt | zt test GAME.zt | zt profile GAME.zt [--from F] [--frames N]\n       zt asm SOURCE [--raw=OUT] [--sym=SYM]   (or zasm)";
  exit 2

(* a game compiled: its cartridge, symbols, report; the errors said and
   exit 1 *)
let compile src =
  try
    let text = In_channel.with_open_bin src In_channel.input_all in
    let decls = Syntax.parse ~file:src text in
    let game = Check.check (Lib.expand decls) in
    Gen.build game
  with
  | Syntax.Error (f, l, m) -> Printf.eprintf "%s:%d: %s\n" f l m; exit 1
  | Gen.Error m -> Printf.eprintf "%s: %s\n" src m; exit 1
  | Sys_error m -> Printf.eprintf "zt: %s\n" m; exit 1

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
}

let scenarios text =
  let lines = String.split_on_char '\n' text in
  let header = List.filter (fun l -> String.length l > 2 && String.sub l 0 2 = "# ") lines in
  let after p l = if String.starts_with ~prefix:p l then Some (String.sub l (String.length p) (String.length l - String.length p)) else None in
  let blank = { name = ""; frames = 200; keys = []; pokes = []; inputs = []; expects = [] } in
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
    let out = ref "" and asm = ref "" and report = ref false and src = ref "" and sym = ref "" in
    let rec opts = function
      | "-o" :: f :: r -> out := f; opts r
      | "--asm" :: f :: r -> asm := f; opts r
      | "--sym" :: f :: r -> sym := f; opts r
      | "--report" :: r -> report := true; opts r
      | f :: r when f <> "" && f.[0] <> '-' && !src = "" -> src := f; opts r
      | [] -> ()
      | a :: _ -> prerr_endline ("zt: " ^ a ^ "?"); usage () in
    opts rest;
    if !src = "" then usage ();
    let out = if !out = "" then Filename.remove_extension !src ^ ".rom" else !out in
    (try
       let text = In_channel.with_open_bin !src In_channel.input_all in
       let decls = Syntax.parse ~file:!src text in
       let game = Check.check (Lib.expand decls) in
       let o = Gen.build game in
       Out_channel.with_open_bin out (fun oc -> output_string oc o.Gen.rom);
       if !asm <> "" then Out_channel.with_open_bin !asm (fun oc -> output_string oc o.Gen.asm);
       if !sym <> "" then Out_channel.with_open_bin !sym (fun oc -> output_string oc (Zasm.sym_file o.Gen.symbols));
       if !report then print_string o.Gen.report
     with
     | Syntax.Error (f, l, m) -> Printf.eprintf "%s:%d: %s\n" f l m; exit 1
     | Gen.Error m -> Printf.eprintf "%s: %s\n" !src m; exit 1
     | Sys_error m -> Printf.eprintf "zt: %s\n" m; exit 1)
  | _ -> usage ()
