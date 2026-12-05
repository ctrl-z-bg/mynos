(* approve: answer what agents ask before they change things (approvalsd,
   protocol approvals/1; mynos-hhmr.7).

     approve                      what waits for an answer
     approve ID y|n|a [NOTE...]   an answer: yes, no, all (yes to the rest
                                  of that task), and a note for the agent
                                  ("y but leave the .ml files")
     approve -w                   each question as it comes, answered here
                                  with a line: y, n or a, a note after it
                                  (Ctrl-C ends)
     approve -s SERVICE ...       another approvals service: a machine's,
                                  through the IPC bridge (pc/approvals) *)

let usage () =
  prerr_endline "usage: approve [-s SERVICE] [ID y|n|a [NOTE...] | -w]";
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
    | id :: w :: note ->
      (match int_of_string_opt id, of_word (String.lowercase_ascii w) with
       | Some id, Some a -> Approvals.call ap (Approvals.Answer (id, a, String.concat " " note))
       | _ -> usage ())
    | [ "-w" ] ->
      let last = ref 0 in
      while true do
        List.iter (fun (p : Approvals.pending) ->
            last := max !last p.id;
            show p;
            print_string "\tallow? [y/N/a, then a note if any] "; flush stdout;
            let a, note = match In_channel.input_line stdin with
              | Some l ->
                let l = String.trim l in
                let w, note = match String.index_opt l ' ' with
                  | Some i -> String.sub l 0 i, String.trim (String.sub l i (String.length l - i))
                  | None -> l, "" in
                (Option.value (of_word (String.lowercase_ascii w)) ~default:Approvals.No, note)
              | None -> exit 0 in
            (try Approvals.call ap (Approvals.Answer (p.id, a, note));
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
