(* tests/bench/futexes, in a boot of its own: mountd, tmpfs and pagerd (its
   shared memory), then the measures. *)
let rec up name n = match Mynos.lookup name with
  | _ -> true
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; up name (n - 1)
  | exception Mynos.Error _ -> false

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (up "mount" 100);
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "tmpfs.byte" |]);
  ignore (Mynos.spawn ~io:true "ocamlrun" [| "ocamlrun"; "pagerd.byte" |]);
  ignore (up "pager" 100);
  Mynos.sleep 1.;
  let more = if Sys.file_exists "/old" then [||] else [| "all" |] in
  ignore (Mynos.wait (Mynos.spawn "futexes" (Array.append [| "futexes" |] more)))
