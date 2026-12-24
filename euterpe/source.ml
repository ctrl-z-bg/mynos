(* Euterpe's sources (doc/decisions/daw.md): audio files read where they
   are (a WAV is never copied: a gig's 1.4 GB stay on the disk once), their
   waveforms computed once in a pass and kept in /home/user/.euterpe, read
   back at the next opening. *)

type t = {
  path : string;
  name : string;
  info : Wav.info;
  peaks : Peaks.t;
  ic : In_channel.t;
  lock : Mutex.t;
}

let cache_dir = "/home/user/.euterpe"

let file_size path = try (Unix.stat path).Unix.st_size with Unix.Unix_error _ -> -1
let mtime path = try int_of_float (Unix.stat path).Unix.st_mtime with Unix.Unix_error _ -> 0

(* the waveform's file: by the source's name, size and time *)
let peaks_path path =
  Printf.sprintf "%s/%s.%d.%d.peaks" cache_dir (Filename.basename path) (file_size path) (mtime path)

let read_at ic off len =
  In_channel.seek ic (Int64.of_int off);
  match In_channel.really_input_string ic len with
  | Some s -> s
  | None -> (In_channel.seek ic (Int64.of_int off); In_channel.input_all ic |> fun s -> if String.length s > len then String.sub s 0 len else s)

(* [n] frames from [start]: interleaved floats and the channels; past the
   end, zeros *)
let read s start n =
  let ch = s.info.Wav.channels in
  let out = Array.make (n * ch) 0. in
  let a = max 0 start and b = min s.info.Wav.frames (start + n) in
  if b > a then begin
    let bpf = Wav.bytes_per_frame s.info in
    let bytes = Mutex.protect s.lock (fun () -> read_at s.ic (s.info.Wav.data_offset + a * bpf) ((b - a) * bpf)) in
    let got = String.length bytes / bpf in
    Wav.decode s.info bytes 0 got out ((a - start) * ch)
  end;
  (out, ch)

(* the waveform computed: the whole file read once, [progress] told the
   fraction done *)
let compute_peaks ic info progress =
  let b = Peaks.builder ~channels:info.Wav.channels ~frames:info.Wav.frames in
  let chunk = 1 lsl 16 in
  let bpf = Wav.bytes_per_frame info in
  let buf = Array.make (chunk * info.Wav.channels) 0. in
  let rec go f =
    if f < info.Wav.frames then begin
      let n = min chunk (info.Wav.frames - f) in
      let bytes = read_at ic (info.Wav.data_offset + f * bpf) (n * bpf) in
      let n = String.length bytes / bpf in
      if n > 0 then begin
        Wav.decode info bytes 0 n buf 0;
        Peaks.feed b buf 0 n;
        progress (float (f + n) /. float info.Wav.frames);
        go (f + n)
      end
    end in
  go 0;
  Peaks.finish b

(* a WAV file opened: its waveform from the cache, else computed and kept *)
let open_wav ?(progress = fun _ -> ()) path =
  match In_channel.open_bin path with
  | exception Sys_error e -> Error e
  | ic ->
    let size = file_size path in
    match Wav.parse ~read:(read_at ic) ~size with
    | Error e -> In_channel.close ic; Error (Filename.basename path ^ ": " ^ e)
    | Ok info ->
      let pp = peaks_path path in
      let cached = match In_channel.with_open_bin pp In_channel.input_all with
        | s -> (match Peaks.of_string s with
            | Some p when p.Peaks.frames = info.Wav.frames && p.Peaks.channels = info.Wav.channels -> Some p
            | _ -> None)
        | exception Sys_error _ -> None in
      let peaks = match cached with
        | Some p -> p
        | None ->
          let p = compute_peaks ic info progress in
          (try
             (try Unix.mkdir cache_dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
             Out_channel.with_open_bin pp (fun oc -> output_string oc (Peaks.to_string p))
           with Sys_error _ | Unix.Unix_error _ -> ());
          p in
      Ok { path; name = Filename.basename path; info; peaks; ic; lock = Mutex.create () }
