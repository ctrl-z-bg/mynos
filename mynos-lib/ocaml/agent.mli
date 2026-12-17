(** The agent: a task in natural language, carried out by a language model
    (module {!Llm}) with tools, step by step (doc/decisions/llm.md, section
    9). The [agent] command and the agent window use it.

    Its tools: [run_command] (a line of sh), [run_ocaml] (a program,
    type-checked by ocamlc against MyNOS's libraries before it runs),
    [ocaml_signature], [read_file], [write_file], [list_directory]
    ([read_file] on a picture, and [screenshot], give a model that takes
    pictures the picture itself: {!Llm.Models}), and
    every request of the typed services given, from their descriptions
    (module {!Tools}), and the tools of the installed packages
    ([/usr/local/pkg/NAME/tool.json]: a command whose words take the tool's
    arguments, "{NAME}"; run without asking if marked "safe"). What changes things (commands, writes, programs,
    requests not marked safe) is done only once [confirm] agrees. The
    event recorder runs during each task (its file: [trace calls FILE]). *)

type event =
  | Task of string                 (** the user's request *)
  | Said of string                 (** the model's text *)
  | Action of string               (** what a tool does: "read /home/user/a",
                                       "run: ls" (once allowed)... *)
  | Result of { text : string; error : bool }   (** a tool's result *)
  | Note of string                 (** the recording, a stop *)

type answer =
  | Yes
  | No
  | All                            (** yes, and to everything after *)
  | Noted of answer * string
      (** an answer with a person's note, given to the model with the
          tool's result: "yes, but leave the .ml files", "no: write it in
          /tmp instead" (approvals/1, mynos-hhmr.7) *)

type t
(** A session: the model, the tools, the conversation so far. *)

type extra = {
  tool : Llm.tool;
  run : emit:(event -> unit) -> confirm:(string -> bool) -> string -> string * bool;
      (** its JSON input: the result, and whether it is an error; [confirm]
          before what changes things *)
}
(** A tool of the program's, beside the agent's own. *)

val string_schema : (string * string) list -> string
(** A tool's input schema: these arguments, strings, with their
    descriptions, all required. *)

val create :
  ?profile:string -> ?services:string list -> ?max_turns:int -> ?trace_file:string ->
  ?yes_to_all:bool -> ?warn:(string -> unit) ->
  ?system:string -> ?record:bool -> ?extra:extra list -> ?machine:string ->
  ?max_tokens:int -> ?max_cost:float -> ?on_behalf:string ->
  ?confine:(string * (string * string) list) -> unit -> t
(** [services]: the typed services it may use (["net"]); [max_turns]: model
    calls per task (20); [trace_file]: [/tmp/agent.trc]. [system]: the
    model's instructions, in place of the agent's; [record]: each task
    under the event recorder (true); [extra]: tools of the program's (see
    module {!Voice}); [machine]: the processor, for its instructions
    ({!Machine.name}; else only 32 or 64 bits). [max_tokens], [max_cost]:
    a task's budget, its model calls' tokens (in and out) and their cost
    from the profile's prices ({!Llm.Models}; 0: none): once one is
    reached the task stops, the tools of the last answer not run.
    [on_behalf]: another machine's name, whose task this is (agentd):
    llmd counts its model calls as that machine's use and holds them to
    its limit ({!Llm.Chat_for}). [confine]: a profile of mountd's and its
    variables ([("task", [("PROJECT", "/home/user/agents/task-3")])],
    agentd's; mynos-ewyy.4): what its tools run, runs confined ([ns -p]),
    where the file services let it reach the profile's folders only; the
    files its tools read, write and list, those folders only too.
    @raise Failure without the language model service, or with a budget in
    money for a profile without prices. *)

val run :
  ?inbox:(unit -> string list) -> t -> emit:(event -> unit) -> confirm:(string -> answer) ->
  string -> int
(** [run a ~emit ~confirm task]: carries the task out, in the conversation
    so far (a follow-up can say "and now..."), telling [emit] what happens
    and asking [confirm] (the action, shown) before what changes things.
    0 once the model answered, 1 if it stopped (an error, a refusal, too
    many calls). [inbox]: the messages for the task that came since it was
    last asked (a note on the board, agent/1's [Tell]), given to the model
    with the next tool's result (one that comes while the model gives its
    last answer is not read). *)

val ocamlc_libraries : string -> string list
(** The arguments that give ocamlc, inside MyNOS, the libraries a
    program's source names: [-noautolink], [mynos.cma], then [unix.cma],
    [threads.cma], [str.cma], [nums.cma], [graphics.cma] when it mentions
    their modules ([Unix], [Thread], [Str], [Num] or [Big_int],
    [Graphics]). The run_ocaml and build_ocaml tools and {!Shell.compile}
    use it. *)

val screenshot : unit -> string * int * int
(** The graphical session's screen as a PNG (display/1's viewer, encoded by
    imaged), with its width and height: the agent's [screenshot] tool.
    @raise Failure without a display or a graphical session. *)

val tokens : t -> int * int
(** In and out, since the session started. *)

val cost : t -> float
(** What its model calls cost since the session started, from the
    profile's prices (0. if they are not said), the cached tokens at
    their own (llmd's bill, {!Llm.billed}). *)

val context : t -> (string * int) list
(** What every model call carries before the conversation, in bytes:
    [("system prompt", n)], then each tool (its name, description and
    schema), in the order the model gets them (mynos-xz8z). A token is
    about 4 bytes of English. *)

val cached : t -> int * int
(** Of its tokens in, those read from the provider's cache and those
    written to it, since the session started (mynos-xz8z). *)

val trace_file : t -> string
(** Where each task's recording is saved. *)

val set_yes_to_all : t -> bool -> unit
val forget : t -> unit
(** A new conversation. *)
