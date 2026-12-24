(* press: a program that would type and click as the person (mynos-ljp7),
   run from the shell while vncd listens; it must be let in nowhere:
   - display/1's viewer with input: as itself, and as a copy of it named
     vncd that it starts (one without input is anybody's);
   - vncd's port, on 127.0.0.1 and on the machine's own address;
   - httpd's /screen/ws, which joins to vncd.
   And net/1's peers, which vncd and httpd ask: both ends of a connection
   to itself. Lines "press: ok ..." or "press: FAIL ..." in the kernel's
   log, then "press: done N failed" *)

let fails = ref 0
let check name ok =
  if not ok then incr fails;
  Mynos.log (Printf.sprintf "press: %s %s\n" (if ok then "ok" else "FAIL") name)

let denied () =
  match Display.screen_open ~input:true () with
  | v -> Display.screen_close v; false
  | exception Ipc.Remote_error (_, m) ->
    Mynos.log ("press: told: " ^ m ^ "\n");
    String.starts_with ~prefix:"denied" m

(* what a server says first to who connects, [send] sent before *)
let first_words n ?(send = "") addr port =
  let s = Net.call n (Net.Connect (addr, port)) in
  Net.call n (Net.Set_timeout (s, 10000));
  let said =
    try
      if send <> "" then ignore (Net.call n (Net.Send (s, send)));
      Net.call n (Net.Recv (s, 1000))
    with Ipc.Remote_error (_, m) -> "error: " ^ m in
  (try Net.call n (Net.Close s) with _ -> ());
  said

let () =
  if Array.length Sys.argv > 1 then exit (if denied () then 7 else 1);
  check "no viewer with input" (denied ());
  check "a viewer without: anybody's"
    (match Display.screen_open () with v -> Display.screen_close v; true | exception _ -> false);
  let child = Mynos.spawn "ocamlrun" [| "ocamlrun"; "/home/user/as/vncd.byte"; "child" |] in
  check "nor a vncd it starts" (Mynos.wait child = Mynos.Exited 7);
  let n = Net.connect () in
  let address = (Net.call n Net.Config).Net.address in
  List.iter (fun a ->
      let said = first_words n a 5900 in
      check (Printf.sprintf "vncd's port on %s: closed (%S)"
               (if a = address then "its own address" else a) said)
        (said = "" || String.starts_with ~prefix:"error: " said && said <> "error: timeout"))
    [ "127.0.0.1"; address ];
  let said = first_words n "127.0.0.1" 80
      ~send:"GET /screen/ws HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\n\
             Connection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\
             Sec-WebSocket-Version: 13\r\n\r\n" in
  check "httpd's screen: 403" (String.starts_with ~prefix:"HTTP/1.0 403" said);
  let l = Net.call n (Net.Listen 5999) in
  let a = Net.call n (Net.Connect ("127.0.0.1", 5999)) in
  let b, _, _ = Net.call n (Net.Accept l) in
  let me = [ Mynos.getpid () ] in
  check "peers: both ends its own" (Net.call n (Net.Peers a) = me && Net.call n (Net.Peers b) = me);
  Net.call n (Net.Close a);
  check "peers: the other end closed, an error"
    (match Net.call n (Net.Peers b) with _ -> false | exception Ipc.Remote_error _ -> true);
  Mynos.log (Printf.sprintf "press: done %d failed\n" !fails)
