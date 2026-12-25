(* ssh -X (mynos-1vvg.3, doc/decisions/xserver.md, 5): the far machine's X
   programs on this screen. The server there makes a display of its own
   and opens an "x11" channel for each program that connects to it; here
   each channel goes to an X server.

   Which one: DISPLAY's, if it is set; else one of this connection's own
   (Xmynos, the package xserver), started at the first program and ended
   with ssh: so the programs of a far machine see their own windows and
   keys, not those of another's.

   Cookies: the far machine is given a made-up one. A connection that does
   not begin with it is refused; one that does goes on with the X server's
   true cookie, which the far machine never sees. *)

let xmynos = "/usr/local/pkg/xserver/bin/Xmynos"
let proto = "MIT-MAGIC-COOKIE-1"

type t = {
  cookie : string;                       (* the made-up one: 16 bytes *)
  warn : string -> unit;
  m : Mutex.t;                           (* for [server]: started once *)
  mutable server : (string * (string * string)) option;
      (* the X server's socket, its cookie's kind and bytes ("": none) *)
  mutable life : Unix.file_descr option; (* our server ends when it closes *)
}

let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s)))

(* what is asked of the far server with x11-req *)
let request t = proto, hex t.cookie

let socket_of n = "/tmp/.X11-unix/X" ^ n

