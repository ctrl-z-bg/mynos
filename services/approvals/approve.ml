(* approve: answer what agents ask before they change things (approvalsd,
   protocol approvals/1; mynos-hhmr.7).

     approve                      what waits for an answer
     approve ID y|n|a             an answer: yes, no, all (yes to the rest
                                  of that task)
     approve -w                   each question as it comes, answered here
                                  with a key (y, n, a; Ctrl-C ends)
     approve -s SERVICE ...       another approvals service: a machine's,
                                  through the IPC bridge (pc/approvals) *)

let usage () =
  prerr_endline "usage: approve [-s SERVICE] [ID y|n|a | -w]";
  exit 2

let show (p : Approvals.pending) =
  Printf.printf "%d\t%s\t%s\n\ttask: %s\n%!" p.id p.asker p.action p.task

let of_word = function
  | "y" | "yes" -> Some Approvals.Yes
  | "n" | "no" -> Some No
  | "a" | "all" -> Some All
  | _ -> None

let () =
  let service = ref "approvals" in
  let rec args = function
    | "-s" :: s :: rest -> service := s; args rest
    | rest -> rest in
  let rest = args (List.tl (Array.to_list Sys.argv)) in
  match
    let ap = Approvals.connect ~service:!service () in
    match rest with
    | [] ->
      (match Approvals.call ap Approvals.Pending with
       | [] -> print_endline "nothing waits for an answer"
       | ps -> List.iter show ps)
    | [ id; w ] ->
      (match int_of_string_opt id, of_word (String.lowercase_ascii w) with
       | Some id, Some a -> Approvals.call ap (Approvals.Answer (id, a))
       | _ -> usage ())
    | [ "-w" ] ->
      let last = ref 0 in
      while true do
        List.iter (fun (p : Approvals.pending) ->
            last := max !last p.id;
            show p;
            print_string "\tallow? [y/N/a] "; flush stdout;
            let a = match In_channel.input_line stdin with
              | Some l -> Option.value (of_word (String.lowercase_ascii (String.trim l)))
                            ~default:Approvals.No
              | None -> exit 0 in
            (try Approvals.call ap (Approvals.Answer (p.id, a));
               Printf.printf "\t%s\n%!" (Approvals.answer_name a)
             with Ipc.Remote_error (_, m) -> Printf.printf "\t%s\n%!" m))
          (Approvals.call ap (Approvals.Wait (!last, 60.)))
      done
    | _ -> usage ()
  with
  | () -> ()
  | exception Ipc.Remote_error (_, m) -> prerr_endline ("approve: " ^ m); exit 1
  | exception Mynos.Error _ ->
    prerr_endline ("approve: no " ^ !service ^ " service (start approvalsd.byte &)"); exit 1
