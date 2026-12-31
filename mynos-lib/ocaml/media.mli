(** Media over typed IPC: the media service, mediad
    (services/media/mediad.c, in C; doc/decisions/media.md). A session is
    one media (a file, a download): its bytes are fed in order, mediad
    finds its format, decodes it and plays it through soundd itself; the
    program sends only the controls. MP3, Vorbis, Opus, FLAC, AAC and WAV,
    in Ogg, WebM, MP4 or their own files. *)

type _ request =
  | Can_play : string -> string request
      (** a MIME type, with its codecs parameter: ["probably"], ["maybe"]
          or [""] *)
  | Open : string -> int request
      (** a session; its MIME type, or [""] to sniff it: its number *)
  | Feed : int * string -> unit request  (** [(session, bytes)]: the next *)
  | End : int -> unit request            (** all the bytes have been fed *)
  | Info : int -> ((int * string * string) * (int * int * int)) request
      (** [((ready, container, codec), (rate, channels, duration in ms))] *)
  | Play : int -> unit request
  | Pause : int -> unit request
  | Volume : int * int -> int request    (** [(session, level)] (-1 asks) *)
  | Status : int -> (int * int * string) request
      (** [(state, time in ms, error)] *)
  | Wait : int -> (int * int * string) request
      (** the status once ended or failed *)
  | Close : int -> unit request
  | Seek : int * int -> int request
      (** [(session, time in ms)]: the byte offset to feed from next *)
  | Live : int -> unit request
      (** a live stream: a window of its bytes held; no seek *)
  | Route : int * int -> unit request
      (** [(session, node)]: its sound into a Web Audio node (0: soundd) *)
  | Vinfo : int -> (string * int * int) request
      (** its video: codec ("" none), width, height *)
  | Vring : int * int * int * int -> unit request
  | Mse_attach : int * int -> unit request
      (** [(session, width, height, slots)]: its pictures into the ring
          (a shared message after the request) *)
  | Room : int * int -> (int * int) request
      (** [(session, length)]: [(offset, room)], where mediad wants the
          media's bytes next and how many it takes now (0: full, or all
          fed); length: the media's (-1 not known) *)
  | Feed_at : int * int * string -> (int * int) request
      (** [(session, offset, bytes)]: kept if at the offset wanted (else
          dropped); [(offset, room)] as [Room] *)
  | Tags : int -> (string * string * string) request
      (** its title, artist and album ("" none) *)
  | Spectrum : int -> string request
      (** the sound heard now: 32 bands, a byte each *)
  | Rtc_attach : int * int -> unit request
      (** a call's received video: rtcd's stream, its token *)
  | Camera_attach : int -> unit request
  | Vlayer : int * int -> unit request
      (** the camera's pictures (getUserMedia's video) *)
  | Encode_open : (string * string) * (int * int) * (int * int) * (string * string) list
      -> (int * string) request
      (** [((format, sample), (rate, channels), (bitrate, quality), tags)]:
          an encoding, and the file's first bytes; [encoder], below, does
          it all *)
  | Encode : int * string -> string request
      (** [(encoding, samples)]: the file's next bytes *)
  | Encode_end : int -> (string * (int * string)) request
      (** the last bytes, and [(offset, bytes)] to write again *)
  | Encode_close : int -> unit request   (** given up *)
  | Play_on : int * (string * string) -> unit request
      (** [(session, (service, pass))]: its sound on that sound service
          ({!Sound.Pass}); {!open_session} asks it, with [MYNOS_SOUND] *)
  | Hw_video : unit -> (string * ((int * int) * (int * int))) list request
      (** the videos decoded in hardware: {!hw_video} *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** The media service; [Mynos.Error] if there is none. *)

val call : t -> 'a request -> 'a

val can_play : ?media:t -> string -> string
(** [can_play "audio/ogg; codecs=opus"]: canPlayType's answer. *)

val hw_video : ?media:t -> unit -> (string * int * int * int * int) list
(** The videos this machine decodes in hardware: each its codec ("h264",
    "hevc"), the largest width and height, its profiles (H.264's: 1
    baseline, 2 main, 4 high; 0 not said) and the pixels a second it keeps
    up with (0 not said). [] in software only. (media/1's hw_video; an
    older mediad has none: [Ipc] raises its error.) *)

val type_of_name : string -> string
(** The MIME type a file name's extension says (["audio/mpeg"] for
    ["song.mp3"]), or [""]. *)

(** {2 Sessions} *)

type session

val open_session : ?media:t -> ?hint:string -> unit -> session
(** A session for one media, of MIME type [hint] ([""], the default:
    mediad sniffs it from its bytes). *)

val feed : session -> string -> unit
(** The media's next bytes (all of them held: 64 MB at most). *)

val room : session -> length:int -> int * int
(** [(offset, room)]: where mediad wants the media's bytes next, and how
    many it takes now (0: full, or all fed); [length] the media's (-1 if
    not known). A client that asks feeds with {!feed_at}: mediad then
    holds only a window of a long media, the bytes well behind its
    readers dropped, and wants bytes elsewhere when a seek or an index
    needs them (doc/decisions/media.md, choice 13). *)

val feed_at : session -> int -> string -> int * int
(** [feed_at s offset bytes]: the media's bytes at [offset], kept if it
    is where they are wanted (else dropped); then as {!room}. *)

val follow : session -> in_channel -> length:int -> stop:(unit -> bool) -> unit
(** A file fed as mediad wants it: from the offsets it says (the file
    read from there), as much as it takes, asking again a moment later
    when it is full or all is fed, until [stop ()] (asked then). *)

val end_of_data : session -> unit
(** All its bytes have been fed. *)

val route : session -> int -> unit
(** [route s node]: the media's sound into the Web Audio graph, through
    webaudio/1's MediaElementAudioSourceNode [node] (0: to soundd again).
    The session's owner (Ariadne) routes it, for a page's script. *)

val vinfo : session -> string * int * int
(** Its video, once its headers are read: the codec ("" none: no video),
    the picture's width and height. *)

val vring : session -> Gfx.t -> width:int -> height:int -> slots:int -> unit
(** Its pictures, scaled to [width] x [height], into a ring shared with
    mediad: a {!Gfx.t} of width [width] and [vring_rows width + slots *
    height] rows. Its first rows are a header of 24-bit words (word [i]
    the pixel [(i mod width, i / width)]): 0 the sequence number of the
    picture shown, 1 its slot, 2 and 3 its time in ms (low 24 bits,
    high), 4 the pictures shown, 5 dropped, 6 and 7 the picture's own
    size; 8 the owner's: the pictures mirrored (1 left to right, 2 top
    to bottom), 10 the owner's: ms its pictures take to be seen, 11 when
    this one was shown (ms since boot); slot [k] from row [vring_rows width + k * height]. mediad
    shows each picture at its time. *)

val vring_rows : int -> int

val vring_drawn : Gfx.t -> unit
(** On a display far away ([Display.name () <> "display"]) pictures are
    seen after mediad has shown them, by what the way there takes. A
    program says that the ring's picture is drawn in this frame, ... *)

val vrings_seen : float -> unit
(** ... and when the frame was shown ({!Mynos.uptime}; {!Gui.frame_hook}):
    mediad is told what they take, and shows them that much earlier. *)

val mse_attach : session -> int -> unit
(** The session plays MediaSource [source] (a page's, made through mse/1
    by its script: Media Source Extensions), instead of bytes fed. *)

val rtc_attach : session -> int -> unit
(** The session plays a call's received video: rtcd's stream [token]
    (its ring lent to mediad), VP8, live, each picture shown once
    decoded. *)

val camera_attach : session -> unit
(** The session shows the camera's pictures (mediad opens the camera,
    camera/1, while something shows or sends them), live: no sound, no
    end. The caller asked the user first (getUserMedia's permission). *)
(** The header's rows in a ring of that width. *)

val vlayer : session -> int -> unit
(** [vlayer s token]: the video's pictures go to a display layer
    ({!Display.video_layer}'s token: a Pi 5's), as decoded, the display
    controller scaling them; the ring's header still says each picture
    shown, its word 9 where: 1 the layer (its pixels not drawn: do not
    draw them), 0 the ring (the layer failed, or a picture it cannot
    take: draw it). [0]: the ring's pictures again. *)

val live : session -> unit
(** The media is a live stream (internet radio: its length not known, no
    Range): mediad holds only a window of its bytes, dropping those
    decoded, so that it plays for hours; it does not seek. *)

type info = {
  container : string;            (** ["mp3"], ["ogg"], ["webm"], ["mp4"], ... *)
  codec : string;                (** ["mp3"], ["vorbis"], ["opus"], ["aac"], ... *)
  rate : int;
  channels : int;
  duration : float option;       (** seconds *)
}

val info : session -> info option
(** Its format, once its headers have been read. *)

type tags = { title : string; artist : string; album : string }

val tags : session -> tags
(** Its tags, once its headers are read, as its file says them (ID3v2,
    Vorbis comments in Ogg, Opus and FLAC, MP4's ilst, Matroska's Tags,
    WAV's INFO), in UTF-8; [""] for those it has not. *)

val spectrum : session -> string
(** The sound heard now, its frequencies (a visualizer's): 32 bands,
    log-spaced from 40 Hz to 16 kHz, a byte each (0: -72 dB or less, 255:
    full scale), from the 2048 frames before the card's place. The first
    call starts mediad keeping them: zeros until it has. *)

val play : session -> unit
val pause : session -> unit

val volume : session -> int -> int
(** [volume s level] (0 to 100; -1 asks): the one in use. *)

type state = Idle | Playing | Paused | Ended | Failed of string
  | Seeking  (** a seek waits for the bytes that say its place *)

val status : session -> state * float
(** Its state, and the time played (seconds: the card's clock). *)

val wait : session -> state * float
(** Returns once it has ended or failed: its status then. *)

val close : session -> unit
(** The session ends, its sound at once. *)

val seek : session -> float -> int
(** [seek s t]: the media goes to [t] seconds (clamped to its duration),
    its sound queued dropped, playing or paused as before (an ended media
    paused). The byte offset to feed from next: the end of the bytes fed
    so far, or another place (the bytes held dropped), whose bytes the
    client fetches from there, with a [Range] request. *)

val play_file : ?media:t -> ?start:float -> string -> unit
(** Play a media file (its type from its name, else sniffed), from
    [start] seconds (0): its bytes fed while it plays, from where mediad
    says after the seek; returns when it has played; [Failure] with
    mediad's reason if it cannot. *)

(** {1 Encoding}

    Sound written to a file, encoded by mediad: MP3 (LAME). Each encoding
    has a thread of its own in mediad: what plays does not wait for it, and
    a program may run several at once, one a processor. The samples are
    encoded as given: a change of rate, or the dither from more bits to 16,
    is the program's. *)

type sample =
  | S16  (** 16-bit integers, little-endian *)
  | F32  (** 32-bit floats, little-endian, full scale 1.0 *)

type quality =
  | Variable of int  (** a variable bit rate, from 0 (the best, about 245 kbit/s) to 9 *)
  | Constant of int  (** kbit/s: one of the format's *)

type encoder

val encoder :
  ?media:t -> ?format:string -> ?tags:(string * string) list -> ?quality:quality ->
  sample:sample -> rate:int -> channels:int -> out_channel -> encoder
(** [encoder ~sample ~rate ~channels oc]: what is encoded goes to [oc]
    (binary, and one that can seek), from its place now. [format]: ["mp3"].
    [quality]: [Variable 2] (about 190 kbit/s). [tags], in UTF-8: title,
    artist, album, album_artist, track, date, genre, composer, comment, and
    cover (a JPEG, PNG or GIF file's bytes). MP3 has 1 or 2 channels and the
    rates 8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100 and 48000:
    others are refused ([Ipc.Remote_error], with the reason). *)

val encode : encoder -> string -> unit
(** The next samples, the channels' one after the other; any number of
    whole frames ([Invalid_argument] else). *)

val encoder_end : encoder -> unit
(** No more samples: the file completed (its length written near its
    start), [oc] at its end, flushed, not closed. *)

val encoder_close : encoder -> unit
(** The encoding given up, the file as far as it got. *)
