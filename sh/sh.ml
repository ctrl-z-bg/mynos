(* sh: the MyNOS command shell, a small bash-like shell in OCaml.

     sh                 interactive
     sh FILE ARGS...    run a script
     sh -c COMMANDS     run commands

   Words with quotes ('...', "...") and backslashes; variables ($NAME,
   ${NAME}, $?, $1...), NAME=value; commands joined by ;, && and ||;
   redirections < > >>; pipes | (run one after the other, through a file
   in /tmp); * and ? in file names; comments with #. Built in: cd, pwd,
   echo, cat, ls, cp, mv, rm, mkdir, rmdir, touch, export, unset, env,
   which, source (.), free, date, clear, help, exit; service (the services init
   supervises: listed, started, stopped, restarted); wifi (a Raspberry Pi's
   Wi-Fi: its networks, joining one); ask REQUEST (a language
   model proposes a command, run once confirmed). Other commands are searched
   in PATH (also as NAME.opt, a program compiled native by pkg optimize,
   then NAME.byte): bytecode runs on ocamlrun; a file whose
   first line is "#!PROGRAM ARGS" runs as PROGRAM ARGS FILE, its arguments
   after; "#!!PROGRAM ARGS", as PROGRAM ARGS and its arguments, without
   FILE (a native package's command, pkg: the program as if typed).
   "ocaml" is the OCaml toplevel.

   A program's standard input and output are redirected through its
   environment (MYNOS_STDIN, MYNOS_STDOUT), which libmynos applies: MyNOS
   programs have no inherited file descriptors. *)

(* ---- variables (all exported to the programs) ---- *)

let vars : (string, string) Hashtbl.t = Hashtbl.create 16
let positional = ref [||]                     (* $0 $1 ... *)
let last_status = ref 0
let last_background = ref 0                 (* $!: the last program started with & *)

(* the programs sh started and does not wait for: started with &, or stopped
   by Ctrl-Z; numbered from 1, the most recent first *)
type job = { num : int; pid : int; cmd : string; mutable running : bool }
let jobs : job list ref = ref []
let add_job ~running pid cmd =
  let num = 1 + List.fold_left (fun n j -> max n j.num) 0 !jobs in
  let j = { num; pid; cmd; running } in
  jobs := j :: !jobs;
  j
let say_job j =
  Printf.printf "[%d] %d %-8s %s\n%!" j.num j.pid (if j.running then "running" else "stopped") j.cmd

(* typed commands, at a console: jobs. A script's programs are part of the
   job the script is: its sh leaves Ctrl-C and Ctrl-Z to the shell above
   (MYNOS_JOB says there is one) *)
let interactive_sh = ref false
let in_job = Sys.getenv_opt "MYNOS_JOB" <> None

exception Interrupted                       (* Ctrl-C: the rest of the line too *)

let () =
  Array.iter (fun kv ->
      match String.index_opt kv '=' with
      | Some i ->
        let k = String.sub kv 0 i in
        if not (List.mem k [ "PWD"; "MYNOS_STDIN"; "MYNOS_STDOUT"; "MYNOS_STDERR" ])
        then Hashtbl.replace vars k (String.sub kv (i + 1) (String.length kv - i - 1))
      | None -> ())
    (Mynos.environment ());
  List.iter (fun (k, v) -> if not (Hashtbl.mem vars k) then Hashtbl.replace vars k v)
    [ "PATH", "/disk/bin:/"; "HOME", "/disk"; "OCAMLLIB", "/" ]

let get_var name =
  match name with
  | "?" -> string_of_int !last_status
  | "!" -> if !last_background = 0 then "" else string_of_int !last_background
  | "#" -> string_of_int (max 0 (Array.length !positional - 1))
  | "PWD" -> Sys.getcwd ()
  | _ ->
    match int_of_string_opt name with
    | Some n -> if n < Array.length !positional then !positional.(n) else ""
    | None -> Option.value (Hashtbl.find_opt vars name) ~default:""

let error fmt = Printf.ksprintf (fun s -> prerr_endline ("sh: " ^ s)) fmt

(* ---- words and operators ---- *)

(* a word as written: its parts are expanded when its command runs, so
   that "X=5; echo $X" and $? see what the commands before did *)
type part = Lit of string        (* quoted text *)
          | Pat of string        (* unquoted text: * and ? match file names *)
          | Var of string        (* $NAME *)

type token = Word of part list
           | Op of string            (* ; & && || | < > >> *)

exception Syntax of string

let is_name_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
  || c = '_'

let lex line =
  let n = String.length line in
  let toks = ref [] in
  let parts = ref [] and buf = Buffer.create 32 and quoted = ref false in
  let in_word = ref false in
  (* close the text segment being built *)
  let flush_text () =
    if Buffer.length buf > 0 then begin
      parts := (if !quoted then Lit (Buffer.contents buf) else Pat (Buffer.contents buf)) :: !parts;
      Buffer.clear buf
    end in
  let text q c =
    if q <> !quoted then (flush_text (); quoted := q);
    Buffer.add_char buf c in
  let finish () =
    flush_text ();
    if !in_word then toks := Word (List.rev !parts) :: !toks;
    parts := []; in_word := false; quoted := false in
  (* $... at i: a variable part (or a plain $), the next index *)
  let dollar q i =
    let var name = flush_text (); parts := Var name :: !parts in
    if i + 1 >= n then (text q '$'; i + 1)
    else if line.[i + 1] = '{' then begin
      match String.index_from_opt line i '}' with
      | Some j -> var (String.sub line (i + 2) (j - i - 2)); j + 1
      | None -> raise (Syntax "missing }")
    end else if line.[i + 1] = '?' || line.[i + 1] = '#' || line.[i + 1] = '!' then
      (var (String.make 1 line.[i + 1]); i + 2)
    else begin
      let j = ref (i + 1) in
      while !j < n && is_name_char line.[!j] do incr j done;
      if !j = i + 1 then (text q '$'; i + 1)
      else (var (String.sub line (i + 1) (!j - i - 1)); !j)
    end in
  let rec go i =
    if i >= n then finish ()
    else
      match line.[i] with
      | ' ' | '\t' | '\r' | '\n' -> finish (); go (i + 1)
      | '#' when not !in_word -> finish ()
      | ';' -> finish (); toks := Op ";" :: !toks; go (i + 1)
      | '&' when i + 1 < n && line.[i + 1] = '&' ->
        finish (); toks := Op "&&" :: !toks; go (i + 2)
      | '&' -> finish (); toks := Op "&" :: !toks; go (i + 1)
      | '|' when i + 1 < n && line.[i + 1] = '|' ->
        finish (); toks := Op "||" :: !toks; go (i + 2)
      | '|' -> finish (); toks := Op "|" :: !toks; go (i + 1)
      | '>' when i + 1 < n && line.[i + 1] = '>' ->
        finish (); toks := Op ">>" :: !toks; go (i + 2)
      | '>' -> finish (); toks := Op ">" :: !toks; go (i + 1)
      | '<' -> finish (); toks := Op "<" :: !toks; go (i + 1)
      | '\'' ->
        in_word := true;
        (match String.index_from_opt line (i + 1) '\'' with
         | Some j ->
           flush_text (); quoted := true;
           parts := Lit (String.sub line (i + 1) (j - i - 1)) :: !parts;
           go (j + 1)
         | None -> raise (Syntax "missing '"))
      | '"' ->
        in_word := true;
        flush_text (); quoted := true;
        if i + 1 < n && line.[i + 1] = '"' then parts := Lit "" :: !parts;
        let rec dq j =
          if j >= n then raise (Syntax "missing \"")
          else match line.[j] with
            | '"' -> j + 1
            | '\\' when j + 1 < n && String.contains "\"\\$" line.[j + 1] ->
              text true line.[j + 1]; dq (j + 2)
            | '$' -> dq (dollar true j)
            | c -> text true c; dq (j + 1) in
        go (dq (i + 1))
      | '\\' when i + 1 < n -> in_word := true; text true line.[i + 1]; go (i + 2)
      | '$' -> in_word := true; go (dollar false i)
      | c -> in_word := true; text false c; go (i + 1) in
  go 0;
  List.rev !toks

(* ---- file names: * and ? ---- *)

let rec wildmatch p i s j =
  if i = String.length p then j = String.length s
  else match p.[i] with
    | '*' -> wildmatch p (i + 1) s j || (j < String.length s && wildmatch p i s (j + 1))
    | '?' -> j < String.length s && wildmatch p (i + 1) s (j + 1)
    | c -> j < String.length s && s.[j] = c && wildmatch p (i + 1) s (j + 1)

let glob word =
  let dir, pat =
    match String.rindex_opt word '/' with
    | Some i -> (String.sub word 0 (i + 1), String.sub word (i + 1) (String.length word - i - 1))
    | None -> ("", word) in
  match Sys.readdir (if dir = "" then "." else dir) with
  | names ->
    let hits = Array.to_list names
               |> List.filter (fun f -> (f.[0] <> '.' || pat.[0] = '.') && wildmatch pat 0 f 0)
               |> List.sort compare |> List.map (fun f -> dir ^ f) in
    if hits = [] then [ word ] else hits
  | exception Sys_error _ -> [ word ]

(* ---- commands ---- *)

type word = part list

(* a word's text, with the variables' values *)
let expand_text w =
  String.concat "" (List.map (function
      | Lit s | Pat s -> s
      | Var v -> get_var v) w)

(* a word's arguments: one, or the file names it matches *)
let expand w =
  let globby = List.exists (function
      | Pat s -> String.contains s '*' || String.contains s '?'
      | _ -> false) w in
  let t = expand_text w in
  if globby then glob t else [ t ]

type cmd = {
  argv : word list;
  assigns : (string * word) list;     (* NAME=value before the command *)
  input : word option;
  output : (word * bool) option;      (* file, append *)
}

(* a command ready to run *)
type ready = {
  args : string list;
  env_assigns : (string * string) list;
  inp : string option;
  out_file : (string * bool) option;
}

(* a word as the lexer reads it back, whatever is in it *)
let quote s =
  let plain c = is_name_char c || String.contains "/.-+:,@%" c in
  if s <> "" && String.for_all plain s then s
  else "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

type connector = Seq | And | Or

(* commands joined by connectors: [(connector before, pipeline, in the
   background)]; "&" ends a command like ";", and leaves it running *)
let parse toks =
  let rec command toks c =
    match toks with
    | Op "<" :: Word f :: rest -> command rest { c with input = Some f }
    | Op ">" :: Word f :: rest -> command rest { c with output = Some (f, false) }
    | Op ">>" :: Word f :: rest -> command rest { c with output = Some (f, true) }
    | (Op ("<" | ">" | ">>") as o) :: _ ->
      raise (Syntax ("file name expected after " ^ (match o with Op s -> s | _ -> "")))
    | Word w :: rest ->
      (* NAME=value, before the command name *)
      (match w with
       | Pat p :: more when c.argv = [] ->
         (match String.index_opt p '=' with
          | Some i when i > 0 && String.for_all is_name_char (String.sub p 0 i) ->
            let value = Pat (String.sub p (i + 1) (String.length p - i - 1)) :: more in
            command rest { c with assigns = c.assigns @ [ (String.sub p 0 i, value) ] }
          | _ -> command rest { c with argv = c.argv @ [ w ] })
       | _ -> command rest { c with argv = c.argv @ [ w ] })
    | _ -> (c, toks) in
  let empty = { argv = []; assigns = []; input = None; output = None } in
  let rec pipeline toks acc =
    let c, rest = command toks empty in
    if c.argv = [] && c.assigns = [] then raise (Syntax "command expected");
    match rest with
    | Op "|" :: rest -> pipeline rest (c :: acc)
    | _ -> (List.rev (c :: acc), rest) in
  let rec chain toks conn acc =
    match toks with
    | [] -> List.rev acc
    | Op ";" :: rest -> chain rest Seq acc
    | _ ->
      let p, rest = pipeline toks [] in
      let bg = (match rest with Op "&" :: _ -> true | _ -> false) in
      if bg && List.length p > 1 then raise (Syntax "& runs one program, not a pipe");
      let acc = (conn, p, bg) :: acc in
      match rest with
      | [] -> List.rev acc
      | (Op ";" | Op "&") :: rest -> chain rest Seq acc
      | Op "&&" :: rest -> chain rest And acc
      | Op "||" :: rest -> chain rest Or acc
      | Op o :: _ -> raise (Syntax ("unexpected " ^ o))
      | Word _ :: _ -> raise (Syntax "unexpected word") in
  chain toks Seq []

(* ---- programs ---- *)

let path_dirs () =
  String.split_on_char ':' (get_var "PATH") |> List.filter (fun d -> d <> "")

let is_file f = Sys.file_exists f && not (Sys.is_directory f)

let is_elf file =
  match In_channel.with_open_bin file (fun ic -> really_input_string ic 4) with
  | s -> s = "\127ELF"
  | exception _ -> false

(* OCaml bytecode ends with its magic number, "Caml1999X" and a version *)
let is_bytecode file =
  match In_channel.with_open_bin file (fun ic ->
      let n = In_channel.length ic in
      if n < 12L then "" else begin
        In_channel.seek ic (Int64.sub n 12L);
        really_input_string ic 12 end) with
  | s -> String.starts_with ~prefix:"Caml1999X" s
  | exception _ -> false

(* a script: its first line, "#!PROGRAM ARGS", names the program that
   runs it, given ARGS, the script's path and the script's arguments
   (#!/sh.byte: a script of sh's); "#!!PROGRAM ARGS", given ARGS and the
   script's arguments only (pkg's commands of a native package: the
   program runs as if its name had been typed). OCaml's bytecode starts
   with a "#!" line too, and is not one. (program, args, whether the
   script's path is passed) *)
let interpreter file =
  if is_bytecode file then None else
  match In_channel.with_open_bin file (fun ic ->
      if In_channel.length ic < 3L then None else In_channel.input_line ic) with
  | Some l when String.starts_with ~prefix:"#!" l ->
    let exec = String.length l > 2 && l.[2] = '!' in
    let skip = if exec then 3 else 2 in
    (match List.filter (( <> ) "")
             (String.split_on_char ' ' (String.trim (String.sub l skip (String.length l - skip)))) with
     | p :: args -> Some (p, args, not exec)
     | [] -> None)
  | _ | exception _ -> None

(* a command: a ".byte" file, or a program (ELF or bytecode) or a script
   without a dot; the RAM disk's other files (primitives,
   runtime-launch-info) are not *)
let is_command f =
  is_file f && (Filename.check_suffix f ".byte" || is_elf f || is_bytecode f
                || interpreter f <> None)

(* the file of a command, or None *)
let which name =
  let cands =
    if String.contains name '/' then [ name; name ^ ".opt"; name ^ ".byte" ]
    else List.concat_map (fun d ->
        let d = if d = "/" then "" else d in
        [ d ^ "/" ^ name; d ^ "/" ^ name ^ ".opt"; d ^ "/" ^ name ^ ".byte" ])
        (path_dirs ()) in
  List.find_opt (if String.contains name '/' then is_file else is_command) cands

(* the shell's own redirections, given to its programs unless a command
   has its own: as fds are inherited elsewhere ("sh -c CMD > FILE" sends
   CMD's programs' output to FILE too). Outputs append: the file is
   already the shell's *)
let inherited_redirs =
  List.filter_map (fun k ->
      match Sys.getenv_opt k with
      | Some v when v <> "" ->
        Some (k, if k = "MYNOS_STDIN" || String.starts_with ~prefix:">>" v then v
               else ">>" ^ v)
      | _ -> None)
    [ "MYNOS_STDIN"; "MYNOS_STDOUT"; "MYNOS_STDERR" ]

let environment c =
  let base = Hashtbl.fold (fun k v acc -> (k, v) :: acc) vars [] in
  let base = List.fold_left (fun acc (k, v) -> (k, v) :: List.remove_assoc k acc) base c.env_assigns in
  let own =
    (match c.inp with Some f -> [ ("MYNOS_STDIN", f) ] | None -> [])
    @ (match c.out_file with
        | Some (f, app) -> [ ("MYNOS_STDOUT", (if app then ">>" else "") ^ f) ]
        | None -> []) in
  let redirs = own @ List.filter (fun (k, _) -> not (List.mem_assoc k own)) inherited_redirs in
  Array.of_list ("MYNOS_JOB=1" :: List.filter_map (fun (k, v) ->
      if k = "MYNOS_JOB" then None else Some (k ^ "=" ^ v)) (base @ redirs))

let status_code = function
  | Mynos.Exited n -> n
  | Mynos.Signaled s -> 128 + s

(* the jobs that ended: collected, and said; the others' state as it is now
   (kill -STOP, kill -CONT) *)
let reap_jobs () =
  jobs := List.filter (fun j ->
      match Mynos.process_info j.pid with
      | Some { alive = true; _ } -> j.running <- not (Jobs.is_stopped j.pid); true
      | _ ->
        (match Mynos.wait j.pid with
         | st -> Printf.printf "[%d] %d done, status %d  %s\n%!" j.num j.pid (status_code st) j.cmd
         | exception Mynos.Error _ -> ());
        false) !jobs

(* wait for a program in the foreground: the console ends it at Ctrl-C and
   stops it at Ctrl-Z, with all it started. [job]: it was one already *)
let wait_foreground ?job pid cmd =
  let console = Sys.getenv_opt "MYNOS_STDIN" = None && (!interactive_sh || not in_job) in
  if console then Mynos.console_foreground pid;
  (* (a console that does not know Ctrl-Z, an older sshd's, does not
     continue it) *)
  if job <> None then (try Jobs.continue pid with Mynos.Error _ -> ());
  let st = if !interactive_sh then Jobs.wait pid else Jobs.Ended (Mynos.wait pid) in
  if console then begin
    Mynos.console_foreground 0;
    (* ended or stopped from outside: what it left on the screen undone
       (colours, a hidden cursor, the alternate screen) *)
    match st with
    | (Ended (Signaled _) | Stopped) when Sys.getenv_opt "MYNOS_STDOUT" = None ->
      print_string "\027[0m\027[?25h\027[?1049l"; flush stdout
    | _ -> ()
  end;
  match st with
  | Stopped ->
    let j = match job with
      | Some j -> j.running <- false; jobs := j :: List.filter (( != ) j) !jobs; j
      | None -> add_job ~running:false pid cmd in
    say_job j;
    148
  | Ended st ->
    Option.iter (fun j -> jobs := List.filter (( != ) j) !jobs) job;
    if !interactive_sh && st = Signaled Jobs.sigint then begin
      last_status := 130;
      raise Interrupted
    end;
    status_code st

let rec run_program ?(background = false) file args c =
  match interpreter file with
  | Some (p, pargs, with_file) ->
    (match (if String.contains p '/' then (if is_file p then Some p else None) else which p) with
     | Some prog when interpreter prog = None ->
       run_program ~background prog (pargs @ (if with_file then file :: args else args)) c
     | Some prog -> error "%s: its program %s is a script too" file prog; 126
     | None -> error "%s: no program %s" file p; 127)
  | None ->
  let env = environment c in
  let prog, argv =
    if is_elf file then (file, file :: args)
    else ("ocamlrun", "ocamlrun" :: file :: args) in
  match Mynos.spawn ~env prog (Array.of_list argv) with
  | pid when background ->
    last_background := pid;
    let j = add_job ~running:true pid (String.concat " " c.args) in
    Printf.printf "[%d] %d\n%!" j.num pid;
    0
  | pid ->
    flush stdout;
    wait_foreground pid (String.concat " " c.args)
  | exception Mynos.Error (_, code) ->
    error "%s: cannot start (%s)" file (Mynos.error_name code); 126

(* ---- built-in commands ---- *)

let builtins = [ "cd"; "pwd"; "echo"; "cat"; "ls"; "cp"; "mv"; "rm"; "mkdir";
                 "rmdir"; "touch"; "export"; "unset"; "env"; "which"; "source";
                 "free"; "ps"; "kill"; "jobs"; "fg"; "bg"; "clear"; "help"; "exit"; "true"; "false"; "ocaml";
                 "ifconfig"; "ping"; "host"; "wifi"; "ask"; "keymap"; "version"; "nproc"; "service"; "date" ]

(* every command: built-ins, and the programs of PATH (NAME.byte and
   NAME.opt as NAME, and files without an extension) *)
let commands () =
  let progs = List.concat_map (fun d ->
      match Sys.readdir d with
      | names -> Array.to_list names |> List.filter_map (fun f ->
          if Filename.check_suffix f ".byte" then Some (Filename.chop_suffix f ".byte")
          else if Filename.check_suffix f ".opt" then Some (Filename.chop_suffix f ".opt")
          else if not (String.contains f '.') && is_command (Filename.concat d f) then Some f
          else None)
      | exception Sys_error _ -> []) (path_dirs ()) in
  List.sort_uniq compare (builtins @ progs)

(* standard input as it is, to its end: bytes, not lines (a last line
   without its newline, binary data, stay so) *)
let read_all_stdin () =
  set_binary_mode_in stdin true;
  In_channel.input_all stdin

let human n = if n < 10_000 then string_of_int n else Printf.sprintf "%dK" (n / 1024)

let size f =
  match open_in_bin f with
  | ic -> let n = in_channel_length ic in close_in ic; n
  | exception Sys_error _ -> 0

let ls out args =
  let opts, paths = List.partition (fun a -> a = "-l" || a = "-a" || a = "-la" || a = "-al") args in
  let long = List.exists (fun o -> String.contains o 'l') opts in
  let all = List.exists (fun o -> String.contains o 'a') opts in
  let paths = if paths = [] then [ "." ] else paths in
  let status = ref 0 in
  let show dir f =
    let p = if dir = "" then f else Filename.concat dir f in
    let d = Sys.is_directory p in
    if long then Printf.fprintf out "%8s  %s%s\n" (if d then "dir" else human (size p)) f (if d then "/" else "")
    else Printf.fprintf out "%s%s\n" f (if d then "/" else "") in
  List.iter (fun p ->
      if not (Sys.file_exists p) then (error "ls: %s: no such file" p; status := 1)
      else if Sys.is_directory p then begin
        if List.length paths > 1 then Printf.fprintf out "%s:\n" p;
        let names = Sys.readdir p in
        Array.sort compare names;
        Array.iter (fun f -> if all || f.[0] <> '.' then show p f) names
      end else show "" p)
    paths;
  !status

let copy src dst =
  let dst = if Sys.file_exists dst && Sys.is_directory dst
    then Filename.concat dst (Filename.basename src) else dst in
  let data = In_channel.with_open_bin src In_channel.input_all in
  Out_channel.with_open_bin dst (fun oc -> output_string oc data)

let help out =
  output_string out
    "MyNOS sh. Built in: cd pwd echo cat ls [-l] [-a] cp mv rm mkdir rmdir touch\n\
     export unset env which source free nproc ps kill clear help exit version;\n\
     Ctrl-C ends the program running, Ctrl-Z stops it: fg goes on with it, bg\n\
     too, in the background, as PROGRAM & starts one ($! its pid); jobs: them;\n\
     kill [-INT|-KILL|-STOP|-CONT] PID|%JOB|SERVICE;\n\
     service [start|stop|restart NAME...]: the services, init's and packages';\n\
     date [status|sync]: the time (UTC), and the network's (timed);\n\
     network: ifconfig, ping HOST [COUNT], host NAME;\n\
     wifi [scan|connect NAME [PASSPHRASE]|disconnect|on|off]: a Pi's Wi-Fi.\n\
     Programs: edit FILE, ocamlc, kilo, hello, ocaml (the OCaml toplevel),\n\
     trace COMMAND (record what the system does meanwhile), llm QUESTION,\n\
     agent TASK (a language model does it with tools, asking first)...\n\
     ask REQUEST: a command for it, from a language model; run if you agree.\n\
     keymap [us|it]: the keyboard layout. Shift+PgUp/PgDn: lines scrolled away.\n\
     log [-f]: the kernel's log (-f: follow it).\n\
     shutdown turns the machine off, reboot restarts it; gui: the windows.\n\
     Syntax: 'quotes' \"quotes\" $VAR $? $! NAME=value ; & && || < > >> | *.ml\n\
     Files: / is the RAM disk, /tmp is in memory, /disk is the FAT disk.\n"

exception Exit_shell of int

(* a job by its number (1, %1) or its pid; without one, the most recent: a
   stopped one first ([stopped]: only those) *)
let find_job ~stopped = function
  | None ->
    (match List.find_opt (fun j -> not j.running) !jobs with
     | Some j -> Some j
     | None -> if stopped then None else List.nth_opt !jobs 0)
  | Some a ->
    let n = if a <> "" && a.[0] = '%' then String.sub a 1 (String.length a - 1) else a in
    (match int_of_string_opt n with
     | None -> None
     | Some n ->
       match List.find_opt (fun j -> j.num = n) !jobs with
       | Some j -> Some j
       | None -> List.find_opt (fun j -> j.pid = n) !jobs)

(* the network service, when there is one *)
let net = ref None
let with_net f =
  match
    (match !net with
     | Some n -> n
     | None -> let n = Net.connect () in net := Some n; n)
  with
  | n -> (try f n; 0 with
      | Ipc.Remote_error (_, m) -> error "%s" m; 1
      | Mynos.Error _ -> net := None; error "the network service is not answering"; 1)
  | exception Mynos.Error _ -> error "no network (netd is not running)"; 1

let is_address s =
  match String.split_on_char '.' s with
  | [ _; _; _; _ ] as parts -> List.for_all (fun p -> int_of_string_opt p <> None) parts
  | _ -> false

let resolve n host = if is_address host then host else Net.call n (Net.Resolve host)

(* ---- wifi: a Raspberry Pi's Wi-Fi (wifid, Wifi; mynos-xfq8) ----

     wifi                              connected or not, to which network
     wifi scan                         the networks in range
     wifi connect NAME [PASSPHRASE]    join one (WPA2; open without a
                                       passphrase), remembered in
                                       /disk/wifi.env for the next start
     wifi disconnect                   leave it
     wifi off, wifi on                 the Wi-Fi turned off (nothing joined:
                                       a cable plugged in is taken), or on
                                       (the network remembered joined) *)

let wifi_usage = "usage: wifi [scan | connect NAME [PASSPHRASE] | disconnect | on | off]"

let wifi out args =
  let run w = match args with
    | [] when not (Wifi.call w Wifi.Enabled) ->
      output_string out "off (wifi on turns it on)\n"; 0
    | [ "off" ] ->
      ignore (Wifi.call w (Wifi.Enable false));
      output_string out "the Wi-Fi is off; a cable plugged in is used\n"; 0
    | [ "on" ] ->
      Printf.fprintf out "turning the Wi-Fi on...\n%!";
      ignore (Wifi.call w (Wifi.Enable true));
      (match Wifi.call w Wifi.Status with
       | true, ssid -> Printf.fprintf out "on, connected to %s\n" ssid
       | false, _ -> output_string out "on, not connected (wifi scan, wifi connect NAME PASSPHRASE)\n");
      0
    | [] ->
      (match Wifi.call w Wifi.Status with
       | true, ssid ->
         let s = Wifi.call w Wifi.Signal in
         Printf.fprintf out "connected to %s%s\n" ssid
           (if s <> 0 then Printf.sprintf " (%d dBm)" s else "")
       | false, "" -> output_string out "not connected (wifi scan, wifi connect NAME PASSPHRASE)\n"
       | false, ssid -> Printf.fprintf out "not connected (%s: joining, or out of range)\n" ssid);
      0
    | [ "scan" ] ->
      Printf.fprintf out "scanning...\n%!";
      (match Wifi.call w Wifi.Scan with
       | [] -> output_string out "no networks in range\n"
       | l ->
         let current = match Wifi.call w Wifi.Status with true, s -> s | false, _ -> "" in
         Printf.fprintf out "  %-32s %8s %4s  %s\n" "NAME" "SIGNAL" "CH" "SECURITY";
         List.iter (fun (n : Wifi.network) ->
             Printf.fprintf out "%s %-32s %4d dBm %4d  %s\n"
               (if n.ssid = current then "*" else " ") n.ssid n.signal n.channel
               (match n.security with
                | Wifi.Other -> "other (not WPA2: cannot join)"
                | s -> Wifi.security_name s))
           l);
      0
    | "connect" :: ssid :: ([] | [ _ ] as rest) ->
      let pass = match rest with [ p ] -> p | _ -> "" in
      if pass <> "" && (String.length pass < 8 || String.length pass > 63) then begin
        error "wifi: a WPA2 passphrase is 8 to 63 characters"; 2
      end else begin
        Printf.fprintf out "connecting to %s...\n%!" ssid;
        Wifi.call w (Wifi.Join (ssid, pass));
        Printf.fprintf out "connected to %s (remembered in /disk/wifi.env); \
                           the address comes by DHCP (ifconfig)\n" ssid;
        0
      end
    | [ "disconnect" ] ->
      Wifi.call w Wifi.Disconnect;
      output_string out "disconnected\n";
      0
    | _ -> error "%s" wifi_usage; 2 in
  match args with
  | [] | [ "scan" ] | [ "disconnect" ] | [ "on" ] | [ "off" ] | "connect" :: _ :: ([] | [ _ ]) ->
    (match Wifi.connect () with
     | exception Mynos.Error _ ->
       error "wifi: no Wi-Fi on this machine (wifid runs on a Raspberry Pi 4, 400 or CM4)"; 1
  | w ->
       (try run w with
        | Ipc.Remote_error (_, m) -> error "wifi: %s" m; 1
        | Ipc.Protocol_error m -> error "wifi: %s" m; 1
        | Mynos.Error _ -> error "wifi: wifid is not answering"; 1))
  | _ -> error "%s" wifi_usage; 2

(* ---- ask: a request in natural language, a command proposed by a
   language model (llmd, doc/decisions/llm.md), run only once the user
   agrees ---- *)

let propose_tool = {
  Llm.name = "propose_command";
  description = "Propose one command line for MyNOS sh that does what the user asked. \
                 The user sees it and its explanation, and runs it only if they agree.";
  schema = {|{"type":"object","properties":{
    "command":{"type":"string","description":"one line for MyNOS sh (commands may be joined with ; && ||)"},
    "explanation":{"type":"string","description":"what the command does, in one short sentence, in the language of the request"}},
    "required":["command","explanation"]}|} }

(* what the model needs to know: the shell, its commands, where we are *)
let ask_context () =
  let here = Sys.getcwd () in
  let files = match Sys.readdir here with
    | names ->
      let l = List.sort compare (Array.to_list names) in
      let n = List.length l in
      String.concat " " (List.filteri (fun i _ -> i < 60) l)
      ^ (if n > 60 then Printf.sprintf " ... (%d in all)" n else "")
    | exception Sys_error _ -> "" in
  String.concat "\n" [
    "You are the assistant of the command shell (sh) of MyNOS, a small \
     microkernel operating system written in C and OCaml, running on " ^ Machine.name () ^ ". \
     The user writes a request in natural language; you answer by calling \
     propose_command with ONE command line for this shell that does it. The \
     user will see the command and run it only if they agree. Do not run \
     anything yourself. If the request is a question that needs no command, \
     or cannot be done with the commands below, answer in a few words of \
     text instead, in the user's language.";
    "";
    "The shell: words with 'quotes' and \"quotes\", $VAR and ${VAR}, $?, \
     NAME=value, commands joined by ; && ||, redirections < > >>, pipes | \
     (run one after the other), * and ? in file names, # comments. There is \
     no arithmetic, no if/for/while, no functions, no command substitution.";
    "Built in: cd pwd echo cat ls (ls -l: sizes) cp mv rm mkdir rmdir touch \
     export unset env which source free nproc clear help exit true false; \
     ifconfig, ping HOST [COUNT], host NAME (DNS), wifi [scan | connect NAME \
     [PASSPHRASE] | disconnect | on | off] (a Raspberry Pi's Wi-Fi). Programs: fetch [-i] [-o \
     FILE] [-H 'Name: value'] [-d DATA] URL (HTTP and HTTPS); llm QUESTION \
     (a language model); trace COMMAND; edit FILE and kilo FILE (editors); \
     pkg list|info|install|remove|update (packages: demos and programs from \
     the web, installed in /disk/bin); ocamlc; ocaml (the OCaml toplevel).";
    "Files: / is the RAM disk (read-only), /tmp is in memory, /disk is the \
     FAT disk (kept across reboots). Paths in a directory are up to 63 \
     characters.";
    "All the commands: " ^ String.concat " " (commands ());
    "The current directory: " ^ here;
    "Its files: " ^ files ]

(* the keyboard layout (consoled: console/1's Keymap; -1 asks) *)
let layouts = [ "us"; "it" ]
let console_keymap mode =
  match Console.call (Console.connect ()) (Console.Keymap mode) with
  | l -> List.nth_opt layouts l |> Option.value ~default:"?"
  | exception (Mynos.Error _ | Ipc.Remote_error _ | Ipc.Protocol_error _) -> "?"

let llm_service = ref None

(* the answer to "run it? [y/N]": a key on the console, a line otherwise *)
let confirm () =
  print_string "Run it? [y/N] "; flush stdout;
  let answer =
    if Sys.getenv_opt "MYNOS_STDIN" <> None then
      (match In_channel.input_line stdin with Some l -> String.trim l | None -> "")
    else begin
      Mynos.console_mode ~canon:false ~echo:false ();
      Fun.protect ~finally:(fun () -> Mynos.console_mode ~canon:true ~echo:true ())
        (fun () -> match input_char stdin with
           | c -> String.make 1 c
           | exception End_of_file -> "")
    end in
  print_endline (if answer = "" || answer.[0] = '\n' || answer.[0] = '\r' then "" else answer);
  String.length answer > 0 && (answer.[0] = 'y' || answer.[0] = 'Y')

(* the model's proposal: Some (command, explanation), or its text *)
let propose profile request =
  let l = match !llm_service with
    | Some l -> l
    | None -> let l = Llm.connect () in llm_service := Some l; l in
  let a = Llm.call l (Llm.Chat { Llm.chat with
                                 profile; system = ask_context ();
                                 messages = [ Llm.user request ];
                                 tools = [ propose_tool ] }) in
  let proposal = List.find_map (function
      | Llm.Tool_call { name = "propose_command"; input; _ } ->
        (match Json.of_string input with
         | j -> (match Json.(member "command" j |> to_string_value,
                             member "explanation" j) with
             | c, e -> Some (String.trim c, (match e with Json.String s -> s | _ -> ""))
             | exception Json.Error _ -> None)
         | exception Json.Error _ -> None)
      | _ -> None) a.content in
  match proposal with
  | Some (c, e) when c <> "" -> Ok (c, e)
  | _ -> Error (String.trim (Llm.text a))

let rec builtin name args c out =
  let ok = ref 0 in
  let fail fmt = Printf.ksprintf (fun s -> error "%s" s; ok := 1) fmt in
  let each f = List.iter (fun a -> try f a with Sys_error e -> fail "%s: %s" name e) args in
  (match name, args with
   | "cd", [] -> (try Sys.chdir (get_var "HOME") with Sys_error e -> fail "cd: %s" e)
   | "cd", [ d ] -> (try Sys.chdir d with Sys_error e -> fail "cd: %s" e)
   | "pwd", _ -> output_string out (Sys.getcwd () ^ "\n")
   | "echo", _ -> output_string out (String.concat " " args ^ "\n")
   | "cat", [] ->
     output_string out (match c.inp with
         | Some f -> In_channel.with_open_bin f In_channel.input_all
         | None -> read_all_stdin ())
   | "cat", _ -> each (fun f -> output_string out (In_channel.with_open_bin f In_channel.input_all))
   | "ls", _ -> ok := ls out args
   | "cp", [ s; d ] -> (try copy s d with Sys_error e -> fail "cp: %s" e)
   | "mv", [ s; d ] ->
     let d = if Sys.file_exists d && Sys.is_directory d
       then Filename.concat d (Filename.basename s) else d in
     (* another service (EXDEV): copy, then remove; any other error is
        reported (a copy onto the same file, a name that differs only in
        case, emptied it and then removed it: mynos-qaw) *)
     let cross e =
       let k = "cross-device" in
       let rec at i = i + String.length k <= String.length e
                      && (String.sub e i (String.length k) = k || at (i + 1)) in
       at 0 in
     (try Sys.rename s d
      with Sys_error e when cross e ->
        (try copy s d; Sys.remove s with Sys_error e -> fail "mv: %s" e)
         | Sys_error e -> fail "mv: %s" e)
   | "rm", _ -> each Sys.remove
   | "mkdir", _ ->
     each (fun d ->
         try Sys.mkdir d 0o755
         with Sys_error _ when
             (let a = if Filename.is_relative d then Filename.concat (Sys.getcwd ()) d else d in
              String.starts_with ~prefix:"/tmp/" a) ->
           raise (Sys_error (d ^ ": /tmp has no directories (one flat list of files)")))
   | "rmdir", _ -> each Sys.rmdir
   | "touch", _ ->
     each (fun f -> close_out (open_out_gen [ Open_wronly; Open_creat; Open_append ] 0o644 f))
   | "export", _ ->
     List.iter (fun a ->
         match String.index_opt a '=' with
         | Some i -> Hashtbl.replace vars (String.sub a 0 i)
                       (String.sub a (i + 1) (String.length a - i - 1))
         | None -> ()) args
   | "unset", _ -> List.iter (Hashtbl.remove vars) args
   | "env", _ ->
     let l = Hashtbl.fold (fun k v acc -> (k ^ "=" ^ v) :: acc) vars [] in
     List.iter (fun s -> output_string out (s ^ "\n")) (List.sort compare l)
   | "which", _ ->
     List.iter (fun a ->
         if is_builtin a then output_string out (a ^ ": built in\n")
         else match which a with
           | Some f -> output_string out (f ^ "\n")
           | None -> ok := 1) args
   | ("source" | "."), f :: rest -> ok := run_file f rest
   | "version", _ -> Printf.fprintf out "MyNOS %s\n" (Mynos.version ())
   | "nproc", [] ->
     (* the processors (sched_getaffinity's, as Linux's nproc) *)
     Printf.fprintf out "%d\n" (Domain.recommended_domain_count ())
   | "free", _ ->
     let p = (Mynos.stats ()).Mynos.free_pages in
     Printf.fprintf out "%d KB free\n" (p * 4)
   | "jobs", [] ->
     reap_jobs ();
     List.iter (fun j ->
         Printf.fprintf out "[%d] %d %-8s %s\n" j.num j.pid
           (if j.running then "running" else "stopped") j.cmd) (List.rev !jobs)
   | ("fg" | "bg"), ([] | [ _ ]) ->
     reap_jobs ();
     (match find_job (match args with [ a ] -> Some a | _ -> None) ~stopped:(name = "bg") with
      | None -> fail "%s: no such job" name
      | Some j when name = "bg" ->
        (try Jobs.continue j.pid; j.running <- true; say_job j
         with Mynos.Error (_, e) -> fail "bg: %s" (Mynos.error_name e))
      | Some _ when not !interactive_sh -> fail "fg: not at a prompt"
      | Some j ->
        Printf.printf "%s\n%!" j.cmd;
        ok := wait_foreground ~job:j j.pid j.cmd)
   | "kill", (a :: (_ :: _ as whom)) when String.length a > 1 && a.[0] = '-' ->
     (match List.assoc_opt (String.sub a 1 (String.length a - 1))
              [ "INT", Jobs.sigint; "2", Jobs.sigint; "KILL", Jobs.sigkill; "9", Jobs.sigkill;
                "TERM", Jobs.sigterm; "15", Jobs.sigterm; "STOP", Jobs.sigstop;
                "TSTP", Jobs.sigstop; "CONT", Jobs.sigcont ] with
      | None -> fail "kill: %s: INT, TERM, KILL, STOP or CONT" a
      | Some s ->
        List.iter (fun w ->
            let job = if w.[0] = '%' then find_job (Some w) ~stopped:false else None in
            match job, int_of_string_opt w with
            | None, None -> fail "kill: %s: not a pid, nor a job" w
            | _, _ ->
              let pid = match job with Some j -> j.pid | None -> int_of_string w in
              (* a job: all of it *)
              let act = if job = None then fun p -> Jobs.signal p s
                else if s = Jobs.sigint || s = Jobs.sigterm then Jobs.interrupt
                else if s = Jobs.sigkill then Jobs.kill
                else if s = Jobs.sigstop then Jobs.stop else Jobs.continue in
              try act pid with Mynos.Error (_, e) -> fail "kill: %s: %s" w (Mynos.error_name e))
          whom)
   | "kill", [ w ] when String.length w > 1 && w.[0] = '%' ->
     (match find_job (Some w) ~stopped:false with
      | None -> fail "kill: %s: no such job" w
      | Some j -> try Jobs.kill j.pid with Mynos.Error (_, e) -> fail "kill: %s" (Mynos.error_name e))
   | "kill", (_ :: _ as pids) ->
     List.iter (fun a ->
         (* a pid, or the name of a service: its process *)
         let pid = match int_of_string_opt a with
           | Some p -> Some p
           | None -> (try Mynos.registered () with Mynos.Error _ -> [])
                     |> List.find_map (fun (n, _, o) -> if n = a then Some o else None) in
         match pid with
         | None -> error "kill: %s: not a pid, nor a service's name" a; ok := 1
         | Some pid ->
           match Mynos.kill pid with
           | () -> ()
           | exception Mynos.Error (_, code) ->
             error "kill: %d: %s" pid
               (if code = -4 then "not allowed (init, or a driver)"
                else if code = -3 then "no such process" else Mynos.error_name code);
             ok := 1) pids
   | "date", [] ->
     let t = Mynos.time () in
     let days = int_of_float (t /. 86400.) in
     let s = int_of_float (t -. float days *. 86400.) in
     (* the civil date of a day since 1970 (proleptic Gregorian) *)
     let z = days + 719468 in
     let era = z / 146097 in
     let doe = z - era * 146097 in
     let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 in
     let doy = doe - (365 * yoe + yoe / 4 - yoe / 100) in
     let mp = (5 * doy + 2) / 153 in
     let m = if mp < 10 then mp + 3 else mp - 9 in
     Printf.fprintf out "%s %04d-%02d-%02d %02d:%02d:%02d UTC\n"
       [| "Thu"; "Fri"; "Sat"; "Sun"; "Mon"; "Tue"; "Wed" |].(days mod 7)
       (yoe + era * 400 + (if m <= 2 then 1 else 0)) m (doy - (153 * mp + 2) / 5 + 1)
       (s / 3600) (s / 60 mod 60) (s mod 60)
   | "date", [ ("status" | "sync") as what ] ->
     (match if what = "sync" then Timed.sync () else Timed.status () with
      | s ->
        if s.Timed.synchronized then
          Printf.fprintf out "by %s, %.0f s ago: the clock was %.3f s %s%s\n" s.server s.age
            (Float.abs s.offset) (if s.offset >= 0. then "behind" else "ahead")
            (if Float.abs s.offset > 0.1 then ", and was set" else "")
        else output_string out "not set by the network yet\n";
        if s.Timed.error <> "" then begin error "date: %s" s.error; ok := 1 end
      | exception (Ipc.Remote_error (_, m)) -> error "date: %s" m; ok := 1
      | exception (Mynos.Error (_, code)) ->
        error "date: timed does not answer (%s)" (Mynos.error_name code); ok := 1)
   | "date", _ -> fail "usage: date [status|sync]"
   | "service", [] ->
     (* what init supervises (Supervisor) *)
     (match Supervisor.list () with
      | infos ->
        Printf.fprintf out "%-12s %5s %-8s %-10s %s\n" "name" "pid" "state" "package" "command";
        List.iter (fun (i : Supervisor.info) ->
            Printf.fprintf out "%-12s %5s %-8s %-10s %s\n" i.name
              (if i.pid = 0 then "-" else string_of_int i.pid) i.state
              (if i.package = "" then "-" else i.package) i.command) infos
      | exception (Ipc.Remote_error (_, m)) -> error "service: %s" m; ok := 1
      | exception (Mynos.Error (_, code)) ->
        error "service: init does not answer (%s)" (Mynos.error_name code); ok := 1)
   | "service", (("start" | "stop" | "restart") as what) :: (_ :: _ as names) ->
     let ask = match what with
       | "start" -> Supervisor.start | "stop" -> Supervisor.stop | _ -> Supervisor.restart in
     List.iter (fun n ->
         match ask n with
         | infos ->
           List.iter (fun (i : Supervisor.info) ->
               Printf.fprintf out "%s: %s%s\n%!" i.name i.state
                 (if i.pid = 0 then "" else Printf.sprintf " (pid %d)" i.pid)) infos
         | exception (Ipc.Remote_error (_, m)) -> error "service: %s" m; ok := 1
         | exception (Mynos.Error (_, code)) ->
           error "service: init does not answer (%s)" (Mynos.error_name code); ok := 1) names
   | "service", _ -> fail "usage: service [start|stop|restart NAME...]"
   | "ps", [] ->
     (* the processes, with the names they registered (their services) *)
     let names = try Mynos.registered () with Mynos.Error _ -> [] in
     Printf.fprintf out "%5s %5s %3s %-3s %-15s %s\n" "pid" "ppid" "thr" "io" "name" "services";
     List.iter (fun p ->
         let own = List.filter_map (fun (n, _, o) -> if o = p.Mynos.p_pid then Some n else None)
             names in
         Printf.fprintf out "%5d %5d %3d %-3s %-15s %s\n" p.Mynos.p_pid p.parent p.threads
           (if p.p_io then "io" else "") p.name
           (String.concat " " ((if Jobs.is_stopped p.p_pid then [ "(stopped)" ] else [])
                               @ List.sort compare own)))
       (Mynos.processes ())
   | "ps", [ "-t"; pid ] ->
     (* a process's threads: the processor time each used, the name each
        gave itself (mynos-85zk.5) *)
     (match int_of_string_opt pid with
      | None -> error "ps -t: %s: not a pid" pid; ok := 1
      | Some n ->
        match Thread_info.of_process n with
        | ts ->
          Printf.fprintf out "%10s %10s  %s\n" "tid" "cpu ms" "name";
          List.iter (fun t ->
              Printf.fprintf out "%10d %10d  %s\n" t.Thread_info.tid t.cpu_ms t.name) ts
        | exception Mynos.Error _ -> error "ps -t: %d: no such process" n; ok := 1)
   | "ps", [ "-f" ] ->
     (* the page faults the kernel resolved for each process, and in all *)
     Printf.fprintf out "%5s %-15s %9s %9s\n" "pid" "name" "alloc" "cow";
     List.iter (fun p ->
         if p.Mynos.p_pid > 0 then       (* 0 asks for the whole system's *)
         match Mynos.faults p.Mynos.p_pid with
         | a, c -> Printf.fprintf out "%5d %-15s %9d %9d\n" p.Mynos.p_pid p.name a c
         | exception Mynos.Error _ -> ())
       (Mynos.processes ());
     let a, c = Mynos.faults 0 in
     Printf.fprintf out "%5s %-15s %9d %9d\n" "" "since boot" a c
   | "ifconfig", [] ->
     ok := with_net (fun n ->
         let c = Net.call n Net.Config in
         Printf.fprintf out "e0: %s\n    address %s netmask %s\n    gateway %s dns %s\n"
           c.Net.mac c.address c.netmask c.gateway c.dns)
   | "ping", host :: count ->
     let count = match count with
       | [ k ] -> Option.value (int_of_string_opt k) ~default:3 | _ -> 3 in
     ok := with_net (fun n ->
         let a = resolve n host in
         for i = 1 to count do
           (match Net.call n (Net.Ping (a, 2000)) with
            | ms -> Printf.fprintf out "reply from %s: time %d ms\n%!" a ms
            | exception Ipc.Remote_error (_, m) ->
              Printf.fprintf out "%s: %s\n%!" a m);
           if i < count then Mynos.sleep 1.0
         done)
   | "host", [ name ] ->
     ok := with_net (fun n -> Printf.fprintf out "%s has address %s\n" name
                        (Net.call n (Net.Resolve name)))
   | "wifi", _ -> ok := wifi out args
   | "clear", _ -> output_string out "\027[H\027[2J"
   | "help", _ -> help out
   | "keymap", [] ->
     (try output_string out (console_keymap (-1) ^ "\n")
      with Mynos.Error _ -> fail "keymap: no console service")
   | "keymap", [ name ] ->
     (match List.find_index (( = ) name) layouts with
      | Some i -> (try ignore (console_keymap i)
                   with Mynos.Error _ -> fail "keymap: no console service")
      | None -> fail "keymap: %s: the layouts are %s" name (String.concat ", " layouts))
   | "ask", _ ->
     let profile, words = match args with
       | "-p" :: p :: rest -> (p, rest) | _ -> ("", args) in
     if words = [] then fail "usage: ask [-p PROFILE] REQUEST..."
     else (match propose profile (String.concat " " words) with
         | Ok (command, explanation) ->
           if explanation <> "" then print_endline explanation;
           print_endline ("  " ^ command);
           if confirm () then (run_line command; ok := !last_status)
           else ok := 1
         | Error "" -> fail "ask: the model proposed nothing"
         | Error text -> print_endline text
         | exception Ipc.Remote_error (_, m) -> fail "ask: %s" m
         | exception Mynos.Error _ ->
           llm_service := None; fail "ask: no language model service (llmd)")
   | "true", _ -> ()
   | "false", _ -> ok := 1
   | "exit", [] -> raise (Exit_shell !last_status)
   | "exit", [ n ] -> raise (Exit_shell (Option.value (int_of_string_opt n) ~default:1))
   | _ -> fail "%s: wrong arguments" name);
  !ok

and is_builtin = function
  | "cd" | "pwd" | "echo" | "cat" | "ls" | "cp" | "mv" | "rm" | "mkdir" | "rmdir"
  | "touch" | "export" | "unset" | "env" | "which" | "source" | "." | "free" | "ps" | "kill" | "jobs" | "fg" | "bg"
  | "clear" | "help" | "exit" | "true" | "false" | "ifconfig" | "ping" | "host" | "wifi"
  | "ask" | "keymap" | "version" | "nproc" | "service" | "date" -> true
  | _ -> false

(* ---- running ---- *)

and run_command ?(background = false) c =
  let one w = match expand w with [ s ] -> s | l -> String.concat " " l in
  let c = {
    args = List.concat_map expand c.argv;
    env_assigns = List.map (fun (k, w) -> (k, expand_text w)) c.assigns;
    inp = Option.map one c.input;
    out_file = Option.map (fun (w, app) -> (one w, app)) c.output;
  } in
  match c.args with
  | [] -> List.iter (fun (k, v) -> Hashtbl.replace vars k v) c.env_assigns; 0
  (* built-ins that may take long, typed: in a sh of their own, that Ctrl-C
     and Ctrl-Z reach *)
  | ("ping" | "host" | "wifi" | "cat" | "cp" as name) :: args when !interactive_sh ->
    run_program ~background "/sh.byte" ("--builtin" :: name :: args) c
  | name :: args when is_builtin name ->
    let out, close =
      match c.out_file with
      | Some (f, app) ->
        let oc = open_out_gen ((if app then Open_append else Open_trunc)
                               :: [ Open_wronly; Open_creat; Open_binary ]) 0o644 f in
        (oc, fun () -> close_out oc)
      | None -> (stdout, fun () -> flush stdout) in
    Fun.protect ~finally:close (fun () -> builtin name args c out)
  | "ocaml" :: args -> run_program ~background "/shell.byte" args c
  | name :: args ->
    match which name with
    | Some file -> run_program ~background file args c
    | None -> error "%s: command not found" name; 127

and run_pipeline ?(background = false) = function
  | [ c ] -> run_command ~background c
  | cmds when !interactive_sh ->
    (* typed: one job, in a sh of its own, as Ctrl-C and Ctrl-Z take it *)
    let word w = quote w in
    let one w = match expand w with [ s ] -> s | l -> String.concat " " l in
    let text c =
      String.concat " "
        (List.map (fun (k, w) -> k ^ "=" ^ word (expand_text w)) c.assigns
         @ List.map word (List.concat_map expand c.argv)
         @ (match c.input with Some w -> [ "<"; word (one w) ] | None -> [])
         @ (match c.output with
             | Some (w, app) -> [ (if app then ">>" else ">"); word (one w) ] | None -> [])) in
    let line = String.concat " | " (List.map text cmds) in
    run_program "/sh.byte" [ "-c"; line ]
      { args = [ line ]; env_assigns = []; inp = None; out_file = None }
  | cmds ->
    (* one after the other, each output in a file the next one reads *)
    let n = List.length cmds in
    let tmp i = Printf.sprintf "/tmp/.pipe%d-%d" (Mynos.getpid ()) i in
    let status = ref 0 in
    List.iteri (fun i c ->
        let c = if i > 0 && c.input = None then { c with input = Some [ Lit (tmp (i - 1)) ] } else c in
        let c = if i < n - 1 && c.output = None then { c with output = Some ([ Lit (tmp i) ], false) } else c in
        status := (try run_command c with Sys_error e -> error "%s" e; 1))
      cmds;
    for i = 0 to n - 2 do (try Sys.remove (tmp i) with Sys_error _ -> ()) done;
    !status

and run_line line =
  reap_jobs ();
  match parse (lex line) with
  | chain ->
    List.iter (fun (conn, p, background) ->
        let go = match conn with
          | Seq -> true
          | And -> !last_status = 0
          | Or -> !last_status <> 0 in
        if go then
          last_status := (try run_pipeline ~background p with Sys_error e -> error "%s" e; 1))
      chain
  | exception Syntax e -> error "%s" e; last_status := 2

and run_file f args =
  match In_channel.with_open_bin f In_channel.input_lines with
  | lines ->
    let saved = !positional in
    positional := Array.of_list (f :: args);
    Fun.protect ~finally:(fun () -> positional := saved)
      (fun () -> List.iter run_line lines);
    !last_status
  | exception Sys_error e -> error "%s" e; 1

(* ---- main ---- *)

(* ---- line editing ----
   The interactive shell reads the console key by key (raw mode) and edits
   the line itself, as bash does with readline: Tab completes commands and
   file names, Up and Down recall the history (kept in /disk/.sh_history),
   and the usual keys move and edit. *)

let history_file = "/disk/.sh_history"
let history_max = 200
let history : string list ref = ref []        (* the most recent first *)

let history_load () =
  match In_channel.with_open_bin history_file In_channel.input_lines with
  | lines ->
    let all = List.filter (fun l -> l <> "") lines in
    let n = List.length all in
    let kept = List.filteri (fun i _ -> i >= n - history_max) all in
    history := List.rev kept;
    (* the file is appended to at every line: it is cut back to what is
       kept once it holds twice as much *)
    if n > 2 * history_max then
      (try Out_channel.with_open_bin history_file (fun oc ->
           List.iter (fun l -> output_string oc (l ^ "\n")) kept)
       with Sys_error _ -> ())
  | exception Sys_error _ -> ()

let history_add line =
  if line <> "" && (match !history with l :: _ -> l <> line | [] -> true) then begin
    history := line :: !history;
    (try
       Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_append; Open_binary ]
         0o644 history_file (fun oc -> output_string oc (line ^ "\n"))
     with Sys_error _ -> ())
  end

(* keys, from the bytes the console sends in raw mode *)
type key =
  | Char of char | Text of string | Enter | Backspace | Delete | Tab
  | Left | Right | Up | Down | Home | End_ | Ctrl of char | Eof

let pending = Buffer.create 16

(* /disk/autostart: a command line the first sh of a boot runs as if it
   were typed (MyNOS BASIC's basic --boot on writes "basic --full"). The
   disk comes some seconds after sh, so for 30 s from its first prompt,
   while no key waits, sh looks for it every 0.2 s: the prompt is never
   kept waiting. Run in the foreground, the command has the keys, as a
   command typed has (a service started by init would share them with
   sh). The first sh of a boot: init's child (process 1), started in the boot's first
   minute (no file to say so: a marker in /tmp showed in its listings). *)
let autostart_file = "/disk/autostart"
let autostart_pending = ref false
let autostart_until = ref 0.

(* init is process 1 (its name, ocamlrun's: it is bytecode) *)
let first_of_boot () = Mynos.uptime () < 60. && (Mynos.stats ()).Mynos.ppid = 1

let autostart_wait () =
  let console = lazy (Console.connect ()) in
  let key_waiting () =
    try Console.call (Lazy.force console) Console.Ready with _ -> true in
  while !autostart_pending && Buffer.length pending = 0 do
    if Mynos.uptime () > !autostart_until || key_waiting () then autostart_pending := false
    else if Sys.file_exists autostart_file then begin
      autostart_pending := false;
      match In_channel.with_open_bin autostart_file In_channel.input_all with
      | cmd ->
        let cmd = String.trim cmd in
        if cmd <> "" then Buffer.add_string pending (cmd ^ "\n")
      | exception Sys_error _ -> ()
    end else Mynos.sleep 0.2
  done

let byte () =
  if !autostart_pending then autostart_wait ();
  if Buffer.length pending = 0 then begin
    let b = Bytes.create 64 in
    let n = input stdin b 0 64 in
    if n = 0 then raise End_of_file;
    Buffer.add_subbytes pending b 0 n
  end;
  let c = Buffer.nth pending 0 in
  let rest = Buffer.sub pending 1 (Buffer.length pending - 1) in
  Buffer.clear pending; Buffer.add_string pending rest;
  c

let rec key () =
  match byte () with
  | exception End_of_file -> Eof
  | '\r' | '\n' -> Enter
  | '\127' | '\b' -> Backspace
  | '\t' -> Tab
  | '\027' ->
    (match byte () with
     | '[' | 'O' ->
       (match byte () with
        | 'A' -> Up | 'B' -> Down | 'C' -> Right | 'D' -> Left
        | 'H' -> Home | 'F' -> End_
        | '0' .. '9' as d ->
          let rec upto acc = match byte () with
            | '~' -> acc | c -> upto (acc ^ String.make 1 c) in
          (match upto (String.make 1 d) with
           | "1" | "7" -> Home | "4" | "8" -> End_ | "3" -> Delete | _ -> key ())
        | _ -> key ())
     | _ -> key ()
     | exception End_of_file -> Eof)
  | c when c < ' ' -> Ctrl (Char.chr (Char.code c + 64))
  | c when Char.code c >= 0xC0 ->        (* a UTF-8 character: its bytes *)
    let n = if Char.code c >= 0xF0 then 3 else if Char.code c >= 0xE0 then 2 else 1 in
    let b = Buffer.create 4 in
    Buffer.add_char b c;
    (try for _ = 1 to n do Buffer.add_char b (byte ()) done with End_of_file -> ());
    Text (Buffer.contents b)
  | c -> Char c

(* ---- completion ---- *)

let common_prefix = function
  | [] -> ""
  | first :: rest ->
    let n = List.fold_left (fun n s ->
        let m = min n (String.length s) in
        let rec go i = if i < m && s.[i] = first.[i] then go (i + 1) else i in
        go 0) (String.length first) rest in
    String.sub first 0 n

(* the commands starting with prefix: built-ins, and the programs of PATH *)
let complete_command prefix =
  commands ()
  |> List.filter (fun c -> String.starts_with ~prefix c)
  |> List.map (fun c -> (c, false))

(* the files starting with the word: (completion, is a directory) *)
let complete_file word =
  let dir, base =
    match String.rindex_opt word '/' with
    | Some i -> (String.sub word 0 (i + 1), String.sub word (i + 1) (String.length word - i - 1))
    | None -> ("", word) in
  match Sys.readdir (if dir = "" then "." else dir) with
  | names ->
    Array.to_list names
    |> List.filter (fun f ->
        String.starts_with ~prefix:base f && (f.[0] <> '.' || (base <> "" && base.[0] = '.')))
    |> List.sort compare
    |> List.map (fun f ->
        let full = dir ^ f in
        (full, (try Sys.is_directory full with Sys_error _ -> false)))
  | exception Sys_error _ -> []

(* the word the cursor ends, as the lexer will read it: where it starts in
   the line, its value (quotes and backslashes taken away), and whether it
   has quotes. A space inside quotes does not end a word. *)
let current_word t pos =
  let start = ref 0 and value = Buffer.create 32 and quoted = ref false in
  let state = ref `Plain in
  let i = ref 0 in
  while !i < pos do
    let c = t.[!i] in
    (match !state, c with
     | `Plain, (' ' | '\t' | ';' | '|' | '&' | '<' | '>') ->
       start := !i + 1; Buffer.clear value; quoted := false
     | `Plain, '\'' -> state := `Single; quoted := true
     | `Plain, '"' -> state := `Double; quoted := true
     | `Plain, '\\' when !i + 1 < pos -> incr i; Buffer.add_char value t.[!i]
     | `Single, '\'' | `Double, '"' -> state := `Plain
     | `Double, '\\' when !i + 1 < pos && String.contains "\"\\$" t.[!i + 1] ->
       incr i; Buffer.add_char value t.[!i]
     | _, c -> Buffer.add_char value c);
    incr i
  done;
  (!start, Buffer.contents value, !quoted)

(* a name as a word of the line: as it is, or between double quotes when
   it has a space or a character the shell reads (or the user had begun
   with quotes); [close]: the closing quote too *)
let as_word ?(quoted = false) ~close s =
  let special c = String.contains " \t'\"\\$;&|<>*?#()`" c in
  if not quoted && not (String.exists special s) then s
  else begin
    let b = Buffer.create (String.length s + 4) in
    Buffer.add_char b '"';
    String.iter (fun c ->
        if c = '"' || c = '\\' || c = '$' then Buffer.add_char b '\\';
        Buffer.add_char b c) s;
    if close then Buffer.add_char b '"';
    Buffer.contents b
  end

(* ---- the editor ---- *)

(* UTF-8: the line moves and erases whole characters, and its width on
   screen is its characters *)
let is_cont c = Char.code c land 0xC0 = 0x80
let cells s = String.fold_left (fun n c -> if is_cont c then n else n + 1) 0 s
let prev_char t p = let p = ref (p - 1) in while !p > 0 && is_cont t.[!p] do decr p done; !p
let next_char t p =
  let p = ref (p + 1) in while !p < String.length t && is_cont t.[!p] do incr p done; !p

let read_line_edited prompt =
  (* the screen's width: a terminal window's, as it is now *)
  let columns = fst (Console.size ()) in
  let line = Buffer.create 80 in
  let text () = Buffer.contents line in
  let pos = ref 0 in                    (* the cursor, in the line *)
  let hist = ref (-1) and saved = ref "" in
  let last_tab = ref false in
  let set s p = Buffer.clear line; Buffer.add_string line s; pos := p in
  (* the line from the left of the screen: the prompt and the part of the
     text around the cursor that fits *)
  let redraw () =
    let t = text () in
    (* the characters, and the one the cursor is on *)
    let chars = ref [] and i = ref 0 in
    while !i < String.length t do
      let j = next_char t !i in
      chars := String.sub t !i (j - !i) :: !chars; i := j
    done;
    let chars = Array.of_list (List.rev !chars) in
    let cur = cells (String.sub t 0 !pos) in
    let room = columns - cells prompt - 1 in
    let start = if cur < room then 0 else cur - room + 1 in
    let n = min room (Array.length chars - start) in
    let shown = String.concat "" (Array.to_list (Array.sub chars start n)) in
    print_string ("\r" ^ prompt ^ shown ^ "\027[K");
    let back = n - (cur - start) in
    if back > 0 then Printf.printf "\027[%dD" back;
    flush stdout in
  let insert s =
    let t = text () in
    set (String.sub t 0 !pos ^ s ^ String.sub t !pos (String.length t - !pos)) (!pos + String.length s) in
  let delete_range a b =
    let t = text () in
    set (String.sub t 0 a ^ String.sub t b (String.length t - b)) a in
  let complete () =
    let t = text () in
    (* the word, its value without quotes: names with spaces complete *)
    let start, word, quoted = current_word t !pos in
    let first = String.trim (String.sub t 0 start) = "" in
    let cands =
      if first && not (String.contains word '/') then complete_command word
      else complete_file word in
    match cands with
    | [] -> ()
    | [ (c, dir) ] ->
      delete_range start !pos;
      (* a directory: the quote stays open, to go on inside it *)
      if dir then insert (as_word ~quoted ~close:false (c ^ "/"))
      else insert (as_word ~quoted ~close:true c ^ " ")
    | _ ->
      let p = common_prefix (List.map fst cands) in
      if String.length p > String.length word then
        (delete_range start !pos; insert (as_word ~quoted ~close:false p))
      else if !last_tab then begin
        (* the second Tab: show them *)
        print_string "\n";
        let names = List.map (fun (c, d) ->
            let b = match String.rindex_opt c '/' with
              | Some i when i < String.length c - 1 -> String.sub c (i + 1) (String.length c - i - 1)
              | _ -> c in
            b ^ (if d then "/" else "")) cands in
        let width = 2 + List.fold_left (fun m s -> max m (String.length s)) 0 names in
        let per_line = max 1 (columns / width) in
        List.iteri (fun i s ->
            print_string s;
            if (i + 1) mod per_line = 0 then print_string "\n"
            else print_string (String.make (width - String.length s) ' '))
          names;
        if List.length names mod per_line <> 0 then print_string "\n"
      end in
  print_string prompt; flush stdout;
  let rec loop () =
    let k = key () in
    let was_tab = !last_tab in
    last_tab := false;
    match k with
    | Enter -> print_string "\n"; flush stdout; Some (text ())
    | Eof -> None
    | Ctrl 'D' when text () = "" -> print_string "\n"; None
    | Ctrl 'C' -> print_string "^C\n"; set "" 0; print_string prompt; flush stdout; loop ()
    | k ->
      (match k with
       | Char c -> insert (String.make 1 c)
       | Text s -> insert s
       | Backspace -> if !pos > 0 then delete_range (prev_char (text ()) !pos) !pos
       | Delete | Ctrl 'D' ->
         if !pos < Buffer.length line then delete_range !pos (next_char (text ()) !pos)
       | Left -> if !pos > 0 then pos := prev_char (text ()) !pos
       | Right -> if !pos < Buffer.length line then pos := next_char (text ()) !pos
       | Home | Ctrl 'A' -> pos := 0
       | End_ | Ctrl 'E' -> pos := Buffer.length line
       | Ctrl 'K' -> delete_range !pos (Buffer.length line)
       | Ctrl 'U' -> delete_range 0 !pos
       | Ctrl 'W' ->
         let t = text () in
         let i = ref !pos in
         while !i > 0 && t.[!i - 1] = ' ' do decr i done;
         while !i > 0 && t.[!i - 1] <> ' ' do decr i done;
         delete_range !i !pos
       | Ctrl 'L' -> print_string "\027[H\027[2J"
       | Tab -> last_tab := was_tab; complete (); last_tab := true
       | Up ->
         let h = Array.of_list !history in
         if !hist + 1 < Array.length h then begin
           if !hist = -1 then saved := text ();
           incr hist;
           set h.(!hist) (String.length h.(!hist))
         end
       | Down ->
         let h = Array.of_list !history in
         if !hist >= 0 then begin
           decr hist;
           let s = if !hist = -1 then !saved else h.(!hist) in
           set s (String.length s)
         end
       | _ -> ());
      redraw ();
      loop () in
  loop ()

(* a line, edited in raw mode; the console is back in line mode while the
   command runs, for the programs *)
let read_command prompt =
  Mynos.console_mode ~canon:false ~echo:false ();
  Fun.protect ~finally:(fun () -> Mynos.console_mode ~canon:true ~echo:true ())
    (fun () -> read_line_edited prompt)

let interactive () =
  print_string "MyNOS sh. help lists the commands, ocaml starts the OCaml \
                toplevel;\nTab completes, Up and Down recall; exit or Ctrl-D \
                leaves.\n";
  (* with standard input from a file, no line editing *)
  let redirected = Sys.getenv_opt "MYNOS_STDIN" <> None in
  if not redirected then history_load ();
  (* the first sh of this boot, at the text console: /disk/autostart *)
  if not redirected && (try first_of_boot () with _ -> false) then begin
    autostart_pending := true;
    autostart_until := Mynos.uptime () +. 30.
  end;
  interactive_sh := not redirected;
  (* leaving with programs stopped: said once; the second time they end *)
  let told = ref false in
  let leave () =
    reap_jobs ();
    match List.filter (fun j -> not j.running) !jobs with
    | [] -> true
    | l when !told -> List.iter (fun j -> try Jobs.kill j.pid with Mynos.Error _ -> ()) l; true
    | l ->
      told := true;
      print_string "sh: stopped programs (exit again ends them):\n";
      List.iter say_job l;
      false in
  let rec loop () =
    let prompt = Printf.sprintf "mynos:%s$ " (Sys.getcwd ()) in
    let line =
      if redirected then (print_string prompt; flush stdout; In_channel.input_line stdin)
      else read_command prompt in
    match line with
    | Some line ->
      if not redirected then history_add (String.trim line);
      (match run_line line with
       | () -> told := !told && String.trim line = "exit"; loop ()
       | exception Interrupted -> loop ()
       | exception Exit_shell n -> if leave () then raise (Exit_shell n) else loop ())
    | None -> if not (leave ()) then loop () in
  loop ()

let () =
  let code =
    try
      (match Array.to_list Sys.argv with
       | [ _ ] -> positional := [| "sh" |]; interactive ()
       | [ _; "-c"; cmds ] -> positional := [| "sh" |]; run_line cmds
       | _ :: "--builtin" :: name :: args when is_builtin name ->
         last_status := builtin name args
             { args = name :: args; env_assigns = []; inp = None; out_file = None } stdout;
         flush stdout
       | _ :: file :: args -> ignore (run_file file args)
       | [] -> ());
      !last_status
    with Exit_shell n -> n in
  exit code
