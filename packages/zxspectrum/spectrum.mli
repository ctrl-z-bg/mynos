(** A ZX Spectrum 48K (doc/decisions/retro-emulators.md, section 4): 16 KB
    of ROM, 48 KB of RAM, the ULA's screen and border, the keyboard, the
    beeper. Frames of 69,888 T-states, the interrupt at their start; the
    memory's and the ports' contention (set_contention). Or a 128K: its two ROMs, eight banks of RAM paged
    through port 0x7FFD (and its second screen, bank 7), the AY on 0xFFFD
    and 0xBFFD, frames of 70,908 T-states. *)

type t

val create : ?if1:string -> ?divide:(unit -> string) -> ?spectranet:((unit -> string) * (string -> unit)) -> rom:string -> unit -> t
(** [rom]: a 48K's 16 KB, or a 128K's two ROMs, 32 KB (128-0 then 128-1);
    [~if1] an Interface 1's ROM (8 KB): the Interface and its Microdrives
    there to be put on; [~divide] the DivIDE's firmware (8 KB: ESXDOS; ""
    none, the DivIDE then never mapping itself), looked for each time the
    DivIDE is attached; [~spectranet] its flash read (128 KB, "" none: the
    card then not starting, its installer to be run) and kept (written by
    its installer, once a second). *)

val interfaces : t -> (string * bool) list
val set_interface : t -> int -> bool -> unit
val interface_notice : t -> int -> string list
(** What to tell the user when interface n is attached (the DivIDE
    without its firmware: where to put it); [] nothing. *)
(** The interfaces to attach, their names and whether attached: the
    Interface 1 (if its ROM was given), the DivIDE; one attached or taken
    off, the machine started again. Off at first: the Interface 1's ROM
    takes every RST 8, the DivIDE's the restarts and the tape's routine,
    which some games do not expect. *)

val set_spectranet : t -> bool -> unit
(** The Spectranet attached (its flash read again) or taken off (its flash
    kept, its sockets closed); the Interface 1 and the DivIDE off (all three
    take RST 8). The machine started again. *)