(* ":1.0" or "unix:1": the display's number *)
let number display =
  match String.rindex_opt display ':' with
  | Some i when List.mem (String.sub display 0 i) [ ""; "unix" ] ->
    let s = String.sub display (i + 1) (String.length display - i - 1) in
    let n = match String.index_opt s '.' with Some j -> String.sub s 0 j | None -> s in
    if n <> "" && String.for_all (fun c -> c >= '0' && c <= '9') n then Some n else None
  | _ -> None

(* .Xauthority: records of a family (2 bytes), then address, display
   number, protocol and data, each with its length (2 bytes) before *)
let cookie_of_file file n =
  match In_channel.with_open_bin file In_channel.input_all with
  | exception Sys_error _ -> "", ""
  | s ->
    let field i =
      let len = String.get_uint16_be s i in
      String.sub s (i + 2) len, i + 2 + len in
    let rec go i =
      if i + 2 > String.length s then "", ""
      else
        let _, i = field (i + 2) in
        let num, i = field i in
        let name, i = field i in
        let data, i = field i in
        if (num = n || num = "") && name = proto then name, data else go i in
    (try go 0 with Invalid_argument _ -> "", "")

let write_cookie file n data =
  let field s = let b = Bytes.create 2 in Bytes.set_uint16_be b 0 (String.length s); Bytes.to_string b ^ s in
  Net_io.write_file file ("\xff\xff" ^ field "" ^ field n ^ field proto ^ field data)

(* None, and said why, if no X server can be had *)
let create ~warn =
  let t server = Some { cookie = Ssh_wire.random 16; warn; m = Mutex.create (); server; life = None } in
  match Sys.getenv_opt "DISPLAY" with
  | Some d when d <> "" ->
    (match number d with
     | Some n ->
       let file = match Sys.getenv_opt "XAUTHORITY" with
         | Some f -> f
         | None -> Filename.concat (Option.value (Sys.getenv_opt "HOME") ~default:"/home/user") ".Xauthority" in
       t (Some (socket_of n, cookie_of_file file n))
     | None -> warn ("DISPLAY is " ^ d ^ ", not one of this machine (:0): no X programs"); None)
  | _ ->
    if Sys.file_exists xmynos then t None
    else (warn "no X server (pkg install xserver): no X programs"; None)

(* our own X server: it finds a free number and says it on its output
   once it can be connected to *)
let start t =
  let cookie = Ssh_wire.random 16 in
  let file = Printf.sprintf "/tmp/.ssh-x11-%d-%s" (Unix.getpid ()) (hex (Ssh_wire.random 4)) in
  write_cookie file "" cookie;
  (* (the server looks at it again for each program) *)
  at_exit (fun () -> try Sys.remove file with Sys_error _ -> ());
  let in_r, in_w = Unix.pipe ~cloexec:true () in
  let out_r, out_w = Unix.pipe ~cloexec:true () in
  let null = Unix.openfile "/dev/null" [ Unix.O_WRONLY ] 0 in
  let pid = Unix.create_process xmynos
      [| "Xmynos"; "-displayfd"; "1"; "-auth"; file; "-nolisten"; "tcp"; "-lifeline" |] in_r out_w null in
  List.iter Unix.close [ in_r; out_w; null ];
  t.life <- Some in_w;
  ignore (Thread.create (fun () -> try ignore (Unix.waitpid [] pid) with Unix.Unix_error _ -> ()) ());
  let ic = Unix.in_channel_of_descr out_r in
  let n = try String.trim (input_line ic) with End_of_file | Sys_error _ -> "" in
  close_in_noerr ic;
  if n = "" then failwith "the X server did not start (is the graphical session on?)";
  socket_of n, (proto, cookie)

let server t =
  Mutex.lock t.m;
  Fun.protect ~finally:(fun () -> Mutex.unlock t.m) (fun () ->
      match t.server with
      | Some s -> s
      | None -> let s = start t in t.server <- Some s; s)

(* the end of ssh: our server's too *)
let stop t =
  Option.iter (fun fd -> try Unix.close fd with Unix.Unix_error _ -> ()) t.life;
  t.life <- None

(* a connection's first message, once it is all in [s]: byte order, 0,
   version (4), the lengths of the cookie's kind and bytes, 2 unused; then
   those, each to a multiple of 4. [`Wait], [`Bad], or the message with
   the true cookie in place of ours *)
let first t (name, data) s =
  let pad n = (n + 3) land (lnot 3) in
  let len = String.length s in
  if len < 12 then `Wait
  else
    let get, set = match s.[0] with
      | 'B' -> String.get_uint16_be, Bytes.set_uint16_be
      | _ -> String.get_uint16_le, Bytes.set_uint16_le in
    let n = get s 6 and d = get s 8 in
    let all = 12 + pad n + pad d in
    if (s.[0] <> 'B' && s.[0] <> 'l') || n <> String.length proto || d <> 16 then `Bad
    else if len < all then `Wait
    else if String.sub s 12 n <> proto || not (String.equal (String.sub s (12 + pad n) d) t.cookie) then `Bad
    else begin
      let head = Bytes.of_string (String.sub s 0 12) in
      set head 6 (String.length name);
      set head 8 (String.length data);
      let padded x = x ^ String.make (pad (String.length x) - String.length x) '\000' in
      `Go (Bytes.to_string head ^ padded name ^ padded data ^ String.sub s all (len - all))
    end

let write_all fd s =
  let n = String.length s in
  let rec go o = if o < n then go (o + Unix.write_substring fd s o (n - o)) in
  go 0

(* an x11 channel the far server opened: a thread for each way, since the
   connection's reader (Ssh_client.run) waits for no channel. What a slow
   X server has not taken is at most the channel's window. *)
let channel t (ch : Ssh_chan.t) : Ssh_client.sink =
  let q = Queue.create () and m = Mutex.create () and c = Condition.create () in
  let push x = Mutex.lock m; Queue.push x q; Condition.signal c; Mutex.unlock m in
  let next () =
    Mutex.lock m;
    while Queue.is_empty q do Condition.wait c m done;
    let x = Queue.pop q in
    Mutex.unlock m; x in
  let from_x fd =
    let b = Bytes.create 32768 in
    let rec go () =
      match Unix.read fd b 0 (Bytes.length b) with
      | 0 -> ()
      | n -> if Ssh_chan.send_data ch (Bytes.sub_string b 0 n) then go ()
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> go () in
    (try go () with _ -> ());
    Ssh_chan.send_close ch in
  let rec opening got =
    match next () with
    | None -> ()
    | Some d ->
      Ssh_chan.received ch (String.length d);
      let got = got ^ d in
      let path, cookie = server t in
      (match first t cookie got with
       | `Wait -> opening got
       | `Bad -> failwith "an X program without this connection's cookie: refused"
       | `Go s ->
         let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
         let reader = ref None in
         Fun.protect ~finally:(fun () ->
             (* the X server sees the end, then its own end wakes the reader *)
             (try Unix.shutdown fd Unix.SHUTDOWN_SEND with Unix.Unix_error _ -> ());
             Option.iter Thread.join !reader;
             Unix.close fd)
           (fun () ->
              Unix.connect fd (Unix.ADDR_UNIX path);
              reader := Some (Thread.create from_x fd);
              write_all fd s;
              let rec go () = match next () with
                | None -> ()
                | Some d -> write_all fd d; Ssh_chan.received ch (String.length d); go () in
              go ())) in
  ignore (Thread.create (fun () ->
      (try opening "" with
       | Failure e -> t.warn e
       | Unix.Unix_error (Unix.EPIPE, _, _) -> ()       (* the X server closed it *)
       | Unix.Unix_error (e, _, _) -> t.warn ("the X server: " ^ Unix.error_message e)
       | e -> t.warn ("X: " ^ Net_io.error e));
      Ssh_chan.send_close ch) ());
  { data = (fun d -> push (Some d)); ended = (fun () -> push None) }
