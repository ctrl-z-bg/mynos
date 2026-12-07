(* record: the microphone into a WAV file (mynos-o7p), through soundd.

     record FILE.wav [SECONDS]      until SECONDS have passed, or Ctrl-C
     record -r HZ FILE.wav [SECONDS]   at that rate (44100 by default)
     record -i                      the microphone, and who records now

   The file's sizes are written again as it goes (every second), so that
   one interrupted plays as far as it got. *)

let usage () =
  prerr_endline "usage: record [-r HZ] FILE.wav [SECONDS] | record -i";
  exit 2

let fail fmt = Printf.ksprintf (fun m -> prerr_endline ("record: " ^ m); exit 1) fmt

let sound () = try Sound.connect () with Mynos.Error _ -> fail "no sound service (soundd: no sound card)"

(* a WAV file's header: stereo, 16-bit, [bytes] of samples *)
let header rate bytes =
  let b = Bytes.create 44 in
  let u16 i v = Bytes.set_uint16_le b i v and u32 i v = Bytes.set_int32_le b i (Int32.of_int v) in
  Bytes.blit_string "RIFF" 0 b 0 4; u32 4 (36 + bytes);
  Bytes.blit_string "WAVEfmt " 0 b 8 8; u32 16 16;
  u16 20 1; u16 22 2; u32 24 rate; u32 28 (rate * 4); u16 32 4; u16 34 16;
  Bytes.blit_string "data" 0 b 36 4; u32 40 bytes;
  Bytes.to_string b

let record rate file seconds =
  let st = try Sound.record ~sound:(sound ()) rate with Ipc.Remote_error (_, m) -> fail "%s" m in
  let oc = try open_out_bin file with Sys_error m -> Sound.stop st; fail "%s" m in
  let total = Option.map (fun s -> int_of_float (s *. float rate)) seconds in
  output_string oc (header rate 0);
  Printf.printf "record: recording into %s (%d Hz, stereo)%s\n%!" file rate
    (if total = None then "; Ctrl-C ends it" else "");
  let rec go frames lost =
    let want = match total with Some t -> min (t - frames) rate | None -> rate in
    if want <= 0 then (frames, lost)
    else begin
      let data, more = Sound.read st want in
      output_string oc data;
      let frames = frames + String.length data / 4 in
      seek_out oc 0;
      output_string oc (header rate (4 * frames));
      seek_out oc (44 + 4 * frames);
      flush oc;
      go frames (lost + more)
    end in
  match go 0 0 with
  | frames, lost ->
    Sound.stop st;
    close_out oc;
    Printf.printf "record: %.1f s in %s%s\n" (float frames /. float rate) file
      (if lost = 0 then "" else Printf.sprintf " (%d frames lost, not read in time)" lost)
  | exception Sys_error m -> Sound.stop st; fail "%s" m
  | exception Ipc.Remote_error (_, m) -> fail "%s" m

let () =
  let seconds s = match float_of_string_opt s with Some v when v > 0. -> Some v | _ -> usage () in
  let rate s = match int_of_string_opt s with Some v -> v | None -> usage () in
  match List.tl (Array.to_list Sys.argv) with
  | [ "-i" ] ->
    let hz, channels, who = Sound.input ~sound:(sound ()) () in
    if channels = 0 then print_endline "no microphone"
    else Printf.printf "a microphone, %d Hz, %d channels; %s\n" hz channels
        (if who = 0 then "nobody records" else Printf.sprintf "process %d records" who)
  | [ "-r"; r; file ] -> record (rate r) file None
  | [ "-r"; r; file; s ] -> record (rate r) file (seconds s)
  | [ file ] when file <> "" && file.[0] <> '-' -> record 44100 file None
  | [ file; s ] when file <> "" && file.[0] <> '-' -> record 44100 file (seconds s)
  | _ -> usage ()
