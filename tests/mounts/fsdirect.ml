(* fsdirect SERVICE NAME [w]: open NAME on the file service SERVICE
   speaking fs/1 to it directly, past libmynos's mount table (w: for
   writing): what a confined process gets (mynos-ewyy.4: the service's own
   check, Fsguard). Says "fsdirect: NAME: ok", or the error's name.
   fsdirect SERVICE NAME mv NEW: rename it, the same way. *)
let () =
  let say what f = match f () with
    | () -> Printf.printf "fsdirect: %s: ok\n" what
    | exception Ipc.Remote_error (_, m) -> Printf.printf "fsdirect: %s: %s\n" what (Fs.error_name (Fs.error_of m)) in
  match Array.to_list Sys.argv with
  | [ _; service; name; "mv"; target ] ->
    let c = Fs.connect service in
    say (name ^ " -> " ^ target) (fun () -> Fs.call c (Fs.Rename (name, target)))
  | _ :: service :: name :: rest ->
    let flags = if rest = [ "w" ] then Fs.(o_write lor o_creat) else 0 in
    let c = Fs.connect service in
    say name (fun () -> Fs.call c (Fs.Close (Fs.call c (Fs.Open (name, flags)))))
  | _ -> prerr_endline "usage: fsdirect SERVICE NAME [w | mv NEW]"; exit 2
