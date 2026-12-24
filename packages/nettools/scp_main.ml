(* scp: files to and from another machine, over SSH's SFTP (as OpenSSH's
   scp has since 9.0: it works with any OpenSSH server, and with MyNOS's
   sshd).

     scp [-P PORT] [-i KEYFILE] [-r] FILE... [USER@]HOST:[PATH]
     scp [-P PORT] [-i KEYFILE] [-r] [USER@]HOST:PATH... LOCALPATH

   A remote PATH is from the user's home directory unless it starts with
   /. -r copies directories, whole. Login as ssh's: keys, then the
   password; the server's key from /etc/secrets/ssh/known_hosts. *)

let die m = prerr_endline ("scp: " ^ m); exit 1

(* "[user@]host:path", the host without a "/" before the ":" *)
let remote arg =
  match String.index_opt arg ':' with
  | Some i when not (String.contains (String.sub arg 0 i) '/') && i > 0 ->
    Some (String.sub arg 0 i, String.sub arg (i + 1) (String.length arg - i - 1))
  | _ -> None

let join dir n =
  if dir = "" || dir = "." then n
  else if dir.[String.length dir - 1] = '/' then dir ^ n else dir ^ "/" ^ n

let base p =
  let p = if String.length p > 1 && p.[String.length p - 1] = '/' then String.sub p 0 (String.length p - 1) else p in
  Filename.basename p

(* the SFTP subsystem of a session, as Sftp's client: the session's output
   gathered by a thread, packets taken from it as they are whole *)
let sftp tr =
  let s = Ssh_client.open_session ~subsystem:"sftp" tr ~pty:None ~command:None in
  let buf = Buffer.create 65536 and m = Mutex.create () and c = Condition.create () in
  let ended = ref false in
  ignore (Thread.create (fun () ->
      (try ignore (Ssh_client.run s
                     ~output:(fun d -> Mutex.lock m; Buffer.add_string buf d; Condition.broadcast c; Mutex.unlock m)
                     ~errors:(fun d -> prerr_string d))
       with _ -> ());
      Mutex.lock m; ended := true; Condition.broadcast c; Mutex.unlock m) ());
  let recv () =
    Mutex.lock m;
    let rec wait () =
      match Sftp.take buf with
      | Some p -> Ok p
      | None when !ended -> Error "the server closed the SFTP session"
      | None -> Condition.wait c m; wait ()
      | exception e -> Error (Printexc.to_string e) in
    let r = wait () in
    Mutex.unlock m;
    match r with Ok p -> p | Error e -> raise (Sftp.Error (Sftp.failure, e)) in
  let c = { Sftp.send = (fun d -> ignore (Ssh_client.send_input s d)); recv; id = 0 } in
  Sftp.start c;
  c

let report name n t0 =
  let dt = Float.max 0.001 (Mynos.uptime () -. t0) in
  Printf.printf "%-40s %10d bytes  %6.0f KB/s\n%!" name n (float n /. 1024. /. dt)

let is_link p = match (Unix.lstat p).Unix.st_kind with k -> k = Unix.S_LNK | exception Unix.Unix_error _ -> false

let rec put c ~recursive local target =
  if Sys.is_directory local then begin
    if not recursive then (prerr_endline ("scp: " ^ local ^ ": a directory (-r)"); false)
    else begin
      (match Sftp.stat c target with
       | Some a when Sftp.is_dir a -> ()
       | Some _ -> raise (Sftp.Error (Sftp.failure, target ^ " is not a directory"))
       | None -> Sftp.mkdir c target);
      let names = Sys.readdir local in
      Array.sort compare names;
      Array.fold_left (fun ok n -> 
          let l = Filename.concat local n in
          (* (a link met inside is not followed: doc/decisions/ext2.md) *)
          if is_link l then (prerr_endline ("scp: " ^ l ^ ": a symbolic link, left out"); ok)
          else put c ~recursive l (join target n) && ok) true names
    end
  end else begin
    let t0 = Mynos.uptime () in
    let n = In_channel.with_open_bin local (fun ic ->
        let b = Bytes.create Sftp.chunk in
        Sftp.upload c target (fun k ->
            let got = input ic b 0 (min k (Bytes.length b)) in
            Bytes.sub_string b 0 got)) in
    report local n t0; true
  end

