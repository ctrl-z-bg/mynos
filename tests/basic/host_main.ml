(* tests/basic/host.sh's program: the examples as tests, on the host *)
let () = exit (Doctest.run (List.tl (Array.to_list Sys.argv)))
