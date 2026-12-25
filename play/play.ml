(* play: sound from the command line (mynos-7jn), through mediad and
   soundd.

     play FILE            a media file: MP3, Ogg (Vorbis, Opus, FLAC), Opus,
                          FLAC, M4A and MP4 (AAC), WebM, WAV (mediad)
     play -s SEC FILE     the same, from SEC seconds in
     play -t HZ [MS]      a tone (200 ms by default)
     play -v [LEVEL]      the volume (0 to 100), or what it is
     play check           compare mediad's and soundd's descriptions of
                          their protocols with modules Media's and Sound's,
                          and follow a stream's position as the card plays
                          it (the tests) *)

let usage () =
  prerr_endline "usage: play [-s SEC] FILE | play -t HZ [MS] | play -v [LEVEL]";
  exit 2

let sound () =
  try Sound.connect () with Mynos.Error _ ->
    prerr_endline "play: no sound service (soundd: a Sound Blaster 16, or HDMI on a Raspberry Pi 4, is needed)";
    exit 1

let int s = match int_of_string_opt s with Some n -> n | None -> usage ()

let main () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "check" ] ->
    let shape (rs : Ipc.request_doc list) =
      List.map (fun (r : Ipc.request_doc) -> (r.case, r.name, r.args, r.reply, r.safe)) rs in
    let d = Ipc.describe "media" in
    if d.Ipc.protocol = "media/1" && shape d.requests = shape Media.Protocol.requests
       && d.requests = Media.Protocol.requests
    then print_endline "play: mediad describes media/1 as media.ml does"
    else (print_endline "play: mediad's description differs from media.ml's"; exit 1);
    (* canPlayType's answers *)
    let answers = List.map (fun t -> Media.can_play t)
        [ "audio/mpeg"; "audio/ogg; codecs=opus"; "audio/webm; codecs=\"vorbis\"";
          "audio/mp4; codecs=\"mp4a.40.2\""; "video/webm; codecs=\"vp9, opus\"";
          "video/mp4; codecs=\"avc1.64001F, mp4a.40.2\""; "video/webm; codecs=\"av01.0.04M.10\"";
          "audio/x-nothing" ] in
    (* (video: VP9 and H.264 decoded, a 10-bit AV1 not yet) *)
    if answers = [ "maybe"; "probably"; "probably"; "probably"; "probably"; "probably"; ""; "" ]
    then print_endline "play: mediad answers canPlayType"
    else (Printf.printf "play: mediad's canPlayType: %s\n" (String.concat "," answers); exit 1);
    (* a seek (no card needed): two seconds of WAV (8000 Hz, 8-bit), the
       first fed (past the 4096 bytes sniffing wants); 1.5 s is past it
       (mediad says where to feed from: 44 + 12000); 0.5 s is in the first
       stretch, which mediad still holds (choice 13: nothing to fetch, the
       feeding goes on from the end, 16044) *)
    let wav = Bytes.make 16044 '\x80' in
    Bytes.blit_string "RIFF" 0 wav 0 4; Bytes.set_int32_le wav 4 16036l;
    Bytes.blit_string "WAVEfmt " 0 wav 8 8; Bytes.set_int32_le wav 16 16l;
    Bytes.set_uint16_le wav 20 1; Bytes.set_uint16_le wav 22 1; Bytes.set_int32_le wav 24 8000l;
    Bytes.set_int32_le wav 28 8000l; Bytes.set_uint16_le wav 32 1; Bytes.set_uint16_le wav 34 8;
    Bytes.blit_string "data" 0 wav 36 4; Bytes.set_int32_le wav 40 16000l;
    let s = Media.open_session ~hint:"audio/wav" () in
    Media.feed s (Bytes.sub_string wav 0 8044);
    let past = Media.seek s 1.5 in
    Media.feed s (Bytes.sub_string wav past (16044 - past));
    Media.end_of_data s;
    let st, t = Media.status s in
    let before = Media.seek s 0.5 in
    let _, t' = Media.status s in
    Media.close s;
    if past = 12044 && before = 16044 && st = Media.Idle && t = 1.5 && t' = 0.5
    then print_endline "play: mediad seeks"
    else (Printf.printf "play: mediad's seeks: %d, %d, %.3f, %.3f\n" past before t t'; exit 1);
    (* then soundd's, which needs a sound card (none on AArch64's virt) *)
    ignore (sound ());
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
     | Error m -> Printf.printf "play: a stream's position: %s\n" m; exit 1);
    (* passes (another machine's sound, mynos-b4mg): one stream at a time,
       no more once over; and mediad through one, here to soundd: a fifth of
       a second of silence, its end at the card's pace *)
    let sd = sound () in
    let refused r = match Sound.call sd r with _ -> false | exception Ipc.Remote_error _ -> true in
    let pass = Sound.call sd Sound.Pass in
    let a = Sound.call sd (Sound.Open_pass (pass, 48000)) in
    let b = Sound.call sd (Sound.Open_pass (pass, 48000)) in
    let one = refused (Sound.Position a) && not (refused (Sound.Position b)) in
    Sound.call sd (Sound.Pass_over pass);
    if not (one && refused (Sound.Position b) && refused (Sound.Open_pass (pass, 48000))
            && refused (Sound.Open_pass (String.make 32 '0', 48000)))
    then (print_endline "play: soundd's passes are wrong"; exit 1);
    let quiet = Bytes.make 3244 '\x80' in
    Bytes.blit wav 0 quiet 0 44;
    Bytes.set_int32_le quiet 4 3236l; Bytes.set_int32_le quiet 40 3200l;
    let media = Media.connect () in
    let m = Media.call media (Media.Open "audio/wav") in
    Media.call media (Media.Play_on (m, ("sound", Sound.call sd Sound.Pass)));
    Media.call media (Media.Feed (m, Bytes.to_string quiet));
    Media.call media (Media.End m);
    let t0 = Mynos.uptime () in
    Media.call media (Media.Play m);
    let st, ms, _ = Media.call media (Media.Wait m) in
    let t = Mynos.uptime () -. t0 in
    Media.call media (Media.Close m);
    if st = 3 && ms = 400 && t >= 0.35 then print_endline "play: mediad plays on the service of a pass"
    else (Printf.printf "play: mediad with a pass: state %d, %d ms, after %.3f s\n" st ms t; exit 1)
  | [ "-t"; hz ] -> Sound.tone ~sound:(sound ()) (int hz) 200; Mynos.sleep 0.2
  | [ "-t"; hz; ms ] ->
    Sound.tone ~sound:(sound ()) (int hz) (int ms); Mynos.sleep (float (int ms) /. 1000.)
  | [ "-v" ] -> Printf.printf "volume %d\n" (Sound.volume ~sound:(sound ()) (-1))
  | [ "-v"; v ] -> Printf.printf "volume %d\n" (Sound.volume ~sound:(sound ()) (int v))
  | ([ file ] | [ "-s"; _; file ]) as args when file <> "" && file.[0] <> '-' ->
    let start = match args with
      | [ _; sec; _ ] -> (match float_of_string_opt sec with Some f when f >= 0. -> f | _ -> usage ())
      | _ -> 0. in
    let there = sound () in
    if Sound.name () <> "sound" then begin
      (* another machine's (MYNOS_SOUND): mediad plays there with a pass
         (Media.open_session); refused one, as nettools 1.17's xbridge
         does, a WAV file by ourselves, or why it is not possible *)
      let failed m = prerr_endline ("play: " ^ file ^ ": " ^ m ^ " (" ^ Sound.name () ^ ")"); exit 1 in
      match Sound.call there Sound.Pass with
      | pass -> Sound.call there (Sound.Pass_over pass)
      | exception Ipc.Remote_error (_, why) ->
        match Sound.play_file ~sound:there file with
        | () -> exit 0
        | exception Failure _ when String.ends_with ~suffix:"unknown request 22" why ->
          failed "WAV files only there: its nettools is older than 1.18"
        | exception (Failure _ | Ipc.Remote_error _) -> failed why
        | exception Sys_error m -> failed m
    end;
    let media = try Media.connect () with Mynos.Error _ ->
      prerr_endline "play: no media service (mediad)"; exit 1 in
    (match Media.play_file ~media ~start file with
     | () -> ()
     | exception (Failure m | Sys_error m) -> prerr_endline ("play: " ^ file ^ ": " ^ m); exit 1)
  | _ -> usage ()

let () = try main () with Ipc.Remote_error (service, m) ->
  prerr_endline (Printf.sprintf "play: %s: %s" service m); exit 1
