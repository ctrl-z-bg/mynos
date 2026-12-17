(* Language models over typed IPC: see llm.mli. The service is llmd
   (services/llm/llmd.ml). *)

(* before tool and chat: their name and max_tokens stay the labels'
   default meaning *)
type profile = {
  name : string;
  api : string;
  model : string;
  images : bool;
  tools : bool;
  context : int;
  max_tokens : int;
  price_in : float;
  price_out : float;
}

type usage = {
  u_profile : string;
  day : int;
  tokens_in : int;
  tokens_out : int;
  spent : float;
  limit_tokens : int;
  limit_cost : float;
}

type block =
  | Text of string
  | Tool_call of { id : string; name : string; input : string }
  | Tool_result of { id : string; content : string; error : bool }
  | Opaque of string
  | Image of { media : string; data : string }

type role = User | Assistant

type message = { role : role; content : block list }

type tool = { name : string; description : string; schema : string }

type chat = {
  profile : string;
  system : string;
  messages : message list;
  tools : tool list;
  max_tokens : int;
}

type stop = End | Tool_use | Max_tokens | Refusal | Other of string

type answer = {
  content : block list;
  stop : stop;
  model : string;
  input_tokens : int;
  output_tokens : int;
}

type bill = {
  cache_read : int;
  cache_written : int;
  cost : float;
}

type _ request =
  | Profiles : (string * string * string) list request
  | Chat : chat -> answer request
  | Models : profile list request
  | Usage : usage list request
  | Chat_for : string * chat -> answer request
  | Billed_chat : chat -> (answer * bill) request
  | Billed_chat_for : string * chat -> (answer * bill) request

let usage_codec =
  Wire.(conv
          (fun (u : usage) ->
             ((u.u_profile, u.day), (u.tokens_in, u.tokens_out, u.spent),
              (u.limit_tokens, u.limit_cost)))
          (fun ((u_profile, day), (tokens_in, tokens_out, spent), (limit_tokens, limit_cost)) ->
             { u_profile; day; tokens_in; tokens_out; spent; limit_tokens; limit_cost })
          (triple (pair (field "profile" string) (field "day" int))
             (triple (field "tokens_in" int) (field "tokens_out" int) (field "spent" float))
             (pair (field "limit_tokens" int) (field "limit_cost" float))))

let block_codec =
  Wire.(variant [
      case ~name:"text" 0 string (fun s -> Text s) (function Text s -> Some s | _ -> None);
      case ~name:"tool_call" 1
        (triple (field "id" string) (field "name" string) (field "input" string))
        (fun (id, name, input) -> Tool_call { id; name; input })
        (function Tool_call { id; name; input } -> Some (id, name, input) | _ -> None);
      case ~name:"tool_result" 2
        (triple (field "id" string) (field "content" string) (field "error" bool))
        (fun (id, content, error) -> Tool_result { id; content; error })
        (function Tool_result { id; content; error } -> Some (id, content, error)
                | _ -> None);
      case ~name:"opaque" 3 string (fun s -> Opaque s) (function Opaque s -> Some s | _ -> None);
      case ~name:"image" 4 (pair (field "media" string) (field "data" string))
        (fun (media, data) -> Image { media; data })
        (function Image { media; data } -> Some (media, data) | _ -> None) ])

let profile_codec =
  Wire.(conv
          (fun (p : profile) ->
             ((p.name, p.api, p.model), (p.images, p.tools, p.context),
              (p.max_tokens, p.price_in, p.price_out)))
          (fun ((name, api, model), (images, tools, context),
                (max_tokens, price_in, price_out)) ->
             { name; api; model; images; tools; context; max_tokens; price_in;
               price_out })
          (triple (triple (field "name" string) (field "api" string) (field "model" string))
             (triple (field "images" bool) (field "tools" bool) (field "context" int))
             (triple (field "max_tokens" int) (field "price_in" float)
                (field "price_out" float))))

let message_codec =
  Wire.(conv (fun m -> (m.role = Assistant, m.content))
          (fun (a, content) -> { role = (if a then Assistant else User); content })
          (pair (field "assistant" bool) (field "content" (list block_codec))))

let tool_codec =
  Wire.(conv (fun (t : tool) -> (t.name, t.description, t.schema))
          (fun (name, description, schema) -> { name; description; schema })
          (triple (field "name" string) (field "description" string)
             (field "schema" string)))

let chat_codec =
  Wire.(conv
          (fun c -> ((c.profile, c.system, c.max_tokens), (c.messages, c.tools)))
          (fun ((profile, system, max_tokens), (messages, tools)) ->
             { profile; system; max_tokens; messages; tools })
          (pair (triple (field "profile" string) (field "system" string)
                   (field "max_tokens" int))
             (pair (field "messages" (list message_codec))
                (field "tools" (list tool_codec)))))

let stop_codec =
  Wire.(variant [
      case ~name:"end" 0 unit (fun () -> End) (function End -> Some () | _ -> None);
      case ~name:"tool_use" 1 unit (fun () -> Tool_use) (function Tool_use -> Some () | _ -> None);
      case ~name:"max_tokens" 2 unit (fun () -> Max_tokens) (function Max_tokens -> Some () | _ -> None);
      case ~name:"refusal" 3 unit (fun () -> Refusal) (function Refusal -> Some () | _ -> None);
      case ~name:"other" 4 string (fun s -> Other s) (function Other s -> Some s | _ -> None) ])

let answer_codec =
  Wire.(conv
          (fun a -> ((a.content, a.stop, a.model), (a.input_tokens, a.output_tokens)))
          (fun ((content, stop, model), (input_tokens, output_tokens)) ->
             { content; stop; model; input_tokens; output_tokens })
          (pair (triple (field "content" (list block_codec)) (field "stop" stop_codec)
                   (field "model" string))
             (pair (field "input_tokens" int) (field "output_tokens" int))))

