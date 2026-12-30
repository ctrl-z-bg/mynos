(* pantheond: serves pantheon/1 (mynos-6qs2.1). The machine: simh's pdp11
   with Unix V7, saved when job (job.c), inside it, waits for a request. No
   console: the request and the answer are on the machine's second disk, a
   file, and job knows from wait(2) when the command has ended.
     pantheond FOLDER     FOLDER: d and ready.sav (prepare.simh), and pdp11 *)

let home = if Array.length Sys.argv > 1 then Sys.argv.(1) else "/usr/local/share/pantheon/unix-v7"
let block = 512
let answer_at = 2000 and output_at = 2001              (* job.c's HDR and OUT *)
let room = 400_000                     (* V7's disk has 594 KB free, for the text and the output *)

let read f = In_channel.with_open_bin f In_channel.input_all
let disk = lazy (read (home ^ "/d"))
let write f parts = Out_channel.with_open_bin f (fun c -> List.iter (Out_channel.output_string c) parts)
let blocks n = (n + block - 1) / block
let padded s = s ^ String.make (blocks (String.length s) * block - String.length s) '\000'

let count = ref 0

let run command text limit =
  if String.length command + String.length text > room then failwith "too much: 400 KB for command and text";
  let t0 = Mynos.uptime () in
  incr count;
  let w = Printf.sprintf "/tmp/pantheon-%d" !count in
  Sys.mkdir w 0o700;
  let file n = w ^ "/" ^ n in
  Fun.protect ~finally:(fun () ->
      List.iter (fun n -> try Sys.remove (file n) with Sys_error _ -> ()) [ "d"; "x"; "ini" ];
      try Sys.rmdir w with Sys_error _ -> ()) @@ fun () ->
  let command = command ^ "\n" in
  write (file "d") [ Lazy.force disk ];
  write (file "x") [ padded (Printf.sprintf "R %d %d\n" (String.length command) (String.length text));
                     padded command; padded text ];
  (* (its last lines end the simulator whatever stops the machine: nothing of
     a request's ever comes to simh's own prompt, which has the host's files) *)
  write (file "ini") [ Printf.sprintf "cd %s\nset cpu 11/45 256K\nset cpu idle\nrestore -f -q %s/ready.sav\n\
                                       expect \"P11-DONE\"\ncontinue\nexit\n" w home ];
  let pid = Mynos.spawn (home ^ "/pdp11") [| "pdp11"; "-q"; file "ini" |] in
  let over = ref false and late = ref false in
  ignore (Thread.create (fun () ->
      let stop = Mynos.uptime () +. limit in
      while not !over && Mynos.uptime () < stop do Mynos.sleep 0.1 done;
      if not !over then (late := true; try Mynos.kill pid with _ -> ())) ());
  ignore (Mynos.wait pid);
  over := true;
  if !late then failwith (Printf.sprintf "not over in %g seconds" limit);
  let x = read (file "x") in
  let sub at n = if at * block + n > String.length x then failwith "the machine's answer is cut short"
    else String.sub x (at * block) n in
  match Scanf.sscanf (try sub answer_at 40 with Failure _ -> "") "A %d %d %d" (fun s o e -> (s, o, e)) with
  | exception _ -> failwith "the machine stopped without an answer"
  | s, o, e ->
    { Pantheon.status = (if s land 127 <> 0 then 128 + s land 127 else s lsr 8);
      output = sub output_at o; errors = sub (output_at + blocks o) e;
      seconds = Mynos.uptime () -. t0 }

let () =
  Pantheon.serve { Pantheon.handle = fun (type a) _ (r : a Pantheon.request) : a ->
      match r with
      | Machines -> [ ("unix-v7", "Unix, seventh edition (Bell Labs, 1979), on a PDP-11/45 with 256 KB") ]
      | Run ("unix-v7", command, text, limit) ->
        run command text (if limit <= 0. then 10. else Float.min limit 600.)
      | Run (m, _, _, _) -> failwith ("no machine " ^ m) }
