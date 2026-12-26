(* rec SECONDS [PAUSE]: records (PAUSE seconds between two reads), and says when it is ended and why: "rec: recording",
   "rec: N frames, ended: WHY" (tests/users/calls.py). *)
(* rec again N: N recordings one right after the other, a moment heard of each *)
let again n =
  for _ = 1 to n do
    let st = Sound.record 48000 in
    ignore (Sound.read st 480);
    Sound.stop st
  done;
  Printf.printf "rec: %d heard\n" n

let () =
  if Sys.argv.(1) = "again" then again (int_of_string Sys.argv.(2)) else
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
