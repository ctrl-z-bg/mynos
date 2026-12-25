(* nettools' SSH server on the host, for OpenSSH's client: 127.0.0.1:PORT,
   user test, password "secret" or the key of PUBFILE; "exec" answers
   with the command, a shell echoes in capitals until "q"; forwarding
   (ssh -L, -W) to 127.0.0.1 only. One connection at a time, until
   killed. tests/nettools/interop.sh runs it.
     hostsshd.byte PORT PUBFILE [SFTPHOME] *)

(* no SIGPIPE (MyNOS has no signals): a write to a closed socket fails *)
let () = Sys.set_signal Sys.sigpipe Sys.Signal_ignore

(* close: shut down (it wakes a thread reading); the fd is closed once,
   by who made it *)
let io fd = {
  Ssh_transport.read = (fun () ->
      let b = Bytes.create 16384 in
      match Unix.read fd b 0 16384 with n -> Bytes.sub_string b 0 n | exception _ -> "");
  write = (fun s -> ignore (Unix.write_substring fd s 0 (String.length s)));
  close = (fun () -> try Unix.shutdown fd Unix.SHUTDOWN_ALL with _ -> ());
}

let () =
  let port = int_of_string Sys.argv.(1) in
  (* SFTP's home: a folder of the test's (argv 3) *)
  let home = if Array.length Sys.argv > 3 then Sys.argv.(3) else Sys.getcwd () in
  Sys.chdir home;
  let key = In_channel.with_open_bin Sys.argv.(2) In_channel.input_all in
  let pub = Option.get (Ssh_keys.pub_of_line key) in
  let host = Ssh_keys.generate ~comment:"" in
  let backend = {
    Ssh_server.password = (fun ~user pw -> user = "test" && pw = "secret");
    key = (fun ~user k -> user = "test" && k = pub);
    failed = ignore;
    log = (fun m -> Printf.printf "server: %s\n%!" m);
    (* forwarding: to 127.0.0.1 only, as MyNOS's sshd by default *)
    x11 = (fun ~user:_ ~proto:_ ~cookie:_ ~single:_ ~opened:_ -> Error "none here");
    listen = (fun ~user:_ _ ~opened:_ -> Error "no");
    forward = (fun ~user:_ ~host ~port ->
        if not (Ssh_server.local host) then Error (1, "this machine only")
        else
          let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
          match Unix.connect fd (Unix.ADDR_INET (Unix.inet_addr_loopback, port)) with
          | () ->
            Ok { Ssh_server.read = (fun () ->
                let b = Bytes.create 16384 in
                match Unix.read fd b 0 16384 with n -> Bytes.sub_string b 0 n | exception _ -> "");
                 write = (fun s -> ignore (Unix.write_substring fd s 0 (String.length s)));
                 write_eof = (fun () -> try Unix.shutdown fd Unix.SHUTDOWN_SEND with _ -> ());
                 close = (fun () -> try Unix.shutdown fd Unix.SHUTDOWN_ALL with _ -> ()) }
          | exception e -> Unix.close fd; Error (2, Printexc.to_string e));
    subsystem = (fun ~user:_ name ~output ~exited ->
        if name <> "sftp" then None
        else match Sys.getenv_opt "OPENSSH_SFTP" with
          | Some prog ->
            (* OpenSSH's own sftp-server, in [home]: for MyNOS's scp *)
            let in_r, in_w = Unix.pipe () and out_r, out_w = Unix.pipe () in
            let pid = Unix.create_process prog [| prog |] in_r out_w Unix.stderr in
            Unix.close in_r; Unix.close out_w;
            ignore (Thread.create (fun () ->
                let b = Bytes.create 32768 in
                let rec go () = match Unix.read out_r b 0 32768 with
                  | 0 -> () | n -> output (Bytes.sub_string b 0 n); go () | exception _ -> () in
                go ();
                let code = match Unix.waitpid [] pid with _, Unix.WEXITED c -> c | _ -> 255 in
                Unix.close out_r; exited code) ());
            Some (Ssh_server.threaded
                    ~input:(fun d -> ignore (Unix.write_substring in_w d 0 (String.length d)))
                    ~input_eof:(fun () -> Unix.close in_w)
                    ~stop:(fun () -> try Unix.kill pid Sys.sigterm with _ -> ()))
          | None ->
            let input, stop = Sftp.server ~home ~log:print_endline ~reply:output in
            Some (Ssh_server.threaded ~input ~input_eof:(fun () -> stop (); exited 0) ~stop));
    start = (fun ~user:_ ~env:_ ~pty ~command ~output ~errors:_ ~exited ->
        match command with
        | Some "big" ->
          (* a megabyte: with RekeyLimit, OpenSSH rekeys in the middle *)
          ignore (Thread.create (fun () ->
              for i = 0 to 1023 do output (Printf.sprintf "%1023d\n" i) done; exited 0) ());
          { input = ignore; input_eof = ignore; resize = (fun _ _ -> ()); stop = ignore }
        | Some c ->
          ignore (Thread.create (fun () -> output ("ran: " ^ c ^ "\n"); exited 7) ());
          { input = ignore; input_eof = ignore; resize = (fun _ _ -> ()); stop = ignore }
        | None ->
          let q = Queue.create () and m = Mutex.create () and cv = Condition.create () in
          let push e = Mutex.lock m; Queue.push e q; Condition.signal cv; Mutex.unlock m in
          let rec work () =
            Mutex.lock m;
            while Queue.is_empty q do Condition.wait cv m done;
            let e = Queue.pop q in
            Mutex.unlock m;
            match e with
            | `Out s -> output s; work ()
            | `In d when String.contains d 'q' -> output "bye\r\n"; exited 0
            | `In d -> output (String.uppercase_ascii d); work ()
            | `End -> exited 0 in
          ignore (Thread.create work ());
          push (`Out (match pty with
              | Some (t, c, r) -> Printf.sprintf "pty %s %dx%d\r\n" t c r | None -> "no pty\r\n"));
          { input = (fun d -> push (`In d)); input_eof = (fun () -> push `End);
            resize = (fun c r -> push (`Out (Printf.sprintf "now %dx%d\r\n" c r))); stop = ignore });
  } in
  let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt s Unix.SO_REUSEADDR true;
  Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
  Unix.listen s 4;
  Printf.printf "listening on %d, host key %s\n%!" port (Ssh_keys.fingerprint host.pub);
  while true do
    let fd, _ = Unix.accept s in
    (try
       let tr = Ssh_transport.create ~host_seed:host.seed Ssh_transport.Server (io fd) in
       Ssh_server.serve tr backend
     with e -> Printf.printf "server: ends: %s\n%!" (Printexc.to_string e));
    (try Unix.close fd with _ -> ())
  done