val set_contention : t -> bool -> unit
val contention : t -> bool
(** Memory and I/O contention (mynos-frmu), on from [create]: the CPU's
    cycles on 0x4000-0x7FFF (a 128K's banks 1, 3, 5, 7 at 0xC000 too), or
    with such an address on its bus, and on the ULA's ports wait while
    the ULA draws the picture, as on the machine (FUSE's timing); off,
    every instruction its T-states alone (as before mynos-frmu). *)

val set_ulaplus : t -> bool -> unit
val ulaplus : t -> bool
(** ULAplus (mynos-4zav.10), on from [create]: ports 0xBF3B and 0xFF3B
    answered, a program's palette of 64 colours shown (Ula's plus_ functions); off,
    the ports nobody's (the floating bus), the Spectrum's own colours.
    A reset or a snapshot loaded turns the palette off. *)

val ulaplus_palette : t -> bool
(** A program turned ULAplus's palette on (and not off since). *)

val reset : t -> unit
val z80 : t -> Z80.t

type stop =
  | Frame_done
  | Breakpoint of int         (** at this PC, before its instruction *)
  | Watch of int * int        (** at this PC, after the instruction that
                                  touched this address *)

val run_fast : t -> stop
(** The rest of the frame, nothing checked per instruction: always
    [Frame_done]. *)

val run_checked : t -> check:(int -> bool) -> stop
(** The rest of the frame, [check pc] before each instruction (true: stop
    there, before it), and the watchpoints' hits; resumable: the next
    call goes on from there. The first instruction is run unchecked, so
    that resuming from a breakpoint does not stop on it again. *)

val step : t -> stop
(** One instruction (and the frame's end, if it reached it). *)

val set_watch : t -> (int -> bool -> bool) option -> unit
(** [Some w]: the CPU's bus becomes one that calls [w addr write] for each
    read (not fetch) and write of memory (true: stop after the
    instruction); [None]: the direct bus again, which costs nothing. *)

val frame : t -> int
(** Frames done since the start. *)

val cycles : t -> int
(** The T-states run since the start (frames times 69888, plus the
    frame's). *)

val debug_output : t -> string
(** What a program wrote on port 0x2F (not the Spectrum's: a debug port
    for tests, as an MSX's debugdevice) since the last call. *)

(** {2 Keys} *)

val press : t -> Keyboard.key -> bool -> unit
(** The window's keys: down or up. *)

val queue_keys : t -> (Keyboard.key list * int) list -> unit
(** emu/1's keys: each group held for its frames, then let go for one
    (six before a group that presses one of its keys again: the ROM
    takes a key again once it was up for a while), by the frames that
    follow; besides the window's. *)

val keys_pending : t -> bool

(** {2 Memory, screen, sound} *)

val peek : t -> Emu_proto.space -> int -> int
val poke : t -> Emu_proto.space -> int -> int -> unit
(** [Cpu]: 0-0xFFFF (writes to the ROM ignored, as the machine does);
    [Ram]: 0-0xBFFF (0x4000 up); [Rom]: 0-0x3FFF, read only
    ([Failure]); [Vram]: [Failure]. *)

val screen : t -> int array
(** 320 x 240 (the border 32 and 24 around 256 x 192), 0xRRGGBB, the
    border by lines, FLASH at its 16 frames. *)

val changed : t -> bool array
(** The rows of [screen] its last call changed (240): the drawer clears
    them as it draws them. *)

val count_tears : t -> bool -> unit
val torn : t -> int
(** Tests: the cells of the last frame's picture the beam caught while
    they were being drawn (Ula.count_tears), once [count_tears t true]. *)

val screen_text : t -> string
(** 24 lines of 32: each 8 x 8 cell compared with the ROM's font
    (0x3D00, characters 32-127), inverse too; [?] for the others. *)

val set_audio : t -> bool -> unit
(** The beeper, off by default: then it costs nothing. *)

val audio_samples : t -> string
(** The frame's sound: 22050 Hz, 16 bits signed little-endian, stereo. *)

(** {2 Files} *)

val load : t -> string -> string
(** A .sna, .z80, .szx, .rzx, .tap or .tzx, by its name: what it was. A
    tape (Tape) plays its signal on EAR (bit 6 of port 0xFE) once the ROM
    wants it, timed in T-states: a loader of its own reads it (a .tzx's
    turbo blocks); its blocks in the ROM's own timing go to LD-BYTES at
    once, through a trap on 0x0556; loading one resets the machine and
    types LOAD "" when the ROM is ready. An .rzx (an input recording, Rzx): its snapshot loaded, then
    its frames played, each its recorded fetches long (the R register's
    increments, the interrupt's not), its port reads answered by the
    recorded values in order, the interrupt at its end: the recorded run,
    whatever this machine's timing; the keys, the joystick and the tape
    not read meanwhile. Played out, the live machine goes on. Another
    load, or a reset, ends it. *)

val rzx_record : t -> unit
(** From now on, a recording (an RZX): the machine as it is (a .z80; this
    frame's interrupt taken first, if it is still to come: a replay's
    frames begin just after theirs), then each frame's fetches and port
    values, as [load] plays them back. A load or a reset ends it. *)

val rzx_recorded : t -> int
(** The frames recorded so far (0: none, or not recording). *)

val rzx_record_save : t -> string -> unit
(** The recording so far, as an .rzx (v0.13, nothing packed); the
    recording goes on. [Failure] if none. *)

val rzx_record_stop : t -> unit

val tape_playing : t -> bool
(** A tape in it, playing (its signal on EAR). *)

val tape_control : t -> [ `Play | `Stop | `Rewind ] -> unit
val tape_status : t -> (int * int * bool) option
(** The tape in it: its block (from 1), of how many, playing. *)

val drives : t -> (string * string list * string * string option) list
val drive_status : t -> int -> (string * bool) option
val drive_insert : t -> int -> string -> unit
val drive_new : t -> int -> string -> unit
val drive_eject : t -> int -> unit
val save_drives : t -> unit
(** The drives of the interfaces attached: Microdrives 1 and 2 (the
    Interface 1, mynos-sae0), the DivIDE's master and slave (mynos-dlo6);
    each its name, the files it takes, their folder, a new medium's word.
    Drive n's medium (its file's name, write protected); one put in (a
    .mdr, a .hdf or raw .img: written back to it), a new unformatted
    cartridge (kept in that file), one taken out; the changes written
    back. *)

val set_instant : t -> bool -> unit
(** Its blocks in the ROM's own timing loaded at once (true, the default),
    or every block played as a signal (the Media menu's tape speed). *)

val rzx_report : t -> string option
(** The recording played (or playing): its frames played of all, the port
    reads past a frame's values and the frames whose values were not all
    read (both 0 when the run kept to the recording), its creator. *)

val load_state : t -> string -> string
(** A state written by [save_state] at a frame's end, to go on from: as
    [load], with the next frame's interrupt still to come and the frame's
    T-state and the CPU's HALT as they were (FILE.ft, written by
    [save_state]). *)

val save_state : t -> string -> unit
(** A .z80 (version 3) or .sna, by its name; and FILE.ft, the frame's
    T-state and the CPU's HALT, for [load_state]. *)

val set_kempston : t -> int -> unit
(** The Kempston joystick alone held so (right 1, left 2, down 4, up 8,
    fire 16), no key with it. *)

type joystick = [ `None | `Kempston | `Cursor | `Sinclair1 | `Sinclair2 ]
val joystick_kinds : joystick list
val joysticks : t -> (string * bool) list
val set_joystick : t -> joystick -> unit
(** The joystick a game controller is ([set_pad]): none; a Kempston
    interface (the default: port 0x1F answered only then); the cursor
    keys (Protek, AGF: 5 6 7 8 and 0); the Interface 2's first (6-0) or
    second (1-5) Sinclair joystick. [joysticks]: their names for the
    Media menu, the one chosen. *)

val set_pad : t -> dirs:int -> fire:bool -> fire2:bool -> unit
(** A game controller held so ([dirs]: up 1, down 2, left 4, right 8): as
    the joystick chosen ([set_joystick]), its second button M (Zeta's
    games' fire2) but with none. *)
