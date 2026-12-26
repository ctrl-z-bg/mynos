(* rec SECONDS [PAUSE]: records (PAUSE seconds between two reads), and says when it is ended and why: "rec: recording",
   "rec: N frames, ended: WHY" (tests/users/calls.py). *)
let () =
  let until = Mynos.uptime () +. float_of_string Sys.argv.(1) in
  match Sound.record 48000 with
  | exception Ipc.Remote_error (_, m) -> Printf.printf "rec: refused: %s\n" m
  | st ->
    Printf.printf "rec: recording\n%!";
    let n = ref 0 in
    let rec go () =
      if Mynos.uptime () > until then "nobody" else
        match Sound.read st 4800 with
        | s, _ ->
          n := !n + String.length s / 4;
          if Array.length Sys.argv > 2 then Mynos.sleep (float_of_string Sys.argv.(2));
          go ()
        | exception (Ipc.Remote_error (_, m) | Failure m) -> m in
    let why = go () in
    Printf.printf "rec: %d frames, ended: %s\n" !n why
