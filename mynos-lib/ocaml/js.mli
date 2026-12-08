(** JavaScript, over typed IPC with the service [js] (jsd, services/js, in
    C with QuickJS-ng): contexts of their own (a page's), code run in
    them, what [console] printed. Protocol ["js/1"].

    {[
      let c = Js.create () in
      let r = Js.eval c "console.log('hi'); 6 * 7" in
      r.Js.value;                         (* "42" *)
      r.console;                          (* "hi\n" *)
      Js.destroy c
    ]}

    A context's memory is limited (64 MB), its stack too, and a run stops
    after 5 s with an exception. *)

type _ request =
  | Create : string -> int request              (** a new context, the DOM's service (or ""): its number *)
  | Eval : int * string * string -> (bool * string * string) request
      (** [(context, code, name)]: ended without an exception, the value
          (or the exception and its stack), what console printed *)
  | Destroy : int -> unit request
  | Realm : int -> int request
      (** a context in another's runtime: their objects pass between them *)
  | Call : int * string * string -> (bool * string * string) request
      (** [(context, entry, args)]: the context's entry (its global's
          property of that private name) called with the arguments the
          array literal [args] makes; as [Eval] *)
  | Sweep : unit request
      (** the contexts of programs that have ended freed now, their media
          at mediad too (jsd's main thread asks it when it sees one gone) *)
  | Contexts : int request
      (** how many are open, those of ended programs freed first *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : unit -> t
(** The JavaScript service; [Mynos.Error] if there is none. *)

val call : t -> 'a request -> 'a

val contexts : ?timeout:float -> unit -> int
(** How many contexts are open, every program's: 0, nobody uses the service.
    @raise Mynos.Error if there is none, or no answer in [timeout] seconds (a
    script is running). *)

type context = { js : t; id : int }

val create : ?js:t -> ?dom:string -> unit -> context
(** A context; with [dom], the name of a service of protocol ["dom/1"]
    (one request, [call (op, args)] to a list of strings): its global
    [__dom(op, ...args)] calls it, and throws its errors. *)

type result = {
  ok : bool;             (** no exception *)
  value : string;        (** the value (a string as it is, an object as JSON), or the exception *)
  console : string;      (** what console printed, a line each call *)
}

val eval : ?name:string -> context -> string -> result
(** Run a script in the context ([name]: its file, for the stack). *)

val run : context -> string -> string -> result
(** [run c entry args]: the entry [entry] (a function the context's
    scripts put on its global under [__private(entry)], a name no other
    script sees) called with the arguments the array literal [args]
    makes (["[1, \"a\"]"]); its name, the stack's file. *)

val destroy : context -> unit
(** Free a context. Waits while the service has too many requests waiting. *)

val realm : context -> context
(** A new context in [c]'s runtime (a realm of the same agent, as a
    same-origin frame's window is its parent's): the two reach each
    other's global through [__realmGlobal(id)]. Its DOM service is [c]'s. *)
