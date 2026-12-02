(* tests/vnc/cliptest: MyNOS's clipboard (clipboard/1) for tests/vnc/rfbtest.py
   (mynos-c1xi), typed into a Terminal through vncd:
     cliptest.byte get         the log: "cliptest: got TEXT (N bytes)"
     cliptest.byte set WORDS   the clipboard: the words, and "é" after them *)
let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "get" ] ->
    let t = Clipboard.get () in
    Mynos.log (Printf.sprintf "cliptest: got %s (%d bytes)\n" t (String.length t))
  | "set" :: words ->
    Clipboard.set (String.concat " " words ^ " \xc3\xa9");
    Mynos.log "cliptest: set\n"
  | _ -> prerr_endline "usage: cliptest.byte get | set WORDS..."; exit 2
