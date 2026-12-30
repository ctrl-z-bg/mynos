(* pantheon MACHINE COMMAND: runs it there with our standard input *)
let () =
  match Sys.argv with
  | [| _ |] -> List.iter (fun (n, w) -> Printf.printf "%-10s %s\n" n w) (Pantheon.machines ())
  | [| _; machine; command |] ->
    (match Pantheon.run ~machine command (In_channel.input_all stdin) with
     | a ->
       print_string a.output; flush stdout; prerr_string a.errors;
       if Sys.getenv_opt "PANTHEON_TIME" <> None then Printf.eprintf "pantheon: %.2f s\n" a.seconds;
       exit a.status
     | exception Ipc.Remote_error (_, m) -> prerr_endline ("pantheon: " ^ m); exit 125)
  | _ -> prerr_endline "usage: pantheon [MACHINE COMMAND < TEXT]"; exit 2
