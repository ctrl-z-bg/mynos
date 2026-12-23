(* Dynamic programs (doc/decisions/loader.md): init.byte on its RAM disk
   starts mountd, tmpfs and pagerd, then runs dyn, and says how it ended. *)
let rec wait_for f tries =
  if tries > 0 && not (f ()) then (Mynos.sleep 0.05; wait_for f (tries - 1))

let service name () = match Mynos.lookup name with _ -> true | exception Mynos.Error _ -> false
let ocamlrun ?(io = false) prog = ignore (Mynos.spawn ~io "ocamlrun" [| "ocamlrun"; prog |])

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  wait_for (service "mount") 100;
  ocamlrun "tmpfs.byte";
  ocamlrun ~io:true "pagerd.byte";
  wait_for (service "pager") 100;
  wait_for (fun () -> Sys.file_exists "/tmp") 100;
  Printf.printf "dyn: ended with %s\n%!"
    (match Mynos.wait (Mynos.spawn "/dyn/dyn" [| "/dyn/dyn" |]) with
     | Mynos.Exited n -> string_of_int n
     | _ -> "a signal");
  (* (what pagerd still has of theirs: none) *)
  match Pager.stats () with
  | s -> Printf.printf "dyn: pagerd's regions at the end: %d\n%!" s.Pager.regions
  | exception _ -> print_endline "dyn: pagerd does not answer"
