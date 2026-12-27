(* userd: the users (protocol users/1, module Users; mynos-t6ra,
   doc/decisions/users.md). It has the list, /etc/users, and the passwords,
   /etc/secrets/users, a line each: NAME HASH, bcrypt's. The kernel keeps a
   number for each process and a short list of groups; userd alone, with the
   privilege init gives it, changes them: a program asks to become a user's,
   and is that from then on (login, su, sshd's sessions).

   An administrator is who is in the group admin: there is always one. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("userd: " ^ s ^ "\n")) fmt
let refuse fmt = Printf.ksprintf failwith fmt

let list_file = "/etc/users" and hash_file = "/etc/secrets/users"

(* one at a time, but for the hashes, which take their time *)
let lock = Mutex.create ()
let locked f = Mutex.protect lock f

let read file = try Some (In_channel.with_open_bin file In_channel.input_all) with Sys_error _ -> None

(* /home/user, in the system's table, is the first user's home by a second name:
   for the programs that have it written in them, and the drivers' switches
   (mynos-t6ra.13). The other users' is their session's (mountd) *)
let old_home = "/home/user"
let second_name = ref old_home
let name_home (u : Users.entry) =
  if u.e_home <> !second_name then
    match Mount.call (if u.e_home = old_home then Mount.Umount old_home else Mount.Bind (u.e_home, old_home, false)) with
    | () -> second_name := u.e_home
    | exception e -> log "%s is not %s: %s" old_home u.e_home (Printexc.to_string e)

let the_list () =
  let users, groups = match read list_file with
    | None -> (Users.default, Users.builtin_groups)
    | Some text ->
      (match Users.parse text with
       | [], groups -> log "%s: no user in it: the one of always" list_file; (Users.default, groups)
       | l -> l) in
  name_home (List.hd users);
  (users, groups)

let hashes () =
  match read hash_file with
  | None -> []
  | Some text ->
    List.filter_map (fun l -> match String.split_on_char ' ' (String.trim l) with
        | [ n; h ] when n <> "" && n.[0] <> '#' -> Some (n, h) | _ -> None)
      (String.split_on_char '\n' text)

(* the number of the next user: never one that was given, or the files of who
   was removed would be the new one's *)
let next_number users =
  let kept = match read list_file with
    | None -> 0
    | Some text -> List.fold_left (fun m l -> match String.split_on_char ' ' (String.trim l) with
        | [ "next"; n ] -> max m (Option.value ~default:0 (int_of_string_opt n)) | _ -> m) 0 (String.split_on_char '\n' text) in
  List.fold_left (fun m (u : Users.entry) -> max m (u.e_number + 1)) (max 1001 kept) users

let write_list ?(next = 0) users groups =
  Save.text list_file (Users.print users groups ^ Printf.sprintf "next %d\n" (max next (next_number users)))

let write_hashes l =
  (try Unix.mkdir "/etc/secrets" 0o700 with Unix.Unix_error _ -> ());
  Save.text hash_file ("# Passwords (userd): bcrypt's hashes\n"
                       ^ String.concat "" (List.map (fun (n, h) -> n ^ " " ^ h ^ "\n") l))

(* ---- passwords ---- *)

external crypt : string -> string -> string = "caml_mynos_crypt"

let random n = In_channel.with_open_bin "/dev/urandom" (fun ic -> really_input_string ic n)

(* bcrypt, 2^10 rounds: about a tenth of a second on a PC *)
let hash password =
  let letters = "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" in
  let salt = String.map (fun c -> letters.[Char.code c land 63]) (random 21) in
  let h = crypt password ("$2b$10$" ^ salt ^ ".") in
  if String.length h < 50 then refuse "invalid: no hash could be made";
  h

let same a b =
  String.length a = String.length b
  && (let d = ref 0 in String.iteri (fun i c -> d := !d lor (Char.code c lxor Char.code b.[i])) a; !d = 0)

let good_password p =
  if p = "" then refuse "invalid: an empty password";
  if String.length p > 72 then refuse "invalid: a password has 72 bytes at most";
  if String.exists (fun c -> c < ' ') p then refuse "invalid: a control character in the password"

(* a user that is not there, or has no password, takes as long, and is refused
   in the same words. One at a time, and a second for each that is wrong: who
   tries them all, tries one a second *)
let trying = Mutex.create ()
let no_one = lazy (hash (String.escaped (random 12)))
let right name password =
  Mutex.protect trying (fun () ->
      let h = match locked (fun () -> List.assoc_opt name (hashes ())) with Some h -> h | None -> "" in
      let made = crypt password (if h = "" then Lazy.force no_one else h) in
      let ok = h <> "" && password <> "" && same made h in
      if not ok then Mynos.sleep 1.0;
      ok)

(* ---- who asks ---- *)

let who (caller : Ipc.caller) =
  if Ipc.bridged caller then Identity.nobody else Identity.of_pid caller.pid

let admin caller what =
  let id = who caller in
  if not (Identity.admin id) then begin
    log "%s: refused to pid %d (user %d)" what caller.Ipc.pid id.user;
    refuse "denied: only an administrator may do this"
  end

let find name users = match List.find_opt (fun (u : Users.entry) -> u.e_name = name) users with
  | Some u -> u | None -> refuse "not_found: no user %s" name

let numbers groups names = List.filter_map (fun n -> List.assoc_opt n groups) names

let shown hs (u : Users.entry) =
  { Users.name = u.e_name; number = u.e_number; home = u.e_home; groups = u.e_groups;
    password = List.mem_assoc u.e_name hs }

let is_admin (u : Users.entry) = List.mem "admin" u.e_groups

(* ---- the homes ---- *)

(* made by us, and given to its user where the disk keeps owners *)
let folder path uid gid mode =
  (* (one that is there is as its user left it: asked for at each login, a home opened
     with chmod was closed again) *)
  if not (Sys.file_exists path) then begin
    Unix.mkdir path 0o755;
    (try Unix.chown path uid gid; Unix.chmod path mode with Unix.Unix_error _ -> ())
  end

let make_home (u : Users.entry) = folder u.e_home u.e_number u.e_number 0o700

(* ---- to become a user ---- *)

let become (caller : Ipc.caller) (u : Users.entry) groups =
  let id = who caller in
  if id.confined then refuse "denied: a confined program stays what it is";
  (try make_home u with Unix.Unix_error _ | Sys_error _ -> ());
  if not (Identity.set caller.pid ~user:u.e_number ~groups:(numbers groups u.e_groups)) then
    refuse "invalid: the program has ended, or userd has not the privilege";
  log "pid %d: user %s" caller.pid u.e_name

(* ---- a user no more ---- *)

let remove (caller : Ipc.caller) name =
  locked (fun () ->
      let users, groups = the_list () in
      let u = find name users in
      let left = List.filter (fun x -> x != u) users and next = next_number users in
      if not (List.exists is_admin left) then refuse "denied: %s is the only administrator" name;
      if u == List.hd users then refuse "denied: %s is the first user: the console is for it" name;
      write_list ~next left groups;
      write_hashes (List.remove_assoc name (hashes ()));
      (* (what it runs would go on as a number that has nothing) *)
      List.iter (fun (p : Mynos.process) ->
          if (Identity.of_pid p.p_pid).user = u.e_number then try Mynos.kill p.p_pid with Mynos.Error _ -> ())
        (Mynos.processes ());
      log "user %s removed by pid %d; its files are in %s" name caller.pid u.e_home;
      u)

(* no link followed: what is deleted is in the home *)
let rec delete path =
  match (Unix.lstat path).st_kind with
  | Unix.S_DIR -> Array.iter (fun f -> delete (Filename.concat path f)) (Sys.readdir path); Unix.rmdir path
  | _ -> Unix.unlink path

(* ---- an administrator asked ---- *)

let name_of number = match List.find_opt (fun (u : Users.entry) -> u.e_number = number) (fst (locked the_list)) with
  | Some u -> u.e_name | None -> if number = 0 then "the system" else Printf.sprintf "user %d" number

let asked (caller : Ipc.caller) task action =
  match Approvals.call (Approvals.connect ()) (Approvals.Ask (name_of (who caller).user, task, action, 120.)) with
  | Some ((Approvals.Yes | Approvals.All), _) -> ()
  | Some _ -> refuse "denied: an administrator said no"
  | None -> refuse "denied: no administrator answered (approve, the Approvals window, Telegram)"
  | exception (Mynos.Error _ | Ipc.Remote_error _) ->
    (* (no approvals service, as in MyNOX: a password is the other way) *)
    refuse "denied: nobody can be asked (no approvalsd); set a password first: user password"

(* ---- signals the kernel refuses ---- *)

let started_by ancestor pid =
  let ps = Mynos.processes () in
  let rec up p n = n < 64 && p > 1 && (p = ancestor || match List.find_opt (fun (x : Mynos.process) -> x.p_pid = p) ps with
    | Some x -> up x.parent (n + 1) | None -> false) in
  pid <> ancestor && up pid 0

let send_signal (caller : Ipc.caller) pid s =
  let id = who caller and target = Identity.of_pid pid in
  if target = Identity.nobody then refuse "not_found: no process %d" pid;
  if id.confined then refuse "denied: a confined program";
  if pid = 1 || (match Mynos.process_info pid with Some i -> i.io | None -> false) then
    refuse "denied: not allowed (init, or a driver)";
  let from_terminal = List.mem s [ 2; 18; 19; 20 ] && started_by caller.pid pid in
  if not (from_terminal || target.user = 0 && Identity.admin id && not (List.mem pid [ 1; Mynos.getpid () ])) then
    refuse "denied: another user's program (sudo kill, for an administrator)";
  Jobs.signal pid s;
  if not from_terminal then log "signal %d to %d for pid %d (%s)" s pid caller.pid (name_of id.user)

(* ---- sudo ----
   What it is about: a program that asks is an administrator's; it becomes the
   system's, and then the command. The password holds five minutes, for the
   shell it was given in (the parent of who asks, whose pid is of no other) *)

let tickets : (int * int, float) Hashtbl.t = Hashtbl.create 4

let sudo (caller : Ipc.caller) password command =
  let id = who caller in
  let u = match List.find_opt (fun (u : Users.entry) -> u.e_number = id.user) (fst (locked the_list)) with
    | Some u -> u | None -> refuse "denied: the system needs no sudo" in
  let command = if String.length command > 200 then String.sub command 0 200 ^ "..." else command in
  if not (Identity.admin id && is_admin u) then begin
    log "sudo refused to %s (pid %d): %s" u.e_name caller.pid command;
    refuse "denied: %s is not an administrator" u.e_name
  end;
  let shell = match List.find_opt (fun (p : Mynos.process) -> p.p_pid = caller.pid) (Mynos.processes ()) with
    | Some p -> p.parent | None -> 0 in
  let fresh () = match locked (fun () -> Hashtbl.find_opt tickets (id.user, shell)) with
    | Some t -> Mynos.uptime () -. t < 300. | None -> false in
  if List.mem_assoc u.e_name (locked hashes) then begin
    if password = "" then (if not (fresh ()) then refuse "password: asked")
    else if not (right u.e_name password) then begin
      log "sudo: wrong password for %s (pid %d)" u.e_name caller.pid;
      refuse "denied: wrong password"
    end
  end else if not (fresh ()) then asked caller "sudo" (Printf.sprintf "as the system: %s" command);
  if shell > 1 then locked (fun () -> Hashtbl.replace tickets (id.user, shell) (Mynos.uptime ()));
  if not (Identity.set caller.pid ~user:0 ~groups:[]) then refuse "invalid: the program has ended";
  log "sudo: %s (pid %d): %s" u.e_name caller.pid command

(* ---- a package for who may not install it ---- *)

let package (caller : Ipc.caller) what name =
  if not (List.mem what [ "install"; "remove"; "upgrade" ]) then refuse "invalid: install, remove or upgrade";
  if name = "" || name.[0] = '-' || not (String.for_all (function 'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '_' | '.' | '+' -> true | _ -> false) name)
  then refuse "invalid: a package's name";
  let id = who caller in
  if id.confined then refuse "denied: a confined program";
  if not (Identity.admin id) then asked caller "packages" (Printf.sprintf "%s wants to %s the package %s" (name_of id.user) what name);
  log "pkg %s %s, for %s" what name (name_of id.user);
  let r, w = Unix.pipe () in
  let pid = Unix.create_process "/bin/ocamlrun" [| "ocamlrun"; "/bin/pkg.byte"; what; name |] Unix.stdin w w in
  Unix.close w;
  let ic = Unix.in_channel_of_descr r in
  let text = In_channel.input_all ic in
  close_in ic;
  ignore (Unix.waitpid [] pid);
  text

(* the first user named, at a disk's first start: the home made with the disk,
   /home/user, takes the name too. (Where it cannot, the name alone) *)
let named (u : Users.entry) name =
  let home = "/home/" ^ name in
  if u.e_home <> old_home || !second_name <> old_home || (Sys.file_exists home && Sys.file_exists old_home)
  then { u with Users.e_name = name }
  else if Sys.file_exists home then { u with Users.e_name = name; e_home = home }    (* (moved, then the power went) *)
  else match if Sys.file_exists old_home then Unix.rename old_home home else make_home { u with Users.e_home = home } with
    | () -> { u with Users.e_name = name; e_home = home }
    | exception e -> log "%s stays: %s" old_home (Printexc.to_string e); { u with Users.e_name = name }

(* the first user's name, chosen when the disk was made (/etc/firstuser: a
   name; "ask": login asks, at the console) *)
let first_file = "/etc/firstuser"
let preset () =
  match read first_file with
  | None -> ()
  | Some text ->
    let n = String.trim text in
    if n <> "ask" then begin
      locked (fun () ->
          match the_list () with
          | (u :: rest), groups when u.e_name = "user" && n <> "user" && Users.good_name n
                                     && not (List.exists (fun (x : Users.entry) -> x.e_name = n) rest) ->
            let u = named u n in
            write_list (u :: rest) groups;
            name_home u;
            log "the first user is %s (/etc/firstuser)" n
          | _ -> ());
      try Sys.remove first_file with Sys_error _ -> ()
    end

(* asked by consoled and displayd of each new caller: from the list alone, not
   the passwords (secretsd waits for the disk, on a machine without one for
   seconds: the console's shell was refused its console meanwhile) *)
let first () = match read list_file with
  | None -> (List.hd Users.default).e_number
  | Some text -> (match fst (Users.parse text) with u :: _ -> u.e_number | [] -> (List.hd Users.default).e_number)

let handle = { Users.handle = fun (type a) caller (r : a Users.request) : a ->
    match r with
    | Users.List -> locked (fun () -> let hs = hashes () in List.map (shown hs) (fst (the_list ())))
    | Users.Groups -> snd (locked the_list)
    | Users.Become name ->
      if (who caller).user <> 0 then refuse "denied: with its password only";
      if name = "" then preset ();
      let users, groups = locked the_list in
      let u = if name = "" then List.hd users else find name users in
      become caller u groups;
      shown [] u
    | Users.Login (name, password) ->
      if (who caller).confined then refuse "denied: a confined program stays what it is";
      if not (right name password) then begin
        log "pid %d: wrong password for %s" caller.pid (String.escaped name);
        refuse "denied: wrong name or password"
      end;
      let users, groups = locked the_list in
      let u = find name users in
      become caller u groups;
      shown [ (name, "") ] u
    | Users.Check (name, password) ->
      let id = who caller in
      let mine = match List.find_opt (fun (u : Users.entry) -> u.e_name = name) (fst (locked the_list)) with
        | Some u -> u.e_number = id.user | None -> false in
      if id.confined || (id.user <> 0 && not mine) then refuse "denied: not your password";
      if not (right name password) then refuse "denied: wrong name or password";
      shown [ (name, "") ] (find name (fst (locked the_list)))
    | Users.Add (name, password, wanted) ->
      admin caller "add";
      if not (Users.good_name name) then
        refuse "invalid: a name is a letter, then letters, digits, - and _ (small, 31 at most)";
      if password <> "" then good_password password;
      let h = if password = "" then None else Some (hash password) in
      locked (fun () ->
          let users, groups = the_list () in
          if List.exists (fun (u : Users.entry) -> u.e_name = name) users || name = "shared" || List.mem_assoc name groups
             || "/home/" ^ name = old_home
          then refuse "exists: %s" name;
          List.iter (fun g -> if not (List.mem_assoc g groups) then refuse "not_found: no group %s" g) wanted;
          let home = "/home/" ^ name in
          if List.exists (fun (u : Users.entry) -> u.e_home = home) users then refuse "exists: %s is another's" home;
          (* (a folder that was there would be the new user's, all of it) *)
          if Sys.file_exists home then refuse "exists: %s is there already: move it first" home;
          let number = next_number users in
          let u = { Users.e_name = name; e_number = number; e_home = home; e_groups = wanted } in
          write_list (users @ [ u ]) groups;
          let hs = List.remove_assoc name (hashes ()) in
          (match h with Some h -> write_hashes ((name, h) :: hs) | None -> ());
          make_home u;
          folder "/home/shared" 0 Identity.shared_group 0o2770;
          log "user %s (%d) added by pid %d" name number caller.pid;
          shown (hashes ()) u)
    | Users.Remove name -> admin caller "remove"; ignore (remove caller name)
    | Users.Password (name, old, wanted) ->
      let id = who caller in
      good_password wanted;
      let u = find name (fst (locked the_list)) in
      let has = List.mem_assoc name (locked hashes) in
      if id.confined then refuse "denied: a confined program";
      if u.e_number = id.user then begin
        if has && not (right name old) then refuse "denied: the old password is wrong"
      end else if not (Identity.admin id) then refuse "denied: another's password";
      let h = hash wanted in
      locked (fun () -> write_hashes ((name, h) :: List.remove_assoc name (hashes ())));
      log "password of %s changed by pid %d" name caller.pid
    | Users.Set_groups (name, wanted) ->
      admin caller "set-groups";
      locked (fun () ->
          let users, groups = the_list () in
          let u = find name users in
          List.iter (fun g -> if not (List.mem_assoc g groups) then refuse "not_found: no group %s" g) wanted;
          let wanted = List.sort_uniq compare wanted in
          if List.length wanted > 32 then refuse "invalid: 32 groups at most";
          let users = List.map (fun x -> if x == u then { u with Users.e_groups = wanted } else x) users in
          if not (List.exists is_admin users) then refuse "denied: %s is the only administrator" name;
          write_list users groups;
          (* taken at once from what it runs; one given is there at the next
             login *)
          List.iter (fun g -> if not (List.mem g wanted) then
                        Option.iter (fun n -> Identity.revoke ~user:u.e_number ~group:n) (List.assoc_opt g groups))
            u.e_groups;
          log "groups of %s: %s (pid %d)" name (String.concat "," wanted) caller.pid)
    | Users.Rename (name, other) ->
      admin caller "rename";
      if not (Users.good_name other) then refuse "invalid: a name is a letter, then letters, digits, - and _";
      locked (fun () ->
          let users, groups = the_list () in
          let u = find name users in
          if List.exists (fun (x : Users.entry) -> x.e_name = other) users || other = "shared" then refuse "exists: %s" other;
          (* (a home keeps its name after the first start: paths are written in files) *)
          let first = u == List.hd users && Sys.file_exists first_file in
          let v = if first then named u other else { u with Users.e_name = other } in
          write_list (List.map (fun x -> if x == u then v else x) users) groups;
          if first then name_home v;
          (match List.assoc_opt name (hashes ()) with
           | Some h -> write_hashes ((other, h) :: List.remove_assoc name (hashes ()))
           | None -> ());
          log "user %s is now %s (pid %d)" name other caller.pid)
    | Users.Signal (pid, s) -> send_signal caller pid s
    | Users.Sudo (password, command) -> sudo caller password command
    | Users.Delete name ->
      admin caller "delete";
      let u = find name (fst (locked the_list)) in
      asked caller "users" (Printf.sprintf "delete the user %s and all the files in %s, for good" name u.e_home);
      let u = remove caller name in
      (match delete u.e_home with
       | () -> log "%s deleted" u.e_home
       | exception e -> refuse "invalid: %s is no user now, but some files are left: %s" name (Printexc.to_string e))
    | Users.Package (what, name) -> package caller what name
    | Users.First -> first ()
    | Users.Identity (n, groups) ->
      let id = who caller in
      if id.user <> 0 || id.confined then refuse "denied: only the system's programs become any user";
      if n <= 0 || List.exists (fun g -> g <= 0) groups || List.length groups > 32 then refuse "invalid: a user's number, 32 groups";
      if not (Identity.set caller.pid ~user:n ~groups) then refuse "invalid: the program has ended";
      log "pid %d: user %d (setuid)" caller.pid n
    | Users.Terminal (name, password, (port, term, command)) ->
      (* (the program that holds the terminal is the system's, without a privilege; what
         runs in it becomes the user's by login, as in sshd's sessions) *)
      if (who caller).confined then refuse "denied: a confined program stays what it is";
      if not (right name password) then begin
        log "pid %d: wrong password for %s" caller.pid (String.escaped name);
        refuse "denied: wrong name or password"
      end;
      let u = find name (fst (locked the_list)) in
      if String.exists (fun c -> c < ' ' || c > '~') term then refuse "invalid: a terminal's name";
      let pid = Mynos.spawn ~env:[| "TERM=" ^ (if term = "" then "linux" else term); "PATH=/usr/local/bin:/bin:/sbin" |] "/bin/login"
          [| "login"; "-t"; u.e_name; string_of_int u.e_number; string_of_int port; string_of_int caller.pid; command |] in
      ignore (Thread.create (fun () -> try ignore (Mynos.wait pid) with Mynos.Error _ -> ()) ());
      log "a terminal for %s (pid %d), asked by pid %d" name pid caller.pid;
      pid }

let () =
  Identity.watchers Identity.admin_group;
  log "service users/1";
  (* (the disk may come later: the drivers read their switches at /home/user) *)
  ignore (Thread.create (fun () ->
      let rec wait n = if n > 0 && not (Sys.file_exists list_file) then (Mynos.sleep 0.5; wait (n - 1)) in
      wait 120;
      ignore (locked the_list)) ());
  Users.serve ~spawn:(fun f -> ignore (Thread.create f ())) handle
