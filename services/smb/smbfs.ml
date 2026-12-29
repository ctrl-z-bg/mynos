(* smbfs: a share of an SMB server (a NAS, a Windows or Samba machine) at
   /net/NAME (mynos-iydl.5; doc/decisions/filesystem.md, as sshfs): a file
   service of its own, smbfs-NAME, mounted while it runs. SMB2, or SMB1
   when the server offers nothing newer (smbconnect.ml).

     smbfs [-U USER] [-W DOMAIN] //HOST[:PORT]/SHARE NAME
                        log in and serve the share at /net/NAME (in the
                        background with &); without -U, the login kept
                        for HOST in /etc/secrets/smb/HOST, else anonymous
     smbfs -l [-U USER] [-W DOMAIN] HOST[:PORT]
                        the server's shares: a line "dialect ..." then one
                        a share, "NAME<TAB>KIND<TAB>COMMENT" (disk,
                        printer, ipc; hidden ones left out)
     smbfs -u NAME      unmount /net/NAME and end its smbfs

   The password: MYNOS_SMB_PASSWORD in the environment (Files gives it
   so), the file's second line, else asked on the terminal. HOST is a
   name netd resolves or an address (Files gives the address it found). *)

open Smb_client

let die m = prerr_endline ("smbfs: " ^ m); exit 1

let transport = Smb_net.transport

let secrets host = Filename.concat "/etc/secrets/smb" host

(* the login kept for HOST: its user, its password *)
let kept host =
  match In_channel.with_open_bin (secrets host) In_channel.input_all with
  | exception Sys_error _ -> None
  | s -> (match String.split_on_char '\n' s with
      | u :: p :: _ when u <> "" -> Some (u, p)
      | _ -> None)

(* the password asked on the terminal, not shown *)
let ask user host =
  Printf.printf "%s's password on %s: %!" user host;
  let restore = try
      let t = Unix.tcgetattr Unix.stdin in
      Unix.tcsetattr Unix.stdin Unix.TCSANOW { t with Unix.c_echo = false };
      (fun () -> Unix.tcsetattr Unix.stdin Unix.TCSANOW t)
    with _ -> (fun () -> ()) in
  let p = try input_line stdin with End_of_file -> "" in
  restore ();
  print_newline ();
  p

let creds ~user ~domain host =
  match user with
  | Some u ->
    let p = match Sys.getenv_opt "MYNOS_SMB_PASSWORD" with
      | Some p -> p
      | None -> (match kept host with Some (ku, kp) when ku = u -> kp | _ -> ask u host) in
    { Ntlm.user = u; domain; password = p }
  | None ->
    match kept host with
    | Some (u, p) -> { Ntlm.user = u; domain; password = Option.value ~default:p (Sys.getenv_opt "MYNOS_SMB_PASSWORD") }
    | None -> Ntlm.anonymous

(* HOST, or HOST:PORT (a server on another port than 445) *)
let split_port h =
  match String.rindex_opt h ':' with
  | Some i when i > 0 -> (match int_of_string_opt (String.sub h (i + 1) (String.length h - i - 1)) with
      | Some p when p > 0 && p < 65536 -> (String.sub h 0 i, p)
      | _ -> (h, 445))
  | _ -> (h, 445)

let session host cr =
  let host, port = split_port host in
  try Smbconnect.login ~connect:(fun () -> transport host port) ~server:host cr with
  | Error (s, what) -> die (what ^ ": " ^ status_name s)
  | Closed -> die (host ^ ": the connection ended")
  | Ipc.Remote_error (_, m) -> die (host ^ ": " ^ m)

let fs_error = function
  | 0xC000000Fl | 0xC0000034l | 0xC000003Al | 0xC00000CCl -> Fs.not_found
  | 0xC0000022l | 0xC0000043l -> Fs.denied
  | 0xC0000035l -> Fs.exists
  | 0xC00000BAl -> Fs.is_dir
  | 0xC0000103l -> Fs.not_dir
  | 0xC0000101l -> Fs.not_empty
  | 0xC000007Fl -> Fs.no_space
  | 0xC00000A2l -> Fs.read_only
  | _ -> Fs.io

type opened = { f : file; mutable pos : int; append : bool }

