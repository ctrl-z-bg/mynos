(* basic: MyNOS BASIC (doc/decisions/basic.md).

     basic                 the machine in a window, at Ready.
     basic FILE.bas        the program loaded and run in the window
     basic -e 'LINE'       a line run here, on standard output
     basic -p FILE.bas     a program run here, on standard output
     basic --test FILE.md  the examples of a Markdown file run as tests
     basic --full [FILE]   the machine on the whole screen (the graphical
                           session started if it is not); SYSTEM ends it
     basic --boot on|off   the full-screen start at every boot, or not

   The palette and the font are read from palette.txt and font.txt when
   it starts: in $BASIC_DIR, or beside the program (/usr/local/pkg/basic). *)

let version = "1.0"

let data_dirs () =
  List.filter_map (fun d -> d) [
      Sys.getenv_opt "BASIC_DIR";
      Some "/usr/local/pkg/basic";
      Some (Filename.dirname Sys.executable_name);
      (if Array.length Sys.argv > 0 then Some (Filename.dirname Sys.argv.(0)) else None);
    ]

let data_file name =
  let dirs = data_dirs () in
  match List.find_opt (fun d -> Sys.file_exists (Filename.concat d name)) dirs with
  | Some d -> In_channel.with_open_bin (Filename.concat d name) In_channel.input_all
  | None ->
    Printf.eprintf "basic: no %s (in %s)\n%!" name (String.concat ", " dirs);
    exit 2

