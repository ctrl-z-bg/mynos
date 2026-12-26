(* fsdirect SERVICE NAME [w]: open NAME on the file service SERVICE
   speaking fs/1 to it directly, past libmynos's mount table (w: for
   writing): what a confined process gets (mynos-ewyy.4: the service's own
   check, Fsguard). Says "fsdirect: NAME: ok", or the error's name.
   fsdirect SERVICE NAME mv NEW: rename it, the same way.
   fsdirect sectors: a sector of the machine's disk asked of its driver,
   under the files and their checks (mynos-bn4n).
   fsdirect args PID: that process's arguments asked of the kernel
   (MYNOS_EXEC_ARGS, /proc's cmdline: mynos-7wqy.9), "self" its own:
   "fsdirect: args of PID: N bytes", or "denied" (confined, PID outside
   its namespace). *)
external args_raw : int -> string = "caml_mynos_args"
let () =
  let say what f = match f () with
    | () -> Printf.printf "fsdirect: %s: ok\n" what
    | exception Ipc.Remote_error (_, m) -> Printf.printf "fsdirect: %s: %s\n" what (Fs.error_name (Fs.error_of m)) in
  match Array.to_list Sys.argv with
  | [ _; "sectors" ] ->
    let there s = match Mynos.lookup s with _ -> true | exception Mynos.Error _ -> false in
    (match List.find_opt there [ "ata0"; "ahci0"; "vblk0"; "sd0" ] with
     | None -> print_endline "fsdirect: no disk"
     | Some s ->
       match Block.call (Block.connect ~service:s ()) (Block.Read (0, 1)) with
       | b -> Printf.printf "fsdirect: the disk's sectors: %d bytes\n" (String.length b)
       | exception Ipc.Remote_error (_, m) ->
         Printf.printf "fsdirect: the disk's sectors: %s\n" (List.hd (String.split_on_char ':' m)))
  | [ _; "args"; who ] ->
    let pid = if who = "self" then (Mynos.stats ()).pid else int_of_string who in
    (match args_raw pid with
     | a -> Printf.printf "fsdirect: args of %s: %d bytes\n" who (String.length a)
     | exception Mynos.Error (_, code) ->
       Printf.printf "fsdirect: args of %s: %s\n" who (if code = -4 then "denied" else string_of_int code)   (* MYNOS_ERR_DENY *))
  | [ _; service; name; "mv"; target ] ->
    let c = Fs.connect service in
    say (name ^ " -> " ^ target) (fun () -> Fs.call c (Fs.Rename (name, target)))
  | _ :: service :: name :: rest ->
    let flags = if rest = [ "w" ] then Fs.(o_write lor o_creat) else 0 in
    let c = Fs.connect service in
    say name (fun () -> Fs.call c (Fs.Close (Fs.call c (Fs.Open (name, flags)))))
  | _ -> prerr_endline "usage: fsdirect SERVICE NAME [w | mv NEW]"; exit 2
