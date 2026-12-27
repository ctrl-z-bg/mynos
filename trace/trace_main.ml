(* trace: the event recorder's command (doc/decisions/tracer.md).

     trace COMMAND...              run it (sh -c), record, print the calls
     trace -o FILE COMMAND...      and save the recording in FILE
     trace -s SECONDS [-o FILE]    record the whole system for a while
     trace show FILE               the events of a recording
     trace calls FILE              its calls, nested, with their durations
     trace json FILE OUT           for Perfetto (ui.perfetto.dev)
     trace measure FILE            what the agents' tasks cost the machines:
                                   time, tokens, messages between them,
                                   the balance (mynos-hhmr.14)
     trace -m MACHINES ...         other machines recorded too, and joined
                                   (MACHINES: "pc" or "pc,pi400"; their
                                   traced, imported as pc/trace; module
                                   Tracing, mynos-hhmr.13)

   An administrator records everybody, another user its own programs
   (doc/decisions/users.md).

   A recording is kept in memory and written at the end, so that the
   recorder's own writes are not in it. Default file: /tmp/last.trace. *)

let usage () =
  prerr_string
    "usage: trace [-m MACHINES] [-o FILE] COMMAND...   run a command and record it\n\
    \       trace [-m MACHINES] [-o FILE] -s SECONDS   record the whole system (your programs, if you are no administrator)\n\
    \       trace show FILE | calls FILE | json FILE OUT.json | measure FILE\n";
  exit 2

(* a user's recording ends when an administrator begins one *)
let denied f = try f () with
  | Mynos.Error ("trace", c) when Mynos.error_name c = "deny" ->
    prerr_endline "trace: denied: in a fence, or an administrator has begun a recording: this one is over";
    exit 1

let only_mine () =
  if not (Identity.admin (Identity.of_pid 0)) then
    prerr_endline "trace: your programs' events only (everybody's: an administrator)"

(* record: start, [at_start], then read the kernel's buffer often until
   [finished] *)
let record ~at_start finished =
  denied @@ fun () ->
  let buf = Buffer.create 65536 in
  (try Tracer.start () with Tracer.Busy ->
     prerr_endline "trace: another program is recording (one recording at a time)";
     exit 1);
  only_mine ();
  at_start ();
  let rec loop () =
    Buffer.add_string buf (Tracer.read ());
    if not (finished ()) then (Mynos.sleep 0.05; loop ()) in
  loop ();
  Tracer.stop ();
  Buffer.add_string buf (Tracer.read ());
  let i = Tracer.info () in
  Tracer.free ();
  (Buffer.contents buf, i)

let finish file (raw, info) ~show =
  (try Tracer.save file ~raw info
   with Sys_error e -> Printf.eprintf "trace: %s\n" e);
  let r = Tracer.of_raw ~raw info in
  if show then begin
    print_string "\n";
    Tracer.print_calls stdout r
  end;
  Printf.printf "recording: %s (%d events%s); trace show/calls/json %s\n%!"
    file (Array.length r.Tracer.events)
    (if r.dropped > 0 then Printf.sprintf ", %d lost" r.dropped else "") file

(* the command, under sh; a domain waits for it while this one records *)
let run file command =
  let cmd = String.concat " " command in
  let finished = Atomic.make false in
  let waiter = ref None in
  let result = record
      ~at_start:(fun () ->
          let pid = Mynos.spawn ~env:(Mynos.environment ()) "ocamlrun"
              [| "ocamlrun"; "/bin/sh.byte"; "-c"; cmd |] in
          waiter := Some (Domain.spawn (fun () ->
              ignore (Mynos.wait pid);
              Atomic.set finished true)))
      (fun () -> Atomic.get finished) in
  Option.iter Domain.join !waiter;
  finish file result ~show:true

let system file seconds =
  let until = Mynos.uptime () +. seconds in
  finish file (record ~at_start:ignore (fun () -> Mynos.uptime () >= until)) ~show:false

(* with other machines: their recorders started after this one's, the
   recordings joined (Tracing) *)
let joined machines file ~at_start finished ~show =
  denied @@ fun () ->
  match Tracing.record ~machines ~at_start finished with
  | exception Tracer.Busy ->
    prerr_endline "trace: another program is recording (one recording at a time)"; exit 1
  | exception Failure m -> prerr_endline ("trace: " ^ m); exit 1
  | t ->
    (try Tracing.save file t with Sys_error e -> Printf.eprintf "trace: %s\n" e);
    if show then (print_string "\n"; Tracing.print_calls stdout t);
    Printf.printf "recording: %s (%s; %d messages between them); trace calls/json %s\n%!" file
      (String.concat ", " (List.map (fun (p : Tracing.part) ->
           Printf.sprintf "%s %d events" p.machine (Array.length p.recording.Tracer.events))
           t.parts))
      (List.length t.arrows) file

let run_joined machines file command =
  let cmd = String.concat " " command in
  let finished = Atomic.make false in
  let waiter = ref None in
  joined machines file ~show:true
    ~at_start:(fun () ->
        let pid = Mynos.spawn ~env:(Mynos.environment ()) "ocamlrun"
            [| "ocamlrun"; "/bin/sh.byte"; "-c"; cmd |] in
        waiter := Some (Domain.spawn (fun () ->
            ignore (Mynos.wait pid);
            Atomic.set finished true)))
    (fun () -> Atomic.get finished);
  Option.iter Domain.join !waiter

let load f = try Tracing.load f with Failure m | Sys_error m -> prerr_endline ("trace: " ^ m); exit 1

let () =
  let args = List.tl (Array.to_list Sys.argv) in
  match args with
  | [ "show"; f ] ->
    if Tracing.is_joined f then Tracing.print_events stdout (load f)
    else Tracer.print_events stdout (Tracer.load f)
  | [ "calls"; f ] ->
    if Tracing.is_joined f then Tracing.print_calls stdout (load f)
    else Tracer.print_calls stdout (Tracer.load f)
  | [ "measure"; f ] -> Tracing.print_measures stdout (load f)
  | [ "json"; f; out ] ->
    let json = if Tracing.is_joined f then Tracing.to_json (load f)
      else Tracer.to_json (Tracer.load f) in
    Save.with_open_bin out (fun oc -> output_string oc json);
    Printf.printf "%s: open it in ui.perfetto.dev\n" out
  | _ ->
    (* the options, in any order, then the command *)
    let rec opts file secs machines = function
      | "-o" :: f :: rest -> opts (Some f) secs machines rest
      | "-s" :: n :: rest ->
        (match float_of_string_opt n with
         | Some s when s > 0. -> opts file (Some s) machines rest
         | _ -> usage ())
      | "-m" :: m :: rest ->
        opts file secs (machines @ List.filter (( <> ) "") (String.split_on_char ',' m)) rest
      | rest -> (file, secs, machines, rest) in
    let file, secs, machines, command = opts None None [] args in
    let file = Option.value file ~default:"/tmp/last.trace" in
    match secs, machines, command with
    | Some s, [], [] -> system file s
    | Some s, _ :: _, [] ->
      let until = Mynos.uptime () +. s in
      joined machines file ~show:false ~at_start:ignore (fun () -> Mynos.uptime () >= until)
    | None, [], (_ :: _ as command) -> run file command
    | None, _ :: _, (_ :: _ as command) -> run_joined machines file command
    | _ -> usage ()
