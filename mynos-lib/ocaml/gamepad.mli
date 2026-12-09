(** Game controllers over typed IPC ([gamepad/1]: hidpadd, in C,
    services/hidpad/hidpadd.c; doc/decisions/usb.md): the controllers
    plugged in, and each one's buttons, D-pad and sticks.

    {[
      match Gamepad.first () with
      | Some (g, pad) -> (Gamepad.state g pad).buttons
      | None -> 0                           (* none plugged in *)
    ]} *)

type pad = {
  pad : int;            (** its number, for {!state} *)
  name : string;
  axes : int;           (** sticks and triggers *)
  dpad : bool;
  buttons : int;
}

type state = {
  version : int;        (** moves at each change *)
  pressed : int;        (** the buttons held: bit 0 the first *)
  hat : int;            (** the D-pad: 0 up to 7 clockwise, -1 none *)
  axis : int array;     (** -32767 to 32767, 0 in the middle *)
}

type _ request =
  | Pads : pad list request
  | State : int -> state request
  | Changed : int * int * int -> state request
      (** [(pad, version, timeout)]: the state once it differs from
          [version], or after [timeout] ms (at most 10000) *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** Raises [Mynos.Error] when there is no [gamepad] service (no USB). *)

val call : t -> 'a request -> 'a

val first : unit -> (t * int) option
(** The service and its first controller, if there is one. *)

val state : t -> int -> state

val up : int
val down : int
val left : int
val right : int

val directions : state -> int
(** Where the controller points: [up], [down], [left], [right] or'ed,
    from its D-pad or its first stick (past half way): a pad in digital
    mode, its D-pad on the stick, the same. *)
