(* ipcd: typed IPC between machines (doc/decisions/remote-ipc.md).

     ipcd [-p PORT] [-s SSHPORT] [-v]

   One bridge on each machine, an ordinary service.

   Exporting. /etc/ipc/exports names the services other machines may
   call, one a line: "fatfs read-only", "llmd full" ("#" a comment).
   Nothing else is reachable. ipcd listens on TCP PORT (7419) for links
   from 127.0.0.1 only: the other machine comes through this machine's
   sshd, which forwards a channel to it (ssh -L's direct-tcpip), so the
   login and the cipher are SSH's. A read-only service lets through only
   the requests its description marks safe, describe, and fs/1's open
   for reading. display/1's attach and resize (a window's pixels, shared
   memory) never cross: phase 2.

   Finding machines (ipc_disc.ml). An ipcd that exports something
   announces itself every 10 s, to the trusted machines with an address
   too (a MyNOS network's members, whom a broadcast does not reach): a UDP broadcast with
   its name (/etc/ipc/name, else mynos-XXXX), its SSH port and its key
   (sshd's host key, the machine's identity), signed. `ipc peers` lists
   the machines heard as new until `ipc trust NAME` (on both machines, Ipc_disc's pairing,
   comparing the code both show) writes their keys in /etc/ipc/peers.
   /etc/ipc/group ("NAME SECRET") keeps to the machines of one group.

   Importing. /etc/ipc/peers names the other machines, one a line:
   "pi400 ssh-ed25519 KEY [ADDRESS [SSHPORT]]" (written by ipc trust; the
   address, if not there, the one it is heard at), or "pi400 ADDRESS
   [SSHPORT [USER]]" (phase 1's, by hand). `ipc import pi400 fatfs`
   registers the proxy name "pi400/fatfs" here; a program that connects
   to it is a program of that machine's fatfs: each of its messages goes
   over one SSH connection per machine, the replies come back. With a
   key, ipcd logs in as the user "ipc" with this machine's key, which the
   other's sshd accepts only if its peers trust it, and only to reach
   its ipcd; the other's key is the one in peers. A line without a key
   logs in with /etc/secrets/ssh/id_ed25519 and checks /etc/secrets/ssh/known_hosts
   (ssh to it once first). If the connection drops, a waiting caller gets
   an error naming the machine; the request may or may not have been done
   (never sent twice).

   Whose a call is (doc/decisions/remote-users.md). Where there are several
   users, a program of another machine is here the user of the same name:
   ipcd starts, for each user of a link, a program of that user's (itself,
   "ipcd --as PORT", through login) that makes the calls, so that every
   service and the kernel see that user and nothing else has to know. A
   machine named in /etc/ipc/open (ipc open NAME) is open: every service,
   exported or not, in full, as this system's own programs.

   The `ipc` command talks to ipcd through the local service "ipc"
   (protocol ipc/1, below). *)

let dir = Ipc_disc.dir
let exports_file = Filename.concat dir "exports"
let peers_file = Ipc_disc.peers_file
let imports_file = Filename.concat dir "imports"
let name_file = Filename.concat dir "name"
let open_file = Filename.concat dir "open"
let default_port = Ipc_disc.port
let version = "mynos-ipc/1"

let verbose = ref false
let log m = if !verbose then prerr_endline ("ipcd: " ^ m)
let warn m = prerr_endline ("ipcd: " ^ m)

let locked m f = Mutex.lock m; Fun.protect ~finally:(fun () -> Mutex.unlock m) f

(* ---------------------------------------------------------------- files *)

