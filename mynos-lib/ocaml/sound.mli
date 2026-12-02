(** Sound, over typed IPC with the service [sound] (soundd,
    services/sound): streams of samples, mixed and played by a Sound
    Blaster 16 (or HDMI, on a Raspberry Pi 4), tones, the volume.
    Protocol ["sound/1"].

    The card plays 44100 Hz. A stream's samples are stereo, 16-bit signed
    little-endian, at the stream's rate: {!rate} (22050) by default, or
    the one given to {!open_stream}; soundd resamples them to the card's.
    {!play_file} plays a WAV file at its own rate.

    {[
      Sound.tone 440 200;                       (* a beep *)
      Sound.play_file "/disk/music.wav"         (* returns when played *)
    ]} *)

type _ request =
  | Info : (int * int) request          (** the rate and the channels *)
  | Open : int request                  (** a stream: its number *)
  | Write : int * string -> unit request
      (** samples for a stream; waits while it holds more than a second *)
  | Close : int -> unit request         (** it ends once played; waits until then *)
  | Stop : int -> unit request          (** it ends at once *)
  | Tone : int * int -> unit request    (** [(hz, ms)]: a square wave *)
  | Volume : int -> int request         (** 0 to 100, -1 unchanged: the volume *)
  | Open_at : int -> int request        (** a stream at this rate: its number *)
  | Stream_volume : int * int -> int request  (** [(stream, level)]: its own volume *)
  | Position : int -> (int * int) request
      (** a stream's frames played by the card, and those it still holds *)
  | Output : (int * int) request        (** the card's rate and channels *)
  | Open_shared : int * int -> int request
      (** [(rate, frames)]: a stream through a ring shared with soundd; the
          ring follows as a shared message (C programs: mynos_sound.h) *)
  | Wait : int * int -> unit request
      (** [(stream, frames)]: a shared stream: until its ring holds no more *)
  | Pause : int * bool -> unit request
      (** [(stream, paused)]: not mixed, its position kept; or mixed again *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** The sound service; [Mynos.Error] if there is none (no sound card). *)

val call : t -> 'a request -> 'a

val rate : int
(** 22050: a stream's rate unless {!open_stream} is given another. *)

val tone : ?sound:t -> int -> int -> unit
(** [tone hz ms]. *)

val volume : ?sound:t -> int -> int
(** [volume level] (0 to 100; -1 asks): the volume in use. *)

(** {2 Streams} *)

type stream

val open_stream : ?sound:t -> ?rate:int -> unit -> stream
(** A stream at [rate] samples a second (8000 to 96000; {!rate} by
    default). *)

val write : stream -> string -> unit
(** Samples, stereo 16-bit at the stream's rate; waits while the stream
    holds more than a second. *)

val stream_volume : stream -> int -> int
(** [stream_volume st level] (0 to 100; -1 asks): the stream's own volume,
    before the mix's. *)

val position : stream -> int * int
(** [(played, queued)]: the stream's frames the card has played (the clock
    of what it plays, to within a few milliseconds), and those written but
    not played yet. *)

val close : stream -> unit
(** The stream ends once what it holds has played: returns then. *)

val stop : stream -> unit

(** {2 WAV files} *)

type wav = { channels : int; wav_rate : int; bits : int; data : string }
(** PCM (format 1), 8 or 16 bits, mono or stereo: [data] is its samples. *)

val read_wav : string -> wav
(** The contents of a WAV file; [Failure] if it is not one this reads. *)

val convert : wav -> int -> int -> string
(** [convert w first count]: [count] output frames from frame [first] (at
    {!rate}) of [w], as the output takes them; fewer at its end. *)

val frames : wav -> int
(** Its length, in output frames. *)

val play_file : ?sound:t -> string -> unit
(** Play a WAV file at its own rate, a second at a time; returns when it
    has played. *)
