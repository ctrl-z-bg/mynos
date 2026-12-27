(* The users: see users.mli. *)

type user = { name : string; number : int; home : string; groups : string list; password : bool }

type _ request =
  | List : user list request
  | Groups : (string * int) list request
  | Become : string -> user request
  | Login : string * string -> user request
  | Check : string * string -> user request
  | Add : string * string * string list -> user request
  | Remove : string -> unit request
  | Password : string * string * string -> unit request
  | Set_groups : string * string list -> unit request
  | Rename : string * string -> unit request
  | Signal : int * int -> unit request
  | Sudo : string * string -> unit request
  | Delete : string -> unit request
  | First : int request
  | Package : string * string -> string request
  | Terminal : string * string * (int * string * string) -> int request
  | Identity : int * int list -> unit request

let name = Wire.(field "name" string)
let groups = Wire.(field "groups" (list string))
let user =
  Wire.(conv (fun u -> ((u.name, u.number, u.home), (u.groups, u.password)))
          (fun ((name, number, home), (groups, password)) -> { name; number; home; groups; password })
          (pair (triple name (field "number" int) (field "home" string)) (pair groups (field "password" bool))))
let with_password = Wire.(pair name (field "password" string))
let add_args = Wire.(triple name (field "password" string) groups)
let password_args = Wire.(triple name (field "old" string) (field "new" string))
let groups_args = Wire.(pair name groups)
let rename_args = Wire.(pair (field "from" string) (field "to" string))
let signal_args = Wire.(pair (field "pid" int) (field "signal" int))
let sudo_args = Wire.(pair (field "password" string) (field "command" string))
let package_args = Wire.(pair (field "what" string) (field "package" string))
let terminal_args = Wire.(triple name (field "password" string)
                            (triple (field "port" int) (field "term" string) (field "command" string)))
let identity_args = Wire.(pair (field "user" int) (field "groups" (list int)))
let group_list = Wire.(list (pair (field "name" string) (field "number" int)))

