(** Language models, over typed IPC with the service [llm] (llmd,
    services/llm). Protocol ["llm/1"]; doc/decisions/llm.md.

    {[
      let l = Llm.connect ();;
      Llm.call l Llm.Profiles;;            (* [("claude", "anthropic", ...)] *)
      Llm.ask l "Which year was OCaml born?";;
      let a = Llm.call l (Llm.Chat { Llm.chat with
                                     messages = [ Llm.user "Hello" ] });;
      Llm.text a;;
    ]}

    The models are configured in [/etc/secrets/llm.env] (profiles: an API, a
    model, a key); without it, every call fails with ["no model
    configured: ..."]. A provider's error (a bad key, a rate limit) is the
    call's {!Ipc.Remote_error}. *)

type profile = {
  name : string;
  api : string;        (** ["anthropic"] or ["openai"] *)
  model : string;
  images : bool;       (** its model takes images ({!Image} blocks) *)
  tools : bool;        (** its model calls tools *)
  context : int;       (** its context window, in tokens; 0: not said *)
  max_tokens : int;    (** the longest answer it is asked for *)
  price_in : float;    (** the price of a million tokens in; 0.: not said *)
  price_out : float;   (** and out, in the configuration's currency *)
}
(** A profile, and what its model can do, as [/etc/secrets/llm.env] says
    (doc/decisions/llm.md). Defined before [tool] and [chat], whose
    [name] and [max_tokens] stay the labels' default meaning. *)

type usage = {
  u_profile : string;     (** [""]: all the profiles *)
  day : int;              (** days since 1970, UTC *)
  tokens_in : int;
  tokens_out : int;
  spent : float;          (** from the profiles' prices *)
  limit_tokens : int;     (** in and out together, a day; 0: none *)
  limit_cost : float;     (** a day; 0.: none *)
}
(** A day's use of a profile, as llmd counts it in [/home/user/llm.usage], and
    the limits [/etc/secrets/llm.env] sets ([LLM_<NAME>_DAY_TOKENS],
    [LLM_<NAME>_DAY_COST], [LLM_DAY_COST]): a request past one is refused. *)

type block =
  | Text of string
  | Tool_call of { id : string; name : string; input : string }
      (** the model calls a tool: [input] is a JSON object *)
  | Tool_result of { id : string; content : string; error : bool }
      (** the result of the call [id], sent back in a [User] message *)
  | Opaque of string
      (** a block of the provider's own (Claude's thinking), as JSON: give
          it back unchanged in the next request of a conversation *)
  | Image of { media : string; data : string }
      (** a picture, in a [User] message: [media] its type
          (["image/png"], ["image/jpeg"], ["image/gif"] or ["image/webp"]),
          [data] its bytes. Right after a [Tool_result] it belongs to that
          result (a tool that answers with a picture). Only a profile whose
          model takes images ({!Models}) gets it: llmd refuses it for the
          others rather than drop it. *)

type role = User | Assistant

type message = { role : role; content : block list }

type tool = {
  name : string;
  description : string;
  schema : string;     (** a JSON Schema of its input (an object) *)
}

type chat = {
  profile : string;    (** [""]: the default one *)
  system : string;     (** [""]: none *)
  messages : message list;
  tools : tool list;
  max_tokens : int;    (** 0: the profile's (16000 unless set) *)
}

type stop =
  | End                (** the model finished its answer *)
  | Tool_use           (** it waits for the results of its tool calls *)
  | Max_tokens         (** cut at [max_tokens] *)
  | Refusal            (** it declined *)
  | Other of string

type answer = {
  content : block list;
  stop : stop;
  model : string;      (** the model that answered *)
  input_tokens : int;  (** the whole prompt, cached parts included *)
  output_tokens : int;
}

type bill = {
  cache_read : int;     (** of the answer's [input_tokens], read from the
                            provider's cache *)
  cache_written : int;  (** and written to it *)
  cost : float;         (** the answer's cost, from the profile's prices:
                            in, out, and the cached tokens' own
                            ([LLM_<NAME>_PRICE_CACHE_READ], [_WRITE]); 0. if
                            not said *)
}
(** What an answer cost (mynos-xz8z). *)

type _ request =
  | Profiles : (string * string * string) list request
      (** [(name, api, model)] of each profile, the default first *)
  | Chat : chat -> answer request
  | Models : profile list request
      (** the profiles with what their models can do, the default first *)
  | Usage : usage list request
      (** what each profile has used today (UTC), and its limits; the
          first line, of profile [""], is all of them together *)
  | Chat_for : string * chat -> answer request
      (** [(machine, chat)]: a chat on another machine's behalf, counted as
          its use ("PROFILE@MACHINE") and held to its limit
          (LLM_<NAME>_REMOTE_DAY_COST): agentd's, for a task that machine
          gave (mynos-hhmr.10). Refused from another machine. *)
  | Billed_chat : chat -> (answer * bill) request
      (** [Chat], and what it cost: the cached tokens counted and priced
          apart (mynos-xz8z). A new request, so that [Chat]'s reply stays
          what installed programs read: see {!billed}. *)
  | Billed_chat_for : string * chat -> (answer * bill) request
      (** [Chat_for], billed. *)

module Protocol : Ipc.PROTOCOL with type 'a request = 'a request

type t

val connect : ?service:string -> unit -> t
(** Waits up to 5 s for the service to be registered. *)

val call : t -> 'a request -> 'a

val chat : chat
(** An empty chat, to fill: [{ Llm.chat with messages = [...] }]. *)

val user : string -> message
(** A [User] message of one [Text]. *)

val text : answer -> string
(** The [Text] blocks of an answer, joined. *)

val image_type : string -> string option
(** The type of a picture's bytes, from their first bytes:
    [Some "image/png"], ["image/jpeg"], ["image/gif"], ["image/webp"], or
    [None]. *)

val cost : profile -> answer -> float
(** What an answer cost, from the profile's prices (0. if not said). *)

val billed : ?machine:string -> t -> chat -> answer * bill
(** A chat and its bill: [Billed_chat], or [Billed_chat_for] on behalf of
    [machine]. From an llmd older than these, [Chat] (or [Chat_for]) and
    a bill without the cache, its cost from {!Models}' prices. *)

val ask : ?profile:string -> ?system:string -> t -> string -> string
(** One question, one answer's text. *)

type handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

val answer : ?caller:Ipc.caller -> handler -> string -> string
(** The service's side: the reply to a request message (see llmd). *)
