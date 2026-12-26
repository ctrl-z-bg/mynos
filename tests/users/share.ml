(* share: what a user's program opens to the others and what it takes from them
   (mynos-t6ra.6, tests/users/openings.py). Lines "share: ...".
     serve NAME open|closed SECONDS   a service that tells each caller its user
     ask NAME...                      what each says, or the error
     claim NAME... -- SERVICE FILE    NAMEs of the system's registered, then
                                      FILE asked of the file service SERVICE
     listed NAME...                   which of them the registry's list has
     record SECONDS                   the recorder's events: how many of a
                                      user's programs, of others' only, interrupts
     traced start|stop|chunk          asked of the service trace
     traced hold SECONDS              started, and stopped after that long
     others                           rtcd asked for the events of any call there is
     hear SECONDS                     what comes to a port of ours, the name ear
     terminal USER PASSWORD NAME      userd asked for su's terminal at the port of NAME
     ring                             mediad asked for the microphone as rtcd does *)

let say fmt = Printf.ksprintf (fun s -> Printf.printf "share: %s\n%!" s) fmt
let first m = String.concat ":" (List.filteri (fun i _ -> i < 2) (String.split_on_char ':' m))
let error = function
  | Ipc.Remote_error (_, m) | Failure m -> first m
  | Mynos.Error (_, c) -> "error " ^ Mynos.error_name c
  | Tracer.Busy -> "busy"
  | e -> Printexc.to_string e
let try_ what f = match f () with s -> say "%s: %s" what s | exception e -> say "%s: %s" what (error e)
let user pid = (Identity.of_pid pid).Identity.user

let serve name opened seconds =
  let port = Mynos.register name in
  say "%s: %b" name (not opened || Identity.open_port port);
  ignore (Thread.create (fun () -> Thread.delay seconds; exit 0) ());
  while true do
    let ch = Mynos.listen port in
    (try Mynos.send ch (Printf.sprintf "%d answers %d" (Unix.getuid ()) (user (Mynos.channel_peer ch))) with Mynos.Error _ -> ());
    (try ignore (Mynos.recv ~timeout:2. ch) with Mynos.Error _ -> ());
    Mynos.free_channel ch
  done

let ask name = try_ name (fun () ->
    let ch = Mynos.connect (Mynos.lookup name) in
    let r = Mynos.recv ~timeout:5. ch in
    Mynos.free_channel ch; r)

let rec split = function "--" :: l -> ([], l) | x :: l -> let a, b = split l in (x :: a, b) | [] -> ([], [])

let record seconds =
  Tracer.start ();
  let b = Buffer.create 65536 and until = Mynos.uptime () +. seconds in
  while Mynos.uptime () < until do Buffer.add_string b (Tracer.read ()); Mynos.sleep 0.02 done;
  Tracer.stop ();
  Buffer.add_string b (Tracer.read ());
  let i = Tracer.info () in
  Tracer.free ();
  let r = Tracer.of_raw ~raw:(Buffer.contents b) i in
  let me = Unix.getuid () in
  let mine = ref 0 and others = ref 0 and irqs = ref 0 in
  Array.iter (fun (e : Tracer.event) ->
      let u p = if p > 0 then user p else -1 in
      match e.kind with
      | Tracer.Process -> ()
      | Tracer.Irq -> incr irqs
      | _ ->
        (* (a process that has ended is nobody's by now: not counted) *)
        if u e.pid = me || u e.peer = me then incr mine
        else if u e.pid >= 0 && u e.peer >= 0 then incr others) r.Tracer.events;
  say "recorded: mine %d others %d irqs %d" !mine !others !irqs

let traced = function
  | "start" -> try_ "traced start" (fun () -> ignore (Tracing.call (Tracing.connect "") (Tracing.Start 20.)); "ok")
  | "stop" -> try_ "traced stop" (fun () -> let n, _, _ = Tracing.call (Tracing.connect "") (Tracing.Stop ()) in Printf.sprintf "%d events" (n / 96))
  | _ -> try_ "traced chunk" (fun () -> string_of_int (String.length (Tracing.call (Tracing.connect "") (Tracing.Chunk 0)) / 96) ^ " events")

let ring () = try_ "ring" (fun () ->
    let ch = Mynos.connect (Mynos.lookup "media") in
    let w = Wire.writer () in
    Wire.write w Wire.string "rtcring/1"; Wire.write w Wire.int 2; Wire.write w Wire.float 1.;
    Mynos.send ch (Wire.contents w);
    let r = Wire.reader (Mynos.recv ~timeout:5. ch) in
    if Wire.read r Wire.int = 0 then "taken" else first (Wire.read r Wire.string))

(* the groups and numbers a page's call is likely to have: the first ones, few, as
   rtcd is busy with the call meanwhile (800 took more than a minute on an i386
   beside three suites) *)
let others () = try_ "others' calls" (fun () ->
    let port = Mynos.lookup "rtc" and found = ref 0 and at = ref "" in
    for group = 0 to 24 do
      for id = 1 to 4 do
        let ch = Mynos.connect port in
        let w = Wire.writer () in
        Wire.write w Wire.string "rtc/1"; Wire.write w Wire.int 0; Wire.write w Wire.string "events"; Wire.write w Wire.int group;
        Wire.write w (Wire.list Wire.float) [ float id ]; Wire.write w (Wire.list Wire.string) [];
        Mynos.send ch (Wire.contents w);
        if Wire.read (Wire.reader (Mynos.recv ~timeout:5. ch)) Wire.int = 0 then (incr found; at := Printf.sprintf "%s %d/%d" !at group id);
        Mynos.free_channel ch
      done
    done;
    Printf.sprintf "%d found%s" !found !at)

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "serve"; name; how; s ] -> (try serve name (how = "open") (float_of_string s) with e -> say "%s: %s" name (error e))
  | "ask" :: names -> List.iter ask names
  | "claim" :: l ->
    let names, rest = split l in
    List.iter (fun n -> try_ ("claim " ^ n) (fun () -> ignore (Mynos.register n); "mine")) names;
    (match rest with
     | [ service; file ] ->
       Mynos.sleep 2.5;                        (* (what is remembered for 2 s, asked again) *)
       try_ file (fun () ->
           let c = Fs.connect service in
           let fd = Fs.call c (Fs.Open (file, 0)) in Fs.call c (Fs.Close fd); "read")
     | _ -> ())
  | "listed" :: names ->
    let l = Mynos.registered () in
    List.iter (fun n -> say "listed %s: %s" n (String.concat "," (List.filter_map (fun (m, _, p) -> if m = n then Some (string_of_int (user p)) else None) l))) names
  | [ "record"; s ] -> (try record (float_of_string s) with e -> say "recorded: %s" (error e))
  | [ "traced"; "hold"; s ] -> traced "start"; Mynos.sleep (float_of_string s); traced "stop"
  | "traced" :: l -> List.iter traced l
  | [ "ring" ] -> ring ()
  | [ "hear"; s ] ->
    let port = Mynos.register "ear" in
    say "listening";
    ignore (Thread.create (fun () -> Thread.delay (float_of_string s); say "heard: nobody"; exit 0) ());
    let ch = Mynos.listen port in
    try_ "heard" (fun () -> Printf.sprintf "%S" (Mynos.recv ~timeout:8. ch)); exit 0
  | [ "terminal"; user; password; name ] ->
    try_ ("terminal at " ^ name) (fun () -> ignore (Users.call (Users.Terminal (user, password, (Mynos.lookup name, "", "echo spoken")))); "started");
    Mynos.sleep 3.
  | [ "others" ] -> others ()
  | _ -> exit 2
