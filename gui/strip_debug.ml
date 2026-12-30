(* strip_debug IN OUT: the build's (gui/Makefile) *)
let () = Bytefile.strip Sys.argv.(1) Sys.argv.(2)
