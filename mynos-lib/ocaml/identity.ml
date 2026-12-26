(* Whose a process is: see identity.mli. *)

external identity : int -> int -> (int * int * int * int array) option = "caml_mynos_identity"
external change : int -> int -> int -> int array -> int = "caml_mynos_user"

type t = { pid : int; user : int; confined : bool; groups : int list }

let nobody = { pid = -1; user = -1; confined = true; groups = [] }

let made = function
  | Some (pid, user, flags, groups) ->
    { pid; user; confined = flags land 0x100 <> 0; groups = Array.to_list groups }
  | None -> nobody

let of_pid pid = if pid < 0 then nobody else made (identity 0 pid)
let of_channel ch = made (identity 1 ch)

let in_group t g = t.user = 0 || List.mem g t.groups

let admin_group = 10
let shared_group = 100
let room_group = 102
let admin t = not t.confined && in_group t admin_group

let set pid ~user ~groups = change 2 pid user (Array.of_list groups) = 0
let drop groups = change 3 0 0 (Array.of_list groups) = 0
let revoke ~user ~group = ignore (change 4 user group [||])
let open_port port = change 6 port 1 [||] = 0
let close_port port = change 6 port 0 [||] = 0
let watchers group = ignore (change 5 group 0 [||])
