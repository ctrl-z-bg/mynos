(* tests/zeta/mml: Zeta's MML compiler on cases.txt, printed as make.sh
   prints msxdsl's (cases.out) *)
let () =
  In_channel.with_open_bin Sys.argv.(1) In_channel.input_lines |> List.iter (fun line ->
      if line <> "" && line.[0] <> '#' then
        let ch = String.split_on_char '|' line in
        List.iter (fun loop ->
            match Mml.compile_song ~loop ch with
            | d, t -> Printf.printf "%s [%s]\n" (String.concat " " (List.map string_of_int d))
                        (String.concat ", " (List.map string_of_int t))
            | exception Mml.Error _ -> print_endline "error") [ true; false ])
