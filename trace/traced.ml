(* traced: this machine's event recorder as a service (trace/1, module
   Tracing; mynos-hhmr.13), so that another machine records it with
   itself (trace -m). Started by hand (traced.byte &); called from
   another machine through the IPC bridge once exported
   (/etc/ipc/exports: "trace full").

   One recording at a time. It records the whole machine until stopped,
   or until the seconds its start asked for (at most an hour) are over,
   or until it holds 16 MB of events (the rest counted as lost); then it
   keeps them for whoever fetches them, until the next start. Every
   message's first bytes are in a recording: a machine that proved no
   key through the bridge may not start one. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("traced: " ^ s ^ "\n")) fmt

let lock = Mutex.create ()
let with_lock f = Mutex.protect lock f

let events = Buffer.create 65536
let recording = ref false
let until = ref 0.
let lost = ref 0
let khz = ref 0.
let max_bytes = 16 * 1024 * 1024

(* under the lock: the recording ended, its events all read *)
let stop_now why =
  Tracer.stop ();
  Buffer.add_string events (Tracer.read ());
  let i = Tracer.info () in
  Tracer.free ();
  recording := false;
  khz := i.Tracer.khz;
  lost := !lost + i.Tracer.dropped_now;
  log "stopped (%s): %d bytes" why (Buffer.length events)

(* the kernel's buffer read often, so that it does not fill *)
let rec drain () =
  with_lock (fun () ->
      if !recording then begin
        let s = Tracer.read () in
        if Buffer.length events + String.length s <= max_bytes then Buffer.add_string events s
        else lost := !lost + String.length s / 96;
        if Mynos.uptime () > !until then stop_now "its time was over"
      end);
  Thread.delay 0.05;
  drain ()

let who (caller : Ipc.caller) =
  match Ipc.remote caller with
  | Some r -> r.Ipc.machine
  | None when Ipc.bridged caller ->
    failwith "not_allowed: a machine that proved no key may not record this one"
  | None -> "here"

let start caller seconds =
  let by = who caller in
  with_lock (fun () ->
      if !recording then failwith "busy: this machine is recording already";
      (try Tracer.start () with Tracer.Busy ->
         failwith "busy: a program of this machine is recording (one recording at a time)");
      Buffer.clear events;
      lost := 0;
      recording := true;
      let seconds = if seconds > 0. then Float.min seconds 3600. else 600. in
      until := Mynos.uptime () +. seconds;
      log "recording for %s, %g s at most" by seconds);
  Tracing.own_name ()

let stop caller =
  ignore (who caller);
  with_lock (fun () ->
      if !recording then stop_now "asked";
      if !khz = 0. then failwith "not_found: nothing recorded yet";
      (Buffer.length events, !khz, !lost))

let chunk off =
  with_lock (fun () ->
      if !recording then failwith "busy: still recording: stop it first";
      let len = Buffer.length events in
      if off < 0 || off > len then failwith "invalid: an offset outside the recording";
      Buffer.sub events off (min Tracing.chunk_size (len - off)))

let () =
  ignore (Thread.create drain ());
  log "service trace";
  Tracing.serve ~spawn:(fun f -> ignore (Thread.create f ())) "trace"
    { Tracing.handle = fun (type a) caller (r : a Tracing.request) : a ->
          (* (everybody's messages: the system's and the administrators') *)
          if not (Ipc.bridged caller) && not (Identity.admin (Identity.of_pid caller.Ipc.pid)) then
            failwith "denied: a recording has every program's messages: an administrator's";
          match r with
          | Tracing.Start s -> start caller s
          | Tracing.Stop () -> stop caller
          | Tracing.Chunk o -> chunk o }
