(* MyNOS BASIC at Ready. (doc/decisions/basic.md, "Lines, numbers and
   labels", "RUN, CONT and the state", "Esc"): a line typed with a number
   goes into the program, one without runs at once; RUN, CONT, LIST, NEW,
   CLEAR, RENUM, SAVE, LOAD, DIR.

   The same for the window and for the tests: what is typed comes from
   [read], what is written goes to the interpreter's host. *)

exception Abandon                       (* the stopped program given up *)
exception Restart of string             (* given up for a command: RUN *)
exception Quit                          (* no more input *)
exception Line_stopped                  (* Esc in a line typed at Ready. *)

type mode = Interactive | Batch         (* Batch: a Break ends the program (tests, basic FILE) *)

type t = {
  m : Interp.t;
  mutable lines : string list;          (* the program's text *)
  mutable changed : bool;               (* since the program stopped: no CONT *)
  mutable compiled : bool;              (* m.program is the text's *)
  mutable stopped : bool;
  mutable running : bool;               (* a program runs (not a line typed) *)
  mutable read : unit -> string option; (* a line typed at Ready. *)
  mutable dir : string;                 (* SAVE, LOAD and DIR's *)
  mutable mode : mode;
  mutable cls : unit -> unit;
  mutable edit : t -> unit;             (* EDIT: the window's editor *)
  mutable error_colour : bool -> unit;  (* errors in their colour: on, off *)
  mutable file : string option;         (* the program's file: LOAD's, SAVE's *)
  mutable last_error : (string * Interp.loc option) option;   (* EXPLAIN's *)
}

let print r s = r.m.Interp.host.Interp.print s
let newline r = if r.m.Interp.host.Interp.column () <> 0 then print r "\n"
let say r s = newline r; print r s; print r "\n"
let ready r = say r "Ready."

(* {1 The program's lines} *)

let line_number s =
  let n = String.length s in
  let i = ref 0 in
  while !i < n && s.[!i] = ' ' do incr i done;
  let st = !i in
  while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do incr i done;
  if !i = st || !i - st > 9 then None
  else Some (int_of_string (String.sub s st (!i - st)), String.sub s !i (n - !i))

let is_function u = Parser.is_builtin u

let normalize s = Lexer.normalize ~is_function s

(* a numbered line typed: in its place, or deleted *)
let enter r n rest =
  let rest = String.trim rest in
  let others = List.filter (fun l -> match line_number l with Some (k, _) -> k <> n | None -> true) r.lines in
  let lines =
    if rest = "" then others
    else begin
      let text = string_of_int n ^ " " ^ normalize rest in
      let rec insert = function
        | [] -> [ text ]
        | l :: tl as all ->
          (match line_number l with
           | Some (k, _) when k > n -> text :: all
           | _ -> l :: insert tl) in
      insert others
    end in
  r.lines <- lines;
  r.changed <- true;
  r.compiled <- false

let set_program r lines =
  r.lines <- lines;
  r.changed <- true;
  r.compiled <- false

(* {1 Commands} *)

let error r msg loc =
  if msg <> "Break" then r.last_error <- Some (msg, loc);
  newline r;
  r.error_colour true;
  print r (Interp.error_text msg loc);
  r.error_colour false;
  print r "\n"

let list r arg =
  let arg = String.trim arg in
  let lo, hi =
    match String.index_opt arg '-' with
    | None when arg = "" -> (min_int, max_int)
    | None -> (match int_of_string_opt arg with Some n -> (n, n) | None -> raise (Value.Error "LIST 10, LIST 10-50"))
    | Some i ->
      let a = String.trim (String.sub arg 0 i) and b = String.trim (String.sub arg (i + 1) (String.length arg - i - 1)) in
      let num s d = if s = "" then d else match int_of_string_opt s with Some n -> n | None -> raise (Value.Error "LIST 10, LIST 10-50") in
      (num a min_int, num b max_int) in
  List.iter (fun l ->
      let show = match line_number l with
        | Some (n, _) -> n >= lo && n <= hi
        | None -> lo = min_int && hi = max_int in
      if show then (print r l; print r "\n")) r.lines

let path r name =
  let name = if Filename.extension name = "" then name ^ ".bas" else name in
  if Filename.is_relative name then Filename.concat r.dir name else name

let read_file file =
  let ic = open_in_bin file in
  Fun.protect ~finally:(fun () -> close_in ic) (fun () ->
      let s = really_input_string ic (in_channel_length ic) in
      let lines = String.split_on_char '\n' s in
      let lines = List.map (fun l ->
          if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l) lines in
      (* the last newline ends the last line *)
      match List.rev lines with "" :: rest -> List.rev rest | _ -> lines)

let name_arg arg =
  let arg = String.trim arg in
  let n = String.length arg in
  if n >= 2 && arg.[0] = '"' && arg.[n - 1] = '"' then String.sub arg 1 (n - 2)
  else if n >= 1 && arg.[0] = '"' then String.sub arg 1 (n - 1)
  else if arg = "" then raise (Value.Error "A file's name, in quotes")
  else arg

let is_url s = String.starts_with ~prefix:"http://" s || String.starts_with ~prefix:"https://" s

(* LOAD: from the disk; or from the network, the host asked first, and
   the program listed: shown, never run *)
let load r arg =
  let name = name_arg arg in
  if is_url name then begin
    let m = r.m in
    m.Interp.allowed <- []; m.Interp.all_hosts <- false;
    let text = Interp.http m name None [] in
    let lines = String.split_on_char '\n' text in
    let lines = List.map (fun l -> if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l) lines in
    let lines = match List.rev lines with "" :: rest -> List.rev rest | _ -> lines in
    set_program r lines;
    r.file <- None;
    List.iter (fun l -> print r l; print r "\n") lines
  end else begin
    let file = path r name in
    match read_file file with
    | lines -> set_program r lines; r.file <- Some file
    | exception Sys_error _ -> raise (Value.Error ("No file " ^ file))
  end

let save r arg =
  let file = path r (name_arg arg) in
  try
    let oc = open_out_bin file in
    Fun.protect ~finally:(fun () -> close_out oc) (fun () ->
        List.iter (fun l -> output_string oc l; output_char oc '\n') r.lines);
    r.file <- Some file
  with Sys_error e -> raise (Value.Error ("Cannot write " ^ file ^ ": " ^ e))

let dir r =
  match Sys.readdir r.dir with
  | exception Sys_error _ -> raise (Value.Error ("No directory " ^ r.dir))
  | files ->
    let files = List.sort compare (List.filter (fun f -> Filename.check_suffix f ".bas") (Array.to_list files)) in
    if files = [] then say r "No programs"
    else List.iter (fun f -> print r (Filename.chop_suffix f ".bas"); print r "\n") files

(* RENUM [start[, step]]: every line numbered, the jumps to numbers
   following them *)
let renum r arg =
  let start, step =
    match List.map String.trim (String.split_on_char ',' arg) with
    | [ "" ] -> (10, 10)
    | [ a ] -> (int_of_string a, 10)
    | [ a; b ] -> (int_of_string a, int_of_string b)
    | _ -> raise (Value.Error "RENUM start, step") in
  let table = Hashtbl.create 64 in
  let lines = List.mapi (fun i l ->
      let n = start + i * step in
      (match line_number l with Some (old, _) -> Hashtbl.replace table old n | None -> ());
      (n, match line_number l with Some (_, rest) -> String.trim rest | None -> String.trim l)) r.lines in
  (* the numbers after GOTO, GOSUB, THEN, ELSE, RESTORE, and in ON's lists *)
  let fix s =
    match Lexer.tokens s with
    | exception Lexer.Error _ -> s
    | toks ->
      let b = Buffer.create (String.length s) in
      let pos = ref 0 in
      let rec go after_jump = function
        | [] -> ()
        | t :: rest ->
          (match t.Lexer.tok with
           | Lexer.Number num when after_jump ->
             (match int_of_string_opt num with
              | Some k when Hashtbl.mem table k ->
                Buffer.add_string b (String.sub s !pos (t.Lexer.start - !pos));
                Buffer.add_string b (string_of_int (Hashtbl.find table k));
                pos := t.Lexer.stop
              | _ -> ())
           | _ -> ());
          let next =
            match t.Lexer.tok with
            | Lexer.Keyword ("GOTO" | "GOSUB" | "THEN" | "ELSE" | "RESTORE") -> true
            | Lexer.Sym "," -> after_jump
            | _ -> false in
          go next rest in
      go false toks;
      Buffer.add_string b (String.sub s !pos (String.length s - !pos));
      Buffer.contents b in
  r.lines <- List.map (fun (n, rest) -> string_of_int n ^ " " ^ fix rest) lines;
  r.changed <- true;
  r.compiled <- false

(* the procedures of the program, for a line typed *)
let ensure_compiled r =
  if not r.compiled then begin
    r.compiled <- true;
    r.m.Interp.program <- (try Some (Interp.compile r.m r.lines) with Interp.Compile_error _ -> None)
  end

(* a run: what it may reach, asked again; [replay]: the last run's
   record gives the answers (REPLAY), else a new record (RUN). The
   recorder, still on at the end, is stopped and shows what it saw. *)
let run_program ?(replay = false) r =
  let m = r.m in
  r.cls ();
  r.changed <- false;
  r.compiled <- true;
  r.running <- true;
  r.last_error <- None;
  m.Interp.allowed <- []; m.Interp.all_hosts <- false; m.Interp.all_calls <- false;
  m.Interp.caught <- None;
  if replay then (m.Interp.replay <- Some (Array.of_list (List.rev m.Interp.record)); m.Interp.replay_pos <- 0)
  else (m.Interp.replay <- None; m.Interp.record <- []);
  Fun.protect
    ~finally:(fun () ->
        r.running <- false;
        m.Interp.replay <- None;
        if m.Interp.tracing then begin
          m.Interp.tracing <- false;
          (try print r (m.Interp.host.Interp.trace false) with _ -> ())
        end)
    (fun () -> Interp.run m r.lines)

(* {1 The model at Ready.: LISTING and EXPLAIN} *)

let language_summary = "MyNOS BASIC is a BASIC of the home computers' kind, for MyNOS. \
Lines may have numbers or not; labels are a name and a colon. Numbers are exact (fractions, \
integers without limit); SQR, SIN, PI... are approximate. Names ending in $ hold text only. \
TRUE and FALSE are values; indices count from 1. Lists [1, 2], dictionaries {\"k\": 1} (d.k). \
Statements: PRINT (; and ,), INPUT, IF ... THEN ... ELSE on one line, or IF c THEN / ELSEIF / \
ELSE / END IF blocks, FOR v = a TO b STEP s ... NEXT, FOR EACH x IN l ... NEXT, WHILE ... \
END WHILE, EXIT FOR, EXIT WHILE, GOTO, GOSUB/RETURN, SUB NAME(p) ... END SUB (called as \
NAME args), FUNCTION NAME(p) ... RETURN value ... END FUNCTION, GLOBAL, DIM, APPEND, REMOVE, \
DATA/READ/RESTORE, TRY ... CATCH ... END TRY (ERR$), RAISE, END. Functions: LEN, MID$, LEFT$, \
RIGHT$, INSTR, UPPER$, LOWER$, STR$, VAL, CHR$, ASC, STRING$, ABS, INT, FIX, ROUND, SQR, SIN, \
COS, RND(n) (1 to n), KEYS, HAS, JSON, JSON$, INKEY$, TIMER. The screen: 32x24 characters, \
256x192 dots, colours 0-15: CLS, LOCATE col,row (from 1), COLOR fg,bg, BORDER c, PSET x,y,c, \
LINE x1,y1,x2,y2,c, RECT x1,y1,x2,y2,c,filled, CIRCLE x,y,r,c, PAINT x,y,c, WAIT seconds. \
Sound: BEEP, SOUND hz,ms, PLAY \"MML\" (MSX). A variable read before it has a value is an error."

let listing_system = language_summary ^ " Write a complete MyNOS BASIC program that does what \
the user asks. Answer with the program's text only: no explanation, no Markdown fences."

let explain_system = language_summary ^ " The user's program stopped on an error. Explain, in \
a few sentences for a beginner, why, and how to correct it."

(* a model's program, without the fences it was asked not to write *)
let program_text a =
  let lines = String.split_on_char '\n' (String.trim a) in
  let lines = List.filter (fun l -> not (String.starts_with ~prefix:"```" (String.trim l))) lines in
  List.map (fun l -> if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l) lines

let listing r arg =
  let what = String.trim arg in
  let what = if String.length what >= 2 && what.[0] = '"' then name_arg what else what in
  if what = "" then raise (Value.Error "LISTING \"what the program does\"");
  let a = Interp.ask_model r.m ~system:listing_system what 120. in
  let lines = program_text a in
  let rec free k = let n = Printf.sprintf "listing%d" k in
    if Sys.file_exists (path r n) then free (k + 1) else n in
  let name = free 1 in
  let file = path r name in
  (try
     Out_channel.with_open_bin file (fun oc ->
         List.iter (fun l -> output_string oc l; output_char oc '\n') lines)
   with Sys_error e -> raise (Value.Error ("Cannot write " ^ file ^ ": " ^ e)));
  List.iter (fun l -> print r l; print r "\n") lines;
  say r (Printf.sprintf "Written as %s: LOAD \"%s\" to change it, RUN \"%s\" to run it." name name name)

let explain r arg =
  match r.last_error with
  | None -> raise (Value.Error "No error to explain")
  | Some (msg, loc) ->
    let line = match loc with
      | Some { Interp.number = Some n; _ } ->
        List.find_opt (fun l -> match line_number l with Some (k, _) -> k = n | None -> false) r.lines
      | Some { Interp.line; _ } -> List.nth_opt r.lines (line - 1)
      | None -> None in
    let q = Printf.sprintf "The error: %s\n%sThe program:\n%s\n%s"
        (Interp.error_text msg loc)
        (match line with Some l -> "Its line: " ^ l ^ "\n" | None -> "")
        (String.concat "\n" r.lines)
        (let extra = String.trim arg in if extra = "" then "" else "\n" ^ name_arg extra) in
    let a = Interp.ask_model r.m ~system:explain_system q 120. in
    print r (String.trim a); print r "\n"

(* one line typed at Ready.; [`Cont] when it is CONT and the program
   may go on *)
let command r (s : string) =
  match line_number s with
  | Some (n, rest) -> enter r n rest; `Quiet
  | None ->
    let trimmed = String.trim s in
    if trimmed = "" then `Quiet
    else begin
      let first, rest =
        match String.index_opt trimmed ' ' with
        | Some i -> (String.uppercase_ascii (String.sub trimmed 0 i), String.sub trimmed (i + 1) (String.length trimmed - i - 1))
        | None -> (String.uppercase_ascii trimmed, "") in
      match first with
      | "RUN" ->
        if String.trim rest <> "" then begin
          load r rest;
          (* a program from the network runs only if you say so *)
          if is_url (name_arg rest) then
            match r.m.Interp.host.Interp.confirm "Run it? (Y/N) " with
            | 'Y' | 'A' -> ()
            | _ -> raise (Value.Error "Not run")
        end;
        `Run
      | "CONT" -> `Cont
      | "LIST" -> list r rest; `Done
      | "NEW" -> set_program r []; r.file <- None; r.m.Interp.record <- []; Hashtbl.reset r.m.Interp.globals; r.m.Interp.program <- None; `Done
      | "CLEAR" -> Hashtbl.reset r.m.Interp.globals; r.compiled <- false; `Done
      | "LOAD" -> load r rest; `Done
      | "SAVE" -> save r rest; `Done
      | "DIR" -> dir r; `Done
      | "RENUM" -> renum r rest; `Done
      | "EDIT" -> r.edit r; `Done
      | "SYSTEM" -> raise Quit
      | "REPLAY" -> `Replay
      | "LISTING" -> listing r rest; `Done
      | "EXPLAIN" -> explain r rest; `Done
      | _ ->
        ensure_compiled r;
        let running = r.running in
        r.running <- false;
        Fun.protect ~finally:(fun () -> r.running <- running) (fun () -> Interp.run_line r.m s);
        `Done
    end

(* Ready.: lines until the input ends; nested in a Break, until CONT *)
let rec ready_loop r ~nested =
  let continue = ref true in
  while !continue do
    match r.read () with
    | None -> raise Quit
    | Some s ->
      (try
         match command r s with
         | `Quiet -> ()
         | `Done -> ready r
         | `Run -> if nested then raise (Restart "RUN") else (run_program r; ready r)
         | `Replay -> if nested then raise (Restart "REPLAY") else (run_program ~replay:true r; ready r)
         | `Cont ->
           if nested && not r.changed then continue := false
           else (say r "Can't continue"; ready r)
       with
       | Line_stopped -> ready r
       | Interp.Basic_error (msg, loc) | Interp.Compile_error (msg, loc) -> error r msg loc; ready r
       | Value.Error msg | Number.Error msg -> error r msg None; ready r
       | Abandon when not nested -> ())
  done

(* a Break: "Break in 20", and Ready. inside the program, until CONT *)
and on_break r loc =
  error r "Break" loc;
  if r.mode = Batch then raise Abandon;
  if not r.running || loc = None then raise Line_stopped;
  ready r;
  r.stopped <- true;
  r.changed <- false;
  Fun.protect ~finally:(fun () -> r.stopped <- false) (fun () -> ready_loop r ~nested:true)

(* the machine at Ready., until the input ends *)
let rec main r =
  match ready_loop r ~nested:false with
  | () -> ()
  | exception Quit -> ()
  | exception Restart cmd ->
    (try
       if cmd = "RUN" then (run_program r; ready r)
       else if cmd = "REPLAY" then (run_program ~replay:true r; ready r)
     with
     | Interp.Basic_error (msg, loc) | Interp.Compile_error (msg, loc) -> error r msg loc; ready r
     | Value.Error msg | Number.Error msg -> error r msg None; ready r
     | Abandon -> ()
     | Restart _ -> ());
    main r

let create host =
  let m = Interp.create host in
  let r = { m; lines = []; changed = false; compiled = false; stopped = false; running = false;
            read = (fun () -> None); dir = "/disk"; mode = Interactive; cls = (fun () -> ());
            edit = (fun r -> say r "EDIT needs the window"); error_colour = (fun _ -> ()); file = None; last_error = None } in
  r

let set_host r host =
  r.m.Interp.host <- { host with Interp.on_break = on_break r }

(* a program run as RUN runs it, without Ready.: the tests, basic FILE *)
let batch r lines =
  r.mode <- Batch;
  set_program r lines;
  try run_program r; true with
  | Interp.Basic_error (msg, loc) | Interp.Compile_error (msg, loc) -> error r msg loc; false
  | Abandon -> false
