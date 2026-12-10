(* agent: a task in natural language, carried out by a language model
   with tools (module Agent; doc/decisions/llm.md, step 4):

     agent TASK...
     agent -p PROFILE ...       another model profile (llm -l)
     agent -s net,llm ...       the typed services it may use (net)
     agent -y ...               no confirmations (careful)
     agent -n TURNS ...         at most so many model calls (20)
     agent -b TOKENS ...        a budget of tokens (in and out) for the task
     agent -c COST ...          a budget of money, from the profile's prices
     agent -d ...               it may hand work to other agents: tools peers
                                and delegate (agentd here, MACHINE/agent there),
                                offers and accept_offer (a contract net)
     agent -B BOARD ...         it may use the board: board_read, board_post,
                                board_wait (boardd: "board", "pc/board"); also
                                MYNOS_BOARD=SERVICE
     agent -a SERVICE ...       confirmations asked of an approvals service
                                (approvalsd; pc/approvals: another
                                machine's), answered with approve; also
                                MYNOS_APPROVALS=SERVICE
     agent -t FILE ...          the recording's file (/tmp/agent.trc)
     agent -C ...               no task: what every model call would carry
                                (the system prompt, each tool), in bytes

   Tools: commands, files, OCaml programs (run_ocaml: type-checked, then
   run; build_ocaml: into a file, such as a window to start with &), the
   typed services (module Agent).
   What changes things is shown and done only once confirmed: y, n, or a
   (yes to all). The event recorder runs meanwhile: "trace calls FILE"
   shows what the agent, the model service and every other process did. *)

let usage () =
  prerr_endline "usage: agent [-p PROFILE] [-s SERVICE,...] [-y] [-n TURNS] [-b TOKENS] [-c COST] [-a APPROVALS] [-d] [-B BOARD] [-t FILE] [-C] TASK...";
  exit 2

let say s = print_endline s; flush stdout

(* the answer: a key on the console, or a line when the input is a file *)
let confirm what =
  print_string ("  " ^ what ^ "\n  Do it? [y/N/a] "); flush stdout;
  let answer =
    if Sys.getenv_opt "MYNOS_STDIN" <> None then
      (match In_channel.input_line stdin with Some l -> String.trim l | None -> "")
    else begin
      Mynos.console_mode ~canon:false ~echo:false ();
      Fun.protect ~finally:(fun () -> Mynos.console_mode ~canon:true ~echo:true ())
        (fun () -> match input_char stdin with
           | c -> String.make 1 c | exception End_of_file -> "")
    end in
  let a = if answer = "" then 'n' else Char.lowercase_ascii answer.[0] in
  print_endline (String.make 1 a);
  match a with 'y' -> Agent.Yes | 'a' -> Agent.All | _ -> Agent.No

let emit = function
  | Agent.Task t -> say ("agent: " ^ t)
  | Said s -> say s
  | Action a -> say ("  " ^ a)
  | Result { text; error } ->
    let first = match String.index_opt text '\n' with
      | Some i -> String.sub text 0 i ^ " ..." | None -> text in
    say (Printf.sprintf "  -> %s%s" (if error then "error: " else "")
           (if String.length first > 100 then String.sub first 0 100 ^ "..." else first))
  | Note n -> say ("agent: " ^ n)

let () =
  let profile = ref "" and services = ref [ "net" ] and yes = ref false
  and max_turns = ref 20 and trace_file = ref "/tmp/agent.trc"
  and max_tokens = ref 0 and max_cost = ref 0.
  and others = ref false and context = ref false
  and board = ref (Option.value (Sys.getenv_opt "MYNOS_BOARD") ~default:"")
  and approvals = ref (Option.value (Sys.getenv_opt "MYNOS_APPROVALS") ~default:"") in
  let rec args = function
    | "-p" :: p :: rest -> profile := p; args rest
    | "-s" :: s :: rest ->
      services := List.filter (fun s -> s <> "") (String.split_on_char ',' s); args rest
    | "-y" :: rest -> yes := true; args rest
    | "-n" :: n :: rest ->
      (match int_of_string_opt n with Some n when n > 0 -> max_turns := n | _ -> usage ());
      args rest
    | "-b" :: n :: rest ->
      (match int_of_string_opt n with Some n when n > 0 -> max_tokens := n | _ -> usage ());
      args rest
    | "-c" :: c :: rest ->
      (match float_of_string_opt c with Some c when c > 0. -> max_cost := c | _ -> usage ());
      args rest
    | "-a" :: s :: rest -> approvals := s; args rest
    | "-d" :: rest -> others := true; args rest
    | "-B" :: b :: rest -> board := b; args rest
    | "-t" :: f :: rest -> trace_file := f; args rest
    | "-C" :: rest -> context := true; args rest
    | w :: _ when String.length w > 1 && w.[0] = '-' -> usage ()
    | words -> words in
  let task = String.concat " " (args (List.tl (Array.to_list Sys.argv))) in
  if String.trim task = "" && not !context then usage ();
  (* what is handed on comes out of the task's budget *)
  let agent = ref None in
  let left () = match !agent with
    | Some a when !max_tokens > 0 -> let i, o = Agent.tokens a in !max_tokens - i - o
    | _ -> max_int in
  match Agent.create ~profile:!profile ~services:!services ~max_turns:!max_turns
          ~trace_file:!trace_file ~yes_to_all:!yes ~machine:(Machine.name ())
          ~max_tokens:!max_tokens ~max_cost:!max_cost
          ~extra:((if !others then Agents.tools ~left () else [])
                  @ (if !board <> "" then Board.tools ~service:!board ~left () else []))
          ~warn:(fun m -> prerr_endline ("agent: " ^ m)) () with
  | exception Failure m -> prerr_endline ("agent: " ^ m); exit 1
  | a when !context ->
    let parts = Agent.context a in
    List.iter (fun (name, n) -> say (Printf.sprintf "%6d  %s" n name)) parts;
    let total = List.fold_left (fun acc (_, n) -> acc + n) 0 parts in
    say (Printf.sprintf "%6d  in all, %d tools: about %d tokens a model call, before the \
                         conversation" total (List.length parts - 1) (total / 4))
  | a ->
    agent := Some a;
    let confirm =
      if !approvals = "" then confirm
      else begin
        (* asked of approvalsd (mynos-hhmr.7): this machine's name, as the
           IPC bridge announces it, and this process *)
        let machine =
          match In_channel.with_open_bin "/disk/ipc/name" In_channel.input_all with
          | n when String.trim n <> "" -> " on " ^ String.trim n
          | _ | exception Sys_error _ -> "" in
        let asker = Printf.sprintf "agent (pid %d)%s" (Mynos.getpid ()) machine in
        match Approvals.connect ~service:!approvals () with
        | exception Mynos.Error _ ->
          prerr_endline ("agent: no approvals service " ^ !approvals); exit 1
        | ap ->
          fun what ->
            say ("  " ^ what ^ "\n  asked of " ^ !approvals ^ "...");
            let noted a note =
              if note = "" then a else (say ("  the note: " ^ note); Agent.Noted (a, note)) in
            match Approvals.call ap (Approvals.Ask (asker, task, what, 0.)) with
            | Some (Approvals.Yes, note) -> say "  yes"; noted Agent.Yes note
            | Some (Approvals.All, note) -> say "  all"; noted Agent.All note
            | Some (Approvals.No, note) -> say "  no"; noted Agent.No note
            | None -> say "  no (no answer)"; Agent.No
            | exception (Ipc.Remote_error _ | Mynos.Error _) -> say "  no (no answer)"; Agent.No
      end in
    let code = Agent.run a ~emit ~confirm task in
    let i, o = Agent.tokens a in
    say (Printf.sprintf "agent: %d tokens in, %d out" i o);
    exit code
