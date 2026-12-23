(** console/1, the protocol of the consoles (mynos-lib/include/
    mynos_console.h): consoled, the text console, and the console service
    of each terminal window (gui/terminal.ml). Programs use them through the
    standard library (libmynos speaks it for them: read on fd 0, write on
    fds 1 and 2 of a terminal window, termios, Ctrl-C). *)

type _ request =
  | Read : int -> string request
      (** max: a line (line mode), keys (raw mode); [""] at the end *)
  | Mode : int * int * int -> unit request
      (** mode ({!canon}, {!echo}, {!nosig}), VMIN, VTIME *)
  | Keymap : int -> int request
      (** {!layout_us}, {!layout_it}, or -1: the layout in use *)
  | Write : string -> unit request
  | Foreground : int -> unit request
      (** the program the caller waits for (0: none): Ctrl-C ends it and all
          it started, Ctrl-Z stops them; a stopped one goes on. [-N]: process
          group N, of the caller's session ([tcsetpgrp]) *)
  | Size : (int * int) request
      (** the screen's columns and rows (a terminal window's change) *)
  | Ready : bool request
      (** whether a [Read] would answer at once: input, or its end, is
          waiting (libmynos's [poll] and [select] on fd 0) *)
  | Front : int request
      (** who is in front, as [Foreground] was told: a pid, [-N], 0 *)

val canon : int
val echo : int
val nosig : int
val rawout : int
(** output as written: LF moves down only (termios without OPOST or ONLCR);
    without it a terminal writes LF as CR LF, as a tty would *)
val layout_us : int
val layout_it : int

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type client
val connect : ?service:string -> unit -> client
(** "console" by default (consoled). *)

val call : client -> 'a request -> 'a

(** {1 Services that answer later} (a read waits for keys) *)

val decode : string -> (Protocol.packed, string) result
val reply : 'a request -> 'a -> string
val error_reply : string -> string

val size : unit -> int * int
(** This program's console's columns and rows (its terminal window's, as
    it is now); 80 x 25 if it cannot say. *)