let bill_codec =
  Wire.(conv
          (fun b -> (b.cache_read, b.cache_written, b.cost))
          (fun (cache_read, cache_written, cost) -> { cache_read; cache_written; cost })
          (triple (field "cache_read" int) (field "cache_written" int) (field "cost" float)))

let billed_codec = Wire.(pair (field "answer" answer_codec) (field "bill" bill_codec))

module Protocol = struct
  let id = "llm/1"
  let summary =
    "Language models (llmd): the profiles configured in /etc/secrets/llm.env, and \
     conversations with them, with tools."
  let requests = Ipc.[
      request ~safe:true 0 "profiles"
        "The model profiles: name, API and model of each, the default first."
        Wire.unit
        Wire.(list (triple (field "name" string) (field "api" string) (field "model" string)));
      request 1 "chat" "A conversation with a model: its answer."
        chat_codec answer_codec;
      request ~safe:true 2 "models"
        "The profiles with what their models can do (images, tools, context, \
         prices), the default first."
        Wire.unit (Wire.list profile_codec);
      request ~safe:true 3 "usage"
        "What each profile has used today (UTC: tokens in and out, the cost from its \
         prices) and its daily limits; first, all the profiles together."
        Wire.unit (Wire.list usage_codec);
      request 4 "chat_for"
        "A chat on another machine's behalf (agentd: a task that machine gave): counted \
         as that machine's use and held to its limit; from this machine's programs only."
        Wire.(pair (field "machine" string) (field "chat" chat_codec)) answer_codec;
      request 5 "billed_chat"
        "A conversation with a model: its answer, and what it cost (of its tokens in, \
         those read from the provider's cache and written to it; the cost from the \
         profile's prices, the cached tokens' own included)."
        chat_codec billed_codec;
      request 6 "billed_chat_for"
        "chat_for, billed as billed_chat."
        Wire.(pair (field "machine" string) (field "chat" chat_codec)) billed_codec ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Profiles -> Wire.write w Wire.int 0
    | Chat c -> Wire.write w Wire.int 1; Wire.write w chat_codec c
    | Models -> Wire.write w Wire.int 2
    | Usage -> Wire.write w Wire.int 3
    | Chat_for (m, c) -> Wire.write w Wire.int 4; Wire.write w Wire.(pair string chat_codec) (m, c)
    | Billed_chat c -> Wire.write w Wire.int 5; Wire.write w chat_codec c
    | Billed_chat_for (m, c) ->
      Wire.write w Wire.int 6; Wire.write w Wire.(pair string chat_codec) (m, c)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Profiles
    | 1 -> Request (Chat (Wire.read r chat_codec))
    | 2 -> Request Models
    | 3 -> Request Usage
    | 4 -> let m, c = Wire.read r Wire.(pair string chat_codec) in Request (Chat_for (m, c))
    | 5 -> Request (Billed_chat (Wire.read r chat_codec))
    | 6 -> let m, c = Wire.read r Wire.(pair string chat_codec) in Request (Billed_chat_for (m, c))
    | n -> raise (Wire.Error (Printf.sprintf "llm: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Profiles -> Wire.(list (triple string string string))
    | Chat _ -> answer_codec
    | Models -> Wire.list profile_codec
    | Usage -> Wire.list usage_codec
    | Chat_for _ -> answer_codec
    | Billed_chat _ -> billed_codec
    | Billed_chat_for _ -> billed_codec
end

module I = Ipc.Make (Protocol)

type t = I.client

let connect ?(service = "llm") () =
  let rec go tries =
    match I.connect service with
    | c -> c
    | exception Mynos.Error _ when tries > 0 -> Mynos.sleep 0.1; go (tries - 1) in
  go 50

let call = I.call

let chat = { profile = ""; system = ""; messages = []; tools = []; max_tokens = 0 }

let user s = { role = User; content = [ Text s ] }

let text (a : answer) =
  String.concat "" (List.filter_map (function Text s -> Some s | _ -> None) a.content)

let image_type s =
  let starts p = String.length s >= String.length p && String.sub s 0 (String.length p) = p in
  if starts "\x89PNG\r\n\x1a\n" then Some "image/png"
  else if starts "\xff\xd8\xff" then Some "image/jpeg"
  else if starts "GIF87a" || starts "GIF89a" then Some "image/gif"
  else if String.length s >= 12 && starts "RIFF" && String.sub s 8 4 = "WEBP"
  then Some "image/webp"
  else None

let cost (p : profile) (a : answer) =
  (float a.input_tokens *. p.price_in +. float a.output_tokens *. p.price_out) /. 1e6

(* an llmd before Billed_chat (mynos-xz8z) does not know request 5:
   Chat, and its cost from the profile's prices in and out *)
let billed ?(machine = "") l c =
  match call l (if machine = "" then Billed_chat c else Billed_chat_for (machine, c)) with
  | r -> r
  | exception Ipc.Remote_error (_, m) when String.starts_with ~prefix:"malformed request" m ->
    let a = call l (if machine = "" then Chat c else Chat_for (machine, c)) in
    let price = match call l Models with
      | ps ->
        (match List.find_opt (fun (p : profile) -> p.name = String.lowercase_ascii c.profile) ps, ps with
         | Some p, _ -> cost p a
         | None, d :: _ when c.profile = "" -> cost d a
         | _ -> 0.)
      | exception _ -> 0. in
    (a, { cache_read = 0; cache_written = 0; cost = price })

let ask ?(profile = "") ?(system = "") l q =
  text (call l (Chat { chat with profile; system; messages = [ user q ] }))

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }

let answer = I.answer
