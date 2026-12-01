(* ipcd: typed IPC between machines (doc/decisions/remote-ipc.md).

     ipcd [-p PORT] [-v]

   One bridge on each machine, an ordinary service.

   Exporting. /disk/ipc/exports names the services other machines may
   call, one a line: "fatfs read-only", "llmd full" ("#" a comment).
   Nothing else is reachable. ipcd listens on TCP PORT (7419) for links
   from 127.0.0.1 only: the other machine comes through this machine's
   sshd, which forwards a channel to it (ssh -L's direct-tcpip), so the
   login and the cipher are SSH's. A read-only service lets through only
   the requests its description marks safe, describe, and fs/1's open
   for reading. display/1's attach and resize (a window's pixels, shared
   memory) never cross: phase 2.

   Importing. /disk/ipc/peers names the other machines, one a line:
   "pi400 192.168.1.40 [SSHPORT [USER]]". `ipc import pi400 fatfs`
   registers the proxy name "pi400/fatfs" here; a program that connects
   to it is a program of that machine's fatfs: each of its messages goes
   over one SSH connection per machine (logged in with
   /disk/ssh/id_ed25519, the machine's key checked in
   /disk/ssh/known_hosts: ssh to it once first), the replies come back.
   If the connection drops, a waiting caller gets an error naming the
   machine; the request may or may not have been done (never sent twice).

   The `ipc` command talks to ipcd through the local service "ipc"
   (protocol ipc/1, below). *)

let dir = "/disk/ipc"
let exports_file = Filename.concat dir "exports"
let peers_file = Filename.concat dir "peers"
let imports_file = Filename.concat dir "imports"
let default_port = 7419
let version = "mynos-ipc/1"

let verbose = ref false
let log m = if !verbose then prerr_endline ("ipcd: " ^ m)
let warn m = prerr_endline ("ipcd: " ^ m)

let locked m f = Mutex.lock m; Fun.protect ~finally:(fun () -> Mutex.unlock m) f

(* ---------------------------------------------------------------- files *)

type mode = Full | Read_only

let mode_name = function Full -> "full" | Read_only -> "read-only"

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
let exports () =
  List.filter_map (function
      | [ s ] -> Some (s, Read_only)
      | [ s; "full" ] -> Some (s, Full)
      | [ s; "read-only" ] -> Some (s, Read_only)
      | l -> warn (exports_file ^ ": not understood: " ^ String.concat " " l); None)
    (lines exports_file)

type peer = { name : string; host : string; ssh_port : int; user : string }

let peers () =
  let user () = Option.value (Sys.getenv_opt "USER") ~default:"root" in
  List.filter_map (function
      | [ name; host ] -> Some { name; host; ssh_port = 22; user = user () }
      | [ name; host; p ] when int_of_string_opt p <> None ->
        Some { name; host; ssh_port = int_of_string p; user = user () }
      | [ name; host; p; u ] when int_of_string_opt p <> None ->
        Some { name; host; ssh_port = int_of_string p; user = u }
      | l -> warn (peers_file ^ ": not understood: " ^ String.concat " " l); None)
    (lines peers_file)

(* ---------------------------------------------------------------- the link

   One connection per pair of machines carries frames: a length (4
   bytes, big-endian, of what follows), a kind (1 byte), a channel (4
   bytes), the payload. The importing side numbers the channels. *)

