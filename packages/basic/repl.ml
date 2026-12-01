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

let load r arg =
  let file = path r (name_arg arg) in
  match read_file file with
  | lines -> set_program r lines; r.file <- Some file
  | exception Sys_error _ -> raise (Value.Error ("No file " ^ file))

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

let run_program r =
  r.cls ();
  r.changed <- false;
  r.compiled <- true;
  r.running <- true;
  Fun.protect ~finally:(fun () -> r.running <- false) (fun () -> Interp.run r.m r.lines)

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
        if String.trim rest <> "" then load r rest;
        `Run
      | "CONT" -> `Cont
      | "LIST" -> list r rest; `Done
      | "NEW" -> set_program r []; r.file <- None; Hashtbl.reset r.m.Interp.globals; r.m.Interp.program <- None; `Done
      | "CLEAR" -> Hashtbl.reset r.m.Interp.globals; r.compiled <- false; `Done
      | "LOAD" -> load r rest; `Done
      | "SAVE" -> save r rest; `Done
      | "DIR" -> dir r; `Done
      | "RENUM" -> renum r rest; `Done
      | "EDIT" -> r.edit r; `Done
      | "SYSTEM" -> raise Quit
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
            edit = (fun r -> say r "EDIT needs the window"); error_colour = (fun _ -> ()); file = None } in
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
