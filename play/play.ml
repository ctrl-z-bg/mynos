(* play: sound from the command line (mynos-7jn), through soundd.

     play FILE.wav        a WAV file (PCM, 8 or 16 bits, mono or stereo)
     play -t HZ [MS]      a tone (200 ms by default)
     play -v [LEVEL]      the volume (0 to 100), or what it is
     play check           compare soundd's description of its protocol
                          with module Sound's, and follow a stream's
                          position as the card plays it (the tests) *)

let usage () =
  prerr_endline "usage: play FILE.wav | play -t HZ [MS] | play -v [LEVEL]";
  exit 2

let sound () =
  try Sound.connect () with Mynos.Error _ ->
    prerr_endline "play: no sound service (soundd: a Sound Blaster 16, or HDMI on a Raspberry Pi 4, is needed)";
    exit 1

let int s = match int_of_string_opt s with Some n -> n | None -> usage ()

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "check" ] ->
    ignore (sound ());
    let shape (rs : Ipc.request_doc list) =
      List.map (fun (r : Ipc.request_doc) -> (r.case, r.name, r.args, r.reply, r.safe)) rs in
    let d = Ipc.describe "sound" in
    if d.Ipc.protocol = "sound/1" && shape d.requests = shape Sound.Protocol.requests
       && d.requests = Sound.Protocol.requests
    then print_endline "play: soundd describes sound/1 as sound.ml does"
    else (print_endline "play: soundd's description differs from sound.ml's"; exit 1);
    (* a fifth of a second at 48000 Hz, quiet: its position, read every
       20 ms, never goes back, and reaches all of it at the card's pace *)
    let n = 9600 in
    let st = Sound.open_stream ~sound:(sound ()) ~rate:48000 () in
    let b = Bytes.create (4 * n) in
    for i = 0 to n - 1 do
      let v = int_of_float (300. *. sin (float i *. 0.05)) land 0xFFFF in
      Bytes.set_uint16_le b (4 * i) v; Bytes.set_uint16_le b (4 * i + 2) v
    done;
    let t0 = Mynos.uptime () in
    Sound.write st (Bytes.to_string b);
    let rec follow last k =
      let played, queued = Sound.position st in
      if played < last || played + queued > n then Error (Printf.sprintf "%d then %d (%d queued)" last played queued)
      else if played = n && queued = 0 then Ok (Mynos.uptime () -. t0)
      else if k = 0 then Error (Printf.sprintf "%d of %d played after 3 s" played n)
      else (Mynos.sleep 0.02; follow played (k - 1)) in
    let r = follow 0 150 in
    Sound.close st;
    (match r with
     | Ok t when t >= 0.15 -> print_endline "play: a stream's position follows the card"
     | Ok t -> Printf.printf "play: a stream's position ran ahead of the card (%.3f s)\n" t; exit 1
     | Error m -> Printf.printf "play: a stream's position: %s\n" m; exit 1)
  | [ "-t"; hz ] -> Sound.tone ~sound:(sound ()) (int hz) 200; Mynos.sleep 0.2
  | [ "-t"; hz; ms ] ->
    Sound.tone ~sound:(sound ()) (int hz) (int ms); Mynos.sleep (float (int ms) /. 1000.)
  | [ "-v" ] -> Printf.printf "volume %d\n" (Sound.volume ~sound:(sound ()) (-1))
  | [ "-v"; v ] -> Printf.printf "volume %d\n" (Sound.volume ~sound:(sound ()) (int v))
  | [ file ] when file <> "" && file.[0] <> '-' ->
    (match Sound.play_file ~sound:(sound ()) file with
     | () -> ()
     | exception (Failure m | Sys_error m) -> prerr_endline ("play: " ^ m); exit 1)
  | _ -> usage ()
