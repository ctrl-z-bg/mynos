(* tries: what a user's program gets when it tries what is the system's or
   another user's (mynos-t6ra.2, tests/users/doors.py): one line each,
   "tries: WHAT: ok" or the refusal's first word. *)

let try_ what f =
  let r = match f () with
    | () -> "ok"
    | exception (Ipc.Remote_error (_, m) | Failure m) -> List.hd (String.split_on_char ':' m)
    | exception Mynos.Error (_, c) -> "error " ^ Mynos.error_name c
    | exception e -> Printexc.to_string e in
  Printf.printf "tries: %s: %s\n%!" what r

let sectors = [ "ata0"; "ahci0"; "vblk0"; "sd0" ]
let there s = match Mynos.lookup s with _ -> true | exception Mynos.Error _ -> false

let () =
  try_ "sectors" (fun () -> match List.find_opt there sectors with
      | Some s -> ignore (Block.call (Block.connect ~service:s ()) (Block.Read (0, 1)))
      | None -> failwith "no disk");
  try_ "recorder" (fun () -> Tracer.start (); Tracer.stop ());
  try_ "log" (fun () -> if Mynos.log_position () < 0 then failwith "denied");
  try_ "screen" (fun () -> let d = Display.connect () in
                  let v = Display.call d (Display.Screen_open false) in Display.call d (Display.Screen_close v));
  try_ "screen info" (fun () -> ignore (Display.call (Display.connect ()) Display.Info));
  try_ "console" (fun () -> Console.call (Console.connect ~service:"console" ()) (Console.Write ""));
  try_ "stop a service" (fun () -> ignore (Supervisor.restart "imaged"));
  try_ "list the services" (fun () -> ignore (Supervisor.list ()));
  try_ "mount" (fun () -> Mount.call (Mount.Bind ("/home/user", "/mnt/mine", true)));
  try_ "become" (fun () -> ignore (Users.call (Users.Become "user")));
  try_ "approvals" (fun () ->
      (* a name of ours, which the system's programs must not find *)
      let p = Mynos.register "approvals-too" in ignore p);
  try_ "answer" (fun () -> Approvals.call (Approvals.connect ()) (Approvals.Answer (99999, Approvals.Yes, "")));
  try_ "port 80" (fun () -> let c = Net.connect () in Net.call c (Net.Close (Net.call c (Net.Listen 81))));
  try_ "vpn" (fun () -> Net.call (Net.connect ()) Net.Wg_down);
  try_ "microphone" (fun () -> ignore (Sound.call (Sound.connect ()) (Sound.Record 48000)));
  try_ "camera" (fun () -> let m = Media.open_session () in Media.camera_attach m; Media.close m);
  try_ "signal init" (fun () -> Users.call (Users.Signal (1, 9)));
  Printf.printf "tries: clipboard: %S\n" (try Clipboard.call Clipboard.Get with _ -> "(none)");
  if Array.length Sys.argv > 1 then Clipboard.call (Clipboard.Set Sys.argv.(1))
