(* sh: the MyNOS command shell, a small bash-like shell in OCaml.

     sh                 interactive
     sh FILE ARGS...    run a script
     sh -c COMMANDS     run commands

   The language is POSIX sh's, the part scripts use (module Syntax reads it,
   Script runs it): if, while, for, case, functions, $(...), $((...)),
   ${NAME:-...}, <<, 2>, set -e... A pipe's commands run side by side,
   between them a pipe of tmpfs's. Built in here: cd, pwd, cat, head, tail,
   ls, cp, mv, rm, mkdir, rmdir, touch, env, which, free, date, sleep, clear,
   help;
   jobs, fg, bg, kill; service (the services init supervises: listed,
   started, stopped, restarted); wifi (a Raspberry Pi's Wi-Fi: its networks,
   joining one); ask REQUEST (a language model proposes a command, run once
   confirmed). Other commands are searched in PATH (also as NAME.opt, a
   program compiled native by pkg optimize, then NAME.byte): bytecode runs
   on ocamlrun; a file whose first line is "#!PROGRAM ARGS" runs as PROGRAM
   ARGS FILE, its arguments after; "#!!PROGRAM ARGS", as PROGRAM ARGS and
   its arguments, without FILE (a native package's command, pkg: the program
   as if typed). "ocaml" is the OCaml toplevel.

   A program's standard input and output are redirected through its
   environment (MYNOS_STDIN, MYNOS_STDOUT), which libmynos applies: MyNOS
   programs have no inherited file descriptors. *)

(* ---- variables (all exported to the programs) ---- *)

let vars = Script.vars
let positional = Script.positional            (* $0 $1 ... *)
let last_status = Script.last_status
let last_background = Script.last_background  (* $!: the last program started with & *)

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
    [ "PATH", "/usr/local/bin:/bin:/sbin"; "HOME", Users.home (); "OCAMLLIB", "/lib/ocaml" ]

let get_var = Script.get

(* where the command running reads and writes (its redirections) *)
let io_now = ref Script.default
let error fmt = Printf.ksprintf (fun s -> Script.say_error !io_now s) fmt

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
   (#!/bin/sh.byte: a script of sh's); "#!!PROGRAM ARGS", given ARGS and the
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

(* the kernel gives a new program 256 KB for its arguments and its variables,
   with a pointer to each (its initstack.h); a little less, for what
   libmynos adds (PWD) *)
let program_room = 262144 - 1024
let bytes = List.fold_left (fun n s -> n + String.length s + 9) 0

(* a program's: the variables, those before it on its line, and where it
   reads and writes. [temp]: a file made for it *)
let environment env (io : Script.io) argv =
  let base = Hashtbl.fold (fun k v acc -> (k, v) :: acc) vars [] in
  let base = List.fold_left (fun acc (k, v) -> (k, v) :: List.remove_assoc k acc) base env in
  let temp = ref None in
  let own k = List.assoc_opt k inherited_redirs in
  let output = function
    | Script.Out -> own "MYNOS_STDOUT"
    | Err -> own "MYNOS_STDERR"
    | Path f -> Some (">>" ^ f.name) in
  let input = match io.inp with
    | Console -> own "MYNOS_STDIN"
    | File { path; pos = 0; _ } when path <> "" -> Some path
    | File r ->
      (* what is left of it: read (the built-in) took the start *)
      let t = Lazy.force r.text in
      let f = Script.hooks.temp () in
      Save.with_open_bin f (fun oc ->
          output_string oc (String.sub t r.pos (String.length t - r.pos)));
      temp := Some f;
      r.pos <- String.length t;
      Some f
    | Stream s -> s.back s.rest; s.rest <- ""; Some s.pipe in
  let redirs = List.filter_map (fun (k, v) -> Option.map (fun v -> (k, v)) v)
      [ "MYNOS_STDIN", input; "MYNOS_STDOUT", output io.out; "MYNOS_STDERR", output io.err ] in
  let ours = List.filter (fun (k, _) -> k <> "MYNOS_JOB") base in
  let str (k, v) = k ^ "=" ^ v in
  let fixed = List.map str (("MYNOS_JOB", "1") :: redirs) in
  (* what does not fit is left out, the longest variables first *)
  let left = ref (program_room - bytes argv - bytes fixed) in
  let kept = List.filter (fun v ->
      let n = bytes [ str v ] in
      n <= !left && (left := !left - n; true))
      (List.sort (fun a b -> compare (String.length (str a)) (String.length (str b))) ours) in
  (Array.of_list (fixed @ List.map str kept), !temp)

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
         | st -> if !interactive_sh then
             Printf.printf "[%d] %d done, status %d  %s\n%!" j.num j.pid (status_code st) j.cmd
         | exception Mynos.Error _ -> ());
        false) !jobs

(* Ctrl-C in a loop typed at the prompt, which runs in this shell: between
   its programs, the console's foreground is a process that only sleeps. It
   ended: Ctrl-C. Started once a loop has gone on for a while *)
let watcher = ref None
let line_began = ref 0.
let watch () =
  if !interactive_sh then match !watcher with
    | None ->
      if Mynos.uptime () -. !line_began > 0.3 then begin
        match Mynos.spawn "ocamlrun" [| "ocamlrun"; "/bin/sh.byte"; "--watch" |] with
        | pid -> watcher := Some pid; Mynos.console_foreground pid
        | exception Mynos.Error _ -> ()
      end
    | Some pid ->
      let f = Mynos.process_flags pid in
      if f land 0x100 = 0 then (last_status := 130; raise Interrupted)
      else if f land 0x400 <> 0 then Mynos.console_foreground pid    (* Ctrl-Z: a loop goes on *)
let unwatch () =
  Option.iter (fun pid ->
      watcher := None;
      Mynos.console_foreground 0;
      (try Mynos.kill pid with Mynos.Error _ -> ());
      try ignore (Mynos.wait pid) with Mynos.Error _ -> ()) !watcher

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
    Mynos.console_foreground (Option.value !watcher ~default:0);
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

(* a package's program crashed: said, and pkg says why if it was built for
   another MyNOS (its window never came, and nothing else tells) *)
