(* MyNOS BASIC at Ready. (doc/decisions/basic.md, "Lines, numbers and
   labels", "RUN, CONT and the state", "Esc"): a line typed with a number
   goes into the program, one without runs at once; RUN, CONT, LIST, NEW,
   CLEAR, RENUM, SAVE, LOAD, DIR; the debugger's BREAK, STEP, STEP BACK
   (phase 4: interp.ml's journal; going back runs the program again).

   The same for the window and for the tests: what is typed comes from
   [read], what is written goes to the interpreter's host. *)

exception Abandon                       (* the stopped program given up *)
exception Restart of string             (* given up for a command: RUN *)
exception Quit                          (* no more input *)
exception Line_stopped                  (* Esc in a line typed at Ready. *)
exception Go_back of int                (* STEP BACK at a stop: the run given up, run again to there *)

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
  mutable share_dir : string;           (* SHARE's: what httpd serves as /basic *)
  mutable today : unit -> string;       (* "2026-12-02": SHARE's dates *)
  mutable address : unit -> string;     (* this machine's, for SHARE's address *)
  mutable manual : string;              (* the manual's directory: HELP reads its reference *)
  mutable width : unit -> int;          (* the screen's columns: HELP's lines (0: as they are) *)
  mutable mode : mode;
  mutable cls : unit -> unit;
  mutable at_run : unit -> unit;        (* RUN: the machine's colours back, no sprites *)
  mutable edit : t -> unit;             (* EDIT: the window's editor *)
  mutable error_colour : bool -> unit;  (* errors in their colour: on, off *)
  mutable file : string option;         (* the program's file: LOAD's, SAVE's *)
  mutable last_error : (string * Interp.loc option) option;   (* EXPLAIN's *)
  (* the debugger *)
  mutable snapshot : unit -> (unit -> unit);   (* the screen, to be put back *)
  mutable quiet_back : bool;            (* going back, nothing written (the tests) *)
  mutable start_screen : unit -> unit;  (* the screen as the run found it *)
  mutable start_seed : Random.State.t;
  mutable cur_stop : Interp.stop_record option;   (* the stop at Ready. now *)
  mutable cur_ctx : (Interp.proc * Interp.frame) option;   (* its procedure: the locals a line sees *)
  mutable stop_inside : bool;
  mutable can_back : bool;              (* the last run, ended, can be gone back in *)
  mutable ended_inside : bool;          (* on an error, inside its statement *)
  mutable break_args : string list;     (* BREAK's, as typed *)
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

(* "In 40: PRINT x", "At line 4: PRINT x" *)
let statement_text r (loc : Interp.loc option) =
  match loc with
  | None -> ""
  | Some l ->
    let text = match List.nth_opt r.lines (l.Interp.line - 1) with Some t -> t | None -> "" in
    let a, b = l.Interp.span in
    let st = if b > a && b <= String.length text then String.sub text a (b - a) else String.trim text in
    match l.Interp.number with
    | Some n -> Printf.sprintf "In %d: %s" n st
    | None -> Printf.sprintf "At line %d: %s" l.Interp.line st

let place (loc : Interp.loc option) =
  match loc with
  | Some { Interp.number = Some n; _ } -> Printf.sprintf "of %d" n
  | Some l -> Printf.sprintf "at line %d" l.Interp.line
  | None -> "typed at Ready."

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

(* {1 SHARE: programs for others, as on a BBS (doc/decisions/basic.md, "SHARE")}

   Shared, a program is a file of share_dir (/var/www/basic, which
   MyNOS's web server serves as /basic) and an entry of its index.json:
   its name, its first REM, its size, its date. DIR "http://…" lists
   another machine's. *)

let index_file r = Filename.concat r.share_dir "index.json"

let read_index r =
  match In_channel.with_open_bin (index_file r) In_channel.input_all with
  | exception Sys_error _ -> []
  | text ->
    match Value.of_json text with
    | Value.List l -> Array.to_list (Value.list_items l)
    | _ -> []
    | exception Value.Error _ -> []

let field e k = match e with
  | Value.Dict d -> (match Value.dict_get d k with Some v -> v | None -> Value.Null)
  | _ -> Value.Null

let field_s e k = match field e k with Value.Str s -> s | _ -> ""

let write_index r entries =
  let text = Value.to_json (Value.new_list (Array.of_list entries)) in
  Out_channel.with_open_bin (index_file r) (fun oc -> output_string oc text; output_char oc '\n')

(* the listing of an index: name, size, date, description *)
let list_index r entries =
  if entries = [] then say r "No programs shared"
  else
    List.iter (fun e ->
        let name = field_s e "name" in
        let size = match field e "size" with Value.Num n -> Number.to_int_round n | _ -> 0 in
        print r (Printf.sprintf "%-*s%3d KB  %s  %s\n" (max 10 (String.length name + 1)) name
                   (max 1 ((size + 1023) / 1024)) (field_s e "date") (field_s e "description"))) entries

(* the first REM: the program's description *)
let description lines =
  let rem l =
    let l = String.trim l in
    let i = ref 0 in
    while !i < String.length l && Lexer.is_digit l.[!i] do incr i done;
    let l = String.trim (String.sub l !i (String.length l - !i)) in
    if String.length l >= 3 && String.uppercase_ascii (String.sub l 0 3) = "REM" then
      Some (String.trim (String.sub l 3 (String.length l - 3)))
    else if String.length l >= 1 && l.[0] = '\'' then Some (String.trim (String.sub l 1 (String.length l - 1)))
    else None in
  match List.find_map rem lines with Some d -> d | None -> ""

let mkdirs dir =
  let rec go d =
    if not (Sys.file_exists d) then begin
      go (Filename.dirname d);
      (try Sys.mkdir d 0o755 with Sys_error _ -> ())
    end in
  go dir

let share r arg =
  let arg = String.trim arg in
  let off = String.length arg >= 3 && String.uppercase_ascii (String.sub arg 0 3) = "OFF" in
  if arg = "" then list_index r (read_index r)
  else if off then begin
    let name = String.lowercase_ascii (name_arg (String.sub arg 3 (String.length arg - 3))) in
    let entries = read_index r in
    if not (List.exists (fun e -> field_s e "name" = name) entries) then
      raise (Value.Error ("Not shared: " ^ name));
    (try Sys.remove (Filename.concat r.share_dir (name ^ ".bas")) with Sys_error _ -> ());
    write_index r (List.filter (fun e -> field_s e "name" <> name) entries)
  end else begin
    let name = String.lowercase_ascii (name_arg arg) in
    if name = "" || not (String.for_all (fun c -> Lexer.is_digit c || (c >= 'a' && c <= 'z') || c = '-' || c = '_') name) then
      raise (Value.Error "A name of letters, digits, - and _");
    if r.lines = [] then raise (Value.Error "No program to share");
    (match r.m.Interp.host.Interp.confirm
             (Printf.sprintf "Share %s on the network? Anyone who reaches this machine can load it (Y/N) " name) with
     | 'Y' -> ()
     | _ -> raise (Value.Error "Not shared"));
    (try
       mkdirs r.share_dir;
       let text = String.concat "" (List.map (fun l -> l ^ "\n") r.lines) in
       Out_channel.with_open_bin (Filename.concat r.share_dir (name ^ ".bas")) (fun oc -> output_string oc text);
       let d = Value.new_dict () in
       Value.dict_set d "name" (Value.Str name);
       Value.dict_set d "description" (Value.Str (description r.lines));
       Value.dict_set d "size" (Value.Num (Number.of_int (String.length text)));
       Value.dict_set d "date" (Value.Str (r.today ()));
       write_index r (List.filter (fun e -> field_s e "name" <> name) (read_index r) @ [ Value.Dict d ])
     with Sys_error e -> raise (Value.Error ("Cannot share: " ^ e)));
    say r (Printf.sprintf "Shared as http://%s/basic/%s.bas" (r.address ()) name)
  end

(* DIR "http://host": the programs another machine shares *)
let dir_remote r url =
  let url = if String.ends_with ~suffix:"/" url then String.sub url 0 (String.length url - 1) else url in
  let m = r.m in
  m.Interp.allowed <- []; m.Interp.all_hosts <- false;
  let text = Interp.http m (url ^ "/basic/index.json") None [] in
  match Value.of_json text with
  | Value.List l -> list_index r (Array.to_list (Value.list_items l))
  | _ -> raise (Value.Error "Not a list of programs")
  | exception Value.Error _ -> raise (Value.Error "Not a list of programs")

(* {1 HELP: the manual's reference, at Ready.}

   HELP NAME writes the entries of the reference (the manual's chapters
   13 and 14, as the package has them) for a statement, a command or a
   function: the manual itself, so that the two never differ. *)

let read_text file = try Some (In_channel.with_open_bin file In_channel.input_all) with Sys_error _ -> None

(* the manual's markdown as text for the screen: no backticks, no bold *)
let plain s =
  let b = Buffer.create (String.length s) in
  String.iter (fun c -> if c <> '`' && c <> '*' then Buffer.add_char b c) s;
  Buffer.contents b

(* words to the screen's width *)
let wrap width text =
  if width <= 0 then [ text ]
  else begin
    let lines = ref [] and cur = Buffer.create width in
    List.iter (fun w ->
        if w <> "" then begin
          let l = Value.Utf8.length (Buffer.contents cur) in
          if l > 0 && l + 1 + Value.Utf8.length w > width then begin
            lines := Buffer.contents cur :: !lines; Buffer.clear cur
          end;
          if Buffer.length cur > 0 then Buffer.add_char cur ' ';
          Buffer.add_string cur w
        end) (String.split_on_char ' ' text);
    if Buffer.length cur > 0 then lines := Buffer.contents cur :: !lines;
    List.rev !lines
  end

(* the statements' entries: "### PLAY", its paragraphs *)
let statement_entries text name =
  let lines = String.split_on_char '\n' text in
  let rec go acc cur = function
    | [] -> List.rev (match cur with Some (h, b) -> (h, List.rev b) :: acc | None -> acc)
    | l :: rest when String.length l > 4 && String.sub l 0 4 = "### " ->
      let acc = match cur with Some (h, b) -> (h, List.rev b) :: acc | None -> acc in
      go acc (Some (String.sub l 4 (String.length l - 4), [])) rest
    | l :: rest when String.length l > 2 && String.sub l 0 2 = "# " -> go acc cur rest
    | l :: rest -> go acc (match cur with Some (h, b) -> Some (h, l :: b) | None -> None) rest in
  List.filter (fun (h, _) ->
      let h = String.uppercase_ascii h in
      let first = match String.index_opt h ' ' with Some i -> String.sub h 0 i | None -> h in
      let first = if String.ends_with ~suffix:"," first then String.sub first 0 (String.length first - 1) else first in
      first = name || h = name || (String.length h > String.length name
                                    && String.sub h 0 (String.length name + 1) = name ^ " "
                                    && String.contains name ' '))
    (go [] None lines)

(* the functions' rows: "| `PLAY(n)` | what it gives |" *)
let function_entries text name =
  List.filter_map (fun l ->
      match String.split_on_char '|' l with
      | "" :: f :: g :: _ ->
        let names = List.filter_map (fun part ->
            let part = String.trim part in
            if String.length part > 2 && part.[0] = '`' then
              let p = String.sub part 1 (String.length part - 1) in
              let stop = ref 0 in
              while !stop < String.length p && (match p.[!stop] with 'A' .. 'Z' | '$' -> true | _ -> false) do incr stop done;
              Some (String.sub p 0 !stop)
            else None) (String.split_on_char ',' f) in
        if List.mem name names then Some (String.trim (plain f), String.trim (plain g)) else None
      | _ -> None) (String.split_on_char '\n' text)

let help r arg =
  let name = String.uppercase_ascii (String.trim (String.map (fun c -> if c = '"' then ' ' else c) arg)) in
  let width = r.width () in
  let out text = List.iter (fun l -> print r l; print r "\n") (wrap width text) in
  if name = "" then
    List.iter out [ "HELP and a statement, a command or a function: HELP PLAY, HELP LEN, HELP RUN.";
                    "The whole manual is in " ^ (if r.manual = "" then "the package" else r.manual) ^ "." ]
  else begin
    let file f = read_text (Filename.concat r.manual f) in
    let statements = match file "14-statements.md" with Some t -> statement_entries t name | None -> [] in
    let functions = match file "15-functions.md" with Some t -> function_entries t name | None -> [] in
    if statements = [] && functions = [] then
      raise (Value.Error (if file "14-statements.md" = None then "No manual here" else "No help for " ^ name));
    List.iter (fun (h, body) ->
        out (plain h);
        (* the paragraphs, each on lines of its own *)
        let paras = List.fold_left (fun (cur, acc) l ->
            if String.trim l = "" then ([], if cur = [] then acc else List.rev cur :: acc)
            else (String.trim l :: cur, acc)) ([], []) body in
        let paras = List.rev (match paras with (cur, acc) -> if cur = [] then acc else List.rev cur :: acc) in
        List.iter (fun p -> out (plain (String.concat " " p))) paras) statements;
    List.iter (fun (f, g) -> out (f ^ ": " ^ g)) functions
  end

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

(* {1 Break points} *)

(* the text line BREAK's argument names: a line's number (its place in
   a program without numbers), or a label *)
let break_line r arg =
  let a = String.trim arg in
  let indexed = List.mapi (fun i l -> (i + 1, l)) r.lines in
  match int_of_string_opt a with
  | Some n ->
    if List.exists (fun l -> line_number l <> None) r.lines then
      List.find_map (fun (i, l) -> match line_number l with Some (k, _) when k = n -> Some i | _ -> None) indexed
    else if n >= 1 && n <= List.length r.lines then Some n else None
  | None ->
    let want = String.lowercase_ascii a in
    List.find_map (fun (i, l) ->
        let rest = match line_number l with Some (_, rest) -> rest | None -> l in
        match String.index_opt rest ':' with
        | Some j when String.lowercase_ascii (String.trim (String.sub rest 0 j)) = want -> Some i
        | _ -> None) indexed

let set_breaks r =
  Hashtbl.reset r.m.Interp.breaks;
  List.iter (fun a -> match break_line r a with
      | Some l -> Hashtbl.replace r.m.Interp.breaks l ()
      | None -> ()) r.break_args

let break_command r arg =
  let a = String.trim arg in
  let ua = String.uppercase_ascii a in
  let same x y = String.uppercase_ascii (String.trim x) = String.uppercase_ascii (String.trim y) in
  if a = "" then begin
    if r.break_args = [] then say r "No break points"
    else say r ("Break points: " ^ String.concat ", " r.break_args)
  end else if ua = "OFF" then r.break_args <- []
  else if String.starts_with ~prefix:"OFF " ua then begin
    let x = String.trim (String.sub a 4 (String.length a - 4)) in
    if not (List.exists (same x) r.break_args) then raise (Value.Error ("No break point at " ^ x));
    r.break_args <- List.filter (fun y -> not (same x y)) r.break_args
  end else begin
    if break_line r a = None then raise (Value.Error ("No line " ^ a));
    if not (List.exists (same a) r.break_args) then r.break_args <- r.break_args @ [ a ]
  end;
  set_breaks r

(* STEP [n], STEP BACK [n] *)
let step_arg arg =
  let a = String.uppercase_ascii (String.trim arg) in
  let count s =
    let s = String.trim s in
    if s = "" then 1 else match int_of_string_opt s with
      | Some n when n >= 1 -> n
      | _ -> raise (Value.Error "STEP n, STEP BACK n") in
  if a = "BACK" || String.starts_with ~prefix:"BACK " a then `Back (count (String.sub a 4 (String.length a - 4)))
  else `Step (count a)

(* the procedures of the program, for a line typed *)
let ensure_compiled r =
  if not r.compiled then begin
    r.compiled <- true;
    r.m.Interp.program <- (try Some (Interp.compile r.m r.lines) with Interp.Compile_error _ -> None)
  end

(* a run: what it may reach, asked again; [replay]: the last run's
   record gives the answers (REPLAY), else a new record (RUN). The
   recorder, still on at the end, is stopped and shows what it saw. *)
let run_program ?(replay = false) ?(stop_at = max_int) ?back r =
  let m = r.m in
  (match back with
   | Some (target, journal) ->
     (* going back: from the same start, with what came from outside *)
     r.start_screen ();
     Random.set_state (Random.State.copy r.start_seed);
     m.Interp.back <- journal; m.Interp.back_pos <- 0; m.Interp.back_to <- target
   | None ->
     r.cls ();
     r.at_run ();
     r.start_screen <- r.snapshot ();
     r.start_seed <- Random.get_state ();
     m.Interp.back_to <- -1;
     m.Interp.future <- [];
     if replay then (m.Interp.replay <- Some (Array.of_list (List.rev m.Interp.record)); m.Interp.replay_pos <- 0)
     else (m.Interp.replay <- None; m.Interp.record <- []));
  r.changed <- false;
  r.compiled <- true;
  r.running <- true;
  r.can_back <- false;
  r.last_error <- None;
  m.Interp.allowed <- []; m.Interp.all_hosts <- false; m.Interp.all_calls <- false;
  m.Interp.caught <- None;
  m.Interp.journal <- [];
  m.Interp.undone <- [];
  m.Interp.stop_at <- stop_at;
  set_breaks r;
  Fun.protect
    ~finally:(fun () ->
        r.running <- false;
        m.Interp.replay <- None;
        m.Interp.back_to <- -1;
        m.Interp.back <- [||];
        m.Interp.stop_at <- max_int;
        r.can_back <- not r.changed;
        if m.Interp.tracing then begin
          m.Interp.tracing <- false;
          (try print r (m.Interp.host.Interp.trace false) with _ -> ())
        end)
    (fun () ->
       match Interp.run m r.lines with
       | () -> r.ended_inside <- false
       | exception (Interp.Basic_error _ as e) -> r.ended_inside <- true; raise e
       | exception Interp.Cannot_go_back ->
         r.can_back <- false;
         raise (Value.Error "Cannot go back: the program went another way"))

(* where STEP BACK n goes: the statements to start, from the program's
   start *)
let back_target r ~nested n =
  let m = r.m in
  if not nested && not r.can_back then raise (Value.Error "No program to go back in");
  if r.changed then raise (Value.Error "Can't go back: the program was changed");
  (* the order the tasks' messages came in cannot be had again *)
  (match m.Interp.no_back with Some why -> raise (Value.Error ("Can't go back: " ^ why)) | None -> ());
  let cur =
    if nested then (if r.stop_inside then m.Interp.steps - 1 else m.Interp.steps)
    else if r.can_back then (if r.ended_inside then m.Interp.steps - 1 else m.Interp.steps)
    else raise (Value.Error "No program to go back in") in
  let target = cur - n in
  if target < 0 then raise (Value.Error "No more steps back");
  target

let go_back r target =
  run_program ~back:(target, Array.of_list (List.rev r.m.Interp.journal)) r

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
COS, RND(n) (1 to n), KEYS, HAS, JSON, JSON$, INKEY$, STICK(0) (arrows held: 0 none, 1 up, clockwise to 8), STRIG(0) (space held), TIMER. The screen: 32x24 characters, \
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
      | "STEP" -> step_arg rest
      | "BREAK" -> break_command r rest; `Done
      | "LIST" -> list r rest; `Done
      | "NEW" -> set_program r []; r.file <- None; r.m.Interp.record <- []; Hashtbl.reset r.m.Interp.globals; r.m.Interp.program <- None; `Done
      | "CLEAR" ->
        Hashtbl.reset r.m.Interp.globals; r.compiled <- false;
        (match r.cur_stop with Some st -> st.Interp.lines <- "CLEAR" :: st.Interp.lines | None -> ());
        `Done
      | "LOAD" -> load r rest; `Done
      | "SAVE" -> save r rest; `Done
      | "DIR" ->
        let a = String.trim rest in
        if a = "" then dir r
        else if is_url (name_arg a) then dir_remote r (name_arg a)
        else raise (Value.Error "DIR, or DIR \"http://address\"");
        `Done
      | "SHARE" -> share r rest; `Done
      | "HELP" -> help r rest; `Done
      | "RENUM" -> renum r rest; `Done
      | "EDIT" -> r.edit r; `Done
      | "SYSTEM" -> raise Quit
      | "REPLAY" -> `Replay
      | "LISTING" -> listing r rest; `Done
      | "EXPLAIN" -> explain r rest; `Done
      | _ ->
        ensure_compiled r;
        (* typed at a stop: done again when going back over it *)
        (match r.cur_stop with Some st -> st.Interp.lines <- s :: st.Interp.lines | None -> ());
        let running = r.running in
        r.running <- false;
        let ctx = if r.cur_stop <> None then r.cur_ctx else None in
        Fun.protect ~finally:(fun () -> r.running <- running) (fun () -> Interp.run_line ?ctx r.m s);
        `Done
    end

(* Ready.: lines until the input ends; nested in a Break, until CONT;
   at_prompt before each line read *)
let rec ready_loop ?(at_prompt = ignore) r ~nested =
  let continue = ref true in
  while !continue do
    at_prompt ();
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
         | `Step n ->
           if nested && not r.changed then (r.m.Interp.stop_at <- r.m.Interp.steps + n; continue := false)
           else if nested then (say r "Can't continue"; ready r)
           else (run_program ~stop_at:(n - 1) r; ready r)
         | `Back n ->
           let target = back_target r ~nested n in
           if nested then raise (Go_back target) else (go_back r target; ready r)
       with
       | Line_stopped -> ready r
       | Interp.Basic_error (msg, loc) | Interp.Compile_error (msg, loc) -> error r msg loc; ready r
       | Value.Error msg | Number.Error msg -> error r msg None; ready r
       | Abandon when not nested -> ())
  done

(* a Break: "Break in 20", and Ready. inside the program, until CONT;
   a STEP's stop: the statement that comes, "In 40: PRINT x" *)
and on_break r loc =
  let m = r.m in
  (match m.Interp.stopping with
   | Interp.Stop_step ->
     List.iter (fun (what, where) -> say r (Printf.sprintf "Not undone: the %s %s" what (place where)))
       m.Interp.undone;
     m.Interp.undone <- [];
     say r (statement_text r loc)
   | Interp.Stop_break | Interp.Stop_point -> error r "Break" loc);
  if r.mode = Batch then raise Abandon;
  if not r.running || loc = None then raise Line_stopped;
  ready r;
  (* the stop in the run's journal: what is typed here is done again,
     and the screen put back, when going back over it: as it was at the
     last Ready. of the stop, before the line that left it (a STEP left
     on the screen without what it did would look as if it did nothing) *)
  let st = { Interp.at = m.Interp.steps; inside = m.Interp.stop_inside; lines = []; restore = (fun () -> ()) } in
  m.Interp.journal <- Interp.J_stop st :: m.Interp.journal;
  let prev = r.cur_stop and prev_inside = r.stop_inside and prev_ctx = r.cur_ctx in
  r.cur_stop <- Some st;
  r.cur_ctx <- m.Interp.stop_ctx;
  r.stop_inside <- m.Interp.stop_inside;
  r.stopped <- true;
  r.changed <- false;
  m.Interp.stop_at <- max_int;
  Fun.protect
    ~finally:(fun () ->
        r.stopped <- false;
        r.cur_stop <- prev;
        r.cur_ctx <- prev_ctx;
        r.stop_inside <- prev_inside)
    (fun () -> ready_loop r ~nested:true ~at_prompt:(fun () -> st.Interp.restore <- r.snapshot ()))

(* the machine at Ready., until the input ends *)
let rec main r =
  match ready_loop r ~nested:false with
  | () -> ()
  | exception Quit -> ()
  | exception Restart cmd ->
    again r (fun () ->
        if cmd = "RUN" then run_program r
        else if cmd = "REPLAY" then run_program ~replay:true r)
  | exception Go_back target -> again r (fun () -> go_back r target)

(* a run that gave the stopped one up, then Ready. (it may give itself
   up for another) *)
and again r f =
  match f () with
  | () -> ready r; main r
  | exception Quit -> ()
  | exception (Interp.Basic_error (msg, loc) | Interp.Compile_error (msg, loc)) -> error r msg loc; ready r; main r
  | exception (Value.Error msg | Number.Error msg) -> error r msg None; ready r; main r
  | exception Abandon -> main r
  | exception Restart cmd ->
    again r (fun () ->
        if cmd = "RUN" then run_program r
        else if cmd = "REPLAY" then run_program ~replay:true r)
  | exception Go_back target -> again r (fun () -> go_back r target)

(* the home of who runs this program (login's HOME); /home/user on a MyNOS
   of one user, from before *)
let home = match Sys.getenv_opt "HOME" with
  | Some h when h <> "" && h.[0] = '/' -> h
  | _ -> "/home/user"

let create host =
  let m = Interp.create host in
  let r = { m; lines = []; changed = false; compiled = false; stopped = false; running = false;
            read = (fun () -> None); dir = home; mode = Interactive; cls = (fun () -> ()); at_run = ignore;
            share_dir = "/var/www/basic"; today = (fun () -> "2026-12-02"); address = (fun () -> "this machine");
            manual = ""; width = (fun () -> 0);
            edit = (fun r -> say r "EDIT needs the window"); error_colour = (fun _ -> ()); file = None; last_error = None;
            snapshot = (fun () -> fun () -> ()); quiet_back = false; start_screen = (fun () -> ());
            start_seed = Random.get_state (); cur_stop = None; cur_ctx = None; stop_inside = false; can_back = false;
            ended_inside = false; break_args = [] } in
  (* a stop gone back over: what was typed there, done again, quietly *)
  m.Interp.apply_stop <- (fun st ->
      List.iter (fun l ->
          if String.uppercase_ascii (String.trim l) = "CLEAR" then Hashtbl.reset m.Interp.globals
          else try Interp.run_line ?ctx:m.Interp.stop_ctx m l with
            | Interp.Cannot_go_back as e -> raise e
            | _ -> ()) (List.rev st.Interp.lines);
      st.Interp.restore ());
  r

let set_host r host =
  r.m.Interp.host <- { host with
                       Interp.on_break = on_break r;
                       print = (fun s -> if not (r.quiet_back && Interp.going_back r.m) then host.Interp.print s) }

(* a program run as RUN runs it, without Ready.: the tests, basic FILE *)
let batch r lines =
  r.mode <- Batch;
  set_program r lines;
  try run_program r; true with
  | Interp.Basic_error (msg, loc) | Interp.Compile_error (msg, loc) -> error r msg loc; false
  | Abandon -> false
