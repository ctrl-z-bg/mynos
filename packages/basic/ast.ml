(* MyNOS BASIC: a program as the parser reads it (parser.ml). Names of
   variables, procedures and labels are in small letters (case does not
   count); builtin functions and keywords in capitals. *)

type expr =
  | Lit of Value.t
  | Var of string                       (* x, a$ *)
  | Index of expr * expr                (* l[i] *)
  | Paren of string * expr list         (* a(1, 2): a variable's elements, or a FUNCTION *)
  | Field of expr * string              (* d.key, the key as written *)
  | Builtin of string * expr list       (* LEN(a$), PI *)
  | Neg of expr
  | Not of expr
  | Binop of string * expr * expr       (* + - * / \ ^ MOD = <> < > <= >= AND OR *)
  | List_lit of expr list
  | Dict_lit of (expr * expr) list

type jump = Line_number of int | Label of string

type print_item = Item of expr | Semicolon | Comma

type data_item = Quoted of string | Bare of string

type stmt =
  | Print of print_item list
  | Input of string option * expr list
  | Assign of expr * expr
  | If_line of expr * stmt list * stmt list option
  | If_block of expr
  | Elseif of expr
  | Else
  | End_if
  | Try
  | Catch
  | End_try
  | For of string * expr * expr * expr option
  | For_each of string * expr
  | Next of string option
  | While of expr
  | End_while
  | Exit of string                      (* FOR WHILE SUB FUNCTION *)
  | Goto of jump
  | Gosub of jump
  | On of expr * bool * jump list       (* GOSUB? *)
  | Return of expr option
  | Sub of string * string list
  | End_sub
  | Function of string * string list
  | End_function
  | Global of string list
  | Dim of (string * expr list) list
  | Append of expr * expr
  | Remove of expr * expr
  | Data of data_item list
  | Read of expr list
  | Restore of jump option
  | End
  | Stop
  | Digits of expr
  | Randomize of expr option
  | Call_sub of string * expr list
  | Command of string * expr list       (* the machine's: CLS, COLOR, PSET... *)
  | Ready_command of string * string    (* only at Ready.: RUN, LIST, SAVE... and the rest of the line *)

type line = {
  text_line : int;                      (* in the text, from 1 *)
  number : int option;                  (* its BASIC number *)
  label : string option;
  stmts : stmt list;
  spans : (int * int) list;             (* each statement's bytes in the text: STEP shows it *)
}