(* the manual (the package's manual/), for HELP *)
let manual_dir () =
  match List.find_opt (fun d -> Sys.file_exists (Filename.concat d "manual/14-statements.md")) (data_dirs ()) with
  | Some d -> Filename.concat d "manual"
  | None -> ""

(* {1 On standard output} *)

let console_host () =
  let column = ref 0 in
  let print s =
    print_string s;
    String.iter (fun c -> if c = '\n' then column := 0 else if Char.code c land 0xC0 <> 0x80 then incr column) s;
    (* a line at once: a program that waits (LINK, RECEIVE) has said why *)
    if String.contains s '\n' then flush stdout in
  {
    Interp.print;
    column = (fun () -> !column);
    input = (fun () ->
        flush stdout;
        match Interp.released (fun () -> In_channel.input_line stdin) with
        | Some l -> column := 0; Some l
        | None -> None);
    poll = (fun () -> false);
    on_break = (fun _ -> ());
    command = (fun k args -> match k, args with
        | "WAIT", [ Value.Num n ] -> Interp.released (fun () -> Mynos.sleep (max 0. (Number.to_float n)))
        | ("CLS" | "COLOR" | "BORDER" | "LOCATE" | "WAIT" | "BEEP" | "SOUND" | "PLAY" | "FRAME" | "FRAME OFF"), _ -> ()
        | _ -> raise (Value.Error (k ^ " needs the window")));
    point = (fun _ _ -> -1);
    inkey = (fun () -> "");
    held = (fun () -> 0);
    timer = Mynos.uptime;
    ask = (fun _ _ _ -> ("", 0)); http = (fun _ _ _ _ _ -> (0, "", ""));
    request_safe = (fun _ _ -> true); call = (fun _ _ _ _ -> "null");
    (* no one to ask: what --allow named, nothing else *)
    confirm = (fun _ -> 'N');
    services = (fun () -> ""); describe = (fun _ -> ""); trace = (fun _ -> "");
    sleep = Mynos.sleep;
    playing = (fun _ -> false);
    query = (fun k _ -> raise (Value.Error (k ^ " needs the window")));
    link_wait = (fun _ _ -> raise (Value.Error "No network here"));
    link_to = (fun _ -> raise (Value.Error "No network here"));
  }
  |> Mynos_services.host_fields

let console r =
  Repl.set_host r (console_host ());
  r.Repl.manual <- manual_dir ();
  r.Repl.dir <- Sys.getcwd ()

(* --allow HOST,SERVICE/REQUEST,...: what basic -e and -p may reach *)
let granted = ref []

let run_line line =
  let r = Repl.create (console_host ()) in
  console r;
  r.Repl.m.Interp.granted <- !granted;
  r.Repl.mode <- Repl.Batch;
  let ok =
    try
      (match Repl.command r line with
       | `Run -> Repl.run_program r
       | _ -> ());
      true
    with
    | Interp.Basic_error (m, loc) | Interp.Compile_error (m, loc) -> Repl.error r m loc; false
    | Value.Error m | Number.Error m -> Repl.error r m None; false
    | Repl.Abandon | Repl.Line_stopped -> false in
  flush stdout;
  exit (if ok then 0 else 1)

let run_file file =
  let r = Repl.create (console_host ()) in
  console r;
  r.Repl.m.Interp.granted <- !granted;
  match Repl.read_file file with
  | exception Sys_error e -> Printf.eprintf "basic: %s\n" e; exit 2
  | lines ->
    let ok = Repl.batch r lines in
    flush stdout;
    exit (if ok then 0 else 1)

(* {1 In the window} *)

(* the date, "2026-12-02", from MyNOS's clock (days to a civil date:
   H. Hinnant's algorithm) *)
let today () =
  let z = int_of_float (Mynos.time () /. 86400.) + 719468 in
  let era = (if z >= 0 then z else z - 146096) / 146097 in
  let doe = z - era * 146097 in
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 in
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100) in
  let mp = (5 * doy + 2) / 153 in
  let d = doy - (153 * mp + 2) / 5 + 1 in
  let m = if mp < 10 then mp + 3 else mp - 9 in
  let y = yoe + era * 400 + (if m <= 2 then 1 else 0) in
  Printf.sprintf "%04d-%02d-%02d" y m d

let free_mb () =
  try (Mynos.stats ()).Mynos.free_pages * 4 / 1024 with _ -> 0

(* the model llmd answers with (its default profile, first), or "none":
   asked of llmd, not of /etc/secrets/llm.env, which secretsd shows to
   llmd only *)
let model_name () =
  match Mynos.lookup "llm" with
  | exception _ -> "none"
  | _ ->
    (try
       let l = Llm.connect () in
       match Llm.call l Llm.Profiles with
       | (name, _, _) :: _ -> name
       | [] -> "none"
     with _ -> "none")

let network_up () =
  match Mynos.lookup "net" with
  | exception _ -> false
  | _ ->
    (try
       let n = Net.connect () in
       let c = Net.call n Net.Config in
       c.Net.address <> "" && c.Net.address <> "0.0.0.0"
     with _ -> false)

(* the first screen; on the whole screen, a line more: there is no
   close box, and SYSTEM is the way back (the owner's, 2026-12-01) *)
let boot ?(full = false) (w : Window.t) =
  let s = w.Window.screen in
  Screen.clear s;
  Screen.print s "\nMyNOS BASIC ";
  Screen.print s version;
  Screen.print s "\n";
  (* the sixteen colours, two cells each *)
  for c = 0 to 15 do
    let fg = s.Screen.fg in
    s.Screen.fg <- c;
    Screen.put s 0x2580; Screen.put s 0x2580;
    s.Screen.fg <- fg
  done;
  Screen.print s "\n\n";
  Screen.print s (Printf.sprintf "%d MB free, numbers exact\n" (free_mb ()));
  Screen.print s (Printf.sprintf "Model: %s   Network: %s\n"
                    (model_name ())
                    (if network_up () then "up" else "down"));
  if full then Screen.print s "SYSTEM returns to MyNOS's shell\n";
  Screen.print s "\nReady.\n"

let window ?(full = false) file =
  let font = Screen.parse_font (data_file "font.txt") in
  let palette = Screen.parse_palette (data_file "palette.txt") in
  let w = Window.open_window ~full ~title:"MyNOS BASIC" font palette in
  let s = w.Window.screen in
  let r = Repl.create (console_host ()) in
  let host = {
    Interp.print = (fun t -> Screen.print s t);
    column = (fun () -> Screen.column s);
    input = (fun () -> Window.read_line w ~input:true);
    poll = (fun () -> Window.poll w);
    on_break = (fun _ -> ());
    command = Window.command w;
    point = Window.point w;
    inkey = (fun () -> Window.inkey w);
    held = (fun () -> Window.held w);
    timer = Mynos.uptime;
    ask = (fun _ _ _ -> ("", 0)); http = (fun _ _ _ _ _ -> (0, "", ""));
    request_safe = (fun _ _ -> true); call = (fun _ _ _ _ -> "null");
    confirm = Window.confirm w;
    services = (fun () -> ""); describe = (fun _ -> ""); trace = (fun _ -> "");
    sleep = Mynos.sleep;
    playing = Window.playing w;
    query = Window.query w;
    link_wait = (fun _ _ -> raise (Value.Error "No network here"));
    link_to = (fun _ -> raise (Value.Error "No network here"));
  } |> Mynos_services.host_fields
         ~aw:{ Mynos_services.await = (fun ~what ~timeout f -> Window.await w ~what ~timeout f) } in
  Repl.set_host r host;
  r.Repl.read <- (fun () -> Window.read_line w ~input:false);
  r.Repl.cls <- (fun () -> Screen.clear s);
  r.Repl.at_run <- (fun () -> Screen.at_run s);
  r.Repl.manual <- manual_dir ();
  r.Repl.width <- (fun () -> s.Screen.cols);
  r.Repl.snapshot <- (fun () -> Screen.snapshot s);
  r.Repl.edit <- Window.edit w;
  r.Repl.error_colour <- (fun on ->
      s.Screen.fg <- (if on then s.Screen.palette.Screen.errors else s.Screen.palette.Screen.text));
  r.Repl.today <- today;
  r.Repl.address <- (fun () ->
      try (Net.call (Net.connect ()) Net.Config).Net.address with _ -> "this machine");
  (try Sys.mkdir (Repl.home ^ "/basic") 0o755 with _ -> ());
  r.Repl.dir <- (if Sys.file_exists (Repl.home ^ "/basic") then (Repl.home ^ "/basic") else Repl.home);
  boot ~full w;
  (try
     match file with
     | Some f ->
       (* run as RUN typed at Ready. runs it: what is typed at its stops
          (SYSTEM, RUN, STEP BACK) is the Ready.'s, then Ready. *)
       (match Repl.set_program r (Repl.read_file f) with
        | () ->
          Screen.print s "RUN\n";
          Repl.again r (fun () -> Repl.run_program r)
        | exception (Value.Error m | Number.Error m | Sys_error m) -> Repl.error r m None; Repl.ready r; Repl.main r)
     | None -> Repl.main r
   with
   | Window.Closed -> ()
   | Repl.Line_stopped -> (try Repl.ready r; Repl.main r with Window.Closed -> ()));
  Window.close w;
  exit 0

(* {1 The full-screen start, at boot}

   basic --boot on writes /etc/autostart, the command line the first sh
   of a boot runs as if it were typed: basic --full then has the keys, as
   a command typed has. (A service started by init, the first way, shared
   the keys with sh, which was reading at its prompt: BASIC got none.)
   on and off also take away that first way's service, if it is there. *)

let autostart = "/etc/autostart"
let command = "basic --full"
let old_rc = "/usr/local/pkg/services/basic.rc"
let old_prog = "/usr/local/pkg/basic/boot.byte"

let boot_switch on =
  (try Sys.remove old_rc with Sys_error _ -> ());
  (try Sys.remove old_prog with Sys_error _ -> ());
  let current = try Some (String.trim (In_channel.with_open_bin autostart In_channel.input_all))
    with Sys_error _ -> None in
  (try
     match on, current with
     | true, Some c when c <> command ->
       Printf.eprintf "basic: %s already runs %S at boot: not changed\n" autostart c; exit 1
     | true, _ ->
       Out_channel.with_open_bin autostart (fun oc -> output_string oc (command ^ "\n"));
       print_endline "basic: on the whole screen at every boot; basic --boot off undoes it"
     | false, Some c when c <> command ->
       Printf.eprintf "basic: %s runs %S, not basic: not changed\n" autostart c; exit 1
     | false, _ ->
       (try Sys.remove autostart with Sys_error _ -> ());
       print_endline "basic: no more at boot"
   with Sys_error e -> Printf.eprintf "basic: %s\n" e; exit 1);
  exit 0

let usage () =
  prerr_endline "usage: basic [FILE.bas] | basic -e LINE | basic -p FILE.bas | basic --test FILE.md... \
                 | basic --full [FILE.bas] | basic --boot on|off";
  exit 2

let () =
  let rec strip = function
    | "--allow" :: what :: rest -> granted := String.split_on_char ',' what @ !granted; strip rest
    | a :: rest -> a :: strip rest
    | [] -> [] in
  match strip (List.tl (Array.to_list Sys.argv)) with
  | [] -> window None
  | [ "-e"; line ] -> run_line line
  | [ "-p"; file ] -> run_file file
  | "--test" :: files ->
    exit (Doctest.run ~system:Mynos_services.doctest_system ~sleep:Mynos.sleep
            ~font:(data_file "font.txt") ~palette:(data_file "palette.txt") ~manual:(manual_dir ()) files)
  | [ "--full" ] -> window ~full:true None
  | [ "--full"; file ] -> window ~full:true (Some file)
  | [ "--boot"; "on" ] -> boot_switch true
  | [ "--boot"; "off" ] -> boot_switch false
  | [ "-h" ] | [ "--help" ] -> usage ()
  | [ file ] when String.length file > 0 && file.[0] <> '-' -> window (Some file)
  | _ -> usage ()
