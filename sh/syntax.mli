(** The shell's language, read (POSIX sh's, the part scripts use): a text
    becomes a tree, which {!Script} runs. *)

type word = part list

and part =
  | Lit of string                      (* quoted text *)
  | Pat of string                      (* unquoted text: * ? [...] match *)
  | Param of string * op * bool        (* $NAME, ${NAME...}; between double quotes *)
  | Command of program * bool          (* $(...), `...` *)
  | Arith of word * bool               (* $((...)) *)

and op =
  | Plain
  | Length                             (* ${#NAME} *)
  | Default of bool * word             (* ${NAME:-word}; the bool: with the colon *)
  | Assign of bool * word              (* := *)
  | Error of bool * word               (* :? *)
  | Alternative of bool * word         (* :+ *)
  | Cut of bool * bool * word          (* # ## % %%: from the end, the longest *)

and redirection = { fd : int; kind : kind }

and kind =
  | From of word                       (* < *)
  | To of word                         (* > *)
  | Append of word                     (* >> *)
  | Same of word                       (* >&1, <&0 *)
  | Here of word ref                   (* << *)

and command =
  | Simple of (string * word) list * word list * redirection list
  | If of (program * program) list * program
  | While of bool * program * program          (* true: until *)
  | For of string * word list option * program
  | Case of word * (word list * program) list
  | Group of program
  | Subshell of program
  | Function of string * command * string      (* and its text *)
  | Redirected of command * redirection list

and pipeline = { negated : bool; commands : command list;
                 texts : string list;            (* of each *)
                 text : string }                 (* of them all *)

and connector = Seq | And | Or

(* a pipeline, how it follows the one before; "&" ends the whole chain of
   && and || before it: those of one chain share it *)
and item = { first : pipeline; rest : (connector * pipeline) list;
             background : bool; all : string }

and program = item list

exception Syntax of string
exception Incomplete of string         (* the text ends inside this *)

val is_name_start : char -> bool
val is_digit : char -> bool
val is_name_char : char -> bool
val is_name : string -> bool

val parse : string -> program
(** A whole text. Raises {!Syntax}, or {!Incomplete} if it ends inside a
    construct (at the prompt, more lines are asked for). *)
