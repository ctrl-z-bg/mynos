(* whois: what a user's program learns and gets from power/1 (mynos-6f9x,
   tests/users/power.py).
     whois.byte                     who is in, as init says it
     whois.byte NAME PASSWORD       the machine off, with that password *)
let () =
  try
    match Sys.argv with
    | [| _; name; password |] -> Power.call (Power.Allowed (false, name, password)); print_endline "power: allowed"
    | _ ->
      let p = Power.call Power.People in
      Printf.printf "power: at once %b; in: %s; administrators: %s.\n" p.at_once
        (String.concat "; " (List.map (fun (n, w) -> n ^ " (" ^ w ^ ")") p.others)) (String.concat " " p.admins)
  with Ipc.Remote_error (_, m) -> Printf.printf "power: %s\n" m
