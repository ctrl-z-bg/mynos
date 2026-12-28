(* sshfs: another machine's files at /net/NAME (mynos-ewyy.3, mynos-rvp5;
   doc/decisions/filesystem.md, step 3), over SSH's SFTP as scp does: any
   OpenSSH server, or another MyNOS's sshd.

     sshfs [-P PORT] [-i KEYFILE] [USER@]HOST:[PATH] NAME
                        log in (keys, then the password), and serve the
                        remote PATH (the user's home if none) as the file
                        service sshfs-NAME, mounted at /net/NAME, while it
                        runs (put it in the background with &)
     sshfs -u NAME      unmount /net/NAME and end its sshfs

   Each fs/1 request becomes SFTP's: open and close, read and write at the
   position kept here (a seek moves it; from the end, the file's size
   asked), the folder's names and sizes, remove, mkdir, rmdir, rename. The
   remote machine's space is not known (0 and 0). When the connection
   ends, the mount goes with it. *)

let die m = prerr_endline ("sshfs: " ^ m); exit 1

type file = { h : string; mutable pos : int; append : bool }

(* SFTP's errors as fs/1's *)
let fs_error code =
  if code = Sftp.no_such_file then Fs.not_found
  else if code = Sftp.permission_denied then Fs.denied
  else Fs.invalid

let remove c p = Sftp.check (Sftp.request c Sftp.op_remove (Ssh_wire.str p))
let rmdir c p = Sftp.check (Sftp.request c Sftp.op_rmdir (Ssh_wire.str p))
let rename c a b = Sftp.check (Sftp.request c Sftp.op_rename (Ssh_wire.str a ^ Ssh_wire.str b))

let size_of c h =
  match Sftp.request c Sftp.op_fstat (Ssh_wire.str h) with
  | 105, r -> Option.value ~default:0 (Sftp.get_attrs r).Sftp.size
  | x -> Sftp.check x; 0

let read c f max =
  match Sftp.request c Sftp.op_read (Ssh_wire.str f.h ^ Sftp.u64 f.pos ^ Ssh_wire.u32 (min max Fs.io_max)) with
  | 103, r -> let d = Ssh_wire.get_str r in f.pos <- f.pos + String.length d; d
  | 101, r ->
    let code = Ssh_wire.get_u32 r in
    if code = Sftp.eof then "" else raise (Sftp.Error (code, Ssh_wire.get_str r))
  | x -> Sftp.check x; ""

let write c f d =
  if f.append then f.pos <- size_of c f.h;
  Sftp.check (Sftp.request c Sftp.op_write (Ssh_wire.str f.h ^ Sftp.u64 f.pos ^ Ssh_wire.str d));
  f.pos <- f.pos + String.length d;
  String.length d

