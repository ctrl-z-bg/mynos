(* timed: the time from the network (doc/decisions/timed.md). A Raspberry
   Pi 4 has no real-time clock: MyNOS's starts there at its kernel's last
   commit. A Pi 5's (pistatd's, mynos-lm9z.13) gives the time at boot, if
   later than that; NTP's goes back into it. Once the network is up, timed
   asks NTP servers (RFC 4330, SNTP) and sets the clock; then each hour, as
   any clock drifts. It serves time/1 (module Timed): how it went, and ask
   again now.

   The servers: /etc/ntp, one a line (NAME or ADDRESS, or either:PORT; #
   a comment), or the word off: none asked. Without the file, three of
   pool.ntp.org's.

   Anyone on the way can answer for a server, or a server be wrong: an
   answer must carry back the random number of the question, and come from
   whom it was asked; of several servers' answers the middle one counts;
   and once the clock is set, a jump of more than 1000 s needs two servers
   that agree. *)

external set_time : float -> unit = "caml_mynos_set_time"

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("timed: " ^ s)) fmt

let servers_file = "/etc/ntp"
let pool = [ "0.pool.ntp.org"; "1.pool.ntp.org"; "2.pool.ntp.org" ]

(* the servers to ask; [] : off *)
let servers () =
  match In_channel.with_open_bin servers_file In_channel.input_lines with
  | exception Sys_error _ -> pool
  | lines ->
    let lines = List.filter_map (fun l ->
        let l = match String.index_opt l '#' with Some i -> String.sub l 0 i | None -> l in
        match String.trim l with "" -> None | l -> Some l) lines in
    if lines = [ "off" ] then [] else if lines = [] then pool else lines

(* {1 SNTP} *)

let ntp_epoch = 2208988800.                     (* 1900 to 1970, in seconds *)

let u32 s i =
  let b k = float (Char.code s.[i + k]) in
  (((b 0 *. 256. +. b 1) *. 256.) +. b 2) *. 256. +. b 3

(* a timestamp of 64 bits; past 2036 the seconds start again at 0 *)
let timestamp s i =
  let sec = u32 s i in
  let sec = if sec < 2147483648. then sec +. 4294967296. else sec in
  sec +. u32 s (i + 4) /. 4294967296. -. ntp_epoch

