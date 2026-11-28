(* zt: Zeta's compiler from the command line (doc/SPEC.md, Part D).

     zt build GAME.zt [-o OUT.rom] [--asm OUT.asm] [--report]

   The runtime is found beside zt, in /disk/pkg/zeta/runtime, or where
   ZETA_RUNTIME says. Errors: FILE:LINE: message, exit status 1. *)

let usage () = prerr_endline "usage: zt build GAME.zt [-o OUT.rom] [--asm OUT.asm] [--report]"; exit 2

let () =
  (match Sys.getenv_opt "ZETA_RUNTIME" with Some d -> Gen.runtime_dir := d | None -> ());
  match List.tl (Array.to_list Sys.argv) with
  | "build" :: rest ->
    let out = ref "" and asm = ref "" and report = ref false and src = ref "" in
    let rec opts = function
      | "-o" :: f :: r -> out := f; opts r
      | "--asm" :: f :: r -> asm := f; opts r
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
       let game = Check.check decls in
       let o = Gen.build game in
       Out_channel.with_open_bin out (fun oc -> output_string oc o.Gen.rom);
       if !asm <> "" then Out_channel.with_open_bin !asm (fun oc -> output_string oc o.Gen.asm);
       if !report then print_string o.Gen.report
     with
     | Syntax.Error (f, l, m) -> Printf.eprintf "%s:%d: %s\n" f l m; exit 1
     | Gen.Error m -> Printf.eprintf "%s: %s\n" !src m; exit 1
     | Sys_error m -> Printf.eprintf "zt: %s\n" m; exit 1)
  | _ -> usage ()
