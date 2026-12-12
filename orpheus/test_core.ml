(* Orpheus's core, checked on the host (make test) *)
let failures = ref 0
let check name got want =
  if got <> want then begin incr failures; Printf.printf "FAIL %s\n" name end

let () =
  check "is_media mp3" (Core.is_media "Song.MP3") true;
  check "is_media txt" (Core.is_media "notes.txt") false;
  check "media_of" (Core.media_of [ ("10 b.mp3", false); ("2 a.ogg", false); ("x.txt", false); ("d.mp3", true); ("1 c.flac", false) ])
    [ "1 c.flac"; "2 a.ogg"; "10 b.mp3" ];
  check "natural zeros" (Core.natural_compare "track 02.mp3" "track 10.mp3" < 0) true;
  check "natural case" (Core.natural_compare "B.mp3" "a.mp3" > 0) true;
  check "time none" (Core.time_text None) "--:--";
  check "time m:ss" (Core.time_text (Some 83.9)) "1:23";
  check "time h" (Core.time_text (Some 3725.)) "1:02:05";
  check "fit wide" (Core.fit ~w:1920 ~h:1080 ~bw:640 ~bh:480) (0, 60, 640, 360);
  check "fit tall" (Core.fit ~w:480 ~h:640 ~bw:640 ~bh:480) (140, 0, 360, 480);
  check "fit none" (Core.fit ~w:0 ~h:0 ~bw:640 ~bh:480) (0, 0, 0, 0);
  check "volume" (Core.volume_step 95 10, Core.volume_step 5 (-10)) (100, 0);
  check "neighbour" (Core.neighbour [ "a"; "b"; "c" ] "c" 1, Core.neighbour [ "a"; "b"; "c" ] "a" (-1)) (Some "a", Some "c");
  check "is_playlist" (Core.is_playlist "Mix.M3U8", Core.is_playlist "a.mp3") (true, false);
  check "m3u" (Core.parse_m3u ~dir:"/home/user/Music"
                 "\xEF\xBB\xBF#EXTM3U\r\n#EXTINF:123,Orfeo - Che faro\r\nOrfeo\\01 che faro.mp3\r\n\r\n# a comment\n/home/user/b.ogg\nhttp://radio.example/stream\n#EXTINF:5,\nc.flac\n")
    [ ("/home/user/Music/Orfeo/01 che faro.mp3", Some "Orfeo - Che faro"); ("/home/user/b.ogg", None); ("/home/user/Music/c.flac", None) ];
  check "step" (Core.step [ "a"; "b" ] "b" 1, Core.step [ "a"; "b" ] "b" (-1), Core.step [ "a" ] "z" 1) (None, Some "a", None);
  if !failures = 0 then print_endline "orpheus: all checks passed" else exit 1