let k_hello = 0      (* the version: each side's first frame *)
let k_open = 1       (* a channel to a service: its name *)
let k_msg = 2        (* a message on a channel, either way *)
let k_close = 3      (* a channel freed, either way *)
let k_refused = 4    (* exporter: the channel's service cannot be called: why *)
let k_list = 5       (* importer: what do you export? *)
let k_listed = 6     (* exporter: the answer, as [listing] *)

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
}

let send_frame l kind chan payload =
  let f = String.concat "" [ u32 (5 + String.length payload);
                             String.make 1 (Char.chr kind); u32 chan; payload ] in
  locked l.wlock (fun () -> l.write f)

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

type exported = {
  mutable ch : int;                    (* our channel to the service: -1 until
                                          the first request that passes *)
  service : string;
  rules : Ipc.description option;      (* read-only: what may pass *)
  mutable drop : bool;                 (* the next message: refused pixels *)
  mutable closed : bool;
}

(* why a request may not pass, or None *)
let refusal e msg =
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

let open_export service =
  match List.assoc_opt service (exports ()) with
  | None -> Error ("not_found: " ^ service ^ " is not exported")
  | Some mode ->
    match
      let rules = if mode = Read_only then Some (description service) else None in
      ignore (Mynos.lookup service);
      rules
    with
    | rules -> Ok { ch = -1; service; rules; drop = false; closed = false }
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

(* the services' replies to the link, until the channel ends *)
let pump l chans lock id e =
  let rec go () =
    match Mynos.recv e.ch with
    | m -> send_frame l k_msg id m; go ()
    | exception _ -> () in
  (try go () with _ -> ());
  let ours = locked lock (fun () ->
      let was = e.closed in
      e.closed <- true;
      Hashtbl.remove chans id;
      not was) in
  if ours then begin
    opened (-1);
    (try send_frame l k_close id "" with _ -> ());
    (try Mynos.free_channel e.ch with Mynos.Error _ -> ())
  end

(* a link from another machine (through sshd): its frames until it ends *)
let serve_link (io : Ssh_transport.io) =
  let l = { peer = "a link"; write = io.write; wlock = Mutex.create (); shut = io.close } in
  let chans = Hashtbl.create 16 and lock = Mutex.create () in
  let find id = locked lock (fun () -> Hashtbl.find_opt chans id) in
  let handle kind id payload =
    if kind = k_hello then begin
      if payload <> version then failwith ("another version: " ^ payload)
    end else if kind = k_open then begin
      match open_export payload with
      | Error why -> log why; send_frame l k_refused id why
      | Ok e ->
        log ("open " ^ payload);
        opened 1; touch ();
        locked lock (fun () -> Hashtbl.replace chans id e)
    end else if kind = k_msg then begin
      match find id with
      | None -> ()
      | Some e when e.drop -> e.drop <- false
      | Some e ->
        touch ();
        match refusal e payload with
        | None ->
          (* the service's channel made at the first request that passes
             (a service connected and left without a word may complain) *)
          if e.ch < 0 then begin
            match Mynos.connect (Mynos.lookup e.service) with
            | ch -> e.ch <- ch; ignore (Thread.create (fun () -> pump l chans lock id e) ())
            | exception ex ->
              send_frame l k_msg id (error_reply ("not_found: " ^ e.service ^ ": " ^ message ex))
          end;
          if e.ch >= 0 then (try Mynos.send e.ch payload with Mynos.Error _ -> ())
        | Some why ->
          log (e.service ^ ": refused: " ^ why);
          (* attach and resize are followed by the pixels: dropped *)
          if String.length why > 8 && String.sub why 0 8 = "invalid:"
             && (try let r = Wire.reader payload in
                   Wire.read r Wire.string = "display/1"
                 with _ -> false) then e.drop <- true;
          send_frame l k_msg id (error_reply why)
    end else if kind = k_close then begin
      match locked lock (fun () ->
          match Hashtbl.find_opt chans id with
          | Some e when not e.closed -> e.closed <- true; Hashtbl.remove chans id; Some e
          | _ -> None) with
      | Some e ->
        opened (-1);
        if e.ch >= 0 then (try Mynos.free_channel e.ch with Mynos.Error _ -> ())
      | None -> ()
    end else if kind = k_list then
      send_frame l k_listed id
        (Wire.to_string listing
           (List.map (fun (s, m) -> s, mode_name m, summary s) (exports ())))
  in
  let feed = frames handle in
  (try
     send_frame l k_hello 0 version;
     let rec go () = match io.read () with "" -> () | d -> feed d; go () in
     go ()
   with e -> log ("link: " ^ message e));
  io.close ();
  let left = locked lock (fun () ->
      let l = Hashtbl.fold (fun _ e acc -> e :: acc) chans [] in
      List.iter (fun e -> e.closed <- true) l;
      Hashtbl.reset chans; l) in
  opened (- List.length left);
  List.iter (fun e -> if e.ch >= 0 then try Mynos.free_channel e.ch with Mynos.Error _ -> ()) left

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

type client = {
  pc : int;                            (* the local program's channel *)
  mutable opened : bool;
  mutable refused : string option;     (* every later request: this error *)
  mutable closed : bool;
  mutable waiting : int;               (* requests sent, replies not yet back *)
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
  List.iter (fun cl -> try Mynos.send cl.pc (error_reply why) with Mynos.Error _ -> ()) waiting;
  c.link.shut ()

let handle_import machine c kind id payload =
  if kind = k_hello then begin
    if payload <> version then failwith ("another version: " ^ payload)
  end else if kind = k_msg then begin
    match locked lock (fun () ->
        match Hashtbl.find_opt c.clients id with
        | Some cl when not cl.closed -> cl.waiting <- max 0 (cl.waiting - 1); Some cl
        | _ -> None) with
    | Some cl -> (try Mynos.send cl.pc payload with Mynos.Error _ -> ())
    | None -> ()
  end else if kind = k_close then begin
    match locked lock (fun () ->
        match Hashtbl.find_opt c.clients id with
        | Some cl when not cl.closed -> cl.closed <- true; Hashtbl.remove c.clients id; Some cl
        | _ -> None) with
    | Some cl -> (try Mynos.free_channel cl.pc with Mynos.Error _ -> ())
    | None -> ()
  end else if kind = k_refused then begin
    let why = machine ^ ": " ^ payload in
    match locked lock (fun () ->
        match Hashtbl.find_opt c.clients id with
        | Some cl ->
          cl.refused <- Some why;
          let w = cl.waiting in cl.waiting <- 0; if w > 0 then Some cl else None
        | None -> None) with
    | Some cl -> (try Mynos.send cl.pc (error_reply why) with Mynos.Error _ -> ())
    | None -> ()
  end else if kind = k_listed then
    locked lock (fun () ->
        match Hashtbl.find_opt c.lists id with
        | Some r -> r := Some payload
        | None -> ())

(* the SSH connection to a machine, and the channel to its ipcd *)
let connect_machine machine =
  let p = match List.find_opt (fun p -> p.name = machine) (peers ()) with
    | Some p -> p
    | None -> failwith (Printf.sprintf "%s is not in %s" machine peers_file) in
  let keys = if Sys.file_exists id_file then
      (match Ssh_keys.of_file (Net_io.read_file id_file) with Ok k -> [ k ] | Error _ -> [])
    else [] in
  if keys = [] then failwith ("no key: make one with ssh-keygen (" ^ id_file ^ ")");
  let unknown = ref false in
  let sock = Net_io.connect p.host p.ssh_port in
  let io = Net_io.io sock in
  let check pub =
    List.mem pub (Ssh_keys.known known_file p.host p.ssh_port) || (unknown := true; false) in
  match
    let tr = Ssh_transport.create ~check_host:check Ssh_transport.Client io in
    Ssh_client.authenticate tr ~user:p.user
      { keys; password = (fun () -> None); banner = ignore };
    Ssh_client.open_forward tr ~host:"127.0.0.1" ~port:default_port
  with
  | s -> s, io
  | exception e ->
    io.close ();
    if !unknown then
      failwith (Printf.sprintf "%s's key is not known: ssh to %s once first" machine p.host)
    else raise e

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
          let link = {
            peer = machine;
            write = (fun d -> if not (Ssh_client.send_input s d) then
                        raise (Ssh_transport.Disconnected "the channel closed"));
            wlock = Mutex.create ();
            shut = io.close } in
          let c = { link; clients = Hashtbl.create 16; lists = Hashtbl.create 2; up = true } in
          send_frame link k_hello 0 version;
          let feed = frames (handle_import machine c) in
          ignore (Thread.create (fun () ->
              let why = match Ssh_client.run s ~output:feed ~errors:ignore with
                | _ -> "the connection ended"
                | exception e -> message e in
              down machine c (machine ^ ": " ^ why)) ());
          locked lock (fun () -> Hashtbl.replace conns machine c);
          log ("connected to " ^ machine);
          c)

(* one program's channel to a proxy name *)
let serve_client machine service pc =
  let id = fresh () in
  let cl = { pc; opened = false; refused = None; closed = false; waiting = 0 } in
  let conn = ref None in
  let fail why = try Mynos.send pc (error_reply why) with Mynos.Error _ -> () in
  let rec loop () =
    match Mynos.recv pc with
    | exception Mynos.Error _ -> ()                 (* the program freed its end *)
    | msg ->
      (match cl.refused with
       | Some why -> fail why
       | None ->
         match match !conn with Some c -> c | None -> conn_of machine with
         | exception e -> fail (machine ^ ": " ^ message e)
         | c ->
           conn := Some c;
           let sent =
             try
               if not cl.opened then begin
                 locked lock (fun () -> Hashtbl.replace c.clients id cl);
                 cl.opened <- true;
                 send_frame c.link k_open id service
               end;
               locked lock (fun () -> cl.waiting <- cl.waiting + 1);
               send_frame c.link k_msg id msg; None
             with e -> Some (machine ^ ": " ^ message e) in
           match sent with
           | None -> ()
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
  (try Mynos.free_channel pc with Mynos.Error _ -> ())

let imports : (string * (string * string)) list ref = ref []   (* proxy, (machine, service) *)

let proxy_name machine service = machine ^ "/" ^ service

let import machine service =
  let name = proxy_name machine service in
  if String.contains machine '/' || String.contains machine ' ' || machine = "" then
    failwith "invalid: a machine's name has no / or spaces";
  if not (List.exists (fun p -> p.name = machine) (peers ())) then
    failwith (Printf.sprintf "not_found: %s is not in %s" machine peers_file);
  if List.mem_assoc name (locked lock (fun () -> !imports)) then name
  else begin
    let port = try Mynos.register name
      with Mynos.Error _ -> failwith ("exists: the name " ^ name ^ " is taken") in
    locked lock (fun () -> imports := (name, (machine, service)) :: !imports);
    ignore (Thread.create (fun () ->
        while true do
          match Mynos.listen port with
          | pc -> ignore (Thread.create (fun () -> serve_client machine service pc) ())
          | exception e -> warn (name ^ ": " ^ message e); Thread.delay 1.0
        done) ());
    log ("imported " ^ name);
    name
  end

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
  | Peers : (string * string * int * bool) list request
  | Exports : (string * string) list request
  | Import : string * string -> string request
  | List : string -> (string * string * string) list request
  | Imports : (string * string * string) list request

module Protocol = struct
  let id = "ipc/1"
  let summary =
    "The bridge between machines (ipcd): the other machines, what this one \
     exports, the proxy names of another's services (MACHINE/SERVICE)."
  let peers_r = Wire.(list (pair (pair (field "name" string) (field "host" string))
                              (pair (field "port" int) (field "connected" bool))))
  let exports_r = Wire.(list (pair (field "service" string) (field "mode" string)))
  let import_a = Wire.(pair (field "machine" string) (field "service" string))
  let list_r = Wire.(list (triple (field "service" string) (field "mode" string)
                             (field "summary" string)))
  let imports_r = Wire.(list (triple (field "name" string) (field "machine" string)
                                (field "service" string)))
  let requests = Ipc.[
      request ~safe:true 0 "peers" "The machines of /disk/ipc/peers: name, address, \
                                    SSH port, whether connected now." Wire.unit peers_r;
      request ~safe:true 1 "exports" "What this machine exports (/disk/ipc/exports): \
                                      service and mode (full, read-only)." Wire.unit exports_r;
      request 2 "import" "Register the proxy name MACHINE/SERVICE here for a service \
                          of another machine: its name." import_a Wire.string;
      request ~safe:true 3 "list" "What another machine exports: service, mode, summary."
        Wire.(field "machine" string) list_r;
      request ~safe:true 4 "imports" "The proxy names registered here." Wire.unit imports_r ]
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

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Peers
    | 1 -> Request Exports
    | 2 -> let m, s = Wire.read r import_a in Request (Import (m, s))
    | 3 -> Request (List (Wire.read r Wire.string))
    | 4 -> Request Imports
    | n -> raise (Wire.Error (Printf.sprintf "ipc: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Peers -> peers_c
    | Exports -> exports_r
    | Import _ -> Wire.string
    | List _ -> list_r
    | Imports -> imports_r
end

module I = Ipc.Make (Protocol)

let handle : I.handler = { handle = fun (type a) _caller (r : a request) : a ->
    match r with
    | Peers ->
      List.map (fun p ->
          p.name, p.host, p.ssh_port,
          locked lock (fun () -> Hashtbl.mem conns p.name)) (peers ())
    | Exports -> List.map (fun (s, m) -> s, mode_name m) (exports ())
    | Import (m, s) -> import m s
    | List m -> list m
    | Imports ->
      List.rev_map (fun (n, (m, s)) -> n, m, s) (locked lock (fun () -> !imports)) }

let main args =
  let port = ref default_port in
  let rec opts = function
    | [] -> ()
    | "-p" :: p :: rest -> (match int_of_string_opt p with
        | Some n -> port := n; opts rest
        | None -> prerr_endline "ipcd: bad port"; exit 2)
    | "-v" :: rest -> verbose := true; opts rest
    | _ -> prerr_endline "usage: ipcd [-p PORT] [-v]"; exit 2 in
  opts args;
  (match Mynos.lookup "ipc" with
   | _ -> prerr_endline "ipcd: already running (the name ipc is taken)"; exit 1
   | exception Mynos.Error _ -> ());
  ignore (Thread.create indicator ());
  ignore (Thread.create (fun () ->
      try listen !port
      with e -> warn (Printf.sprintf "port %d: %s" !port (message e))) ());
  (* the imports kept across restarts: "MACHINE SERVICE" lines *)
  List.iter (function
      | [ m; s ] -> (try ignore (import m s) with e -> warn (message e))
      | l -> warn (imports_file ^ ": not understood: " ^ String.concat " " l))
    (lines imports_file);
  I.serve_sessions ~spawn:(fun f -> ignore (Thread.create f ())) "ipc" handle