module Protocol = struct
  let id = "users/1"
  let summary =
    "The users (userd): names, numbers, homes and groups (/etc/users), and passwords. A \
     program becomes a user's by asking here: the kernel keeps the number."
  let requests = Ipc.[
      request ~safe:true 0 "list" "Every user." Wire.unit (Wire.list user);
      request ~safe:true 1 "groups" "Every group and its number." Wire.unit group_list;
      request 2 "become"
        "The caller is that user from now on (\"\": who the console is for). For the \
         system's programs." name user;
      request 3 "login" "The caller is that user from now on, with the password." with_password user;
      request 4 "check" "Whether that is the user's password: the system, or that user." with_password user;
      request 5 "add" "A new user, its home made (password \"\": none). An administrator's."
        add_args user;
      request 6 "remove" "A user no more; its files stay. An administrator's." name Wire.unit;
      request 7 "password" "One's own password changed; an administrator, anybody's without the old."
        password_args Wire.unit;
      request 8 "set-groups" "The groups a user is in, its running programs too. An administrator's."
        groups_args Wire.unit;
      request 9 "rename" "Another name for a user: number and home stay. An administrator's."
        rename_args Wire.unit;
      request 10 "signal"
        "A signal the kernel refused: an administrator's to a program of the system; a \
         terminal's to what runs in it as another user." signal_args Wire.unit;
      request 11 "sudo"
        "The caller is the system's from now on, to become that command: an administrator's, \
         with the password (\"\": given here a moment ago)." sudo_args Wire.unit;
      request 12 "delete" "A user no more, and its home and files gone: always asked of a person."
        name Wire.unit;
      request 13 "package"
        "A package installed, removed or upgraded for who is no administrator: one is asked."
        package_args Wire.string;
      request ~safe:true 14 "first" "The number of the user the console and the screen are for."
        Wire.unit Wire.int;
      request 15 "terminal"
        "A session of that user's in a terminal that the system holds (login -t), with the \
         password: for su in a window, whose console another user does not reach. Its \
         process connects to the port, the caller's. command: \"\", a shell." terminal_args Wire.int;
      request 16 "identity"
        "The caller, a program of the system's, is that user from now on, in those groups, by \
         their numbers: setuid's. The user need not be in the list." identity_args Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let put n c v = Wire.write w Wire.int n; Wire.write w c v in
    match r with
    | List -> put 0 Wire.unit ()
    | Groups -> put 1 Wire.unit ()
    | Become n -> put 2 name n
    | Login (n, p) -> put 3 with_password (n, p)
    | Check (n, p) -> put 4 with_password (n, p)
    | Add (n, p, g) -> put 5 add_args (n, p, g)
    | Remove n -> put 6 name n
    | Password (n, o, p) -> put 7 password_args (n, o, p)
    | Set_groups (n, g) -> put 8 groups_args (n, g)
    | Rename (a, b) -> put 9 rename_args (a, b)
    | Signal (p, s) -> put 10 signal_args (p, s)
    | Sudo (p, c) -> put 11 sudo_args (p, c)
    | Delete n -> put 12 name n
    | Package (w, p) -> put 13 package_args (w, p)
    | First -> put 14 Wire.unit ()
    | Terminal (n, p, a) -> put 15 terminal_args (n, p, a)
    | Identity (u, g) -> put 16 identity_args (u, g)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Wire.read r Wire.unit; Request List
    | 1 -> Wire.read r Wire.unit; Request Groups
    | 2 -> Request (Become (Wire.read r name))
    | 3 -> let n, p = Wire.read r with_password in Request (Login (n, p))
    | 4 -> let n, p = Wire.read r with_password in Request (Check (n, p))
    | 5 -> let n, p, g = Wire.read r add_args in Request (Add (n, p, g))
    | 6 -> Request (Remove (Wire.read r name))
    | 7 -> let n, o, p = Wire.read r password_args in Request (Password (n, o, p))
    | 8 -> let n, g = Wire.read r groups_args in Request (Set_groups (n, g))
    | 9 -> let a, b = Wire.read r rename_args in Request (Rename (a, b))
    | 10 -> let p, s = Wire.read r signal_args in Request (Signal (p, s))
    | 11 -> let p, c = Wire.read r sudo_args in Request (Sudo (p, c))
    | 12 -> Request (Delete (Wire.read r name))
    | 13 -> let w, p = Wire.read r package_args in Request (Package (w, p))
    | 14 -> Wire.read r Wire.unit; Request First
    | 15 -> let n, p, a = Wire.read r terminal_args in Request (Terminal (n, p, a))
    | 16 -> let u, g = Wire.read r identity_args in Request (Identity (u, g))
    | n -> raise (Wire.Error (Printf.sprintf "users: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | List -> Wire.list user
    | Groups -> group_list
    | Become _ -> user
    | Login _ -> user
    | Check _ -> user
    | Add _ -> user
    | Remove _ -> Wire.unit
    | Password _ -> Wire.unit
    | Set_groups _ -> Wire.unit
    | Rename _ -> Wire.unit
    | Signal _ -> Wire.unit
    | Sudo _ -> Wire.unit
    | Delete _ -> Wire.unit
    | Package _ -> Wire.string
    | First -> Wire.int
    | Terminal _ -> Wire.int
    | Identity _ -> Wire.unit
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "users") r
let there () = match Mynos.lookup "users" with _ -> true | exception Mynos.Error _ -> false

(* ---- /etc/users ----
     # name number home groups
     user  1000 /home/user admin,shared
     group music 101 *)

type entry = { e_name : string; e_number : int; e_home : string; e_groups : string list }

let default = [ { e_name = "user"; e_number = 1000; e_home = "/home/user"; e_groups = [ "admin"; "shared" ] } ]
let home () = match Sys.getenv_opt "HOME" with
  | Some h when h <> "" && h.[0] = '/' -> h
  | _ -> (List.hd default).e_home
let builtin_groups = [ "admin", 10; "shared", 100; "llm", 101; "room", 102 ]       (* (Identity's) *)

let good_name n =
  let l = String.length n in
  l > 0 && l < 32 && n.[0] >= 'a' && n.[0] <= 'z' && n <> "group"
  && String.for_all (function 'a' .. 'z' | '0' .. '9' | '-' | '_' -> true | _ -> false) n

let good_home h =
  match String.split_on_char '/' h with
  | [ ""; "home"; n ] -> n <> "" && n <> "." && n <> ".." && n <> "shared"
  | _ -> false

let parse text =
  let words l = List.filter (( <> ) "") (String.split_on_char ' ' (String.map (function '\t' | '\r' -> ' ' | c -> c) l)) in
  let comma s = List.filter (( <> ) "") (String.split_on_char ',' s) in
  let users, groups = List.fold_left (fun (us, gs) l ->
      match words l with
      | [ "group"; n; id ] when good_name n && not (List.mem_assoc n gs) ->
        (match int_of_string_opt id with
         | Some i when i > 0 && not (List.exists (fun (_, j) -> i = j) gs) -> (us, (n, i) :: gs)
         | _ -> (us, gs))
      | n :: id :: home :: rest when good_name n && good_home home ->
        (match int_of_string_opt id with
         | Some i when i >= 1000 && i < 60000 && not (List.exists (fun u -> u.e_name = n || u.e_number = i || u.e_home = home) us) ->
           ({ e_name = n; e_number = i; e_home = home; e_groups = comma (String.concat "," rest) } :: us, gs)
         | _ -> (us, gs))
      | _ -> (us, gs)) ([], List.rev builtin_groups) (String.split_on_char '\n' text) in
  (List.rev users, List.rev groups)

let print users groups =
  String.concat "" (
    "# The users (userd; doc/manual, 9): name, number, home, groups. The first is\n\
     # who the console is for. Change it with: user add, user groups...\n"
    :: List.filter_map (fun (n, i) ->
        if List.mem_assoc n builtin_groups then None else Some (Printf.sprintf "group %s %d\n" n i)) groups
    @ List.map (fun u -> Printf.sprintf "%s %d %s %s\n" u.e_name u.e_number u.e_home (String.concat "," u.e_groups)) users)

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve ~spawn h = I.serve_sessions ~spawn "users" h
