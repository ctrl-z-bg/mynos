(* Sound over typed IPC: see sound.mli. The service is soundd
   (services/sound/soundd.c), which follows the case numbers below. *)

type _ request =
  | Info : (int * int) request
  | Open : int request
  | Write : int * string -> unit request
  | Close : int -> unit request
  | Stop : int -> unit request
  | Tone : int * int -> unit request
  | Volume : int -> int request
  | Open_at : int -> int request
  | Stream_volume : int * int -> int request
  | Position : int -> (int * int) request
  | Output : (int * int) request
  | Open_shared : int * int -> int request
  | Wait : int * int -> unit request
  | Pause : int * bool -> unit request
  | Input : (int * int * int) request
  | Record : int -> int request
  | Read : int * int -> (string * int) request
  | Source : int * int * int -> int request
  | Wanted : int * int -> int request
  | Withdraw : int -> unit request
  | Input_volume : int -> int request
  | Sink : int -> int request
  | Pass : string request
  | Open_pass : string * int -> int request
  | Pass_over : string -> unit request
  | Duplex : int -> (int * int * int) request
  | Devices : ((string * int) list * string * string) request
  | Prefer : string * string -> unit request
  | Card : (string * string * (int * int * bool) list) request

let stream_f = Wire.(field "stream" int)
let info_codec = Wire.(pair (field "rate" int) (field "channels" int))
let write_args = Wire.(pair stream_f (field "samples" string))
let tone_args = Wire.(pair (field "hz" int) (field "ms" int))
let level_f = Wire.(field "level" int)
let rate_f = Wire.(field "rate" int)
let stream_volume_args = Wire.(pair stream_f level_f)
let position_codec = Wire.(pair (field "played" int) (field "queued" int))
let open_shared_args = Wire.(pair rate_f (field "frames" int))
let wait_args = Wire.(pair stream_f (field "frames" int))
let pause_args = Wire.(pair stream_f (field "paused" int))
let input_codec = Wire.(triple (field "rate" int) (field "channels" int) (field "recorder" int))
let devices_codec =
  Wire.(triple (field "devices" (list (pair (field "name" string) (field "does" int))))
          (field "input" string) (field "output" string))
let prefer_args = Wire.(pair (field "input" string) (field "output" string))
let card_codec =
  Wire.(triple (field "name" string) (field "what" string)
          (field "codecs" (list (triple (field "vendor" int) (field "device" int) (field "driven" bool)))))
let read_codec = Wire.(pair (field "samples" string) (field "lost" int))
let source_args = Wire.(triple (field "rate" int) (field "channels" int) (field "frames" int))
let source_f = Wire.(field "source" int)
let pass_f = Wire.(field "pass" string)
let open_pass_args = Wire.(pair pass_f rate_f)
let wanted_args = Wire.(pair source_f (field "known" int))
let period_f = Wire.(field "period" int)
let duplex_codec = Wire.(triple stream_f rate_f (field "round_trip" int))

