(* Euterpe's sources (doc/decisions/daw.md): audio files read where they
   are (a WAV is never copied: a gig's 1.4 GB stay on the disk once), their
   waveforms computed once in a pass and kept in ~/.euterpe, read
   back at the next opening. *)

type t = {
  path : string;
  name : string;
  info : Wav.info;
  peaks : Peaks.t;
  ic : In_channel.t;
  lock : Mutex.t;
  mutable same : bool;  (* two channels, every sample the same: played as one (mynos-dchy.74);
                           known once its waveform is made *)
}

(* the home of who runs this program (login's HOME); /home/user on a MyNOS
   of one user, from before *)
let home = match Sys.getenv_opt "HOME" with
  | Some h when h <> "" && h.[0] = '/' -> h
  | _ -> "/home/user"
let cache_dir = home ^ "/.euterpe"

(* (Int64: a file past 1 GB is past a 31-bit int) *)
let file_size path = try (Unix.LargeFile.stat path).Unix.LargeFile.st_size with Unix.Unix_error _ -> -1L
let mtime path = try int_of_float (Unix.stat path).Unix.st_mtime with Unix.Unix_error _ -> 0

(* a file's mark for the cache: its size, its time, and a digest of its
   first and last 64 KB (MyNOS's FAT says no times: 0; an edited file of
   the same size is told apart by its ends) *)
let mark path =
  let size = file_size path in
  let ends = try
      In_channel.with_open_bin path (fun ic ->
          let get off = In_channel.seek ic off;
            Option.value (In_channel.really_input_string ic (Int64.to_int (Int64.min 65536L (Int64.sub size off)))) ~default:"" in
          get 0L ^ get (Int64.max 0L (Int64.sub size 65536L)))
    with Sys_error _ | Invalid_argument _ -> "" in
  Printf.sprintf "%Ld.%d.%s" size (mtime path) (String.sub (Digest.to_hex (Digest.string ends)) 0 12)

(* the waveform's file: by the source's name and mark; beside the
   recording first (a hidden .peaks folder: it goes where the drive goes,
   as REAPER's .reapeaks, mynos-dchy.78), else in ~/.euterpe (read-only
   media, and the waveforms kept before) *)
let peaks_paths path =
  let name = Printf.sprintf "%s.%s.peaks" (Filename.basename path) (mark path) in
  [ Filename.concat (Filename.concat (Filename.dirname path) ".peaks") name; Filename.concat cache_dir name ]
let peaks_path path = List.nth (peaks_paths path) 1

(* [len] bytes from [off] (an Int64), fewer at the end *)
let read_at64 ic off len =
  In_channel.seek ic off;
  match In_channel.really_input_string ic len with
  | Some s -> s
  | None ->
    In_channel.seek ic off;
    let b = Bytes.create len in
    let got = In_channel.input ic b 0 len in
    let rec more got = if got >= len then got else match In_channel.input ic b got (len - got) with 0 -> got | k -> more (got + k) in
    Bytes.sub_string b 0 (more got)
let read_at ic off len = read_at64 ic (Int64.of_int off) len

(* where frame [f]'s bytes are *)
let frame_at info f = Int64.(add (of_int info.Wav.data_offset) (mul (of_int f) (of_int (Wav.bytes_per_frame info))))

(* [n] frames from [start]: interleaved floats and the channels; past the
   end, zeros *)
let read s start n =
  let ch = s.info.Wav.channels in
  let out = Array.make (n * ch) 0. in
  let a = max 0 start and b = min s.info.Wav.frames (start + n) in
  if b > a then begin
    let bpf = Wav.bytes_per_frame s.info in
    let bytes = Mutex.protect s.lock (fun () -> read_at64 s.ic (frame_at s.info a) ((b - a) * bpf)) in
    let got = String.length bytes / bpf in
    Wav.decode s.info bytes 0 got out ((a - start) * ch)
  end;
  (out, ch)

(* its two channels the same in [n] frames of [buf] (interleaved) *)
let same_in (buf : float array) n =
  let rec go f = f >= n || (Float.equal buf.(2 * f) buf.(2 * f + 1) && go (f + 1)) in go 0

(* [read] into a buffer of the calling domain's, given back each time:
   valid until that domain reads again (the mix, which uses each read at
   once: no array of a block's frames allocated a read, a gig's 14 tracks
   ran the major collector every 70 ms, mynos-dchy.77) *)
let dls_out = Domain.DLS.new_key (fun () -> ref [||])
let dls_bytes = Domain.DLS.new_key (fun () -> ref Bytes.empty)
let dls_mono = Domain.DLS.new_key (fun () -> ref [||])
let read_shared s start n =
  let ch = s.info.Wav.channels in
  let ob = Domain.DLS.get dls_out and bb = Domain.DLS.get dls_bytes in
  if Array.length !ob < n * ch then ob := Array.make (n * ch) 0. else Array.fill !ob 0 (n * ch) 0.;
  let out = !ob in
  let a = max 0 start and b = min s.info.Wav.frames (start + n) in
  if b > a then begin
    let bpf = Wav.bytes_per_frame s.info in
    let len = (b - a) * bpf in
    if Bytes.length !bb < len then bb := Bytes.create len;
    let got = Mutex.protect s.lock (fun () ->
        In_channel.seek s.ic (frame_at s.info a);
        let rec fill o = if o >= len then o else match In_channel.input s.ic !bb o (len - o) with 0 -> o | k -> fill (o + k) in
        fill 0) in
    Wav.decode s.info (Bytes.unsafe_to_string !bb) 0 (got / bpf) out ((a - start) * ch)
  end;
  (out, ch)

(* the mono source's frames: [read], and for two channels the same, the
   left alone *)
let read_play s start n =
  if not s.same then read s start n
  else let a, _ = read s start n in (Array.init n (fun f -> a.(2 * f)), 1)

(* the same into the domain's buffer (the mix's reader); two channels the
   same: read as they are, ch said 2 (the mix takes the left of each frame
   for a mono clip; the waveform's lanes are Euterpe's own) *)
let read_mix s start n =
  if not s.same then read_shared s start n
  else
    let a, _ = read_shared s start n in
    let m = Domain.DLS.get dls_mono in
    if Array.length !m < n then m := Array.make n 0.;
    for f = 0 to n - 1 do !m.(f) <- a.(2 * f) done;
    (!m, 1)

(* the waveform computed into [b]: the whole file read once, [progress]
   told the fraction done; whether its two channels are the same *)
let fill_peaks ic info b progress =
  let same = ref (info.Wav.channels = 2) in
  let chunk = 1 lsl 16 in
  let bpf = Wav.bytes_per_frame info in
  let buf = Array.make (chunk * info.Wav.channels) 0. in
  let rec go f =
    if f < info.Wav.frames then begin
      let n = min chunk (info.Wav.frames - f) in
      let bytes = read_at64 ic (frame_at info f) (n * bpf) in
      let n = String.length bytes / bpf in
      if n > 0 then begin
        Wav.decode info bytes 0 n buf 0;
        if !same then same := same_in buf n;
        Peaks.feed b buf 0 n;
        progress (float (f + n) /. float info.Wav.frames);
        go (f + n)
      end
    end in
  go 0;
  ignore (Peaks.finish b);
  !same

let compute_peaks ic info progress =
  let b = Peaks.builder ~channels:info.Wav.channels ~frames:info.Wav.frames in
  let same = fill_peaks ic info b progress in
  (Peaks.made b, same)

(* whether its two channels are the same, the file read (a waveform kept
   from before this was known) *)
let check_same ic info =
  info.Wav.channels = 2 &&
  let chunk = 1 lsl 16 and bpf = Wav.bytes_per_frame info in
  let buf = Array.make (chunk * 2) 0. in
  let rec go f =
    f >= info.Wav.frames ||
    (let n = min chunk (info.Wav.frames - f) in
     let bytes = read_at64 ic (frame_at info f) (n * bpf) in
     let n = String.length bytes / bpf in
     n = 0 || (Wav.decode info bytes 0 n buf 0; same_in buf n && go (f + n))) in
  go 0

(* the waveform kept: beside the recording if it can be written there,
   else in ~/.euterpe; its channels' sameness beside it *)
let keep_peaks path p same =
  let rec go = function
    | [] -> ()
    | pp :: rest ->
      (try
         let dir = Filename.dirname pp in
         (try Unix.mkdir dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
         Out_channel.with_open_bin pp (fun oc -> Peaks.save oc p);
         Out_channel.with_open_bin (pp ^ ".same") (fun oc -> output_string oc (if same then "1" else "0"))
       with Sys_error _ | Unix.Unix_error _ -> (try Sys.remove pp with Sys_error _ -> ()); go rest) in
  go (peaks_paths path)

(* a WAV file opened: its waveform from the cache, else computed and kept.
   [background] given: not waited for: the source at once (played, placed,
   its clip drawn as its waveform comes), the waveform made by the job
   given to it, on its own reading of the file (mynos-dchy.78) *)
let open_wav ?(progress = fun _ -> ()) ?background path =
  match In_channel.open_bin path with
  | exception Sys_error e -> Error e
  | ic ->
    let size = file_size path in
    match Wav.parse ~read:(read_at ic) ~size with
    | Error e -> In_channel.close ic; Error (Filename.basename path ^ ": " ^ e)
    | Ok info ->
      let found = List.find_map (fun pp ->
          match In_channel.with_open_bin pp Peaks.load with
          | Some p when p.Peaks.frames = info.Wav.frames && p.Peaks.channels = info.Wav.channels -> Some (pp, p)
          | _ -> None
          | exception Sys_error _ -> None) (peaks_paths path) in
      let pp, cached = match found with Some (pp, p) -> (pp, Some p) | None -> (peaks_path path, None) in
      (* (whether its channels are the same: kept beside the waveform, "1" or "0") *)
      let same_path = pp ^ ".same" in
      let keep_same v = try Out_channel.with_open_bin same_path (fun oc -> output_string oc (if v then "1" else "0")) with Sys_error _ -> () in
      let peaks, same = match cached with
        | Some p ->
          let same = match In_channel.with_open_bin same_path In_channel.input_all with
            | "1" -> true | "0" -> false
            | _ | exception Sys_error _ -> let v = check_same ic info in keep_same v; v in
          (p, same)
        | None when background = None ->
          let p, same = compute_peaks ic info progress in
          keep_peaks path p same;
          (p, same)
        | None -> (Peaks.made (Peaks.builder ~channels:info.Wav.channels ~frames:info.Wav.frames), false) in
      let s = { path; name = Filename.basename path; info; peaks; ic; lock = Mutex.create (); same } in
      (match background, cached with
       | Some run, None ->
         (* (the builder the source's waveform already is, filled) *)
         let b = Peaks.builder_of peaks in
         run (fun () ->
             match In_channel.open_bin path with
             | exception Sys_error _ -> ignore (Peaks.finish b)
             | ic2 ->
               Fun.protect ~finally:(fun () -> In_channel.close ic2) (fun () ->
                   let same = fill_peaks ic2 info b (fun _ -> ()) in
                   s.same <- same;
                   keep_peaks path s.peaks same))
       | _ -> ());
      Ok s

(* a FLAC file: decoded once into a WAV in the cache (16 or 24 bits, as
   its stream; 32: floats), then opened as one; [progress] told the
   fraction decoded, then the waveform's *)
let flac_cache path = Printf.sprintf "%s/%s.%s.wav" cache_dir (Filename.basename path) (mark path)

let open_flac ?(progress = fun _ -> ()) ?background path =
  let cached = flac_cache path in
  let decode () =
    (try Unix.mkdir cache_dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let tmp = cached ^ ".part" in
    let ic = In_channel.open_bin path and oc = Out_channel.open_bin tmp in
    let depth = ref Wav.Pcm16 and frames = ref 0 and total = ref 0 and info = ref None and rf64 = ref false in
    let header () = match !info with
      | Some i -> Wav.header ~rf64:!rf64 ~depth:!depth ~channels:i.Flac.channels ~rate:i.Flac.rate ~frames:!frames ()
      | None -> "" in
    Fun.protect ~finally:(fun () -> In_channel.close ic; Out_channel.close oc) (fun () ->
        let i = Flac.decode ~on_info:(fun i ->
            info := Some i; total := i.Flac.total;
            depth := (if i.Flac.bps <= 16 then Wav.Pcm16 else if i.Flac.bps <= 24 then Wav.Pcm24 else Wav.Float32);
            (* (its length not said, or past 4 GB: RF64 from the start, the
               header the same size at the end) *)
            rf64 := i.Flac.total = 0 || Int64.(compare (mul (of_int i.Flac.total) (of_int (i.Flac.channels * 4))) 0xFFFFFF00L) > 0;
            output_string oc (header ()))
            (fun b o l -> In_channel.input ic b o l)
            (fun chans n ->
               let i = Option.get !info in
               let nch = i.Flac.channels in
               let b = Buffer.create (n * nch * 3) in
               (match !depth with
                | Wav.Pcm16 -> let sh = 16 - i.Flac.bps in
                  for k = 0 to n - 1 do for c = 0 to nch - 1 do Buffer.add_uint16_le b ((chans.(c).(k) lsl sh) land 0xFFFF) done done
                | Wav.Pcm24 -> let sh = 24 - i.Flac.bps in
                  for k = 0 to n - 1 do for c = 0 to nch - 1 do
                      let v = (chans.(c).(k) lsl sh) land 0xFFFFFF in
                      Buffer.add_uint8 b (v land 0xFF); Buffer.add_uint8 b ((v lsr 8) land 0xFF); Buffer.add_uint8 b (v lsr 16)
                    done done
                | Wav.Float32 ->
                  for k = 0 to n - 1 do for c = 0 to nch - 1 do
                      Buffer.add_int32_le b (Int32.bits_of_float (float chans.(c).(k) /. 2147483648.))
                    done done);
               Out_channel.output_string oc (Buffer.contents b);
               frames := !frames + n;
               if !total > 0 then progress (0.5 *. float !frames /. float !total)) in
        ignore i;
        (* the header again, with the frames counted *)
        Out_channel.seek oc 0L;
        output_string oc (header ()));
    Sys.rename tmp cached in
  match (if Sys.file_exists cached then Ok () else (try decode (); Ok () with Flac.Bad e -> Error (Filename.basename path ^ ": " ^ e) | Sys_error e -> Error e)) with
  | Error e -> Error e
  | Ok () ->
    match open_wav ?background ~progress:(fun f -> progress (0.5 +. 0.5 *. f)) cached with
    | Ok s -> Ok { s with name = Filename.basename path }
    | Error e -> Error e

(* ---- the compressed ones mediad reads (MP3, Ogg, Opus, AAC): through its
   webaudio/1 as it is (decodeAudioData's "decode": the whole file, every
   channel as floats, resampled to [rate]: 256 MB of samples at most),
   into a float WAV in the cache ---- *)
let webaudio op nums blobs =
  let ch = Mynos.connect (Mynos.lookup "media") in
  Fun.protect ~finally:(fun () -> Mynos.free_channel ch) (fun () ->
      let w = Wire.writer () in
      Wire.write w Wire.string "webaudio/1";
      Wire.write w Wire.int 0;
      Wire.write w Wire.string op;
      Wire.write w Wire.int 1;
      Wire.write w Wire.int (List.length nums);
      List.iter (Wire.write w Wire.float) nums;
      Wire.write w Wire.int (List.length blobs);
      List.iter (Wire.write w Wire.string) blobs;
      Mynos.send ch (Wire.contents w);
      let r = Wire.reader (Mynos.recv ~timeout:600. ch) in
      if Wire.read r Wire.int <> 0 then failwith (Wire.read r Wire.string);
      let nn = Wire.read r Wire.int in
      let nums = List.init nn (fun _ -> Wire.read r Wire.float) in
      let nb = Wire.read r Wire.int in
      (nums, List.init nb (fun _ -> Wire.read r Wire.string)))

let compressed = [ ".mp3"; ".ogg"; ".oga"; ".opus"; ".m4a"; ".aac" ]
let is_compressed path = List.exists (Filename.check_suffix (String.lowercase_ascii path)) compressed

let open_decoded ?(progress = fun _ -> ()) ?background ~rate path =
  let cached = Printf.sprintf "%s/%s.%s.%d.wav" cache_dir (Filename.basename path) (mark path) rate in
  let decode () =
    (try Unix.mkdir cache_dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let data = In_channel.with_open_bin path In_channel.input_all in
    progress 0.05;
    let id = match webaudio "decode" [ float rate ] [ data ] with (n :: _, _) -> n | _ -> failwith "no buffer" in
    Fun.protect ~finally:(fun () -> try ignore (webaudio "buffer.free" [ id ] []) with _ -> ()) (fun () ->
        let channels, frames, brate = match webaudio "buffer.info" [ id ] [] with
          | (c :: l :: r :: _, _) -> (int_of_float c, int_of_float l, int_of_float r)
          | _ -> failwith "no buffer's info" in
        let tmp = cached ^ ".part" in
        let oc = Out_channel.open_bin tmp in
        Fun.protect ~finally:(fun () -> Out_channel.close oc) (fun () ->
            output_string oc (Wav.header ~depth:Wav.Float32 ~channels ~rate:brate ~frames ());
            let chunk = 1 lsl 16 in
            let f = ref 0 in
            while !f < frames do
              let n = min chunk (frames - !f) in
              (* each channel's Float32 samples, interleaved into the file's *)
              let chans = Array.init channels (fun c ->
                  match webaudio "buffer.read" [ id; float c; float !f; float n ] [] with
                  | (_, b :: _) -> b | _ -> failwith "no samples") in
              let b = Bytes.create (n * channels * 4) in
              for k = 0 to n - 1 do
                for c = 0 to channels - 1 do
                  Bytes.blit_string chans.(c) (4 * k) b (4 * (k * channels + c)) 4
                done
              done;
              Out_channel.output_bytes oc b;
              f := !f + n;
              progress (0.05 +. 0.45 *. float !f /. float (max 1 frames))
            done);
        Sys.rename tmp cached) in
  match (if Sys.file_exists cached then Ok () else (try decode (); Ok () with Failure e | Sys_error e -> Error (Filename.basename path ^ ": " ^ e)
                                                                     | Mynos.Error _ -> Error "no media service (mediad)")) with
  | Error e -> Error e
  | Ok () ->
    match open_wav ?background ~progress:(fun f -> progress (0.5 +. 0.5 *. f)) cached with
    | Ok s -> Ok { s with name = Filename.basename path }
    | Error e -> Error e

(* a source at another rate than [rate] resampled into the cache once (a
   float WAV at [rate]), then opened as one (mynos-dchy.12); [progress]
   told the fraction resampled, then the waveform's *)
let resampled ?(progress = fun _ -> ()) ?background (s : t) rate =
  let from_rate = s.info.Wav.rate and ch = s.info.Wav.channels and frames = s.info.Wav.frames in
  let cached = Printf.sprintf "%s/%s.%s.r%d.wav" cache_dir (Filename.basename s.path) (mark s.path) rate in
  let make () =
    (try Unix.mkdir cache_dir 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let r = Resample.make ~from_rate ~to_rate:rate in
    let total = Resample.frames_out ~from_rate ~to_rate:rate frames in
    let tmp = cached ^ ".part" in
    let oc = Out_channel.open_bin tmp in
    Fun.protect ~finally:(fun () -> Out_channel.close oc) (fun () ->
        output_string oc (Wav.header ~rf64:Int64.(compare (mul (of_int total) (of_int (ch * 4))) 0xFFFF0000L > 0) ~depth:Wav.Float32 ~channels:ch ~rate ~frames:total ());
        let block = 8192 in
        let o = ref 0 in
        while !o < total do
          let n = min block (total - !o) in
          let a, k = Resample.needs r !o n in
          let inp, _ = read s a k in
          let out = Resample.run r ~ch ~inp ~in_start:a !o n in
          let b = Bytes.create (n * ch * 4) in
          Array.iteri (fun i v -> Bytes.set_int32_le b (4 * i) (Int32.bits_of_float v)) out;
          Out_channel.output_bytes oc b;
          o := !o + n;
          progress (0.6 *. float !o /. float (max 1 total))
        done);
    Sys.rename tmp cached in
  match (if Sys.file_exists cached then Ok () else (try make (); Ok () with Sys_error e -> Error (s.name ^ ": " ^ e))) with
  | Error e -> Error e
  | Ok () ->
    match open_wav ?background ~progress:(fun f -> progress (0.6 +. 0.4 *. f)) cached with
    | Ok r -> Ok { r with name = s.name }
    | Error e -> Error e

(* a file by its kind; the compressed ones decoded at [rate], the others
   resampled to it when at another (no [rate]: as they are) *)
let open_file ?progress ?background ?rate path =
  let opened =
    if Filename.check_suffix (String.lowercase_ascii path) ".flac" then open_flac ?progress ?background path
    else if is_compressed path then open_decoded ?progress ?background ~rate:(Option.value rate ~default:48000) path
    else
      (* (at another rate: resampled first, its own waveform then; this one's not wanted) *)
      let other = match rate with
        | Some r -> (match In_channel.with_open_bin path (fun ic -> Wav.parse ~read:(read_at ic) ~size:(file_size path)) with
            | Ok i -> i.Wav.rate <> r | Error _ -> false | exception Sys_error _ -> false)
        | None -> false in
      open_wav ?progress ?background:(if other then Some (fun _ -> ()) else background) path in
  match opened, rate with
  | Ok s, Some r when s.info.Wav.rate <> r -> resampled ?progress ?background s r
  | o, _ -> o