let serve c ~root ~name =
  let service = "sshfs-" ^ name and at = "/net/" ^ name in
  let files = Hashtbl.create 16 and next = ref 3 and m = Mutex.create () in
  let path p = if p = "" then root else root ^ "/" ^ p in
  let file fd = match Hashtbl.find_opt files fd with Some f -> f | None -> Fs.fail Fs.not_open in
  let gone () =
    (try Mount.call (Mount.Umount at) with _ -> ());
    Mynos.log (Printf.sprintf "sshfs: %s: the connection ended: %s unmounted" service at);
    exit 0 in
  let handle (type a) caller (r : a Fs.request) : a =
    (* a confined caller (an agent's task): what its namespace shows only
       (mynos-ewyy.4) *)
    Fsguard.guard caller ~service r;
    Mutex.protect m (fun () : a ->
        try
          match r with
          | Fs.Open (p, flags) ->
            let wr = flags land Fs.o_write <> 0 in
            (if not wr then match Sftp.stat c (path p) with
               | Some a when Sftp.is_dir a -> Fs.fail Fs.is_dir
               | None when flags land Fs.o_creat = 0 -> Fs.fail Fs.not_found
               | _ -> ());
            let sf = Sftp.f_read
                     lor (if wr then Sftp.f_write else 0)
                     lor (if flags land Fs.o_creat <> 0 then Sftp.f_creat else 0)
                     lor (if flags land Fs.o_trunc <> 0 then Sftp.f_trunc else 0)
                     lor (if flags land Fs.o_excl <> 0 then Sftp.f_excl else 0)
                     lor (if flags land Fs.o_append <> 0 then Sftp.f_append else 0) in
            let h = Sftp.open_ c (path p) sf in
            let fd = !next in
            incr next;
            Hashtbl.replace files fd { h; pos = 0; append = flags land Fs.o_append <> 0 };
            fd
          | Fs.Close fd -> let f = file fd in Hashtbl.remove files fd; Sftp.close c f.h
          | Fs.Read (fd, max) -> read c (file fd) max
          | Fs.Write (fd, d) -> write c (file fd) d
          | Fs.Seek (fd, off, whence) ->
            let f = file fd in
            let p = match whence with
              | 0 -> off | 1 -> f.pos + off | 2 -> size_of c f.h + off
              | _ -> Fs.fail Fs.invalid in
            if p < 0 then Fs.fail Fs.invalid;
            f.pos <- p; p
          | Fs.List p ->
            List.map (fun (n, a) ->
                n, if Sftp.is_dir a then -1 else Option.value ~default:0 a.Sftp.size)
              (Sftp.readdir c (path p))
          | Fs.Remove p -> remove c (path p)
          | Fs.Mkdir p -> Sftp.mkdir c (path p)
          | Fs.Rmdir p -> rmdir c (path p)
          | Fs.Rename (a, b) -> rename c (path a) (path b)
          | Fs.Space -> (0, 0)
          | Fs.Truncate (fd, n) ->        (* fsetstat, the size alone (flag 1) *)
            Sftp.check (Sftp.request c Sftp.op_fsetstat
                          (Ssh_wire.str (file fd).h ^ Ssh_wire.u32 1 ^ Sftp.u64 n))
          | Fs.Ready fd -> ignore (file fd); Fs.can_read + Fs.can_write
          | Fs.Wait _ | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
          | Fs.Lend _ | Fs.Lent _ | Fs.Stat _ | Fs.Fstat _ | Fs.Set _ | Fs.Link _ | Fs.Symlink _ | Fs.Readlink _
    | Fs.Finish | Fs.Access _ -> Fs.fail Fs.invalid
        with
        | Sftp.Error (code, msg) ->
          if msg = "the server closed the SFTP session" then gone ();
          Fs.fail (fs_error code)) in
  (* mounted once the name is registered *)
  ignore (Thread.create (fun () ->
      let rec wait n =
        match Mynos.lookup service with
        | _ -> true
        | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; wait (n - 1)
        | exception Mynos.Error _ -> false in
      if wait 200 then
        match Mount.call (Mount.Mount (at, service, false)) with
        | () -> Printf.printf "sshfs: %s at %s\n%!" root at
        | exception e -> prerr_endline ("sshfs: not mounted: " ^ Printexc.to_string e)) ());
  Fs.serve service { Fs.handle }

(* sshfs -u NAME: unmounted, and its sshfs ended (the process that
   registered sshfs-NAME) *)
let stop name =
  (try Mount.call (Mount.Umount ("/net/" ^ name)) with
   | Ipc.Remote_error (_, m) -> prerr_endline ("sshfs: /net/" ^ name ^ ": " ^ m)
   | _ -> ());
  match List.find_opt (fun (n, _, _) -> n = "sshfs-" ^ name) (Registry.call Registry.List) with
  | Some (_, _, owner) -> (try Mynos.kill owner with _ -> ())
  | None -> ()

let main args =
  Ssh_main.prog := "sshfs";
  let port = ref 22 and keys = ref [] in
  let rec opts = function
    | "-P" :: p :: rest -> port := (try int_of_string p with _ -> die "bad port"); opts rest
    | "-i" :: f :: rest -> keys := f :: !keys; opts rest
    | l -> l in
  match opts args with
  | [ "-u"; name ] -> stop name
  | [ remote; name ] when not (String.contains name '/') && name <> "" ->
    let dest, rpath = match Scp_main.remote remote with
      | Some (d, p) -> d, p
      | None -> die "the remote: [USER@]HOST:[PATH]" in
    let user, host = Ssh_main.split_dest dest in
    (try
       let tr, _io = Ssh_main.login ~host ~port:!port ~user ~key_files:(List.rev !keys) in
       let c = Scp_main.sftp tr in
       let root = Sftp.realpath c (if rpath = "" then "." else rpath) in
       (match Sftp.stat c root with
        | Some a when Sftp.is_dir a -> ()
        | _ -> die (root ^ ": not a folder there"));
       serve c ~root ~name
     with
     | Ssh_transport.Disconnected m | Ssh_client.Failed m | Sftp.Error (_, m) -> die m)
  | _ ->
    prerr_endline "usage: sshfs [-P PORT] [-i KEYFILE] [USER@]HOST:[PATH] NAME\n\
                  \       sshfs -u NAME";
    exit 2
