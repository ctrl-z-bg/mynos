(* keys SECONDS [mode|child|front]: a program of the first user's that wants the
   keys of the machine's console, not of its own window or ssh: it asks consoled
   for the raw mode and reads (tests/users/switch.py: while another user types
   a password). What it got, "keys: ...", at the end. *)
let () =
  let seconds = float_of_string Sys.argv.(1) in
  let how = if Array.length Sys.argv > 2 then Sys.argv.(2) else "mode" in
  let got = Buffer.create 64 and c = Console.connect ~service:"console" () in
  let quietly f = try f () with Ipc.Remote_error (_, m) -> Buffer.add_string got ("<" ^ m ^ ">") | Mynos.Error _ -> () in
  let until = Mynos.uptime () +. seconds in
  if how = "front" then quietly (fun () -> Console.call c (Console.Foreground (- (Jobs.group 0))));
  ignore (Domain.spawn (fun () ->
      while Mynos.uptime () < until do
        if how = "mode" then quietly (fun () -> Console.call c (Console.Mode (0, 1, 0)));
        (match Console.call c (Console.Read 64) with
         | s -> Buffer.add_string got s
         | exception (Ipc.Remote_error _ | Mynos.Error _) -> Mynos.sleep 0.05)
      done));
  Mynos.sleep seconds;
  Printf.printf "keys: %S\n%!" (Buffer.contents got);
  exit 0