let rec get c ~recursive src local =
  match Sftp.stat c src with
  | None -> prerr_endline ("scp: " ^ src ^ ": no such file"); false
  | Some a when Sftp.is_dir a ->
    if not recursive then (prerr_endline ("scp: " ^ src ^ ": a directory (-r)"); false)
    else begin
      if not (Sys.file_exists local) then Sys.mkdir local 0o755;
      List.fold_left (fun ok (n, _) -> get c ~recursive (join src n) (Filename.concat local n) && ok)
        true (Sftp.readdir c src)
    end
  | Some _ ->
    let t0 = Mynos.uptime () in
    let n = Out_channel.with_open_bin local (fun oc -> Sftp.download c src (output_string oc)) in
    report local n t0; true

let main args =
  Ssh_main.prog := "scp";
  let port = ref 22 and keys = ref [] and recursive = ref false in
  let rec opts = function
    | "-P" :: p :: rest -> port := (try int_of_string p with _ -> die "bad port"); opts rest
    | "-i" :: f :: rest -> keys := f :: !keys; opts rest
    | "-r" :: rest -> recursive := true; opts rest
    | l -> l in
  let files = opts args in
  if List.length files < 2 then begin
    prerr_endline "usage: scp [-P PORT] [-i KEYFILE] [-r] SOURCE... TARGET\n\
                  \  (one side [USER@]HOST:PATH)";
    exit 2
  end;
  let target = List.nth files (List.length files - 1) in
  let sources = List.filteri (fun i _ -> i < List.length files - 1) files in
  let up = remote target <> None in
  if up && List.exists (fun s -> remote s <> None) sources then die "from one machine to another: not supported";
  if not up && List.exists (fun s -> remote s = None) sources then die "the sources must all be remote, or none";
  let dest = match remote target with
    | Some (d, _) -> d
    | None -> fst (Option.get (remote (List.hd sources))) in
  if List.exists (fun s -> match remote s with Some (d, _) -> d <> dest | None -> false) sources then
    die "the sources must be on one machine";
  let user, host = Ssh_main.split_dest dest in
  let ok =
    try
      let tr, io = Ssh_main.login ~host ~port:!port ~user ~key_files:(List.rev !keys) in
      let c = sftp tr in
      let ok =
        if up then begin
          let path = match remote target with Some (_, p) -> if p = "" then "." else p | None -> "." in
          let into_dir = match Sftp.stat c path with Some a -> Sftp.is_dir a | None -> false in
          if List.length sources > 1 && not into_dir then die (path ^ ": not a directory");
          List.fold_left (fun ok src ->
              let t = if into_dir then join path (base src) else path in
              (try put c ~recursive:!recursive src t
               with Sftp.Error (_, m) | Sys_error m -> prerr_endline ("scp: " ^ m); false) && ok)
            true sources
        end else begin
          let into_dir = Sys.file_exists target && Sys.is_directory target in
          if List.length sources > 1 && not into_dir then die (target ^ ": not a directory");
          List.fold_left (fun ok s ->
              let src = match remote s with Some (_, p) -> p | None -> s in
              let t = if into_dir then Filename.concat target (base src) else target in
              (try get c ~recursive:!recursive src t
               with Sftp.Error (_, m) | Sys_error m -> prerr_endline ("scp: " ^ m); false) && ok)
            true sources
        end in
      Ssh_transport.disconnect_with tr "done";
      io.close ();
      ok
    with
    | Ssh_transport.Disconnected m -> prerr_endline ("scp: " ^ m); false
    | Ssh_client.Failed m -> prerr_endline ("scp: " ^ m); false
    | Sftp.Error (_, m) -> prerr_endline ("scp: " ^ m); false in
  exit (if ok then 0 else 1)
