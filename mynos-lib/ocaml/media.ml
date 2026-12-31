(* Media over typed IPC: see media.mli. The service is mediad
   (services/media/mediad.c), which follows the case numbers below. *)

type _ request =
  | Can_play : string -> string request
  | Open : string -> int request
  | Feed : int * string -> unit request
  | End : int -> unit request
  | Info : int -> ((int * string * string) * (int * int * int)) request
  | Play : int -> unit request
  | Pause : int -> unit request
  | Volume : int * int -> int request
  | Status : int -> (int * int * string) request
  | Wait : int -> (int * int * string) request
  | Close : int -> unit request
  | Seek : int * int -> int request
  | Live : int -> unit request
  | Route : int * int -> unit request
  | Vinfo : int -> (string * int * int) request
  | Vring : int * int * int * int -> unit request
  | Mse_attach : int * int -> unit request
  | Room : int * int -> (int * int) request
  | Feed_at : int * int * string -> (int * int) request
  | Tags : int -> (string * string * string) request
  | Spectrum : int -> string request
  | Rtc_attach : int * int -> unit request
  | Camera_attach : int -> unit request
  | Vlayer : int * int -> unit request
  | Encode_open : (string * string) * (int * int) * (int * int) * (string * string) list -> (int * string) request
  | Encode : int * string -> string request
  | Encode_end : int -> (string * (int * string)) request
  | Encode_close : int -> unit request
  | Play_on : int * (string * string) -> unit request
  | Hw_video : unit -> (string * ((int * int) * (int * int))) list request

let session_f = Wire.(field "session" int)
let feed_args = Wire.(pair session_f (field "bytes" string))
let info_codec =
  Wire.(pair (triple (field "ready" int) (field "container" string) (field "codec" string))
          (triple (field "rate" int) (field "channels" int) (field "duration" int)))
let volume_args = Wire.(pair session_f (field "level" int))
let seek_args = Wire.(pair session_f (field "time" int))
let status_codec = Wire.(triple (field "state" int) (field "time" int) (field "error" string))
let mse_args = Wire.(pair session_f (field "source" int))
let room_args = Wire.(pair session_f (field "length" int))
let room_codec = Wire.(pair (field "offset" int) (field "room" int))
let feed_at_args = Wire.(pair (pair session_f (field "offset" int)) (field "bytes" string))
let tags_codec = Wire.(triple (field "title" string) (field "artist" string) (field "album" string))
let vinfo_codec = Wire.(triple (field "codec" string) (field "width" int) (field "height" int))
let rtc_args = Wire.(pair session_f (field "token" int))
let vring_args =
  Wire.(pair (pair session_f (field "width" int)) (pair (field "height" int) (field "slots" int)))

let play_on_args = Wire.(pair session_f (pair (field "service" string) (field "pass" string)))
let hw_video_codec =
  Wire.(list (pair (field "codec" string)
                (pair (pair (field "max_width" int) (field "max_height" int))
                   (pair (field "profiles" int) (field "rate" int)))))

let encoding_f = Wire.(field "encoding" int)
let encode_open_args =
  Wire.(pair (pair (pair (field "format" string) (field "sample" string))
                (pair (field "rate" int) (field "channels" int)))
          (pair (pair (field "bitrate" int) (field "quality" int))
             (field "tags" (list (pair (field "name" string) (field "value" string))))))
let encode_args = Wire.(pair encoding_f (field "samples" string))
let encode_end_codec =
  Wire.(pair (field "bytes" string) (pair (field "offset" int) (field "again" string)))