let crashed file status =
  let in_package = String.starts_with ~prefix:"/usr/local/pkg/" file in
  (* SIGSYS: the kernel ended it for a call of MyNOS 1.0's (mynos-skyl) *)
  if status = 128 + 31 && !interactive_sh then
    error "%s: built for an older MyNOS (1.0), it cannot run on this one: %s"
      (Filename.basename file)
      (if in_package then "pkg upgrade replaces it" else "it needs building again for this one")
  else
  match String.split_on_char '/' file with
  | "" :: "usr" :: "local" :: "pkg" :: package :: _ :: _
    when !interactive_sh && List.mem (status - 128) [ 4; 6; 7; 8; 11 ] ->
    error "%s: it crashed (signal %d)" (Filename.basename file) (status - 128);
    (try ignore (Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/bin/pkg.byte"; "check"; package |]))
     with Mynos.Error _ -> ())
  | _ -> ()

let rec run_program ?(background = false) ?(env = []) ~cmd ~io file args =
  match interpreter file with
  | Some (p, pargs, with_file) ->
    (match (if String.contains p '/' then (if is_file p then Some p else None) else which p) with
     | Some prog when interpreter prog = None ->
       run_program ~background ~env ~cmd ~io prog (pargs @ (if with_file then file :: args else args))
     | Some prog -> error "%s: its program %s is a script too" file prog; 126
     | None -> error "%s: no program %s" file p; 127)
  | None ->
  let prog, argv =
    if is_elf file then (file, file :: args)
    else ("ocamlrun", "ocamlrun" :: file :: args) in
  if bytes argv > program_room - 200 then begin
    error "%s: its arguments are too long (256 KB in all at most)" (Filename.basename file); 126
  end else
  let env, temp = environment env io argv in
  match Mynos.spawn ~env prog (Array.of_list argv) with
  | pid when !Script.starting <> None ->
    Option.iter (fun f -> f pid) !Script.starting;
    Option.iter (fun f -> Script.later := Option.map (fun l -> f :: l) !Script.later) temp;
    0
  | pid when background ->
    last_background := pid;
    let j = add_job ~running:true pid cmd in
    if !interactive_sh then Printf.printf "[%d] %d\n%!" j.num pid;
    0
  | pid ->
    flush stdout;
    let status = Fun.protect (fun () -> wait_foreground pid cmd)
        ~finally:(fun () -> Option.iter (fun f -> try Sys.remove f with Sys_error _ -> ()) temp) in
    crashed file status;
    status
  | exception Mynos.Error (_, code) ->
    error "%s: cannot start (%s)" file (Mynos.error_name code); 126

(* ---- built-in commands ---- *)

let builtins = [ "cd"; "pwd"; "cat"; "head"; "tail"; "ls"; "cp"; "mv"; "rm"; "mkdir";
                 "rmdir"; "touch"; "md5sum"; "env"; "which"; "sleep";
                 "free"; "ps"; "kill"; "jobs"; "fg"; "bg"; "clear"; "help";
                 "ifconfig"; "ping"; "host"; "wifi"; "ask"; "keymap"; "version"; "nproc"; "service"; "date" ]
let is_builtin name = List.mem name builtins

(* those that may take long: typed, or with &, in a sh of their own, that
   Ctrl-C and Ctrl-Z reach *)
let long name = List.mem name [ "ping"; "host"; "wifi"; "cat"; "cp"; "sleep" ]

(* every command: built-ins, and the programs of PATH (NAME.byte and
   NAME.opt as NAME, and the other programs and scripts by their whole
   name, dots too: pkgsrc's python3.13), those starting with prefix: the
   others' files are not opened (is_command reads up to three times each:
   seconds, from a USB stick) *)
let commands ?(prefix = "") () =
  let progs = List.concat_map (fun d ->
      match Sys.readdir d with
      | names -> Array.to_list names |> List.filter (String.starts_with ~prefix) |> List.filter_map (fun f ->
          if Filename.check_suffix f ".byte" then Some (Filename.chop_suffix f ".byte")
          else if Filename.check_suffix f ".opt" then Some (Filename.chop_suffix f ".opt")
          else if is_command (Filename.concat d f) then Some f
          else None)
      | exception Sys_error _ -> []) (path_dirs ()) in
  List.sort_uniq compare ("ocaml" :: builtins @ Script.language_builtins @ progs)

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

(* ls: on the terminal (not into a file, a pipe or $(...)), its names
   coloured as Linux's ls does: directories blue, programs green *)
let ls ?(colour = false) out args =
  let opts, paths = List.partition (fun a -> a = "-l" || a = "-a" || a = "-la" || a = "-al") args in
  let long = List.exists (fun o -> String.contains o 'l') opts in
  let all = List.exists (fun o -> String.contains o 'a') opts in
  let paths = if paths = [] then [ "." ] else paths in
  let status = ref 0 in
  let lstat p = try Some (Unix.lstat p) with Unix.Unix_error _ -> None in
  let show dir f =
    let p = if dir = "" then f else Filename.concat dir f in
    let st = lstat p in
    let kind = match st with Some s -> s.Unix.st_kind | None -> Unix.S_REG in
    let d = kind = Unix.S_DIR in
    let name = f ^ (if d then "/" else "") in
    let name =
      if not colour then name
      else if kind = Unix.S_LNK then "\027[1;36m" ^ name ^ "\027[0m"
      else if d then "\027[1;34m" ^ name ^ "\027[0m"
      else if (Filename.check_suffix f ".byte" || Filename.check_suffix f ".opt"
               || not (String.contains f '.')) && is_command p
      then "\027[1;32m" ^ name ^ "\027[0m"
      else name in
    if long then begin
      match st with
      | None -> Printf.fprintf out "?%27s  %s\n" "" name
      | Some s ->
        let bits = String.init 9 (fun i -> if s.Unix.st_perm land (0o400 lsr i) <> 0 then "rwxrwxrwx".[i] else '-') in
        let date =
          if s.Unix.st_mtime <= 0. then "-"        (* (a service that keeps none) *)
          else let t = Unix.gmtime s.Unix.st_mtime in
            Printf.sprintf "%04d-%02d-%02d %02d:%02d" (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday t.Unix.tm_hour t.Unix.tm_min in
        let kind_letter = match kind with Unix.S_DIR -> 'd' | Unix.S_LNK -> 'l' | Unix.S_FIFO -> 'p' | Unix.S_CHR -> 'c' | _ -> '-' in
        Printf.fprintf out "%c%s %2d %7s %16s  %s%s\n" kind_letter bits s.Unix.st_nlink
          (if d then "dir" else human s.Unix.st_size) date name
          (if kind = Unix.S_LNK then " -> " ^ (try Unix.readlink p with Unix.Unix_error _ -> "?") else "")
    end
    else Printf.fprintf out "%s\n" name in
  List.iter (fun p ->
      if lstat p = None && not (Sys.file_exists p) then (error "ls: %s: no such file" p; status := 1)
      else if (try Sys.is_directory p with Sys_error _ -> false) then begin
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
  (* 64 KB at a time, not the whole file in a string: on the i386 a string
     holds 16 MB at most (cp of a 55 MB file failed: input_all) *)
  In_channel.with_open_bin src (fun ic ->
      Save.with_open_bin dst (fun oc ->
          let buf = Bytes.create 65536 in
          let rec go () =
            let n = input ic buf 0 65536 in
            if n > 0 then (output oc buf 0 n; go ()) in
          go ()))

(* cp -r: a folder and what is in it. A symbolic link met inside is copied
   as a link, not followed (doc/decisions/ext2.md) *)
let rec copy_tree src dst =
  let put = function
    | Unix.S_LNK ->
      (try Unix.symlink (Unix.readlink src) dst
       with Unix.Unix_error (e, _, _) -> raise (Sys_error (Printf.sprintf "%s: a symbolic link: %s" src (Unix.error_message e))))
    | Unix.S_DIR ->
      if not (Sys.file_exists dst) then Sys.mkdir dst 0o755;
      let names = Sys.readdir src in
      Array.sort compare names;
      Array.iter (fun n -> copy_tree (Filename.concat src n) (Filename.concat dst n)) names
    | _ -> copy src dst in
  match (Unix.lstat src).Unix.st_kind with
  | kind -> put kind
  | exception Unix.Unix_error (e, _, _) -> raise (Sys_error (src ^ ": " ^ Unix.error_message e))

(* the folder's own place, its links followed: a copy into itself has no end *)
let inside dst src =
  let real p = try Unix.realpath p with Unix.Unix_error _ -> p in
  let s = real src and d = real (if Sys.file_exists dst then dst else Filename.dirname dst) in
  d = s || String.starts_with ~prefix:(if s = "/" then s else s ^ "/") d

(* touch's -d: YYYY-MM-DD [HH:MM[:SS]], UTC, or @SECONDS *)
let date_of text =
  let whole y m d hh mm ss =
    if m < 1 || m > 12 || d < 1 || d > 31 || hh > 23 || mm > 59 || ss > 60 then None
    else begin
      let y = if m <= 2 then y - 1 else y in
      let era = y / 400 in
      let yoe = y - era * 400 in
      let doy = (153 * (if m > 2 then m - 3 else m + 9) + 2) / 5 + d - 1 in
      let days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468 in
      Some (float days *. 86400. +. float (hh * 3600 + mm * 60 + ss))
    end in
  let scan fmt f = try Some (Scanf.sscanf text fmt f) with Scanf.Scan_failure _ | Failure _ | End_of_file -> None in
  let first l = List.fold_left (fun r f -> match r with Some _ -> r | None -> f ()) None l in
  Option.join (first [
      (fun () -> scan "@%f%!" (fun t -> Some t));
      (fun () -> scan "%4d-%2d-%2d%_[ T]%2d:%2d:%2d%!" whole);
      (fun () -> scan "%4d-%2d-%2d%_[ T]%2d:%2d%!" (fun y m d hh mm -> whole y m d hh mm 0));
      (fun () -> scan "%4d-%2d-%2d%!" (fun y m d -> whole y m d 0 0 0)) ])

let help out =
  output_string out
    "MyNOS sh. Built in: cd pwd echo cat head tail [-n N] ls [-l] [-a] cp [-r] mv rm\n\
     mkdir [-p] [-m MODE] [-v] rmdir [-p] [-v] touch [-d DATE] md5sum \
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
     Scripts: POSIX sh's language (if for while case, functions, $(...), $((...)),\n\
     test, printf, read, set -e...); sleep SECONDS.\n\
     Files: / is the RAM disk, /tmp is in memory; on the disk /home/NAME\n\
     (yours), /etc, /var, /usr/local (mount: the table).\n"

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
     wifi connect NAME [PASSPHRASE]    join one (WPA2), remembered in
                                       /etc/secrets/wifi.env for the next start;
                                       without PASSPHRASE it is asked, not
                                       shown (out of the shell's reach and
                                       of its history; Enter: an open one)
     wifi disconnect                   leave it
     wifi off, wifi on                 the Wi-Fi turned off (nothing joined:
                                       a cable plugged in is taken), or on
                                       (the network remembered joined) *)

let wifi_usage = "usage: wifi [scan | connect NAME [PASSPHRASE] | disconnect | on | off]"

(* the passphrase asked, not shown: what is typed goes to wifid as it is
   (no $, quotes, spaces read by the shell) and stays out of
   .sh_history; "" for an open network *)
let read_passphrase ssid =
  Printf.printf "passphrase for %s (Enter: an open network): %!" ssid;
  let line =
    if Sys.getenv_opt "MYNOS_STDIN" <> None then In_channel.input_line stdin
    else begin
      Mynos.console_mode ~canon:true ~echo:false ();
      Fun.protect ~finally:(fun () -> Mynos.console_mode ~canon:true ~echo:true ())
        (fun () -> In_channel.input_line stdin)
    end in
  print_newline ();
  match line with
  | None -> ""
  | Some l ->
    let n = String.length l in
    if n > 0 && l.[n - 1] = '\r' then String.sub l 0 (n - 1) else l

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
      let pass = match rest with [ p ] -> p | _ -> read_passphrase ssid in
      if pass <> "" && (String.length pass < 8 || String.length pass > 63) then begin
        error "wifi: a WPA2 passphrase is 8 to 63 characters"; 2
      end else begin
        Printf.fprintf out "connecting to %s...\n%!" ssid;
        Wifi.call w (Wifi.Join (ssid, pass));
        Printf.fprintf out "connected to %s (remembered in /etc/secrets/wifi.env); \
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
    "The shell's language is POSIX sh's: quotes, variables, ; && ||, if for \
     while case, functions, $(...), $((...)), ${VAR:-...}, < > >> 2> 2>&1, \
     pipes |, file name patterns, test, printf. It \
     is not bash: no arrays, no [[ ]]. There are no sed and awk.";
    "Built in: cd pwd echo cat head tail ([-n N] [FILE...]: the first or last N \
     lines, 10 by default) ls (ls -l: sizes) cp mv rm mkdir (GNU's options: -p, -m MODE, -v) rmdir (GNU's: -p, -v, --ignore-fail-on-non-empty) touch md5sum (FILE...: \
     each one's MD5, as Linux's md5sum) export unset env which source free nproc clear help exit true false; \
     ifconfig, ping HOST [COUNT], host NAME (DNS), wifi [scan | connect NAME \
     [PASSPHRASE] | disconnect | on | off] (a Raspberry Pi's Wi-Fi). Programs: fetch [-i] [-o \
     FILE] [-H 'Name: value'] [-d DATA] URL (HTTP and HTTPS); llm QUESTION \
     (a language model); trace COMMAND; edit FILE and kilo FILE (editors); \
     pkg list|info|install|remove|update (packages: demos and programs from \
     the web, installed in /usr/local/bin); ocamlc; ocaml (the OCaml toplevel).";
    "Files: / is the RAM disk (read-only), /tmp is in memory, " ^ Users.home () ^ " holds \
     the user's files, /etc the configuration, /var the programs' state, \
     /usr/local what pkg installs: all four on the FAT disk, kept across \
     reboots. Paths in a directory are up to 63 characters.";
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

(* how long a service has run: 42 s, 5 min, 3 h 12 *)
let service_age t =
  if t < 120. then Printf.sprintf "%.0f s" t
  else if t < 7200. then Printf.sprintf "%.0f min" (t /. 60.)
  else Printf.sprintf "%d h %02d" (int_of_float t / 3600) (int_of_float t mod 3600 / 60)

(* the answer to "run it? [y/N]": a key on the console, a line otherwise *)
let confirm ?(prompt = "Run it? [y/N] ") () =
  print_string prompt; flush stdout;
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

let rec builtin name args (io : Script.io) out =
  let ok = ref 0 in
  let fail fmt = Printf.ksprintf (fun s -> error "%s" s; ok := 1) fmt in
  let each f = List.iter (fun a -> try f a with Sys_error e -> fail "%s: %s" name e) args in
  (match name, args with
   | "cd", [] -> (try Sys.chdir (get_var "HOME") with Sys_error e -> fail "cd: %s" e)
   | "cd", [ d ] -> (try Sys.chdir d with Sys_error e -> fail "cd: %s" e)
   | "pwd", _ -> output_string out (Sys.getcwd () ^ "\n")
   | "cat", [] ->
     output_string out (match io.inp with
         | File r ->
           let t = Lazy.force r.text in
           let rest = String.sub t r.pos (String.length t - r.pos) in
           r.pos <- String.length t; rest
         | Stream s ->                       (* as it comes *)
           let rec go t = if t <> "" then (output_string out t; flush out; go (s.fill ())) in
           if s.rest <> "" then (output_string out s.rest; flush out; s.rest <- "");
           go (s.fill ()); ""
         | Console -> read_all_stdin ())
   | "sleep", [ n ] ->
     (match float_of_string_opt n with
      | Some t when t >= 0. -> flush out; Mynos.sleep t
      | _ -> fail "sleep: %s: not a number of seconds" n)
   | "cat", _ -> each (fun f -> output_string out (In_channel.with_open_bin f In_channel.input_all))
   (* the first or the last N lines (10; -n N or -N): of the files, or of
      the input (a pipe's: log | tail -40) *)
   | ("head" | "tail"), _ ->
     let n, files = match args with
       | "-n" :: k :: rest -> int_of_string_opt k, rest
       | k :: rest when String.length k > 1 && k.[0] = '-' ->
         int_of_string_opt (String.sub k 1 (String.length k - 1)), rest
       | rest -> Some 10, rest in
     (match n with
      | None -> fail "%s: -n takes a number of lines" name
      | Some n ->
        let text = if files = [] then
            (match io.inp with
             | File r ->
               let t = Lazy.force r.text in
               let rest = String.sub t r.pos (String.length t - r.pos) in
               r.pos <- String.length t; rest
             | Stream s ->
               let b = Buffer.create 4096 in
               Buffer.add_string b s.rest; s.rest <- "";
               let rec go t = if t <> "" then (Buffer.add_string b t; go (s.fill ())) in
               go (s.fill ()); Buffer.contents b
             | Console -> read_all_stdin ())
          else String.concat "" (List.filter_map (fun f ->
              try Some (In_channel.with_open_bin f In_channel.input_all)
              with Sys_error e -> fail "%s: %s" name e; None) files) in
        let lines = String.split_on_char '\n' text in
        let lines = match List.rev lines with "" :: r -> List.rev r | _ -> lines in
        let len = List.length lines in
        let keep = if name = "head" then List.filteri (fun i _ -> i < n) lines
          else List.filteri (fun i _ -> i >= len - n) lines in
        List.iter (fun l -> output_string out l; output_char out '\n') keep)
   | "ls", _ ->
     let colour = (match io.out with Script.Out -> true | _ -> false)
                  && Sys.getenv_opt "MYNOS_STDOUT" = None in
     ok := ls ~colour out args
   | "cp", ("-r" | "-R" | "-a") :: rest ->
     (match rest with
      | [ s; d ] ->
        (try
           let d' = if Sys.file_exists d && Sys.is_directory d then Filename.concat d (Filename.basename s) else d in
           if Sys.is_directory s && inside d' s then raise (Sys_error (s ^ ": into itself"));
           copy_tree s d'
         with Sys_error e -> fail "cp: %s" e)
      | _ -> fail "usage: cp [-r] FROM TO")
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
        (try
           (match Unix.readlink s with
            | text -> (try Unix.symlink text d with Unix.Unix_error (e, _, _) -> raise (Sys_error (d ^ ": " ^ Unix.error_message e)))
            | exception Unix.Unix_error _ -> copy s d);
           Sys.remove s with Sys_error e -> fail "mv: %s" e)
         | Sys_error e -> fail "mv: %s" e)
   | "rm", _ -> each Sys.remove
   | "mkdir", _ ->
     (* GNU's arguments: -p -m MODE -v... (mkdir.ml) *)
     ok := Mkdir.run ~out:(output_string out) ~err:(fun s -> error "%s" s)
         ~version:(Mynos.version ()) args
   | "rmdir", _ ->
     (* GNU's arguments: -p -v --ignore-fail-on-non-empty (rmdir.ml) *)
     ok := Rmdir.run ~out:(output_string out) ~err:(fun s -> error "%s" s)
         ~version:(Mynos.version ()) args
   | "touch", _ ->
     let date, each = match args with
       | "-d" :: text :: (_ :: _ as files) ->
         (match date_of text with
          | Some t -> t, (fun f -> List.iter (fun p -> try f p with Sys_error e -> fail "touch: %s" e) files)
          | None -> 0., (fun _ -> fail "touch: not a date: %s (YYYY-MM-DD HH:MM:SS, or @SECONDS)" text))
       | _ -> 0., each in
     each (fun f ->
         if date <> 0. && not (Sys.file_exists f) then
           close_out (open_out_gen [ Open_wronly; Open_creat; Open_append ] 0o644 f);
         if Sys.file_exists f then
           (try Unix.utimes f date date with Unix.Unix_error (e, _, _) -> raise (Sys_error (f ^ ": " ^ Unix.error_message e)))
         else close_out (open_out_gen [ Open_wronly; Open_creat; Open_append ] 0o644 f))
   | "md5sum", _ :: _ ->
     (* each file's MD5, as Linux's md5sum prints it ("HASH  FILE"):
        a copy checked against its original, on another machine too
        (Digest: OCaml's, in C) *)
     each (fun f -> Printf.fprintf out "%s  %s\n" (Digest.to_hex (Digest.file f)) f)
   | "env", _ ->
     let l = Hashtbl.fold (fun k v acc -> (k ^ "=" ^ v) :: acc) vars [] in
     List.iter (fun s -> output_string out (s ^ "\n")) (List.sort compare l)
   | "which", _ ->
     List.iter (fun a ->
         if is_builtin a || List.mem a Script.language_builtins then output_string out (a ^ ": built in\n")
         else match which a with
           | Some f -> output_string out (f ^ "\n")
           | None -> ok := 1) args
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
              try act pid with
              | Mynos.Error (_, -4) when Users.there () && Unix.getuid () <> 0 ->
                (try Users.call (Users.Signal (pid, s)) with Ipc.Remote_error (_, m) -> fail "kill: %s: %s" w m)
              | Mynos.Error (_, e) -> fail "kill: %s: %s" w (Mynos.error_name e))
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
           (* the system's: an administrator's, through userd *)
           | exception Mynos.Error (_, -4) when Users.there () && Unix.getuid () <> 0 ->
             (try Users.call (Users.Signal (pid, 9)) with Ipc.Remote_error (_, m) ->
                let m = if String.starts_with ~prefix:"denied: not" m then String.sub m 8 (String.length m - 8) else m in
                error "kill: %d: %s" pid m; ok := 1)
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
   | "service", ([] | [ "list" ]) ->
     (* what init supervises, and what starts at boot (Supervisor;
        doc/decisions/service-management.md) *)
     (match Supervisor.details () with
      | ds ->
        let now = Mynos.uptime () in
        Printf.fprintf out "%-12s %-8s %-8s %5s %9s %4s  %s\n"
          "name" "state" "at boot" "pid" "running" "rest" "package";
        List.iter (fun (d : Supervisor.detail) ->
            let i = d.info in
            Printf.fprintf out "%-12s %-8s %-8s %5s %9s %4d  %s\n" i.name i.state
              (if d.essential then "always" else if d.at_boot then "on" else "off")
              (if i.pid = 0 then "-" else string_of_int i.pid)
              (if d.since <= 0. then "-" else service_age (now -. d.since))
              d.restarts (if i.package = "" then "-" else i.package)) ds
      | exception (Ipc.Remote_error (_, m)) -> error "service: %s" m; ok := 1
      | exception (Mynos.Error (_, code)) ->
        error "service: init does not answer (%s)" (Mynos.error_name code); ok := 1)
   | "service", [ "status"; n ] ->
     (match List.filter (fun (d : Supervisor.detail) -> d.info.name = n) (Supervisor.details ()) with
      | [] -> fail "service: %s: no such service" n
      | ds ->
        let now = Mynos.uptime () in
        List.iter (fun (d : Supervisor.detail) ->
            let i = d.info in
            let field k v = Printf.fprintf out "%-10s %s\n" k v in
            field "name" i.name;
            field "state" (if i.pid = 0 then i.state else Printf.sprintf "%s (pid %d)" i.state i.pid);
            field "command" i.command;
            field "package" (if i.package = "" then "the system's" else i.package);
            field "kind" ((if d.driver then "a driver" else "a service")
                          ^ if d.essential then ", essential" else "");
            field "at boot" ((if d.essential then "always" else if d.at_boot then "on" else "off")
                             ^ if d.essential || d.at_boot = d.default_boot then "" else
                               Printf.sprintf " (by default %s)" (if d.default_boot then "on" else "off"));
            if d.since > 0. then field "running" (service_age (now -. d.since));
            field "restarts" (string_of_int d.restarts);
            (if i.pid <> 0 then
               match Mynos.process_stats i.pid with
               | st -> field "memory" (Printf.sprintf "%d KB" (st.resident * 4))
               | exception Mynos.Error _ -> ());
            if d.needs <> [] then field "needs" (String.concat " " d.needs);
            if d.needed_by <> [] then field "needed by" (String.concat " " d.needed_by)) ds
      | exception (Ipc.Remote_error (_, m)) -> error "service: %s" m; ok := 1
      | exception (Mynos.Error (_, code)) ->
        error "service: init does not answer (%s)" (Mynos.error_name code); ok := 1)
   | "service", (("start" | "stop" | "restart" | "on" | "off" | "default") as what) :: args
     when List.filter (( <> ) "-f") args <> [] ->
     let force = List.mem "-f" args and names = List.filter (( <> ) "-f") args in
     let details = try Supervisor.details () with _ -> [] in
     (* stopping or turning off what others need: said, and asked *)
     let fine n =
       force || (what <> "stop" && what <> "off") ||
       match List.find_opt (fun (d : Supervisor.detail) -> d.info.name = n) details with
       | Some d when d.needed_by <> [] && not d.driver && not d.essential ->
         (* (a driver or an essential one: init refuses, nothing to ask) *)
         Printf.fprintf out "%s is needed by %s.\n%!" n (String.concat ", " d.needed_by);
         confirm ~prompt:(if what = "stop" then "Stop it all the same? [y/N] "
                          else "Turn it off all the same? [y/N] ") ()
       | _ -> true in
     let print_infos = List.iter (fun (i : Supervisor.info) ->
         Printf.fprintf out "%s: %s%s\n%!" i.name i.state
           (if i.pid = 0 then "" else Printf.sprintf " (pid %d)" i.pid)) in
     let print_details = List.iter (fun (d : Supervisor.detail) ->
         Printf.fprintf out "%s: at boot %s%s\n%!" d.info.name (if d.at_boot then "on" else "off")
           (if d.at_boot = d.default_boot then " (its default)" else "")) in
     List.iter (fun n ->
         if fine n then
           try
             match what with
             | "start" -> print_infos (Supervisor.start n)
             | "stop" -> print_infos (Supervisor.stop n)
             | "restart" -> print_infos (Supervisor.restart n)
             | "on" -> print_details (Supervisor.on n)
             | "off" -> print_details (Supervisor.off n)
             | _ -> print_details (Supervisor.default n)
           with
           | Ipc.Remote_error (_, m) -> error "service: %s" m; ok := 1
           | Mynos.Error (_, code) ->
             error "service: init does not answer (%s)" (Mynos.error_name code); ok := 1
         else ok := 1) names
   | "service", [ "log" ] ->
     (match Svclog.names () with
      | [] -> output_string out "no service wrote anything this boot\n"
      | l -> List.iter (fun n -> output_string out (n ^ "\n")) l
      | exception (Ipc.Remote_error (_, m)) -> error "service: %s" m; ok := 1
      | exception (Mynos.Error (_, code)) ->
        error "service: logd does not answer (%s)" (Mynos.error_name code); ok := 1)
   | "service", ("log" :: n :: rest) when List.length rest <= 1 ->
     (match int_of_string_opt (match rest with [ k ] -> k | _ -> "0") with
      | None -> fail "usage: service log NAME [LINES]"
      | Some k ->
        match Svclog.lines ~n:k n with
        | [] -> Printf.fprintf out "%s wrote nothing this boot (/var/log/services/%s.log: before)\n" n n
        | l -> List.iter (fun x -> output_string out x; output_char out '\n') l
        | exception (Ipc.Remote_error (_, m)) -> error "service: %s" m; ok := 1
        | exception (Mynos.Error (_, code)) ->
          error "service: logd does not answer (%s)" (Mynos.error_name code); ok := 1)
   | "service", _ ->
     fail "usage: service [list] | status NAME | start|stop|restart NAME... | on|off|default [-f] NAME... | log [NAME [LINES]]"
   | "ps", [] ->
     (* the processes, with the names they registered (their services) *)
     let names = try Mynos.registered () with Mynos.Error _ -> [] in
     Printf.fprintf out "%5s %5s %3s %-3s %-15s %s\n" "pid" "ppid" "thr" "io" "name" "services";
     List.iter (fun p ->
         let own = List.filter_map (fun (n, _, o) -> if o = p.Mynos.p_pid then Some n else None)
             names in
         Printf.fprintf out "%5d %5d %3d %-3s %-15s %s\n" p.Mynos.p_pid p.parent p.threads
           (if p.p_io then "io" else "") (Thread_info.shown_name p)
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
   | _ -> fail "%s: wrong arguments" name);
  !ok

(* ---- running ---- *)

and run_line line =
  reap_jobs ();
  line_began := Mynos.uptime ();
  Fun.protect ~finally:unwatch (fun () -> Script.run line)

(* a word as it is read back, whatever is in it *)
let quote s = "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

(* commands in a sh of their own, which is given the functions, $1... and $?;
   the variables too, by a file if they would not all fit (program_room) *)
let run_text ?(background = false) ~io text =
  let fs = String.concat "" (Hashtbl.fold (fun _ (_, t) l -> (t ^ "\n") :: l) Script.functions []) in
  let status = if !last_status = 0 then "" else Printf.sprintf "(exit %d)\n" !last_status in
  let cmd = String.trim text and text = fs ^ status ^ text and args = Array.to_list !positional in
  let run = run_program ~background ~cmd ~io "/bin/sh.byte" in
  let all = Hashtbl.fold (fun k v l -> (k, v) :: l) vars [] in
  if bytes (text :: args) + bytes (List.map (fun (k, v) -> k ^ v) all) < program_room - 600 then
    run ("-c" :: text :: args)
  else begin
    let f = Script.hooks.temp () in
    Save.with_open_bin f (fun oc ->
        List.iter (fun (k, v) ->
            if Syntax.is_name k then Printf.fprintf oc "%s=%s\n" k (quote v)) all;
        output_string oc ("set --" ^ String.concat "" (List.map (fun a -> " " ^ quote a)
                                                         (match args with _ :: l -> l | [] -> []))
                          ^ "\n" ^ text));
    run [ "--from"; f; (match args with z :: _ -> z | [] -> "sh") ]
  end

(* ---- pipes: their commands side by side ----
   Between two commands, a pipe of tmpfs's (module Fs), both ends open here:
   each is closed when the command that uses it has ended, so that the next
   one finds the end of its input, and the one before it nobody to write to
   (yes | head -1). Programs are started and waited for, each by a thread;
   the last command runs here if it is the shell's (... | while read x), as
   do those that only write a little (echo, ls): a pipe never keeps its
   maker waiting. The others of the shell's, in a sh of their own. *)

let tmpfs = lazy (Fs.connect "tmpfs")
let fs r = Fs.call (Lazy.force tmpfs) r
let close_end fd = try fs (Fs.Close fd) with Ipc.Remote_error _ | Mynos.Error _ -> ()

let stream path fd = {
  Script.pipe = path; rest = "";
  fill = (fun () -> fs (Fs.Read (fd, Fs.io_max)));
  back = (fun s -> if s <> "" then ignore (fs (Fs.Seek (fd, - String.length s, 1)))) }

let short = [ "echo"; "printf"; "pwd"; "ls"; "ps"; "env"; "which"; "free"; "jobs"; "help"; "true";
              "false"; ":"; "test"; "["; "version"; "nproc"; "date"; "ifconfig" ]

(* what a command is, by its name as it is written *)
let kind (c : Syntax.command) = match c with
  | Simple (_, [ (Pat n | Lit n) ] :: _, _) ->
    if Hashtbl.mem Script.functions n then `Ours
    else if List.mem n short then `Short
    else if List.mem n Script.language_builtins || (is_builtin n && not (long n)) then `Ours
    else `Program
  | _ -> `Ours

let broken e =
  let k = "roken pipe" in
  let n = String.length k in
  let rec at i = i + n <= String.length e && (String.sub e i n = k || at (i + 1)) in
  at 0

let parallel io (p : Syntax.pipeline) =
  let count = List.length p.commands in
  let pipes = Array.init (count - 1) (fun _ ->
      let path = Script.hooks.temp () in
      let name = Filename.basename path in
      let w = fs (Fs.Open (name, Fs.(o_creat lor o_mkpipe lor o_write lor o_pipe))) in
      (path, name, w, fs (Fs.Open (name, Fs.o_pipe)))) in
  let status = Array.make count 0 and threads = ref [] in
  let ended i =
    if i > 0 then (let _, _, _, r = pipes.(i - 1) in close_end r);
    if i < count - 1 then (let _, _, w, _ = pipes.(i) in close_end w) in
  let before = !Script.later in
  Script.later := Some [];
  let run i c text =
    let last = i = count - 1 in
    let inp = if i = 0 then io.Script.inp
      else (let path, _, _, r = pipes.(i - 1) in Script.Stream (stream path r)) in
    let out = if last then io.out
      else (let path, _, _, _ = pipes.(i) in Script.Path { name = path; ch = None; live = true }) in
    let io = { io with inp; out } in
    let here () =
      status.(i) <- (try let n = Script.part io c in Script.settle out; n
                     with Sys_error e when broken e -> 141);
      ended i in
    let start f =
      let pid = ref 0 in
      Script.starting := Some (fun p -> pid := p);
      let n = Fun.protect ~finally:(fun () -> Script.starting := None) f in
      if !pid = 0 then (status.(i) <- n; ended i)            (* it could not be *)
      else
        let pid = !pid in
        threads := Thread.create (fun () ->
            status.(i) <- (try status_code (Mynos.wait pid) with Mynos.Error _ -> 127);
            ended i) () :: !threads in
    match kind c with
    | `Short -> here ()
    | `Ours when last -> here ()
    | `Ours -> start (fun () -> run_text ~io text)
    | `Program -> start (fun () -> Script.part io c) in
  Fun.protect (fun () -> List.iteri (fun i (c, t) -> run i c t) (List.combine p.commands p.texts))
    ~finally:(fun () ->
        List.iter Thread.join !threads;
        Array.iter (fun (_, name, _, _) ->
            try fs (Fs.Remove name) with Ipc.Remote_error _ | Mynos.Error _ -> ()) pipes;
        Option.iter (List.iter (fun f -> try Sys.remove f with Sys_error _ -> ())) !Script.later;
        Script.later := before);
  status.(count - 1)

let () =
  let h = Script.hooks in
  h.dollar <- Mynos.getpid;
  h.null <- "/tmp/.null";
  h.between <- watch;
  let count = ref 0 in
  h.temp <- (fun () -> incr count; Printf.sprintf "/tmp/.sh%d-%d" (Mynos.getpid ()) !count);
  h.builtin <- (fun name ->
      if not (is_builtin name) || ((!interactive_sh || !Script.starting <> None) && long name) then None
      else Some (fun args io ->
          let before = !io_now in
          io_now := io;
          Fun.protect ~finally:(fun () -> io_now := before) (fun () ->
              let out = Script.channel io.out in
              let n = builtin name args io out in
              flush out; n)));
  h.program <- (fun ~background args env io ->
      let cmd = String.concat " " args in
      let run = run_program ~background ~env ~cmd ~io in
      let before = !io_now in
      io_now := io;
      Fun.protect ~finally:(fun () -> io_now := before) (fun () ->
          match args with
          | name :: _ when is_builtin name -> run "/bin/sh.byte" ("--builtin" :: args)
          | "ocaml" :: args -> run "/bin/shell.byte" args
          | name :: args ->
            (match which name with
             | Some file -> run file args
             | None -> error "%s: command not found" name; 127)
          | [] -> 0));
  (* a pipe typed, or several commands before &: one job, in a sh of its
     own, which is given the functions, $1... and $? *)
  h.job <- (fun ~background text io ->
      (* (a script's: here, its sh is in a job already) *)
      if background || !interactive_sh
         || (not in_job && Sys.getenv_opt "MYNOS_STDIN" = None && !Script.starting = None) then
        Some (run_text ~background ~io text)
      else None);
  h.parallel <- Some parallel

(* a script's input, when this sh was given a file or a pipe: read (the
   built-in) and the programs take it in turn *)
let take_input () =
  match Sys.getenv_opt "MYNOS_STDIN" with
  | None | Some "" -> ()
  | Some path ->
    let tmp = "/tmp/" in
    let fd = if not (String.starts_with ~prefix:tmp path) then 0 else
        let n = String.length tmp in
        try fs (Fs.Open (String.sub path n (String.length path - n), Fs.o_pipe))
        with Ipc.Remote_error _ | Mynos.Error _ -> 0 in
    let inp =
      if fd >= Fs.pipe_fd then Script.Stream (stream path fd)
      else begin
        if fd > 0 then close_end fd;
        Script.File { path; pos = 0;
                      text = lazy (try In_channel.with_open_bin path In_channel.input_all
                                   with Sys_error _ -> "") }
      end in
    Script.base := { Script.default with inp }

let run_file f args =
  positional := Array.of_list (f :: args);
  match In_channel.with_open_bin f In_channel.input_all with
  | t -> Script.run_to_end t
  | exception Sys_error e -> error "%s" e; 127

(* ---- main ---- *)

(* ---- line editing ----
   The interactive shell reads the console key by key (raw mode) and edits
   the line itself, as bash does with readline: Tab completes commands and
   file names, Up and Down recall the history (kept in ~/.sh_history),
   Ctrl-R searches it, Ctrl-Left and Ctrl-Right move by a word, and the
   usual keys move and edit. *)

let history_file = Filename.concat (Users.home ()) ".sh_history"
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
      (try Save.file history_file (fun oc ->
           List.iter (fun l -> output_string oc (l ^ "\n")) kept)
       with Sys_error _ -> ())
  | exception Sys_error _ -> ()

let history_add line =
  if line <> "" && (match !history with l :: _ -> l <> line | [] -> true) then begin
    history := line :: !history;
    (try
       Save.with_open_gen [ Open_wronly; Open_creat; Open_append; Open_binary ]
         0o644 history_file (fun oc -> output_string oc (line ^ "\n"))
     with Sys_error _ -> ())
  end

(* keys, from the bytes the console sends in raw mode *)
type key =
  | Char of char | Text of string | Enter | Backspace | Delete | Tab
  | Left | Right | Up | Down | Home | End_ | Ctrl of char | Eof
  | Word_left | Word_right             (* Ctrl-Left, Ctrl-Right; Alt-B, Alt-F *)

let pending = Buffer.create 16

(* /etc/autostart: a command line the first sh of a boot runs as if it
   were typed (MyNOS BASIC's basic --boot on writes "basic --full"). The
   disk comes some seconds after sh, so for 30 s from its first prompt,
   while no key waits, sh looks for it every 0.2 s: the prompt is never
   kept waiting. Run in the foreground, the command has the keys, as a
   command typed has (a service started by init would share them with
   sh). The first sh of a boot: init's child (process 1), started in the boot's first
   minute (no file to say so: a marker in /tmp showed in its listings). *)
let autostart_file = "/etc/autostart"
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
          (* (to the sequence's final byte: ~, a letter; ESC [ 1 ; 2 A,
             ESC [ 61 ; 5 u read whole, not up to a ~ to come) *)
          let rec upto acc = match byte () with
            | c when c >= '@' && c <= '~' -> (acc, c) | c -> upto (acc ^ String.make 1 c) in
          (match upto (String.make 1 d) with
           | ("1;5" | "1;3"), 'D' -> Word_left | ("1;5" | "1;3"), 'C' -> Word_right
           | ("1" | "7"), '~' -> Home | ("4" | "8"), '~' -> End_ | "3", '~' -> Delete | _ -> key ())
        | _ -> key ())
     | 'b' -> Word_left | 'f' -> Word_right      (* Meta, as bash's *)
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
  commands ~prefix ()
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

let more_prompt = "> "                  (* a construct goes on: if, a quote... *)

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
  (* words, as bash's: letters, digits, _ and any character beyond ASCII *)
  let in_word c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
                  || c = '_' || Char.code c >= 0x80 in
  let word_left () =
    let t = text () in
    let i = ref !pos in
    while !i > 0 && not (in_word t.[!i - 1]) do decr i done;
    while !i > 0 && in_word t.[!i - 1] do decr i done;
    pos := !i in
  let word_right () =
    let t = text () and n = Buffer.length line in
    let i = ref !pos in
    while !i < n && not (in_word t.[!i]) do incr i done;
    while !i < n && in_word t.[!i] do incr i done;
    pos := !i in
  (* Ctrl-R, as bash's reverse-i-search: what is typed is looked for in the
     history, the most recent first; Ctrl-R again an older one; Backspace
     takes back a character. Enter runs the line found, Ctrl-G or Ctrl-C
     go back to the line as it was, any other key edits the line found
     (and is that key's). The key that ended it, and the line found *)
  let search () =
    let h = Array.of_list !history in
    let query = Buffer.create 16 in
    let found = ref (-1) and failed = ref false in
    let contains l q =
      let n = String.length l and m = String.length q in
      let rec at i = i + m <= n && (String.sub l i m = q || at (i + 1)) in
      at 0 in
    let look from =
      let q = Buffer.contents query in
      let rec go i = if i >= Array.length h then None else if contains h.(i) q then Some i else go (i + 1) in
      if q = "" then (found := -1; failed := false)
      else match go (max 0 from) with
        | Some i -> found := i; failed := false
        | None -> failed := true in
    let show () =
      let l = if !found >= 0 then h.(!found) else "" in
      let s = (if !failed then "(failed reverse-i-search)`" else "(reverse-i-search)`")
              ^ Buffer.contents query ^ "': " ^ l in
      (* on one line: as many characters as fit *)
      let i = ref 0 and c = ref 0 in
      while !i < String.length s && !c < columns - 1 do i := next_char s !i; incr c done;
      print_string ("\r" ^ String.sub s 0 !i ^ "\027[K"); flush stdout in
    show ();
    let rec go () =
      match key () with
      | Ctrl 'R' -> look (!found + 1); show (); go ()
      | Char c -> Buffer.add_char query c; look !found; show (); go ()
      | Text t -> Buffer.add_string query t; look !found; show (); go ()
      | Backspace ->
        let q = Buffer.contents query in
        if q <> "" then begin
          Buffer.clear query; Buffer.add_string query (String.sub q 0 (prev_char q (String.length q)))
        end;
        look 0; show (); go ()
      | k -> k, (if !found >= 0 then Some !found else None) in
    go () in
  print_string prompt; flush stdout;
  let rec loop ?k () =
    let k = match k with Some k -> k | None -> key () in
    let was_tab = !last_tab in
    last_tab := false;
    match k with
    | Enter -> print_string "\n"; flush stdout; Some (text ())
    | Eof -> None
    | Ctrl 'D' when text () = "" -> print_string "\n"; None
    | Ctrl 'C' when prompt = more_prompt -> print_string "^C\n"; raise Interrupted
    | Ctrl 'C' -> print_string "^C\n"; set "" 0; print_string prompt; flush stdout; loop ()
    | Ctrl 'R' ->
      (match search () with
       | (Ctrl 'G' | Ctrl 'C'), _ -> redraw (); loop ()
       | k, None -> redraw (); loop ~k ()     (* nothing found: the line as it was *)
       | k, Some i ->
         if !hist = -1 then saved := text ();
         hist := i;
         let l = (Array.of_list !history).(i) in
         set l (String.length l);
         redraw ();
         loop ~k ())
    | k ->
      (match k with
       | Char c -> insert (String.make 1 c)
       | Text s -> insert s
       | Backspace -> if !pos > 0 then delete_range (prev_char (text ()) !pos) !pos
       | Delete | Ctrl 'D' ->
         if !pos < Buffer.length line then delete_range !pos (next_char (text ()) !pos)
       | Left -> if !pos > 0 then pos := prev_char (text ()) !pos
       | Right -> if !pos < Buffer.length line then pos := next_char (text ()) !pos
       | Word_left -> word_left ()
       | Word_right -> word_right ()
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
  (* the first sh of this boot, at the text console: /etc/autostart *)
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
  let read prompt =
    let l = if redirected then (print_string prompt; flush stdout; In_channel.input_line stdin)
      else read_command prompt in
    if not redirected then Option.iter (fun l -> history_add (String.trim l)) l;
    l in
  (* lines, until what they begin is ended *)
  let rec whole text =
    match Syntax.parse text with
    | _ | exception Syntax.Syntax _ -> text
    | exception Syntax.Incomplete _ ->
      match read more_prompt with
      | Some l -> whole (text ^ "\n" ^ l)
      | None -> text in
  let rec loop () =
    match read (Printf.sprintf "mynos:%s$ " (Sys.getcwd ())) with
    | Some line ->
      (match run_line (whole line) with
       | () -> told := !told && String.trim line = "exit"; loop ()
       | exception Interrupted -> loop ()
       | exception Script.Exit n -> if leave () then raise (Script.Exit n) else loop ())
    | None -> if not (leave ()) then loop () in
  loop ()

let () =
  let code =
    try
      (match Array.to_list Sys.argv with
       | [ _ ] -> positional := [| "sh" |]; interactive ()
       | [ _; "-l" ] ->                       (* a login shell: from $HOME *)
         (try Sys.chdir (get_var "HOME") with Sys_error _ -> ());
         positional := [| "sh" |]; interactive ()
       | _ :: "-c" :: cmds :: args ->
         take_input ();
         positional := if args = [] then [| "sh" |] else Array.of_list args;
         last_status := Script.run_to_end cmds
       | [ _; "--from"; f; zero ] ->          (* see run_text *)
         take_input ();
         let t = In_channel.with_open_bin f In_channel.input_all in
         Sys.remove f;
         positional := [| zero |];
         last_status := Script.run_to_end t
       | [ _; "--watch" ] ->                  (* see watch *)
         while (Mynos.stats ()).Mynos.ppid > 0 do Mynos.sleep 2. done
       | _ :: "--builtin" :: name :: args when is_builtin name ->
         take_input ();
         last_status := builtin name args !Script.base stdout;
         flush stdout
       | _ :: file :: args -> take_input (); last_status := run_file file args
       | [] -> ());
      !last_status
    with Script.Exit n -> n in
  exit code
