(* zasm: Zeta's Z80 assembler from the command line (zasm.mli).

     zasm [--raw=OUT] [--sym=SYM] SOURCE

   The bytes go to OUT, the symbols to SYM (sjasmplus's formats); what the
   source displays goes to the standard output; an error to the standard
   error, as FILE:LINE: message, and the exit status is 1. *)

let () =
  let raw = ref "" and sym = ref "" and files = ref [] in
  let opt a key r =
    let k = key ^ "=" in
    if String.length a > String.length k && String.sub a 0 (String.length k) = k then
      (r := String.sub a (String.length k) (String.length a - String.length k); true)
    else false in
  let rec args = function
    | ("--raw" | "--sym" as k) :: v :: rest -> (if k = "--raw" then raw := v else sym := v); args rest
    | a :: rest when opt a "--raw" raw || opt a "--sym" sym -> args rest
    | a :: rest when String.length a > 0 && a.[0] = '-' -> prerr_endline ("zasm: unknown option " ^ a); exit 2
    | a :: rest -> files := a :: !files; args rest
    | [] -> () in
  args (List.tl (Array.to_list Sys.argv));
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
  | _ -> prerr_endline "usage: zasm [--raw=OUT] [--sym=SYM] SOURCE"; exit 2
