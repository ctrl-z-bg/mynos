(* clipboard: the clipboard of MyNOS, a service (registered as
   "clipboard", protocol clipboard/1, module Clipboard): what was copied
   last, a text, files or a picture, kept for any program to paste, and
   what was copied before it (store.ml). init starts it at boot; it holds
   it in memory, until the machine stops or it is told to forget. *)

let store = Store.create ()

let () =
  Clipboard.serve "clipboard"
    { Clipboard.handle = fun (type a) _ (r : a Clipboard.request) : a ->
          match r with
          | Clipboard.Get -> Store.text store
          | Clipboard.Set s -> Store.set store (Clipboard.Text s)
          | Clipboard.Get_item -> Store.get store
          | Clipboard.Set_item i -> Store.set store i
          | Clipboard.History -> Store.history store
          | Clipboard.Choose id -> Store.choose store id
          | Clipboard.Forget -> Store.forget store }
