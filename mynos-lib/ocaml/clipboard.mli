(** The clipboard: a service of its own ([clipboard], services/clipboard),
    so that what one program copies another pastes (the text boxes of
    {!Textarea}, {!Gui}'s fields, Files, the [clip] command, the agent).
    Protocol ["clipboard/1"]: a text, files or a picture, and what was
    copied before. *)

type item =
  | Text of string
  | Files of { paths : string list; cut : bool }
      (** their whole paths; [cut]: whoever pastes moves them *)
  | Picture of string          (** a PNG file's bytes *)

(** One of the {!History}. *)
type copied = {
  id : int;
  kind : string;               (** ["text"], ["files"], ["picture"] *)
  summary : string;            (** a text's first words, the files' names *)
  size : int;                  (** in bytes *)
}

type _ request =
  | Get : string request
      (** the text copied last ([""]: none, or a picture; files: their
          paths, one a line) *)
  | Set : string -> unit request      (** copy a text *)
  | Get_item : item option request    (** what was copied last *)
  | Set_item : item -> unit request
  | History : copied list request
      (** what was copied, the last first: 20 at most, 8 MB in all. Files
          that were cut are not kept once something else is copied. *)
  | Choose : int -> unit request      (** one of them, copied again *)
  | Forget : unit request             (** all of it, the last too *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
val serve : string -> handler -> 'b
(** The service's side (services/clipboard). *)

val name : unit -> string
(** The service: ["clipboard"], or what [MYNOS_CLIPBOARD] says (the
    clipboard of the screen that [MYNOS_DISPLAY]'s windows are on). *)

val call : 'a request -> 'a
(** @raise Ipc.Remote_error (too large, no such number), [Mynos.Error]
    without the service. *)

val get : unit -> string
(** What was copied last, as text; [""] without the service. *)

val set : string -> unit
(** Copy a text (the service keeps up to 1 MB); nothing without the
    service. *)
