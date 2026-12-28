(* task.byte GOAL: a task given to this user's agentd, asking nobody
   (tests/users/tasks.py): what its tools did, and how it ended *)
let () =
  let t = Agents.connect () in
  let id = Agents.call t (Agents.Delegate { goal = Sys.argv.(1); profile = ""; max_tokens = 5000; max_cost = 0.;
                                            pre_authorized = true; lease = 60.; depth = 0 }) in
  let rec go n =
    let evs, state = Agents.call t (Agents.Events (id, n, 5.)) in
    List.iter (function
        | Agents.Said s -> print_endline ("said: " ^ s) | Action s -> print_endline ("did: " ^ s)
        | Result (s, e) -> print_endline ((if e then "error: " else "result: ") ^ s) | Note s -> print_endline ("note: " ^ s)) evs;
    if state = Agents.Running then go (n + List.length evs)
    else Printf.printf "task %d: %s\n" id (Agents.state_name state) in
  go 0