let serve (s : session) (t : tree) ~name ~label =
  let service = "smbfs-" ^ name and at = "/net/" ^ name in
  let files = Hashtbl.create 16 and next = ref 3 and m = Mutex.create () in
  let file fd = match Hashtbl.find_opt files fd with Some f -> f | None -> Fs.fail Fs.not_open in
  let gone () =
    (try Mount.call (Mount.Umount at) with _ -> ());
    Mynos.log (Printf.sprintf "smbfs: %s: the connection ended: %s unmounted" label at);
    exit 0 in
  let handle (type a) caller (r : a Fs.request) : a =
    Fsguard.guard caller ~service r;
    Mutex.protect m (fun () : a ->
        try
          match r with
          | Fs.Open (p, flags) ->
            let wr = flags land Fs.o_write <> 0 and cr = flags land Fs.o_creat <> 0 in
            let tr = flags land Fs.o_trunc <> 0 and ex = flags land Fs.o_excl <> 0 in
            if not wr then begin
              match t.stat p with
              | Some e when e.dir -> Fs.fail Fs.is_dir
              | None when not cr -> Fs.fail Fs.not_found
              | _ -> ()
            end;
            let disp =
              if cr && ex then Create else if cr && tr then Create_or_truncate
              else if cr then Open_or_create else if tr then Truncate else Open in
            let acc = if wr then (if flags land Fs.o_noread <> 0 then Write else Read_write) else Read in
            let f = t.open_ p acc disp in
            let fd = !next in
            incr next;
            Hashtbl.replace files fd { f; pos = 0; append = flags land Fs.o_append <> 0 };
            fd
          | Fs.Close fd -> let o = file fd in Hashtbl.remove files fd; t.close o.f
          | Fs.Read (fd, max) ->
            let o = file fd in
            let d = t.read o.f o.pos (min max Fs.io_max) in
            o.pos <- o.pos + String.length d; d
          | Fs.Write (fd, d) ->
            let o = file fd in
            if o.append then o.pos <- t.size o.f;
            let len = String.length d in
            let rec put k = if k < len then put (k + t.write o.f (o.pos + k) (String.sub d k (len - k))) in
            put 0;
            o.pos <- o.pos + len; len
          | Fs.Seek (fd, off, whence) ->
            let o = file fd in
            let p = match whence with
              | 0 -> off | 1 -> o.pos + off | 2 -> t.size o.f + off
              | _ -> Fs.fail Fs.invalid in
            if p < 0 then Fs.fail Fs.invalid;
            o.pos <- p; p
          | Fs.List p -> List.map (fun e -> e.name, if e.dir then -1 else e.size) (t.list p)
          | Fs.Remove p -> t.remove p
          | Fs.Mkdir p -> t.mkdir p
          | Fs.Rmdir p -> t.rmdir p
          | Fs.Rename (a, b) -> t.rename a b
          | Fs.Space -> t.space ()
          | Fs.Truncate (fd, n) -> t.truncate (file fd).f n
          | Fs.Ready fd -> ignore (file fd); Fs.can_read + Fs.can_write
          | Fs.Wait _ | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
          | Fs.Lend _ | Fs.Lent _ | Fs.Stat _ | Fs.Fstat _ | Fs.Set _ | Fs.Link _ | Fs.Symlink _ | Fs.Readlink _
          | Fs.Finish | Fs.Access _ -> Fs.fail Fs.invalid
        with
        | Error (st, _) -> Fs.fail (fs_error st)
        | Closed -> gone ()) in
  ignore (Thread.create (fun () ->
      let rec wait n =
        match Mynos.lookup service with
        | _ -> true
        | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; wait (n - 1)
        | exception Mynos.Error _ -> false in
      if wait 200 then
        match Mount.call (Mount.Mount (at, service, false)) with
        | () -> Printf.printf "smbfs: %s (%s%s) at %s\n%!" label s.dialect (if s.guest then ", as a guest" else "") at
        | exception e -> prerr_endline ("smbfs: not mounted: " ^ Printexc.to_string e)) ());
  Fs.serve service { Fs.handle }

let stop name =
  (try Mount.call (Mount.Umount ("/net/" ^ name)) with
   | Ipc.Remote_error (_, m) -> prerr_endline ("smbfs: /net/" ^ name ^ ": " ^ m)
   | _ -> ());
  match List.find_opt (fun (n, _, _) -> n = "smbfs-" ^ name) (Registry.call Registry.List) with
  | Some (_, _, owner) -> (try Mynos.kill owner with _ -> ())
  | None -> ()

let kind_name = function 0 -> "disk" | 1 -> "printer" | 3 -> "ipc" | k -> string_of_int k

let usage () =
  prerr_endline "usage: smbfs [-U USER] [-W DOMAIN] //HOST/SHARE NAME\n\
                \       smbfs -l [-U USER] [-W DOMAIN] HOST\n\
                \       smbfs -u NAME";
  exit 2

let () =
  let user = ref None and domain = ref "" in
  let rec opts = function
    | "-U" :: u :: rest -> user := Some u; opts rest
    | "-W" :: d :: rest -> domain := d; opts rest
    | l -> l in
  match opts (List.tl (Array.to_list Sys.argv)) with
  | [ "-u"; name ] -> stop name
  | "-l" :: rest ->
    (match opts rest with
     | [ host ] ->
       let s = session host (creds ~user:!user ~domain:!domain host) in
       Printf.printf "dialect %s%s\n%!" s.dialect (if s.guest then " guest" else "");
       (match s.shares () with
        | l -> List.iter (fun sh -> if not sh.hidden then Printf.printf "%s\t%s\t%s\n" sh.share (kind_name sh.kind) sh.comment) l
        | exception Error (st, what) -> die (what ^ ": " ^ status_name st)
        | exception Srvsvc.Bad m -> die ("the shares: " ^ m));
       s.logoff ()
     | _ -> usage ())
  | [ unc; name ] when String.length unc > 2 && String.sub unc 0 2 = "//"
                      && name <> "" && not (String.contains name '/') ->
    let rest = String.sub unc 2 (String.length unc - 2) in
    let host, share = match String.index_opt rest '/' with
      | Some i -> String.sub rest 0 i, String.sub rest (i + 1) (String.length rest - i - 1)
      | None -> die "//HOST/SHARE" in
    let share = match String.index_opt share '/' with Some i -> String.sub share 0 i | None -> share in
    if share = "" then die "//HOST/SHARE";
    let s = session host (creds ~user:!user ~domain:!domain host) in
    let t = try s.connect share with Error (st, what) -> die (what ^ ": " ^ status_name st) in
    serve s t ~name ~label:(Printf.sprintf "//%s/%s" host share)
  | _ -> usage ()
