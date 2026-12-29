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
      Sound.play_file "/home/user/music.wav"         (* returns when played *)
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
  | Input : (int * int * int) request
      (** the microphone's rate and channels (0: none), the process that records *)
  | Record : int -> int request         (** a recording at this rate: its number *)
  | Read : int * int -> (string * int) request
      (** [(recording, frames)]: its next frames, and those lost before them *)
  | Source : int * int * int -> int request
      (** [(rate, channels, frames)]: a microphone a driver offers (uaudiod,
          in C: its ring follows on the same connection); its number *)
  | Wanted : int * int -> int request
      (** [(source, known)]: waits until whether its frames are wanted is no
          longer [known]: 1 or 0 *)
  | Withdraw : int -> unit request      (** the source unplugged *)
  | Input_volume : int -> int request
      (** the microphone's level, 0 to 100 (-1: unchanged): the one in use *)
  | Sink : int -> int request          (** an output a driver offers (a USB speaker): frames *)
  | Pass : string request
      (** a pass for a service that plays on the caller's behalf (mediad, on
          [MYNOS_SOUND]'s: {!Media.open_session} asks it): who first shows
          it opens streams with it, one at a time, while the caller lives *)
  | Open_pass : string * int -> int request  (** [(pass, rate)]: a stream: its number *)
  | Pass_over : string -> unit request  (** the pass and its stream are no more *)
  | Duplex : int -> (int * int * int) request
  | Devices : ((string * int) list * string * string) request
      (** the devices: each one's name and what it does (1 plays, 2 records,
          4 the output now, 8 the input now); the input and output
          preferred (sound.md's 10) *)
  | Prefer : string * string -> unit request
      (** [(input, output)]: preferred by name; [""]: the last offered *)
      (** [period]: a low-latency stream both ways (sound.md's 9): its number, the
          card's rate, the round trip in frames; its rings follow as a shared
          message, and the connection stays (C programs: mynos_sound.h) *)
  | Card : (string * string * (int * int * bool) list) request
      (** the card's name ({!Devices}'s; [""]: none), what was set up on it
          as the log says it, and an HD Audio controller's codecs that were
          asked (vendor and device: [0x10ec, 0x0269]), the one driven [true]
          (hwsupport). A soundd older than 2026-12-29 answers ["unknown
          request"]. *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val name : unit -> string
(** The service: ["sound"], or what [MYNOS_SOUND] says. *)

val connect : unit -> t
(** The sound service; [Mynos.Error] if there is none (no sound card). *)

val call : t -> 'a request -> 'a

val rate : int
(** 22050: a stream's rate unless {!open_stream} is given another. *)

val tone : ?sound:t -> int -> int -> unit
(** [tone hz ms]. *)

val volume : ?sound:t -> int -> int
(** [volume level] (0 to 100; -1 asks): the volume in use. *)

val input_volume : ?sound:t -> int -> int
(** [input_volume level] (0 to 100; -1 asks): the microphone's level in use. *)

val devices : ?sound:t -> unit -> (string * int) list * string * string
(** The devices that play and record (the card's, USB ones'): each one's
    name and what it does: [1] plays, [2] records, [4] the output now, [8]
    the input now; then the input and the output preferred ([""]: none). *)

val card : ?sound:t -> unit -> string * string * (int * int * bool) list
(** {!Card}. *)

val prefer : ?sound:t -> input:string -> output:string -> unit -> unit
(** The input and the output to use, by {!devices}'s names ([""]: the last
    one plugged in, as without a choice), for every program: soundd has
    one mix and one recording at a time. *)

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

(** {2 Recording}

    From the microphone of a virtio sound card (QEMU's, given with
    [MIC=1]), one program at a time; it is on only while one records. *)

val input : ?sound:t -> unit -> int * int * int
(** [(rate, channels, recorder)]: the microphone's, 0 and 0 if there is
    none; the process that records now, or 0. *)

val record : ?sound:t -> int -> stream
(** A recording at that rate (8000 to 96000); {!stop} ends it.
    [Ipc.Remote_error] if there is no microphone or another program
    records. *)

val read : stream -> int -> string * int
(** [read st frames]: the recording's next frames (a second's at most;
    stereo, 16-bit signed little-endian), waited for; and how many were
    lost before them, not read in time (soundd keeps two seconds). *)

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