module Protocol = struct
  let id = "sound/1"
  let summary =
    "Sound (soundd, in C): streams of samples mixed and played by a virtio sound card, \
     a Sound Blaster 16 (or HDMI, on a Raspberry Pi 4), tones, the volume; recording from \
     a virtio card's microphone."
  let requests = Ipc.[
      request ~safe:true 0 "info"
        "A stream's from open: samples a second, and channels (16-bit signed samples, \
         little-endian)."
        Wire.unit info_codec;
      request 1 "open" "A stream of samples at 22050 Hz, mixed with the others: its number."
        Wire.unit Wire.int;
      request 2 "write"
        "Samples for a stream: stereo pairs of 16-bit signed little-endian samples at the \
         stream's rate. Waits while the stream holds more than a second."
        write_args Wire.unit;
      request 3 "close" "The stream ends when what it holds has played. Waits until then."
        stream_f Wire.unit;
      request 4 "stop"
        "The stream ends at once. A duplex stream that ended by itself: the error says why."
        stream_f Wire.unit;
      request 5 "tone" "A tone (a square wave), mixed with the rest." tone_args Wire.unit;
      request 6 "volume" "The volume, 0 to 100 (-1: unchanged): the one in use."
        level_f Wire.int;
      request 7 "open_at"
        "A stream of samples at this rate (8000 to 96000 Hz), resampled to the card's: its \
         number."
        rate_f Wire.int;
      request 8 "stream_volume"
        "A stream's own volume, 0 to 100 (-1: unchanged), before the mix's: the one in use."
        stream_volume_args Wire.int;
      request 9 "position"
        "The stream's frames that the card has played (the clock of what it plays), and \
         those it holds, not played yet."
        stream_f position_codec;
      request ~safe:true 10 "output" "The card's rate and channels." Wire.unit info_codec;
      request 11 "open_shared"
        "A stream whose samples come through a ring shared with the program (mynos_sound.h): \
         the same connection then carries a shared message, a 64-byte header and that many \
         frames. Its number."
        open_shared_args Wire.int;
      request 12 "wait" "A shared stream: waits until its ring holds that many frames or fewer."
        wait_args Wire.unit;
      request 13 "pause"
        "A stream paused (1) is not mixed and its position stays, until it plays again (0)."
        pause_args Wire.unit;
      request ~safe:true 14 "input"
        "The microphone: the card's rate and channels (0 and 0: none), and the process that \
         records now (0: none)."
        Wire.unit input_codec;
      request 15 "record"
        "Records from the microphone at this rate (8000 to 96000 Hz), one program at a time: \
         the recording's number. stop ends it."
        rate_f Wire.int;
      request 16 "read"
        "A recording's next frames (a second's at most; stereo, 16-bit): waits for them. And \
         how many were lost before them: the last two seconds are kept."
        wait_args read_codec;
      request 17 "source"
        "A microphone that the caller, one of init's services, drives (uaudiod: a USB one): its \
         rate and channels. The same connection then carries a ring as open_shared's (stereo \
         frames at that rate, a power of 2 of them), that the caller fills while its header's \
         wanted is 1. Its number."
        source_args Wire.int;
      request 18 "wanted"
        "Waits until whether the source's frames are wanted is no longer as known: 1 or 0."
        wanted_args Wire.int;
      request 19 "withdraw"
        "The source (or sink) is no more (unplugged): a recording that hears it ends with an \
         error; the sound goes back to the card."
        source_f Wire.unit;
      request 20 "input_volume"
        "The microphone's level, 0 to 100 (-1: unchanged): the one in use. A USB microphone's \
         driver makes it the device's own volume; a card's microphone is scaled (75: as it hears)."
        level_f Wire.int;
      request 21 "sink"
        "An output that the caller, one of init's services, drives (uaudiod: a USB speaker or \
         headset). The same connection then carries a ring as open_shared's (stereo frames at \
         the card's rate, a power of 2 of them, 4096 or more) that soundd fills with the mix and \
         the caller empties at its device's pace; the last offered plays, the card is silent \
         meanwhile. Its number."
        Wire.(field "frames" int) Wire.int;
      request 22 "pass"
        "A pass, for a service that plays on the caller's behalf (mediad): who first shows it opens \
         streams with it, one at a time. It ends with the caller, or by pass_over."
        Wire.unit Wire.string;
      request 23 "open_pass"
        "open_at's, for who has another program's pass: its number. The stream opened with it before, \
         if there still, ends at once."
        open_pass_args Wire.int;
      request 24 "pass_over" "The pass is no more, nor its stream." pass_f Wire.unit;
      request 25 "duplex"
        "A low-latency stream both ways on the card's clock (sound.md's 9), one program at a \
         time, no recording meanwhile: periods of that many frames (64 to 1024, a power of 2). \
         The same connection then carries the shared rings (mynos_sound.h's duplex header, then \
         16 input and 16 output periods, stereo float32), and stays: soundd sends a word on it \
         for each input period. stop ends it."
        period_f duplex_codec;
      request ~safe:true 26 "devices"
        "The devices: the card, then each USB device (its microphone and speaker under one \
         name), each with what it does (1 plays, 2 records, 4 the output now, 8 the input \
         now); then the input and the output preferred (\"\": the last offered)."
        Wire.unit devices_codec;
      request 27 "prefer"
        "The input and the output preferred, by name (devices's; \"\": the last offered, as \
         before; one not there: the same): the output followed at once, the input from the \
         next recording or duplex stream."
        prefer_args Wire.unit;
      request ~safe:true 28 "card"
        "The card: its name (devices's), what was set up on it as the log says it (\"HD Audio, \
         codec 10ec:0269: speaker 14 (DAC 02)\"), and an HD Audio controller's codecs that were \
         asked, their vendor and device (0x10ec, 0x0269), and whether it is the one driven \
         (hwsupport)."
        Wire.unit card_codec ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Info -> case 0
    | Open -> case 1
    | Write (s, d) -> case 2; Wire.write w write_args (s, d)
    | Close s -> case 3; Wire.write w stream_f s
    | Stop s -> case 4; Wire.write w stream_f s
    | Tone (hz, ms) -> case 5; Wire.write w tone_args (hz, ms)
    | Volume v -> case 6; Wire.write w level_f v
    | Open_at r -> case 7; Wire.write w rate_f r
    | Stream_volume (s, v) -> case 8; Wire.write w stream_volume_args (s, v)
    | Position s -> case 9; Wire.write w stream_f s
    | Output -> case 10
    | Open_shared (r, f) -> case 11; Wire.write w open_shared_args (r, f)
    | Wait (s, f) -> case 12; Wire.write w wait_args (s, f)
    | Pause (s, p) -> case 13; Wire.write w pause_args (s, if p then 1 else 0)
    | Input -> case 14
    | Record r -> case 15; Wire.write w rate_f r
    | Read (s, f) -> case 16; Wire.write w wait_args (s, f)
    | Source (r, c, f) -> case 17; Wire.write w source_args (r, c, f)
    | Wanted (s, k) -> case 18; Wire.write w wanted_args (s, k)
    | Withdraw s -> case 19; Wire.write w source_f s
    | Input_volume v -> case 20; Wire.write w level_f v
    | Sink f -> case 21; Wire.write w Wire.(field "frames" int) f
    | Pass -> case 22
    | Open_pass (p, r) -> case 23; Wire.write w open_pass_args (p, r)
    | Pass_over p -> case 24; Wire.write w pass_f p
    | Duplex p -> case 25; Wire.write w period_f p
    | Devices -> case 26
    | Prefer (i, o) -> case 27; Wire.write w prefer_args (i, o)
    | Card -> case 28

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Info
    | 1 -> Request Open
    | 2 -> let s, d = Wire.read r write_args in Request (Write (s, d))
    | 3 -> Request (Close (Wire.read r stream_f))
    | 4 -> Request (Stop (Wire.read r stream_f))
    | 5 -> let hz, ms = Wire.read r tone_args in Request (Tone (hz, ms))
    | 6 -> Request (Volume (Wire.read r level_f))
    | 7 -> Request (Open_at (Wire.read r rate_f))
    | 8 -> let s, v = Wire.read r stream_volume_args in Request (Stream_volume (s, v))
    | 9 -> Request (Position (Wire.read r stream_f))
    | 10 -> Request Output
    | 11 -> let r, f = Wire.read r open_shared_args in Request (Open_shared (r, f))
    | 12 -> let s, f = Wire.read r wait_args in Request (Wait (s, f))
    | 13 -> let s, p = Wire.read r pause_args in Request (Pause (s, p <> 0))
    | 14 -> Request Input
    | 15 -> Request (Record (Wire.read r rate_f))
    | 16 -> let s, f = Wire.read r wait_args in Request (Read (s, f))
    | 17 -> let r, c, f = Wire.read r source_args in Request (Source (r, c, f))
    | 18 -> let s, k = Wire.read r wanted_args in Request (Wanted (s, k))
    | 19 -> Request (Withdraw (Wire.read r source_f))
    | 20 -> Request (Input_volume (Wire.read r level_f))
    | 21 -> Request (Sink (Wire.read r Wire.(field "frames" int)))
    | 22 -> Request Pass
    | 23 -> let p, rate = Wire.read r open_pass_args in Request (Open_pass (p, rate))
    | 24 -> Request (Pass_over (Wire.read r pass_f))
    | 25 -> Request (Duplex (Wire.read r period_f))
    | 26 -> Request Devices
    | 27 -> let i, o = Wire.read r prefer_args in Request (Prefer (i, o))
    | 28 -> Request Card
    | n -> raise (Wire.Error (Printf.sprintf "sound: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Info -> info_codec
    | Open -> Wire.int
    | Write _ -> Wire.unit
    | Close _ -> Wire.unit
    | Stop _ -> Wire.unit
    | Tone _ -> Wire.unit
    | Volume _ -> Wire.int
    | Open_at _ -> Wire.int
    | Stream_volume _ -> Wire.int
    | Position _ -> position_codec
    | Output -> info_codec
    | Open_shared _ -> Wire.int
    | Wait _ -> Wire.unit
    | Pause _ -> Wire.unit
    | Input -> input_codec
    | Record _ -> Wire.int
    | Read _ -> read_codec
    | Source _ -> Wire.int
    | Wanted _ -> Wire.int
    | Withdraw _ -> Wire.unit
    | Input_volume _ -> Wire.int
    | Sink _ -> Wire.int
    | Pass -> Wire.string
    | Open_pass _ -> Wire.int
    | Pass_over _ -> Wire.unit
    | Duplex _ -> duplex_codec
    | Devices -> devices_codec
    | Prefer _ -> Wire.unit
    | Card -> card_codec
end

module I = Ipc.Make (Protocol)

type t = I.client

(* another's sound, as MYNOS_DISPLAY another's display *)
let name () =
  match Sys.getenv_opt "MYNOS_SOUND" with Some n when n <> "" -> n | _ -> "sound"

(* (a bridge may be starting still, with the session) *)
let connect () =
  let name = name () in
  let rec go tries =
    match I.connect name with
    | c -> c
    | exception Mynos.Error _ when tries > 0 && name <> "sound" -> Mynos.sleep 0.1; go (tries - 1) in
  go 10
let call = I.call
let rate = 22050

let get = function Some s -> s | None -> connect ()

let tone ?sound hz ms = call (get sound) (Tone (hz, ms))
let volume ?sound level = call (get sound) (Volume level)
let input_volume ?sound level = call (get sound) (Input_volume level)
let devices ?sound () = call (get sound) Devices
let prefer ?sound ~input ~output () = call (get sound) (Prefer (input, output))
let card ?sound () = call (get sound) Card

type stream = { sound : t; id : int }

let open_stream ?sound ?rate () =
  let s = get sound in
  { sound = s; id = call s (match rate with None -> Open | Some r -> Open_at r) }
let write st data = call st.sound (Write (st.id, data))
let stream_volume st level = call st.sound (Stream_volume (st.id, level))
let position st = call st.sound (Position st.id)
let close st = call st.sound (Close st.id)
let stop st = call st.sound (Stop st.id)

let input ?sound () = call (get sound) Input
let record ?sound rate = let s = get sound in { sound = s; id = call s (Record rate) }
let read st frames = call st.sound (Read (st.id, frames))

(* {1 WAV} *)

type wav = { channels : int; wav_rate : int; bits : int; data : string }

let u16 s i = Char.code s.[i] lor (Char.code s.[i + 1] lsl 8)
let u32 s i = u16 s i lor (u16 s (i + 2) lsl 16)

(* RIFF, WAVE, then chunks: "fmt " and "data" are needed *)
let read_wav s =
  let n = String.length s in
  if n < 12 || String.sub s 0 4 <> "RIFF" || String.sub s 8 4 <> "WAVE" then
    failwith "not a WAV file";
  let rec chunks i fmt =
    if i + 8 > n then failwith "a WAV file without data"
    else
      let id = String.sub s i 4 and len = u32 s (i + 4) in
      let len = min len (n - i - 8) in
      match id with
      | "fmt " ->
        if len < 16 then failwith "a WAV file with a short format";
        chunks (i + 8 + len + (len land 1)) (Some (i + 8))
      | "data" ->
        (match fmt with
         | None -> failwith "a WAV file without a format before its data"
         | Some f ->
           let format = u16 s f and channels = u16 s (f + 2)
           and wav_rate = u32 s (f + 4) and bits = u16 s (f + 14) in
           if format <> 1 then failwith "not PCM (compressed WAV files are not read)";
           if channels < 1 || channels > 2 then failwith "WAV: 1 or 2 channels only";
           if bits <> 8 && bits <> 16 then failwith "WAV: 8 or 16 bits only";
           if wav_rate < 1000 || wav_rate > 192000 then failwith "WAV: a strange rate";
           { channels; wav_rate; bits; data = String.sub s (i + 8) len })
      | _ -> chunks (i + 8 + len + (len land 1)) fmt in
  chunks 12 None

(* positions in floats: on MyNOS's i386 an int has 31 bits, and a frame
   number times a rate passes them within a minute of music *)
let in_frames w = String.length w.data / (w.channels * w.bits / 8)
let frames w = int_of_float (float (in_frames w) *. float rate /. float w.wav_rate)

(* a sample of the file: frame [f], channel [c], as 16-bit *)
let sample w f c =
  let c = if c < w.channels then c else 0 in
  if w.bits = 8 then (Char.code w.data.[f * w.channels + c] - 128) lsl 8
  else
    let i = 2 * (f * w.channels + c) in
    let v = u16 w.data i in
    if v >= 0x8000 then v - 0x10000 else v

(* output frames by linear interpolation between the file's *)
let convert w first count =
  let total = in_frames w in
  let count = max 0 (min count (frames w - first)) in
  let b = Bytes.create (4 * count) in
  let ratio = float w.wav_rate /. float rate in
  for k = 0 to count - 1 do
    (* the position in the file: a frame, and 1/65536 of one *)
    let pos = float (first + k) *. ratio in
    let f = min (total - 1) (int_of_float pos) in
    let frac = int_of_float ((pos -. float f) *. 65536.) in
    let g = if f + 1 < total then f + 1 else f in
    for c = 0 to 1 do
      let a = sample w f c and z = sample w g c in
      let v = a + (z - a) * frac / 65536 in
      Bytes.set_uint16_le b (4 * k + 2 * c) (v land 0xFFFF)
    done
  done;
  Bytes.to_string b

(* the file's frames as a stream takes them (stereo, 16-bit), at the
   file's own rate: soundd resamples *)
let stereo w first count =
  let count = max 0 (min count (in_frames w - first)) in
  let b = Bytes.create (4 * count) in
  for k = 0 to count - 1 do
    for c = 0 to 1 do
      Bytes.set_uint16_le b (4 * k + 2 * c) (sample w (first + k) c land 0xFFFF)
    done
  done;
  Bytes.to_string b

let play_file ?sound path =
  let w = read_wav (In_channel.with_open_bin path In_channel.input_all) in
  if w.wav_rate < 8000 || w.wav_rate > 96000 then failwith "WAV: a rate of 8000 to 96000 Hz";
  let st = open_stream ?sound ~rate:w.wav_rate () in
  let total = in_frames w in
  let rec go first =
    if first < total then begin
      write st (stereo w first w.wav_rate);
      go (first + w.wav_rate)
    end in
  (try go 0 with e -> (try stop st with _ -> ()); raise e);
  close st
