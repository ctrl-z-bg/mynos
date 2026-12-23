(* a shell's job control on the text console (doc/decisions/groups.md):
   tests/posix/posix --x-shell, whose keys tools/run-tests.sh types *)
let () =
  let rec there n = match Mynos.lookup "console" with
    | _ -> () | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; there (n - 1)
    | exception Mynos.Error _ -> () in
  there 200;
  let st = match Mynos.wait (Mynos.spawn "posix" [| "posix"; "--x-shell" |]) with
    | Mynos.Exited n -> n | _ -> 99 in
  Printf.printf "console jobs: ended with %d\n%!" st
