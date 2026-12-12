(* The agent window (doc/decisions/gui.md, phase 4): a conversation with
   the agent (module Agent). The task is typed at the bottom; the model's
   words, the actions of its tools and their results scroll above; what
   changes things is shown in the conversation and waits for a button at
   the bottom, in place of the task's field: Allow, Deny, or Allow all. A
   follow-up continues the same conversation.

   The agent runs in a domain of its own (a model call takes seconds); it
   adds events to the log, and waits on a condition for the answer to a
   confirmation. The window's domain draws, at every event and four times a
   second while the agent works.

   Started as ask.byte (the same program), it is "Ask MyNOS": the agent is
   MyNOS's voice (module Voice), speaking as the system, and the window
   serves "mynos" (protocol mynos/1: ask a question, get the answer; what
   would change things is not done), for other programs and the Services
   window. *)

let voice = Filename.basename Sys.argv.(0) = "ask.byte"

type entry =
  | You of string
  | Said of string
  | Action of string
  | Result of string * bool
  | Note of string
  | Problem of string

let lock = Mutex.create ()
let answered = Condition.create ()

type state = {
  mutable log : entry list;                  (* newest first *)
  mutable count : int;
  mutable drawn : int;                       (* entries at the last frame *)
  mutable running : bool;
  mutable pending : (string * Agent.answer option ref) option;
  mutable input : string;
  mutable model : string;
}

let add st e = st.log <- e :: st.log; st.count <- st.count + 1

