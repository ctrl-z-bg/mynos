(* zt: Zeta's compiler from the command line (doc/SPEC.md, Part D).

     zt build GAME.zt [-o OUT.rom] [--asm OUT.asm] [--sym OUT.sym] [--report]

   The runtime is found beside zt, in /disk/pkg/zeta/runtime, or where
   ZETA_RUNTIME says. Errors: FILE:LINE: message, exit status 1. *)

let usage () =
  prerr_endline "usage: zt build GAME.zt [-o OUT.rom] [--asm OUT.asm] [--sym OUT.sym] [--report]\n       zt asm SOURCE [--raw=OUT] [--sym=SYM]   (or zasm)";
  exit 2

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

let () =
  (match Sys.getenv_opt "ZETA_RUNTIME" with Some d -> Gen.runtime_dir := d | None -> ());
  (* in MyNOS a command is a script of one line: zeta.byte /disk/bin/zt ARGS *)
  let args = match List.tl (Array.to_list Sys.argv) with
    | s :: rest when String.contains s '/' && List.mem (Filename.basename s) [ "zt"; "zasm" ] ->
      if Filename.basename s = "zasm" then "asm" :: rest else rest
    | l -> l in
  match args with
  | "asm" :: rest -> asm rest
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
