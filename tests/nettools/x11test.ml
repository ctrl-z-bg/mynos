(* ssh -X's cookies (packages/nettools/ssh_x11.ml): a program's first
   message with the made-up cookie goes on with the X server's own, any
   other is refused; DISPLAY's number; .Xauthority; then our client and
   our server (sshd_x11.ml), an X server of the test's behind the first,
   programs of the test's in the second's session. On the host (run.sh),
   with a Net_io of the test's (net_io_host.ml). *)

let failed = ref 0
let check what ok =
  if not ok then incr failed;
  Printf.printf "x11: %s %s\n" (if ok then "ok  " else "FAIL") what

let hello ?(name = Ssh_x11.proto) ~big cookie rest =
  let b = Bytes.make 12 '\000' in
  let set = if big then Bytes.set_uint16_be else Bytes.set_uint16_le in
  Bytes.set b 0 (if big then 'B' else 'l');
  set b 2 11; set b 6 (String.length name); set b 8 (String.length cookie);
  let pad s = s ^ String.make ((4 - String.length s land 3) land 3) '\000' in
  Bytes.to_string b ^ pad name ^ pad cookie ^ rest

(* a read of [n] bytes, fewer at the end *)
let read_n fd n =
  let b = Bytes.create n in
  let rec go o = if o < n then match Unix.read fd b o (n - o) with 0 -> o | k -> go (o + k) | exception _ -> o else o in
  Bytes.sub_string b 0 (go 0)

let connect path =
  let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Unix.connect fd (Unix.ADDR_UNIX path); fd

let forwarding () =
  let io fd = {
    Ssh_transport.read = (fun () -> read_n fd 1);
    write = (fun s -> Ssh_x11.write_all fd s);
    close = (fun () -> try Unix.shutdown fd Unix.SHUTDOWN_ALL with _ -> ()) } in
  let key = Ssh_keys.generate ~comment:"test" in
  let theirs = "FEDCBA9876543210" and big = String.init 300_000 (fun i -> Char.chr (i * 7 land 255)) in
  (* the X server: takes a hello with its true cookie, then gives back
     what it gets *)
  let path = Filename.temp_file "xsrv" "" in
  Sys.remove path;
  let l = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Unix.bind l (Unix.ADDR_UNIX path); Unix.listen l 5;
  let true_cookie = ref 0 in
  ignore (Thread.create (fun () ->
      while true do
        let fd, _ = Unix.accept l in
        ignore (Thread.create (fun () ->
            let h = hello ~big:false theirs "" in
            if read_n fd (String.length h) = h then incr true_cookie;
            let b = Bytes.create 5000 in
            let rec go () = match Unix.read fd b 0 5000 with
              | 0 -> () | n -> Ssh_x11.write_all fd (Bytes.sub_string b 0 n); go () in
            (try go () with _ -> ());
            Unix.close fd) ())
      done) ());
  let env = ref [] and warned = ref [] in
  let echoed fd s =
    let w = Thread.create (fun () -> Ssh_x11.write_all fd s) () in
    let r = read_n fd (String.length s) in
    Thread.join w; r = s in
  let late = ref None and late_ok = ref false in
  let program ~exited () =
    let n = Option.get (Ssh_x11.number (List.assoc "DISPLAY" !env)) in
    let sock = Ssh_x11.socket_of n in
    let _, cookie = Ssh_x11.cookie_of_file (List.assoc "XAUTHORITY" !env) n in
    let a = connect sock and b = connect sock in
    Ssh_x11.write_all a (hello ~big:false cookie "");
    Ssh_x11.write_all b (hello ~big:false cookie "");
    check "forwarding: two programs at once, 300 KB there and back"
      (let r = ref false in
       let t = Thread.create (fun () -> r := echoed b big) () in
       let x = echoed a big in Thread.join t; x && !r);
    Unix.close a;
    let bad = connect sock in
    Ssh_x11.write_all bad (hello ~big:false "0123456789abcdef" "");
    check "forwarding: a wrong cookie: closed" (read_n bad 1 = "");
    Unix.close bad;
    (* b stays open after the session *)
    late := Some (Thread.create (fun () ->
        Thread.delay 0.5; late_ok := echoed b "still here"; Unix.close b) ());
    exited 0 in
  let backend = {
    Ssh_server.password = (fun ~user:_ pw -> pw = "x"); key = (fun ~user:_ _ -> false);
    failed = ignore; log = (fun m -> Printf.printf "     server: %s\n%!" m);
    forward = (fun ~user:_ ~host:_ ~port:_ -> Error (1, "no"));
    listen = (fun ~user:_ path ~opened ->
        try Ok (Sshd_x11.local_socket path ~opened) with Failure m -> Error m | Unix.Unix_error _ -> Error "no");
    subsystem = (fun ~user:_ _ ~output:_ ~exited:_ -> None);
    x11 = (fun ~user:_ ~proto ~cookie ~single ~opened ->
        try Ok (Sshd_x11.start ~proto ~cookie ~single ~opened) with Failure m -> Error m);
    start = (fun ~user:_ ~env:e ~pty:_ ~command:_ ~output:_ ~errors:_ ~exited ->
        env := e;
        ignore (Thread.create (program ~exited) ());
        { input = ignore; input_eof = ignore; resize = (fun _ _ -> ()); stop = ignore }) } in
  let a, b = Unix.socketpair Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  let server = Thread.create (fun () ->
      try Ssh_server.serve (Ssh_transport.create ~host_seed:key.seed Ssh_transport.Server (io b)) backend
      with _ -> ()) () in
  let tr = Ssh_transport.create ~check_host:(fun _ -> true) Ssh_transport.Client (io a) in
  Ssh_client.authenticate tr ~user:"u" { keys = []; password = (fun () -> Some "x"); banner = ignore };
  let t = { Ssh_x11.cookie = Ssh_wire.random 16; warn = (fun m -> warned := m :: !warned); m = Mutex.create ();
            server = Some (path, (Ssh_x11.proto, theirs)); life = None } in
  let refused = ref false in
  let s = Ssh_client.open_session tr ~x11:(Ssh_x11.request t, fun () -> refused := true)
      ~pty:None ~command:(Some "x") in
  let code = Ssh_client.run s ~accept:(function "x11" -> Some (Ssh_x11.channel t) | _ -> None)
      ~output:ignore ~errors:ignore in
  Option.iter Thread.join !late;
  check "forwarding: asked and granted" (not !refused && code = 0);
  check "forwarding: the X server saw its own cookie, twice" (!true_cookie = 2);
  check "forwarding: a program open after the session goes on" !late_ok;
  check "forwarding: the refusal said" (List.length !warned = 1);
  Ssh_transport.shutdown tr;
  Thread.join server;
  Thread.delay 0.2;
  let n = Option.get (Ssh_x11.number (List.assoc "DISPLAY" !env)) in
  check "forwarding: no socket and no cookie left"
    (not (Sys.file_exists (Ssh_x11.socket_of n)) && not (Sys.file_exists (List.assoc "XAUTHORITY" !env)));
  Sys.remove path

(* two programs drawing at once: each request that draws has, just before
   it, its own colours (a connection that goes to a file) *)
let two_at_once () =
  let f = Filename.temp_file "xreq" "" in
  let fd = Unix.openfile f [ Unix.O_RDWR; Unix.O_TRUNC ] 0o600 in
  let t = { Xclient.fd; m = Mutex.create (); seq = 0; free_id = 1; id_step = 1; root = 1; width = 1; height = 1;
            max = 65536; swap = false; bitmap_pad = 32; bitmap_msb = false; first_key = 8; last_key = 9; keys = [||];
            xkb_event = 0; atoms = Hashtbl.create 1; gc = 2; paint = 3; painting = Mutex.create (); cursors = [||];
            buffered = ""; asked = Hashtbl.create 1; mail = 0; gone = false } in
  (* window 100 is of colour 1 and 100's text of 1 and 3; 200's of 2 and 4 *)
  let picture c = String.concat "" (List.init 1024 (fun i ->
      Xclient.b32 (if i < 512 || i land 1 = 0 then c else c + 2))) in
  let draw win c = Thread.create (fun () ->
      for _ = 1 to 400 do Xclient.put t win (0, 0) (32, 32) (picture c); Thread.yield () done) () in
  List.iter Thread.join [ draw 100 1; draw 200 2 ];
  Unix.close fd;
  let s = In_channel.with_open_bin f In_channel.input_all in
  Sys.remove f;
  let n = ref 0 and wrong = ref 0 and colour = ref 0 in
  let rec go i = if i < String.length s then begin
      let op = Char.code s.[i] and len = 4 * String.get_uint16_le s (i + 2) in
      if op = 56 then colour := Xclient.u32 s (i + len - 4)
      else begin incr n; if !colour land 1 <> (Xclient.u32 s (i + 4) / 100) land 1 then incr wrong end;
      go (i + len) end in
  go 0;
  check (Printf.sprintf "pictures: two programs at once, %d drawings each in its colours" !n) (!n >= 1600 && !wrong = 0)

(* ssh -R PATH:PATH: a socket's place, its end *)
let sockets () =
  let dir = Filename.temp_file "rsock" "" in
  Sys.remove dir; Unix.mkdir dir 0o700;
  let echo (f : Ssh_server.forwarded) = ignore (Thread.create (fun () ->
      let rec go () = match f.read () with "" -> f.close () | d -> f.write d; go () in go ()) ()) in
  let says path = match connect path with
    | exception Unix.Unix_error _ -> false
    | fd -> Ssh_x11.write_all fd "abc"; let r = read_n fd 3 in Unix.close fd; r = "abc" in
  let refused path = match Sshd_x11.local_socket path ~opened:echo with
    | exception _ -> true | s -> s.stop (); false in
  let at = Filename.concat dir "s" in
  let s = Sshd_x11.local_socket at ~opened:echo in
  check "-R: a socket at its place" (s.env = [] && says at);
  check "-R: taken: refused" (refused at && says at);
  s.stop (); Thread.delay 0.2;
  check "-R: ended: no socket left" (not (Sys.file_exists at));
  let left = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Unix.bind left (Unix.ADDR_UNIX at); Unix.close left;
  let s = Sshd_x11.local_socket at ~opened:echo in
  check "-R: one left by who has ended: taken over" (says at);
  s.stop (); Thread.delay 0.2;
  Out_channel.with_open_bin at (fun oc -> output_string oc "mine");
  check "-R: a file there: refused, and kept"
    (refused at && In_channel.with_open_bin at In_channel.input_all = "mine");
  Sys.remove at;
  check "-R: not a whole path: refused" (refused "s");
  let server (s : Ssh_server.x11) =
    let v = List.assoc "PULSE_SERVER" s.env in String.sub v 5 (String.length v - 5) in
  let a = Sshd_x11.local_socket "/tmp/pulse" ~opened:echo and b = Sshd_x11.local_socket "/tmp/pulse" ~opened:echo in
  check "-R: the sound's, two at once, each its own"
    (server a <> server b && says (server a) && says (server b));
  a.stop (); b.stop ();
  Unix.rmdir dir

(* dead keys (mynos-lib/ocaml/keysym.ml) *)
let accents () =
  let typed l =
    let held = ref 0 in
    String.concat "" (List.map (fun k -> match snd (Keysym.press { shift = false; ctrl = false; alt = false } k) with
        | Some (t, _) -> t | None -> "") (List.concat_map (Keysym.accented held) l)) in
  let grave = 0xFE50 and acute = 0xFE51 and circ = 0xFE52 and caron = 0xFE5A in
  let e = Char.code 'e' and shift = 0xFFE1 in
  List.iter (fun (what, keys, want) -> check ("dead keys: " ^ what) (typed keys = want)) [
    "a letter with it", [ grave; e; e ], "èe";
    "with Shift between", [ circ; shift; Char.code 'E' ], "Ê";
    "beyond Latin-1", [ caron; Char.code 's' ], "š";
    "a space: the accent", [ circ; 0x20; e ], "^e";
    "twice: the accent", [ acute; acute; e ], "´e";
    "no such letter: both", [ acute; Char.code 'q' ], "´q";
    "another accent", [ grave; acute; e ], "`é";
    "BackSpace takes it back", [ grave; 0xFF08; e ], "e" ]

(* xbridge's pictures (xclient.ml): the pieces, drawn as an X server
   would, are the picture *)
let pictures () =
  let bytes_of = function
    | Xclient.Fill _ -> 40 | Bits (_, _, (_, _, w, h)) -> 40 + (w + 31) / 32 * 4 * h
    | Pixels (_, _, w, h) -> 24 + 4 * w * h in
  let redrawn (w, h) pixels ~msb =
    let out = Bytes.make (4 * w * h) '\255' in
    let set x y c = Bytes.set_int32_le out (4 * (y * w + x)) (Int32.of_int c) in
    let all = Xclient.pieces (w, h) pixels in
    List.iter (fun p -> match p with
        | Xclient.Fill (c, (x, y, pw, ph)) ->
          for j = y to y + ph - 1 do for i = x to x + pw - 1 do set i j c done done
        | Bits (a, b, ((x, y, pw, ph) as r)) ->
          let m = Xclient.bitmap (w, h) pixels b r ~unit:32 ~msb in
          for j = 0 to ph - 1 do for i = 0 to pw - 1 do
              let byte = Char.code m.[j * ((pw + 31) / 32 * 4) + i / 8] in
              set (x + i) (y + j) (if byte land (if msb then 0x80 lsr (i land 7) else 1 lsl (i land 7)) <> 0 then b else a)
            done done
        | Pixels (x, y, pw, ph) ->
          for j = y to y + ph - 1 do Bytes.blit_string pixels (4 * (j * w + x)) out (4 * (j * w + x)) (4 * pw) done) all;
    Bytes.to_string out, List.fold_left (fun n p -> n + bytes_of p) 0 all in
  let picture (w, h) f =
    let b = Bytes.create (4 * w * h) in
    for y = 0 to h - 1 do for x = 0 to w - 1 do Bytes.set_int32_le b (4 * (y * w + x)) (Int32.of_int (f x y)) done done;
    Bytes.to_string b in
  Random.init 7;
  let ok = ref true in
  for _ = 1 to 300 do
    let w = 1 + Random.int 100 and h = 1 + Random.int 60 in
    (* areas of few colours, some of many *)
    let areas = Array.init 20 (fun _ -> 1 + Random.int 4, Random.int 3) in
    let f x y = let n, c = areas.((x / 23 + 7 * (y / 17)) mod 20) in
      if n = 4 then Random.int 0x1000000 else 0x102030 * (c + Random.int n) in
    let p = picture (w, h) f in
    if fst (redrawn (w, h) p ~msb:(Random.bool ())) <> p then ok := false
  done;
  check "pictures: 300 of them redrawn from their pieces" !ok;
  let text = picture (640, 400) (fun x y -> if y mod 16 < 12 && x < 300 && (x * 7 + y * 3) mod 5 = 0 then 0xE0E0E0 else 0x101418) in
  let same, n = redrawn (640, 400) text ~msb:false in
  check (Printf.sprintf "pictures: a window of text, %d KB of 1000" (n / 1024)) (same = text && n < 50_000)

let () =
  let ours = "0123456789abcdef" and theirs = "FEDCBA9876543210" in
  let t = { Ssh_x11.cookie = ours; warn = ignore; m = Mutex.create (); server = None; life = None } in
  let real = Ssh_x11.proto, theirs in
  List.iter (fun big ->
      let m = hello ~big ours "more" in
      let e = if big then "big-endian: " else "little-endian: " in
      check (e ^ "the true cookie in the made-up one's place") (Ssh_x11.first t real m = `Go (hello ~big theirs "more"));
      check (e ^ "in pieces: waits for the rest")
        (List.for_all (fun n -> Ssh_x11.first t real (String.sub m 0 n) = `Wait) [ 0; 1; 11; 12; 30; 47 ]);
      check (e ^ "another cookie: refused") (Ssh_x11.first t real (hello ~big theirs "") = `Bad);
      check (e ^ "none: refused") (Ssh_x11.first t real (hello ~name:"" ~big "" "") = `Bad);
      check (e ^ "an X server without cookies") (Ssh_x11.first t ("", "") m = `Go (hello ~name:"" ~big "" "more")))
    [ true; false ];
  check "not X: refused" (Ssh_x11.first t real "GET / HTTP/1.1\r\n" = `Bad);
  check "DISPLAY: this machine's only"
    (List.map Ssh_x11.number [ ":0"; ":12.0"; "unix:3"; "host:0"; ":"; ":x"; "0" ]
     = [ Some "0"; Some "12"; Some "3"; None; None; None; None ]);
  let f = Filename.temp_file "xauth" "" in
  Ssh_x11.write_cookie f "" theirs;
  check ".Xauthority: any display's" (Ssh_x11.cookie_of_file f "5" = real);
  Ssh_x11.write_cookie f "7" theirs;
  check ".Xauthority: another display's is not ours"
    (Ssh_x11.cookie_of_file f "7" = real && Ssh_x11.cookie_of_file f "5" = ("", ""));
  Out_channel.with_open_bin f (fun oc -> output_string oc "\001\000\000\t");
  check ".Xauthority: cut short" (Ssh_x11.cookie_of_file f "5" = ("", ""));
  Out_channel.with_open_bin f (fun oc -> output_string oc "# x\nPort 22\nx11forwarding\tyes\nX11Forwarding no\n");
  check "sshd_config: X11Forwarding yes, the first line that says it" (Sshd_x11.allowed ~file:f ());
  Out_channel.with_open_bin f (fun oc -> output_string oc "#X11Forwarding yes\n");
  check "sshd_config: a comment is not it" (not (Sshd_x11.allowed ~file:f ()));
  Sys.remove f;
  check "sshd_config: none, no" (not (Sshd_x11.allowed ~file:f ()));
  forwarding ();
  sockets ();
  accents ();
  two_at_once ();
  pictures ();
  Printf.printf "x11: %d failed\n" !failed;
  exit (min 1 !failed)
