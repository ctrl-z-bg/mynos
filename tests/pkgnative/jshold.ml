(* jshold SECONDS: a program that uses js, as a page does: a context opened,
   asked, kept, asked again (doc/decisions/service-providers.md;
   tools/run-tests.sh, lane g) *)
let () =
  let ask c = match Js.eval c "globalThis.n = (globalThis.n || 41) + 1" with
    | r -> r.Js.value
    | exception Ipc.Remote_error (_, m) -> "refused: " ^ m
    | exception Mynos.Error (_, code) -> "no answer: " ^ Mynos.error_name code in
  let c = Js.create () in
  Printf.printf "jshold: first %s\n%!" (ask c);
  Mynos.sleep (float_of_string Sys.argv.(1));
  Printf.printf "jshold: then %s\n%!" (ask c)
