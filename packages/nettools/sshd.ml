(* sshd: MyNOS's SSH server. Each session runs sh with a console of its
   own, as a terminal window gives one (gui/terminal.ml): a console/1
   service that sshd serves, named in sh's MYNOS_CONSOLE. With a terminal
   (pty-req) the console edits the line as the window does (Backspace,
   Ctrl-U, Ctrl-D; Ctrl-C ends the program sh waits for, Ctrl-Z stops it) and turns "\n"
   into "\r\n"; without one, bytes go through as they are.

     sshd [-p PORT] [-F] [-X] [-v]

   The users (MyNOS after 2.1, userd; doc/decisions/users.md): each logs in
   with its password, or a key of its ~/.ssh/authorized_keys, and its session
   is its own, made by the system's login. sshd runs as the system. What
   follows is where there is no userd, and there for the first user, under
   any name that is nobody's:

   Who may log in: /etc/secrets/ssh/passwd, lines "USER PASSWORD" (in clear, for
   now), and /etc/secrets/ssh/authorized_keys, OpenSSH's lines of public keys
   (ssh-ed25519), good for any user name: MyNOS has one user. The host
   key, /etc/secrets/ssh/ssh_host_ed25519_key, is made the first time. The user
   "ipc" is another MyNOS's ipcd: the keys of /etc/ipc/peers only, and
   only a channel forwarded to this machine's ipcd (ipcd.ml).

   Local port forwarding (ssh -L, ssh -W): to this machine's servers only
   (127.0.0.1, localhost), unless -F (anywhere). MyNOS's sockets have no
   half close: the client's EOF leaves the connection open until either
   side closes it.

   X11 forwarding (ssh -X, sshd_x11.ml): with -X, or "X11Forwarding yes"
   in /etc/ssh/sshd_config. A local socket here that leads to one there
   (ssh -R PATH:PATH); one called for PulseAudio carries the sound. *)

let verbose = ref false
let forward_anywhere = ref false
let x11 = ref false
let log m = Printf.printf "sshd: %s\n%!" m

let host_key_file = Filename.concat Net_io.ssh_dir "ssh_host_ed25519_key"
let passwd_file = Filename.concat Net_io.ssh_dir "passwd"
let keys_file = Filename.concat Net_io.ssh_dir "authorized_keys"

let host_key ?(say = log) () =
  if Sys.file_exists host_key_file then
    match Ssh_keys.of_file (Net_io.read_file host_key_file) with
    | Ok k -> k
    | Error e -> failwith (host_key_file ^ ": " ^ e)
  else begin
    Net_io.ensure_dir ();
    let k = Ssh_keys.generate ~comment:"root@mynos" in
    Net_io.write_file host_key_file (Ssh_keys.to_file k);
    Net_io.write_file ~perm:0o644 (host_key_file ^ ".pub") (Ssh_keys.pub_line k ^ "\n");
    say ("made the host key " ^ host_key_file);
    k
  end

let passwords () =
  List.filter_map (fun l ->
      let l = String.trim l in
      if l = "" || l.[0] = '#' then None
      else match String.index_opt l ' ' with
        | Some i -> Some (String.sub l 0 i, String.trim (String.sub l (i + 1) (String.length l - i - 1)))
        | None -> None) (Ssh_keys.read_lines passwd_file)

(* ---- the users (userd, users/1): by its messages, written here, so that
   nettools starts where there is none ---- *)

type person = { login : string; number : int; home : string }

let users_there () = Unix.getuid () = 0 && Sys.file_exists "/bin/login"
                     && (match Mynos.lookup "users" with _ -> true | exception Mynos.Error _ -> false)

let users () =
  if not (users_there ()) then []
  else try List.map (fun (u : Users.user) -> { login = u.name; number = u.number; home = u.home }) (Users.call Users.List)
    with _ -> []

let person user = List.find_opt (fun p -> p.login = user) (users ())
(* (by the number, userd's: the home is /home/NAME, the first user's too) *)
let is_first p = p.number = 1000

