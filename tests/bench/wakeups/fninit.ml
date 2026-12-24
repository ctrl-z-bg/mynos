let rec up name n = match Mynos.lookup name with
  | _ -> true
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; up name (n - 1)
  | exception Mynos.Error _ -> false
let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (up "mount" 100);
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "tmpfs.byte" |]);
  ignore (up "tmpfs" 100);
  for _ = 1 to 3 do
    List.iter (fun (n, us) -> ignore (Mynos.wait (Mynos.spawn "fan" [| "fan"; string_of_int n; string_of_int us |])))
      [ 1, 200; 2, 200; 3, 200; 4, 200; 1, 2000; 2, 2000; 3, 2000; 4, 2000 ]
  done;
  print_endline "pipes: over"
