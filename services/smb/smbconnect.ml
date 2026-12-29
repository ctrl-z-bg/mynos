(* A session with a server, the best dialect it offers (mynos-iydl): SMB2
   first; SMB1 only when the server offers nothing newer (it closes the
   connection at SMB2's negotiate, or answers it as SMB1), the owner's
   choice (2026-12-29): an old NAS can be seen, and nothing newer is ever
   given up for it. A login refused is not a reason to try SMB1. *)

open Smb_client

let login ~connect ~server cr =
  match Smb2.login (connect ()) ~server cr with
  | s -> s
  | exception (Closed | Error (0xC0000001l, _)) ->
    Smb1.login (connect ()) ~server cr
