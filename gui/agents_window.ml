(* The Agents window: the agents of a network of machines at work, live
   (mynos-hhmr.13, doc/decisions/agents.md), as the System window shows
   one machine's processes.

   A column for each machine whose agent answers (this one's agentd,
   "here", and each MACHINE/agent imported through the bridge): its
   card (processor, models, free memory), the tokens its tasks used (the
   bar: how the work is shared out), and its tasks, coloured by state; a
   task given by another machine has a line from that machine's column.
   Below, the board (boardd), as a tree, and a log of what changed. At
   the top the measures (machines, tasks running, done, failed, tokens,
   this machine's cost today, questions waiting) and "Stop everything",
   which agentd passes on to every machine and to the board. It only
   reads (Card, Tasks, the board's Changes): it renews no task's lease.

     agents.byte [-b BOARD]          BOARD: board, $MYNOS_BOARD, or the
                                     first one imported (pc/board)
     agents.byte --once [-b BOARD]   the same, once, as text *)

(* ---- what the window shows: a snapshot, every 2 s ---- *)

type machine = {
  m_name : string;                  (* "here", or the machine's *)
  card : Agents.card;
  tasks : Agents.status list;       (* newest first *)
}

type snap = {
  machines : machine list;
  board_service : string;           (* "" if none answers *)
  board : Board.item list;
  pending : int;                    (* questions waiting here (approvalsd) *)
  spent : float;                    (* this machine's llmd today, all profiles *)
  limit : float;
}

let empty = { machines = []; board_service = ""; board = []; pending = 0; spent = 0.; limit = 0. }

let registered suffix =
  match Mynos.registered () with
  | l -> List.filter_map (fun (n, _, _) ->
      if String.ends_with ~suffix:("/" ^ suffix) n then Some n else None) l
  | exception _ -> []

let board_choice given =
  match given with
  | Some s -> [ s ]
  | None ->
    (match Sys.getenv_opt "MYNOS_BOARD" with Some s when s <> "" -> [ s ] | _ -> [])
    @ [ "board" ] @ registered "board"

let gather given =
  let machines = List.filter_map (fun service ->
      match Agents.connect ~service () with
      | exception _ -> None
      | a ->
        match Agents.call a Agents.Card with
        | exception _ -> None
        | card ->
          let tasks = try Agents.call a Agents.Tasks with _ -> [] in
          Some { m_name = (if service = "agent" then "here" else Filename.dirname service);
                 card; tasks })
      ("agent" :: registered "agent") in
  let rec board = function
    | [] -> ("", [])
    | s :: rest ->
      match Board.call (Board.connect ~service:s ()) (Board.Changes (0, 0.)) with
      | items, _ -> (s, items)
      | exception _ -> board rest in
  let board_service, items = board (board_choice given) in
  let pending = try List.length (Approvals.call (Approvals.connect ()) Approvals.Pending)
    with _ -> 0 in
  let spent, limit = match Llm.call (Llm.connect ()) Llm.Usage with
    | u :: _ -> (u.Llm.spent, u.Llm.limit_cost)
    | [] -> (0., 0.)
    | exception _ -> (0., 0.) in
  { machines; board_service; board = items; pending; spent; limit }

(* ---- the measures ---- *)

let all_tasks s = List.concat_map (fun m -> List.map (fun t -> (m.m_name, t)) m.tasks) s.machines
let tokens (t : Agents.status) = t.tokens_in + t.tokens_out
let count st s = List.length (List.filter (fun (_, (t : Agents.status)) -> List.mem t.state st)
                                (all_tasks s))

let measures s =
  let total = List.fold_left (fun n (_, t) -> n + tokens t) 0 (all_tasks s) in
  Printf.sprintf "%d machine%s · %d running · %d done · %d stopped · %d tokens%s%s"
    (List.length s.machines) (if List.length s.machines = 1 then "" else "s")
    (count [ Agents.Running ] s) (count [ Agents.Done ] s)
    (count [ Agents.Stopped; Agents.Cancelled ] s) total
    (if s.spent > 0. || s.limit > 0. then
       Printf.sprintf " · today here %.4g%s" s.spent
         (if s.limit > 0. then Printf.sprintf " of %g" s.limit else "")
     else "")
    (if s.pending > 0 then Printf.sprintf " · %d question%s waiting" s.pending
         (if s.pending = 1 then "" else "s") else "")

(* the machine that gave a task: "pi400 (agent)" -> pi400; "board #3,
   for pc" -> the board; "here" -> here *)
let giver (t : Agents.status) =
  if String.starts_with ~prefix:"board #" t.asker then "board"
  else match String.index_opt t.asker ' ' with
    | Some i -> String.sub t.asker 0 i
    | None -> t.asker

(* ---- what changed: a log ---- *)

let changes (before : snap) (now : snap) =
  let key m (t : Agents.status) = (m, t.id) in
  let old = List.map (fun (m, t) -> (key m t, t)) (all_tasks before) in
  let tasks = List.filter_map (fun (m, (t : Agents.status)) ->
      match List.assoc_opt (key m t) old with
      | None -> Some (Printf.sprintf "%s: task %d %s, for %s: %s" m t.id
                        (Agents.state_name t.state) t.asker t.goal_of)
      | Some o when o.state <> t.state ->
        Some (Printf.sprintf "%s: task %d %s (%d tokens)" m t.id (Agents.state_name t.state)
                (tokens t))
      | Some _ -> None) (all_tasks now) in
  let board = List.filter_map (fun (i : Board.item) ->
      match List.find_opt (fun (o : Board.item) -> o.id = i.id) before.board with
      | Some o when o.version = i.version -> None
      | _ -> Some ("board: " ^ Board.show i)) now.board in
  let machines = List.filter_map (fun m ->
      if List.exists (fun o -> o.m_name = m.m_name) before.machines then None
      else Some (m.m_name ^ ": its agent answers")) now.machines
    @ List.filter_map (fun o ->
        if List.exists (fun m -> m.m_name = o.m_name) now.machines then None
        else Some (o.m_name ^ ": its agent no longer answers")) before.machines in
  machines @ tasks @ board

(* ---- as text (--once) ---- *)

let print s =
  print_endline (measures s);
  List.iter (fun m ->
      Printf.printf "%s: %s, models %s, %d MB free\n" m.m_name m.card.processor
        (String.concat ", " (List.map (fun (p, sees) -> p ^ (if sees then " (sees)" else ""))
                               m.card.profiles)) m.card.free_mb;
      List.iter (fun (t : Agents.status) ->
          Printf.printf "  task %d %s, for %s, %d tokens: %s\n" t.id (Agents.state_name t.state)
            t.asker (tokens t) t.goal_of) m.tasks) s.machines;
  if s.board_service <> "" then begin
    Printf.printf "board (%s):\n" s.board_service;
    List.iter (fun i -> print_endline ("  " ^ Board.show i)) s.board
  end

(* ---- the window ---- *)

let width = 1000 and height = 700

let state_colours = function
  | Agents.Running -> (0xDCE9F7, 0x2F6FB0)
  | Agents.Done -> (0xE3F2E1, 0x3C8A3C)
  | Agents.Stopped -> (0xF7E0DC, 0xB0452F)
  | Agents.Cancelled -> (0xE8E8E8, 0x8A8A8A)

let board_colour = function
  | Board.Open -> 0xB07A1F | Board.Taken -> 0x2F6FB0 | Board.Done -> 0x3C8A3C
  | Board.Failed -> 0xB0452F | Board.Dropped -> 0x8A8A8A

type sel = No_sel | Task of string * int | Item of int

type st = {
  mutable snap : snap;
  mutable log : (float * string) list;     (* newest first *)
  mutable sel : sel;
  mutable confirm_stop : float;            (* the first click's time, 0: none *)
  mutable said : string;
}

let lock = Mutex.create ()
let latest = ref None
let started = Mynos.uptime ()

let clock t =
  let s = int_of_float (t -. started) in
  Printf.sprintf "%02d:%02d" (s / 60) (s mod 60)

let stop_everything s =
  match Agents.stop () with
  | n -> Printf.sprintf "Stopped: %d task(s) here, passed on to the other machines and the board." n
  | exception _ ->
    (* no agentd here: each machine's, the same stop *)
    let id = Printf.sprintf "window-%.6f" (Mynos.uptime ()) in
    let n = List.fold_left (fun n m ->
        n + (try Agents.call (Agents.connect ~service:(if m.m_name = "here" then "agent"
                                                         else m.m_name ^ "/agent") ())
                   (Agents.Stop id) with _ -> 0)) 0 s.machines in
    (try ignore (Board.call (Board.connect ~service:s.board_service ()) (Board.Stop ()))
     with _ -> ());
    Printf.sprintf "Stopped: %d task(s)." n

let window given =
  (* the snapshots, in a domain of their own: a machine slow to answer
     does not hold the window *)
  ignore (Domain.spawn (fun () ->
      Gc.set { (Gc.get ()) with Gc.minor_heap_size = 32768 };
      let rec go () =
        let s = try gather given with _ -> empty in
        Mutex.protect lock (fun () -> latest := Some s);
        Mynos.sleep 2.;
        go () in
      go ()));
  let st = { snap = empty; log = []; sel = No_sel; confirm_stop = 0.; said = "" } in
  Gui.run ~title:"Agents" ~tick:0.5 ~resizable:(640, 420) width height st (fun ui st ->
      let w = Gui.width ui and h = Gui.height ui in
      let g = ui.Gui.g in
      (match Mutex.protect lock (fun () -> let s = !latest in latest := None; s) with
       | Some s ->
         let now = Mynos.uptime () in
         st.log <- List.filteri (fun i _ -> i < 200)
             (List.rev_map (fun l -> (now, l)) (changes st.snap s) @ st.log);
         st.snap <- s
       | None -> ());
      let s = st.snap in
      (* the title bar, the measures, the buttons *)
      Gfx.fill g 0 0 w 30 0x1B3A57;
      Gui.label ~colour:0xFFFFFF ~bold:true ui 12 7 "Agents";
      ignore (Gfx.text g 80 7 "the agents of the network at work" 0xB8C7D3);
      ignore (Gui.text ~max:((w - 330) / Gfx.char_w) ui 12 40 (measures s) Gui.foreground);
      if s.pending > 0 && Gui.button ui (w - 316) 36 100 "Approvals" then Gui.spawn "/bin/approvals.byte";
      let armed = Mynos.uptime () -. st.confirm_stop < 4. in
      if Gui.button ui (w - 208) 36 196 (if armed then "Click again to stop" else "Stop everything")
      then begin
        if armed then (st.said <- stop_everything s; st.confirm_stop <- 0.)
        else st.confirm_stop <- Mynos.uptime ()
      end;
      (* the machines, a column each *)
      let top = 70 and mid = max 260 (h * 55 / 100) in
      let n = max 1 (List.length s.machines) in
      let cw = max 170 ((w - 24) / n) in
      let column = List.mapi (fun i m -> (m.m_name, 12 + i * cw)) s.machines in
      let max_tok = List.fold_left (fun a m ->
          max a (List.fold_left (fun a t -> a + tokens t) 0 m.tasks)) 1 s.machines in
      if s.machines = [] then
        ignore (Gfx.text g 14 (top + 10)
                  "No agent answers: start agentd.byte here, or import another machine's \
                   (ipc import pc agent)." Gui.muted);
      let task_boxes = ref [] in
      Gfx.with_clip 0 top w (mid - top) (fun () ->
          List.iter (fun m ->
              let x = List.assoc m.m_name column and bw = cw - 12 in
              Gui.panel ~colour:0xF2F5F8 ui x top bw 78;
              ignore (Gui.text ~bold:true ~max:(bw / Gfx.char_w - 1) ui (x + 8) (top + 4)
                        (if m.m_name = "here" && m.card.machine <> "" then
                           m.card.machine ^ " (here)" else m.m_name) 0x1A2228);
              ignore (Gfx.text ~max:(bw / Gfx.char_w - 1) g (x + 8) (top + 22)
                        (Printf.sprintf "%s, %d MB free" m.card.processor m.card.free_mb) Gui.muted);
              ignore (Gfx.text ~max:(bw / Gfx.char_w - 1) g (x + 8) (top + 38)
                        (String.concat ", " (List.map (fun (p, sees) ->
                             p ^ (if sees then " (sees)" else "")) m.card.profiles)) Gui.muted);
              let used = List.fold_left (fun a t -> a + tokens t) 0 m.tasks in
              Gfx.fill g (x + 8) (top + 58) (bw - 16) 10 0xDDE3E8;
              Gfx.fill g (x + 8) (top + 58) ((bw - 16) * used / max_tok) 10 0x2F6FB0;
              let y = ref (top + 88) in
              List.iter (fun (t : Agents.status) ->
                  if !y + 40 < mid then begin
                    let fill, edge = state_colours t.state in
                    let selected = st.sel = Task (m.m_name, t.id) in
                    Gfx.fill g x !y bw 40 fill;
                    Gfx.rect g x !y bw 40 (if selected then 0x000000 else edge);
                    ignore (Gfx.text ~max:(bw / Gfx.char_w - 1) g (x + 6) (!y + 4)
                              (Printf.sprintf "%d %s · %d tok · %s" t.id (Agents.state_name t.state)
                                 (tokens t) t.asker) edge);
                    ignore (Gfx.text ~max:(bw / Gfx.char_w - 1) g (x + 6) (!y + 21) t.goal_of
                              0x1A2228);
                    task_boxes := ((m.m_name, t.id), (x, !y, bw), giver t) :: !task_boxes;
                    if ui.Gui.clicked && Gui.hovered ui x !y bw 40 then st.sel <- Task (m.m_name, t.id);
                    y := !y + 46
                  end) m.tasks) s.machines;
          (* a line from the machine that gave a running task *)
          List.iter (fun ((m, id), (x, y, bw), from) ->
              match List.assoc_opt from column with
              | Some fx when from <> m ->
                let running = List.exists (fun mm -> mm.m_name = m && List.exists (fun (t : Agents.status) ->
                    t.id = id && t.state = Agents.Running) mm.tasks) s.machines in
                if running then begin
                  let sx = fx + (cw - 12) / 2 and tx = if fx < x then x else x + bw in
                  Gfx.line g sx (top + 78) tx (y + 20) 0x2F6FB0
                end
              | _ -> ()) !task_boxes);
      (* the board, and the log *)
      let bh = h - mid - 36 in
      let half = w / 2 in
      Gui.label ~bold:true ui 12 mid
        (if s.board_service = "" then "The board: none (boardd.byte)"
         else "The board (" ^ s.board_service ^ ")");
      Gui.scroll ui 1 8 (mid + 20) (half - 14) (bh - 20) (fun y0 ->
          let y = ref (y0 + 4) in
          let ids = List.map (fun (i : Board.item) -> i.id) s.board in
          let rec item indent (i : Board.item) =
            let colour = if i.kind = Board.Task then board_colour i.state else Gui.muted in
            let line = String.make (2 * indent) ' ' ^ Board.show i in
            if ui.Gui.clicked && Gui.hovered ui 8 !y (half - 30) Gfx.char_h then st.sel <- Item i.id;
            ignore (Gfx.text ~max:((half - 40) / Gfx.char_w) g 12 !y line
                      (if st.sel = Item i.id then 0x000000 else colour));
            y := !y + Gfx.char_h + 4;
            List.iter (fun (k : Board.item) -> if k.parent = i.id then item (indent + 1) k) s.board in
          List.iter (fun (i : Board.item) ->
              if i.parent = 0 || not (List.mem i.parent ids) then item 0 i) s.board;
          if s.board = [] then
            ignore (Gfx.text g 12 !y (if s.board_service = "" then "" else "Nothing on it.") Gui.muted);
          !y - y0 + 4);
      Gui.label ~bold:true ui (half + 4) mid "What changed";
      Gui.scroll ui 2 (half + 4) (mid + 20) (w - half - 16) (bh - 20) (fun y0 ->
          let y = ref (y0 + 4) in
          List.iter (fun (t, l) ->
              ignore (Gfx.text ~max:((w - half - 40) / Gfx.char_w) g (half + 10) !y
                        (clock t ^ "  " ^ l) Gui.foreground);
              y := !y + Gfx.char_h + 4) st.log;
          !y - y0 + 4);
      (* the selection, or the last word *)
      let detail = match st.sel with
        | Task (m, id) ->
          (match List.find_opt (fun mm -> mm.m_name = m) s.machines with
           | Some mm ->
             (match List.find_opt (fun (t : Agents.status) -> t.id = id) mm.tasks with
              | Some t -> Printf.sprintf "%s, task %d, %s, for %s, %d tokens in, %d out: %s" m t.id
                            (Agents.state_name t.state) t.asker t.tokens_in t.tokens_out t.goal_of
              | None -> "")
           | None -> "")
        | Item id ->
          (match List.find_opt (fun (i : Board.item) -> i.id = id) s.board with
           | Some i -> Board.show i ^ (if i.kind = Board.Task then
                                         Printf.sprintf " (%d tokens used)" i.tokens else "")
           | None -> "")
        | No_sel -> st.said in
      Gfx.fill g 0 (h - 28) w 28 0xEEF1F4;
      ignore (Gui.text ~max:((w - 24) / Gfx.char_w) ui 12 (h - 22) detail Gui.foreground);
      st)

let () =
  let rec args once board = function
    | "--once" :: rest -> args true board rest
    | "-b" :: b :: rest -> args once (Some b) rest
    | [] -> (once, board)
    | _ -> prerr_endline "usage: agents.byte [--once] [-b BOARD]"; exit 2 in
  match args false None (List.tl (Array.to_list Sys.argv)) with
  | true, board -> print (gather board)
  | false, board -> window board
