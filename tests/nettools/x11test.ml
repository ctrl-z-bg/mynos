(* ssh -X's cookies (packages/nettools/ssh_x11.ml): a program's first
   message with the made-up cookie goes on with the X server's own, any
   other is refused; DISPLAY's number; .Xauthority. On the host
   (run.sh), with a Net_io of the test's (net_io_host.ml). *)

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
  Sys.remove f;
  Printf.printf "x11: %d failed\n" !failed;
  exit (min 1 !failed)
