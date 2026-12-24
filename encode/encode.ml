(* encode: a WAV file into an MP3 file, through mediad (LAME; mynos-103v).

     encode [-q 0..9 | -b KBIT/S] [-t NAME=VALUE]... [-c PICTURE] IN.wav OUT.mp3

   -q: a variable bit rate, of a quality from 0 (the best) to 9 (2 by
   default); -b: a constant one. Tags: title, artist, album, album_artist,
   track, date, genre, composer, comment; -c: the cover. *)

let usage () =
  prerr_endline "usage: encode [-q 0..9 | -b KBIT/S] [-t NAME=VALUE]... [-c PICTURE] IN.wav OUT.mp3";
  exit 2

let fail fmt = Printf.ksprintf (fun m -> prerr_endline ("encode: " ^ m); exit 1) fmt

let read_file f =
  try In_channel.with_open_bin f In_channel.input_all with Sys_error m -> fail "%s" m

(* a WAV file's format and its samples' bytes: [ic] at their start *)
let header ic file =
  let u16 () = let b = really_input_string ic 2 in String.get_uint16_le b 0 in
  let u32 () = let b = really_input_string ic 4 in
    (* (unsigned; an i386's int holds 2^30 - 1 at most) *)
    let v = Int64.logand (Int64.of_int32 (String.get_int32_le b 0)) 0xFFFFFFFFL in
    Int64.to_int (min v (Int64.of_int (max_int / 2))) in
  let rec chunks format =
    let id = really_input_string ic 4 in
    let size = u32 () in
    if id = "data" then
      match format with
      | None -> fail "%s: no format before its samples" file
      | Some f -> f, min size (in_channel_length ic - pos_in ic)
    else begin
      let next = pos_in ic + size + (size land 1) in
      let format =
        if id <> "fmt " then format
        else begin
          let kind = u16 () in
          let channels = u16 () in
          let rate = u32 () in
          ignore (u32 ()); ignore (u16 ());
          let bits = u16 () in
          (* (WAVE_FORMAT_EXTENSIBLE: the kind after 8 bytes more) *)
          let kind = if kind = 0xFFFE && size >= 26 then (ignore (really_input_string ic 8); u16 ()) else kind in
          Some (kind, channels, rate, bits)
        end in
      seek_in ic next;
      chunks format
    end in
  try
    let riff = really_input_string ic 4 in
    ignore (u32 ());
    if riff <> "RIFF" || really_input_string ic 4 <> "WAVE" then fail "%s: not a WAV file" file;
    chunks None
  with End_of_file -> fail "%s: not a whole WAV file" file

(* samples of [bits] (integers) as floats, for what 16 bits do not hold *)
let floats bits s =
  let w = bits / 8 in
  let n = String.length s / w in
  let b = Bytes.create (4 * n) in
  for i = 0 to n - 1 do
    let v =
      if w = 3 then
        float (String.get_uint8 s (3 * i) lor (String.get_uint8 s (3 * i + 1) lsl 8)
               lor (String.get_int8 s (3 * i + 2) lsl 16)) /. 8388608.
      else Int32.to_float (String.get_int32_le s (4 * i)) /. 2147483648. in
    Bytes.set_int32_le b (4 * i) (Int32.bits_of_float v)
  done;
  Bytes.unsafe_to_string b

let run quality tags input output =
  let ic = try open_in_bin input with Sys_error m -> fail "%s" m in
  let (kind, channels, rate, bits), size = header ic input in
  let sample, convert = match kind, bits with
    | 1, 16 -> Media.S16, Fun.id
    | 1, (24 | 32) -> Media.F32, floats bits
    | 3, 32 -> Media.F32, Fun.id
    | _ -> fail "%s: %d-bit samples of kind %d: 16, 24 and 32-bit integers, 32-bit floats only"
             input bits kind in
  if channels < 1 || channels > 2 then fail "%s: %d channels: 1 or 2 only" input channels;
  let frame = channels * bits / 8 in
  let size = size / frame * frame in
  let media = try Media.connect () with Mynos.Error _ -> fail "no media service (mediad)" in
  (* (beside it until it is whole: a file already there is kept if this fails) *)
  let part = output ^ ".part" in
  let oc = try open_out_bin part with Sys_error m -> fail "%s" m in
  let t0 = Mynos.uptime () in
  let gave_up m =
    (* (mediad's reasons begin so too) *)
    let m = if String.starts_with ~prefix:"encode: " m then String.sub m 8 (String.length m - 8) else m in
    close_out_noerr oc; (try Sys.remove part with Sys_error _ -> ()); fail "%s" m in
  try
    let e = Media.encoder ~media ~tags ~quality ~sample ~rate ~channels oc in
    let piece = 32768 * frame in
    let rec go left =
      if left > 0 then begin
        let n = min piece left in
        Media.encode e (convert (really_input_string ic n));
        go (left - n)
      end in
    go size;
    Media.encoder_end e;
    let bytes = out_channel_length oc in
    close_out oc;
    Sys.rename part output;
    let seconds = float (size / frame) /. float rate and took = Mynos.uptime () -. t0 in
    Printf.printf "encode: %s: %.1f s, %d bytes, %.0f kbit/s, in %.1f s (%.0f times as fast as it plays)\n"
      output seconds bytes (if seconds > 0. then float (bytes * 8) /. seconds /. 1000. else 0.)
      took (seconds /. Float.max took 0.001)
  with
  | Ipc.Remote_error (_, m) | Sys_error m -> gave_up m
  | End_of_file -> gave_up (input ^ ": it ends early")

let () =
  let rec go quality tags = function
    | "-q" :: q :: rest ->
      (match int_of_string_opt q with
       | Some q when q >= 0 && q <= 9 -> go (Media.Variable q) tags rest
       | _ -> usage ())
    | "-b" :: b :: rest ->
      (match int_of_string_opt b with
       | Some b when b > 0 -> go (Media.Constant b) tags rest
       | _ -> usage ())
    | "-t" :: t :: rest ->
      (match String.index_opt t '=' with
       | Some i -> go quality ((String.sub t 0 i, String.sub t (i + 1) (String.length t - i - 1)) :: tags) rest
       | None -> usage ())
    | "-c" :: f :: rest -> go quality (("cover", read_file f) :: tags) rest
    | [ input; output ] when input <> "" && input.[0] <> '-' && output <> "" && output.[0] <> '-' ->
      if input = output then fail "the same file twice";
      run quality (List.rev tags) input output
    | _ -> usage () in
  go (Media.Variable 2) [] (List.tl (Array.to_list Sys.argv))