module Protocol = struct
  let id = "media/1"
  let summary =
    "Media (mediad, in C): MP3, Vorbis, Opus, FLAC, AAC and WAV, in Ogg, WebM, MP4 or their \
     own files, decoded and played through soundd, for Ariadne and any program; MP3 encoded."
  let requests = Ipc.[
      request ~safe:true 0 "can_play"
        "Whether a MIME type plays, with its codecs parameter: \"probably\", \"maybe\" or \"\" \
         (canPlayType's answer)."
        Wire.(field "type" string) Wire.string;
      request 1 "open"
        "A session for one media: its MIME type, or \"\" for mediad to sniff it from its bytes. \
         Its number."
        Wire.(field "hint" string) Wire.int;
      request 2 "feed" "The media's next bytes, in order (64 MB at most)." feed_args Wire.unit;
      request 3 "end" "All the media's bytes have been fed." session_f Wire.unit;
      request 4 "info"
        "The media's format once its headers are read (ready 1): its container, codec, rate, \
         channels and duration in ms (-1 unknown)."
        session_f info_codec;
      request 5 "play" "The media plays (from where it paused)." session_f Wire.unit;
      request 6 "pause" "The media pauses." session_f Wire.unit;
      request 7 "volume" "The media's volume, 0 to 100 (-1: unchanged): the one in use."
        volume_args Wire.int;
      request 8 "status"
        "The session's state (0 not played yet, 1 playing, 2 paused, 3 ended, 4 failed, 5 \
         seeking), the time played in ms (the card's), and the error that failed it."
        session_f status_codec;
      request 9 "wait" "Waits until the media has ended or failed: status then."
        session_f status_codec;
      request 10 "close" "The session ends, its sound at once." session_f Wire.unit;
      request 11 "seek"
        "The media goes to a time in ms (clamped to its duration), its sound queued dropped; \
         playing or paused as before, an ended media paused. The byte offset to feed from next: \
         the end of the bytes fed, or a place past or before them (fetched with a Range request), \
         the bytes held dropped. Until the bytes that say the place have come, status says 5 \
         (seeking)."
        seek_args Wire.int;
      request 12 "live"
        "A live stream (a length not known, no Range): only a window of its bytes is held, \
         those decoded dropped; it does not seek."
        session_f Wire.unit;
      request 13 "route"
        "The session's sound into a Web Audio graph (webaudio/1's node: a \
         MediaElementAudioSourceNode), not to soundd; node 0: to soundd again."
        Wire.(pair session_f (field "node" int)) Wire.unit;
      request 14 "vinfo"
        "The media's video once its headers are read: its codec (\"\" none), the picture's size."
        session_f vinfo_codec;
      request 15 "vring"
        "The video's pictures, scaled to width x height, into the ring that follows this request, \
         shared: a header of 16 words of 24 bits (the picture shown's sequence number, slot, time \
         in ms (low 24 bits, high), the pictures shown, dropped, the picture's own width and \
         height) in its first rows of width words, then each slot's pixels (0xRRGGBB). Each \
         picture is shown at its time; another ring replaces the one before."
        vring_args Wire.unit;
      request 16 "mse_attach"
        "The session plays a page's MediaSource (mse/1's object: its SourceBuffers' track buffers), \
         not bytes fed; its end, the MediaSource's end of stream."
        mse_args Wire.unit;
      request 17 "room"
        "Where the media's bytes are wanted next, and how many it takes now (0: full, or all \
         fed); length: the media's, as the client knows it (-1 not). A client that asks feeds \
         with feed_at, from that offset: mediad then holds only a window of a long media, \
         and its readers jump (a seek back, an index at the end)."
        room_args room_codec;
      request 18 "feed_at"
        "The media's bytes at an offset: kept if it is the one wanted (else dropped). Where \
         they are wanted next, and the room, as room says."
        feed_at_args room_codec;
      request 19 "tags"
        "The media's tags, once its headers are read, as its file says them (ID3v2, Vorbis \
         comments, MP4's ilst, Matroska's Tags, WAV's INFO), in UTF-8: \"\" none."
        session_f tags_codec;
      request 20 "spectrum"
        "The sound heard now, its frequencies: 32 bands, log-spaced from 40 Hz to 16 kHz, each a \
         byte (0: -72 dB or less, 255: full scale), from the 2048 frames before the card's place \
         (the first answer starts keeping them: zeros at first)."
        session_f Wire.string;
      request 21 "rtc_attach"
        "The session plays a call's received video (rtcd's stream, its token), VP8, live: \
         each picture shown once decoded, no sound, no end."
        rtc_args Wire.unit;
      request 22 "camera_attach"
        "The session shows the camera's pictures (camera/1's, opened while something shows or \
         sends them), live: no sound, no end. The caller asked the user (getUserMedia)."
        session_f Wire.unit;
      request 23 "vlayer"
        "The video's pictures go to a display layer (display/1's video_layer token), as they are \
         decoded, the display controller scaling them; the ring's header still says each picture \
         shown, its word 9 where: 1 the layer (its pixels not drawn), 0 the ring (a picture the \
         layer cannot take, or the layer failed: said in the log; the owner draws it). Token 0: \
         the ring's pictures again."
        Wire.(pair session_f (field "token" int)) Wire.unit;
      request 24 "encode_open"
        "Sound to encode for a file: format mp3; samples s16 or f32 (little-endian, the channels' \
         one after the other), 1 or 2 channels, a rate of the format's (never converted here); \
         bitrate in kbit/s, or 0: variable, of a quality from 0 (the best) to 9. Tags in UTF-8: \
         title, artist, album, album_artist, track, date, genre, composer, comment, cover (a JPEG, \
         PNG or GIF file's bytes). The encoding's number, and the file's first bytes."
        encode_open_args Wire.(pair encoding_f (field "bytes" string));
      request 25 "encode"
        "The next samples (whole frames, 1 MB at most): the file's next bytes, \"\" when none came \
         out yet."
        encode_args Wire.string;
      request 26 "encode_end"
        "No more samples: the file's last bytes, and those to write again at an offset of it, once \
         it is written (its length, for players: \"\" none). The encoding is over."
        encoding_f encode_end_codec;
      request 27 "encode_close" "The encoding given up." encoding_f Wire.unit;
      request 28 "play_on"
        "The session's sound on another sound service than this machine's (sound/1: an X screen's, \
         another machine's), before it plays, with a pass its program asked it (sound/1's pass). That \
         service lost, the media goes on silently."
        play_on_args Wire.unit;
      request ~safe:true 29 "hw_video"
        "The videos this machine decodes in hardware (its drivers' decode/1 and decode-hevc/1), each: \
         its codec (h264, hevc), the largest picture, its profiles (H.264's: 1 baseline, 2 main, 4 high; \
         0 not said) and the pixels a second it keeps up with (0 not said). None: in software only \
         (MEDIA_HW=0 too)."
        Wire.unit hw_video_codec ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Can_play t -> case 0; Wire.write w Wire.string t
    | Open h -> case 1; Wire.write w Wire.string h
    | Feed (s, b) -> case 2; Wire.write w feed_args (s, b)
    | End s -> case 3; Wire.write w session_f s
    | Info s -> case 4; Wire.write w session_f s
    | Play s -> case 5; Wire.write w session_f s
    | Pause s -> case 6; Wire.write w session_f s
    | Volume (s, v) -> case 7; Wire.write w volume_args (s, v)
    | Status s -> case 8; Wire.write w session_f s
    | Wait s -> case 9; Wire.write w session_f s
    | Close s -> case 10; Wire.write w session_f s
    | Seek (s, t) -> case 11; Wire.write w seek_args (s, t)
    | Live s -> case 12; Wire.write w session_f s
    | Route (s, n) -> case 13; Wire.write w Wire.(pair session_f (field "node" int)) (s, n)
    | Vinfo s -> case 14; Wire.write w session_f s
    | Vring (s, wd, h, n) -> case 15; Wire.write w vring_args ((s, wd), (h, n))
    | Mse_attach (s, m) -> case 16; Wire.write w mse_args (s, m)
    | Room (s, l) -> case 17; Wire.write w room_args (s, l)
    | Feed_at (s, o, b) -> case 18; Wire.write w feed_at_args ((s, o), b)
    | Tags s -> case 19; Wire.write w session_f s
    | Spectrum s -> case 20; Wire.write w session_f s
    | Rtc_attach (s, t) -> case 21; Wire.write w rtc_args (s, t)
    | Camera_attach s -> case 22; Wire.write w session_f s
    | Vlayer (s, t) -> case 23; Wire.write w Wire.(pair session_f (field "token" int)) (s, t)
    | Encode_open (a, b, c, d) -> case 24; Wire.write w encode_open_args ((a, b), (c, d))
    | Encode (e, b) -> case 25; Wire.write w encode_args (e, b)
    | Encode_end e -> case 26; Wire.write w encoding_f e
    | Encode_close e -> case 27; Wire.write w encoding_f e
    | Play_on (s, on) -> case 28; Wire.write w play_on_args (s, on)
    | Hw_video () -> case 29

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Can_play (Wire.read r Wire.string))
    | 1 -> Request (Open (Wire.read r Wire.string))
    | 2 -> let s, b = Wire.read r feed_args in Request (Feed (s, b))
    | 3 -> Request (End (Wire.read r session_f))
    | 4 -> Request (Info (Wire.read r session_f))
    | 5 -> Request (Play (Wire.read r session_f))
    | 6 -> Request (Pause (Wire.read r session_f))
    | 7 -> let s, v = Wire.read r volume_args in Request (Volume (s, v))
    | 8 -> Request (Status (Wire.read r session_f))
    | 9 -> Request (Wait (Wire.read r session_f))
    | 10 -> Request (Close (Wire.read r session_f))
    | 11 -> let s, t = Wire.read r seek_args in Request (Seek (s, t))
    | 12 -> Request (Live (Wire.read r session_f))
    | 13 -> let s, n = Wire.read r Wire.(pair session_f (field "node" int)) in Request (Route (s, n))
    | 14 -> Request (Vinfo (Wire.read r session_f))
    | 15 -> let (s, wd), (h, n) = Wire.read r vring_args in Request (Vring (s, wd, h, n))
    | 16 -> let s, m = Wire.read r mse_args in Request (Mse_attach (s, m))
    | 17 -> let s, l = Wire.read r room_args in Request (Room (s, l))
    | 18 -> let (s, o), b = Wire.read r feed_at_args in Request (Feed_at (s, o, b))
    | 19 -> Request (Tags (Wire.read r session_f))
    | 20 -> Request (Spectrum (Wire.read r session_f))
    | 21 -> let s, t = Wire.read r rtc_args in Request (Rtc_attach (s, t))
    | 22 -> Request (Camera_attach (Wire.read r session_f))
    | 23 -> let s, t = Wire.read r Wire.(pair session_f (field "token" int)) in Request (Vlayer (s, t))
    | 24 -> let (a, b), (c, d) = Wire.read r encode_open_args in Request (Encode_open (a, b, c, d))
    | 25 -> let e, b = Wire.read r encode_args in Request (Encode (e, b))
    | 26 -> Request (Encode_end (Wire.read r encoding_f))
    | 27 -> Request (Encode_close (Wire.read r encoding_f))
    | 28 -> let s, on = Wire.read r play_on_args in Request (Play_on (s, on))
    | 29 -> Request (Hw_video ())
    | n -> raise (Wire.Error (Printf.sprintf "media: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Can_play _ -> Wire.string
    | Open _ -> Wire.int
    | Feed _ -> Wire.unit
    | End _ -> Wire.unit
    | Info _ -> info_codec
    | Play _ -> Wire.unit
    | Pause _ -> Wire.unit
    | Volume _ -> Wire.int
    | Status _ -> status_codec
    | Wait _ -> status_codec
    | Close _ -> Wire.unit
    | Seek _ -> Wire.int
    | Live _ -> Wire.unit
    | Route _ -> Wire.unit
    | Vinfo _ -> vinfo_codec
    | Vring _ -> Wire.unit
    | Mse_attach _ -> Wire.unit
    | Room _ -> room_codec
    | Feed_at _ -> room_codec
    | Tags _ -> tags_codec
    | Spectrum _ -> Wire.string
    | Rtc_attach _ -> Wire.unit
    | Camera_attach _ -> Wire.unit
    | Vlayer _ -> Wire.unit
    | Encode_open _ -> Wire.(pair encoding_f (field "bytes" string))
    | Encode _ -> Wire.string
    | Encode_end _ -> encode_end_codec
    | Encode_close _ -> Wire.unit
    | Play_on _ -> Wire.unit
    | Hw_video _ -> hw_video_codec
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect () = I.connect "media"
let call = I.call

let get = function Some m -> m | None -> connect ()

let can_play ?media t = call (get media) (Can_play t)

let hw_video ?media () =
  List.map (fun (c, ((w, h), (p, r))) -> c, w, h, p, r) (call (get media) (Hw_video ()))

let types = [
  ".mp3", "audio/mpeg"; ".ogg", "audio/ogg"; ".oga", "audio/ogg"; ".opus", "audio/ogg";
  ".flac", "audio/flac"; ".m4a", "audio/mp4"; ".mp4", "video/mp4"; ".aac", "audio/aac";
  ".webm", "video/webm"; ".weba", "audio/webm"; ".mka", "audio/x-matroska";
  ".mkv", "video/x-matroska"; ".wav", "audio/wav" ]

let type_of_name name =
  match String.rindex_opt name '.' with
  | None -> ""
  | Some i ->
    let ext = String.lowercase_ascii (String.sub name i (String.length name - i)) in
    Option.value (List.assoc_opt ext types) ~default:""

type session = { media : t; id : int }

(* where this program's sound goes (MYNOS_SOUND), if not to this machine's
   soundd: mediad is given a pass for it. Asked once: a service not there
   is not waited for at every session *)
let there = lazy (
  if Sound.name () = "sound" then None
  else try Some (Sound.connect ()) with Mynos.Error _ -> None)
let there_lock = Mutex.create ()

let open_session ?media ?(hint = "") () =
  let m = get media in
  let s = { media = m; id = call m (Open hint) } in
  (match Mutex.protect there_lock (fun () -> Lazy.force there) with
   | None -> ()
   | Some sound ->
     (* (a service, or a mediad, of before passes: the sound stays here) *)
     try call m (Play_on (s.id, (Sound.name (), Sound.call sound Sound.Pass)))
     with Mynos.Error _ | Ipc.Remote_error _ -> ());
  s

let feed s b = call s.media (Feed (s.id, b))
let room s ~length = call s.media (Room (s.id, length))
let feed_at s off b = call s.media (Feed_at (s.id, off, b))
let end_of_data s = call s.media (End s.id)
let live s = call s.media (Live s.id)
let route s node = call s.media (Route (s.id, node))

let vinfo s = call s.media (Vinfo s.id)
let mse_attach s source = call s.media (Mse_attach (s.id, source))
let rtc_attach s token = call s.media (Rtc_attach (s.id, token))
let camera_attach s = call s.media (Camera_attach s.id)
let vlayer s token = call s.media (Vlayer (s.id, token))

(* the request, then the ring, shared, on the same connection (as
   Display.window attaches a window's pixels) *)
let vring s ring ~width ~height ~slots =
  let req = Vring (s.id, width, height, slots) in
  let ch = Mynos.connect (Mynos.lookup (I.service s.media)) in
  let answer =
    Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ())
      (fun () ->
         Mynos.send ch (I.request_message req);
         Gfx.send_shared ch ring;
         Mynos.recv ch) in
  I.read_reply answer req

let vring_rows width = (16 + width - 1) / width

(* {2 A display far away} what its pictures take from mediad's showing them
   to their being seen (the window's frame, its pixels' way there): told
   to mediad, which shows them that much earlier *)

let lead = ref 0
let took = ref []                     (* the last ones', ms *)
let drawn = ref []                    (* this frame's: the ring, its picture's number and time *)
let seen_last : (Gfx.t * int) list ref = ref []

let vring_drawn (g : Gfx.t) =
  let word = Bigarray.Array1.get g.pixels in
  let seq = Int32.to_int (word 0) and at = Int32.to_int (word 11) in
  if Int32.to_int (word 10) <> !lead then Bigarray.Array1.set g.pixels 10 (Int32.of_int !lead);
  (* (0: a mediad that does not say) *)
  if at <> 0 && not (List.exists (fun (r, n) -> r == g && n = seq) !seen_last) then drawn := (g, seq, at) :: !drawn

let vrings_seen now =
  if !drawn <> [] then begin
    let now = int_of_float (Float.rem (now *. 1000.) 16777216.) in
    List.iter (fun (_, _, at) ->
        let ms = (now - at) land 0xFFFFFF in
        took := List.filteri (fun i _ -> i < 9) (min ms 500 :: !took)) !drawn;
    (* (the median: a frame that also laid a page out says nothing of the next) *)
    lead := List.nth (List.sort compare !took) (List.length !took / 2);
    let others = List.filter (fun (r, _) -> not (List.exists (fun (g, _, _) -> g == r) !drawn)) !seen_last in
    seen_last := List.map (fun (g, n, _) -> (g, n)) !drawn @ List.filteri (fun i _ -> i < 3) others;
    drawn := []
  end

type info = {
  container : string;
  codec : string;
  rate : int;
  channels : int;
  duration : float option;
}

let info s =
  match call s.media (Info s.id) with
  | (0, _, _), _ -> None
  | (_, container, codec), (rate, channels, d) ->
    Some { container; codec; rate; channels;
           duration = if d < 0 then None else Some (float d /. 1000.) }

type tags = { title : string; artist : string; album : string }

let tags s =
  let title, artist, album = call s.media (Tags s.id) in
  { title; artist; album }

let spectrum s = call s.media (Spectrum s.id)

let play s = call s.media (Play s.id)
let pause s = call s.media (Pause s.id)
let volume s level = call s.media (Volume (s.id, level))

type state = Idle | Playing | Paused | Ended | Failed of string | Seeking

let state_of (st, ms, err) =
  (match st with
   | 1 -> Playing | 2 -> Paused | 3 -> Ended | 4 -> Failed err | 5 -> Seeking | _ -> Idle),
  float ms /. 1000.

let status s = state_of (call s.media (Status s.id))
let wait s = state_of (call s.media (Wait s.id))
let close s = call s.media (Close s.id)
let seek s t = call s.media (Seek (s.id, int_of_float (Float.round (t *. 1000.))))

(* a piece of the file a request: what mediad's feed copies at a time *)
let piece = 65536

(* a file fed as mediad wants it (choice 13): from the offset it says
   (a seek, a reader's jump: the file read from there), as much as it
   takes; when it is full or all is fed, asked again a moment later *)
let follow s ic ~length ~stop =
  let buf = Bytes.create piece in
  let rec loop (off, room) =
    if room = 0 || off >= length then begin
      if stop () then ()
      else begin Mynos.sleep 0.05; loop (call s.media (Room (s.id, length))) end
    end else begin
      if Int64.of_int off <> In_channel.pos ic then In_channel.seek ic (Int64.of_int off);
      let n = In_channel.input ic buf 0 (min piece room) in
      if n = 0 then loop (call s.media (Room (s.id, off)))   (* (shorter than said: its end there) *)
      else loop (call s.media (Feed_at (s.id, off, Bytes.sub_string buf 0 n)))
    end in
  loop (call s.media (Room (s.id, length)))

let play_file ?media ?(start = 0.) path =
  In_channel.with_open_bin path (fun ic ->
      let s = open_session ?media ~hint:(type_of_name path) () in
      let fail m = (try close s with _ -> ()); failwith m in
      let length = Int64.to_int (In_channel.length ic) in
      let first = ref true in
      let over () = match status s with (Ended | Failed _), _ -> true | _ -> false in
      (* it plays once the first piece is in, from start (the bytes then
         fed from where mediad says); the rest follows *)
      let stop () =
        if !first then begin
          first := false;
          if start > 0. then ignore (seek s start);
          play s
        end;
        over () in
      (try
         (match room s ~length with
          | off, r when r > 0 && off < length ->
            let n = min piece r in
            let b = Bytes.create n in
            let got = In_channel.input ic b 0 n in
            ignore (feed_at s off (Bytes.sub_string b 0 got))
          | _ -> ());
         ignore (stop ());
         follow s ic ~length ~stop:over
       with Ipc.Remote_error (_, m) -> fail m);
      match status s with
      | Ended, _ -> close s
      | Failed m, _ -> fail m
      | _ -> fail "the media stopped")

(* ---- encoding ---- *)

type sample = S16 | F32
type quality = Variable of int | Constant of int

type encoder = { service : t; encoding : int; oc : out_channel; start : int; frame : int }

let encoder ?media ?(format = "mp3") ?(tags = []) ?(quality = Variable 2) ~sample ~rate ~channels oc =
  let m = get media in
  let name, bytes = match sample with S16 -> "s16", 2 | F32 -> "f32", 4 in
  let q = match quality with Variable q -> 0, q | Constant kbits -> kbits, 0 in
  let encoding, head = call m (Encode_open ((format, name), (rate, channels), q, tags)) in
  let start = pos_out oc in
  output_string oc head;
  { service = m; encoding; oc; start; frame = bytes * channels }

let encode e samples =
  let n = String.length samples in
  if n mod e.frame <> 0 then invalid_arg "Media.encode: not whole frames";
  let most = 262144 / e.frame * e.frame in
  let rec go i =
    if i < n then begin
      let k = min most (n - i) in
      output_string e.oc (call e.service (Encode (e.encoding, String.sub samples i k)));
      go (i + k)
    end in
  go 0

let encoder_end e =
  let last, (offset, again) = call e.service (Encode_end e.encoding) in
  output_string e.oc last;
  if again <> "" then begin
    let end_ = pos_out e.oc in
    seek_out e.oc (e.start + offset);
    output_string e.oc again;
    seek_out e.oc end_
  end;
  flush e.oc

let encoder_close e = call e.service (Encode_close e.encoding)
