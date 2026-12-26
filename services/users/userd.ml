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

let the_list () = match read list_file with
  | None -> (Users.default, Users.builtin_groups)
  | Some text ->
    (match Users.parse text with
     | [], groups -> log "%s: no user in it: the one of always" list_file; (Users.default, groups)
     | l -> l)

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
  if not (Sys.file_exists path) then Unix.mkdir path 0o755;
  (try Unix.chown path uid gid; Unix.chmod path mode with Unix.Unix_error _ -> ())

let make_home (u : Users.entry) = folder u.e_home u.e_number u.e_number 0o700

(* ---- to become a user ---- *)

let become (caller : Ipc.caller) (u : Users.entry) groups =
  let id = who caller in
  if id.confined then refuse "denied: a confined program stays what it is";
  (try make_home u with Unix.Unix_error _ | Sys_error _ -> ());
  if not (Identity.set caller.pid ~user:u.e_number ~groups:(numbers groups u.e_groups)) then
    refuse "invalid: the program has ended, or userd has not the privilege";
  log "pid %d: user %s" caller.pid u.e_name

let handle = { Users.handle = fun (type a) caller (r : a Users.request) : a ->
    match r with
    | Users.List -> locked (fun () -> let hs = hashes () in List.map (shown hs) (fst (the_list ())))
    | Users.Groups -> snd (locked the_list)
    | Users.Become name ->
      if (who caller).user <> 0 then refuse "denied: with its password only";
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
          folder "/home/shared" 0 Identity.shared_group 0o770;
          log "user %s (%d) added by pid %d" name number caller.pid;
          shown (hashes ()) u)
    | Users.Remove name ->
      admin caller "remove";
      locked (fun () ->
          let users, groups = the_list () in
          let u = find name users in
          let left = List.filter (fun x -> x != u) users and next = next_number users in
          if not (List.exists is_admin left) then refuse "denied: %s is the only administrator" name;
          if u.e_home = "/home/user" then refuse "denied: %s is the first user: the console is for it" name;
          write_list ~next left groups;
          write_hashes (List.remove_assoc name (hashes ()));
          (* (what it runs goes on as a number that has nothing) *)
          List.iter (fun (p : Mynos.process) ->
              if (Identity.of_pid p.p_pid).user = u.e_number then try Mynos.kill p.p_pid with Mynos.Error _ -> ())
            (Mynos.processes ());
          log "user %s removed by pid %d; its files are in %s" name caller.pid u.e_home)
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
          write_list (List.map (fun x -> if x == u then { u with Users.e_name = other } else x) users) groups;
          (match List.assoc_opt name (hashes ()) with
           | Some h -> write_hashes ((other, h) :: List.remove_assoc name (hashes ()))
           | None -> ());
          log "user %s is now %s (pid %d)" name other caller.pid) }

let () =
  Identity.watchers Identity.admin_group;
  log "service users/1";
  Users.serve ~spawn:(fun f -> ignore (Thread.create f ())) handle
