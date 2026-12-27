(* Euterpe's FLAC decoder against the reference encoder's files (flac -0,
   -8, -l 32, -b 192, -m): every sample as its WAV's *)
let failures = ref 0
let check name ok = if not ok then begin incr failures; Printf.printf "FAIL %s\n%!" name end

let read_file f = In_channel.with_open_bin f In_channel.input_all

let () =
  let dir = Sys.argv.(1) in
  let files = Sys.readdir dir |> Array.to_list |> List.filter (fun f -> Filename.check_suffix f ".flac") |> List.sort compare in
  List.iter (fun f ->
      let base = List.hd (String.split_on_char '-' (Filename.remove_extension f)) in
      let wav = read_file (Filename.concat dir (base ^ ".wav")) in
      match Wav.parse ~read:(fun o l -> String.sub wav o (min l (String.length wav - o))) ~size:(Int64.of_int (String.length wav)) with
      | Error e -> check (f ^ ": its wav " ^ e) false
      | Ok wi ->
        let want = Array.make (wi.Wav.frames * wi.Wav.channels) 0. in
        Wav.decode wi wav wi.Wav.data_offset wi.Wav.frames want 0;
        let ic = open_in_bin (Filename.concat dir f) in
        let got = Array.make (wi.Wav.frames * wi.Wav.channels) nan in
        let at = ref 0 and bps = ref 0 in
        (match Flac.decode ~on_info:(fun i -> bps := i.Flac.bps) (fun b o l -> input ic b o l) (fun chans n ->
             let scale = 2. ** float (!bps - 1) in
             for k = 0 to n - 1 do
               for c = 0 to wi.Wav.channels - 1 do
                 if (!at + k) * wi.Wav.channels + c < Array.length got then
                   got.((!at + k) * wi.Wav.channels + c) <- float chans.(c).(k) /. scale
               done
             done;
             at := !at + n) with
         | info ->
           close_in ic;
           let same = ref 0 in
           Array.iteri (fun i v -> if v = got.(i) then incr same) want;
           check (Printf.sprintf "%s: %d channels, %d bits, %d Hz, %d frames; %d of %d samples the WAV's"
                    f info.Flac.channels info.Flac.bps info.Flac.rate !at !same (Array.length want))
             (!at = wi.Wav.frames && !same = Array.length want && info.Flac.rate = wi.Wav.rate)
         | exception Flac.Bad e -> close_in ic; check (f ^ ": " ^ e) false))
    files;
  Printf.printf "flac: %d files, %s\n" (List.length files) (if !failures = 0 then "all decoded exactly" else Printf.sprintf "%d failed" !failures);
  if !failures > 0 then exit 1
