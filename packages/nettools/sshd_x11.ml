(* sshd's side of ssh -X (mynos-1vvg.9, doc/decisions/xserver.md): a
   display of this machine for one session, :10 or the first free after
   it. An X program that connects to it goes over the session's
   connection to the X server of who logged in.

   It listens on /tmp/.X11-unix/X10 (no port of the network's), and does
   not look at what passes: the cookie, in the session's XAUTHORITY, is
   the one the client made up, and the client refuses who does not give
   it (ssh_x11.ml's [first], OpenSSH's the same). *)

let config = "/etc/ssh/sshd_config"

(* OpenSSH's file, of which this one line is read, at each request:
   "X11Forwarding yes". Not there: no *)
let allowed ?(file = config) () =
  match In_channel.with_open_bin file In_channel.input_all with
  | exception Sys_error _ -> false
  | s ->
    let words l = List.filter (( <> ) "")
        (String.split_on_char ' ' (String.map (function '\t' | '=' | '\r' -> ' ' | c -> c) l)) in
    (* (the first that says it, as OpenSSH) *)
    List.find_map (fun l -> match words l with
        | k :: v :: _ when String.lowercase_ascii k = "x11forwarding" -> Some (String.lowercase_ascii v = "yes")
        | _ -> None) (String.split_on_char '\n' s) = Some true

let first_display = 10
let last_display = 99

let unhex s =
  let n = String.length s in
  if n = 0 || n land 1 = 1 || n > 128 then None
  else match String.init (n / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub s (2 * i) 2))) with
    | s -> Some s
    | exception (Failure _ | Invalid_argument _) -> None

let listen () =
  let dir = Filename.dirname (Ssh_x11.socket_of "0") in
  (try Unix.mkdir dir 0o777 with Unix.Unix_error _ -> ());
  let rec go n =
    if n > last_display then failwith "no display free"
    else begin
      let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
      let path = Ssh_x11.socket_of (string_of_int n) in
      match Unix.bind fd (Unix.ADDR_UNIX path); Unix.listen fd 16 with
      | () -> fd, path, string_of_int n
      | exception Unix.Unix_error (Unix.EADDRINUSE, _, _) -> Unix.close fd; go (n + 1)
      | exception e -> Unix.close fd; raise e
    end in
  go first_display

(* an X program's connection, as a forwarded channel's other end *)
let forwarded fd =
  let m = Mutex.create () and closed = ref false in
  let close () =
    Mutex.lock m;
    let was = !closed in
    closed := true;
    Mutex.unlock m;
    if not was then begin
      (* (a thread may be reading: it sees the end first) *)
      (try Unix.shutdown fd Unix.SHUTDOWN_ALL with Unix.Unix_error _ -> ());
      Unix.close fd
    end in
  let b = Bytes.create 32768 in
  let rec read () =
    match Unix.read fd b 0 (Bytes.length b) with
    | n -> Bytes.sub_string b 0 n
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> read ()
    | exception Unix.Unix_error _ -> "" in
  { Ssh_server.read; write = Ssh_x11.write_all fd; close;
    write_eof = (fun () -> try Unix.shutdown fd Unix.SHUTDOWN_SEND with Unix.Unix_error _ -> ()) }

(* what connects to [fd], listening at [path], given to [opened] by a
   thread ([single]: the first only); then its end *)
let serve fd path ~single ~opened =
  let m = Mutex.create () and over = ref false in
  let ended () = Mutex.lock m; let o = !over in Mutex.unlock m; o in
  let rec accept () =
    match Unix.accept ~cloexec:true fd with
    | c, _ when ended () -> Unix.close c
    | c, _ ->
      opened (forwarded c);
      if not single then accept ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> accept () in
  let accepting = Thread.create (fun () ->
      (try accept () with _ -> ());
      Unix.close fd;
      (try Unix.unlink path with Unix.Unix_error _ -> ())) () in
  fun () ->
    Mutex.lock m;
    let was = !over in
    over := true;
    Mutex.unlock m;
    if not was then
      (* a connection of our own wakes the thread that accepts; open
         until it has (MyNOS's accept passes over who has gone already) *)
      ignore (Thread.create (fun () ->
          let c = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
          (try Unix.connect c (Unix.ADDR_UNIX path); Thread.join accepting
           with Unix.Unix_error _ -> ());
          Unix.close c) ())

(* the session's display: its environment, and its end. [opened] is given
   each program that connects ([single]: the first only) *)
let start ~proto ~cookie ~single ~opened =
  match unhex cookie with
  | None -> failwith "its cookie is not one"
  | Some _ when proto <> Ssh_x11.proto -> failwith ("cookies of the kind " ^ proto)
  | Some data ->
    let fd, path, n = listen () in
    let file = Printf.sprintf "/tmp/.sshd-x11-%s-%s" n (Ssh_x11.hex (Ssh_wire.random 4)) in
    (try Ssh_x11.write_cookie file n data with e -> Unix.close fd; raise e);
    let stop = serve fd path ~single ~opened in
    let stop () = (try Sys.remove file with Sys_error _ -> ()); stop () in
    { Ssh_server.env = [ "DISPLAY", ":" ^ n; "XAUTHORITY", file ]; stop }

(* ssh -R PATH:THEIRS: a socket here that leads to one of theirs. One
   called for PulseAudio (pulse in its name) is the way the session's sound
   goes (xbridge): told by PULSE_SERVER, so in a place of its own, for two
   sessions that ask for the same *)
let local_socket path ~opened =
  if Filename.is_relative path || String.contains path '\000' then failwith "not a whole path";
  let name = Filename.basename path in
  let has sub = let n = String.length sub in
    List.exists (fun i -> String.sub name i n = sub) (List.init (max 0 (String.length name - n + 1)) Fun.id) in
  let pulse = has "pulse" || Filename.basename (Filename.dirname path) = "pulse" in
  let at = if pulse then "/tmp/.sshd-pulse-" ^ Ssh_x11.hex (Ssh_wire.random 6) else path in
  let connects () =
    let c = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    let r = match Unix.connect c (Unix.ADDR_UNIX at) with () -> true | exception Unix.Unix_error _ -> false in
    Unix.close c; r in
  let rec bind again =
    let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    match Unix.bind fd (Unix.ADDR_UNIX at); Unix.listen fd 16 with
    | () -> fd
    (* (a socket left by who has ended; never another file) *)
    | exception Unix.Unix_error (Unix.EADDRINUSE, _, _)
      when again && (try (Unix.lstat at).st_kind = Unix.S_SOCK with Unix.Unix_error _ -> false)
           && not (connects ()) ->
      Unix.close fd; Unix.unlink at; bind false
    | exception e -> Unix.close fd; raise e in
  let stop = serve (bind true) at ~single:false ~opened in
  { Ssh_server.env = (if pulse then [ "PULSE_SERVER", "unix:" ^ at ] else []); stop }