(* ---- text, wrapped to the conversation's width ---- *)

let wrap cols text =
  List.concat_map (fun line ->
      let out = ref [] and cur = Buffer.create 96 in
      let flush () = out := Buffer.contents cur :: !out; Buffer.clear cur in
      List.iter (fun w ->
          if Buffer.length cur > 0
          && Gfx.cells (Buffer.contents cur) + 1 + Gfx.cells w > cols then flush ();
          let w = ref w in
          while Gfx.cells !w > cols do            (* a word longer than a line *)
            if Buffer.length cur > 0 then flush ();
            (* cols characters: a byte that continues one is not a start *)
            let i = ref 0 and n = ref 0 in
            while !n < cols do
              incr i;
              while !i < String.length !w && Char.code !w.[!i] land 0xC0 = 0x80 do incr i done;
              incr n
            done;
            out := String.sub !w 0 !i :: !out;
            w := String.sub !w !i (String.length !w - !i)
          done;
          if Buffer.length cur > 0 then Buffer.add_char cur ' ';
          Buffer.add_string cur !w)
        (String.split_on_char ' ' (Gfx.expand_tabs line));
      flush ();
      List.rev !out)
    (String.split_on_char '\n' text)

let first_lines n text =
  let lines = String.split_on_char '\n' (String.trim text) in
  let shown = List.filteri (fun i _ -> i < n) lines in
  String.concat "\n" shown
  ^ (if List.length lines > n then Printf.sprintf "\n... (%d lines)" (List.length lines) else "")

(* ---- the agent's side ---- *)

let start st session task =
  st.running <- true;
  ignore (Domain.spawn (fun () ->
      let emit e =
        Mutex.lock lock;
        add st (match e with
            | Agent.Task _ -> You task
            | Said s -> Said s
            | Action a -> Action a
            | Result { text; error } -> Result (text, error)
            | Note n -> Note n);
        Mutex.unlock lock in
      let confirm what =
        (* with approvalsd running (mynos-hhmr.7), the question is also
           posted there: answered by these buttons, or by approve, the
           Approvals window, another machine, whichever comes first *)
        let posted =
          match Approvals.connect () with
          | ap ->
            (match Approvals.call ap (Approvals.Post (Printf.sprintf "agent window (pid %d)"
                                                         (Mynos.getpid ()), task, what)) with
             | id -> Some (ap, id)
             | exception _ -> None)
          | exception _ -> None in
        Mutex.lock lock;
        let answer = ref None in
        st.pending <- Some (what, answer);
        Mutex.unlock lock;
        (* an answer from elsewhere: one call that waits for it (not asked
           again and again: the task's recording would fill with them) *)
        let elsewhere = Option.map (fun (_, id) -> Domain.spawn (fun () ->
            match Approvals.call (Approvals.connect ()) (Approvals.Result (id, 0.)) with
            | Some (a, note) ->
              let a = match a with
                | Approvals.Yes -> Agent.Yes | Approvals.No -> Agent.No | Approvals.All -> Agent.All in
              Mutex.lock lock;
              if !answer = None then begin
                answer := Some (if note = "" then a else Agent.Noted (a, note));
                Condition.broadcast answered
              end;
              Mutex.unlock lock
            | None | exception _ -> ())) posted in
        Mutex.lock lock;
        while !answer = None do Condition.wait answered lock done;
        Mutex.unlock lock;
        (* answered here: taken back from the others, which lets the call
           above go *)
        Option.iter (fun (ap, id) -> try Approvals.call ap (Approvals.Withdraw id) with _ -> ()) posted;
        Option.iter Domain.join elsewhere;
        Mutex.lock lock;
        st.pending <- None;
        let rec shown = function
          | Agent.No -> add st (Note ("denied: " ^ what))
          | Agent.All -> add st (Action what); add st (Note "(allowed, and all after)")
          | Agent.Noted (a, note) -> shown a; add st (Note ("the note: " ^ note))
          | Agent.Yes -> add st (Action what) in
        shown (Option.get !answer);
        Mutex.unlock lock;
        Option.get !answer in
      (match Agent.run session ~emit ~confirm task with
       | _ -> ()
       | exception e -> Mutex.lock lock; add st (Problem (Printexc.to_string e)); Mutex.unlock lock);
      Mutex.lock lock;
      st.running <- false;
      Mutex.unlock lock))

(* ---- Ask MyNOS's service: mynos/1 ---- *)

type _ request = Ask : string -> string request

module Protocol = struct
  let id = "mynos/1"
  let summary = "MyNOS itself, answering in the first person (a language model with \
                 tools to look at the system): ask what it is, what it is doing, how \
                 to do something. It only looks: what would change things is not done."
  let requests = Ipc.[
      request ~safe:true 0 "ask" "A question to MyNOS: its answer, after it has looked."
        Wire.(field "question" string) Wire.string ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) =
    match r with Ask q -> Wire.write w Wire.int 0; Wire.write w Wire.string q
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request (Ask (Wire.read r Wire.string))
    | n -> raise (Wire.Error (Printf.sprintf "mynos: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function Ask _ -> Wire.string
end

module Service = Ipc.Make (Protocol)

(* one question at a time, in a session of its own *)
let serve_mynos () =
  let session = lazy (Voice.create ~warn:ignore ()) in
  let one = Mutex.create () in
  ignore (Domain.spawn (fun () ->
      try
        Service.serve "mynos" { Service.handle = fun (type a) _ (r : a request) : a ->
            match r with
            | Ask q ->
              Mutex.protect one (fun () ->
                  let said = ref [] in
                  let emit = function Agent.Said s -> said := s :: !said | _ -> () in
                  let a = Lazy.force session in
                  Agent.forget a;
                  ignore (Agent.run a ~emit ~confirm:(fun _ -> Agent.No) q);
                  String.concat "\n\n" (List.rev !said)) }
      with _ -> ()))

(* ---- the window ---- *)

let width = 760 and height = 560
let conv_x = 8 and conv_y = 40 and conv_w = 744 and conv_h = 450
let cols = (conv_w - 32) / Gfx.char_w

let () =
  let st = { log = []; count = 0; drawn = 0; running = false; pending = None;
             input = ""; model = "" } in
  let session =
    let warn m = add st (Note m) in
    match (if voice then Voice.create ~warn () else Agent.create ~warn ~machine:(Machine.name ()) ()) with
    | a ->
      (match Llm.call (Llm.connect ()) Llm.Profiles with
       | (name, _, model) :: _ -> st.model <- Printf.sprintf "%s (%s)" name model
       | [] -> ()
       | exception (Ipc.Remote_error (_, m)) -> add st (Problem m)
       | exception _ -> ());
      Some a
    | exception Failure m -> add st (Problem m); None in
  if voice then begin
    if session <> None then serve_mynos ();
    add st (Note "I am MyNOS. Ask me what I am, what I am doing now, or how to do \
                  something; I look before I answer. For example: Who are you? \
                  What are you doing right now? Which of your services is the \
                  busiest? How does a program talk to a service? (A language model \
                  speaks for me, with my tools to look at myself.)")
  end else
    add st (Note "Ask the agent to do something in MyNOS. What changes things waits for your yes.");
  let title = if voice then "Ask MyNOS" else "Agent" in
  Gui.run ~title ~tick:0.25 ~resizable:(480, 320) width height () (fun ui () ->
      (* resizable: the size as it is now *)
      let width = Gui.width ui and height = Gui.height ui in
      let conv_w = width - 16 and conv_h = height - 110 in
      let cols = (conv_w - 32) / Gfx.char_w in
      Mutex.lock lock;
      Fun.protect ~finally:(fun () -> Mutex.unlock lock) (fun () ->
          let g = ui.Gui.g in
          (* the header *)
          Gfx.fill g 0 0 width 34 0x1B3A57;
          Gui.label ~colour:0xFFFFFF ~bold:true ui 12 9 title;
          let info = match session with
            | None -> "no language model service"
            | Some a ->
              let i, o = Agent.tokens a in
              Printf.sprintf "%s  \xc2\xb7  %d tokens in, %d out"
                (if st.model = "" then "no model configured" else st.model) i o in
          ignore (Gfx.text g (width - 12 - 8 * Gfx.cells info) 9 info 0xB8C7D3);
          (* the conversation: the newest at the bottom *)
          if st.count <> st.drawn then (Gui.scroll_to_end ui 1; st.drawn <- st.count);
          Gui.scroll ui 1 conv_x conv_y conv_w conv_h (fun top ->
              let y = ref (top + 8) in
              let lines ?(bold = false) colour x text =
                List.iter (fun l ->
                    ignore (Gui.text ~bold ui x !y l colour); y := !y + 18) (wrap cols text) in
              List.iter (fun e ->
                  (match e with
                   | You t ->
                     y := !y + 6;
                     Gfx.fill g (conv_x + 8) !y 4 (18 * List.length (wrap cols t)) 0xF29B38;
                     lines ~bold:true Gui.foreground (conv_x + 20) t
                   | Said s -> lines Gui.foreground (conv_x + 12) s
                   | Action a -> lines Gui.accent (conv_x + 12) ("\xc2\xbb " ^ a)
                   | Result (text, error) ->
                     lines (if error then 0xC62828 else Gui.muted) (conv_x + 28)
                       (first_lines 6 text)
                   | Note n -> lines Gui.muted (conv_x + 12) n
                   | Problem p -> lines 0xC62828 (conv_x + 12) p);
                  y := !y + 4)
                (List.rev st.log);
              (* a confirmation: the action, and the buttons *)
              (match st.pending with
               | None ->
                 if st.running then
                   lines Gui.muted (conv_x + 12)
                     ("working" ^ String.make (1 + int_of_float (Mynos.uptime () *. 3.) mod 3) '.')
               | Some (what, _) ->
                 let h = 18 * List.length (wrap cols what) + 40 in
                 Gfx.fill g (conv_x + 8) !y (conv_w - 40) h 0xFFF4E0;
                 Gfx.rect g (conv_x + 8) !y (conv_w - 40) h 0xF29B38;
                 y := !y + 8;
                 Gui.label ~bold:true ui (conv_x + 20) !y "Allow this?";
                 y := !y + 22;
                 lines Gui.foreground (conv_x + 20) what;
                 y := !y + 10);
              !y - top + 8);
          let fy = conv_y + conv_h + 12 in
          (match st.pending with
           | Some (_, answer) ->
             (* the answer, where the task is typed otherwise *)
             let reply a = answer := Some a; Condition.signal answered in
             if Gui.button ui conv_x (fy - 2) 110 "Allow" then reply Agent.Yes;
             if Gui.button ui (conv_x + 120) (fy - 2) 110 "Deny" then reply Agent.No;
             if Gui.button ui (conv_x + 240) (fy - 2) 130 "Allow all" then reply Agent.All;
             Gui.label ~colour:Gui.muted ui (conv_x + 384) (fy + 3)
               "Allow all: no more questions for this window."
           | None ->
             (* the task *)
             let v = Gui.text_field ui 2 conv_x fy (conv_w - 256) st.input in
             (* the last task's recording, in the recordings window *)
             (match session with
              | Some a when not st.running && Sys.file_exists (Agent.trace_file a) ->
                if Gui.button ui (conv_x + conv_w - 244) (fy - 2) 120 "Recording" then
                  Gui.spawn ~args:[ Agent.trace_file a ] "/bin/recordings.byte"
              | _ -> ());
             let enter = List.exists (fun k -> k = "\r" || k = "\n") ui.keys in
             st.input <- v;
             let send = Gui.button ui (conv_x + conv_w - 116) (fy - 2) 116
                 (if st.running then "Working" else "Send") || enter in
             match session with
             | Some a when send && not st.running && String.trim st.input <> "" ->
               let task = String.trim st.input in
               st.input <- "";
               start st a task
             | _ -> ());
          Gui.label ~colour:Gui.muted ui conv_x (fy + 32)
            "Enter sends. A follow-up continues the conversation; what changes \
             things asks first.";
          ui.Gui.field <- 2));
  exit 0
