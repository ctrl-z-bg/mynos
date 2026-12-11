(* fsdirect SERVICE NAME [w]: open NAME on the file service SERVICE
   speaking fs/1 to it directly, past libmynos's mount table (w: for
   writing): what a confined process gets (mynos-ewyy.4: the service's own
   check, Fsguard). Says "fsdirect: NAME: ok", or the error's name. *)
let () =
  match Array.to_list Sys.argv with
  | _ :: service :: name :: rest ->
    let flags = if rest = [ "w" ] then Fs.(o_write lor o_creat) else 0 in
    let c = Fs.connect service in
    (match Fs.call c (Fs.Open (name, flags)) with
     | fd -> Fs.call c (Fs.Close fd); Printf.printf "fsdirect: %s: ok\n" name
     | exception Ipc.Remote_error (_, m) -> Printf.printf "fsdirect: %s: %s\n" name (Fs.error_name (Fs.error_of m)))
  | _ -> prerr_endline "usage: fsdirect SERVICE NAME [w]"; exit 2
