(** Zeta's Z80 assembler (bd mynos-3rsx.2): Zilog mnemonics, the whole
    instruction set (the undocumented halves of IX and IY, SLL, the copies
    of the DD CB forms), and the part of sjasmplus's syntax the runtime and
    the compiler use. A source assembles to the same bytes as
    [sjasmplus --raw] and the same symbols as its [--sym] file.

    Syntax, a statement a line:
    - a label in the first column ([name:] or [name]), [.name] local to the
      last label that is not (an [equ] label counts too);
    - mnemonics and directives in any case: [equ org db dw ds] (and [defb
      defw defs]), [dup]/[edup] and [rept]/[endr], [if]/[else]/[endif],
      [assert e, "text"], [display "text", /D, e, /H, e], [end];
    - comments from [;];
    - numbers: [42], [0x2A], [$2A], [#2A], [2Ah], [0b101010], [%101010],
      ['*'] (a character's code); strings in [db] ("…" with C escapes,
      '…' without);
    - expressions as in C, with [low]/[high], [$] the address of the line,
      true = -1: [|| && | ^ & == != < <= > >= << >> + - * / %], unary [- + ~ !].

    Labels may be used before they are defined; the assembler repeats its
    passes until every value is settled. *)

exception Error of string * int * string
(** [Error (file, line, message)]. *)

type output = {
  bytes : string;                      (** in emission order, [org] gaps not filled *)
  symbols : (string * int) list;       (** every label and [equ], sorted by name *)
  messages : string list;              (** what [display] printed *)
}

val assemble : ?file:string -> ?lax:bool -> string -> output
(** [assemble ~file text]: [file] names the source in errors. [~lax]: a
    word out of range wraps, not an error (a pass that only measures:
    its labels' places). *)

val sym_file : (string * int) list -> string
(** The symbols as sjasmplus writes them: [name: EQU 0x0000ABCD]. *)
