(* tests/zeta/mml: Zeta's MML compiler on cases.txt, printed as make.sh
   prints msxdsl's (cases.out) *)
let () =
  if Sys.argv.(1) = "--afb" then
    Array.iteri (fun i path -> if i >= 2 then
        List.iter (fun (n, b) -> Printf.printf "%s %s\n" (Option.value n ~default:"None") (String.concat " " (List.map string_of_int b)))
          (Mml.parse_afb (In_channel.with_open_bin path In_channel.input_all))) Sys.argv
  else
  if Sys.argv.(1) = "--files" then
    (* the songs in files (files.out): parse_file, the header's loop *)
    Array.iteri (fun i path -> if i >= 2 then begin
        let chans, loop = Mml.parse_file path (In_channel.with_open_bin path In_channel.input_all) in
        let d, t = Mml.compile_song ~loop:(Option.value loop ~default:true) chans in
        Printf.printf "%s [%s]\n" (String.concat " " (List.map string_of_int d)) (String.concat ", " (List.map string_of_int t))
      end) Sys.argv
  else
  In_channel.with_open_bin Sys.argv.(1) In_channel.input_lines |> List.iter (fun line ->
      if line <> "" && line.[0] <> '#' then
        let ch = String.split_on_char '|' line in
        List.iter (fun loop ->
            match Mml.compile_song ~loop ch with
            | d, t -> Printf.printf "%s [%s]\n" (String.concat " " (List.map string_of_int d))
                        (String.concat ", " (List.map string_of_int t))
            | exception Mml.Error _ -> print_endline "error") [ true; false ])
