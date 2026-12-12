(* telegramd: MyNOS's Telegram bot (mynos-hhmr.8; doc/decisions/agents.md).
   The agents' questions (approvalsd, approvals/1) sent to a person's
   phone, with buttons; their answers, and a note after them, sent back.
   Also commands (/status, /pending) and notifications from any program
   (the service telegram/1: telegramd.byte send TEXT). init starts it; it
   ends at once, quietly, without a token.

     telegramd.byte [CONFIG]          CONFIG: /etc/secrets/telegram.env
     telegramd.byte send TEXT...      a message to the person, through it

   CONFIG holds TELEGRAM_TOKEN=... (from @BotFather), and after the pairing
   TELEGRAM_CHAT=...; TELEGRAM_URL names another server (the tests' fake).
   Pairing: without a chat, telegramd makes a code of six digits, in the
   log and in telegram.code beside CONFIG; the person writes /start CODE to
   the bot, and from then on it answers that chat only. Only HTTPS going
   out (long polling of getUpdates): no port opened. The token never goes
   to the log. *)

let config_path =
  match List.tl (Array.to_list Sys.argv) with
  | p :: _ when p <> "send" -> p
  | _ -> "/etc/secrets/telegram.env"

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("telegramd: " ^ s ^ "\n")) fmt

(* --- the configuration: NAME=value lines --- *)

let read_config () =
  match In_channel.with_open_bin config_path In_channel.input_all with
  | exception Sys_error _ -> []
  | text ->
    List.filter_map (fun l ->
        let l = String.trim l in
        if l = "" || l.[0] = '#' then None
        else match String.index_opt l '=' with
          | Some i -> Some (String.trim (String.sub l 0 i),
                            String.trim (String.sub l (i + 1) (String.length l - i - 1)))
          | None -> None)
      (String.split_on_char '\n' text)

let token, base, chat =
  let c = read_config () in
  let get k = Option.value (List.assoc_opt k c) ~default:"" in
  (get "TELEGRAM_TOKEN",
   (match get "TELEGRAM_URL" with "" -> "https://api.telegram.org" | u -> u),
   ref (get "TELEGRAM_CHAT"))

(* the token is in every URL: never in a message that may be logged *)
let hide s =
  if token = "" then s
  else
    let n = String.length token in
    let b = Buffer.create (String.length s) in
    let i = ref 0 in
    while !i < String.length s do
      if !i + n <= String.length s && String.sub s !i n = token then (Buffer.add_string b "<token>"; i := !i + n)
      else (Buffer.add_char b s.[!i]; incr i)
    done;
    Buffer.contents b

(* --- the Bot API --- *)

