(* llmd: language models as a service (doc/decisions/llm.md). Protocol
   "llm/1" (mynos-lib/ocaml/llm.ml), registered as "llm".

     llmd.byte [CONFIG]          CONFIG: /etc/secrets/llm.env by default

   The configuration is a .env file of profiles (llm.env.example at the
   root of MyNOS's sources), read again at every request. Each profile
   speaks one of two HTTP APIs: "anthropic" (Claude's Messages API) or
   "openai" (Chat Completions: OpenAI, vLLM, Ollama, llama.cpp...). The
   requests go out through Http (and netd, with TLS for https://); keys and
   URLs stay here. A few domains serve requests at once: an answer takes
   seconds. *)

let config_path =
  if Array.length Sys.argv > 1 then Sys.argv.(1) else "/etc/secrets/llm.env"

(* to the kernel log, as the other services: not to the screen *)
let log fmt = Printf.ksprintf (fun s -> Mynos.log ("llmd: " ^ s)) fmt

(* --- the configuration --- *)

type profile = {
  name : string;
  api : string;                 (* "anthropic" | "openai" *)
  model : string;
  key : string;
  url : string;                 (* the API's base, with /v1, no final / *)
  max_tokens : int;
  effort : string;              (* "": the model's default *)
  fallbacks : string;           (* "": none *)
  images : bool;                (* its model takes images *)
  tools : bool;                 (* its model calls tools *)
  context : int;                (* tokens; 0: not said *)
  price_in : float;             (* a million tokens; 0.: not said *)
  price_out : float;
  price_cache_read : float;     (* a million tokens read from the cache;
                                   not said: price_in *)
  price_cache_write : float;    (* written to it; not said: price_in *)
  day_tokens : int;             (* a day, in and out; 0: no limit *)
  day_cost : float;             (* a day; 0.: no limit *)
  remote_day_cost : float;      (* each other machine's, a day; 0.: no limit
                                   of its own (the profile's still holds) *)
}

(* NAME=value lines: "#" comments, "export " allowed, values in quotes or
   not (then a " #" ends them), ${NAME} replaced by an earlier value *)
let parse_env text =
  let vars = ref [] in
  let expand v =
    let b = Buffer.create (String.length v) in
    let n = String.length v in
    let rec go i =
      if i >= n then ()
      else if v.[i] = '$' && i + 1 < n && v.[i + 1] = '{' then
        match String.index_from_opt v i '}' with
        | Some j ->
          let name = String.sub v (i + 2) (j - i - 2) in
          Buffer.add_string b
            (Option.value (List.assoc_opt name !vars) ~default:"");
          go (j + 1)
        | None -> Buffer.add_char b v.[i]; go (i + 1)
      else (Buffer.add_char b v.[i]; go (i + 1)) in
    go 0; Buffer.contents b in
  let value raw =
    let raw = String.trim raw in
    let n = String.length raw in
    if n >= 2 && raw.[0] = '\'' && raw.[n - 1] = '\'' then String.sub raw 1 (n - 2)
    else if n >= 2 && raw.[0] = '"' && raw.[n - 1] = '"' then expand (String.sub raw 1 (n - 2))
    else
      let cut = ref n in
      for i = n - 1 downto 1 do
        if raw.[i] = '#' && (raw.[i - 1] = ' ' || raw.[i - 1] = '\t') then cut := i
      done;
      expand (String.trim (String.sub raw 0 !cut)) in
  List.iter (fun line ->
      let line = String.trim line in
      let line =
        if String.length line > 7 && String.sub line 0 7 = "export " then
          String.trim (String.sub line 7 (String.length line - 7)) else line in
      if line <> "" && line.[0] <> '#' then
        match String.index_opt line '=' with
        | Some i ->
          let name = String.trim (String.sub line 0 i) in
          let v = value (String.sub line (i + 1) (String.length line - i - 1)) in
          vars := (name, v) :: List.remove_assoc name !vars
        | None -> ())
    (String.split_on_char '\n' text);
  List.rev !vars

let fields = [ "API"; "MODEL"; "KEY"; "URL"; "MAX_TOKENS"; "EFFORT"; "FALLBACKS";
               "IMAGES"; "TOOLS"; "CONTEXT"; "PRICE_IN"; "PRICE_OUT"; "PRICE_CACHE_READ";
               "PRICE_CACHE_WRITE"; "DAY_TOKENS"; "DAY_COST"; "REMOTE_DAY_COST" ]

(* the profiles, the default first *)
let profiles_of vars =
  let prefix = "LLM_" in
  let names = ref [] in
  List.iter (fun (k, _) ->
      let lk = String.length k in
      if lk > 4 && String.sub k 0 4 = prefix then
        (* the longest field it ends with: LLM_X_REMOTE_DAY_COST is X's
           REMOTE_DAY_COST, not X_REMOTE's DAY_COST *)
        match List.filter (fun f ->
            let lf = String.length f in
            lk > 4 + lf + 1 && String.sub k (lk - lf - 1) (lf + 1) = "_" ^ f) fields
              |> List.sort (fun a b -> compare (String.length b) (String.length a)) with
        | f :: _ ->
          let name = String.sub k 4 (lk - 4 - String.length f - 1) in
          if not (List.mem name !names) then names := name :: !names
        | [] -> ())
    vars;
  let get name f = Option.value (List.assoc_opt ("LLM_" ^ name ^ "_" ^ f) vars) ~default:"" in
  let profile name =
    let api = String.lowercase_ascii (get name "API") in
    if api <> "anthropic" && api <> "openai" then
      failwith (Printf.sprintf "%s: LLM_%s_API must be anthropic or openai, not %S"
                  config_path name api);
    let model = get name "MODEL" in
    if model = "" then failwith (Printf.sprintf "%s: LLM_%s_MODEL is missing" config_path name);
    let url = match get name "URL" with
      | "" -> if api = "anthropic" then "https://api.anthropic.com/v1"
        else "https://api.openai.com/v1"
      | u -> u in
    let url =
      if String.length url > 0 && url.[String.length url - 1] = '/'
      then String.sub url 0 (String.length url - 1) else url in
    let max_tokens = match int_of_string_opt (get name "MAX_TOKENS") with
      | Some n when n > 0 -> n | _ -> 16000 in
    let yes_no f default =
      match String.lowercase_ascii (get name f) with
      | "" -> default
      | "yes" | "true" | "1" -> true
      | "no" | "false" | "0" -> false
      | v -> failwith (Printf.sprintf "%s: LLM_%s_%s must be yes or no, not %S"
                         config_path name f v) in
    let number f of_string zero =
      match get name f with
      | "" -> zero
      | v -> match of_string v with
        | Some n when n >= zero -> n
        | _ -> failwith (Printf.sprintf "%s: LLM_%s_%s is not a number: %S"
                           config_path name f v) in
    let price_in = number "PRICE_IN" float_of_string_opt 0. in
    (* Claude's models all take images; of the others, only those said to *)
    { name = String.lowercase_ascii name; api; model; key = get name "KEY"; url;
      max_tokens; effort = get name "EFFORT"; fallbacks = get name "FALLBACKS";
      images = yes_no "IMAGES" (api = "anthropic"); tools = yes_no "TOOLS" true;
      context = number "CONTEXT" int_of_string_opt 0;
      price_in; price_out = number "PRICE_OUT" float_of_string_opt 0.;
      price_cache_read = (match get name "PRICE_CACHE_READ" with
          | "" -> price_in | _ -> number "PRICE_CACHE_READ" float_of_string_opt 0.);
      price_cache_write = (match get name "PRICE_CACHE_WRITE" with
          | "" -> price_in | _ -> number "PRICE_CACHE_WRITE" float_of_string_opt 0.);
      day_tokens = number "DAY_TOKENS" int_of_string_opt 0;
      day_cost = number "DAY_COST" float_of_string_opt 0.;
      remote_day_cost = number "REMOTE_DAY_COST" float_of_string_opt 0. } in
  let all = List.rev_map profile !names in
  let default = String.lowercase_ascii
      (Option.value (List.assoc_opt "LLM_DEFAULT" vars) ~default:"") in
  match List.partition (fun p -> p.name = default) all with
  | [ d ], rest -> d :: rest
  | _ -> all

let no_config () =
  failwith ("no model configured: write " ^ config_path
            ^ " (see llm.env.example in MyNOS's sources)")

(* the profiles, and LLM_DAY_COST: all of them together, a day *)
let load_all () =
  match In_channel.with_open_bin config_path In_channel.input_all with
  | exception Sys_error _ -> no_config ()
  | text ->
    let vars = parse_env text in
    match profiles_of vars with
    | [] -> no_config ()
    | ps ->
      let total = match List.assoc_opt "LLM_DAY_COST" vars with
        | None | Some "" -> 0.
        | Some v -> match float_of_string_opt v with
          | Some f when f >= 0. -> f
          | _ -> failwith (Printf.sprintf "%s: LLM_DAY_COST is not a number: %S" config_path v) in
      (ps, total)

let load () = fst (load_all ())

(* --- what was used today: the owner's limits (mynos-hhmr.5) --- *)

(* tokens in and out per profile, for the day [!day] (days since 1970,
   UTC), and of the tokens in those read from the provider's cache and
   written to it, kept in llm.usage beside the configuration ("DAY
   PROFILE IN OUT [READ WRITTEN]" lines: without the last two, before
   mynos-xz8z), so that a restart does not forget them; if it cannot be
   written (a read-only disk), in memory only *)
type used = { i : int; o : int; r : int; w : int }
let nothing = { i = 0; o = 0; r = 0; w = 0 }
let plus a b = { i = a.i + b.i; o = a.o + b.o; r = a.r + b.r; w = a.w + b.w }

let usage_path = Filename.concat (Filename.dirname config_path) "llm.usage"
let usage_lock = Mutex.create ()
let usage : (string, used) Hashtbl.t = Hashtbl.create 8
let day = ref (-1)
let today () = int_of_float (Mynos.time () /. 86400.)

(* with usage_lock held: the table for today, read from the file the
   first time and when the day changes *)
let current () =
  let d = today () in
  if d <> !day then begin
    day := d;
    Hashtbl.reset usage;
    (try
       In_channel.with_open_bin usage_path In_channel.input_all
       |> String.split_on_char '\n'
       |> List.iter (fun line ->
           let ints l = List.map int_of_string_opt l in
           match String.split_on_char ' ' (String.trim line) with
           | ld :: name :: rest when int_of_string_opt ld = Some d ->
             (match ints rest with
              | [ Some i; Some o ] -> Hashtbl.replace usage name { nothing with i; o }
              | [ Some i; Some o; Some r; Some w ] -> Hashtbl.replace usage name { i; o; r; w }
              | _ -> ())
           | _ -> ())
     with Sys_error _ -> ())
  end;
  d

let used name = Option.value (Hashtbl.find_opt usage name) ~default:nothing

(* the usage's keys: a profile's own callers' under its name, another
   machine's under "PROFILE@MACHINE" (mynos-3vfk.4); a profile's use is
   the sum of both *)
let key p machine = if machine = "" then p.name else p.name ^ "@" ^ machine

let used_all p =
  Hashtbl.fold (fun k u sum ->
      if k = p.name || String.starts_with ~prefix:(p.name ^ "@") k then plus sum u else sum)
    usage nothing

(* the tokens in include the cached ones, which have their own prices *)
let cost_of p u =
  (float (u.i - u.r - u.w) *. p.price_in +. float u.r *. p.price_cache_read
   +. float u.w *. p.price_cache_write +. float u.o *. p.price_out) /. 1e6

(* refused when a limit is reached: the profile's tokens or cost, or all
   the profiles' cost; an answer that starts below a limit may end above
   it, by one answer *)
let check_limits p ps total machine =
  Mutex.protect usage_lock (fun () ->
      ignore (current ());
      if machine <> "" && p.remote_day_cost > 0. then begin
        let c = cost_of p (used (key p machine)) in
        if c >= p.remote_day_cost then
          failwith (Printf.sprintf "profile %s: today's limit of %g for %s reached (%g spent; \
                                    LLM_%s_REMOTE_DAY_COST)" p.name p.remote_day_cost machine c
                      (String.uppercase_ascii p.name))
      end;
      let u = used_all p in
      let up = String.uppercase_ascii p.name in
      if p.day_tokens > 0 && u.i + u.o >= p.day_tokens then
        failwith (Printf.sprintf "profile %s: today's limit of %d tokens reached (%d used; \
                                  LLM_%s_DAY_TOKENS)" p.name p.day_tokens (u.i + u.o) up);
      let c = cost_of p u in
      if p.day_cost > 0. && c >= p.day_cost then
        failwith (Printf.sprintf "profile %s: today's limit of %g reached (%g spent; \
                                  LLM_%s_DAY_COST)" p.name p.day_cost c up);
      let all = List.fold_left (fun acc q -> acc +. cost_of q (used_all q)) 0. ps in
      if total > 0. && all >= total then
        failwith (Printf.sprintf "today's limit of %g for all the profiles reached (%g spent; \
                                  LLM_DAY_COST)" total all))

let count p machine u =
  Mutex.protect usage_lock (fun () ->
      let d = current () in
      Hashtbl.replace usage (key p machine) (plus (used (key p machine)) u);
      let lines = Hashtbl.fold (fun name u acc ->
          Printf.sprintf "%d %s %d %d %d %d\n" d name u.i u.o u.r u.w :: acc) usage [] in
      try Save.with_open_bin usage_path (fun oc ->
          List.iter (output_string oc) (List.sort compare lines))
      with Sys_error _ -> ())

let usage_report () =
  let ps, total = load_all () in
  Mutex.protect usage_lock (fun () ->
      let d = current () in
      let line (p : profile) =
        let u = used_all p in
        { Llm.u_profile = p.name; day = d; tokens_in = u.i; tokens_out = u.o;
          spent = cost_of p u; limit_tokens = p.day_tokens; limit_cost = p.day_cost } in
      let lines = List.map line ps in
      (* then each other machine's use of a profile: "PROFILE@MACHINE" *)
      let remote = List.concat_map (fun (p : profile) ->
          Hashtbl.fold (fun k u acc ->
              if String.starts_with ~prefix:(p.name ^ "@") k then
                { Llm.u_profile = k; day = d; tokens_in = u.i; tokens_out = u.o;
                  spent = cost_of p u; limit_tokens = 0; limit_cost = p.remote_day_cost } :: acc
              else acc) usage []
          |> List.sort compare) ps in
      let sum f = List.fold_left (fun acc (u : Llm.usage) -> acc + f u) 0 lines in
      { Llm.u_profile = ""; day = d; tokens_in = sum (fun u -> u.tokens_in);
        tokens_out = sum (fun u -> u.tokens_out);
        spent = List.fold_left (fun acc (u : Llm.usage) -> acc +. u.spent) 0. lines;
        limit_tokens = 0; limit_cost = total }
      :: lines @ remote)

(* --- JSON helpers --- *)

let field k = function
  | Json.Object l -> Option.value (List.assoc_opt k l) ~default:Json.Null
  | _ -> Json.Null

let str = function Json.String s -> s | _ -> ""
let num = function Json.Number f -> int_of_float f | _ -> 0
let list = function Json.Array l -> l | _ -> []

(* a tool call's input: a JSON object, "{}" if the model wrote nothing *)
let json_input s =
  if String.trim s = "" then Json.Object []
  else match Json.of_string s with
    | v -> v
    | exception Json.Error _ -> failwith ("a tool call's input is not JSON: " ^ s)

(* RFC 4648's Base64, with padding: pictures travel in it in both APIs.
   Written straight into the request's body: a picture of a megabyte held
   once as Base64, not as a string, then escaped into the JSON, then copied
   (llmd held 15 bytes for each of a picture's: JOURNAL, 2026-12-05) *)
let base64_length n = (n + 2) / 3 * 4

let base64_into dst pos s =
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" in
  let n = String.length s in
  let byte i = if i < n then Char.code (String.unsafe_get s i) else 0 in
  let rec go i o =
    if i < n then begin
      let v = (byte i lsl 16) lor (byte (i + 1) lsl 8) lor byte (i + 2) in
      Bytes.unsafe_set dst o alphabet.[(v lsr 18) land 63];
      Bytes.unsafe_set dst (o + 1) alphabet.[(v lsr 12) land 63];
      Bytes.unsafe_set dst (o + 2) (if i + 1 < n then alphabet.[(v lsr 6) land 63] else '=');
      Bytes.unsafe_set dst (o + 3) (if i + 2 < n then alphabet.[v land 63] else '=');
      go (i + 3) (o + 4)
    end in
  go 0 pos

(* the pictures of a request: in the JSON, a mark for each; in the body,
   their Base64 where the marks were *)
type pictures = { mutable list : string list }

let mark k = Printf.sprintf "@@mynos-picture-%d@@" k

let picture ps data =
  ps.list <- data :: ps.list;
  mark (List.length ps.list - 1)

let body_of ps json =
  let text = Json.to_string json in
  let datas = Array.of_list (List.rev ps.list) in
  if datas = [||] then text
  else begin
    let marks = Array.mapi (fun k _ -> mark k) datas in
    let size = Array.fold_left (fun acc d -> acc + base64_length (String.length d)) 0 datas
               + String.length text
               - Array.fold_left (fun acc m -> acc + String.length m) 0 marks in
    let dst = Bytes.create size in
    (* the text between the marks, in order, and each picture's Base64 *)
    let rec go from o k =
      if k = Array.length marks then
        Bytes.blit_string text from dst o (String.length text - from)
      else
        let m = marks.(k) in
        let rec find i =
          if i + String.length m > String.length text then failwith "a picture's mark lost"
          else if String.sub text i (String.length m) = m then i else find (i + 1) in
        let at = find from in
        Bytes.blit_string text from dst o (at - from);
        let o = o + (at - from) in
        base64_into dst o datas.(k);
        go (at + String.length m) (o + base64_length (String.length datas.(k))) (k + 1) in
    go 0 0 0;
    Bytes.unsafe_to_string dst
  end

(* a User message's blocks, the pictures that follow a tool result given to
   it: (block, the pictures it carries) *)
let with_images blocks =
  let rec go acc = function
    | [] -> List.rev acc
    | (Llm.Tool_result _ as r) :: rest ->
      let rec take imgs = function
        | Llm.Image { media; data } :: rest -> take ((media, data) :: imgs) rest
        | rest -> List.rev imgs, rest in
      let imgs, rest = take [] rest in
      go ((r, imgs) :: acc) rest
    | b :: rest -> go ((b, []) :: acc) rest in
  go [] blocks

let post p ~headers ?(pictures = { list = [] }) body =
  let url = p.url ^ (if p.api = "anthropic" then "/messages" else "/chat/completions") in
  let r =
    try Http.request ~meth:"POST" ~timeout:300000
          ~headers:(("content-type", "application/json") :: headers)
          ~body:(body_of pictures body) url
    with Http.Error m -> failwith (Printf.sprintf "%s: %s" p.name m) in
  let json = try Some (Json.of_string r.Http.body) with Json.Error _ -> None in
  if r.status <> 200 then begin
    let detail = match json with
      | Some j ->
        let e = field "error" j in
        (match e with
         | Json.String s -> s
         | _ ->
           let ty = str (field "type" e) and m = str (field "message" e) in
           if ty <> "" then ty ^ ": " ^ m else if m <> "" then m else r.body)
      | None -> r.body in
    failwith (Printf.sprintf "%s: %d %s" p.name r.status
                (if String.length detail > 500 then String.sub detail 0 500 else detail))
  end;
  match json with
  | Some j -> j
  | None -> failwith (p.name ^ ": the answer is not JSON")

(* --- Claude's Messages API --- *)

let anthropic p (c : Llm.chat) : Llm.answer * used =
  let pictures = { list = [] } in
  let image (media, data) =
    Json.Object [ "type", String "image";
                  "source", Object [ "type", String "base64";
                                     "media_type", String media;
                                     "data", String (picture pictures data) ] ] in
  let block = function
    | Llm.Text "", _ -> None
    | Llm.Text s, _ -> Some (Json.Object [ "type", String "text"; "text", String s ])
    | Tool_call { id; name; input }, _ ->
      Some (Json.Object [ "type", String "tool_use"; "id", String id;
                          "name", String name; "input", json_input input ])
    | Tool_result { id; content; error }, imgs ->
      (* with pictures, the result is a list of blocks: its text, then them *)
      let content =
        if imgs = [] then Json.String content
        else Array ((if content = "" then []
                     else [ Json.Object [ "type", String "text"; "text", String content ] ])
                    @ List.map image imgs) in
      Some (Json.Object [ "type", String "tool_result"; "tool_use_id", String id;
                          "content", content; "is_error", Bool error ])
    | Opaque j, _ -> Some (Json.of_string j)
    | Image { media; data }, _ -> Some (image (media, data)) in
  let message (m : Llm.message) =
    Json.Object [ "role", String (if m.role = Assistant then "assistant" else "user");
                  "content", Array (List.filter_map block (with_images m.content)) ] in
  let tool (t : Llm.tool) =
    Json.Object [ "name", String t.name; "description", String t.description;
                  "input_schema", Json.of_string t.schema ] in
  let max_tokens = if c.max_tokens > 0 then c.max_tokens else p.max_tokens in
  let body = Json.Object (List.concat [
      [ "model", Json.String p.model; "max_tokens", Number (float max_tokens) ];
      (* the system prompt a block of its own, marked: the tools and it,
         rendered first, are a prefix cached apart from the conversation,
         shared by every conversation that has them (an agentd's tasks);
         the mark at the end caches the rest (mynos-xz8z) *)
      (if c.system = "" then []
       else [ "system", Array [ Object [ "type", String "text"; "text", String c.system;
                                         "cache_control", Object [ "type", String "ephemeral" ] ] ] ]);
      [ "messages", Array (List.map message c.messages) ];
      (if c.tools = [] then [] else [ "tools", Array (List.map tool c.tools) ]);
      (if p.effort = "" then []
       else [ "output_config", Object [ "effort", String p.effort ] ]);
      (if p.fallbacks = "" then [] else [ "fallbacks", String p.fallbacks ]);
      (* the prompt so far cached, for the next request of a conversation
         (an agent's loop): prompts shorter than the model's minimum are
         simply not cached *)
      [ "cache_control", Object [ "type", String "ephemeral" ] ] ]) in
  let headers = List.concat [
      (if p.key = "" then [] else [ "x-api-key", p.key ]);
      [ "anthropic-version", "2026-10-21" ];
      (if p.fallbacks = "" then []
       else [ "anthropic-beta", "server-side-fallback-2026-07-01" ]) ] in
  let j = post p ~headers ~pictures body in
  let content = List.map (fun b ->
      match str (field "type" b) with
      | "text" -> Llm.Text (str (field "text" b))
      | "tool_use" ->
        Tool_call { id = str (field "id" b); name = str (field "name" b);
                    input = Json.to_string (field "input" b) }
      | _ -> Opaque (Json.to_string b))
      (list (field "content" j)) in
  let stop = match str (field "stop_reason" j) with
    | "end_turn" | "stop_sequence" -> Llm.End
    | "tool_use" -> Tool_use
    | "max_tokens" -> Max_tokens
    | "refusal" -> Refusal
    | s -> Other s in
  let usage = field "usage" j in
  (* the whole prompt: the tokens read from the cache and written to it
     are counted apart from input_tokens, and priced apart *)
  let r = num (field "cache_read_input_tokens" usage)
  and w = num (field "cache_creation_input_tokens" usage) in
  let a = { Llm.content; stop; model = str (field "model" j);
            input_tokens = num (field "input_tokens" usage) + r + w;
            output_tokens = num (field "output_tokens" usage) } in
  (a, { i = a.input_tokens; o = a.output_tokens; r; w })

(* --- the Chat Completions API (OpenAI, vLLM, Ollama...) --- *)

let openai p (c : Llm.chat) : Llm.answer * used =
  let pictures = { list = [] } in
  let texts blocks =
    String.concat "" (List.filter_map (function Llm.Text s -> Some s | _ -> None) blocks) in
  let message (m : Llm.message) =
    match m.role with
    | User ->
      let blocks = with_images m.content in
      (* tool results first: they answer the assistant message before *)
      let results = List.filter_map (function
          | Llm.Tool_result { id; content; error }, _ ->
            Some (Json.Object [ "role", String "tool"; "tool_call_id", String id;
                                "content", String (if error then "error: " ^ content
                                                   else content) ])
          | _ -> None) blocks in
      (* a tool message is text only: pictures go in the user message after
         them, a tool's said to be its *)
      let image (media, data) =
        Json.Object [ "type", String "image_url";
                      "image_url", Object [ "url", String ("data:" ^ media ^ ";base64,"
                                                           ^ picture pictures data) ] ] in
      let part s = Json.Object [ "type", String "text"; "text", String s ] in
      let parts = List.concat_map (function
          | Llm.Tool_result { id; _ }, (_ :: _ as imgs) ->
            part ("The picture(s) of the tool call " ^ id ^ ":") :: List.map image imgs
          | Llm.Text s, _ when s <> "" -> [ part s ]
          | Llm.Image { media; data }, _ -> [ image (media, data) ]
          | _ -> []) blocks in
      let has_image = List.exists (function
          | Llm.Image _, _ -> true | Llm.Tool_result _, _ :: _ -> true | _ -> false) blocks in
      results @ (if has_image then
                   [ Json.Object [ "role", String "user"; "content", Array parts ] ]
                 else match texts m.content with
                   | "" -> []
                   | t -> [ Json.Object [ "role", String "user"; "content", String t ] ])
    | Assistant ->
      let calls = List.filter_map (function
          | Llm.Tool_call { id; name; input } ->
            Some (Json.Object [ "id", String id; "type", String "function";
                                "function", Object [ "name", String name;
                                                     "arguments", String input ] ])
          | _ -> None) m.content in
      [ Json.Object (List.concat [
            [ "role", Json.String "assistant" ];
            [ "content", (match texts m.content with "" -> Json.Null | t -> String t) ];
            (if calls = [] then [] else [ "tool_calls", Array calls ]) ]) ] in
  let tool (t : Llm.tool) =
    Json.Object [ "type", String "function";
                  "function", Object [ "name", String t.name;
                                       "description", String t.description;
                                       "parameters", Json.of_string t.schema ] ] in
  let max_tokens = if c.max_tokens > 0 then c.max_tokens else p.max_tokens in
  (* OpenAI's newer models refuse max_tokens; the other servers know it *)
  let limit = if p.url = "https://api.openai.com/v1" then "max_completion_tokens"
    else "max_tokens" in
  let body = Json.Object (List.concat [
      [ "model", Json.String p.model ];
      [ "messages", Array ((if c.system = "" then []
                            else [ Json.Object [ "role", String "system";
                                                 "content", String c.system ] ])
                           @ List.concat_map message c.messages) ];
      (if c.tools = [] then [] else [ "tools", Array (List.map tool c.tools) ]);
      [ limit, Number (float max_tokens) ] ]) in
  let headers = if p.key = "" then [] else [ "authorization", "Bearer " ^ p.key ] in
  let j = post p ~headers ~pictures body in
  let choice = match list (field "choices" j) with
    | c :: _ -> c | [] -> failwith (p.name ^ ": an answer without choices") in
  let m = field "message" choice in
  let text = match str (field "content" m) with "" -> [] | t -> [ Llm.Text t ] in
  let calls = List.mapi (fun i call ->
      let f = field "function" call in
      Llm.Tool_call { id = (match str (field "id" call) with
          | "" -> Printf.sprintf "call_%d" i | id -> id);
          name = str (field "name" f);
          input = (match field "arguments" f with
              | Json.String s -> s
              | Json.Null -> "{}"
              | v -> Json.to_string v) })
      (list (field "tool_calls" m)) in
  let stop = match str (field "finish_reason" choice) with
    | "stop" -> Llm.End
    | "tool_calls" -> Tool_use
    | "length" -> Max_tokens
    | "content_filter" -> Refusal
    | s -> if calls <> [] then Tool_use else Other s in
  let usage = field "usage" j in
  (* the cached tokens are part of prompt_tokens (OpenAI's, where the
     server says them); none written apart *)
  let a = { Llm.content = text @ calls; stop; model = str (field "model" j);
            input_tokens = num (field "prompt_tokens" usage);
            output_tokens = num (field "completion_tokens" usage) } in
  (a, { i = a.input_tokens; o = a.output_tokens;
        r = num (field "cached_tokens" (field "prompt_tokens_details" usage)); w = 0 })

(* --- the service --- *)

(* who asks: "" this machine; another, by the name its key proved
   (mynos-3vfk.4), or "?" for one that proved none *)
let machine_of (caller : Ipc.caller) =
  match Ipc.remote caller with
  | Some r -> r.Ipc.machine
  | None -> if Ipc.bridged caller then "?" else ""

(* the model is paid for: for the administrators, and who is in the group llm
   (user groups NAME llm shared; doc/decisions/users.md) *)
let may_ask (caller : Ipc.caller) =
  let id = Identity.of_pid caller.pid in
  if not (Ipc.bridged caller || Identity.in_group id Identity.admin_group
          || Identity.in_group id (List.assoc "llm" Users.builtin_groups)) then
    failwith "not_allowed: the model is for the administrators and the group llm"

let chat ?for_machine caller (c : Llm.chat) =
  may_ask caller;
  let ps, total = load_all () in
  let machine = match for_machine with
    | None -> machine_of caller
    | Some _ when Ipc.bridged caller ->
      failwith "not_allowed: chat_for is for this machine's programs"
    | Some m -> m in
  let p = match c.profile with
    | "" -> List.hd ps
    | name ->
      match List.find_opt (fun p -> p.name = String.lowercase_ascii name) ps with
      | Some p -> p
      | None ->
        failwith (Printf.sprintf "no profile %S (there are: %s)" name
                    (String.concat ", " (List.map (fun p -> p.name) ps))) in
  (* pictures: only to a model that takes them, of a type both APIs know;
     never dropped in silence *)
  List.iter (fun (m : Llm.message) ->
      List.iter (function
          | Llm.Image { media; _ } ->
            if not p.images then
              failwith (Printf.sprintf
                          "profile %s: its model does not take images (LLM_%s_IMAGES)"
                          p.name (String.uppercase_ascii p.name));
            if not (List.mem media [ "image/png"; "image/jpeg"; "image/gif"; "image/webp" ])
            then failwith (Printf.sprintf
                             "an image of type %S: png, jpeg, gif or webp only" media)
          | _ -> ()) m.content) c.messages;
  if c.tools <> [] && not p.tools then
    failwith (Printf.sprintf "profile %s: its model does not call tools (LLM_%s_TOOLS)"
                p.name (String.uppercase_ascii p.name));
  check_limits p ps total machine;
  let a, u = if p.api = "anthropic" then anthropic p c else openai p c in
  count p machine u;
  (a, { Llm.cache_read = u.r; cache_written = u.w; cost = cost_of p u })

let handler = { Llm.handle = fun (type a) caller (r : a Llm.request) : a ->
    match r with
    | Llm.Profiles -> List.map (fun p -> (p.name, p.api, p.model)) (load ())
    | Llm.Chat c -> fst (chat caller c)
    | Llm.Chat_for (m, c) -> fst (chat ~for_machine:m caller c)
    | Llm.Billed_chat c -> chat caller c
    | Llm.Billed_chat_for (m, c) -> chat ~for_machine:m caller c
    | Llm.Models ->
      List.map (fun p ->
          { Llm.name = p.name; api = p.api; model = p.model; images = p.images;
            tools = p.tools; context = p.context; max_tokens = p.max_tokens;
            price_in = p.price_in; price_out = p.price_out })
        (load ())
    | Llm.Usage -> usage_report () }

(* connections are served by a few domains at once: the main domain
   accepts them and queues them for the workers (as httpd) *)
let workers = 4
let queue = Queue.create ()
let lock = Mutex.create ()
let nonempty = Condition.create ()

(* serves one request: whether it was large *)
let serve ch =
  match Mynos.recv ~timeout:5.0 ch with
  | exception Mynos.Error _ -> false
  | msg ->
    let caller = Ipc.caller_of_channel ch in
    (try Mynos.send ch (Llm.answer ~caller handler msg) with Mynos.Error _ -> ());
    String.length msg > 65536

(* Each domain has a minor heap of its own, 256k words by default (1 MB on
   the i386), its pages given as they are first touched: five domains made
   llmd grow by some 40 KB a request until it held 5 MB, a sixth of the
   test machines' memory, for answers that take seconds anyway. 32k words
   each (doc/JOURNAL.md, 2026-12-05). *)
let small_minor_heap () = Gc.set { (Gc.get ()) with minor_heap_size = 32768 }

let worker () =
  small_minor_heap ();
  while true do
    Mutex.lock lock;
    while Queue.is_empty queue do Condition.wait nonempty lock done;
    let ch = Queue.pop queue in
    Mutex.unlock lock;
    let large = serve ch in
    (try Mynos.free_channel ch with Mynos.Error _ -> ());
    (* a request with pictures held megabytes (its message, the Base64,
       the JSON, the HTTP request): given back at once, not kept as heap
       for the next one (doc/JOURNAL.md, 2026-12-05) *)
    if large then Gc.compact ()
  done

let () =
  small_minor_heap ();
  let port = Mynos.register "llm" in
  (match load () with
   | ps -> log "%d profile(s) in %s: %s" (List.length ps) config_path
             (String.concat ", " (List.map (fun p -> p.name ^ " (" ^ p.model ^ ")") ps))
   | exception Failure m -> log "%s" m);
  for _ = 1 to workers do ignore (Domain.spawn worker) done;
  while true do
    match Mynos.listen port with
    | ch ->
      Mutex.lock lock;
      Queue.push ch queue;
      Condition.signal nonempty;
      Mutex.unlock lock
    | exception Mynos.Error (f, code) -> log "listen: %s %d" f code
  done
