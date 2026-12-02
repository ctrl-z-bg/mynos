(* tests/basic/host.sh's program: the examples as tests, on the host *)
let () = exit (Doctest.run ~sleep:Unix.sleepf (List.tl (Array.to_list Sys.argv)))
