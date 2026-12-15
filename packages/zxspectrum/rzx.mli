(** RZX, the Spectrum's input recordings (Ramsoft's format, v0.12 and
    v0.13: https://worldofspectrum.net/RZXformat.html): a snapshot, then
    each frame's fetches (the R register's increments up to its interrupt,
    the interrupt's acknowledge not counted) and the values its IN
    instructions read, in order. Played back, a frame runs that many
    fetches with those values for its port reads, then its interrupt: the
    run is the recorded one, whatever the emulator's timing. *)

type frame = {
  fetches : int;      (** till the frame's interrupt *)
  ins : string;       (** the port reads' values, in order *)
}

type t = {
  creator : string;                     (** the recording emulator's name and version *)
  snapshot : (string * string) option;  (** its extension (lower case: "z80", "sna", "szx"), its bytes *)
  frames : frame array;                 (** the first input block's and those after it, up to another snapshot *)
  tstates : int;                        (** the T-states into the frame at its start (the first input block's) *)
}

val read : string -> t
(** A file's contents. [Failure] if not an RZX, or one this reads not:
    an external snapshot, encrypted frames. Compressed blocks are
    unpacked (zlib). A frame marked a repeat (IN count 65535) gets the
    values of the one before. *)
