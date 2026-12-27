(* nettools: the commands of the package, in one program, as utils does
   (packages/utils): pkg installs it as /usr/local/bin/nettools.byte and each
   command as a script of one line, "#!/usr/local/bin/nettools.byte", that sh
   runs as "nettools.byte /usr/local/bin/ssh ARGS": the command is the
   script's name. "nettools ssh ARGS" runs one too. *)

(* SFTP on its input and output, for sshd's sessions: a process of the user
   who logged in, whose files alone it can reach (sshd.ml) *)
let sftp_server _ =
  let out = Mutex.create () in
  let reply s = Mutex.protect out (fun () ->
      let n = String.length s in
      let rec go i = if i < n then go (i + Unix.write_substring Unix.stdout s i (n - i)) in go 0) in
  let input, stop = Sftp.server ~home:(Users.home ()) ~log:ignore ~reply in
  let b = Bytes.create 32768 in
  let rec go () = match Unix.read Unix.stdin b 0 (Bytes.length b) with
    | 0 -> stop ()
    | n -> input (Bytes.sub_string b 0 n); go () in
  go ()

let commands : (string * (string list -> unit)) list = [
  "sftp-server", sftp_server;
  "ssh", Ssh_main.main; "scp", Scp_main.main; "sshfs", Sshfs_main.main; "sshd", Sshd.main;
  "xbridge", Xbridge.main;
  "ssh-keygen", Keygen.main;
  "nc", Netutils.nc; "dig", Netutils.dig; "sntp", Netutils.sntp;
  "whois", Netutils.whois; "portscan", Netutils.portscan;
  "ipcd", Ipcd.main; "ipc", Ipc_main.main; "wg", Wg_main.main; "net", Net_main.main;
]

let () =
  let run cmd rest =
    match List.assoc_opt cmd commands with
    | Some main ->
      (* named after the command (sshd, ipcd), not nettools, in ps and the
         System window (the main thread's name is the process's: mynos-32ji) *)
      (try Thread_info.set_name cmd with _ -> ());
      main rest; exit 0
    | None -> prerr_endline ("nettools: no command " ^ cmd); exit 2 in
  match List.tl (Array.to_list Sys.argv) with
  | script :: rest when String.contains script '/'
                        && List.mem_assoc (Filename.basename script) commands ->
    run (Filename.basename script) rest
  | cmd :: rest -> run cmd rest
  | [] -> print_endline ("nettools: " ^ String.concat " " (List.map fst commands)); exit 2