(* a field, Null when it or its object is missing: an update has some
   fields only sometimes (a reply's reply_to_message) *)
let ( #. ) j k = match j with Json.Object _ -> Json.member k j | _ -> Json.Null

exception Api of string

let call ?(timeout = 30000) meth fields =
  let url = Printf.sprintf "%s/bot%s/%s" base token meth in
  match Http.post ~timeout ~headers:[ "content-type", "application/json" ]
          ~body:(Json.to_string (Json.Object fields)) url with
  | exception Http.Error m -> raise (Api (hide m))
  | r ->
    match Json.of_string r.Http.body with
    | exception Json.Error _ -> raise (Api (Printf.sprintf "%s: %d, not JSON" meth r.status))
    | j ->
      if j #. "ok" = Json.Bool true then j #. "result"
      else raise (Api (Printf.sprintf "%s: %s" meth
                         (hide (Json.to_string (j #. "description")))))

(* chat and update ids pass 2^30: an OCaml int on the i386 is 31 bits;
   kept as floats, written as integers *)
let num = function Json.Number f -> f | _ -> 0.
let str = function Json.String s -> s | _ -> ""
let id_text f = Printf.sprintf "%.0f" f
let chat_json () = Json.Number (float_of_string !chat)

let send ?(buttons = []) text =
  let fields = [ "chat_id", chat_json (); "text", Json.String text ] in
  let fields =
    if buttons = [] then fields
    else fields @ [ "reply_markup", Json.Object [
        "inline_keyboard", Json.Array [ Json.Array (List.map (fun (label, data) ->
            Json.Object [ "text", Json.String label; "callback_data", Json.String data ])
            buttons) ] ] ] in
  num ((call "sendMessage" fields) #. "message_id")

let edit message_id text =
  try ignore (call "editMessageText" [ "chat_id", chat_json ();
                                       "message_id", Json.Number message_id;
                                       "text", Json.String text ])
  with Api m -> log "edit: %s" m

(* --- the pairing --- *)

let code_path = Filename.concat (Filename.dirname config_path) "telegram.code"

let code =
  lazy (Random.self_init ();
        let c = Printf.sprintf "%06d" (Random.int 1000000) in
        (try Out_channel.with_open_bin code_path (fun oc -> output_string oc (c ^ "\n"))
         with Sys_error _ -> ());
        log "not paired: write /start %s to the bot" c;
        c)

let pair chat_id =
  chat := chat_id;
  (try
     Out_channel.with_open_gen [ Open_append; Open_creat ] 0o600 config_path (fun oc ->
         Printf.fprintf oc "\nTELEGRAM_CHAT=%s\n" chat_id)
   with Sys_error m -> log "%s: %s (paired until telegramd ends)" config_path m);
  (try Sys.remove code_path with Sys_error _ -> ());
  log "paired with chat %s" chat_id

(* --- the questions: approvalsd's, each a message with buttons --- *)

let lock = Mutex.create ()
let sent : (int * float) list ref = ref []      (* question id, its message *)
let by_message : (float * int) list ref = ref [] (* a message, its question *)

let approvals () = Approvals.connect ()

let question_text (p : Approvals.pending) =
  Printf.sprintf "%s asks:\n%s\n\ntask: %s\n\n(Or write y, n or a and a note, to answer \
                  with a note.)" p.asker p.action p.task

let answer_text a note =
  (match a with Approvals.Yes -> "Allowed" | No -> "Denied" | All -> "Allowed, and the rest of the task")
  ^ (if note = "" then "" else ": " ^ note)

let answer id a note =
  match Approvals.call (approvals ()) (Approvals.Answer (id, a, note)) with
  | () -> Ok ()
  | exception Ipc.Remote_error (_, m) -> Error m
  | exception Mynos.Error _ -> Error "no approvals service"

(* a loop: new questions sent; those answered elsewhere, or gone, marked *)
let watch () =
  let last = ref 0 in
  while true do
    (match
       let ap = approvals () in
       let fresh = Approvals.call ap (Approvals.Wait (!last, 25.)) in
       List.iter (fun (p : Approvals.pending) ->
           last := max !last p.id;
           if !chat <> "" && not (Mutex.protect lock (fun () -> List.mem_assoc p.id !sent)) then
             match send ~buttons:[ ("Allow", Printf.sprintf "a:%d:yes" p.id);
                                   ("Deny", Printf.sprintf "a:%d:no" p.id);
                                   ("Allow the task", Printf.sprintf "a:%d:all" p.id) ]
                     (question_text p) with
             | m -> Mutex.protect lock (fun () ->
                 sent := (p.id, m) :: !sent; by_message := (m, p.id) :: !by_message)
             | exception Api e -> log "send: %s" e)
         fresh;
       let waiting = List.map (fun (p : Approvals.pending) -> p.id)
           (Approvals.call ap Approvals.Pending) in
       let gone = Mutex.protect lock (fun () ->
           let g = List.filter (fun (id, _) -> not (List.mem id waiting)) !sent in
           sent := List.filter (fun (id, _) -> List.mem id waiting) !sent;
           g) in
       List.iter (fun (id, m) -> edit m (Printf.sprintf "Question %d: answered, or no longer asked." id))
         gone
     with
     | () -> ()
     | exception (Mynos.Error _ | Ipc.Remote_error _) -> Mynos.sleep 5.)
  done

(* --- what the person writes --- *)

let of_word w = match String.lowercase_ascii w with
  | "y" | "yes" | "s" | "si" | "sì" -> Some Approvals.Yes
  | "n" | "no" -> Some Approvals.No
  | "a" | "all" -> Some Approvals.All
  | _ -> None

let status () =
  let s = Mynos.stats () in
  let waiting = match Approvals.call (approvals ()) Approvals.Pending with
    | ps -> List.length ps | exception _ -> 0 in
  Printf.sprintf "MyNOS, up %.0f s: %d processes, %d threads, %d MB free; %d question%s waiting."
    (Mynos.uptime ()) s.Mynos.processes s.threads (s.free_pages / 256) waiting
    (if waiting = 1 then "" else "s")

let on_message m =
  let from = id_text (num (m #. "chat" #. "id")) in
  let text = String.trim (str (m #. "text")) in
  let words = List.filter (( <> ) "") (String.split_on_char ' ' text) in
  if !chat = "" then begin
    match words with
    | [ "/start"; c ] when c = Lazy.force code ->
      pair from;
      ignore (send "Paired: this chat gets MyNOS's questions. /status, /pending, /help.")
    | _ -> ignore (Lazy.force code)       (* someone else, or a wrong code: nothing said *)
  end
  else if from <> !chat then log "a message from another chat, ignored"
  else
    let reply_to = num (m #. "reply_to_message" #. "message_id") in
    log "a message%s: %s" (if reply_to > 0. then " (a reply)" else "")
      (match words with w :: _ -> w ^ (if List.length words > 1 then " ..." else "") | [] -> "");
    (* the question it answers: the one replied to; else, if only one
       waits, that one (a phone does not always send a reply as one) *)
    let question =
      match Mutex.protect lock (fun () -> List.assoc_opt reply_to !by_message) with
      | Some id -> `One id
      | None ->
        match Approvals.call (approvals ()) Approvals.Pending with
        | [ p ] -> `One p.Approvals.id
        | [] -> `None
        | _ -> `Several
        | exception _ -> `None in
    match question, words with
    | `One id, w :: note when of_word w <> None ->
      let a = Option.get (of_word w) and note = String.concat " " note in
      (match answer id a note with
       | Ok () -> ignore (send (answer_text a note))
       | Error e -> ignore (send e))
    | `Several, w :: _ when of_word w <> None ->
      ignore (send "More than one question waits: reply to the one you mean (hold it, Reply).")
    | `None, w :: _ when of_word w <> None ->
      ignore (send "No question waits for an answer.")
    | _, ("/start" :: _ | [ "/help" ]) ->
      ignore (send "MyNOS's bot. Its agents' questions come here, with buttons; \
                    write y, n or a and a note to answer with a note (replying \
                    to the question when more than one waits). \
                    /status: the system now. /pending: the questions waiting. \
                    /tasks: the agents' tasks here. /board: their board. /stop: stop \
                    them all, here and on the other machines.")
    | _, [ "/status" ] -> ignore (send (status ()))
    | _, [ "/tasks" ] ->
      (match Agents.call (Agents.connect ()) Agents.Tasks with
       | [] -> ignore (send "No tasks.")
       | ts -> ignore (send (String.concat "\n" (List.map (fun (t : Agents.status) ->
           Printf.sprintf "%d %s, for %s, %d tokens: %s" t.id (Agents.state_name t.state) t.asker
             (t.tokens_in + t.tokens_out) t.goal_of) ts)))
       | exception _ -> ignore (send "No agentd here."))
    | _, [ "/board" ] ->
      (match Board.call (Board.connect ()) (Board.Changes (0, 0.)) with
       | [], _ -> ignore (send "The board is empty.")
       | items, _ ->
         let live = List.filter (fun (i : Board.item) ->
             i.kind = Board.Task && (i.state = Board.Open || i.state = Board.Taken)) items in
         let latest = List.filteri (fun k _ -> k < 5)
             (List.sort (fun (a : Board.item) b -> compare b.version a.version) items) in
         ignore (send ((if live = [] then "No task open or taken." else
                          String.concat "\n" (List.map Board.show live))
                       ^ "\n\nLatest:\n" ^ String.concat "\n" (List.map Board.show latest)))
       | exception _ -> ignore (send "No board here."))
    | _, [ "/stop" ] ->
      (match Agents.stop () with
       | n -> ignore (send (Printf.sprintf "Stopped: %d task(s) here, and passed on to the other \
                                            machines. New tasks refused for 30 s." n))
       | exception _ -> ignore (send "No agentd here."))
    | _, [ "/pending" ] ->
      (match Approvals.call (approvals ()) Approvals.Pending with
       | [] -> ignore (send "Nothing waits for an answer.")
       | ps ->
         (* sent again, with their buttons, by the watch *)
         Mutex.protect lock (fun () ->
             sent := List.filter (fun (id, _) ->
                 not (List.exists (fun (p : Approvals.pending) -> p.id = id) ps)) !sent);
         ignore (send (Printf.sprintf "%d question%s waiting: sent again below." (List.length ps)
                         (if List.length ps = 1 then "" else "s")))
       | exception _ -> ignore (send "No approvals service."))
    | _ -> ignore (send "Not understood: /help.")

let on_callback q =
  let from = id_text (num (q #. "from" #. "id")) in
  let qid = str (q #. "id") in
  let toast text = try ignore (call "answerCallbackQuery" [ "callback_query_id", Json.String qid;
                                                            "text", Json.String text ])
    with Api m -> log "answerCallbackQuery: %s" m in
  if from <> !chat then toast "Not yours."
  else
    match String.split_on_char ':' (str (q #. "data")) with
    | [ "a"; id; w ] ->
      (match int_of_string_opt id, of_word w with
       | Some id, Some a ->
         let m = num (q #. "message" #. "message_id") in
         (match answer id a "" with
          | Ok () ->
            toast (answer_text a "");
            Mutex.protect lock (fun () -> sent := List.remove_assoc id !sent);
            edit m (Printf.sprintf "%s\n\n%s." (str (q #. "message" #. "text"))
                      (answer_text a ""))
          | Error e -> toast e)
       | _ -> toast "?")
    | _ -> toast "?"

(* the updates, by long polling: no port opened *)
let poll () =
  let offset = ref 0. in
  while true do
    match call ~timeout:40000 "getUpdates" [ "offset", Json.Number !offset; "timeout", Json.Number 25. ] with
    | Json.Array us ->
      List.iter (fun u ->
          offset := Float.max !offset (num (u #. "update_id") +. 1.);
          (try
             match u #. "message", u #. "callback_query" with
             | (Json.Object _ as m), _ -> on_message m
             | _, (Json.Object _ as q) -> on_callback q
             | _ -> ()
           with
           | Api e -> log "%s" e
           | Json.Error e -> log "an update not understood: %s" e))
        us
    | _ -> ()
    | exception Api e -> log "%s" e; Mynos.sleep 5.
  done

(* --- telegram/1: a message to the person, from any program --- *)

type _ request = Send : string -> unit request

module Protocol = struct
  let id = "telegram/1"
  let summary = "MyNOS's Telegram bot (telegramd): a message to its person's phone."
  let requests = Ipc.[ request 0 "send" "A message to the person's chat." Wire.(field "text" string) Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) =
    match r with Send t -> Wire.write w Wire.int 0; Wire.write w Wire.string t
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Send (Wire.read r Wire.string))
    | n -> raise (Wire.Error (Printf.sprintf "telegram: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function Send _ -> Wire.unit
end

module T = Ipc.Make (Protocol)

let () =
  match List.tl (Array.to_list Sys.argv) with
  | "send" :: words ->
    (match T.call (T.connect "telegram") (Send (String.concat " " words)) with
     | () -> ()
     | exception Ipc.Remote_error (_, m) -> prerr_endline ("telegram: " ^ m); exit 1
     | exception Mynos.Error _ -> prerr_endline "telegram: no telegram service (telegramd)"; exit 1)
  | _ ->
    (* no bot configured: nothing to do, and not an error (init starts it
       at every boot, and would start it again after a failure) *)
    if token = "" then begin
      log "no TELEGRAM_TOKEN in %s: no bot" config_path; exit 0
    end;
    if !chat = "" then ignore (Lazy.force code) else log "paired with chat %s" !chat;
    (try ignore (call "setMyCommands" [ "commands", Json.Array [
         Json.Object [ "command", Json.String "status"; "description", Json.String "the system now" ];
         Json.Object [ "command", Json.String "pending"; "description", Json.String "the questions waiting" ];
         Json.Object [ "command", Json.String "tasks"; "description", Json.String "the agents' tasks here" ];
         Json.Object [ "command", Json.String "board"; "description", Json.String "the agents' board: its tasks, the latest" ];
         Json.Object [ "command", Json.String "stop"; "description", Json.String "stop every agent's task, here and on the other machines" ];
         Json.Object [ "command", Json.String "help"; "description", Json.String "what this bot does" ] ] ])
     with Api m -> log "setMyCommands: %s" m);
    ignore (Thread.create poll ());
    ignore (Thread.create watch ());
    T.serve_sessions ~spawn:(fun f -> ignore (Thread.create f ())) "telegram"
      { T.handle = fun (type a) _ (r : a request) : a ->
            match r with
            | Send text ->
              if !chat = "" then failwith "not paired yet: /start CODE to the bot";
              (try ignore (send text) with Api m -> failwith m) }
