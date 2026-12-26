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
   key through the bridge may not start one.

   Whose a recording is (mynos-t6ra.6, doc/decisions/users.md): an
   administrator's, and another machine's, has everybody's messages; another
   user's, its own programs' only (the kernel's, for a traced of the system:
   Tracer.start_for). In the kernel every one is this process's, so what the
   kernel holds to its owner is held here to who asked: a user's gives way to
   everybody's, not the reverse; nobody else stops or reads it; it is dropped
   when who asked ends. One stopped is kept a minute from who may not read it. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("traced: " ^ s ^ "\n")) fmt

let lock = Mutex.create ()
let with_lock f = Mutex.protect lock f

let events = Buffer.create 65536
let recording = ref false
let until = ref 0.
let lost = ref 0
let khz = ref 0.
let max_bytes = 16 * 1024 * 1024
type whose = Everybody | User of int
let whose = ref Everybody
let asked_by = ref 0                     (* that process, for a user's *)
let gave_way = ref Everybody             (* the user whose recording an administrator's ended: to be told *)
let touched = ref neg_infinity           (* when it was last asked for, once stopped *)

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

(* under the lock: a user's recording gone, its events with it *)
let drop why =
  recording := false;
  Buffer.clear events;
  khz := 0.;
  touched := neg_infinity;
  log "a user's recording dropped (%s)" why

(* the recorder in the kernel, which an administrator's own recording may take
   from a user's: it is that program's then, not to be stopped or freed here *)
let taken = "busy: an administrator is recording: this recording is over"
let ours f = match f () with
  | v -> v
  | exception Mynos.Error (_, c) when Mynos.error_name c = "deny" ->
    gave_way := !whose; drop "an administrator records"; failwith taken

let alive pid = match Mynos.process_info pid with Some i -> i.Mynos.alive | None -> false

(* the kernel's buffer read often, so that it does not fill *)
let rec drain () =
  with_lock (fun () ->
      if !whose <> Everybody && (!recording || !khz <> 0.) && not (alive !asked_by) then begin
        if !recording then (try Tracer.stop (); Tracer.free () with Mynos.Error _ -> ());
        drop "who asked for it ended"
      end;
      if !recording then try ours @@ fun () ->
        let s = Tracer.read () in
        if Buffer.length events + String.length s <= max_bytes then Buffer.add_string events s
        else lost := !lost + String.length s / 96;
        if Mynos.uptime () > !until then stop_now "its time was over"
      with Failure _ -> ());
  Thread.delay 0.05;
  drain ()

let who (caller : Ipc.caller) =
  match Ipc.remote caller with
  | Some r -> r.Ipc.machine
  | None when Ipc.bridged caller ->
    failwith "not_allowed: a machine that proved no key may not record this one"
  | None -> "here"

(* whose recording this caller asks for *)
let asks (caller : Ipc.caller) =
  if Ipc.bridged caller then Everybody else
    let id = Identity.of_pid caller.pid in
    if id.user < 0 || id.confined then failwith "denied: no recording from inside a fence"
    else if Identity.admin id then Everybody else User id.user

let may_have caller = match asks caller with Everybody -> true | u -> u = !whose
let told caller = match asks caller with User _ as u when u = !gave_way -> failwith taken | _ -> ()

let start (caller : Ipc.caller) seconds =
  let by = who caller in
  let mine = asks caller in
  with_lock (fun () ->
      if !recording && not (mine = Everybody && !whose <> Everybody) then
        failwith "busy: this machine is recording already";
      if not (may_have caller) && Mynos.uptime () < !touched +. 60. then
        failwith "busy: another's recording is still being read";
      (try match mine with
         | User n when n <> Unix.getuid () -> Tracer.start_for n
         | _ -> Tracer.start ()
       with Tracer.Busy ->
         failwith "busy: a program of this machine is recording (one recording at a time)");
      if !recording then (gave_way := !whose; log "a user's recording gives way");
      if !gave_way = mine then gave_way := Everybody;
      whose := mine;
      asked_by := caller.pid;
      khz := 0.;
      touched := neg_infinity;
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
      told caller;
      if (!recording || !khz <> 0.) && not (may_have caller) then failwith "denied: another's recording";
      if !recording then ours (fun () -> stop_now "asked");
      touched := Mynos.uptime ();
      if !khz = 0. then failwith "not_found: nothing recorded yet";
      (Buffer.length events, !khz, !lost))

let chunk caller off =
  with_lock (fun () ->
      told caller;
      if not (may_have caller) then failwith "denied: another's recording";
      if !recording then failwith "busy: still recording: stop it first";
      touched := Mynos.uptime ();
      let len = Buffer.length events in
      if off < 0 || off > len then failwith "invalid: an offset outside the recording";
      Buffer.sub events off (min Tracing.chunk_size (len - off)))

let () =
  ignore (Thread.create drain ());
  log "service trace";
  Tracing.serve ~spawn:(fun f -> ignore (Thread.create f ())) "trace"
    { Tracing.handle = fun (type a) caller (r : a Tracing.request) : a ->
          match r with
          | Tracing.Start s -> start caller s
          | Tracing.Stop () -> stop caller
          | Tracing.Chunk o -> chunk caller o }
