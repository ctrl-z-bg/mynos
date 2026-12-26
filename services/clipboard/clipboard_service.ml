(* clipboard: the clipboard of MyNOS, a service (registered as
   "clipboard", protocol clipboard/1, module Clipboard): what was copied
   last, a text, files or a picture, kept for any program to paste, and
   what was copied before it (store.ml). init starts it at boot; it holds
   it in memory, until the machine stops or it is told to forget. *)

(* each user has its own (doc/decisions/users.md); the system's programs, the
   screen's (displayd), share the one of who the screen is for *)
let stores : (int, Store.t) Hashtbl.t = Hashtbl.create 4
let first = lazy (match Users.call Users.List with u :: _ -> u.number | [] | exception _ -> 0)
let store_of (caller : Ipc.caller) =
  let user = match (Identity.of_pid caller.pid).user with
    | 0 when Users.there () -> Lazy.force first
    | u -> u in
  match Hashtbl.find_opt stores user with
  | Some s -> s
  | None -> let s = Store.create () in Hashtbl.replace stores user s; s

let () =
  Clipboard.serve "clipboard"
    { Clipboard.handle = fun (type a) caller (r : a Clipboard.request) : a ->
          let store = store_of caller in
          match r with
          | Clipboard.Get -> Store.text store
          | Clipboard.Set s -> Store.set store (Clipboard.Text s)
          | Clipboard.Get_item -> Store.get store
          | Clipboard.Set_item i -> Store.set store i
          | Clipboard.History -> Store.history store
          | Clipboard.Choose id -> Store.choose store id
          | Clipboard.Forget -> Store.forget store }
