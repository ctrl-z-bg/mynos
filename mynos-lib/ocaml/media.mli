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
      (** [(session, width, height, slots)]: its pictures into the ring
          (a shared message after the request) *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** The media service; [Mynos.Error] if there is none. *)

val call : t -> 'a request -> 'a

val can_play : ?media:t -> string -> string
(** [can_play "audio/ogg; codecs=opus"]: canPlayType's answer. *)

val type_of_name : string -> string
(** The MIME type a file name's extension says (["audio/mpeg"] for
    ["song.mp3"]), or [""]. *)

(** {2 Sessions} *)

type session

val open_session : ?media:t -> ?hint:string -> unit -> session
(** A session for one media, of MIME type [hint] ([""], the default:
    mediad sniffs it from its bytes). *)

val feed : session -> string -> unit
(** The media's next bytes. *)

val end_of_data : session -> unit
(** All its bytes have been fed. *)

val route : session -> int -> unit
(** [route s node]: the media's sound into the Web Audio graph, through
    webaudio/1's MediaElementAudioSourceNode [node] (0: to soundd again).
    The session's owner (Ariadne) routes it, for a page's script. *)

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