(* whose session: login's word for the user the console is for, "-" *)
let login_name user = match person user with Some p -> p.login | None -> "-"

(* the program started as that user's: login becomes it, then the program *)
let as_user user prog argv =
  if users_there () then ("/bin/login", Array.append [| "login"; "-f"; login_name user |] (if argv.(0) = prog then argv else
                                                                                          Array.append [| prog |] (Array.sub argv 1 (Array.length argv - 1))))
  else (prog, argv)

(* the user of a process: procfs's word, asked once (a session's process is
   login, the system's, for a moment: then it is asked again) *)
let known : (int, int) Hashtbl.t = Hashtbl.create 16
let user_of pid =
  match Hashtbl.find_opt known pid with
  | Some u -> u
  | None ->
    let u = match In_channel.with_open_bin (Printf.sprintf "/proc/%d/status" pid) In_channel.input_all with
      | exception Sys_error _ -> 0
      | s -> List.fold_left (fun u l -> match String.split_on_char '\t' l with
          | "Uid:" :: n :: _ -> Option.value ~default:0 (int_of_string_opt n) | _ -> u) 0 (String.split_on_char '\n' s) in
    if u <> 0 then begin
      if Hashtbl.length known > 1000 then Hashtbl.reset known;
      Hashtbl.replace known pid u
    end;
    u

let same a b = Poly1305.equal (Sha2.sha256 a) (Sha2.sha256 b)

(* {1 The sessions' consoles} *)

(* a read waiting; held: its program is stopped (Ctrl-Z), until it is in the
   foreground again *)
type read = { chn : int; max : int; deadline : float; caller : int; mutable held : bool }

type console = {
  name : string;
  port : int;
  mutable busy : bool;
  lock : Mutex.t;
  (* the session's, while busy *)
  input : Buffer.t;               (* given to readers *)
  mutable line : string;          (* being edited (canonical mode) *)
  mutable eof : bool;               (* Ctrl-D: one read gets the end *)
  mutable closed : bool;            (* the channel's EOF: every read *)
  mutable pending : read list;
  mutable stopped : (int * (bool * bool * int * int)) list;   (* Ctrl-Z: pid, its mode *)
  mutable canon : bool;
  mutable echo : bool;
  mutable isig : bool;
  mutable vmin : int;
  mutable vtime : int;
  mutable foreground : int;
  mutable group : int;              (* a Unix shell's foreground group, -id (0: none):
                                       what Front says, its leader the foreground *)
  mutable last_int : int * float;   (* the last Ctrl-C a program handled: pid, when *)
  mutable size : int * int;
  mutable pty : bool;
  mutable whose : int;              (* its session's user (0: not known): no other
                                       user's program reads or writes here *)
  mutable out : string -> unit;
}

let consoles : console list ref = ref []
let consoles_lock = Mutex.create ()

(* a process and all it started, it first *)
let tree pid =
  let ps = try Mynos.processes () with Mynos.Error _ -> [] in
  let rec below p = p :: List.concat_map (fun (q : Mynos.process) ->
      if q.parent = p then below q.p_pid else []) ps in
  below pid

(* INT or STOP to processes, by sh's kill: the runtime of MyNOS 1.0.1 has no
   primitive for it, and a program that names one does not start there. Only
   where sh knows them (the system has module Jobs): 1.0.1's sh would take
   "-STOP" for a wrong pid, and kill the others *)
let has_jobs = lazy (Sys.file_exists "/lib/ocaml/jobs.cmi")

(* the sessions' shell: the program SHELL names, where it is not
   MyNOS's sh.byte (MyNOX's init.rc gives /bin/sh, BusyBox's ash); else
   sh.byte, through the runtime, as always *)
let native_shell =
  lazy (match Sys.getenv_opt "SHELL" with
      | Some s when s <> "" && not (Filename.check_suffix s ".byte") && Sys.file_exists s -> Some s
      | _ -> None)

(* signals can be sent: by sh.byte's kill, or the native shell's *)
let can_signal = lazy (Lazy.force has_jobs || Lazy.force native_shell <> None)

let signal name pids =
  match Lazy.force native_shell with
  | Some sh ->
    (try
       let cmd = Printf.sprintf "kill -%s %s" name
           (String.concat " " (List.map string_of_int pids)) in
       ignore (Mynos.wait (Mynos.spawn sh [| sh; "-c"; cmd |]))
     with Mynos.Error _ -> ())
  | None ->
  if Lazy.force has_jobs then
    try
      let cmd = Printf.sprintf "kill -%s %s" name
          (String.concat " " (List.map string_of_int pids)) in
      ignore (Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/bin/sh.byte"; "-c"; cmd |]))
    with Mynos.Error _ -> ()

let alive pid = match Mynos.process_info pid with Some { alive; _ } -> alive | None -> false
let is_stopped pid = Mynos.process_flags pid land 0x400 <> 0

let reply ch s =
  (try Mynos.send ch s with Mynos.Error _ -> ());
  (try Mynos.free_channel ch with Mynos.Error _ -> ())

let read_reply s = Console.reply (Console.Read 0) s

(* give waiting reads what there is (under the lock) *)
let serve_reads c =
  let now = Mynos.uptime () in
  c.pending <- List.filter (fun { chn; max; deadline; held; caller } ->
      (* a read left by a program that ended (Ctrl-C) must not take the next
         line typed *)
      if caller > 0 && not (alive caller) then (reply chn (read_reply ""); false)
      else if held && not c.closed then true
      else if Buffer.length c.input > 0 then begin
        let n = min max (Buffer.length c.input) in
        let s = Buffer.sub c.input 0 n in
        let rest = Buffer.sub c.input n (Buffer.length c.input - n) in
        Buffer.clear c.input; Buffer.add_string c.input rest;
        reply chn (read_reply s); false
      end else if c.eof || c.closed then (c.eof <- false; reply chn (read_reply ""); false)
      else if deadline > 0. && now >= deadline then (reply chn (read_reply ""); false)
      else true) c.pending

(* output to the client: with a terminal, "\n" as "\r\n" *)
let onlcr s =
  if not (String.contains s '\n') then s else begin
    let b = Buffer.create (String.length s + 16) in
    String.iteri (fun i ch ->
        if ch = '\n' && (i = 0 || s.[i - 1] <> '\r') then Buffer.add_string b "\r\n"
        else Buffer.add_char b ch) s;
    Buffer.contents b
  end

let write c s = c.out (if c.pty then onlcr s else s)

(* the client's keys (under the lock) *)
let keys c s =
  let n = String.length s in
  let i = ref 0 in
  (* Ctrl-C, as consoled's and the terminal window's (doc/decisions/signals.md):
     SIGINT to the program sh waits for and all it started. One that handles
     it (the flag 0x800) goes on, still in the foreground, its reads ended
     (EINTR); a second Ctrl-C within a second ends it. Where sh cannot send
     it (has_jobs), they are ended *)
  let interrupt_foreground () =
    let pid = c.foreground in
    let own = Lazy.force can_signal && Mynos.process_flags pid land 0x800 <> 0 in
    let again = own && fst c.last_int = pid && Mynos.uptime () -. snd c.last_int < 1. in
    if not own || again then c.foreground <- 0;
    c.line <- ""; Buffer.clear c.input;
    write c "^C\n";
    let t = tree pid in
    if again || not (Lazy.force can_signal) then
      List.iter (fun p -> try Mynos.kill p with Mynos.Error _ -> ()) t
    else begin
      if own then
        c.pending <- List.filter (fun r ->
            r.caller <> pid || (reply r.chn (Console.error_reply "interrupted"); false)) c.pending;
      signal "INT" t;
      (* (from here: to send it takes a while, a sh of its own) *)
      if own then c.last_int <- (pid, Mynos.uptime ())
    end in
  let stop_foreground () =
    let pid = c.foreground in
    let t = tree pid in
    let mode = (c.canon, c.echo, c.vmin, c.vtime) in
    c.foreground <- 0;
    signal "STOP" t;
    if is_stopped pid then begin
      c.line <- ""; Buffer.clear c.input;
      c.stopped <- (pid, mode) :: List.filter (fun (p, _) -> p <> pid && alive p) c.stopped;
      c.canon <- true; c.echo <- true; c.vmin <- 1; c.vtime <- 0;
      List.iter (fun r -> if List.mem r.caller t then r.held <- true) c.pending;
      write c "^Z\n"
    end else if alive pid then c.foreground <- pid in
  while !i < n do
    let ch = s.[!i] in
    incr i;
    if c.pty && ch = '\003' && c.isig && c.foreground > 0 then interrupt_foreground ()
    else if c.pty && ch = '\026' && c.isig && c.foreground > 0 && Lazy.force can_signal
    then stop_foreground ()
    else if not c.pty || not c.canon then begin
      Buffer.add_char c.input ch;
      if c.pty && c.echo && ch >= ' ' then write c (String.make 1 ch)
    end else
      match ch with
      | '\r' | '\n' ->
        if ch = '\n' && !i >= 2 && s.[!i - 2] = '\r' then ()   (* \r\n: one *)
        else begin
          if c.echo then write c "\n";
          Buffer.add_string c.input (c.line ^ "\n"); c.line <- ""
        end
      | '\127' | '\b' ->
        let l = String.length c.line in
        if l > 0 then begin
          (* a whole UTF-8 character *)
          let j = ref (l - 1) in
          while !j > 0 && Char.code c.line.[!j] land 0xC0 = 0x80 do decr j done;
          c.line <- String.sub c.line 0 !j;
          if c.echo then write c "\b \b"
        end
      | '\021' ->                                          (* Ctrl-U *)
        if c.echo then
          String.iter (fun ch -> if Char.code ch land 0xC0 <> 0x80 then write c "\b \b") c.line;
        c.line <- ""
      | '\004' ->                                          (* Ctrl-D *)
        if c.line = "" then c.eof <- true
        else (Buffer.add_string c.input c.line; c.line <- "")
      | '\027' ->
        (* an escape sequence (the arrows...): nothing in a line *)
        if !i < n && (s.[!i] = '[' || s.[!i] = 'O') then begin
          incr i;
          while !i < n && not (s.[!i] >= '@' && s.[!i] <= '~') do incr i done;
          incr i
        end
      | ch when Char.code ch < 0x20 -> ()
      | ch -> c.line <- c.line ^ String.make 1 ch; if c.echo then write c (String.make 1 ch)
  done;
  serve_reads c

(* a change of mode (under the lock). To raw mode, what was typed of a line
   not ended yet is input, as on a Unix terminal: a command typed while a
   program runs is found by the shell's editor at its next prompt
   (mynos-8nx6). A line typed unseen (a password) is not handed on *)
let set_canon c on =
  if not on && c.canon then begin
    if c.echo then Buffer.add_string c.input c.line;
    c.line <- ""
  end;
  c.canon <- on

let handle c chn msg =
  match Console.decode msg with
  | Error answer -> reply chn answer
  | Ok (Console.Protocol.Request req) ->
    Mutex.lock c.lock;
    let after = ref None in
    (try
       let ok (type a) (r : a Console.request) (v : a) = reply chn (Console.reply r v) in
       match req with
       | Console.Read len ->
         let deadline =
           if not c.canon && c.vmin = 0 && c.vtime > 0
           then Mynos.uptime () +. float c.vtime /. 10. else 0. in
         let caller = try Mynos.channel_peer chn with Mynos.Error _ -> 0 in
         c.pending <- c.pending @ [ { chn; max = max 1 len; deadline; caller; held = false } ];
         serve_reads c
       | Console.Mode (mode, vm, vt) as r ->
         set_canon c (mode land Console.canon <> 0); c.echo <- mode land Console.echo <> 0;
         c.isig <- mode land Console.nosig = 0;
         c.vmin <- vm; c.vtime <- vt;
         if c.canon then c.line <- "";
         ok r ()
       | Console.Keymap _ as r -> ok r Console.layout_us
       | Console.Foreground pid as r ->
         let caller = try Mynos.channel_peer chn with Mynos.Error _ -> -1 in
         let child = List.exists (fun (p : Mynos.process) -> p.p_pid = pid && p.parent = caller)
             (try Mynos.processes () with Mynos.Error _ -> []) in
         if pid = 0 || child then (c.foreground <- pid; c.group <- 0);
         (* a group (libmynos's tcsetpgrp: BusyBox's ash, MyNOX), asked by
            its leader or the leader's parent. The shell's own (its parent
            is sshd): nobody in the foreground for Ctrl-C, the shell reads
            it; a job's (ash's child asks it itself): the leader *)
         let ps = if pid < 0 then (try Mynos.processes () with Mynos.Error _ -> []) else [] in
         let parent_of q = match List.find_opt (fun (p : Mynos.process) -> p.p_pid = q) ps with
           | Some p -> p.parent | None -> -1 in
         let child = child || (pid < 0 && (-pid = caller || parent_of (-pid) = caller)) in
         if pid < 0 && child then begin
           c.group <- pid;
           c.foreground <- (if parent_of (-pid) = Mynos.getpid () then 0 else -pid)
         end;
         let pid = abs pid in
         (* stopped by Ctrl-Z: sh continues it (fg), in the mode it had *)
         if child then begin
           (match List.assoc_opt pid c.stopped with
            | Some (canon, echo, vmin, vtime) ->
              set_canon c canon; c.echo <- echo; c.vmin <- vmin; c.vtime <- vtime;
              c.stopped <- List.remove_assoc pid c.stopped
            | None -> ());
           let t = tree pid in
           List.iter (fun r -> if List.mem r.caller t then r.held <- false) c.pending
         end;
         ok r ();
         serve_reads c
       | Console.Write data as r ->
         (* written after the lock: the client's window may make it wait *)
         after := Some (fun () -> write c data; reply chn (Console.reply r ()))
       (* without a terminal, none: isatty says no (libmynos), and a shell
          reading a script does not take it for a person (mynos-7wqy.15) *)
       | Console.Size as r ->
         if c.pty then ok r c.size else reply chn (Console.error_reply "not a terminal")
       | Console.Ready as r -> ok r (Buffer.length c.input > 0 || c.eof || c.closed)
       (* (no groups: their primitive would keep it from an older MyNOS) *)
       | Console.Front as r -> ok r (if c.group <> 0 then c.group else c.foreground)
     with e -> Mutex.unlock c.lock; raise e);
    Mutex.unlock c.lock;
    Option.iter (fun f -> f ()) !after

let serve c =
  while true do
    match Mynos.listen c.port with
    | chn ->
      (match Mynos.recv ~timeout:1.0 chn with
       | msg when c.whose <> 0 && (match user_of (Mynos.channel_peer chn) with
           | u -> u <> 0 && u <> c.whose | exception Mynos.Error _ -> true) ->
         ignore msg; reply chn (Console.error_reply "denied: another user's")
       | msg -> if c.busy then handle c chn msg else reply chn (Console.error_reply "no session")
       | exception Mynos.Error _ -> (try Mynos.free_channel chn with Mynos.Error _ -> ()))
    | exception Mynos.Error _ -> ()
  done

(* a console for a session: a free one, or a new name (the registry keeps
   names for the process's life: they are used again) *)
let take_console () =
  Mutex.lock consoles_lock;
  let c = match List.find_opt (fun c -> not c.busy) !consoles with
    | Some c -> c
    | None ->
      let name = Printf.sprintf "ssh%d.%d" (Mynos.getpid ()) (List.length !consoles) in
      let c = { name; port = Mynos.register name; busy = false; lock = Mutex.create ();
                input = Buffer.create 256; line = ""; eof = false; closed = false; pending = []; stopped = [];
                canon = true; echo = true; isig = true; vmin = 1; vtime = 0; foreground = 0; group = 0; last_int = (0, 0.);
                size = (80, 24); pty = false; whose = 0; out = ignore } in
      consoles := c :: !consoles;
      ignore (Thread.create serve c);
      c in
  c.busy <- true;
  Mutex.unlock consoles_lock;
  c

let release c =
  Mutex.lock c.lock;
  List.iter (fun r -> reply r.chn (read_reply "")) c.pending;
  c.pending <- []; c.stopped <- []; Buffer.clear c.input; c.line <- ""; c.eof <- false; c.closed <- false;
  c.foreground <- 0; c.group <- 0; c.last_int <- (0, 0.);
  c.canon <- true; c.echo <- true; c.isig <- true; c.out <- ignore;
  Mutex.unlock c.lock;
  Mutex.lock consoles_lock; c.busy <- false; Mutex.unlock consoles_lock

(* a process and all it started, ended *)
let kill_tree pid =
  List.iter (fun p -> try Mynos.kill p with Mynos.Error _ -> ()) (List.rev (tree pid))

(* The user "ipc" is another MyNOS's ipcd (doc/decisions/remote-ipc.md):
   it logs in with a machine's key that /etc/ipc/peers trusts (`ipc
   trust`), and may only forward a channel to this machine's ipcd: no
   shell, no command, no files *)
let ipc_user = "ipc"

(* the session's X display for MyNOS's own programs too: xbridge, a
   service as displayd's, named in MYNOS_DISPLAY; their Display waits for
   it while it starts. Its console is sshd's: the session's goes with its
   shell, before the last window may *)
let bridge ~user ~x11 name shell =
  let mine = List.filter (fun kv -> not (List.exists (fun (k, _) -> String.starts_with ~prefix:(k ^ "=") kv) x11))
      (Array.to_list (Mynos.environment ())) in
  let env = Array.of_list (mine @ List.map (fun (k, v) -> k ^ "=" ^ v) x11) in
  let args = [ "xbridge"; "-n"; name; "-s"; string_of_int shell ] @ (if !verbose then [ "-v" ] else []) in
  let pkg = "/usr/local/bin/nettools.byte" in
  let self = if Sys.file_exists pkg then pkg else Sys.executable_name in
  let elf = try In_channel.with_open_bin self (fun ic -> really_input_string ic 4 = "\x7fELF") with _ -> false in
  let prog, argv = if elf then as_user user self (Array.of_list (self :: args))
    else as_user user "/bin/ocamlrun" (Array.of_list ("ocamlrun" :: self :: args)) in
  match Mynos.spawn ~env prog argv with
  | pid -> ignore (Thread.create (fun () -> try ignore (Mynos.wait pid) with Mynos.Error _ -> ()) ())
  | exception e -> log ("xbridge: " ^ Net_io.error e)

let start ?program ~user ~env:more ~pty ~command ~output ~errors:_ ~exited () =
  if user = ipc_user then failwith "the user ipc has no shell";
  let c = take_console () in
  Mutex.lock c.lock;
  c.pty <- pty <> None;
  c.size <- (match pty with Some (_, cols, rows) -> (cols, rows) | None -> (80, 24));
  c.out <- output;
  c.whose <- (match person user with Some p -> p.number
                                   | None -> (match List.find_opt is_first (users ()) with Some p -> p.number | None -> 0));
  Mutex.unlock c.lock;
  let env = Array.append
      (Array.of_list (List.filter (fun kv ->
           not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv)
                  ([ "MYNOS_CONSOLE"; "MYNOS_STDIN"; "MYNOS_STDOUT"; "MYNOS_STDERR"; "USER";
                     "DISPLAY"; "XAUTHORITY"; "PULSE_SERVER"; "MYNOS_DISPLAY"; "MYNOS_CLIPBOARD"; "MYNOS_SOUND" ]
                   @ if Lazy.force native_shell <> None then [ "PATH"; "HOME" ] else [])))
           (Array.to_list (Mynos.environment ()))))
      (Array.append
         [| "MYNOS_CONSOLE=" ^ c.name; "HOME=/home/user"; "OCAMLLIB=/lib/ocaml"; "USER=" ^ user |]
         (* (a native shell: the PATH sshd was given, MyNOX's) *)
         (match Lazy.force native_shell, Sys.getenv_opt "PATH" with
          | Some _, Some p -> [| "PATH=" ^ p |]
          | _ -> [| "PATH=/usr/local/bin:/bin:/sbin" |])) in
  let x11 = more in
  (* (a name of this session's only: the display's number is free again,
     and taken, while the last one's bridge is still ending) *)
  let display = Option.map (fun n -> Xbridge.service_name (n ^ "-" ^ Ssh_x11.hex (Ssh_wire.random 3)))
      (Option.bind (List.assoc_opt "DISPLAY" more) Ssh_x11.number) in
  let more = match display with
    | Some d -> Xbridge.environment d ~sound:(List.mem_assoc "PULSE_SERVER" more) @ more
    | None -> more in
  let env = Array.append env (Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) more)) in
  let prog, argv = match Lazy.force native_shell, command with
    | _ when program <> None -> Option.get program
    | Some sh, None -> sh, [| "-sh" |]
    | Some sh, Some cmd -> sh, [| sh; "-c"; cmd |]
    | None, None -> "ocamlrun", [| "ocamlrun"; "/bin/sh.byte" |]
    | None, Some cmd -> "ocamlrun", [| "ocamlrun"; "/bin/sh.byte"; "-c"; cmd |] in
  let prog, argv = as_user user prog argv in
  let pid = try Mynos.spawn ~env prog argv with e -> release c; raise e in
  Option.iter (fun d -> bridge ~user ~x11 d pid) display;
  if !verbose then log (Printf.sprintf "%s: session %s, sh %d" user c.name pid);
  let stopped = ref false in
  (* its program ended (under the lock): the client may still send, until it
     knows, and the console is another session's by then, maybe another
     user's. What comes late is dropped (mynos-2sfy: its end of input, left
     there, was the next session's, and so were its last bytes) *)
  let over = ref false in
  let live f = Mutex.protect c.lock (fun () -> if not !over then f ()) in
  ignore (Thread.create (fun () ->
      let code = match Mynos.wait pid with
        | Mynos.Exited n -> n | Mynos.Signaled _ -> 255
        | exception Mynos.Error _ -> 255 in
      live (fun () -> over := true);
      release c;
      if not !stopped then exited code) ());
  { Ssh_server.input = (fun d -> live (fun () -> keys c d));
    input_eof = (fun () -> live (fun () -> c.closed <- true; serve_reads c));
    resize = (fun cols rows -> live (fun () -> c.size <- (cols, rows)));
    stop = (fun () -> stopped := true; kill_tree pid) }

(* the "sftp" subsystem: SFTP over the files, from /home/user (scp, sftp) *)
let subsystem ~user name ~output ~exited =
  if name <> "sftp" || user = ipc_user then None
  else begin
    if !verbose then log (user ^ ": sftp");
    if users_there () then begin
      (* a program of that user's: here, the files would be the system's *)
      let pkg = "/usr/local/bin/nettools.byte" in
      let self = if Sys.file_exists pkg then pkg else Sys.executable_name in
      let elf = try In_channel.with_open_bin self (fun ic -> really_input_string ic 4 = "\x7fELF") with _ -> false in
      let program = if elf then (self, [| self; "sftp-server" |]) else ("/bin/ocamlrun", [| "ocamlrun"; self; "sftp-server" |]) in
      Some (start ~program ~user ~env:[] ~pty:None ~command:None ~output ~errors:ignore ~exited ())
    end else
    let input, stop = Sftp.server ~home:"/home/user" ~log ~reply:output in
    Some (Ssh_server.threaded ~input ~input_eof:(fun () -> stop (); exited 0) ~stop)
  end

(* nettools itself, to run one of its commands *)
let nettools args =
  let pkg = "/usr/local/bin/nettools.byte" in
  let self = if Sys.file_exists pkg then pkg else Sys.executable_name in
  let elf = try In_channel.with_open_bin self (fun ic -> really_input_string ic 4 = "\x7fELF") with _ -> false in
  if elf then (self, Array.of_list (self :: args)) else ("/bin/ocamlrun", Array.of_list ("ocamlrun" :: self :: args))

(* another user's forwarding: the connection is a program's of that user (nc),
   not ours. This machine's servers look at who connects (httpd's page of the
   screen, vncd): from us they would take it for the first user's *)
let forward_as ~user ~host ~port =
  let lock = Mutex.create () and some = Condition.create () in
  let held = Queue.create () and size = ref 0 and over = ref false in
  let with_lock f = Mutex.protect lock f in
  let output d = if d <> "" then with_lock (fun () ->
      while !size > 262144 && not !over do Condition.wait some lock done;
      Queue.push d held; size := !size + String.length d; Condition.broadcast some) in
  let stop () = with_lock (fun () -> over := true; Condition.broadcast some) in
  let s = start ~program:(nettools [ "nc"; host; string_of_int port ]) ~user ~env:[] ~pty:None ~command:None
      ~output ~errors:ignore ~exited:(fun _ -> stop ()) () in
  let read () = with_lock (fun () ->
      while Queue.is_empty held && not !over do Condition.wait some lock done;
      if Queue.is_empty held then ""
      else begin
        let d = Queue.pop held in
        size := !size - String.length d; Condition.broadcast some; d
      end) in
  Ok { Ssh_server.read; write = s.Ssh_server.input; write_eof = s.input_eof; close = (fun () -> stop (); s.stop ()) }

(* a forwarded channel: a TCP connection through netd *)
let forward ~user ~host ~port =
  if user = ipc_user && not (Ssh_server.local host && port = Ipc_disc.port) then
    Error (1, "the user ipc reaches ipcd only")
  else if not (!forward_anywhere || Ssh_server.local host) then
    Error (1, "forwarding goes to this machine only (sshd -F: anywhere)")
  else if users_there () && (match person user with Some p -> not (is_first p) | None -> false) then
    (try forward_as ~user ~host:(if Ssh_server.local host then "127.0.0.1" else host) ~port
     with e -> Error (2, Net_io.error e))
  else match Net_io.connect (if Ssh_server.local host then "127.0.0.1" else host) port with
    (* a server of another user's on this machine (a desktop's vncd, which asks
       for no password): not through us, whom it takes for the system *)
    | sock when users_there () && Ssh_server.local host
                && (let mine = match person user with Some p -> p.number
                      | None -> (match List.find_opt is_first (users ()) with Some p -> p.number | None -> 0) in
                    List.exists (fun p -> let u = user_of p in u <> 0 && u <> mine)
                      (try Net_io.call (Net.Peers sock) with _ -> [])) ->
      (try Net_io.call (Net.Close sock) with _ -> ());
      Error (1, "another user's server")
    | sock ->
      let io = Net_io.io sock in
      (* the client's EOF: the end of what the server reads (net/1's
         Shutdown; nothing on a netd older than 2026-12-02) *)
      let write_eof () = try Net_io.call (Net.Shutdown sock) with _ -> () in
      Ok { Ssh_server.read = io.read; write = io.write; write_eof; close = io.close }
    | exception e -> Error (2, Net_io.error e)

(* ssh -X: a display for the session's X programs *)
let x11_display ~user ~proto ~cookie ~single ~opened =
  if user = ipc_user then Error "the user ipc has no programs"
  else if not (!x11 || Sshd_x11.allowed ()) then
    Error ("not allowed (X11Forwarding yes in " ^ Sshd_x11.config ^ ", or sshd -X)")
  else match Sshd_x11.start ~proto ~cookie ~single ~opened with
    | x -> if !verbose then log (user ^ ": X programs on display " ^ List.assoc "DISPLAY" x.Ssh_server.env); Ok x
    | exception e -> Error (Net_io.error e)

(* ssh -R PATH:THEIRS *)
let listen ~user path ~opened =
  if user = ipc_user then Error "the user ipc reaches ipcd only"
  else match Sshd_x11.local_socket path ~opened with
    | s -> Ok s
    | exception e -> Error (Net_io.error e)

(* a user's own keys *)
let own_keys p = try Ssh_keys.authorized (Filename.concat p.home ".ssh/authorized_keys") with _ -> []

let backend = {
  Ssh_server.password = (fun ~user pw ->
      let listed () = List.exists (fun (u, p) -> u = user && same p pw) (passwords ()) in
      user <> ipc_user
      && match person user with
      | Some p -> (match Users.call (Users.Check (user, pw)) with _ -> true | exception _ -> is_first p && listed ())
      | None -> listed ());
  key = (fun ~user pub ->
      if user = ipc_user then List.mem pub (Ipc_disc.peer_keys ())
      else match person user with
        | Some p when not (is_first p) -> List.mem pub (own_keys p)
        | Some p -> List.mem pub (Ssh_keys.authorized keys_file) || List.mem pub (own_keys p)
        | None -> List.mem pub (Ssh_keys.authorized keys_file));
  failed = (fun () -> Thread.delay 1.0);
  start = (fun ~user ~env ~pty ~command ~output ~errors ~exited -> start ~user ~env ~pty ~command ~output ~errors ~exited ());
  subsystem;
  forward;
  x11 = x11_display;
  listen;
  log = (fun m -> if !verbose then log m);
}

let main args =
  let port = ref 22 in
  let rec opts = function
    | "-p" :: p :: rest -> port := int_of_string p; opts rest
    | "-v" :: rest -> verbose := true; opts rest
    | "-X" :: rest -> x11 := true; opts rest
    | "-F" :: rest -> forward_anywhere := true; opts rest
    | [] -> ()
    | _ -> prerr_endline "usage: sshd [-p PORT] [-F] [-X] [-v]"; exit 2 in
  opts args;
  let key = host_key () in
  (* (a machine that exports services: other MyNOS, once trusted) *)
  let exports = Filename.concat Ipc_disc.dir "exports" in
  if passwords () = [] && Ssh_keys.authorized keys_file = [] && Ipc_disc.peer_keys () = []
     && not (Sys.file_exists exports)
     && not (List.exists (fun p -> own_keys p <> []) (users ()))
     && not (users_there () && (try List.exists (fun (u : Users.user) -> u.password) (Users.call Users.List) with _ -> false)) then begin
    prerr_endline ("sshd: nobody may log in: write " ^ passwd_file
                   ^ " (lines \"USER PASSWORD\"), " ^ keys_file ^ " (public keys) or "
                   ^ exports ^ " (services for other MyNOS)");
    exit 1
  end;
  (try Sys.chdir "/home/user" with Sys_error _ -> ());
  let ls = try Net_io.call (Net.Listen !port)
    with e -> prerr_endline ("sshd: port " ^ string_of_int !port ^ ": " ^ Net_io.error e); exit 1 in
  log (Printf.sprintf "listening on port %d, host key %s" !port (Ssh_keys.fingerprint key.pub));
  let accept = Net.connect () in
  while true do
    match Net.call accept (Net.Accept ls) with
    | (sock, addr, rport) ->
      ignore (Thread.create (fun () ->
          let from = Printf.sprintf "%s:%d" addr rport in
          log ("connection from " ^ from);
          let io = Net_io.io sock in
          (* two minutes to log in (OpenSSH's LoginGraceTime), then no limit *)
          let timeout ms = try Net_io.call (Net.Set_timeout (sock, ms)) with _ -> () in
          timeout 120_000;
          (try
             let tr = Ssh_transport.create ~host_seed:key.seed Ssh_transport.Server io in
             Ssh_server.serve ~authenticated:(fun () -> timeout 0) tr backend
           with
           | Ssh_transport.Disconnected m -> log (from ^ ": " ^ m)
           | Ssh_server.Refused m -> log (from ^ ": refused: " ^ m)
           | e -> log (from ^ ": " ^ Printexc.to_string e));
          io.close ()) ())
    | exception e -> log ("accept: " ^ Net_io.error e); Thread.delay 1.0
  done
