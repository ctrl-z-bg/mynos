(* shutdown: turn the machine off (init does it: module Power).

     shutdown        turn it off
     shutdown -r     restart it (the command reboot: the file reboot) *)

(* (who is no administrator, unless sitting here alone, waits for one's yes:
   approvals; the menu's items ask for a password instead: gui/turnoff.ml) *)
let ask f =
  if not (try (Power.call Power.People).at_once with Ipc.Remote_error _ -> true) then
    print_endline "An administrator is asked, for two minutes.";
  try f () with Ipc.Remote_error (_, m) -> prerr_endline ("shutdown: " ^ m); exit 1

let () =
  match Array.to_list Sys.argv with
  | [ _ ] -> ask Power.shutdown
  | [ _; "-r" ] -> ask Power.reboot
  | _ -> prerr_endline "usage: shutdown [-r]"; exit 2
