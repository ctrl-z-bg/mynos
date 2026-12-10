(* tests/net: a bridge's part played on one machine (mynos-3vfk.4). It
   registers "ipc-caller", as ipcd does, and says that every channel it
   opens is pi400's program "agent", pid 7; then it calls llmd and
   approvalsd, which take it for that machine: llmd counts pi400's use
   apart and holds it to LLM_CLAUDE_REMOTE_DAY_COST; approvalsd names it.
   One line per check, "fakebridge: ok NAME" or "fakebridge: FAIL NAME:
   WHY"; exit status 0 if all passed. *)

module W = Ipc.Make (Ipc.Caller_protocol)

let failed = ref 0

let check name ok detail =
  if ok then Printf.printf "fakebridge: ok %s\n%!" name
  else begin incr failed; Printf.printf "fakebridge: FAIL %s: %s\n%!" name (detail ()) end

let message = function
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | e -> Printexc.to_string e

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
  go 0

let () =
  ignore (Thread.create (fun () ->
      W.serve_sessions ~spawn:(fun f -> ignore (Thread.create f ())) "ipc-caller"
        { W.handle = fun (type a) _ (r : a Ipc.caller_request) : a ->
              match r with
              | Ipc.Who _ -> Some { Ipc.machine = "pi400"; key = "SHA256:fake"; rpid = 7;
                                    program = "agent" } }) ());
  (* the registry's answer, as the services ask it (at most every 2 s) *)
  Thread.delay 2.5;
  let l = Llm.connect () in
  let ask () = match Llm.ask ~profile:"claude" l "hello" with
    | _ -> Ok () | exception Ipc.Remote_error (_, m) -> Error m in
  (* claude's prices: 11 x 5 + 7 x 25 = 0.00023 an answer; pi400 may
     spend 0.0002 a day: one answer, then refused *)
  let a = ask () in
  let b = ask () in
  check "llmd: another machine's limit (one answer, then refused)"
    (a = Ok () && b = Error "profile claude: today's limit of 0.0002 for pi400 reached \
                             (0.00023 spent; LLM_CLAUDE_REMOTE_DAY_COST)")
    (fun () -> match a, b with Error m, _ | _, Error m -> m | _ -> "both answered");
  check "llmd: its use counted apart (claude@pi400)"
    (match Llm.call l Llm.Usage with
     | us -> List.exists (fun (u : Llm.usage) ->
         u.u_profile = "claude@pi400" && u.tokens_in = 11 && u.tokens_out = 7
         && u.limit_cost = 0.0002) us
     | exception e -> prerr_endline (message e); false)
    (fun () -> "no claude@pi400 line");
  (match Approvals.connect () with
   | exception e -> check "approvals: the machine named" false (fun () -> message e)
   | ap ->
     let id = Approvals.call ap (Approvals.Post ("an agent", "a task", "an action")) in
     let p = List.find_opt (fun (p : Approvals.pending) -> p.id = id) (Approvals.call ap Approvals.Pending) in
     Approvals.call ap (Approvals.Withdraw id);
     check "approvals: the machine named, as its key proved it"
       (match p with Some p -> contains p.asker "from pi400 (agent on it, its key verified)" | None -> false)
       (fun () -> match p with Some p -> p.asker | None -> "not listed"));
  (* agentd (mynos-hhmr.9): a task from another machine, never
     pre-authorized; its asker named *)
  (match Agents.connect () with
   | exception e -> check "agentd: another machine's tasks" false (fun () -> message e)
   | ag ->
     let t = { Agents.goal = "echo from-pi400"; profile = "claude"; max_tokens = 1000;
               max_cost = 0.; pre_authorized = true; lease = 30.; depth = 0 } in
     let refused = match Agents.call ag (Agents.Delegate t) with
       | _ -> false
       | exception Ipc.Remote_error (_, m) -> String.starts_with ~prefix:"not_allowed" m in
     let id = Agents.call ag (Agents.Delegate { t with pre_authorized = false }) in
     let s = Agents.call ag (Agents.Status id) in
     Agents.call ag (Agents.Cancel id);
     check "agentd: from another machine, pre-authorized refused; named" (refused && s.asker = "pi400 (agent)")
       (fun () -> Printf.sprintf "refused %b, asker %s" refused s.asker));
  (* the contract net (mynos-hhmr.10): pi400 calls for offers; the offer
     its own, its budget held *)
  (match Agents.connect () with
   | exception e -> check "agentd: another machine's call for offers" false (fun () -> message e)
   | ag ->
     let c = { Agents.need = "echo for-pi400"; sees = false; budget_tokens = 4000; budget_cost = 0. } in
     match Agents.call ag (Agents.Call c) with
     | Agents.Decline why -> check "agentd: another machine's call for offers" false (fun () -> why)
     | Agents.Offer o ->
       let t = { Agents.goal = c.need; profile = ""; max_tokens = 8000; max_cost = 0.;
                 pre_authorized = false; lease = 30.; depth = 1 } in
       let larger = match Agents.call ag (Agents.Accept (o.offer_id, t)) with
         | _ -> false | exception Ipc.Remote_error (_, m) -> String.starts_with ~prefix:"not_allowed" m in
       Agents.call ag (Agents.Reject o.offer_id);
       let gone = match Agents.call ag (Agents.Accept (o.offer_id, { t with max_tokens = 4000 })) with
         | _ -> false | exception Ipc.Remote_error (_, m) -> String.starts_with ~prefix:"not_found" m in
       (* claude's limit for pi400 is spent: the offer is another model's *)
       check "agentd: another machine's call for offers: an offer within its limits; a larger \
              budget refused; rejected, gone"
         (o.model <> "claude" && larger && gone)
         (fun () -> Printf.sprintf "model %s, larger refused %b, gone %b" o.model larger gone));
  (* the board (mynos-hhmr.12) names who wrote, from the bridge *)
  (match Board.connect () with
   | exception e -> check "board: another machine's note" false (fun () -> message e)
   | b ->
     let id = Board.call b (Board.Post (Board.note "from-pi400")) in
     let it = Board.call b (Board.Item id) in
     check "board: another machine's note, its author named by the board" (it.author = "pi400")
       (fun () -> it.author));
  (* llm/1's chat_for is for this machine's programs only *)
  check "llmd: chat_for refused from another machine"
    (match Llm.call l (Llm.Chat_for ("pc2", { Llm.chat with messages = [ Llm.user "x" ] })) with
     | _ -> false
     | exception Ipc.Remote_error (_, m) -> String.starts_with ~prefix:"not_allowed" m)
    (fun () -> "answered");
  exit (if !failed = 0 then 0 else 1)
