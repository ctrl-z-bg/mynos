(** What an emulated Z80 machine needs around it: a window (its picture
    doubled, its keys, its sound), the service emu/1 (<name><pid>), a
    mode without a window and a benchmark; the command line. The
    machine gives a frame at a time ({!MACHINE}); this does the rest, for
    zxspectrum and msx alike.

    {[
      msx [FILE|GAME]               a window
      msx --headless [FILE|GAME]    no window: the machine and its service
      msx --record OUT [FILE|GAME]  a window; on quitting, OUT has the keys
                                    played (# frames, # input lines: zt test)
      msx --bench N [--no-service] [FILE|GAME]
    ]}

    A GAME is one of the package's (/usr/local/pkg/<program>/games), named
    without its directory or extension. Page Up pauses, Page Down turns
    the sound on and off, Escape quits. *)

type stop = Frame_done | Breakpoint of int | Watch of int * int
(** As the machines' own: a frame done, a breakpoint (before the
    instruction at this PC), a watchpoint (at this PC, this address). *)

(** A drive, as the Media menu shows it: its name ("Microdrive 1"), the
    files it takes (".mdr"), the folder of /home/user/roms/NAME they are
    in ("microdrives"), a new medium's word ("cartridge"; None: none made
    here) *)
type drive = { label : string; exts : string list; dir : string; blank : string option }

module type MACHINE = sig
  type t
  type key

  val program : string
  (** The command's name: its games in /usr/local/pkg/[program]/games. *)

  val service : string
  (** The service's prefix: "msx" makes msx<pid>. *)

  val title : string
  (** The window's. *)

  val hz : t -> float
  (** Frames a second, now (the MSX2's PAL changes them). *)

  val width : int
  val height : int
  (** The picture, before it is doubled: in the window its lines are, and
      its columns [x_scale] times. *)

  val x_scale : int
  (** 2, or 1 for a picture already as wide as a window wants it (an
      MSX2's 512 columns). *)

  val game_exts : string list
  (** The extensions a game of the package's may have: [".rom"]. *)

  val create : unit -> t
  (** The machine, its ROMs found; [Failure] says what is missing. *)

  val machine : t -> string
  (** emu/1's [info]: "MSX1". *)

  val rom_name : t -> string
  val z80 : t -> Z80.t
  val frame : t -> int
  val run_fast : t -> stop
  val run_checked : t -> check:(int -> bool) -> stop
  val step : t -> stop
  val set_watch : t -> (int -> bool -> bool) option -> unit

  val press : t -> key -> bool -> unit
  val set_pad : t -> dirs:int -> buttons:int -> unit
  (** a game controller (gamepad/1): [dirs] up 1, down 2, left 4, right 8;
      [buttons] its buttons, bit 0 the first *)
  val keys_of : string -> key list option
  (** A key the window gives ([Gui]'s held keys: "a", "\027[A"...), as
      the machine's keys; [None]: none of its. *)

  val queue_keys : t -> string -> unit
  (** emu/1's notation; [Failure] for a name it does not know. *)

  val keys_pending : t -> bool
  val key_names : string

  val peek : t -> Emu_proto.space -> int -> int
  val poke : t -> Emu_proto.space -> int -> int -> unit
  val screen : t -> int array
  val set_draw : t -> bool -> unit
  (** Whether the picture is drawn as the machine goes (false: no window
      looks; [screen] makes it when asked). *)

  val changed : t -> bool array
  val screen_text : t -> string

  val cycles : t -> int
  (** T-states since the start: emu/1's [cycles], [profile]. *)

  val debug_output : t -> string
  (** What the program printed on the machine's debug port since the last
      call (an MSX's debugdevice; "" if it has none). *)

  val key_name : key -> string
  (** A key's name in emu/1's notation (recordings). *)

  val keys_named : string -> key list
  (** Names joined by + ("RIGHT+SPACE"), as keys; "" none; [Failure] for
      a name it does not know. *)

  val set_audio : t -> bool -> unit
  val audio_samples : t -> string
  val load : t -> string -> string
  val save_state : t -> string -> unit
  val reset : t -> unit

  val rzx_record : t -> unit
  val rzx_save : t -> string -> int
  val rzx_stop : t -> unit
  (** emu/1's rzx_record, rzx_save (the frames so far), rzx_stop: a
      recording of the input (a Spectrum's RZX); [Failure] on a machine
      without one *)

  val tape_playing : t -> bool
  (** A tape playing (its signal read): the window runs the machine flat
      out meanwhile, its sound dropped, unless F3 asks for real time (a
      loader's stripes and pictures at their true pace); [false] on a
      machine without tapes *)

  val reset_keeps_loaded : bool
  (** After a reset, is what was loaded still there (an MSX's cartridge)
      or gone (a Spectrum's tape)? [info]'s [loaded] says so. *)
  val tapes : bool
  (** It takes tapes (the Media menu's tape entries) *)

  val tape_speeds : bool
  (** Its tapes have speeds to choose (the Spectrum's: instant, fast,
      normal; the MSX's BIOS routines are answered at once) *)

  val state_ext : string
  (** A saved state's extension (".z80", ".state"): the Media menu's. *)

  val recordings : bool
  (** RZX recordings (rzx_record...) work on it *)

  val tape : t -> [ `Play | `Stop | `Rewind ] -> unit
  val tape_status : t -> (int * int * bool) option
  (** The tape in it: its block (from 1), of how many, playing; None: none
      (the Media menu, mynos-cmkg) *)

  val set_instant : t -> bool -> unit
  (** A tape's blocks in the ROM's own timing loaded at once, or every
      block played as a signal (the tape speed: Instant, or Fast and
      Normal) *)

  val options : t -> (string * bool) list
  val set_option : t -> int -> unit
  (** Its choices in the Media menu that need no restart (a Spectrum's
      joystick): their names, the one chosen; option n chosen. [] none. *)

  val interfaces : t -> (string * bool) list
  val set_interface : t -> int -> bool -> unit
  val interface_notice : t -> int -> string list
  (** Its interfaces to attach (a Spectrum's Interface 1, its DivIDE):
      their names, attached; interface n attached or taken off (the
      machine started again) *)

  val drives : t -> drive list
  val drive_status : t -> int -> (string * bool) option
  val drive_insert : t -> int -> string -> unit
  val drive_new : t -> int -> string -> unit
  val drive_eject : t -> int -> unit
  val flush : t -> unit
  (** Its drives, of the interfaces attached (a Spectrum's Microdrives 1
      and 2, its DivIDE's disk; [] none): drive n's medium (its file's
      name, write protected); one put in from a file (written back to
      it), a new one kept in a file, one taken out; the changes written
      back (on quitting) *)
end

module Make (M : MACHINE) : sig
  val main : ?args:string list -> unit -> unit
  (** The command line ([args], by default {!Sys.argv}'s after the
      program), then the window, the headless loop or the benchmark; it
      does not return. *)
end
