(* board: the board shared by the agents, from the shell (module Board;
   mynos-hhmr.12).

     board [-s SERVICE]                    the tasks, as a tree, and the notes
     board [-s SERVICE] show ID            a task and everything under it
     board [-s SERVICE] post [-b TOKENS] [-p] [-u ID] TEXT...
                                           a task (20000 tokens; -p: it needs
                                           a model that sees; -u: a part of ID)
     board [-s SERVICE] note [-u ID] TEXT...   a note (on a task: to its agent)
     board [-s SERVICE] watch              the changes, as they come
     board [-s SERVICE] stop               every open or taken task dropped

   SERVICE: "board", or $MYNOS_BOARD, or another machine's ("pc/board"). *)

let usage () =
  prerr_endline "usage: board [-s SERVICE] [show ID | post [-b TOKENS] [-p] [-u ID] TEXT... | \
                 note [-u ID] TEXT... | watch | stop]";
  exit 2

let fail e =
  prerr_endline ("board: " ^ (match e with
      | Ipc.Remote_error (_, m) | Failure m -> m
      | Mynos.Error _ -> "no board here (boardd.byte &)"
      | e -> Printexc.to_string e));
  exit 1

let tree items =
  let tasks = List.filter (fun (i : Board.item) -> i.kind = Board.Task) items in
  let ids = List.map (fun (i : Board.item) -> i.id) tasks in
  let rec print indent (t : Board.item) =
    print_endline (indent ^ Board.show t);
    List.iter (fun (i : Board.item) ->
        if i.parent = t.id then
          if i.kind = Board.Task then print (indent ^ "  ") i
          else print_endline (indent ^ "  " ^ Board.show i)) items in
  List.iter (fun (t : Board.item) -> if not (List.mem t.parent ids) then print "" t) tasks;
  List.iter (fun (i : Board.item) ->
      if i.kind = Board.Note && not (List.mem i.parent ids) then print_endline (Board.show i)) items;
  if items = [] then print_endline "the board is empty"

let () =
  let rec opts service = function
    | "-s" :: s :: rest -> opts (Some s) rest
    | rest -> (service, rest) in
  let service, args = opts None (List.tl (Array.to_list Sys.argv)) in
  let b = try Board.connect ?service () with e -> fail e in
  let call r = try Board.call b r with e -> fail e in
  let rec post_opts budget sees under = function
    | "-b" :: n :: rest -> post_opts (int_of_string_opt n) sees under rest
    | "-p" :: rest -> post_opts budget true under rest
    | "-u" :: n :: rest -> post_opts budget sees (int_of_string_opt n) rest
    | rest -> (budget, sees, under, String.concat " " rest) in
  match args with
  | [] -> tree (fst (call (Board.Changes (0, 0.))))
  | [ "show"; id ] ->
    (match int_of_string_opt id with
     | None -> usage ()
     | Some id ->
       match (try Board.thread b id with e -> fail e) with
       | [] -> prerr_endline (Printf.sprintf "board: no item #%d" id); exit 1
       | items -> List.iter (fun i -> print_endline (Board.show i)) items)
  | "post" :: rest ->
    (match post_opts (Some 20000) false None rest with
     | Some budget, sees, under, text when text <> "" ->
       Printf.printf "task #%d\n" (call (Board.Post (Board.task ?parent:under ~sees ~budget text)))
     | _ -> usage ())
  | "note" :: rest ->
    (match post_opts None false None rest with
     | _, _, under, text when text <> "" ->
       Printf.printf "note #%d\n" (call (Board.Post (Board.note ?parent:under text)))
     | _ -> usage ())
  | [ "watch" ] ->
    let rec go v =
      let items, v = call (Board.Changes (v, 30.)) in
      List.iter (fun i -> print_endline (Board.show i)) items;
      go v in
    go (snd (call (Board.Changes (0, 0.))))
  | [ "stop" ] -> Printf.printf "%d task(s) dropped\n" (call (Board.Stop ()))
  | _ -> usage ()
