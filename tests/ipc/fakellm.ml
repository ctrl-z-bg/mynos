(* A fake language model provider inside MyNOS, for the measures that
   compare delegation, the contract net and the board (mynos-hhmr.14,
   lane h): the two machines there have no way out to the host's fake
   (tools/net-peer.py llm), so each runs this one on 127.0.0.1, its llmd
   pointed at it (/etc/secrets/llm.env).

     fakellm.byte PORT SECONDS

   Claude's Messages API, as net-peer's: with tools, a call of the tool
   named by "[name] " at the start of the last user text (the first tool
   otherwise), each property of its input set to the rest of the text
   (or the text's own JSON object); after a tool's result, a text that
   quotes it; else an echo. A task of steps, "STEP ;; STEP ;; ...", has
   them called one after the other, a step an answer, then quotes the
   last result; a step "CALL && CALL" is several tool calls in one
   answer, as a model that asks for tools at once: a model that
   coordinates (mynos-hhmr.15). Each answer
   takes SECONDS (a model thinking), and connections are served at once,
   each by a thread of its own: the time of a task is the model's, as it
   is with a real one. 11 tokens in, 7 out, each time, and 20 more in,
   cached: written by a conversation's first call, read by the others
   (as Claude's usage says them, apart from input_tokens). *)

let port, delay =
  match Sys.argv with
  | [| _; p; s |] -> (int_of_string p, float_of_string s)
  | _ -> prerr_endline "usage: fakellm.byte PORT SECONDS"; exit 2

let str = function Json.String s -> s | _ -> ""
let field k j = try Json.member k j with _ -> Json.Null
let list = function Json.Array l -> l | _ -> []

(* "A ;; B ;; C": its steps (and "A && B", a step's calls) *)
let split sep text =
  let n = String.length sep in
  let rec go acc i j =
    if j + n > String.length text then List.rev (String.sub text i (String.length text - i) :: acc)
    else if String.sub text j n = sep then go (String.sub text i (j - i) :: acc) (j + n) (j + n)
    else go acc i (j + 1) in
  go [] 0 0

let steps = split " ;; "

let answer req =
  let msgs = list (field "messages" req) in
  let blocks_of m = match field "content" m with
    | Json.String s -> [ Json.Object [ "type", String "text"; "text", String s ] ]
    | j -> list j in
  let last = List.nth msgs (List.length msgs - 1) in
  let blocks = blocks_of last in
  let of_type t = List.filter (fun b -> str (field "type" b) = t) blocks in
  let text_of bs = String.concat "" (List.map (fun b -> str (field "text" b))
                                       (List.filter (fun b -> str (field "type" b) = "text") bs)) in
  let text = text_of blocks in
  (* the steps of the task (the first message's text), and how many
     answers asked for tools so far *)
  let task = steps (text_of (blocks_of (List.hd msgs))) in
  let results = List.length (List.filter (fun m -> str (field "role" m) = "assistant") msgs) in
  let tools = list (field "tools" req) in
  let text, pending = match task with
    | _ :: _ :: _ when results < List.length task -> (List.nth task results, true)
    | [ one ] when results = 0 && List.length (split " && " one) > 1 -> (one, true)
    | _ -> (text, false) in
  let content, stop =
    match (if pending && results > 0 then [] else of_type "tool_result"), tools with
    | r :: _, _ ->
      let said = match field "content" r with
        | Json.String s -> s
        | j -> String.concat "" (List.map (fun b -> str (field "text" b)) (list j)) in
      ([ Json.Object [ "type", String "text"; "text", String ("tool said: " ^ said) ] ], "end_turn")
    | [], (_ :: _ as tools) ->
      let call k text =
      let named, rest =
        if String.length text > 1 && text.[0] = '[' then
          match String.index_opt text ']' with
          | Some i when i + 1 < String.length text && text.[i + 1] = ' ' ->
            (Some (String.sub text 1 (i - 1)), String.sub text (i + 2) (String.length text - i - 2))
          | _ -> (None, text)
        else (None, text) in
      let tool = match named with
        | Some n -> (match List.find_opt (fun t -> str (field "name" t) = n) tools with
            | Some t -> t | None -> List.hd tools)
        | None -> List.hd tools in
      let props = match field "properties" (field "input_schema" tool) with
        | Json.Object l -> List.map fst l | _ -> [] in
      let input = match Json.of_string rest with
        | Json.Object _ as o -> o
        | _ | exception _ -> Json.Object (List.map (fun p -> (p, Json.String rest)) props) in
      Json.Object [ "type", String "tool_use";
                    "id", String (Printf.sprintf "toolu_%d_%d" results k);
                    "name", field "name" tool; "input", input ] in
      (List.mapi call (split " && " text), "tool_use")
    | [], [] ->
      ([ Json.Object [ "type", String "text"; "text", String ("echo: " ^ text) ] ], "end_turn") in
  Json.Object [ "id", String "msg_1"; "type", String "message"; "role", String "assistant";
                "model", field "model" req; "content", Array content;
                "stop_reason", String stop;
                "usage", Object [ "input_tokens", Number 11.; "output_tokens", Number 7.;
                                  (* the prompt's start: written to the
                                     cache by a conversation's first
                                     call, read by the next ones *)
                                  "cache_creation_input_tokens",
                                  Number (if results = 0 then 20. else 0.);
                                  "cache_read_input_tokens",
                                  Number (if results = 0 then 0. else 20.) ] ]

(* where [sub] begins in [s] *)
let find s sub =
  let n = String.length sub in
  let rec go i =
    if i + n > String.length s then None
    else if String.sub s i n = sub then Some i else go (i + 1) in
  go 0

(* the request's head and body: Content-Length's bytes after the blank line *)
let read_request n s =
  let buf = Buffer.create 4096 in
  let rec more () =
    match Net.call n (Net.Recv (s, 16384)) with
    | "" -> false
    | d -> Buffer.add_string buf d; true in
  let rec head () =
    let b = Buffer.contents buf in
    match find b "\r\n\r\n" with
    | Some i -> Some (String.sub b 0 i, i + 4)
    | None -> if more () then head () else None in
  match head () with
  | None -> None
  | Some (h, start) ->
    let length =
      List.fold_left (fun acc line ->
          match String.index_opt line ':' with
          | Some i when String.lowercase_ascii (String.sub line 0 i) = "content-length" ->
            int_of_string (String.trim (String.sub line (i + 1) (String.length line - i - 1)))
          | _ -> acc) 0 (String.split_on_char '\n' (String.map (fun c -> if c = '\r' then ' ' else c) h)) in
    let rec body () =
      if Buffer.length buf - start >= length then Some (Buffer.sub buf start length)
      else if more () then body () else None in
    body ()

let serve s =
  let n = Net.connect () in
  (try
     Net.call n (Net.Set_timeout (s, 30000));
     match read_request n s with
     | None -> ()
     | Some body ->
       let status, out =
         match Json.of_string body with
         | req -> Thread.delay delay; ("200 OK", Json.to_string (answer req))
         | exception _ -> ("400 Bad", {|{"type": "error", "error": {"type": "invalid_request_error", "message": "not JSON"}}|}) in
       ignore (Net.call n (Net.Send (s, Printf.sprintf
                                       "HTTP/1.1 %s\r\nContent-Type: application/json\r\n\
                                        Content-Length: %d\r\nConnection: close\r\n\r\n%s"
                                       status (String.length out) out)))
   with e -> prerr_endline ("fakellm: " ^ Printexc.to_string e));
  (try Net.call n (Net.Close s) with _ -> ())

let () =
  let n = Net.connect () in
  let l = Net.call n (Net.Listen port) in
  Printf.printf "fakellm: listening on %d, %g s an answer\n%!" port delay;
  while true do
    let s, _, _ = Net.call n (Net.Accept l) in
    ignore (Thread.create serve s)
  done
