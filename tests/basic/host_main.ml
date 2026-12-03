(* tests/basic/host.sh's program: the examples as tests, on the host *)
let file f = In_channel.with_open_bin f In_channel.input_all

let () =
  exit (Doctest.run ~sleep:Unix.sleepf ~font:(file "packages/basic/font.txt")
          ~palette:(file "packages/basic/palette.txt") ~manual:"packages/basic/doc" (List.tl (Array.to_list Sys.argv)))
