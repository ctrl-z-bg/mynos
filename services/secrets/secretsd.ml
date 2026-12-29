(* secretsd: the keeper of /etc/secrets (mynos-ewyy.7,
   doc/decisions/filesystem.md, proposal D). Keys and passwords
   (llm.env, wifi.env, telegram.env, wg.key, approvals.key, ssh/) are
   files of the disk's etc/secrets, which the disk's service (fatfs, or
   ext2) gives to no one but this
   service (nor to ipcd's bridge: never exported); secretsd serves them,
   fs/1, mounted at /etc/secrets (/etc/fstab), to the programs its rules
   name. A rule is a secret (a file, or a folder with its "/") and who
   may read and write it: PROGRAM, the kernel's name of the process
   ("llmd", "sh"), PROGRAM@PARENT its parent's too, @init init's own
   children (a program that only calls itself llmd is not one of them).
   The rules: /etc/secrets/rules, if there is one; else these:

     llm.env        llmd@init
     llm.usage      llmd@init      (its use, counted beside it)
     wifi.env       wifid@init iwmd@init athd@init ath5kd@init
                    rt2860d@init brcmsd@init  (a Pi's Wi-Fi, a PC's Intel
                    one, a PC's Atheros ones, a PC's Ralink one, a PC's
                    Broadcom one)
     telegram.env   telegramd@init
     approvals.key  httpd@init
     wg.key         netd@init nettools
     ssh/           nettools
     smb/           smbfs files    (the logins kept for SMB servers: smbfs
                    reads them, Files writes them)
     users          userd@init     (the users' passwords, hashes)
     *              sh@init sh@terminal sh@nettools sh@sh
                    (every secret: the shells of the console, of the
                    terminal windows and of ssh, the user's own, and a
                    shell they start: sh runs cp, cat and the other long
                    built-ins in a child of its own; not sh -c started by
                    another program, an agent's)

   A confined process (an agent's task, mynos-ewyy.4) asks a person
   instead (approvalsd), each time. Each connection has a thread of its
   own: the others' secrets do not wait for the person (sshd's keys did,
   and no login was answered: mynos-ru0r). *)

(* the service that has the system's disk: the mount table's ("disk" until it
   is there) *)
let rec the_disk tries =
  match Mount.call (Mount.Resolve "/mnt/disk0") with
  | service, _, _ when service <> "disk" -> service
  | _ | exception _ ->
    if tries = 0 then Fs.fail Fs.not_found else (Mynos.sleep 0.1; the_disk (tries - 1))

let on_disk name = if name = "" then "etc/secrets" else "etc/secrets/" ^ name

let log m = Mynos.log ("secretsd: " ^ m)

(* an ext2 card is not written on Windows or a Mac: who prepares one there
   leaves wifi.env on its FAT partition, /boot. It comes here at the first
   start, and goes from there, where any program reads it, once it is here and
   read back (doc/decisions/ext2-system-disk.md, 5) *)
let from_boot c =
  let there = "/boot/wifi.env" in
  match In_channel.with_open_bin there In_channel.input_all with
  | exception Sys_error _ -> ()
  | text ->
    try
      (try Fs.call c (Fs.Mkdir (on_disk "")) with Ipc.Remote_error _ -> ());
      let fd = Fs.call c (Fs.Open (on_disk "wifi.env", Fs.(o_write lor o_creat lor o_trunc))) in
      let rec put i = if i < String.length text then
          put (i + Fs.call c (Fs.Write (fd, String.sub text i (min Fs.io_max (String.length text - i))))) in
      put 0;
      Fs.call c (Fs.Close fd);
      let fd = Fs.call c (Fs.Open (on_disk "wifi.env", 0)) in
      let b = Buffer.create 256 in
      let rec get () = match Fs.call c (Fs.Read (fd, Fs.io_max)) with "" -> () | d -> Buffer.add_string b d; get () in
      get ();
      Fs.call c (Fs.Close fd);
      if Buffer.contents b <> text then failwith "read back, it is not the same";
      ignore (Fs.call c (Fs.List "/"));           (* (on the disk now, or an error) *)
      Sys.remove there;
      log "wifi.env: from /boot to /etc/secrets"
    with e -> log ("wifi.env: left in /boot: " ^ Printexc.to_string e)

let first = Mutex.create () and looked = ref false
let disk () =
  let c = Fs.connect (the_disk 50) in
  if not !looked then Mutex.protect first (fun () ->
      if not !looked then (from_boot c; looked := true));
  c

let default_rules = [
  "llm.env", [ "llmd@init" ];
  "llm.usage", [ "llmd@init" ];
  "wifi.env", [ "wifid@init"; "iwmd@init"; "athd@init"; "ath5kd@init"; "rt2860d@init"; "brcmsd@init" ];
  "telegram.env", [ "telegramd@init" ];
  "approvals.key", [ "httpd@init" ];
  "wg.key", [ "netd@init"; "nettools" ];
  "users", [ "userd@init" ];
  "ssh/", [ "nettools" ];
  "smb/", [ "smbfs"; "files" ];
  "*", [ "sh@init"; "sh@terminal"; "sh@nettools"; "sh@sh"; "sh@su" ];
]

(* /etc/secrets/rules, read at each check (small; the user may change it) *)
let rules () =
  match
    let c = disk () in
    let fd = Fs.call c (Fs.Open (on_disk "rules", 0)) in
    let b = Buffer.create 512 in
    let rec go () = match Fs.call c (Fs.Read (fd, Fs.io_max)) with
      | "" -> () | d -> Buffer.add_string b d; go () in
    go (); Fs.call c (Fs.Close fd); Buffer.contents b
  with
  | text ->
    List.filter_map (fun l ->
        match List.filter (( <> ) "") (String.split_on_char ' ' (String.trim l)) with
        | w :: who when w.[0] <> '#' && who <> [] -> Some (w, who)
        | _ -> None) (String.split_on_char '\n' text)
  | exception _ -> default_rules

(* init's pid: secretsd's own parent (init starts it, early: before init
   serves its names, supervisor/1 among them) *)
let init_pid =
  let me = Mynos.getpid () in
  match List.find_opt (fun (p : Mynos.process) -> p.p_pid = me) (Mynos.processes ()) with
  | Some p -> p.parent
  | None -> -1

(* the times a process has become another program (execve) *)
external execs : int -> int = "caml_mynos_execs"

(* a caller: its name, its parent's pid and name. A program that became this
   one (execve) chose its name itself and kept its parent: it is not one its
   parent started, and none it starts is a known program's child; so neither
   has a parent here, and only the rules that name none are for them. Asked
   after the names: one that changes meanwhile is found out *)
let who pid =
  (* (but for what login became, once, started by a program of the system: a
     user's shell, doc/decisions/users.md) *)
  let execs pid parent =
    let n = execs pid in
    if n = 1 && parent > 0 && execs parent = 0 && (Identity.of_pid parent).user = 0
       && (Identity.of_pid pid).user > 0 then 0 else n in
  let ps = Mynos.processes () in
  let find p = List.find_opt (fun (x : Mynos.process) -> x.p_pid = p) ps in
  match find pid with
  | None -> ("", -1, "")
  | Some me when execs pid me.parent <> 0 -> (me.name, -2, "")
  | Some me ->
    (match find me.parent with
     | Some p when execs p.p_pid p.parent <> 0 -> (me.name, -2, "")
     | Some p -> (me.name, me.parent, p.name)
     | None -> (me.name, me.parent, ""))

(* (a user's program that init started is the console's shell, and no service
   of init's, whatever it calls itself) *)
let allowed_by user rule (name, ppid, pname) =
  not (user <> 0 && ppid = init_pid && name <> "sh") &&
  match String.index_opt rule '@' with
  | None -> rule = name
  | Some i ->
    let prog = String.sub rule 0 i and parent = String.sub rule (i + 1) (String.length rule - i - 1) in
    prog = name && (if parent = "init" then ppid = init_pid else parent = pname)

(* the rule of a secret: its file's, its folder's, else "*"; and "*"'s
   always (the console's shells: the user's own) *)
let rec rule_of rs secret =
  let star = Option.value ~default:[] (List.assoc_opt "*" rs) in
  star @ specific_rule rs secret

and specific_rule rs secret =
  let first = match String.index_opt secret '/' with
    | Some i -> String.sub secret 0 (i + 1) | None -> secret in
  match List.assoc_opt secret rs with
  | Some r -> r
  | None -> match List.assoc_opt (if String.contains secret '/' then first else secret ^ "/") rs with
    | Some r -> r
    | None -> []

let confined pid =
  match Mount.call (Mount.View (pid, "secrets")) with
  | c, _ -> c
  | exception _ -> false

(* the questions waiting for a person, at most [max_asking]: a confined
   program that asks without end takes no more threads than these; past
   them it is refused, not kept *)
let max_asking = 8
let asking = Atomic.make 0

let ask pid secret what =
  let n = Atomic.fetch_and_add asking 1 in
  Fun.protect ~finally:(fun () -> Atomic.decr asking) @@ fun () ->
  if n >= max_asking then begin
    log (Printf.sprintf "%d questions wait already: pid %d's not asked" max_asking pid);
    false
  end else
  match Approvals.call (Approvals.connect ())
          (Approvals.Ask (Printf.sprintf "a confined program (pid %d)" pid, "a secret",
                          Printf.sprintf "%s /etc/secrets/%s" what secret, 120.)) with
  | Some ((Approvals.Yes | Approvals.All), _) -> true
  | _ -> false
  | exception _ -> false

(* the users (doc/decisions/users.md): each has its own secrets, the folder
   user-NUMBER, which its session has at /etc/secrets (mountd); those of the
   system are for the system's programs and the administrators'. Then the
   rules, on what is inside *)
let of_user secret =
  let first, rest = match String.index_opt secret '/' with
    | Some i -> (String.sub secret 0 i, String.sub secret (i + 1) (String.length secret - i - 1))
    | None -> (secret, "") in
  if String.starts_with ~prefix:"user-" first
  then Option.map (fun n -> (n, rest)) (int_of_string_opt (String.sub first 5 (String.length first - 5)))
  else None

let the_users = Mutex.create () and made : (int, unit) Hashtbl.t = Hashtbl.create 4
let folder_of n =
  Mutex.protect the_users (fun () ->
      if not (Hashtbl.mem made n) then begin
        (try Fs.call (disk ()) (Fs.Mkdir (on_disk (Printf.sprintf "user-%d" n))) with Ipc.Remote_error _ -> ());
        Hashtbl.replace made n ()
      end)

let check (caller : Ipc.caller) name ~write =
  let whole = Mount.clean name in
  let pid = caller.pid in
  let id = Identity.of_pid pid in
  let mine, secret = match of_user whole with
    | Some (n, rest) -> (if id.user = n then folder_of n; ((id.user = 0 || id.user = n), rest))
    | None -> (Identity.in_group id Identity.admin_group, whole) in
  let ok =
    if not mine then false
    else if confined pid then ask pid secret (if write then "write" else "read")
    else
      let w = who pid in
      List.exists (fun r -> allowed_by id.user r w) (rule_of (rules ()) secret) in
  if not ok then begin
    let n, _, p = who pid in
    log (Printf.sprintf "refused: /etc/secrets/%s to %s (pid %d, of %s; user %d)" whole n pid p id.user);
    Fs.fail Fs.denied
  end

(* the descriptors given, each its client's (fatfs's: this service's) *)
let owners : (int, int) Hashtbl.t = Hashtbl.create 16
let lock = Mutex.create ()

let owned (caller : Ipc.caller) fd =
  if Mutex.protect lock (fun () -> Hashtbl.find_opt owners fd) <> Some caller.pid then
    Fs.fail Fs.not_open

let changes = Fs.(o_write lor o_creat lor o_trunc lor o_append)

(* fatfs's answer passed on as it is: an error its own (not_found, is_dir:
   a folder's stat, which ssh's and sshd's need), not "invalid" *)
let relay f = try f () with Ipc.Remote_error (_, m) -> Fs.fail (Fs.error_of m)

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (r : a Fs.request) : a ->
    let c = disk () in
    relay @@ fun () : a ->
    match r with
    | Fs.Open (name, flags) ->
      check caller name ~write:(flags land changes <> 0);
      let fd = Fs.call c (Fs.Open (on_disk (Mount.clean name), flags)) in
      Mutex.protect lock (fun () -> Hashtbl.replace owners fd caller.pid);
      fd
    | Fs.Close fd -> owned caller fd; Mutex.protect lock (fun () -> Hashtbl.remove owners fd);
      Fs.call c (Fs.Close fd)
    | Fs.Read (fd, n) -> owned caller fd; Fs.call c (Fs.Read (fd, n))
    | Fs.Write (fd, d) -> owned caller fd; Fs.call c (Fs.Write (fd, d))
    | Fs.Seek (fd, o, w) -> owned caller fd; Fs.call c (Fs.Seek (fd, o, w))
    | Fs.List name -> check caller name ~write:false; Fs.call c (Fs.List (on_disk (Mount.clean name)))
    | Fs.Remove name -> check caller name ~write:true; Fs.call c (Fs.Remove (on_disk (Mount.clean name)))
    | Fs.Mkdir name -> check caller name ~write:true; Fs.call c (Fs.Mkdir (on_disk (Mount.clean name)))
    | Fs.Rmdir name -> check caller name ~write:true; Fs.call c (Fs.Rmdir (on_disk (Mount.clean name)))
    | Fs.Rename (a, b) ->
      check caller a ~write:true; check caller b ~write:true;
      Fs.call c (Fs.Rename (on_disk (Mount.clean a), on_disk (Mount.clean b)))
    | Fs.Space -> Fs.call c Fs.Space
    | Fs.Truncate (fd, n) -> owned caller fd; Fs.call c (Fs.Truncate (fd, n))
    | Fs.Ready fd -> owned caller fd; Fs.call c (Fs.Ready fd)
    | Fs.Wait _ | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _
    | Fs.Lend _ | Fs.Lent _ | Fs.Stat _ | Fs.Fstat _ | Fs.Set _ | Fs.Link _ | Fs.Symlink _ | Fs.Readlink _
    | Fs.Finish | Fs.Access _ -> Fs.fail Fs.invalid }

let () =
  log "service fs/1 as secrets: /etc/secrets";
  Fs.serve_sessions ~spawn:(fun f -> ignore (Thread.create f ())) "secrets" handle
