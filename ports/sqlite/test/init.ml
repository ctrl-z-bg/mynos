(* SQLite's tests (ports/sqlite/test.sh): init.byte on their RAM disk starts
   mountd, tmpfs, pagerd and the disk with fatfs, then runs the lines of
   /plan one after another, each with its status and its time:
     cd DIRECTORY
     wait SECONDS
     watch SECONDS
     PROGRAM ARGUMENT...
     sh COMMAND LINE *)
let rec wait_for f tries = f () || tries > 0 && (Mynos.sleep 0.05; wait_for f (tries - 1))
let service name () = match Mynos.lookup name with _ -> true | exception Mynos.Error _ -> false
let ocamlrun ?(io = false) prog = ignore (Mynos.spawn ~io "ocamlrun" [| "ocamlrun"; prog |])

(* "watch SECONDS" in the plan: every so often, the time and each program's
   processor time (ticks of 10 ms): one that is stuck has its number still *)
let watch every =
  ignore (Thread.create (fun () ->
      while true do
        Mynos.sleep every;
        let l = List.filter_map (fun (p : Mynos.process) ->
            match Mynos.process_stats p.p_pid with
            | s -> Some (Printf.sprintf "%d:%s=%d" p.p_pid p.name s.Mynos.cpu_ticks)
            | exception _ -> None) (Mynos.processes ()) in
        Printf.printf "watch: %.0f s: %s\n%!" (Mynos.uptime ()) (String.concat " " l)
      done) ())

let run line =
  let t = Unix.gettimeofday () in
  let how =
    match String.split_on_char ' ' line with
    | "cd" :: [dir] -> Sys.chdir dir; "ok"
    | "watch" :: [t] -> watch (float_of_string t); "ok"
    | "wait" :: [t] -> Mynos.sleep (float_of_string t); "ok"
    | "sh" :: _ ->
        (match Sys.command (String.sub line 3 (String.length line - 3)) with
         | 0 -> "ok" | n -> Printf.sprintf "FAIL %d" n)
    | program :: _ as args ->
        (match Mynos.wait (Mynos.spawn program (Array.of_list args)) with
         | Mynos.Exited 0 -> "ok" | Mynos.Exited n -> Printf.sprintf "FAIL %d" n | _ -> "FAIL (killed)")
    | [] -> "ok"
    | exception Sys_error e -> "FAIL " ^ e in
  Printf.printf "plan: %s: %s, %.1f s\n%!" line how (Unix.gettimeofday () -. t)

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (wait_for (service "mount") 100);
  ocamlrun "tmpfs.byte";
  (* ata, or vblkd on AArch64: the other finds nothing and ends *)
  ignore (Mynos.spawn ~io:true "vblkd" [| "vblkd" |]);
  ocamlrun ~io:true "ata.byte";
  ocamlrun "fatfs.byte";
  ocamlrun ~io:true "pagerd.byte";
  ignore (wait_for (service "pager") 200);
  ignore (wait_for (fun () -> Sys.file_exists "/tmp") 200);
  ignore (wait_for (fun () -> Sys.file_exists "/home/user") 200);
  In_channel.with_open_text "/plan" In_channel.input_all
  |> String.split_on_char '\n' |> List.filter (fun l -> l <> "" && l.[0] <> '#') |> List.iter run;
  Mynos.sleep 1.5;                              (* the disk written *)
  Printf.printf "plan: ended\n%!"
