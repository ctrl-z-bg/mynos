(** MyNOS BASIC's numbers (doc/decisions/basic.md, "Numbers"): exact
    (integers without limit, fractions) as long as they can be, an
    approximation (a double) where they cannot, marked [~] when printed.

    The interpreter reaches numbers only through this module: Num is
    behind it today, and can be replaced without touching the rest. Each
    exact result is checked against {!quota}, so that one operation is
    always short and Esc is felt at once. *)

type t = Exact of Num.num | Approx of float

exception Error of string
(** A message as the user reads it: ["Division by zero"]. *)

val quota : int ref
(** The digits a numerator or a denominator may have (10 000). *)

val digits : int ref
(** The decimals {!to_string} shows of a fraction that goes on (10:
    [DIGITS]). *)

val set_check : (unit -> unit) -> unit
(** What is called in the long loops (powers, printing), in this domain
    (each task of a program has its own): it raises to stop them (Esc). *)

val copy : t -> t
(** A copy sharing nothing mutable with its number: for a message to
    another task (an OCaml domain). *)

val zero : t
val one : t
val of_int : int -> t
val of_float : float -> t
(** [Approx], checked: an infinity or a NaN is an error. *)

val is_zero : t -> bool
val is_integer : t -> bool
val is_exact : t -> bool

(** {1 Arithmetic} *)

val add : t -> t -> t
val sub : t -> t -> t
val mul : t -> t -> t
val div : t -> t -> t
val neg : t -> t
val pow : t -> t -> t
val int_div : t -> t -> t
(** [a \ b], [INT(a / b)]. *)

val modulo : t -> t -> t
(** [a MOD b], [a - b * INT(a / b)]. *)

val compare : t -> t -> int
(** By the exact values: an approximation by the fraction it is. *)

val equal : t -> t -> bool

(** {1 Functions} *)

val floor : t -> t
val fix : t -> t
val round : t -> t
val round_to : t -> int -> t
val abs : t -> t
val sgn : t -> t
val sqr : t -> t
val func : string -> t -> t
(** ["SIN"], ["COS"], ["TAN"], ["ATN"], ["LOG"], ["EXP"]. *)

val pi : t
val approx : t -> t
val exact : t -> t
val close : t -> t -> t -> bool
val bit : string -> t -> t -> t
(** ["AND"], ["OR"], ["XOR"], on integers not below zero. *)

(** {1 Conversions} *)

val to_int : string -> t -> int
(** An integer that fits an [int]; [to_int what x] names [what] in the
    error ("Index", "Count"). An approximation that is an integer is
    taken. *)

val to_int_round : t -> int
(** To the nearest integer (graphics' coordinates), saturated. *)

val to_float : t -> float

val to_string : t -> string
(** As PRINT writes it: [3.3333333333…], [~1.4142135623731]. *)

val frac_string : t -> string
(** [10/3]. *)

val decimal_string : t -> string option
(** Its exact decimal writing ([0.125]), if it has one: JSON. *)

val of_string : string -> t option
(** A number as a program or VAL writes it: [12], [-0.5], [1E3], [.5],
    [&HFF], [&B1010], [10/3]; spaces around. *)
