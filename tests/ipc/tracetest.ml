(* tests/ipc: a recording of two machines joined (mynos-hhmr.13, module
   Tracing). Run by tools/run-tests.sh on B, after A runs traced and
   exports it ("trace full b"), and B imported a/trace and a/fatfs:

     tracetest.byte MACHINE        the checks
     tracetest.byte MACHINE list   a few calls to MACHINE's fatfs (a
                                   command for trace -m to record)

   The checks: this machine and A recorded together while B lists A's
   disk and reads a file there; both recordings hold events and the
   bridge's marks; the messages are found on both sides and joined, in
   time order once A's clock is placed (between its start's marks, within
   what the messages allow); the file saved and loaded
   again; the JSON for Perfetto has both machines and the arrows between
   them; a second start while A records is refused. One line per check,
   "tracetest: ok NAME" or "tracetest: FAIL NAME: WHY", then
   "tracetest: done N failed". *)

let failed = ref 0

let check name ok detail =
  if ok then Printf.printf "tracetest: ok %s\n%!" name
  else begin
    incr failed;
    Printf.printf "tracetest: FAIL %s: %s\n%!" name (detail ())
  end

let message = function
  | Ipc.Remote_error (_, m) | Failure m -> m
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | e -> Printexc.to_string e

let has s p =
  let n = String.length p in
  let rec go i = i + n <= String.length s && (String.sub s i n = p || go (i + 1)) in
  go 0

(* the disk's service: fatfs, or ext2; the machines of a test have the same *)
let the_disk = match Mount.call (Mount.Resolve "/mnt/disk0") with "ext2", _, _ -> "/ext2" | _ | exception _ -> "/fatfs"

let work machine =
  let c = Fs.connect (machine ^ the_disk) in
  ignore (Fs.call c (Fs.List "etc/ipc"));
  let fd = Fs.call c (Fs.Open ("etc/ipc/hello.txt", 0)) in
  ignore (Fs.call c (Fs.Read (fd, 100)));
  Fs.call c (Fs.Close fd)

let bridge_marks (r : Tracer.recording) =
  Array.fold_left (fun n (e : Tracer.event) ->
      if e.kind = Tracer.Mark && Tracer.is_bridge_mark e.data then n + 1 else n) 0 r.events

let () =
  let machine = Sys.argv.(1) in
  if Array.length Sys.argv > 2 && Sys.argv.(2) = "list" then begin
    (match Fs.call (Fs.connect (machine ^ the_disk)) (Fs.List "etc/ipc") with
     | l -> Printf.printf "tracetest: %d files on %s\n%!" (List.length l) machine
     | exception e -> Printf.printf "tracetest: list: %s\n%!" (message e));
    (match work machine with
     | () -> Printf.printf "tracetest: read a file on %s\n%!" machine
     | exception e -> Printf.printf "tracetest: read: %s\n%!" (message e));
    exit 0
  end;
  (match Tracing.record ~limit:120. ~machines:[ machine ] ~at_start:(fun () -> work machine)
           (fun () -> true) with
   | exception e -> check "recorded" false (fun () -> message e)
   | t ->
     check "recorded" true (fun () -> "");
     (match t.parts with
      | [ here; there ] ->
        check "two machines" (there.machine = machine && List.mem machine there.names)
          (fun () -> String.concat " " there.names);
        let n r = Array.length r.Tracer.events in
        check "events on both" (n here.recording > 0 && n there.recording > 0)
          (fun () -> Printf.sprintf "%d and %d" (n here.recording) (n there.recording));
        check "the bridge's marks on both"
          (bridge_marks here.recording >= 4 && bridge_marks there.recording >= 4)
          (fun () -> Printf.sprintf "%d and %d" (bridge_marks here.recording)
              (bridge_marks there.recording));
        let ways a = List.length (List.filter (fun (p, _, _, _) -> p = a) t.arrows) in
        check "messages joined, both ways" (ways 0 >= 3 && ways 1 >= 3)
          (fun () -> Printf.sprintf "%d there, %d back" (ways 0) (ways 1));
        (* between its start's two marks, and within what the messages allow *)
        check "placed" (there.within < 1000.)
          (fun () -> Printf.sprintf "give or take %g ms (by the messages: %b)" there.within
              there.by_messages);
        (* the suite's two machines run on one processor: one rate. Each was
           off by one tick, 10 ms, over the whole recording (mynos-odrx) *)
        let khz p = p.Tracing.info.Tracer.khz and long p =
          Array.fold_left (fun m (e : Tracer.event) -> Float.max m e.time) 0.
            p.Tracing.recording.events -. p.offset in
        let rates = Printf.sprintf "%.0f and %.0f kHz, over %.1f and %.1f ms" (khz here) (khz there)
            (long here) (long there) in
        Printf.printf "tracetest: note clocks at %s\n%!" rates;
        check "the same clock's rate on both" (Float.abs (khz here /. khz there -. 1.) < 0.002)
          (fun () -> rates);
        let late = List.filter (fun (_, (s : Tracer.event), _, (r : Tracer.event)) ->
            r.time < s.time -. 0.001) t.arrows in
        check "every message received after it was sent" (late = [])
          (fun () -> Printf.sprintf "%d before, by %g ms at most, of %d; %s" (List.length late)
              (List.fold_left (fun m (_, (s : Tracer.event), _, (r : Tracer.event)) ->
                   Float.max m (s.time -. r.time)) 0. late)
              (List.length t.arrows) rates);
        (match Tracing.save "/tmp/tracetest.trace" t; Tracing.load "/tmp/tracetest.trace" with
         | t' ->
           check "saved and loaded" (Tracing.is_joined "/tmp/tracetest.trace"
                                     && List.length t'.parts = 2
                                     && List.length t'.arrows = List.length t.arrows)
             (fun () -> Printf.sprintf "%d parts, %d arrows" (List.length t'.parts)
                 (List.length t'.arrows))
         | exception e -> check "saved and loaded" false (fun () -> message e));
        let json = Tracing.to_json t in
        check "Perfetto: both machines, arrows"
          (has json ("\"" ^ machine ^ ": ") && has json "\"cat\": \"bridge\", \"name\": \"message\"")
          (fun () -> Printf.sprintf "%d bytes" (String.length json))
        ;
        check "Perfetto: the JSON reads" (match Json.of_string json with _ -> true | exception _ -> false)
          (fun () -> "it does not parse")
      | l -> check "two machines" false (fun () -> Printf.sprintf "%d parts" (List.length l))));
  (* one recording at a time there *)
  (match
     let c = Tracing.connect machine in
     ignore (Tracing.call c (Tracing.Start 30.));
     let second = try ignore (Tracing.call c (Tracing.Start 30.)); "" with e -> message e in
     ignore (Tracing.call c (Tracing.Stop ()));
     second
   with
   | m -> check "a second start refused" (has m "busy") (fun () -> if m = "" then "started" else m)
   | exception e -> check "a second start refused" false (fun () -> message e));
  Printf.printf "tracetest: done %d failed\n%!" !failed
