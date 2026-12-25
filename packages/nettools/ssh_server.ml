(* A connection to the SSH server, after the transport: the user's
   authentication (RFC 4252: "password", "publickey" with ssh-ed25519),
   the session channels (RFC 4254: pty-req, shell, exec, window-change,
   exit-status), local port forwarding (direct-tcpip: OpenSSH's
   ssh -L and -W) and X11's (x11-req, ssh -X: the channels are opened
   from here, one for each X program of the session), and of a local
   socket the other way (ssh -R PATH:PATH). What a session runs, and where a forwarded channel
   may go, is the backend's: in MyNOS sh and netd (sshd.ml), in the
   host's test something else. *)

open Ssh_wire
module C = Ssh_chan

type session = {
  input : string -> unit;                 (* the client's bytes *)
  input_eof : unit -> unit;
  resize : int -> int -> unit;            (* columns, rows *)
  stop : unit -> unit;                    (* the client went away *)
}

(* a forwarded channel's other end: a TCP connection the backend made *)
type forwarded = {
  read : unit -> string;                  (* some bytes; "" at the end *)
  write : string -> unit;
  write_eof : unit -> unit;               (* the client's EOF (a half close, if there is one) *)
  close : unit -> unit;
}

(* a session's display for X programs: what its environment gets, and
   its end (the programs connected stay) *)
type x11 = { env : (string * string) list; stop : unit -> unit }

(* where a forwarded channel may go without asking: this machine *)
let local host = host = "127.0.0.1" || host = "localhost" || host = "::1"

type backend = {
  password : user:string -> string -> bool;
  key : user:string -> string -> bool;    (* an Ed25519 public key *)
  failed : unit -> unit;                  (* after a wrong password: a pause *)
  start : user:string -> env:(string * string) list -> pty:(string * int * int) option -> command:string option ->
    output:(string -> unit) -> errors:(string -> unit) -> exited:(int -> unit) -> session;
  subsystem : user:string -> string -> output:(string -> unit) -> exited:(int -> unit) ->
    session option;                       (* None: no such subsystem *)
  forward : user:string -> host:string -> port:int -> (forwarded, int * string) result;
                                          (* Error: RFC 4254's reason code and why *)
  x11 : user:string -> proto:string -> cookie:string -> single:bool ->
    opened:(forwarded -> unit) -> (x11, string) result;
                                          (* a display: [opened], each program's connection *)
  listen : user:string -> string -> opened:(forwarded -> unit) -> (x11, string) result;
                                          (* ssh -R's: a local socket of that path here; what the
                                             sessions' environment gets by it, and its end *)
  log : string -> unit;
}

exception Refused of string

(* a session whose input is handled by a thread of its own: what it
   writes may wait for the client's window, and the connection's reader,
   which must stay free to read the window's adjusts, only queues *)
let threaded ~(input : string -> unit) ~(input_eof : unit -> unit) ~(stop : unit -> unit) =
  let q = Queue.create () and m = Mutex.create () and c = Condition.create () in
  let push e = Mutex.lock m; Queue.push e q; Condition.signal c; Mutex.unlock m in
  let rec work () =
    Mutex.lock m;
    while Queue.is_empty q do Condition.wait c m done;
    let e = Queue.pop q in
    Mutex.unlock m;
    match e with
    | `In d -> (try input d with _ -> ()); work ()
    | `Eof -> input_eof ()
    | `Stop -> () in
  ignore (Thread.create work ());
  { input = (fun d -> push (`In d)); input_eof = (fun () -> push `Eof);
    resize = (fun _ _ -> ()); stop = (fun () -> push `Stop; stop ()) }

let auth tr b =
  let send = Ssh_transport.send tr in
  let methods = byte C.userauth_failure ^ names [ "publickey"; "password" ] ^ bool false in
  let p = Ssh_transport.recv tr in
  (match Ssh_transport.msg_type p with
   | 5 when get_str (reader ~pos:1 p) = "ssh-userauth" ->
     send (byte Ssh_transport.service_accept ^ str "ssh-userauth")
   | _ -> raise (Refused "expected the ssh-userauth service"));
  let tries = ref 0 in
  let rec loop () =
    let p = Ssh_transport.recv tr in
    if Ssh_transport.msg_type p <> C.userauth_request then raise (Refused "expected authentication");
    let r = reader ~pos:1 p in
    let user = get_str r in
    let service = get_str r in
    let meth = get_str r in
    let fail_once () =
      incr tries;
      if !tries >= 6 then raise (Refused ("too many tries for " ^ user));
      send methods; loop () in
    match meth with
    | "password" ->
      let _change = get_bool r in
      let pw = get_str r in
      if service = "ssh-connection" && b.password ~user pw then begin
        b.log (Printf.sprintf "%s: password accepted" user); send (byte C.userauth_success); user
      end else begin
        b.log (Printf.sprintf "%s: wrong password" user); b.failed (); fail_once ()
      end
    | "publickey" ->
      let has_sig = get_bool r in
      let alg = get_str r in
      let blob = get_str r in
      (match alg = Ssh_keys.alg, Ssh_keys.pub_of_blob blob with
       | true, Some pub when b.key ~user pub ->
         if not has_sig then begin
           send (byte C.userauth_pk_ok ^ str alg ^ str blob); loop ()
         end else begin
           let signed = str (Ssh_transport.session_id tr) ^ byte C.userauth_request ^ str user
                        ^ str service ^ str "publickey" ^ bool true ^ str alg ^ str blob in
           let sr = reader (get_str r) in
           let sig_alg = get_str sr in
           let signature = get_str sr in
           if service = "ssh-connection" && sig_alg = Ssh_keys.alg
              && Curve25519.verify ~pub signed signature then begin
             b.log (Printf.sprintf "%s: key %s accepted" user (Ssh_keys.fingerprint pub));
             send (byte C.userauth_success); user
           end else fail_once ()
         end
       | _ -> if has_sig then fail_once () else (send methods; loop ()))
    | _ -> send methods; loop () in
  loop ()

type chan = {
  ch : C.t;
  mutable pty : (string * int * int) option;
  mutable session : session option;
  mutable x11 : x11 option;
}

let rec serve ?(authenticated = ignore) tr b =
  Fun.protect ~finally:(fun () -> Ssh_transport.shutdown tr) (fun () -> serve_ ~authenticated tr b)

and serve_ ~authenticated tr b =
  let user = auth tr b in
  authenticated ();
  let chans : (int, chan) Hashtbl.t = Hashtbl.create 4 in
  let lock = Mutex.create () in
  let find n = Mutex.lock lock; let c = Hashtbl.find_opt chans n in Mutex.unlock lock; c in
  let next = ref 0 in
  let number () = Mutex.lock lock; let n = !next in incr next; Mutex.unlock lock; n in
  let send = Ssh_transport.send tr in
  let finish () =
    Mutex.lock lock;
    let all = Hashtbl.fold (fun _ c acc -> c :: acc) chans [] in
    Mutex.unlock lock;
    List.iter (fun c ->
        C.gone c.ch;
        Option.iter (fun (x : x11) -> x.stop ()) c.x11;
        Option.iter (fun (s : session) -> s.stop ()) c.session) all in
  (* a forwarded channel, once both sides have it: what [f] reads to the
     client, until either ends (a thread's) *)
  let pump ch f =
    let rec go () =
      match f.read () with
      | "" -> ()
      | d -> if C.send_data ch d then go () in
    (try go () with _ -> ());
    (try C.send_eof ch with _ -> ());
    C.send_close ch in
  let joined n ch f =
    let s = threaded ~input:f.write ~input_eof:f.write_eof ~stop:f.close in
    Mutex.lock lock; Hashtbl.replace chans n { ch; pty = None; session = Some s; x11 = None };
    Mutex.unlock lock in
  (* the channels this side opened, that the client has not answered *)
  let opening : (int, C.t * forwarded) Hashtbl.t = Hashtbl.create 4 in
  let answered n =
    Mutex.lock lock;
    let c = Hashtbl.find_opt opening n in
    Hashtbl.remove opening n;
    Mutex.unlock lock; c in
  let open_channel kind about f =
    let n = number () in
    Mutex.lock lock; Hashtbl.replace opening n (C.create tr n, f); Mutex.unlock lock;
    try send (byte C.channel_open ^ str kind ^ u32 n ^ u32 C.our_window ^ u32 C.our_max ^ about)
    with _ -> Option.iter (fun (_, f) -> f.close ()) (answered n) in
  let open_x11 = open_channel "x11" (str "127.0.0.1" ^ u32 0) in
  (* ssh -R's sockets, by the path asked for *)
  let sockets : (string, x11) Hashtbl.t = Hashtbl.create 2 in
  let close_socket path =
    Mutex.lock lock;
    let s = Hashtbl.find_opt sockets path in
    Hashtbl.remove sockets path;
    Mutex.unlock lock;
    Option.iter (fun (s : x11) -> s.stop ()) s;
    s <> None in
  let reply want ok n = if want then send (byte (if ok then C.success else C.failure) ^ u32 n) in
  let start c ~command want =
    if c.session <> None then reply want false c.ch.peer else begin
      let ch = c.ch in
      let exited code =
        (try
           send (byte C.request ^ u32 ch.peer ^ str "exit-status" ^ bool false ^ u32 code);
           C.send_eof ch
         with _ -> ());
        C.send_close ch in
      match b.start ~user ~env:((match c.x11 with Some x -> x.env | None -> [])
                              @ Hashtbl.fold (fun _ (s : x11) l -> s.env @ l) sockets []) ~pty:c.pty ~command
              ~output:(fun s -> ignore (C.send_data ch s))
              ~errors:(fun s -> ignore (C.send_data ~stderr:true ch s)) ~exited with
      | s -> c.session <- Some s; reply want true ch.peer
      | exception e -> b.log ("cannot start: " ^ Printexc.to_string e); reply want false ch.peer
    end in
  let rec loop () =
    let p = Ssh_transport.recv tr in
    let r = reader ~pos:1 p in
    (match Ssh_transport.msg_type p with
     | 90 ->
       let kind = get_str r in
       let peer = get_u32 r in
       let window = get_u32 r in
       let max = get_u32 r in
       if kind = "session" then begin
         let n = number () in
         let ch = C.create tr n in
         C.set_peer ch ~peer ~window ~max;
         Mutex.lock lock; Hashtbl.replace chans n { ch; pty = None; session = None; x11 = None }; Mutex.unlock lock;
         send (byte C.open_confirmation ^ u32 peer ^ u32 n ^ u32 C.our_window ^ u32 C.our_max)
       end else if kind = "direct-tcpip" then begin
         let host = get_str r in
         let port = get_u32 r in
         let n = number () in
         let ch = C.create tr n in
         (* the connection is made by a thread: this one reads the
            client's packets, the window's adjusts among them *)
         ignore (Thread.create (fun () ->
             match (try b.forward ~user ~host ~port
                    with e -> Error (2, Printexc.to_string e)) with
             | Error (code, why) ->
               b.log (Printf.sprintf "%s: forwarding to %s:%d refused: %s" user host port why);
               (try send (byte C.open_failure ^ u32 peer ^ u32 code ^ str why ^ str "") with _ -> ())
             | Ok f ->
               b.log (Printf.sprintf "%s: forwarding to %s:%d" user host port);
               joined n ch f;
               (* confirmed before any byte of the connection's goes out:
                  the channel has no window until set_peer *)
               (try send (byte C.open_confirmation ^ u32 peer ^ u32 n ^ u32 C.our_window ^ u32 C.our_max)
                with _ -> ());
               C.set_peer ch ~peer ~window ~max;
               pump ch f) ())
       end else
         send (byte C.open_failure ^ u32 peer ^ u32 3 ^ str ("no " ^ kind ^ " channels") ^ str "")
     | 91 ->
       let n = get_u32 r in
       let peer = get_u32 r in
       let window = get_u32 r in
       let max = get_u32 r in
       Option.iter (fun (ch, f) ->
           joined n ch f;
           C.set_peer ch ~peer ~window ~max;
           ignore (Thread.create (fun () -> pump ch f) ())) (answered n)
     | 92 -> Option.iter (fun (_, f) -> f.close ()) (answered (get_u32 r))
     | 98 ->
       let n = get_u32 r in
       let kind = get_str r in
       let want = get_bool r in
       (match find n with
        | None -> ()
        | Some c ->
          match kind with
          | "pty-req" ->
            let term = get_str r in
            let cols = get_u32 r in
            let rows = get_u32 r in
            c.pty <- Some (term, (if cols > 0 then cols else 80), (if rows > 0 then rows else 24));
            reply want true c.ch.peer
          | "x11-req" ->
            let single = get_bool r in
            let proto = get_str r in
            let cookie = get_str r in
            (match if c.x11 <> None || c.session <> None then Error "asked twice, or too late"
               else b.x11 ~user ~proto ~cookie ~single ~opened:open_x11 with
             | Ok x -> c.x11 <- Some x; reply want true c.ch.peer
             | Error why -> b.log (user ^ ": no X11 forwarding: " ^ why); reply want false c.ch.peer)
          | "shell" -> start c ~command:None want
          | "exec" -> start c ~command:(Some (get_str r)) want
          | "subsystem" ->
            let sub = get_str r in
            let ch = c.ch in
            let exited code =
              (try
                 send (byte C.request ^ u32 ch.peer ^ str "exit-status" ^ bool false ^ u32 code);
                 C.send_eof ch
               with _ -> ());
              C.send_close ch in
            (match if c.session <> None then None
               else b.subsystem ~user sub ~output:(fun s -> ignore (C.send_data ch s)) ~exited with
             | Some s -> c.session <- Some s; reply want true ch.peer
             | None -> b.log ("no subsystem " ^ sub); reply want false ch.peer
             | exception e -> b.log ("subsystem " ^ sub ^ ": " ^ Printexc.to_string e);
               reply want false ch.peer)
          | "window-change" ->
            let cols = get_u32 r in
            let rows = get_u32 r in
            Option.iter (fun s -> s.resize cols rows) c.session
          | _ -> reply want false c.ch.peer)
     | 94 ->
       let n = get_u32 r in
       let d = get_str r in
       Option.iter (fun c ->
           C.received c.ch (String.length d);
           Option.iter (fun s -> s.input d) c.session) (find n)
     | 96 -> Option.iter (fun c -> Option.iter (fun s -> s.input_eof ()) c.session) (find (get_u32 r))
     | 97 ->
       let n = get_u32 r in
       Option.iter (fun c ->
           C.send_close c.ch; C.gone c.ch;
           Option.iter (fun (x : x11) -> x.stop ()) c.x11;
           Option.iter (fun (s : session) -> s.stop ()) c.session;
           Mutex.lock lock; Hashtbl.remove chans n; Mutex.unlock lock) (find n)
     | 93 ->
       let n = get_u32 r in
       let k = get_u32 r in
       Option.iter (fun c -> C.adjust c.ch k) (find n)
     | 80 ->
       let name = get_str r in
       let want = get_bool r in
       let ok = match name with
         | "streamlocal-forward@openssh.com" ->
           let path = get_str r in
           (match if Hashtbl.mem sockets path then Error "asked twice"
              else b.listen ~user path
                  ~opened:(open_channel "forwarded-streamlocal@openssh.com" (str path ^ str "")) with
            | Ok s ->
              b.log (user ^ ": listening for " ^ path);
              Mutex.lock lock; Hashtbl.replace sockets path s; Mutex.unlock lock; true
            | Error why -> b.log (Printf.sprintf "%s: not listening for %s: %s" user path why); false)
         | "cancel-streamlocal-forward@openssh.com" -> close_socket (get_str r)
         | _ -> false in
       if want then send (byte (if ok then C.request_success else C.request_failure))
     | _ -> ());
    loop () in
  let finish () =
    finish ();
    List.iter (fun p -> ignore (close_socket p)) (List.of_seq (Hashtbl.to_seq_keys sockets));
    Mutex.lock lock;
    let waiting = Hashtbl.fold (fun _ (_, f) l -> f :: l) opening [] in
    Hashtbl.reset opening;
    Mutex.unlock lock;
    List.iter (fun f -> f.close ()) waiting in
  Fun.protect ~finally:finish loop
