(* tests/vt: gui/vt.ml on the host, for tests/vt/compare.py: the bytes on
   stdin written to a terminal of COLS x ROWS, then its screen printed, a
   line a row, then "cursor R C", then each cell that is not plain:
   "R C fg bg attrs". The answers it gave go to stderr. *)

let () =
  let cols = int_of_string Sys.argv.(1) and rows = int_of_string Sys.argv.(2) in
  Vt.resize cols rows;
  Vt.reply := prerr_string;
  Vt.output (In_channel.input_all stdin);
  Array.iter (fun line ->
      print_endline (String.concat "" (Array.to_list (Array.map (fun x -> x.Vt.c) line)))) !Vt.screen;
  Printf.printf "cursor %d %d\n" !Vt.row !Vt.col;
  Array.iteri (fun r line ->
      Array.iteri (fun c x ->
          if x.Vt.fg <> -1 || x.bg <> -1 || x.attrs <> 0 then
            Printf.printf "%d %d %d %d %d\n" r c x.fg x.bg x.attrs) line) !Vt.screen
