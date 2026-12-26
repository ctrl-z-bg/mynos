(* user: who may use this MyNOS (userd, users/1; doc/decisions/users.md).

     user                       who they are
     user add NAME [GROUP...]   a new one, its password asked for
     user remove NAME           (its files stay)
     user delete NAME           and its files: a person is asked first
     user password [NAME]       a password changed
     user groups NAME GROUP...  the groups it is in ("admin": an
                                administrator)
     user rename NAME OTHER     another name, the same user
     user open                  the services the users' programs opened to the
                                others: NAME@USER, as they are looked up *)

let fail fmt = Printf.ksprintf (fun s -> prerr_endline ("user: " ^ s); exit 1) fmt

let call r = try Users.call r with
  | Ipc.Remote_error (_, m) -> fail "%s" m
  | Mynos.Error (_, c) -> fail "userd: %s" (Mynos.error_name c)

(* a line typed without being shown *)
let secret prompt =
  print_string prompt; flush stdout;
  let was = try Some (Unix.tcgetattr Unix.stdin) with Unix.Unix_error _ -> None in
  Option.iter (fun t -> Unix.tcsetattr Unix.stdin Unix.TCSANOW { t with Unix.c_echo = false }) was;
  let line = try input_line stdin with End_of_file -> "" in
  Option.iter (Unix.tcsetattr Unix.stdin Unix.TCSANOW) was;
  print_newline ();
  line

let new_password () =
  let p = secret "New password: " in
  if p = "" then fail "no password: nothing changed";
  if secret "Again: " <> p then fail "they are not the same: nothing changed";
  p

let me () = Unix.getuid ()

let list () =
  List.iter (fun (u : Users.user) ->
      Printf.printf "%-16s %5d  %-20s %s%s\n" u.name u.number u.home (String.concat "," u.groups)
        (if u.password then "" else "  (no password: the console only)")) (call Users.List)

(* what is open to all users (Identity.open_port), by the name to look it up *)
let opened () =
  let users = call Users.List in
  match Registry.(call Opened) with
  | exception Ipc.Remote_error (_, m) -> fail "%s" m
  | [] -> print_endline "No user's program has opened a service to the others"
  | l ->
    List.iter (fun (name, n, pid) ->
        let who = match List.find_opt (fun (u : Users.user) -> u.number = n) users with
          | Some u -> u.name | None -> string_of_int n in
        Printf.printf "%s@%s  (process %d)
" name who pid) l

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [] | [ "list" ] -> list ()
  | "add" :: name :: groups ->
    let groups = if groups = [] then [ "shared" ] else groups in
    let u = call (Users.Add (name, new_password (), groups)) in
    Printf.printf "%s, %d: %s. It may enter by ssh, or with: su %s\n" u.name u.number u.home u.name
  | [ "remove"; name ] ->
    call (Users.Remove name);
    Printf.printf "%s is no more a user; its files are still in /home/%s\n" name name
  | [ "delete"; name ] ->
    print_endline "A person is asked first: approve, the Approvals window, or Telegram.";
    call (Users.Delete name);
    Printf.printf "%s and its files are gone\n" name
  | "password" :: rest when List.length rest < 2 ->
    let users = call Users.List in
    let u = match rest with
      | [ n ] -> (match List.find_opt (fun (u : Users.user) -> u.name = n) users with Some u -> u | None -> fail "no user %s" n)
      | _ -> (match List.find_opt (fun (u : Users.user) -> u.number = me ()) users with
          | Some u -> u | None -> fail "whose? user password NAME") in
    let old = if u.password && u.number = me () then secret "The password of now: " else "" in
    call (Users.Password (u.name, old, new_password ()));
    print_endline "Done."
  | "groups" :: name :: groups when groups <> [] -> call (Users.Set_groups (name, groups))
  | [ "open" ] -> opened ()
  | [ "rename"; a; b ] -> call (Users.Rename (a, b))
  | _ ->
    prerr_endline "usage: user [list] | add NAME [GROUP...] | remove NAME | delete NAME | password [NAME] | groups NAME GROUP... | rename NAME OTHER | open";
    exit 2