(* full: every request; read-only: those that change nothing (and fs/1's
   open for reading); windows (display/1 only): a program's own windows,
   their events, not the screen's viewers nor the session *)
type mode = Full | Read_only | Windows

let mode_name = function Full -> "full" | Read_only -> "read-only" | Windows -> "windows"

(* the lines of a file, without comments, split into words *)
let lines f =
  match In_channel.with_open_bin f In_channel.input_all with
  | text ->
    String.split_on_char '\n' text
    |> List.map (fun l -> match String.index_opt l '#' with
        | Some i -> String.sub l 0 i | None -> l)
    |> List.map (fun l -> String.split_on_char ' ' (String.trim l)
                          |> List.filter (( <> ) ""))
    |> List.filter (( <> ) [])
  | exception Sys_error _ -> []

(* read on every request: a change to the file counts at once *)
(* "SERVICE [MODE [MACHINE...]]": with machines, exported to those only,
   by their keys (the bridge's proof, mynos-3vfk.4) *)
let export_rules () =
  let mode = function
    | "full" -> Some Full | "read-only" -> Some Read_only | "windows" -> Some Windows
    | _ -> None in
  List.filter_map (function
      | [ s ] -> Some (s, Read_only, [])
      | s :: m :: machines when mode m <> None -> Some (s, Option.get (mode m), machines)
      | l -> warn (exports_file ^ ": not understood: " ^ String.concat " " l); None)
    (lines exports_file)

(* the machines that may do everything here, by their names in peers *)
let open_machines () = List.concat (lines open_file)

let exports () = List.map (fun (s, m, _) -> (s, m)) (export_rules ())

let peers () =
  let ok, bad = Ipc_disc.peers () in
  List.iter (fun l -> warn (peers_file ^ ": not understood: " ^ String.trim l)) bad;
  ok

(* ---------------------------------------------------------------- finding machines *)

let message_of = function
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | Ipc.Remote_error (_, m) | Failure m | Sys_error m -> m
  | e -> Printexc.to_string e

(* this machine: its key (sshd's host key, made if there is none) and name *)
let me = lazy (
  let key = Sshd.host_key ~say:(fun _ ->
      warn ("made this machine's key, " ^ Sshd.host_key_file ^ " (sshd's host key too)")) () in
  let name = match lines name_file with
    | (n :: _) :: _ when Ipc_disc.valid_name n -> n
    | _ ->
      let h = Sha2.sha256 key.Ssh_keys.pub in
      Printf.sprintf "mynos-%02x%02x" (Char.code h.[0]) (Char.code h.[1]) in
  key, name)

let my_key () = fst (Lazy.force me)
let my_name () = snd (Lazy.force me)

(* the machines heard (announcements and pairings asked), by key *)
type heard = {
  h_name : string;
  h_addr : string;
  h_ssh : int;
  h_pub : string;
  mutable h_time : float;
  mutable h_pair : bool;               (* it asked to pair *)
  mutable h_binds : bool;              (* and has bound itself, now or before: not an ipcd of before *)
  mutable h_asked : string;            (* the commit that our person was told of... *)
  mutable h_said : float;              (* ...and when *)
}

let heard : (string, heard) Hashtbl.t = Hashtbl.create 8
let heard_lock = Mutex.create ()
(* the pairings that a person began here (ipc trust), by the other's name; under heard_lock *)
let pairings : (string, Ipc_disc.pairing) Hashtbl.t = Hashtbl.create 2
let forget_after = 60.0

let heard_now () =
  let now = Unix.gettimeofday () in
  locked heard_lock (fun () ->
      Hashtbl.fold (fun _ h acc ->
          if now -. h.h_time < forget_after || h.h_pair then h :: acc else acc) heard [])

let trusted pub = List.exists (fun p -> p.Ipc_disc.key = Some pub) (peers ())

(* the UDP socket, opened by main before the threads that use it *)
let udp = ref (-1)
let sshd_port = ref 22                 (* announced: where this machine's sshd listens *)

(* the file services, and their folder of /net/MACHINE; the disk is fatfs's
   or ext2's (doc/decisions/ext2-system-disk.md) *)
let file_services = [ "fatfs", "disk"; "ext2", "disk"; "tmpfs", "tmp"; "memrofs", "system" ]

(* the file services this machine exports: announced, so that a trusted
   member mounts them by itself (mynos-5igf) *)
let exported_files () =
  List.filter_map (fun (s, _) ->
      if List.mem_assoc s file_services then Some s else None) (exports ())

(* set once import is there: a trusted member's file services imported,
   and so mounted at /net/NAME *)
let auto_import : (string -> string -> unit) ref = ref (fun _ _ -> ())

let send_datagram ?(hash = "") ?(number = "") kind addr =
  let key = my_key () in
  let d = { Ipc_disc.kind; name = my_name (); ssh_port = !sshd_port; pub = key.Ssh_keys.pub; hash; number;
            files = (if kind = Ipc_disc.Here then exported_files () else []) } in
  let data = Ipc_disc.encode ~group:(Ipc_disc.group ()) ~seed:key.Ssh_keys.seed d in
  ignore (Net_io.call (Net.Send_to (!udp, addr, default_port, data)))

(* the datagrams of the network, until ipcd ends *)
let hear () =
  let n = Net.connect () in
  let sock = !udp in
  while true do
    match Net.call n (Net.Recv_from (sock, 4096)) with
    | addr, _, data ->
      (match Ipc_disc.decode ~group:(Ipc_disc.group ()) data with
       | Error why -> log (Printf.sprintf "a datagram from %s: %s" addr why)
       | Ok d when d.pub = (my_key ()).Ssh_keys.pub -> ()
       | Ok d ->
         let now = Unix.gettimeofday () in
         let asked = locked heard_lock (fun () ->
             Option.iter (fun p -> Ipc_disc.pair_heard p ~now:(Mynos.uptime ()) addr d) (Hashtbl.find_opt pairings d.name);
             let pair = d.kind <> Ipc_disc.Here in
             let h = match Hashtbl.find_opt heard d.pub with
               | Some h when h.h_name = d.name && h.h_addr = addr && h.h_ssh = d.ssh_port -> h
               | old ->
                 let h = { h_name = d.name; h_addr = addr; h_ssh = d.ssh_port; h_pub = d.pub; h_time = now;
                           h_pair = false; h_binds = false; h_asked = ""; h_said = 0. } in
                 let h = match old with
                   | Some o -> { h with h_pair = o.h_pair; h_binds = o.h_binds; h_asked = o.h_asked; h_said = o.h_said }
                   | None -> h in
                 Hashtbl.replace heard d.pub h; h in
             h.h_time <- now; h.h_pair <- h.h_pair || pair;
             h.h_binds <- h.h_binds || d.kind = Ipc_disc.Commit;
             (* our person is told of each time that somebody types ipc trust there, not
                only of the first: another commit, or one of before, which asks once; at
                most every ten seconds; not if they have typed it here already *)
             let another = match d.kind with
               | Ipc_disc.Commit -> h.h_asked <> d.hash
               | Ipc_disc.Pair -> not h.h_binds
               | _ -> false in
             another && now -. h.h_said > 10. && begin
               h.h_asked <- d.hash; h.h_said <- now;
               match Hashtbl.find_opt pairings d.name with
               | Some p -> p.Ipc_disc.ended <> None
               | None -> true
             end) in
         if asked && not (trusted d.pub) then
           warn (Printf.sprintf "%s (%s) asks to pair: here, ipc trust %s" d.name addr d.name);
         (* a trusted member's exported file services, at /net/NAME by
            themselves (mynos-5igf) *)
         if d.kind = Ipc_disc.Here && d.files <> [] && trusted d.pub then
           List.iter (fun s -> !auto_import d.name s) d.files)
    | exception e -> warn ("udp: " ^ message_of e); Thread.delay 1.0
  done

(* the announcements: while something is exported, every 10 s, to the
   local network (a broadcast) and to each trusted machine with an
   address (peers): a broadcast does not cross a tunnel (WireGuard's wg0,
   mynos-o6qh.7), where the MyNOS network's members are *)
let announce () =
  while true do
    (if exports () <> [] then begin
       (try send_datagram Ipc_disc.Here "255.255.255.255"
        with e -> log ("announce: " ^ message_of e));
       List.iter (fun (p : Ipc_disc.peer) ->
           match p.host with
           | Some h when p.key <> None ->
             (try send_datagram Ipc_disc.Here h with e -> log ("announce to " ^ h ^ ": " ^ message_of e))
           | _ -> ())
         (try peers () with _ -> [])
     end);
    Thread.delay 10.0
  done

(* the machine heard under this name, not trusted yet *)
let candidate name =
  match List.filter (fun h -> h.h_name = name) (heard_now ()) with
  | [] -> failwith (Printf.sprintf "not_found: no machine called %s heard (does its ipcd run, \
                                    on this network%s?)" name
                      (match Ipc_disc.group () with Some (g, _) -> ", in the group " ^ g | None -> ""))
  | l ->
    match List.filter (fun h -> not (trusted h.h_pub)) l with
    | [ h ] -> h
    | [] -> failwith (name ^ " is trusted already")
    | _ -> failwith (Printf.sprintf "invalid: %d machines call themselves %s: rename one \
                                     (/etc/ipc/name)" (List.length l) name)

(* ipc trust, first half (Ipc_disc, "pairing"): a pairing begun with the machine
   heard, in place of one before; it goes on by itself, as the other side may need what we
   say after we have what it says. Waited for: a person has to type the same there. The
   code, or "" if that machine is one of before and binds itself to nothing (its
   whole key is to be compared then); and its key's fingerprint *)
let pairing_time = 120.0

(* one datagram of a pairing at a time: none of a pairing that ended is sent after the
   first of the one in its place *)
let pairing_sends = Mutex.create ()

let trust name =
  let h = candidate name in
  let p = Ipc_disc.pairing ~who:name ~key:(my_key ()).Ssh_keys.pub ~number:(Ssh_wire.random 32) in
  let began = Mynos.uptime () in
  (* (one of before asks once, and may have asked already: its commit, if it is not one
     of before, comes in two seconds and counts more) *)
  if h.h_pair && not h.h_binds then p.before <- Some (began, h.h_pub);
  p.where <- h.h_addr, h.h_ssh;
  let over () = Mynos.uptime () -. began > pairing_time in
  locked heard_lock (fun () -> Hashtbl.replace pairings name p);
  let there () = match Hashtbl.find_opt pairings name with Some p' -> p' == p | None -> false in
  ignore (Thread.create (fun () ->
      let rec go () =
        match locked heard_lock (fun () -> if there () then Ipc_disc.pair_says p else []) with
        | [] -> ()
        | says ->
          (* (the plain asking last: one of before asks its person by it) *)
          (try
             List.iter (fun (kind, hash, number) ->
                 locked pairing_sends (fun () ->
                     if locked heard_lock there then send_datagram ~hash ~number kind h.h_addr))
               (says @ [ Ipc_disc.Pair, "", "" ])
           with e -> log ("pairing with " ^ name ^ ": " ^ message_of e));
          let rec pause n =
            if n > 0 && not (locked heard_lock (fun () -> p.news || not (there ()))) then begin
              Thread.delay 0.1; pause (n - 1) end in
          pause 20;
          if over () then locked heard_lock (fun () -> if there () then Hashtbl.remove pairings name)
          else go () in
      go ()) ());
  let rec wait () =
    match locked heard_lock (fun () ->
        if not (there ()) then `Ended "another ipc trust began here, or its time was over"
        else begin
          let s = Ipc_disc.pair_state p ~now:(Mynos.uptime ()) in
          (match s with `Code (_, key) | `Before key -> Ipc_disc.pair_shown p key | _ -> ());
          s
        end) with
    | `Code (code, key) -> code, Ssh_keys.fingerprint key
    | `Before key -> "", Ssh_keys.fingerprint key
    | `Ended why ->
      locked heard_lock (fun () -> if there () then Hashtbl.remove pairings name);
      failwith (Printf.sprintf "denied: %s. Nothing is trusted; to try again, ipc trust on both" why)
    | `Waiting when over () -> failwith (Printf.sprintf "expired: %s did not answer: there, ipc trust %s" name (my_name ()))
    | `Waiting -> Thread.delay 0.1; wait () in
  wait ()

(* a no: nothing is left of the pairing, and the next has a new number *)
let refuse name = locked heard_lock (fun () -> Hashtbl.remove pairings name)

(* ipc trust, second half, once the person saw the same on both: the other's key in
   /etc/ipc/peers; the one that was compared, whatever was heard since *)
let accept name =
  let key, (addr, ssh_port) = locked heard_lock (fun () ->
      match Hashtbl.find_opt pairings name with
      | None -> failwith (Printf.sprintf "not_found: no pairing with %s goes on (it lasts two minutes): ipc trust %s" name name)
      | Some p ->
        match p.ended, p.shown with
        | Some why, _ -> failwith (Printf.sprintf "denied: %s. Nothing is trusted; to try again, ipc trust on both" why)
        | None, Some shown -> shown
        | None, None -> failwith "invalid: nothing was compared yet") in
  let lines = Ipc_disc.read_lines peers_file in
  let others = List.filter (fun l ->
      match Ipc_disc.peer_of_line l with
      | Some p when p.Ipc_disc.pname = name ->
        if p.key <> None then
          failwith (Printf.sprintf "exists: %s is in %s with another key: take its line out first"
                      name peers_file);
        false                          (* phase 1's line, without a key: replaced *)
      | _ -> String.trim l <> "") lines in
  let line = Ipc_disc.peer_line
      { Ipc_disc.pname = name; key = Some key; host = Some addr;
        ssh_port = (if ssh_port = 22 then None else Some ssh_port); user = None } in
  if not (Sys.file_exists dir) then Sys.mkdir dir 0o755;
  Net_io.write_file ~perm:0o644 peers_file (String.concat "\n" (others @ [ line ]) ^ "\n");
  (* (the pairing goes on to its end: the other side may still be without our number) *)
  locked heard_lock (fun () -> match Hashtbl.find_opt heard key with Some h -> h.h_pair <- false | None -> ());
  log ("trusted " ^ name)

(* ---------------------------------------------------------------- the link

   One connection per pair of machines carries frames: a length (4
   bytes, big-endian, of what follows), a kind (1 byte), a channel (4
   bytes), the payload. The importing side numbers the channels. *)

let k_hello = 0      (* the version: each side's first frame *)
let k_open = 1       (* a channel to a service: its name *)
let k_msg = 2        (* a message on a channel, either way *)
let k_close = 3      (* a channel freed, either way; from the exporter, with how many of
                        its messages were taken (4 bytes): one that crossed the close
                        was not, and may be sent again (many services end a channel
                        after one answer) *)
let k_refused = 4    (* exporter: the channel's service cannot be called: why *)
let k_list = 5       (* importer: what do you export? *)
let k_listed = 6     (* exporter: the answer, as [listing] *)
(* the caller's identity (mynos-3vfk.4); an older ipcd ignores them *)
let k_challenge = 7  (* exporter, after its hello: a nonce and its own key *)
let k_proof = 8      (* importer: its key, and its signature of [who_message] *)
let k_from = 9       (* importer, after an open: "PID PROGRAM" of the program there *)
let k_user = 10      (* importer, after an open: "NAME", whose that program is there;
                        "NAME first" if it is that machine's first user *)

(* what an importer signs: the exporter's nonce and key, so that a proof
   given to one machine is worth nothing to another *)
let who_message nonce exporter_key = "mynos-ipc-who/1" ^ nonce ^ exporter_key

(* what a side understands beyond mynos-ipc/1 as it was (doc/decisions/ipc-link.md):
   said once, right after the hello, in words; who does not say it has none of
   it, and a side uses with the other only what the other said. An older ipcd
   ignores these frames, as every kind it does not know *)
let k_can = 11       (* either side, after its hello: "sshsig known ..." *)
let k_proof_ssh = 12 (* importer, to who said "sshsig": as k_proof, the signature one
                        of ssh-keygen -Y sign's (a key in an agent, or with a passphrase) *)
let k_known = 13     (* exporter, to who said "known", once the proof settled: the name
                        this machine has here, "" if it proved none *)
(* services that the connecting side offers (section 8): Linux's *)
let k_offer = 14     (* connecting: the names it offers, all, with spaces between *)
let k_offered = 15   (* accepting: "NAME yes", "NAME waits [WHY]", "NAME no WHY" *)
let k_ping = 16      (* either, to who said "ping"; *)
let k_pong = 17      (* and its answer *)
let abilities = [ "sshsig"; "known"; "offers"; "ping" ]     (* the accepting side's *)
let connecting_abilities = [ "ping" ]
let reverse = 1 lsl 29    (* the channels from here on are opened by the accepting side *)
let longest = 16 * 1024 * 1024       (* a message on them *)

let words_of payload = List.filter (( <> ) "") (String.split_on_char ' ' payload)

let max_frame = 64 * 1024 * 1024

let u32 n = String.init 4 (fun i -> Char.chr ((n lsr (8 * (3 - i))) land 255))
let get_u32 s o =
  (Char.code s.[o] lsl 24) lor (Char.code s.[o + 1] lsl 16)
  lor (Char.code s.[o + 2] lsl 8) lor Char.code s.[o + 3]

type link = {
  peer : string;                       (* the other machine, for messages *)
  write : string -> unit;              (* raises when the link is gone *)
  wlock : Mutex.t;
  shut : unit -> unit;
  (* the recorder's marks (mynos-hhmr.13): every message on a channel,
     numbered the same on both machines, either way *)
  importing : bool;                    (* this side numbers the channels *)
  other : unit -> string;              (* the other machine's name, "?" not known yet *)
  sent : (int, int) Hashtbl.t;         (* a channel's messages so far, under wlock *)
  got : (int, int) Hashtbl.t;
  mutable can : string list;           (* what the other side said it can *)
  mutable heard : float;               (* something came (Mynos.uptime) *)
  mutable writing : float;             (* since when a piece waits to be taken; 0.: none *)
}

let new_link ~peer ~write ~shut ~importing other =
  { peer; write; wlock = Mutex.create (); shut; importing; other;
    sent = Hashtbl.create 16; got = Hashtbl.create 16; can = []; heard = Mynos.uptime (); writing = 0. }

(* a message's mark, if the machine is being recorded: "bridge >pc q12.3",
   the 3rd message the importing side ([q]; [r]: the exporting side) sent
   on channel 12 to pc; "<" received; then the frame's bytes (since
   nettools 1.7, for the measures: trace measure). The recordings of the
   two machines are joined by them (module Tracing). Under wlock *)
let count l table arrow chan size =
  let n = 1 + Option.value (Hashtbl.find_opt table chan) ~default:0 in
  Hashtbl.replace table chan n;
  let side = if (arrow = '>') = (l.importing <> (chan >= reverse)) then 'q' else 'r' in
  Tracer.mark (Printf.sprintf "bridge %c%s %c%d.%d %d" arrow (l.other ()) side chan n size)

(* a channel ended: its counts forgotten (under wlock) *)
let forget l chan = Hashtbl.remove l.sent chan; Hashtbl.remove l.got chan

let send_frame l kind chan payload =
  let f = String.concat "" [ u32 (5 + String.length payload);
                             String.make 1 (Char.chr kind); u32 chan; payload ] in
  locked l.wlock (fun () ->
      if kind = k_msg then count l l.sent '>' chan (String.length f)
      else if kind = k_close then forget l chan;
      (* (in pieces: [watch] looks whether the other side goes on taking them) *)
      let n = String.length f and piece = 65536 in
      let rec go o =
        if o < n then begin
          l.writing <- Mynos.uptime ();
          l.write (if n <= piece then f else String.sub f o (min piece (n - o)));
          go (o + piece)
        end in
      Fun.protect ~finally:(fun () -> l.writing <- 0.) (fun () -> go 0))

(* a machine that lost its power says nothing, nor does TCP for hours: with who
   can, a ping after 15 s of silence, and after 45 the link has fallen; so has one
   that for 30 s takes nothing of what is written *)
let watch l ~over ~fall =
  ignore (Thread.create (fun () ->
      let rec go () =
        Thread.delay 5.;
        if not (over ()) then begin
          let now = Mynos.uptime () and writing = l.writing in
          if not (List.mem "ping" l.can) then go ()
          else if writing > 0. && now -. writing > 30. then fall "it takes nothing any more"
          else if now -. l.heard > 45. then fall "nothing heard for 45 s"
          else begin
            if now -. l.heard > 15. && writing = 0. then (try send_frame l k_ping 0 "" with _ -> ());
            go ()
          end
        end in
      go ()) ())

(* a frame received: counted, then handled *)
let counted l handle kind chan payload =
  if kind = k_msg then locked l.wlock (fun () -> count l l.got '<' chan (9 + String.length payload))
  else if kind = k_close then locked l.wlock (fun () -> forget l chan);
  handle kind chan payload

(* The messages for one channel, given one after the other by a thread that is there
   while there are some. A send waits until its message is taken: a service that is
   busy, a program that does not read its answer, would hold who sends to it; and if
   that is the reader of a link, every other channel of the link with it, and the
   pings. What waits is limited: past it [put] says no, and the channel is closed *)
type line = {
  q : string Queue.t;
  mutable bytes : int;
  lm : Mutex.t;
  mutable over : bool;
  mutable busy : bool;                 (* its thread is there *)
}

let new_line () = { q = Queue.create (); bytes = 0; lm = Mutex.create (); over = false; busy = false }

(* [give] each, then, once the line is over, [ended] (which may come twice) *)
let work ln give ended =
  if locked ln.lm (fun () -> let was = ln.busy in ln.busy <- true; not was) then begin
    let rec go () =
      match locked ln.lm (fun () ->
          match Queue.take_opt ln.q with
          | Some m -> ln.bytes <- ln.bytes - String.length m; `One m
          | None -> ln.busy <- false; if ln.over then `End else `Idle) with
      | `One m -> (try give m with e -> prerr_endline ("ipcd: " ^ Printexc.to_string e)); go ()
      | `End -> ended ()
      | `Idle -> () in
    try ignore (Thread.create go ()) with e -> locked ln.lm (fun () -> ln.busy <- false); raise e
  end

let put ln m = locked ln.lm (fun () ->
    let ok = not ln.over && (Queue.is_empty ln.q || (Queue.length ln.q < 64 && ln.bytes + String.length m <= longest)) in
    if ok then begin Queue.push m ln.q; ln.bytes <- ln.bytes + String.length m end;
    ok)

(* no more: what is there is given still ([drop]: is not) *)
let finish ?(drop = false) ln = locked ln.lm (fun () ->
    ln.over <- true;
    if drop then begin Queue.clear ln.q; ln.bytes <- 0 end)

(* So many calls at a time, in each direction, over all the links; one more is told
   so. Each has a thread here, and another machine is not to say how many we have;
   and with some 230 at once a whole MyNOS slows to a crawl, why is not known yet
   (mynos-q0gq) *)
let most = 96

(* a function to feed the link's bytes to, in any pieces: [handle kind
   chan payload] for each whole frame. Raises Failure on a bad frame. *)
let frames handle =
  let buf = Buffer.create 4096 and need = ref 4 in
  fun data ->
    Buffer.add_string buf data;
    if Buffer.length buf >= !need then begin
      let s = Buffer.contents buf in
      let len = String.length s in
      let rec go o =
        if len - o < 4 then (need := 4; o)
        else
          let n = get_u32 s o in
          if n < 5 || n > max_frame then failwith "a malformed frame"
          else if len - o - 4 < n then (need := 4 + n; o)
          else begin
            handle (Char.code s.[o + 4]) (get_u32 s (o + 5)) (String.sub s (o + 9) (n - 5));
            go (o + 4 + n)
          end in
      let o = go 0 in
      Buffer.clear buf;
      Buffer.add_substring buf s o (len - o)
    end

(* the other side's hello: another version is told why before the link ends (it
   ended without a word: to a person, a connection that drops) *)
let other_version l payload =
  if payload <> version then begin
    (try send_frame l k_refused 0 ("this side speaks " ^ version) with _ -> ());
    failwith ("another version: " ^ String.escaped payload)
  end

(* the reply a caller reads as an error (Ipc's: Error message) *)
let error_reply m = Wire.to_string (Wire.result Wire.unit Wire.string) (Error m)

let message = function
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | Failure m | Sys_error m -> m
  | Ssh_client.Failed m -> m
  | Ssh_transport.Disconnected m -> "disconnected: " ^ m
  | e -> Printexc.to_string e

(* what a machine exports, with each service's summary *)
let listing = Wire.(list (triple string string string))

(* ---------------------------------------------------------------- exporting *)

(* display/1's create, and its reply's window, and destroy: the windows
   another machine's program opened here are closed when it ends, or
   when its machine goes (phase 2) *)
let is_create msg =
  match
    let r = Wire.reader msg in
    let id = Wire.read r Wire.string in
    id, Wire.read r Wire.int
  with
  | "display/1", 1 -> true
  | _ -> false
  | exception _ -> false

let created reply =
  match Wire.of_string (Wire.result Wire.int Wire.string) reply with
  | Ok w -> Some w
  | Error _ -> None
  | exception _ -> None

let destroy_message wid =
  let w = Wire.writer () in
  Wire.write w Wire.string "display/1";
  Wire.write w Wire.int 5;                       (* destroy *)
  Wire.write w Wire.int wid;
  Wire.contents w

type exported = {
  mutable ch : int;                    (* our channel to the service: -1 until
                                          the first request that passes; its
                                          helper's, if [via] *)
  mutable via : helper option;         (* the calls made by a user's program *)
  mutable user : string option;        (* k_user: whose the program there is *)
  mutable way : way option;            (* whose it is here, at its first request *)
  is_open : bool;                      (* its machine is an open one *)
  service : string;
  mode : mode;
  rules : Ipc.description option;      (* read-only, windows: what may pass *)
  mutable drop : bool;                 (* the next message: refused pixels *)
  mutable closed : bool;
  inbox : line;                        (* its messages, for the thread that gives them (feed) *)
  mutable gone : bool;                 (* our end of its channel freed (under inbox.lm, with ch and via) *)
  mutable told : bool;                 (* [taken] was said to the other side, under the link's
                                          lock: nothing is given after it. Not [closed]: a
                                          caller that closes has its messages given still *)
  (* counted before they are given, and taken back only if they could not be
     (both under the link's lock): a service may act on a message, and free the
     channel, before the thread that gave it goes on. Too many says "it may have been
     done", too few would have it done twice *)
  mutable taken : int;                 (* messages given to the service, or answered here *)
  mutable handed : int;                (* of those, the ones handed to its helper *)
  mutable creating : bool;             (* a display/1 create sent, its reply awaited *)
  ident : identity;                    (* the link's machine *)
  mutable rpid : int;                  (* the program there: k_from; -1 not said *)
  mutable program : string;
  machines : string list;              (* exported to these only ([]: to any) *)
}

(* who is at the other end of a link: its machine and key's fingerprint,
   once its proof holds *)
and identity = {
  mutable who : (string * string) option;
  mutable since : float;               (* the challenge sent *)
  mutable settled : bool;              (* the proof held, failed, or did not come in time *)
}

(* whose a program there is here: this ipcd's itself, as before the users; a
   user's; nobody's, with that name *)
and way = Direct | As of string | Nobody of string

(* a program of a user's that makes a link's calls for it: messages of one
   byte, what; four, the link's channel; the rest. To it: "o" SERVICE, "m"
   MESSAGE, "c" (the channel's end); from it: "o" its channel's number, "m"
   MESSAGE, "x" WHY (no such service for this user), "c" and how many messages
   the service took *)
and helper = {
  hc : int;                            (* our channel to it *)
  hpid : int;
}

(* how long after the challenge a link's proof may still come *)
let proof_time = 5.0

(* the proof of a link, for another thread than the link's reader (the
   services' question, caller/1): waited for while it may still come.
   The reader never waits: it holds the frames that need the proof
   (serve_link), since the proof comes after them on the same link
   (mynos-yk1a) *)
let proven id =
  let rec wait () =
    match id.who with
    | Some w -> Some w
    | None when not id.settled && Unix.gettimeofday () -. id.since < proof_time ->
      Thread.delay 0.05; wait ()
    | None -> None in
  wait ()

(* the bridge's channels to the services here, by the channel's id at our
   end: for the services' question, who calls? (caller/1) *)
let by_channel : (int, exported) Hashtbl.t = Hashtbl.create 16
let by_channel_lock = Mutex.create ()
let channel_opened e = locked by_channel_lock (fun () -> Hashtbl.replace by_channel e.ch e)
let channel_freed e = if e.ch >= 0 then locked by_channel_lock (fun () -> Hashtbl.remove by_channel e.ch)

let who_calls service_end =
  match locked by_channel_lock (fun () -> Hashtbl.find_opt by_channel (service_end + 1)) with
  | None -> None
  | Some e ->
    match proven e.ident with
    | None -> None
    | Some (machine, key) -> Some { Ipc.machine; key; rpid = e.rpid; program = e.program }

(* the disk exported is the first user's files and the system's, not every
   user's (userd, doc/decisions/users.md): we ask as the system, which its
   service refuses nothing *)
let anothers_home e msg =
  e.way = Some Direct && not e.is_open && List.mem e.service [ "fatfs"; "ext2" ] &&
  match Fs.decode msg with
  | Error _ -> false
  | Ok (Fs.Protocol.Request r) ->
    let names (type a) (r : a Fs.request) = match r with
      | Fs.Open (n, _) | Fs.List n | Fs.Stat (n, _) | Fs.Readlink n | Fs.Remove n | Fs.Mkdir n | Fs.Rmdir n
      | Fs.Set ((_, n, _), _) | Fs.Symlink (_, n) -> [ n ]
      | Fs.Rename (a, b) | Fs.Link (a, b) -> [ a; b ]
      | _ -> [] in
    List.exists (fun n -> match String.split_on_char '/' (String.lowercase_ascii (Mount.clean n)) with
        | "home" :: h :: _ -> h <> "user" | _ -> false) (names r)

(* why a request may not pass, or None *)
let refusal e msg =
  if anothers_home e msg then Some "denied: another user's files" else
  let r = Wire.reader msg in
  match Wire.read r Wire.string with
  | exception Wire.Error _ -> Some "invalid: a malformed request"
  | "describe" when Wire.at_end r -> None
  | id ->
    match Wire.read r Wire.int with
    | exception Wire.Error _ -> Some "invalid: a malformed request"
    | case ->
      if id = "display/1" && (case = 2 || case = 11) then
        Some "invalid: a window's pixels (shared memory) do not cross machines yet"
      else match e.rules with
        | None -> None
        | Some d ->
          let changes name =
            Some (Printf.sprintf "read_only: %s is exported read-only; %s changes things"
                    e.service name) in
          if id <> d.Ipc.protocol then
            Some (Printf.sprintf "invalid: %s speaks %s" e.service d.Ipc.protocol)
          else match List.find_opt (fun (q : Ipc.request_doc) -> q.case = case) d.requests with
            | None -> Some "invalid: no such request"
            | Some q when e.mode = Windows ->
              if id = "display/1" && List.mem q.name Display.window_requests then None
              else Some (Printf.sprintf "denied: %s is exported for windows only; not %s"
                           e.service q.name)
            | Some q when q.safe -> None
            | Some _ when id = "fs/1" && case = 0 ->
              (* open: for reading only *)
              (match Wire.read r Wire.(pair string int) with
               | _, 0 -> None
               | _ -> changes "open for writing"
               | exception Wire.Error _ -> Some "invalid: a malformed request")
            | Some q -> changes q.name

let described = Hashtbl.create 8
let described_lock = Mutex.create ()

(* a read-only service's description, asked once *)
let description service =
  match locked described_lock (fun () -> Hashtbl.find_opt described service) with
  | Some d -> d
  | None ->
    let d = Ipc.describe ~timeout:5.0 service in
    locked described_lock (fun () -> Hashtbl.replace described service d);
    d

(* the link's machine, if it is an open one: by its key's proof only *)
let is_open_link ident = match ident.who with
  | Some (m, _) -> List.mem m (open_machines ()) | None -> false

(* what an open machine has all the same only if it is exported: the secrets'
   keeper (/etc/secrets itself no file service gives to anybody), and this
   bridge *)
let never_by_itself = [ "secrets"; "ipc"; "ipc-caller"; "registry" ]

let open_export ident service =
  let is_open = is_open_link ident && not (List.mem service never_by_itself) in
  match if is_open then Some (service, Full, []) else List.find_opt (fun (s, _, _) -> s = service) (export_rules ()) with
  | None -> Error ("not_found: " ^ service ^ " is not exported")
  | Some (_, mode, machines) ->
    (* a name that we do not find may be a user's own: when there are several here,
       it is looked for by the program of the user whose the call is, which comes to be
       known after this (k_user, way_of); not there either, its first request is told
       so. In full only: the rules of the other modes are the service's description,
       and we cannot ask for it (mynos-65bf) *)
    let several () = match Sshd.users () with [] | [ _ ] -> false | _ -> true in
    match
      match Mynos.lookup service with
      | _ -> if mode = Full then None else Some (description service)
      | exception Mynos.Error _ when mode = Full && several () -> None
      | exception e when mode <> Full && several () ->
        failwith (message e ^ " (a name of a user's own can be exported in full only)")
    with
    | rules -> Ok { ch = -1; via = None; user = None; way = None; is_open; service; mode; rules; drop = false; closed = false; inbox = new_line (); gone = false; told = false; taken = 0; handed = 0; creating = false;
                    ident; rpid = -1; program = ""; machines }
    | exception e -> Error (Printf.sprintf "not_found: %s: %s" service (message e))

let summary service =
  match Ipc.describe ~timeout:2.0 service with
  | d -> d.Ipc.summary
  | exception _ -> ""

(* IPC in the top bar (display/1's remote_calls) while another machine
   has a channel open here, or called in the last 5 s *)
let activity = Mutex.create ()
let open_chans = ref 0
let last_call = ref 0.0
let opened n = locked activity (fun () -> open_chans := max 0 (!open_chans + n))
let touch () = locked activity (fun () -> last_call := Unix.gettimeofday ())

let indicator () =
  let shown = ref false and since = ref 0 in
  while true do
    Thread.delay 1.0;
    let want = locked activity (fun () ->
        !open_chans > 0 || Unix.gettimeofday () -. !last_call < 5.0) in
    incr since;
    (* said again every 10 s: a session started later, or displayd again *)
    if want <> !shown || (want && !since >= 10) then begin
      since := 0;
      match Mynos.lookup "display" with
      | _ -> (try Display.call (Display.connect ()) (Display.Remote_calls want); shown := want
              with _ -> ())
      | exception Mynos.Error _ -> shown := false
    end
  done

(* ---- whose a call is (doc/decisions/remote-users.md) ---- *)

(* the user here of a program there: the one of the same name; the first user
   of a machine whose name nobody chose ("user"), there or here, is our first.
   Alone here, or not said (an ipcd of before), or an open machine: as this
   ipcd itself, as before the users *)
let way_of e =
  if e.is_open then Direct
  else match e.user, Sshd.users () with
    | None, _ | _, ([] | [ _ ]) -> Direct
    | Some said, here ->
      let name, first = match String.split_on_char ' ' said with
        | [ n; "first" ] -> n, true | n :: _ -> n, false | [] -> "", false in
      match List.find_opt (fun p -> p.Sshd.login = name) here, List.find_opt Sshd.is_first here with
      | Some p, _ -> As p.Sshd.login
      | None, Some p when first && (name = "user" || p.Sshd.login = "user") -> As p.Sshd.login
      | None, _ -> Nobody name

let lock_said = Mutex.create ()
(* once for each name and machine, not at every file asked *)
let unknown_said = Hashtbl.create 4
let nobody_said machine name =
  if not (locked lock_said (fun () -> let was = Hashtbl.mem unknown_said (machine, name) in
                             Hashtbl.replace unknown_said (machine, name) (); was)) then
    warn (Printf.sprintf "%s: its %s is nobody here: user add %s, or ipc open %s for that whole machine"
            machine name name machine)

let to_helper h what id text =
  Mynos.send h.hc (String.concat "" [ String.make 1 what; u32 id; text ])

(* a user's helper, started: login becomes that user, then this program again.
   Its channel is taken from it only: the port is found by nobody else in the
   time it is there, but its number is not a secret *)
let start_helper user =
  let port = Mynos.alloc_port () in
  Fun.protect ~finally:(fun () -> try Mynos.free_port port with Mynos.Error _ -> ()) (fun () ->
      let prog, argv = Sshd.nettools [ "ipcd"; "--as"; string_of_int port ] in
      let prog, argv = Sshd.as_user user prog argv in
      let pid = Mynos.spawn prog argv in
      let got = ref None and over = ref false and m = Mutex.create () in
      ignore (Thread.create (fun () ->
          try
            while not (locked m (fun () -> !over || !got <> None)) do
              let c = Mynos.listen port in
              if Mynos.channel_peer c = pid && locked m (fun () -> not !over) then locked m (fun () -> got := Some c)
              else (try Mynos.free_channel c with Mynos.Error _ -> ())
            done
          with Mynos.Error _ -> ()) ());
      (* (freeing the port ends the wait above) *)
      let rec wait n = match locked m (fun () -> !got) with
        | Some c -> { hc = c; hpid = pid }
        | None when n = 0 ->
          locked m (fun () -> over := true);
          (try Mynos.kill pid with Mynos.Error _ -> ());
          ignore (Thread.create (fun () -> try ignore (Mynos.wait pid) with Mynos.Error _ -> ()) ());
          failwith ("no program of " ^ user ^ "'s could be started")
        | None -> Thread.delay 0.05; wait (n - 1) in
      wait 400)

(* the helper itself: this program, a user's by now *)
let helper_main port =
  let up = Mynos.connect port in
  let wl = Mutex.create () in
  let say what id text = locked wl (fun () -> Mynos.send up (String.concat "" [ String.make 1 what; u32 id; text ])) in
  let chans : (int, line) Hashtbl.t = Hashtbl.create 16 and lock = Mutex.create () in
  let givers = Hashtbl.create 16 in                  (* once the service is connected *)
  let go_on id = match locked lock (fun () -> Hashtbl.find_opt givers id) with Some f -> f () | None -> () in
  let take id = locked lock (fun () ->
      let ln = Hashtbl.find_opt chans id in Hashtbl.remove chans id; ln) in
  (* a channel: its service connected, its messages given; its answers by another thread *)
  let channel id service ln =
    match Mynos.connect (Mynos.lookup service) with
    | exception e -> ignore (take id); say 'x' id (service ^ ": " ^ message e)
    | c ->
      let given = ref 0 in
      say 'o' id (u32 c);
      let rec replies () =
        match Mynos.recv c with
        | m -> say 'm' id m; replies ()
        | exception Mynos.Error _ ->
          if take id <> None then begin
            finish ~drop:true ln; go_on id;
            locked lock (fun () -> Hashtbl.remove givers id);
            (* (read with the service's end freed: a message that [give] counts from
               here on cannot arrive. When the bridge ends the channel, its 'c', no
               count is said: it has told its own, all that it handed to us) *)
            say 'c' id (u32 !given)
          end in
      ignore (Thread.create (fun () -> try replies () with Mynos.Error _ -> ()) ());
      (* (counted first: see [exported]) *)
      let give m = incr given; (try Mynos.send c m with Mynos.Error _ -> decr given) in
      let ended () = try Mynos.free_channel c with Mynos.Error _ -> () in
      locked lock (fun () -> Hashtbl.replace givers id (fun () -> work ln give ended));
      work ln give ended in
  let rec go () =
    match Mynos.recv up with
    | exception Mynos.Error _ -> exit 0              (* the link's end *)
    | m when String.length m < 5 -> go ()
    | m ->
      let id = get_u32 m 1 and rest = String.sub m 5 (String.length m - 5) in
      (match m.[0] with
       | 'o' ->
         let ln = new_line () in
         locked lock (fun () -> Hashtbl.replace chans id ln);
         ignore (Thread.create (fun () -> try channel id rest ln with Mynos.Error _ -> ()) ())
       | 'm' ->
         (match locked lock (fun () -> Hashtbl.find_opt chans id) with
          | Some ln -> ignore (put ln rest); go_on id    (* (the bridge's own line has the limit) *)
          | None -> ())
       | 'c' ->
         Option.iter finish (take id); go_on id;
         locked lock (fun () -> Hashtbl.remove givers id)
       | _ -> ());
      go () in
  go ()

(* the services' replies to the link, until the channel ends *)
let reply_out l lock windows id e m =
  if e.creating then begin
    e.creating <- false;
    match created m with
    | Some w -> locked lock (fun () -> windows := w :: !windows)
    | None -> ()
  end;
  send_frame l k_msg id m

(* our end of a channel to a service freed, ours or its helper's: once *)
let let_go id (e : exported) =
  match locked e.inbox.lm (fun () ->
      if e.gone then `Nothing
      else begin
        e.gone <- true;
        channel_freed e;
        match e.via with Some h -> `Helper h | None -> if e.ch >= 0 then `Own e.ch else `Nothing
      end) with
  | `Helper h -> (try to_helper h 'c' id "" with Mynos.Error _ -> ())
  | `Own ch -> (try Mynos.free_channel ch with Mynos.Error _ -> ())
  | `Nothing -> ()

(* a service connected, for a channel that may have ended meanwhile (a busy one lets
   wait): false, and who connected frees it *)
let still_there (e : exported) set = locked e.inbox.lm (fun () -> if not e.gone then set (); not e.gone)

let ended l chans lock id e =
  let ours, taken = locked lock (fun () ->
      let was = e.closed in
      e.closed <- true;
      if not was then e.told <- true;
      Hashtbl.remove chans id;
      not was, e.taken) in
  if ours then begin
    opened (-1);
    finish ~drop:true e.inbox;
    (try send_frame l k_close id (u32 taken) with _ -> ());
    let_go id e
  end

let pump l chans lock windows id e =
  let rec go () =
    match Mynos.recv e.ch with
    | m -> reply_out l lock windows id e m; go ()
    | exception _ -> () in
  (try go () with _ -> ());
  ended l chans lock id e

type client = {
  pc : int;                            (* the local program's channel *)
  pid : int;                           (* the program *)
  service : string;                    (* the other machine's *)
  mutable creating : bool;             (* a display/1 create sent, its reply awaited *)
  mutable opened : bool;
  mutable refused : string option;     (* every later request: this error *)
  mutable closed : bool;
  mutable waiting : int;               (* requests sent, replies not yet back *)
  out : line;                          (* what is for the program, for the thread that gives it *)
  mutable freed : bool;
}

type conn = {
  link : link;
  clients : (int, client) Hashtbl.t;
  lists : (int, string option ref) Hashtbl.t;     (* k_list answers *)
  mutable up : bool;
}

let conns : (string, conn) Hashtbl.t = Hashtbl.create 4
let lock = Mutex.create ()             (* conns, every conn's tables, ids *)
let connecting = Mutex.create ()       (* one login at a time *)
let next_id = ref 1
let fresh () = locked lock (fun () -> let n = !next_id in incr next_id; n)

let known_file = Filename.concat Net_io.ssh_dir "known_hosts"
let id_file = Filename.concat Net_io.ssh_dir "id_ed25519"

let free_client cl =
  if locked lock (fun () -> let was = cl.freed in cl.freed <- true; not was) then
    (try Mynos.free_channel cl.pc with Mynos.Error _ -> ())

let give cl =
  work cl.out (fun m ->
      try Mynos.send cl.pc m
      with Mynos.Error _ -> finish ~drop:true cl.out)              (* the program freed its end *)
    (fun () -> free_client cl)

(* an answer for a program; and the end of its channel, after those before it *)
let to_client cl m =
  if put cl.out m then give cl
  else begin
    warn (Printf.sprintf "%s: pid %d does not read its answers: channel closed" cl.service cl.pid);
    finish ~drop:true cl.out;
    free_client cl
  end
let close_client cl = finish cl.out; give cl

(* the link gone: every caller waiting hears it, every later request too *)
let down machine c why =
  let waiting = locked lock (fun () ->
      if not c.up then []
      else begin
        c.up <- false;
        (match Hashtbl.find_opt conns machine with
         | Some c' when c' == c -> Hashtbl.remove conns machine
         | _ -> ());
        Hashtbl.fold (fun _ cl acc ->
            cl.refused <- Some why;
            if cl.waiting > 0 then (cl.waiting <- 0; cl :: acc) else acc) c.clients []
      end) in
  warn why;
  List.iter (fun cl -> to_client cl (error_reply why)) waiting;
  c.link.shut ()

(* the windows this machine's programs opened on other machines: (the
   program, the machine, the service, the window); closed there when the
   program ends (reaper) *)
let remote_windows : (int * string * string * int) list ref = ref []

let remember_window pid machine service w =
  if pid > 0 then
    locked lock (fun () -> remote_windows := (pid, machine, service, w) :: !remote_windows)

let handle_import machine c kind id payload =
  if kind = k_hello then other_version c.link payload
  else if kind = k_can then c.link.can <- words_of payload
  else if kind = k_ping then send_frame c.link k_pong 0 ""
  else if kind = k_challenge then begin
    (* the other machine asks who we are: our key's signature of its
       nonce and key, if that key is the one we know for it (a key we do
       not know for it: no proof; its services see us as unknown) *)
    if String.length payload = 64 then begin
      let nonce = String.sub payload 0 32 and theirs = String.sub payload 32 32 in
      let known = match List.find_opt (fun p -> p.Ipc_disc.pname = machine) (peers ()) with
        | Some { Ipc_disc.key = Some k; _ } -> k = theirs
        (* phase 1's lines: the key that SSH knows for that address. Never whichever
           asks: a machine we log in to could pass on to us another's challenge,
           and be us there (doc/decisions/ipc-link.md, 4) *)
        | Some { Ipc_disc.key = None; host = Some h; ssh_port; _ } ->
          List.mem theirs (try Ssh_keys.known known_file h (Option.value ssh_port ~default:22) with _ -> [])
        | _ -> false in
      if known then begin
        let k = my_key () in
        send_frame c.link k_proof 0
          (k.Ssh_keys.pub ^ Curve25519.sign ~seed:k.Ssh_keys.seed (who_message nonce theirs))
      end else warn (machine ^ ": its key is not the one known for it: no proof sent")
    end
  end else if kind = k_msg then begin
    match locked lock (fun () ->
        match Hashtbl.find_opt c.clients id with
        | Some cl when not cl.closed -> cl.waiting <- max 0 (cl.waiting - 1); Some cl
        | _ -> None) with
    | Some cl ->
      if cl.creating then begin
        cl.creating <- false;
        match created payload with
        | Some w -> remember_window cl.pid machine cl.service w
        | None -> ()
      end;
      to_client cl payload
    | None -> ()
  end else if kind = k_close then begin
    match locked lock (fun () ->
        match Hashtbl.find_opt c.clients id with
        | Some cl when not cl.closed -> cl.closed <- true; Hashtbl.remove c.clients id; Some cl
        | _ -> None) with
    | Some cl -> close_client cl
    | None -> ()
  end else if kind = k_refused then begin
    let why = machine ^ ": " ^ payload in
    match locked lock (fun () ->
        match Hashtbl.find_opt c.clients id with
        | Some cl ->
          cl.refused <- Some why;
          let w = cl.waiting in cl.waiting <- 0; if w > 0 then Some cl else None
        | None -> None) with
    | Some cl -> to_client cl (error_reply why)
    | None -> ()
  end else if kind = k_listed then
    locked lock (fun () ->
        match Hashtbl.find_opt c.lists id with
        | Some r -> r := Some payload
        | None -> ())

(* ---- services offered by the connecting side (doc/decisions/ipc-link.md, 8):
   on a link that another machine opened, the calls of the programs here go the other
   way, as an import's; [c], such a link seen so *)

let offers : (string * string, conn) Hashtbl.t = Hashtbl.create 4       (* (machine, service); under lock *)
let import_offered : (string, unit) Hashtbl.t = Hashtbl.create 4       (* the proxies that go to an offer only *)
let import_ports : (string, int) Hashtbl.t = Hashtbl.create 8          (* every proxy, its port *)

let proxy_name machine service = machine ^ "/" ^ service

(* what becomes of an offer, said to who offers: in a thread, as that link may
   be one that takes nothing any more *)
let tell_offer c service state =
  ignore (Thread.create (fun () -> try send_frame c.link k_offered 0 (service ^ " " ^ state) with _ -> ()) ())

let offer_state machine service =
  let proxy = proxy_name machine service in
  match locked lock (fun () -> Hashtbl.mem import_offered proxy, Hashtbl.mem import_ports proxy) with
  | true, _ -> "yes"
  | false, true -> Printf.sprintf "waits %s is imported there from that machine's own ipcd: ipc unimport %s %s, then ipc import" proxy machine service
  | _ -> "waits"

let take_offers c who names =
  match who with
  | None -> List.iter (fun n -> tell_offer c n "no this link proved no key: it is nobody's") names
  | Some machine ->
    let names = List.filteri (fun i _ -> i < 64) names in
    let good, bad = List.partition (fun n ->
        Ipc_disc.valid_name n && String.length (proxy_name machine n) <= 63) names in
    let lost = locked lock (fun () ->
        let mine = Hashtbl.fold (fun (m, n) c' l -> if c' == c && m = machine then n :: l else l) offers [] in
        List.iter (fun n -> if not (List.mem n good) then Hashtbl.remove offers (machine, n)) mine;
        List.filter_map (fun n ->
            let was = Hashtbl.find_opt offers (machine, n) in
            Hashtbl.replace offers (machine, n) c;
            match was with Some c' when c' != c -> Some (c', n) | _ -> None) good) in
    List.iter (fun (c', n) -> tell_offer c' n ("no another program of " ^ machine ^ " offers it now")) lost;
    List.iter (fun n -> tell_offer c n "no not a service's name") bad;
    List.iter (fun n -> log (machine ^ " offers " ^ n); tell_offer c n (offer_state machine n)) good

(* a client of an offered service told, and its channel freed: its next call
   opens another, and finds the link that is there then *)
let end_client c id cl why =
  let ours, waits = locked lock (fun () ->
      let was = cl.closed and w = cl.waiting in
      cl.closed <- true; cl.waiting <- 0;
      Hashtbl.remove c.clients id;
      not was, w > 0) in
  if ours then begin
    if waits then to_client cl (error_reply why);
    close_client cl
  end

(* a frame on one of those channels *)
let handle_offered c who kind id payload =
  let machine = match who with Some m -> m | None -> "?" in
  match locked lock (fun () -> Hashtbl.find_opt c.clients id) with
  | None -> ()
  | Some cl ->
    if kind = k_refused then end_client c id cl (payload ^ " (" ^ machine ^ ")")
    else if kind = k_close then end_client c id cl (Printf.sprintf "lost: %s: its program closed the channel" machine)
    (* an answer only while a request waits for one: what nobody asked for is
       not kept for a program that does not read *)
    else if cl.waiting = 0 || String.length payload > longest then begin
      warn (Printf.sprintf "%s/%s: %s: channel closed" machine cl.service
              (if cl.waiting = 0 then "an answer nobody asked for" else "an answer over 16 MB"));
      (try send_frame c.link k_close id "" with _ -> ());
      end_client c id cl (Printf.sprintf "lost: %s: an answer over 16 MB" machine)
    end else handle_import machine c kind id payload

(* the link has fallen: its offers are not there, its clients are told *)
let offers_down c who =
  let clients = locked lock (fun () ->
      c.up <- false;
      let gone = Hashtbl.fold (fun k c' l -> if c' == c then k :: l else l) offers [] in
      List.iter (Hashtbl.remove offers) gone;
      Hashtbl.fold (fun id cl l -> (id, cl) :: l) c.clients []) in
  let machine = match who with Some m -> m | None -> "?" in
  List.iter (fun (id, cl) -> end_client c id cl (Printf.sprintf "lost: %s: the connection ended" machine)) clients

(* a link from another machine (through sshd): its frames until it ends *)
let serve_link (io : Ssh_transport.io) =
  let ident = { who = None; since = Unix.gettimeofday (); settled = false } in
  let l = new_link ~peer:"a link" ~write:io.write ~shut:io.close ~importing:false
      (fun () -> match ident.who with Some (m, _) -> m | None -> "?") in
  let chans : (int, exported) Hashtbl.t = Hashtbl.create 16 and lock = Mutex.create () in
  let nonce = Ssh_wire.random 32 in
  let who () = Option.map fst ident.who in
  (* the same link, for what the other side offers *)
  let back = { link = l; clients = Hashtbl.create 4; lists = Hashtbl.create 1; up = true } in
  (* the proof held, failed or did not come: said to who wants to know *)
  let settle () =
    ident.settled <- true;
    if List.mem "known" l.can then
      send_frame l k_known 0 (match ident.who with Some (m, _) -> m | None -> "") in
  let windows = ref [] in              (* display/1's windows opened through the link *)
  let find id = locked lock (fun () -> Hashtbl.find_opt chans id) in
  (* this link's helpers, by user; each one's messages to the link *)
  let helpers : (string, helper) Hashtbl.t = Hashtbl.create 2 in
  let rec from_helper user h =
    match Mynos.recv h.hc with
    | exception Mynos.Error _ ->
      (* it ended: its channels too; the next call starts another *)
      let theirs = locked lock (fun () ->
          (match Hashtbl.find_opt helpers user with
           | Some h' when h' == h -> Hashtbl.remove helpers user | _ -> ());
          Hashtbl.fold (fun id e acc -> match e.via with Some h' when h' == h -> (id, e) :: acc | _ -> acc) chans []) in
      List.iter (fun (id, e) -> ended l chans lock id e) theirs;
      (try Mynos.free_channel h.hc with Mynos.Error _ -> ());
      (try ignore (Mynos.wait h.hpid) with Mynos.Error _ -> ())
    | m ->
      if String.length m >= 5 then begin
        let id = get_u32 m 1 and rest = String.sub m 5 (String.length m - 5) in
        match find id with
        | None -> ()
        | Some e ->
          match m.[0] with
          | 'o' when String.length rest = 4 -> e.ch <- get_u32 rest 0; channel_opened e
          | 'm' -> (try reply_out l lock windows id e rest with _ -> ())
          | 'x' ->
            (* not there for this user: said to every request, and looked for again *)
            channel_freed e; e.ch <- -1; e.via <- None;
            (try send_frame l k_msg id (error_reply ("not_found: " ^ rest)) with _ -> ())
          | 'c' ->
            (* (those it did not give: what it was handed less what it gave) *)
            if String.length rest = 4 then
              locked lock (fun () -> e.taken <- e.taken - (e.handed - get_u32 rest 0));
            ended l chans lock id e
          | _ -> ()
      end;
      from_helper user h in
  let helper_of user =
    match locked lock (fun () -> Hashtbl.find_opt helpers user) with
    | Some h -> h
    | None ->
      let h = start_helper user in
      locked lock (fun () -> Hashtbl.replace helpers user h);
      log ("a program of " ^ user ^ "'s for the link");
      ignore (Thread.create (fun () -> from_helper user h) ());
      h in
  (* (false: the count was said already, the message is not to be given) *)
  let count (e : exported) n = locked lock (fun () ->
      not e.told && begin
        e.taken <- e.taken + n; if e.via <> None then e.handed <- e.handed + n; true
      end) in
  let answer id (e : exported) why =
    locked lock (fun () -> e.taken <- e.taken + 1);
    send_frame l k_msg id (error_reply why) in
  (* a channel's messages given to its service, by a thread of the channel's own; the
     service's channel made at the first (a service connected and left without a word
     may complain; and one that is busy may let us wait here too) *)
  let feed_service id (e : exported) payload =
        if e.ch < 0 && e.via = None then begin
          match Option.get e.way with
          | Direct ->
            (match Mynos.connect (Mynos.lookup e.service) with
             | ch ->
               if still_there e (fun () -> e.ch <- ch; channel_opened e) then
                 ignore (Thread.create (fun () -> pump l chans lock windows id e) ())
               else (try Mynos.free_channel ch with Mynos.Error _ -> ())
             | exception ex -> answer id e ("not_found: " ^ e.service ^ ": " ^ message ex))
          | As user ->
            (match let h = helper_of user in to_helper h 'o' id e.service; h with
             | h -> if not (still_there e (fun () -> e.via <- Some h)) then to_helper h 'c' id ""
             | exception ex -> answer id e ("denied: " ^ message ex))
          | Nobody name ->
            (* (said here too: a file's error is a word, "denied") *)
            nobody_said (match ident.who with Some (m, _) -> m | None -> "a machine") name;
            answer id e (Printf.sprintf
              "denied: there is no user %s on %s (there: user add %s; or ipc open, for this whole machine)"
              name (my_name ()) name)
        end;
        if (e.ch >= 0 || e.via <> None) && count e 1 then begin
          if is_create payload then e.creating <- true;
          (try match e.via with Some h -> to_helper h 'm' id payload | None -> Mynos.send e.ch payload
           with Mynos.Error _ -> ignore (count e (-1)))
        end in
  let feed id (e : exported) = work e.inbox (feed_service id e) (fun () -> let_go id e) in
  let handle kind id payload =
    if kind = k_hello then other_version l payload
    else if kind = k_can then l.can <- words_of payload
    else if kind = k_ping then send_frame l k_pong 0 ""
    else if kind = k_offer then take_offers back (who ()) (words_of payload)
    else if id >= reverse then begin
      if kind = k_msg || kind = k_close || kind = k_refused then handle_offered back (who ()) kind id payload
    end
    else if kind = k_proof || kind = k_proof_ssh then begin
      (* the other machine's key, and its signature of our nonce: it must
         be a key of the peers file, and the signature must hold *)
      if String.length payload = 96 then begin
        let pub = String.sub payload 0 32 and signature = String.sub payload 32 64 in
        match List.find_opt (fun p -> p.Ipc_disc.key = Some pub) (peers ()) with
        | Some p when (let m = who_message nonce (my_key ()).Ssh_keys.pub in
                       Curve25519.verify ~pub (if kind = k_proof_ssh then Ipc_disc.sshsig "mynos-ipc-who" m else m) signature) ->
          ident.who <- Some (p.Ipc_disc.pname, Ssh_keys.fingerprint pub);
          log ("the link is " ^ p.Ipc_disc.pname ^ "'s")
        | Some _ -> warn "a link's proof does not hold"
        | None -> warn "a link's proof: a key not in the peers file"
      end;
      settle ()
    end else if kind = k_from then begin
      match find id, String.index_opt payload ' ' with
      | Some e, Some i ->
        (match int_of_string_opt (String.sub payload 0 i) with
         | Some pid -> e.rpid <- pid | None -> ());
        e.program <- String.sub payload (i + 1) (String.length payload - i - 1)
      | _ -> ()
    end else if kind = k_user then begin
      match find id with
      | Some e when payload <> "" -> e.user <- Some payload
      | _ -> ()
    end else if kind = k_open then begin
      match open_export ident payload with
      | Error why -> log why; send_frame l k_refused id why
      | Ok _ when locked activity (fun () -> !open_chans) >= most ->
        send_frame l k_refused id (Printf.sprintf "busy: %d calls wait here already" most)
      | Ok e ->
        log ("open " ^ payload);
        opened 1; touch ();
        locked lock (fun () -> Hashtbl.replace chans id e)
    end else if kind = k_msg then begin
      match find id with
      | None -> ()
      | Some e when e.drop -> e.drop <- false; locked lock (fun () -> e.taken <- e.taken + 1)
      | Some e ->
        touch ();
        if e.way = None then e.way <- Some (way_of e);
        match refusal e payload with
        | None ->
          (* exported to some machines only: this one must have proved it
             is one of them (the proof settled: such a request came before
             it was held until then, below) *)
          let allowed = e.ch >= 0 || e.via <> None || e.machines = [] ||
                        (match e.ident.who with
                         | Some (m, _) -> List.mem m e.machines
                         | None -> false) in
          if not allowed then
            answer id e ("not_allowed: " ^ e.service ^ " is not exported to this machine")
          else begin
            if put e.inbox payload then feed id e
            else begin
              warn (Printf.sprintf "%s does not take its messages: a channel closed" e.service);
              ended l chans lock id e
            end
          end
        | Some why ->
          log (e.service ^ ": refused: " ^ why);
          (* attach and resize are followed by the pixels: dropped *)
          if String.length why > 8 && String.sub why 0 8 = "invalid:"
             && (try let r = Wire.reader payload in
                   Wire.read r Wire.string = "display/1"
                 with _ -> false) then e.drop <- true;
          answer id e why
    end else if kind = k_close then begin
      match locked lock (fun () ->
          match Hashtbl.find_opt chans id with
          | Some e when not e.closed -> e.closed <- true; Hashtbl.remove chans id; Some e
          | _ -> None) with
      | Some e ->
        opened (-1);
        (* (what it had sent is given first) *)
        finish e.inbox; feed id e
      | None -> ()
    end else if kind = k_list then
      send_frame l k_listed id
        (Wire.to_string listing
           (if is_open_link ident then
              List.sort_uniq compare (List.filter_map (fun (s, _, _) ->
                  if String.contains s '/' || List.mem s never_by_itself then None else Some (s, "full", "")) (Mynos.registered ()))
            else List.map (fun (s, m) -> s, mode_name m, summary s) (exports ())))
  in
  (* the frames that came while the proof was awaited, from the first
     that needs it (a request to a service exported to some machines
     only), in order; handled when the proof settles: it came, it failed,
     or it did not come in [proof_time] *)
  let held = Queue.create () and hlock = Mutex.create () in
  let flush () =
    while not (Queue.is_empty held) do
      let kind, id, payload = Queue.pop held in
      handle kind id payload
    done in
  (* (with open machines, what may be opened depends on which this is) *)
  let needs_proof kind id =
    not ident.settled &&
    if kind = k_offer then true else
    if kind = k_open || kind = k_list then open_machines () <> [] else
    kind = k_msg &&
    match find id with
    | Some e -> e.ch < 0 && e.machines <> [] && not e.drop
    | None -> false in
  let settle_later () =
    ignore (Thread.create (fun () ->
        Thread.delay (max 0.0 (ident.since +. proof_time -. Unix.gettimeofday ()));
        try locked hlock (fun () ->
            if not ident.settled then begin
              warn "a link's proof did not come";
              settle ();
              flush ()
            end)
        with e -> log ("link: " ^ message e); io.close ()) ()) in
  let dispatch kind id payload =
    locked hlock (fun () ->
        if kind = k_proof || kind = k_proof_ssh then begin handle kind id payload; flush () end
        else if not (Queue.is_empty held) then Queue.push (kind, id, payload) held
        else if needs_proof kind id then begin
          Queue.push (kind, id, payload) held; settle_later ()
        end else handle kind id payload) in
  let feed = frames (counted l dispatch) in
  (try
     send_frame l k_hello 0 version;
     send_frame l k_can 0 (String.concat " " abilities);
     ident.since <- Unix.gettimeofday ();
     send_frame l k_challenge 0 (nonce ^ (my_key ()).Ssh_keys.pub);
     watch l ~over:(fun () -> not back.up) ~fall:(fun why ->
         warn (Printf.sprintf "%s: %s: the link has fallen" (Option.value (who ()) ~default:"a link") why); io.close ());
     let rec go () = match io.read () with "" -> () | d -> l.heard <- Mynos.uptime (); feed d; go () in
     go ()
   with e -> log ("link: " ^ message e));
  io.close ();
  offers_down back (who ());
  let left, theirs = locked lock (fun () ->
      let l = Hashtbl.fold (fun id e acc -> (id, e) :: acc) chans [] in
      List.iter (fun (_, (e : exported)) -> e.closed <- true) l;
      Hashtbl.reset chans; l, Hashtbl.fold (fun _ h acc -> h :: acc) helpers []) in
  opened (- List.length left);
  List.iter (fun (id, (e : exported)) -> finish ~drop:true e.inbox; let_go id e) left;
  (* (the helpers end when their channel does: from_helper waits for them) *)
  List.iter (fun h -> try Mynos.kill h.hpid with Mynos.Error _ -> ()) theirs;
  (* the other machine gone: its programs' windows here closed *)
  List.iter (fun wid ->
      try
        let ch = Mynos.connect (Mynos.lookup "display") in
        Fun.protect ~finally:(fun () -> try Mynos.free_channel ch with Mynos.Error _ -> ())
          (fun () -> Mynos.send ch (destroy_message wid); ignore (Mynos.recv ~timeout:2.0 ch))
      with _ -> ()) (locked lock (fun () -> !windows))

(* links from 127.0.0.1 (sshd's forwarded channels) only *)
let listen port =
  let ls = Net_io.call (Net.Listen port) in
  let accept = Net.connect () in
  let rec loop () =
    (match Net.call accept (Net.Accept ls) with
     | sock, addr, _ ->
       if addr <> "127.0.0.1" then begin
         log ("refused a link from " ^ addr);
         (try Net_io.call (Net.Close sock) with _ -> ())
       end else
         ignore (Thread.create (fun () -> serve_link (Net_io.io sock)) ())
     | exception e -> warn ("accept: " ^ message e); Thread.delay 1.0);
    loop () in
  loop ()

(* ---------------------------------------------------------------- importing *)

(* the SSH connection to a machine, and the channel to its ipcd *)
let connect_machine machine =
  let p = match List.find_opt (fun p -> p.Ipc_disc.pname = machine) (peers ()) with
    | Some p -> p
    | None -> failwith (Printf.sprintf "%s is not in %s" machine peers_file) in
  (* with a key (ipc trust): as "ipc", with this machine's key, to the
     address it is heard at now, else the one in peers (a lease of DHCP
     changes; the key is checked all the same); without (phase 1's lines):
     as the user, with id_ed25519, the host in known_hosts *)
  let host, ssh_port, user, keys, check =
    match p.key with
    | Some pub ->
      let h = List.find_opt (fun h -> h.h_pub = pub) (heard_now ()) in
      let host = match h, p.host with
        | Some h, _ -> h.h_addr
        | None, Some a -> a
        | None, None -> failwith (Printf.sprintf "%s has no address in %s and is not heard"
                                    machine peers_file) in
      let port = match h, p.ssh_port with
        | Some h, _ -> h.h_ssh | None, Some n -> n | None, None -> 22 in
      host, port, Sshd.ipc_user, [ my_key () ], (fun k -> k = pub)
    | None ->
      let host = Option.get p.host and port = Option.value p.ssh_port ~default:22 in
      let keys = if Sys.file_exists id_file then
          (match Ssh_keys.of_file (Net_io.read_file id_file) with Ok k -> [ k ] | Error _ -> [])
        else [] in
      if keys = [] then failwith ("no key: make one with ssh-keygen (" ^ id_file ^ ")");
      let user = match p.user with
        | Some u -> u | None -> Option.value (Sys.getenv_opt "USER") ~default:"root" in
      host, port, user, keys, (fun k -> List.mem k (Ssh_keys.known known_file host port)) in
  let unknown = ref false in
  let sock = Net_io.connect host ssh_port in
  let io = Net_io.io sock in
  let check pub = check pub || (unknown := true; false) in
  match
    let tr = Ssh_transport.create ~check_host:check Ssh_transport.Client io in
    Ssh_client.authenticate tr ~user
      { keys; password = (fun () -> None); banner = ignore };
    Ssh_client.open_forward tr ~host:"127.0.0.1" ~port:default_port
  with
  | s -> s, io
  | exception e ->
    io.close ();
    if !unknown then
      failwith (if p.key <> None then
                  Printf.sprintf "the machine at %s is not the %s this one trusts (another key)"
                    host machine
                else Printf.sprintf "%s's key is not known: ssh to %s once first" machine host)
    else match e with
      | Ssh_client.Failed m when p.key <> None
                                 && (m = "no password"
                                     || String.starts_with ~prefix:"permission denied" m) ->
        failwith (Printf.sprintf "%s does not trust this machine yet: ipc trust %s there"
                    machine (my_name ()))
      | e -> raise e

let conn_of machine =
  match locked lock (fun () -> Hashtbl.find_opt conns machine) with
  | Some c -> c
  | None ->
    locked connecting (fun () ->
        match locked lock (fun () -> Hashtbl.find_opt conns machine) with
        | Some c -> c
        | None ->
          log ("connecting to " ^ machine);
          let s, io = connect_machine machine in
          let link = new_link ~peer:machine ~shut:io.close ~importing:true (fun () -> machine)
              ~write:(fun d -> if not (Ssh_client.send_input s d) then
                         raise (Ssh_transport.Disconnected "the channel closed")) in
          let c = { link; clients = Hashtbl.create 16; lists = Hashtbl.create 2; up = true } in
          send_frame link k_hello 0 version;
          send_frame link k_can 0 (String.concat " " connecting_abilities);
          let feed = frames (counted link (handle_import machine c)) in
          let feed d = link.heard <- Mynos.uptime (); feed d in
          watch link ~over:(fun () -> not c.up) ~fall:(fun why -> down machine c (machine ^ ": " ^ why));
          ignore (Thread.create (fun () ->
              let why = match Ssh_client.run s ~output:feed ~errors:ignore with
                | _ -> "the connection ended"
                | exception e -> message e in
              down machine c (machine ^ ": " ^ why)) ());
          locked lock (fun () -> Hashtbl.replace conns machine c);
          log ("connected to " ^ machine);
          c)

(* a program's name, for the other machine's services (k_from) *)
let program_of pid =
  match List.find_opt (fun p -> p.Mynos.p_pid = pid) (Mynos.processes ()) with
  | Some p -> p.Mynos.name
  | None -> "?"
  | exception _ -> "?"

(* whose a program is, for k_user. The system's programs count as the first
   user's: they ask for somebody (a mount's readers), and another machine's
   system is not this one's *)
let user_said pid =
  match Sshd.users () with
  | [] -> "user first"
  | l ->
    let u = Sshd.user_of pid in
    match List.find_opt (fun p -> p.Sshd.number = u) l, List.find_opt Sshd.is_first l with
    | Some p, _ -> if Sshd.is_first p then p.Sshd.login ^ " first" else p.Sshd.login
    | None, Some p -> p.Sshd.login ^ " first"
    | None, None -> "user first"

(* an import of a file service is a mount too (mynos-ewyy.5,
   doc/decisions/filesystem.md, proposal B): MACHINE's disk
   (fatfs, or ext2) at /net/MACHINE/disk, its tmpfs at /net/MACHINE/tmp, its RAM disk at
   /net/MACHINE/system, another (an sshfs) by its name; read-only or not
   as the other machine's bridge has it (its exports) *)
let mount_point machine service =
  match List.assoc_opt service file_services with
  | Some folder -> Some ("/net/" ^ machine ^ "/" ^ folder)
  | None when List.exists (fun prefix -> String.starts_with ~prefix service) [ "fatfs-"; "ext2-"; "exfat-"; "sshfs-" ] ->
    Some ("/net/" ^ machine ^ "/" ^ service)
  | None -> None

let mount_import machine service =
  match mount_point machine service with
  | None -> ()
  | Some at ->
    (try Mount.call (Mount.Mount (at, proxy_name machine service, false)); log ("mounted " ^ at)
     with e -> warn (at ^ ": not mounted: " ^ message e))

let umount_import machine service =
  match mount_point machine service with
  | None -> ()
  | Some at -> (try Mount.call (Mount.Umount at) with _ -> ())

(* one program's channel to a proxy name *)
(* a confined program's request to another machine's file service,
   read here and held to its namespace's folders of it as tmpfs and
   fatfs hold theirs (Fsguard; mynos-ma7e): the reason it is refused, or
   None *)
let fs_refusal pid proxy msg =
  if not (Fsguard.confined pid ~service:proxy) then None   (* the rest: as they are *)
  else match Fs.decode msg with
  | Ok (Fs.Protocol.Request r) ->
    (try Fsguard.guard { Ipc.pid; io = false; remote = lazy None } ~service:proxy r; None
     with Failure e -> Some (e ^ ": a confined program, outside its namespace's folders"))
  | Error _ -> None                      (* describe, or not fs/1: the other side says *)

let serve_client machine service pc =
  let offered = locked lock (fun () -> Hashtbl.mem import_offered (proxy_name machine service)) in
  let id = (if offered then reverse else 0) + fresh () in
  let pid = try Mynos.channel_peer pc with Mynos.Error _ -> -1 in
  let cl = { pc; pid; service; creating = false; opened = false; refused = None; closed = false;
             waiting = 0; out = new_line (); freed = false } in
  (* a confined program (an agent's task: mynos-ewyy.4) reaches another
     machine's file service only if its namespace shows it (a bind a
     person allowed); then each request it sends is read, and held to
     those folders (fs_refusal) *)
  if mount_point machine service <> None
     && not (Fsguard.reaches pid ~service:(proxy_name machine service)) then
    cl.refused <- Some "denied: a confined program: not in its namespace";
  let conn = ref None in
  let fail why = to_client cl (error_reply why) in
  let rec loop () =
    match Mynos.recv pc with
    | exception Mynos.Error _ -> ()                 (* the program freed its end *)
    | msg ->
      let refusal =
        if mount_point machine service <> None then fs_refusal cl.pid (proxy_name machine service) msg
        else None in
      (match cl.refused with
       | Some why -> fail why
       | None when refusal <> None -> fail (Option.get refusal)
       | None ->
         match match !conn with
           | Some c -> c
           (* (an offer, or nothing: never by ssh to a machine whose program is off) *)
           | None when offered -> locked lock (fun () -> Hashtbl.find offers (machine, service))
           | None -> conn_of machine with
         | exception Not_found when offered -> fail (Printf.sprintf "lost: %s is not connected, or offers no %s now" machine service)
         | exception e -> fail (machine ^ ": " ^ message e)
         | c ->
           conn := Some c;
           let sent =
             try
               if not cl.opened then begin
                 locked lock (fun () -> Hashtbl.replace c.clients id cl);
                 cl.opened <- true;
                 send_frame c.link k_open id service;
                 send_frame c.link k_from id (Printf.sprintf "%d %s" cl.pid (program_of cl.pid));
                 send_frame c.link k_user id (user_said cl.pid)
               end;
               locked lock (fun () -> cl.waiting <- cl.waiting + 1);
               if is_create msg then cl.creating <- true;
               send_frame c.link k_msg id msg; None
             with e -> Some (machine ^ ": " ^ message e) in
           match sent with
           | None -> ()
           (* (its reader sees the link fall, and tells the others) *)
           | Some why when offered -> end_client c id cl ("lost: " ^ why); c.link.shut ()
           | Some why -> down machine c why);
      if not cl.closed then loop () in
  loop ();
  let tell = locked lock (fun () ->
      let was = cl.closed in
      cl.closed <- true;
      (match !conn with Some c -> Hashtbl.remove c.clients id | None -> ());
      not was && cl.opened) in
  (match !conn with
   | Some c when tell && c.up -> (try send_frame c.link k_close id "" with _ -> ())
   | _ -> ());
  (* (what was still for it, why its channel ends, is given before) *)
  close_client cl

let imports : (string * (string * string)) list ref = ref []   (* proxy, (machine, service) *)

let callers = ref 0                    (* the programs here with a channel to a proxy; under lock *)

(* one more than [most]: its question is taken (who sends waits for that), and the
   answer is that; so for a few at a time, the others only find their channel closed *)
let telling = ref 0
let too_many pc =
  let free () = try Mynos.free_channel pc with Mynos.Error _ -> () in
  if locked lock (fun () -> let full = !telling >= 32 in if not full then incr telling; full) then free ()
  else
    ignore (Thread.create (fun () ->
        Fun.protect ~finally:(fun () -> free (); locked lock (fun () -> decr telling)) (fun () ->
            try
              ignore (Mynos.recv ~timeout:2.0 pc);
              Mynos.send pc (error_reply (Printf.sprintf "busy: %d calls to other machines wait already" most))
            with Mynos.Error _ -> ())) ())

let import ?(offered = false) machine service =
  let name = proxy_name machine service in
  if String.contains machine '/' || String.contains machine ' ' || machine = "" then
    failwith "invalid: a machine's name has no / or spaces";
  if not (List.exists (fun p -> p.Ipc_disc.pname = machine) (peers ())) then
    failwith (Printf.sprintf "not_found: %s is not in %s" machine peers_file);
  if List.mem_assoc name (locked lock (fun () -> !imports)) then name
  else begin
    let port = try Mynos.register name
      with Mynos.Error _ -> failwith ("exists: the name " ^ name ^ " is taken") in
    locked lock (fun () ->
        imports := (name, (machine, service)) :: !imports;
        if offered then Hashtbl.replace import_offered name ();
        Hashtbl.replace import_ports name port);
    let live () = locked lock (fun () -> Hashtbl.find_opt import_ports name = Some port) in
    ignore (Thread.create (fun () ->
        (* until unimport frees the port *)
        while live () do
          match Mynos.listen port with
          | pc when locked lock (fun () -> let full = !callers >= most in if not full then incr callers; full) ->
            too_many pc
          | pc ->
            ignore (Thread.create (fun () ->
                Fun.protect ~finally:(fun () -> locked lock (fun () -> decr callers))
                  (fun () -> serve_client machine service pc)) ())
          | exception e -> if live () then (warn (name ^ ": " ^ message e); Thread.delay 1.0)
        done) ());
    log ("imported " ^ name ^ if offered then " (offered)" else "");
    (match locked lock (fun () -> Hashtbl.find_opt offers (machine, service)) with
     | Some c -> tell_offer c service (offer_state machine service) | None -> ());
    mount_import machine service;
    name
  end

(* a trusted member's file service heard announced: imported (and so
   mounted at /net/NAME) unless it is already (mynos-5igf) *)
let () =
  auto_import := fun machine service ->
    if not (List.mem_assoc (proxy_name machine service) (locked lock (fun () -> !imports))) then
      match import machine service with
      | name -> log ("by itself: " ^ name)
      | exception e -> log ("by itself: " ^ machine ^ "/" ^ service ^ ": " ^ message e)

(* an import taken back (mynos-txii): the name given back to the registry,
   its port freed (no new client; those connected go on until they end),
   its line gone from /etc/ipc/imports *)
let unimport machine service =
  let name = proxy_name machine service in
  match locked lock (fun () -> Hashtbl.find_opt import_ports name) with
  | None -> failwith (Printf.sprintf "not_found: %s is not imported here" name)
  | Some port ->
    (try Registry.call (Registry.Unregister name) with _ -> ());
    locked lock (fun () ->
        Hashtbl.remove import_ports name;
        Hashtbl.remove import_offered name;
        imports := List.remove_assoc name !imports);
    (match locked lock (fun () -> Hashtbl.find_opt offers (machine, service)) with
     | Some c -> tell_offer c service "waits" | None -> ());
    (try Mynos.free_port port with Mynos.Error _ -> ());
    umount_import machine service;
    let keep = List.filter (fun l -> not (List.mem (Ipc_disc.words l) [ [ machine; service ]; [ machine; service; "offered" ] ]))
        (Ipc_disc.read_lines imports_file) in
    if List.length keep <> List.length (Ipc_disc.read_lines imports_file) then
      (try Out_channel.with_open_bin imports_file (fun oc ->
           List.iter (fun l -> output_string oc (l ^ "\n")) keep)
       with Sys_error _ -> ());
    log ("unimported " ^ name)

(* ipc import: what that machine offers now is imported as an offer, and stays so
   (a line "MACHINE SERVICE offered" in /etc/ipc/imports, which an ipcd of before
   says it does not understand, and leaves); else it is reached by ssh, as ever *)
let import_now machine service =
  let offered = locked lock (fun () -> Hashtbl.mem offers (machine, service)) in
  let name = import ~offered machine service in
  let lines = Ipc_disc.read_lines imports_file in
  if locked lock (fun () -> Hashtbl.mem import_offered name)
  && not (List.exists (fun l -> Ipc_disc.words l = [ machine; service; "offered" ]) lines) then
    Net_io.write_file ~perm:0o644 imports_file
      (String.concat "\n" (List.filter (fun l -> String.trim l <> "") lines @ [ String.concat " " [ machine; service; "offered" ] ]) ^ "\n");
  name

(* the windows of programs that ended, closed on their machines *)
let reaper () =
  while true do
    Thread.delay 2.0;
    let dead = locked lock (fun () ->
        let alive (pid, _, _, _) =
          match Mynos.process_info pid with Some i -> i.Mynos.alive | None -> false in
        let d, a = List.partition (fun w -> not (alive w)) !remote_windows in
        remote_windows := a; d) in
    List.iter (fun (_, machine, service, wid) ->
        match locked lock (fun () -> Hashtbl.find_opt conns machine) with
        | None -> ()                   (* no connection: its windows went with it *)
        | Some c ->
          let id = fresh () in
          (try
             send_frame c.link k_open id service;
             send_frame c.link k_msg id (destroy_message wid);
             ignore (Thread.create (fun () ->
                 Thread.delay 2.0;
                 try send_frame c.link k_close id "" with _ -> ()) ())
           with _ -> ());
          log (Printf.sprintf "closed window %d on %s: its program ended" wid machine)) dead
  done

(* what a machine exports *)
let list machine =
  let c = conn_of machine in
  let id = fresh () and r = ref None in
  locked lock (fun () -> Hashtbl.replace c.lists id r);
  Fun.protect ~finally:(fun () -> locked lock (fun () -> Hashtbl.remove c.lists id))
    (fun () ->
       send_frame c.link k_list id "";
       let rec wait n =
         match locked lock (fun () -> !r) with
         | Some p -> Wire.of_string listing p
         | None ->
           if n = 0 || not c.up then failwith (machine ^ ": no answer")
           else (Thread.delay 0.05; wait (n - 1)) in
       wait 400)

(* ---------------------------------------------------------------- ipc/1 *)

type _ request =
  | Peers : (string * string * int * string) list request
  | Exports : (string * string) list request
  | Import : string * string -> string request
  | List : string -> (string * string * string) list request
  | Imports : (string * string * string) list request
  | Me : (string * string) request
  | Trust : string -> (string * string) request
  | Accept : string -> unit request
  | Unimport : string * string -> unit request
  | Set_open : string * bool -> unit request
  | Refuse : string -> unit request

module Protocol = struct
  let id = "ipc/1"
  let summary =
    "The bridge between machines (ipcd): the other machines, what this one \
     exports, the proxy names of another's services (MACHINE/SERVICE)."
  let peers_r = Wire.(list (pair (pair (field "name" string) (field "address" string))
                              (pair (field "port" int) (field "state" string))))
  let exports_r = Wire.(list (pair (field "service" string) (field "mode" string)))
  let import_a = Wire.(pair (field "machine" string) (field "service" string))
  let list_r = Wire.(list (triple (field "service" string) (field "mode" string)
                             (field "summary" string)))
  let imports_r = Wire.(list (triple (field "name" string) (field "machine" string)
                                (field "service" string)))
  let requests = Ipc.[
      request ~safe:true 0 "peers" "The machines trusted (/etc/ipc/peers) and heard on \
                                    the network: name, address, SSH port, state (trusted, \
                                    connected, new, asks to pair)." Wire.unit peers_r;
      request ~safe:true 1 "exports" "What this machine exports (/etc/ipc/exports): \
                                      service and mode (full, read-only)." Wire.unit exports_r;
      request 2 "import" "Register the proxy name MACHINE/SERVICE here for a service \
                          of another machine: its name." import_a Wire.string;
      request ~safe:true 3 "list" "What another machine exports: service, mode, summary."
        Wire.(field "machine" string) list_r;
      request ~safe:true 4 "imports" "The proxy names registered here." Wire.unit imports_r;
      request ~safe:true 5 "me" "This machine: its name and its key's fingerprint." Wire.unit
        Wire.(pair (field "name" string) (field "fingerprint" string));
      request 6 "trust" "Pairing with a machine heard, first half: waits until a person has \
                         asked the same there (two minutes); the code both machines show, \
                         and its key's fingerprint. An empty code: that machine is of an \
                         older version, and the two whole keys are to be compared."
        Wire.(field "machine" string) Wire.(pair (field "code" string) (field "fingerprint" string));
      request 7 "accept" "Pairing, second half, once the code was the same on both: the \
                          machine's key into /etc/ipc/peers." Wire.(field "machine" string) Wire.unit;
      request 8 "unimport" "Take an import back: the proxy name MACHINE/SERVICE unregistered \
                            here (programs connected go on until they end)." import_a Wire.unit;
      request 9 "open" "A trusted machine open (true): it may call every service here, in full, \
                        as this system's own programs; or no more (false): what is exported, \
                        each of its users as the one of the same name here."
        Wire.(pair (field "machine" string) (field "open" bool)) Wire.unit;
      request 10 "refuse" "Pairing: a no; nothing is left of it." Wire.(field "machine" string) Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let peers_c = Wire.(conv (List.map (fun (a, b, c, d) -> ((a, b), (c, d))))
                        (List.map (fun ((a, b), (c, d)) -> (a, b, c, d))) peers_r)

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Peers -> case 0
    | Exports -> case 1
    | Import (m, s) -> case 2; Wire.write w import_a (m, s)
    | List m -> case 3; Wire.write w Wire.string m
    | Imports -> case 4
    | Me -> case 5
    | Trust m -> case 6; Wire.write w Wire.string m
    | Accept m -> case 7; Wire.write w Wire.string m
    | Unimport (m, sv) -> case 8; Wire.write w import_a (m, sv)
    | Set_open (m, b) -> case 9; Wire.write w Wire.(pair string bool) (m, b)
    | Refuse m -> case 10; Wire.write w Wire.string m

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Peers
    | 1 -> Request Exports
    | 2 -> let m, s = Wire.read r import_a in Request (Import (m, s))
    | 3 -> Request (List (Wire.read r Wire.string))
    | 4 -> Request Imports
    | 5 -> Request Me
    | 6 -> Request (Trust (Wire.read r Wire.string))
    | 7 -> Request (Accept (Wire.read r Wire.string))
    | 8 -> let m, sv = Wire.read r import_a in Request (Unimport (m, sv))
    | 9 -> let m, b = Wire.read r Wire.(pair string bool) in Request (Set_open (m, b))
    | 10 -> Request (Refuse (Wire.read r Wire.string))
    | n -> raise (Wire.Error (Printf.sprintf "ipc: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Peers -> peers_c
    | Exports -> exports_r
    | Import _ -> Wire.string
    | List _ -> list_r
    | Imports -> imports_r
    | Me -> Wire.(pair string string)
    | Trust _ -> Wire.(pair string string)
    | Accept _ -> Wire.unit
    | Unimport _ -> Wire.unit
    | Set_open _ -> Wire.unit
    | Refuse _ -> Wire.unit
end

module I = Ipc.Make (Protocol)
module W = Ipc.Make (Ipc.Caller_protocol)

(* the system's programs and the administrators': by /proc and userd's list, as
   Sshd's (nettools starts where there are no users) *)
let may_manage (c : Ipc.caller) =
  not (Ipc.bridged c) && Ipc.remote c = None &&
  match Sshd.users () with
  | [] -> true
  | _ ->
    let u = Sshd.user_of c.pid in
    u = 0 || (match List.find_opt (fun (x : Users.user) -> x.number = u) (Users.call Users.List) with
        | Some x -> List.mem "admin" x.groups | None -> false | exception _ -> false)

let set_open machine on =
  if not (List.exists (fun p -> p.Ipc_disc.pname = machine && p.Ipc_disc.key <> None) (peers ())) then
    failwith (Printf.sprintf "not_found: %s is not a machine trusted by its key (ipc trust %s)" machine machine);
  let others = List.filter (( <> ) machine) (open_machines ()) in
  Out_channel.with_open_bin open_file (fun oc ->
      List.iter (fun m -> output_string oc (m ^ "\n")) (if on then others @ [ machine ] else others));
  warn (if on then machine ^ " is open: it may do everything here" else machine ^ " is not open any more")

let handle : I.handler = { handle = fun (type a) caller (r : a request) : a ->
    (match r with
     | (Trust _ | Accept _ | Refuse _ | Set_open _ | Import _ | Unimport _) when not (may_manage caller) ->
       failwith "denied: only an administrator says which machines are trusted, open or imported"
     | _ -> ());
    match r with
    | Peers ->
      let hs = heard_now () in
      let known = List.map (fun (p : Ipc_disc.peer) ->
          let h = match p.key with
            | Some k -> List.find_opt (fun h -> h.h_pub = k) hs | None -> None in
          let addr = match h, p.host with
            | Some h, _ -> h.h_addr | None, Some a -> a | None, None -> "-" in
          let port = match h, p.ssh_port with
            | Some h, _ -> h.h_ssh | None, Some n -> n | None, None -> 22 in
          let up = locked lock (fun () -> Hashtbl.mem conns p.pname) in
          p.pname, addr, port,
          (if p.key = None then "by hand" else if List.mem p.pname (open_machines ()) then "trusted, open" else "trusted") ^ (if up then ", connected" else "")
          ^ (match locked lock (fun () -> Hashtbl.fold (fun (m, n) _ l -> if m = p.pname then n :: l else l) offers []) with
              | [] -> "" | l -> ", offers: " ^ String.concat " " (List.sort compare l)))
          (peers ()) in
      let others = List.filter_map (fun h ->
          if trusted h.h_pub then None
          else Some (h.h_name, h.h_addr, h.h_ssh, if h.h_pair then "asks to pair" else "new")) hs in
      known @ others
    | Me -> my_name (), Ssh_keys.fingerprint (my_key ()).Ssh_keys.pub
    | Trust m -> trust m
    | Accept m -> accept m
    | Refuse m -> refuse m
    | Exports -> List.map (fun (s, m) -> s, mode_name m) (exports ())
    | Import (m, s) -> import_now m s
    | Unimport (m, s) -> unimport m s
    | Set_open (m, on) -> set_open m on
    | List m -> list m
    | Imports ->
      List.rev_map (fun (n, (m, s)) -> n, m, s) (locked lock (fun () -> !imports)) }

let main args =
  (match args with
   | [ "--as"; p ] -> (match int_of_string_opt p with Some p -> helper_main p | None -> exit 2)
   | _ -> ());
  let port = ref default_port in
  let rec opts = function
    | [] -> ()
    | "-p" :: p :: rest -> (match int_of_string_opt p with
        | Some n -> port := n; opts rest
        | None -> prerr_endline "ipcd: bad port"; exit 2)
    | "-s" :: p :: rest -> (match int_of_string_opt p with
        | Some n -> sshd_port := n; opts rest
        | None -> prerr_endline "ipcd: bad port"; exit 2)
    | "-v" :: rest -> verbose := true; opts rest
    | _ -> prerr_endline "usage: ipcd [-p PORT] [-s SSHPORT] [-v]"; exit 2 in
  opts args;
  (match Mynos.lookup "ipc" with
   | _ -> prerr_endline "ipcd: already running (the name ipc is taken)"; exit 1
   | exception Mynos.Error _ -> ());
  (* the IPC sign goes to this machine's display, whatever the shell
     that started ipcd said (MYNOS_DISPLAY: Display.connect) *)
  Unix.putenv "MYNOS_DISPLAY" "";
  ignore (Thread.create indicator ());
  ignore (Thread.create reaper ());
  log (Printf.sprintf "this machine: %s, key %s" (my_name ())
         (Ssh_keys.fingerprint (my_key ()).Ssh_keys.pub));
  (match Net_io.call (Net.Udp_bind default_port) with
   | s ->
     udp := s;
     ignore (Thread.create (fun () -> try hear () with e -> warn ("udp: " ^ message e)) ());
     ignore (Thread.create announce ())
   | exception e -> warn (Printf.sprintf "UDP port %d: %s: machines are not found by \
                                         themselves" default_port (message e)));
  ignore (Thread.create (fun () ->
      try listen !port
      with e -> warn (Printf.sprintf "port %d: %s" !port (message e))) ());
  (* the imports kept across restarts: "MACHINE SERVICE" lines *)
  List.iter (function
      | [ m; s ] -> (try ignore (import m s) with e -> warn (message e))
      | [ m; s; "offered" ] -> (try ignore (import ~offered:true m s) with e -> warn (message e))
      | l -> warn (imports_file ^ ": not understood: " ^ String.concat " " l))
    (lines imports_file);
  (* who calls, for the services here (caller/1, mynos-3vfk.4) *)
  ignore (Thread.create (fun () ->
      try
        W.serve_sessions ~spawn:(fun f -> ignore (Thread.create f ())) "ipc-caller"
          { W.handle = fun (type a) _ (r : a Ipc.caller_request) : a ->
                match r with Ipc.Who ch -> who_calls ch }
      with e -> warn ("ipc-caller: " ^ message e)) ());
  I.serve_sessions ~spawn:(fun f -> ignore (Thread.create f ())) "ipc" handle