(* the earliest time a server may say: MyNOS's own, 2026-12-01 *)
let earliest = 1796083200.

let host_port s =
  match String.rindex_opt s ':' with
  | Some i ->
    (match int_of_string_opt (String.sub s (i + 1) (String.length s - i - 1)) with
     | Some p when p > 0 && p < 65536 -> (String.sub s 0 i, p)
     | _ -> (s, 123))
  | None -> (s, 123)

(* how far behind the clock is, by [server], and how far off that may be
   (half the round trip: the answer's way may have been all of it); raises
   Failure *)
let ask server =
  let net = Net.connect () in
  let host, port = host_port server in
  let address =
    if String.for_all (fun c -> c = '.' || (c >= '0' && c <= '9')) host then host
    else Net.call net (Net.Resolve host) in
  let u = Net.call net (Net.Udp_bind 0) in
  Fun.protect ~finally:(fun () -> try Net.call net (Net.Close u) with _ -> ()) (fun () ->
      Net.call net (Net.Set_timeout (u, 3000));
      (* version 4, client; the transmit time, which comes back as the
         answer's originate time: random, not ours (nobody learns our clock,
         nobody answers without having seen the question) *)
      let cookie = String.init 8 (fun _ -> Char.chr (Random.int 256)) in
      let t1 = Mynos.time () and u1 = Mynos.uptime () in
      ignore (Net.call net (Net.Send_to (u, address, port, "\x23" ^ String.make 39 '\000' ^ cookie)));
      let rec answer tries =
        if tries = 0 then failwith "no good answer";
        let from, _, s = Net.call net (Net.Recv_from (u, 256)) in
        if from = address && String.length s >= 48 && String.sub s 24 8 = cookie then s
        else answer (tries - 1) in
      let s = answer 5 in
      let t4 = t1 +. (Mynos.uptime () -. u1) in
      let flags = Char.code s.[0] and stratum = Char.code s.[1] in
      if flags land 7 <> 4 then failwith "not a server's answer";
      if stratum = 0 then failwith ("refused: " ^ String.escaped (String.sub s 12 4));
      if flags lsr 6 = 3 || stratum > 15 then failwith "its clock is not set";
      let t2 = timestamp s 32 and t3 = timestamp s 40 in
      if t3 < earliest then failwith "its time is in the past";
      (((t2 -. t1) +. (t3 -. t4)) /. 2., Float.max 0.001 (((t4 -. t1) -. (t3 -. t2)) /. 2.)))

let message = function
  | Failure m -> m
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error (_, code) -> Mynos.error_name code
  | e -> Printexc.to_string e

(* {1 The clock} *)

let state = ref { Timed.synchronized = false; server = ""; offset = 0.; age = 0.; error = "" }
let when_ = ref 0.                              (* [state]'s, since boot *)
let lock = Mutex.create ()                      (* one round at a time *)
let last_round = ref neg_infinity

(* under this, or under what the answer may be off by, the clock is right *)
let tolerance = 0.1
let jump = 1000.

let text_of_offset o =
  Printf.sprintf "%.3f s %s" (Float.abs o) (if o >= 0. then "behind" else "ahead")

(* a Pi 5's real-time clock: there (pistatd says so), it gets NTP's time *)
let has_rtc = ref false

(* the real-time clock's time at boot, if it is later than the clock's (the
   kernel's last commit: a real-time clock without its battery starts again
   from 1970) and NTP has not set it yet. pistatd starts after timed: it is
   waited for, 10 s at most, in a thread of its own (a machine without it
   waits for nothing) *)
let from_rtc () =
  let rec wait n =
    match Mynos.lookup "pistat" with
    | p when p >= 0 -> true
    | _ | exception _ -> n > 0 && (Mynos.sleep 0.5; wait (n - 1)) in
  if wait 20 then
    match Pistat.rtc () with
    | None | Some 0 -> ()            (* none, or one that says nothing (QEMU's) *)
    | Some t ->
      Mutex.protect lock (fun () ->
          has_rtc := true;
          if !state.Timed.synchronized then ()
          else if float t > Mynos.time () +. 1. then begin
            set_time (float t);
            log "the clock from the real-time clock"
          end else log "the real-time clock is behind the clock (its battery?): not taken")

(* every server asked once: of those that agree with the middle answer, the
   quickest; whether there was one *)
let round () =
  last_round := Mynos.uptime ();
  let failed m = state := { !state with Timed.error = m }; false in
  match servers () with
  | [] -> failed ("off (" ^ servers_file ^ ")")
  | names ->
    let answers, errors = List.partition_map (fun n ->
        match ask n with
        | o, off -> Either.Left (o, off, n)
        | exception e -> Either.Right (n ^ ": " ^ message e)) names in
    match List.sort compare answers with
    | [] -> failed (String.concat "; " errors)
    | sorted ->
      let middle, _, _ = List.nth sorted ((List.length sorted - 1) / 2) in
      let agree = List.filter (fun (x, _, _) -> Float.abs (x -. middle) < 1.) sorted in
      let o, off, server =
        List.hd (List.sort (fun (_, a, _) (_, b, _) -> compare a b) agree) in
      if !state.Timed.synchronized && Float.abs o > jump && List.length agree < 2 then
        failed (Printf.sprintf "%s says the clock is %s, no other server does: not set" server
                  (text_of_offset o))
      else begin
        if Float.abs o > Float.max tolerance off then begin
          set_time (Mynos.time () +. o);
          log "the clock set by %s: it was %s (to %.0f ms)" server (text_of_offset o) (off *. 1000.)
        end else if not !state.Timed.synchronized then
          log "the clock is right, by %s (%s)" server (text_of_offset o);
        state := { Timed.synchronized = true; server; offset = o; age = 0.; error = "" };
        when_ := Mynos.uptime ();
        if !has_rtc && not (Pistat.save_clock ()) then log "the real-time clock not saved";
        true
      end

let status () =
  let s = !state in
  { s with Timed.age = if s.Timed.server = "" then 0. else Mynos.uptime () -. !when_ }

let address_up () =
  match Net.call (Net.connect ()) Net.Config with
  | c -> c.Net.address <> "" && c.Net.address <> "0.0.0.0"
  | exception _ -> false

(* when the network is up, then each hour; after a failure sooner, each
   time twice as late, 8 s to 17 min *)
let keep () =
  (* a PC read its real-time clock at boot: no hurry, and a machine that
     runs for a minute asks nobody *)
  if Machine.name () <> "aarch64" then Mynos.sleep 60.;
  let rec go retry =
    while not (address_up ()) do Mynos.sleep 2. done;
    if Mutex.protect lock round then (Mynos.sleep 3600.; go 8.)
    else if servers () = [] then (Mynos.sleep 60.; go 8.)      (* off, for now *)
    else begin
      if retry = 8. then log "no time from the network yet: %s" !state.Timed.error;
      Mynos.sleep retry;
      go (Float.min 1024. (retry *. 2.))
    end in
  go 8.

(* {1 The time zone} (doc/decisions/time-zone.md): /etc/localtime, as on Linux.
   Looked at again each half minute (somebody may have written it), at once while
   there is none: the disk with /etc may come after us *)

let zone_file = "/etc/localtime" and name_file = "/etc/timezone"
let zone_lock = Mutex.create ()
let kept = ref None

let zone () = Mutex.protect zone_lock (fun () ->
    let name, z = match !kept with
      | Some (t, name, z) when Mynos.uptime () -. t < 30. -> name, z
      | _ ->
        let z = match In_channel.with_open_bin zone_file In_channel.input_all with
          | s -> (match Zone.parse s with z -> Some (Zone.name (), z) | exception Failure _ -> None)
          | exception Sys_error _ -> None in
        kept := Option.map (fun (name, z) -> (Mynos.uptime (), name, z)) z;
        Option.value z ~default:("UTC", Zone.utc) in
    let m = Zone.moment z (Mynos.time ()) in
    { Timed.name; short = m.Zone.zone; ahead = m.Zone.offset })

let set_zone caller name =
  if Ipc.bridged caller || not (Identity.admin (Identity.of_pid caller.Ipc.pid)) then
    failwith "denied: the time zone is the machine's: an administrator's to set";
  let s = Zone.load name in
  Mutex.protect zone_lock (fun () ->
      kept := None;
      Save.text zone_file s;
      Save.text name_file (name ^ "\n"));
  log "the time zone is %s" name

let () =
  Random.self_init ();
  if Machine.name () = "aarch64" then
    ignore (Thread.create (fun () -> try from_rtc () with e -> log "%s" (message e)) ());
  ignore (Thread.create (fun () ->
      try keep () with e -> log "%s" (message e)) ());
  Timed.serve { Timed.handle = fun (type a) caller (r : a Timed.request) : a ->
      match r with
      | Timed.Status -> status ()
      | Timed.Sync ->
        Mutex.protect lock (fun () ->
            if Mynos.uptime () -. !last_round > 15. then ignore (round ()));
        status ()
      | Timed.Zone -> zone ()
      | Timed.Set_zone name -> (try set_zone caller name with Sys_error m -> failwith m) }
