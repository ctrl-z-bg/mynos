(* Network test (mynos-4f6): init.byte starts netd (lwIP and the NE2000
   driver) and talks to it through module Net (typed IPC). tools/run-tests.sh
   runs QEMU with an NE2000 on its user network, a TCP server on the host
   (port 47001: it answers with the line it got, in capitals), a client
   on the host that connects to port 80 here, forwarded from 47080, and
   HTTPS servers (mynos-dhp, tls/): 47443 with a certificate from the test
   authority, which netd trusts (/share/cacert.pem on this RAM disk), 47444 from
   another authority, 47445 for another name. *)

let check what ok =
  Printf.printf "net: %-40s %s\n%!" what (if ok then "ok" else "FAIL");
  ok

module NI = Ipc.Make (Net.Protocol)

let error = function Ipc.Remote_error (_, m) -> m | e -> Printexc.to_string e

let rec recv_all n s acc =
  match Net.call n (Net.Recv (s, 4096)) with
  | "" -> acc
  | data -> recv_all n s (acc ^ data)

let () =
  let ok = ref true in
  let ( &&& ) r b = r := !r && b in
  (* mountd first: /tmp and /home/user are its, from /etc/fstab (mynos-ewyy.1) *)
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  (let rec mounted n = match Mynos.lookup "mount" with
     | _ -> () | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.01; mounted (n - 1)
     | exception Mynos.Error _ -> () in mounted 300);
  ignore (Mynos.spawn ~io:true "netd" [| "netd" |]);
  let n = Net.connect () in
  let c = Net.call n Net.Config in
  Printf.printf "net: %s address %s netmask %s gateway %s dns %s\n%!"
    c.Net.mac c.address c.netmask c.gateway c.dns;
  ok &&& check "an address from DHCP" (c.address = "10.0.2.15" && c.gateway = "10.0.2.2");
  ok &&& check "ping the gateway"
    (match Net.call n (Net.Ping ("10.0.2.2", 2000)) with
     | ms -> Printf.printf "net: round trip %d ms\n" ms; true
     | exception e -> print_endline (error e); false);
  ok &&& check "a ping nobody answers times out"
    (match Net.call n (Net.Ping ("10.0.2.99", 300)) with
     | _ -> false
     | exception Ipc.Remote_error (_, "timeout") -> true);
  (* out: a connection to the host *)
  ok &&& check "TCP to the host and back"
    (match Net.call n (Net.Connect ("10.0.2.2", 47001)) with
     | s ->
       ignore (Net.call n (Net.Send (s, "hello from mynos\n")));
       let answer = recv_all n s "" in
       Net.call n (Net.Close s);
       print_string ("net: the host says: " ^ answer);
       answer = "HELLO FROM MYNOS\n"
     | exception e -> print_endline (error e); false);
  (* a half close (mynos-3fk9): no newline, so the host answers only at
     our end *)
  ok &&& check "Shutdown: the host answers after our end"
    (match Net.call n (Net.Connect ("10.0.2.2", 47001)) with
     | s ->
       ignore (Net.call n (Net.Send (s, "half closed")));
       Net.call n (Net.Shutdown s);
       let answer = recv_all n s "" in
       let refused = match Net.call n (Net.Send (s, "more")) with
         | _ -> false
         | exception Ipc.Remote_error (_, "sending shut down") -> true in
       Net.call n (Net.Close s);
       answer = "HALF CLOSED" && refused
     | exception e -> print_endline (error e); false);
  ok &&& check "Shutdown after the host's end"
    (match Net.call n (Net.Connect ("10.0.2.2", 47001)) with
     | s ->
       ignore (Net.call n (Net.Send (s, "first\n")));
       let answer = recv_all n s "" in
       Net.call n (Net.Shutdown s);
       let again = Net.call n (Net.Recv (s, 100)) in
       Net.call n (Net.Close s);
       answer = "FIRST\n" && again = ""
     | exception e -> print_endline (error e); false);
  ok &&& check "Recv with a timeout"
    (match Net.call n (Net.Connect ("10.0.2.2", 47001)) with
     | s ->
       Net.call n (Net.Set_timeout (s, 300));
       (* the host's server waits for a whole line: nothing comes *)
       let r = (match Net.call n (Net.Recv (s, 100)) with
           | _ -> false
           | exception Ipc.Remote_error (_, "timeout") -> true) in
       Net.call n (Net.Close s);
       r
     | exception e -> print_endline (error e); false);
  ok &&& check "a refused connection is an error"
    (match Net.call n (Net.Connect ("10.0.2.2", 47002)) with
     | _ -> false
     | exception Ipc.Remote_error (_, m) -> print_endline ("net: " ^ m); true);
  (* in: the host connects to us *)
  ok &&& check "a server: the host connects to port 80"
    (match Net.call n (Net.Listen 80) with
     | l ->
       let s, peer, port = Net.call n (Net.Accept l) in
       Printf.printf "net: connection from %s:%d\n%!" peer port;
       let request = Net.call n (Net.Recv (s, 4096)) in
       let body = "hello from a server in MyNOS\n" in
       ignore (Net.call n (Net.Send (s, "HTTP/1.0 200 OK\r\nContent-Length: "
                                         ^ string_of_int (String.length body)
                                         ^ "\r\n\r\n" ^ body)));
       Net.call n (Net.Close s);
       Net.call n (Net.Close l);
       String.length request > 0
     | exception e -> print_endline (error e); false);
  (* TLS *)
  ok &&& check "HTTPS: a POST, a chunked answer"
    (match Http.post ~net:n ~body:"hello tls" "https://10.0.2.2:47443/echo" with
     | r ->
       Printf.printf "net: %d %s, %S\n%!" r.Http.status r.reason r.body;
       r.status = 200 && r.body = "POST /echo HELLO TLS"
     | exception e -> print_endline ("net: " ^ (match e with Http.Error m -> m | e -> error e)); false);
  let refused_tls port what =
    match Net.call n (Net.Connect_tls ("10.0.2.2", port)) with
    | s -> Net.call n (Net.Close s); false
    | exception Ipc.Remote_error (_, m) ->
      Printf.printf "net: %s\n%!" m;
      String.length m > 5 && String.sub m 0 5 = "TLS: "
      && (let rec has i = i + String.length what <= String.length m
                          && (String.sub m i (String.length what) = what || has (i + 1)) in
          has 0) in
  ok &&& check "TLS: an unknown authority is refused" (refused_tls 47444 "trusted CA");
  ok &&& check "TLS: a certificate for another name is refused" (refused_tls 47445 "CN");
  (* UDP *)
  ok &&& check "UDP to the host and back"
    (match Net.call n (Net.Udp_bind 0) with
     | u ->
       Net.call n (Net.Set_timeout (u, 3000));
       ignore (Net.call n (Net.Send_to (u, "10.0.2.2", 47053, "hello udp")));
       let a, p, d = Net.call n (Net.Recv_from (u, 100)) in
       Printf.printf "net: %s:%d says %S\n%!" a p d;
       Net.call n (Net.Close u);
       a = "10.0.2.2" && p = 47053 && d = "HELLO UDP"
     | exception e -> print_endline (error e); false);
  (* BSD sockets from a C program (libmynos, mynos-t9l) *)
  ok &&& check "C sockets: TCP, UDP, a server (tests/net/sockets.c)"
    (match Mynos.spawn "sockets" [| "sockets" |] with
     | pid -> Mynos.wait pid = Mynos.Exited 0
     | exception e -> print_endline (error e); false);
  ok &&& check "OCaml's Unix sockets (the same library)"
    (match Mynos.spawn "ocamlrun" [| "ocamlrun"; "net_child.byte"; "unix" |] with
     | pid -> Mynos.wait pid = Mynos.Exited 0
     | exception e -> print_endline (error e); false);
  (* sockets belong to their process (doc/decisions/identity-and-permissions.md) *)
  let child args =
    match Mynos.spawn "ocamlrun" (Array.append [| "ocamlrun"; "net_child.byte" |] args) with
    | pid -> Mynos.wait pid
    | exception e -> print_endline (error e); Mynos.Exited 99 in
  ok &&& check "another process cannot close our socket"
    (let u = Net.call n (Net.Udp_bind 0) in
     let r = child [| "close"; string_of_int u |] in
     Net.call n (Net.Close u);
     r = Mynos.Exited 0);
  ok &&& check "the sockets of a process that ended are closed"
    (child [| "listen"; "8082" |] = Mynos.Exited 0
     && (Mynos.sleep 1.5;
         match Net.call n (Net.Listen 8082) with
         | l -> Net.call n (Net.Close l); true
         | exception e -> print_endline ("net: " ^ error e); false));
  (* a server started again at once (mynos-sybv): its port's last
     connections, closed by it (TIME_WAIT, two minutes) or still open, do
     not keep it; a port someone listens on is refused, for that *)
  let port = 8083 in
  let listen () = match Net.call n (Net.Listen port) with
    | l -> Ok l | exception Ipc.Remote_error (_, m) -> Error m in
  let pair l =
    let c = Net.call n (Net.Connect ("127.0.0.1", port)) in
    let s, _, _ = Net.call n (Net.Accept l) in
    (c, s) in
  let again what = match listen () with
    | Ok l -> Some l | Error m -> Printf.printf "net: %s: %s\n%!" what m; None in
  (match listen () with
   | Error m -> ok &&& check ("a server on 127.0.0.1: " ^ m) false
   | Ok l ->
     let c, s = pair l in
     ok &&& check "a second server on a port in use: refused, \"address in use\""
       (match listen () with
        | Ok l' -> Net.call n (Net.Close l'); false
        | Error m -> Printf.printf "net: %s\n%!" m; m = "address in use");
     Net.call n (Net.Close s);                     (* the server first: its side waits *)
     let ended = Net.call n (Net.Recv (c, 10)) = "" in
     Net.call n (Net.Close c);
     Net.call n (Net.Close l);
     Mynos.sleep 0.3;
     let l = again "after a connection it closed" in
     ok &&& check "a server started again at once, after a connection it closed" (ended && l <> None);
     Option.iter (fun l ->
         let c, s = pair l in
         Net.call n (Net.Close l);
         let l = again "with a connection still open" in
         ok &&& check "and with one of its connections still open; both serve"
           (match l with
            | None -> false
            | Some l ->
              let c', s' = pair l in
              ignore (Net.call n (Net.Send (c, "old"))); ignore (Net.call n (Net.Send (c', "new")));
              let r = Net.call n (Net.Recv (s, 10)) = "old" && Net.call n (Net.Recv (s', 10)) = "new" in
              List.iter (fun x -> Net.call n (Net.Close x)) [ c'; s'; l ]; r);
         List.iter (fun x -> Net.call n (Net.Close x)) [ c; s ]) l);
  (* a malformed message: an error reply, and the service goes on *)
  let raw msg =
    let ch = Mynos.connect (Mynos.lookup "net") in
    Mynos.send ch msg;
    let r = Mynos.recv ch in
    Mynos.free_channel ch;
    r in
  let refused m = match NI.read_reply (raw m) Net.Config with
    | _ -> false | exception Ipc.Remote_error _ -> true in
  (* (integers zigzag-encoded: "\120" is request 60, far from the last
     ones: "\040", request 20, was unknown until WireGuard's wg_show) *)
  ok &&& check "malformed requests get an error"
    (List.for_all refused [ "\255"; "\010net/2\000"; "\010net/1\120";
                            "\010net/1\002\200" ]);
  ok &&& check "and netd goes on" ((Net.call n Net.Config).address = c.address);
  (* language models (doc/decisions/llm.md): llmd with four profiles on
     the host's fake provider (tools/net-peer.py llm 47090), one per API,
     one with a wrong key, one of text only (no images, no tools) *)
  let llmd_pid = Mynos.spawn "ocamlrun" [| "ocamlrun"; "llmd.byte"; "/llm-test.env" |] in
  let l = Llm.connect () in
  ok &&& check "llm: the profiles, the default first"
    (match Llm.call l Llm.Profiles with
     | ps -> ps = [ ("claude", "anthropic", "fake-claude"); ("local", "openai", "fake-local");
                    ("bad_key", "anthropic", "fake-claude"); ("text", "openai", "fake-text");
                    ("small", "openai", "fake-small"); ("dear", "anthropic", "fake-claude") ]
     | exception e -> print_endline (error e); false);
  let asks profile =
    match Llm.ask ~profile ~system:"be brief" l "hello" with
    | a -> a = "echo: hello (system: be brief)"
    | exception e -> print_endline ("net: " ^ error e); false in
  ok &&& check "llm: a question (Claude's API)" (asks "");
  ok &&& check "llm: a question (Chat Completions)" (asks "local");
  (* a tool loop: the model calls the tool, gets its result, answers *)
  let tool_loop ?(image = "") profile =
    let tool = { Llm.name = "shout"; description = "Says a text in capitals";
                 schema = {|{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}|} } in
    let c = { Llm.chat with profile; tools = [ tool ]; messages = [ Llm.user "quiet" ] } in
    match Llm.call l (Llm.Chat c) with
    | { Llm.stop = Tool_use; content; _ } as a1 ->
      let results = List.filter_map (function
          | Llm.Tool_call { id; name = "shout"; input } ->
            let text = Json.(member "text" (of_string input) |> to_string_value) in
            Some (Llm.Tool_result { id; content = String.uppercase_ascii text; error = false })
          | _ -> None) content in
      (* a tool that answers with a picture too: an Image after its result *)
      let results =
        if image = "" then results
        else results @ [ Llm.Image { media = "image/png"; data = image } ] in
      let c = { c with messages = c.messages @ [ { Llm.role = Assistant; content };
                                                 { role = User; content = results } ] } in
      (match Llm.call l (Llm.Chat c) with
       | a2 -> a2.stop = End
               && Llm.text a2 = (if image = "" then "tool said: QUIET"
                                 else Printf.sprintf "tool said: QUIET [image/png %d]"
                                     (String.length image))
               && a1.input_tokens > 0 && a1.model <> ""
       | exception e -> print_endline ("net: " ^ error e); false)
    | _ -> print_endline "net: no tool call"; false
    | exception e -> print_endline ("net: " ^ error e); false in
  ok &&& check "llm: a tool loop (Claude's API)" (tool_loop "claude");
  ok &&& check "llm: a tool loop (Chat Completions)" (tool_loop "local");
  (* what the models can do, and pictures (mynos-hhmr.1, .2) *)
  ok &&& check "llm: the models, what they can do"
    (match Llm.call l Llm.Models with
     | ms ->
       List.map (fun (m : Llm.profile) ->
           (m.name, m.images, m.tools, m.context, m.max_tokens, m.price_in, m.price_out)) ms
       = [ ("claude", true, true, 200000, 16000, 5., 25.);
           ("local", true, true, 0, 16000, 0., 0.);
           ("bad_key", true, true, 0, 16000, 0., 0.);
           ("text", false, false, 0, 16000, 0., 0.);
           ("small", false, true, 0, 16000, 0., 0.);
           ("dear", true, true, 0, 16000, 5., 25.) ]
     | exception e -> print_endline (error e); false);
  ok &&& check "llm: what an answer cost"
    (match Llm.call l Llm.Models, Llm.call l (Llm.Chat { Llm.chat with messages = [ Llm.user "hi" ] }) with
     | claude :: _, a ->
       (* the fake's usage: 11 in, 7 out *)
       Float.abs (Llm.cost claude a -. (11. *. 5. +. 7. *. 25.) /. 1e6) < 1e-12
     | _ -> false
     | exception e -> print_endline (error e); false);
  let png = "\137PNG\r\n\026\nnot a real one" in
  ok &&& check "llm: a picture's type from its bytes"
    (Llm.image_type png = Some "image/png" && Llm.image_type "\255\216\255\224" = Some "image/jpeg"
     && Llm.image_type "GIF89a." = Some "image/gif"
     && Llm.image_type "RIFF\000\000\000\000WEBPVP8 " = Some "image/webp"
     && Llm.image_type "hello" = None);
  let look ?(media = "image/png") profile =
    Llm.call l (Llm.Chat { Llm.chat with profile;
                           messages = [ { Llm.role = User;
                                          content = [ Text "look"; Image { media; data = png } ] } ] }) in
  let sees profile =
    match look profile with
    | a -> Llm.text a = Printf.sprintf "echo: look [image/png %d]" (String.length png)
    | exception e -> print_endline ("net: " ^ error e); false in
  ok &&& check "llm: a picture (Claude's API)" (sees "claude");
  ok &&& check "llm: a picture (Chat Completions)" (sees "local");
  ok &&& check "llm: a tool's picture (Claude's API)" (tool_loop ~image:png "claude");
  ok &&& check "llm: a tool's picture (Chat Completions)" (tool_loop ~image:png "local");
  (* a large picture (llmd held some 9 bytes for each of its bytes while
     it asked: JOURNAL, 2026-12-05), and the memory given back after *)
  ok &&& check "llm: a picture of 500 KB, and llmd's memory given back"
    (let pages () = (Mynos.process_stats llmd_pid).resident in
     let before = pages () in
     let data = "\137PNG\r\n\026\n" ^ String.init (500 * 1024) (fun i -> Char.chr ((i * 7919) land 255)) in
     match Llm.call l (Llm.Chat { Llm.chat with
                                  messages = [ { Llm.role = User;
                                                 content = [ Text "look"; Image { media = "image/png"; data } ] } ] }) with
     | a ->
       let rec settle n = let p = pages () in
         if p < before + 150 || n = 0 then p else (Mynos.sleep 0.5; settle (n - 1)) in
       let after = settle 8 in
       Printf.printf "net: llmd %d pages before, %d after\n%!" before after;
       Llm.text a = Printf.sprintf "echo: look [image/png %d]" (String.length data) && after < before + 150
     | exception e -> print_endline ("net: " ^ error e); false);
  let refused_with f expected =
    match f () with
    | _ -> false
    | exception Ipc.Remote_error (_, m) ->
      if m <> expected then print_endline ("net: " ^ m); m = expected in
  ok &&& check "llm: a picture refused to a model of text"
    (refused_with (fun () -> look "text")
       "profile text: its model does not take images (LLM_TEXT_IMAGES)");
  ok &&& check "llm: a picture of an unknown type refused"
    (refused_with (fun () -> look ~media:"image/bmp" "claude")
       "an image of type \"image/bmp\": png, jpeg, gif or webp only");
  ok &&& check "llm: tools refused to a model without them"
    (refused_with (fun () ->
         let tool = { Llm.name = "shout"; description = "Says a text in capitals";
                      schema = {|{"type":"object","properties":{}}|} } in
         Llm.call l (Llm.Chat { Llm.chat with profile = "text"; tools = [ tool ];
                                              messages = [ Llm.user "quiet" ] }))
       "profile text: its model does not call tools (LLM_TEXT_TOOLS)");
  (* daily limits (mynos-hhmr.5): the fake's usage is 13 + 5 tokens a
     Chat Completions answer, 11 + 7 a Messages one *)
  let asked profile = match Llm.ask ~profile l "hello" with
    | _ -> Ok ()
    | exception Ipc.Remote_error (_, m) -> Error m in
  ok &&& check "llm: a profile's tokens a day (30: two answers, then refused)"
    (let a = asked "small" in let b = asked "small" in let c = asked "small" in
     (match c with Error m -> print_endline ("net: " ^ m) | Ok () -> ());
     a = Ok () && b = Ok ()
     && c = Error "profile small: today's limit of 30 tokens reached (36 used; LLM_SMALL_DAY_TOKENS)");
  ok &&& check "llm: a profile's cost a day (0.0001: one answer, then refused)"
    (let a = asked "dear" in let b = asked "dear" in
     (match b with Error m -> print_endline ("net: " ^ m) | Ok () -> ());
     a = Ok ()
     && b = Error "profile dear: today's limit of 0.0001 reached (0.00023 spent; LLM_DEAR_DAY_COST)");
  ok &&& check "llm: today's usage, and the limits"
    (match Llm.call l Llm.Usage with
     | all :: lines ->
       let find n = List.find (fun (u : Llm.usage) -> u.u_profile = n) lines in
       let small = find "small" and dear = find "dear" in
       all.u_profile = "" && all.limit_cost = 1000. && all.day = int_of_float (Mynos.time () /. 86400.)
       && all.tokens_in >= small.tokens_in + dear.tokens_in
       && (small.tokens_in, small.tokens_out, small.limit_tokens) = (26, 10, 30)
       && (dear.tokens_in, dear.tokens_out, dear.limit_cost) = (11, 7, 0.0001)
       && Float.abs (dear.spent -. 0.00023) < 1e-12
     | [] -> false
     | exception e -> print_endline (error e); false);
  ok &&& check "llm: a provider's error is the call's"
    (match Llm.ask ~profile:"bad_key" l "hello" with
     | _ -> false
     | exception Ipc.Remote_error (_, m) -> print_endline ("net: " ^ m);
       m = "bad_key: 401 authentication_error: invalid x-api-key");
  ok &&& check "llm: an unknown profile"
    (match Llm.ask ~profile:"nope" l "hello" with
     | _ -> false | exception Ipc.Remote_error _ -> true);
  (* protocols that describe themselves (mynos-wsd.2): netd (C) and llmd
     (OCaml) answer "describe"; their requests, called from JSON *)
  let structure (rs : Ipc.request_doc list) =
    List.map (fun (r : Ipc.request_doc) -> (r.case, r.name, r.args, r.reply, r.safe)) rs in
  ok &&& check "describe: netd's protocol is net.ml's"
    (match Ipc.describe "net" with
     | d -> d.Ipc.protocol = "net/1"
            && structure d.requests = structure Net.Protocol.requests
     | exception e -> print_endline (error e); false);
  ok &&& check "describe: llmd's"
    (match Ipc.describe "llm" with
     | d -> d.Ipc.protocol = "llm/1" && d.requests = Llm.Protocol.requests
     | exception e -> print_endline (error e); false);
  let tools = (try Tools.of_service "net" @ Tools.of_service "llm"
               with e -> print_endline (error e); []) in
  let tool_call name input =
    match Tools.call (Tools.find tools name) input with
    | out -> print_endline ("net: " ^ name ^ " " ^ input ^ " -> " ^ out); Ok out
    | exception (Ipc.Remote_error (_, m) | Failure m) -> Error m
    | exception e -> Error (error e) in
  (* small sends at once (TCP_NODELAY; mynos-b4mg): a request and its
     answer in two pieces each, ten times over this machine; with Nagle's
     algorithm the second piece waits for a delayed acknowledgement *)
  ok &&& check "nodelay: small sends wait for no acknowledgement"
    (match
       let n = Net.connect () in
       let l = Net.call n (Net.Listen 5998) in
       let a = Net.call n (Net.Connect ("127.0.0.1", 5998)) in
       let b, _, _ = Net.call n (Net.Accept l) in
       List.iter (fun s -> Net.call n (Net.Nodelay (s, true))) [ a; b ];
       let say x y =
         List.iter (fun p -> ignore (Net.call n (Net.Send (x, p)))) [ "he"; "llo" ];
         let rec all got = if String.length got < 5 then all (got ^ Net.call n (Net.Recv (y, 5))) else got in
         all "" = "hello" in
       let t0 = Mynos.uptime () in
       let right = List.for_all (fun _ -> say a b && say b a) (List.init 10 Fun.id) in
       let t = Mynos.uptime () -. t0 in
       let refused = match Net.call n (Net.Nodelay (l, true)) with
         | () -> false | exception Ipc.Remote_error _ -> true in
       List.iter (fun s -> Net.call n (Net.Close s)) [ a; b; l ];
       Printf.printf "net: 20 small messages in %.0f ms\n%!" (1000. *. t);
       right && refused && t < 1.5
     with r -> r | exception e -> print_endline (error e); false);
  ok &&& check "interfaces: lo and eth0, eth0's address netd's, its traffic counted"
    (match Net.call n Net.Interfaces with
     | l -> List.exists (fun (i : Net.iface) -> i.name = "lo" && i.inet = "127.0.0.1") l
            && List.exists (fun (i : Net.iface) -> i.name = "eth0" && i.inet = "10.0.2.15" && i.up
                                                   && i.rx_packets > 0. && i.tx_packets > 0.) l
     | exception e -> print_endline (error e); false);
  ok &&& check "tools: 34 requests of 2 services, as tools"
    (List.length tools = 34
     && (Tools.find tools "net_ping").tool.Llm.schema
        = {|{"type":"object","properties":{"address":{"type":"string"},"timeout_ms":{"type":"integer"}},"required":["address","timeout_ms"]}|});
  ok &&& check "tools: net_config from JSON"
    (match tool_call "net_config" "{}" with
     | Ok out -> Json.(member "address" (of_string out) |> to_string_value) = "10.0.2.15"
     | Error m -> print_endline m; false);
  ok &&& check "tools: net_ping"
    (match tool_call "net_ping" {|{"address": "10.0.2.2", "timeout_ms": 2000}|} with
     | Ok out -> int_of_string_opt out <> None | Error m -> print_endline m; false);
  ok &&& check "tools: a service's error"
    (tool_call "net_close" {|{"socket": 9999}|} = Error "not a socket"
     || (print_endline "net: close 9999"; false));
  ok &&& check "tools: arguments that do not fit"
    (match tool_call "net_ping" {|{"address": 5, "timeout_ms": 1}|} with
     | Error m -> String.starts_with ~prefix:"expected" m | Ok _ -> false);
  ok &&& check "tools: llm_chat from JSON (lists, variants, records)"
    (match tool_call "llm_chat"
             {|{"profile": "local", "system": "", "max_tokens": 0, "tools": [],
                "messages": [{"assistant": false, "content": [{"text": "hi"}]}]}|} with
     | Ok out ->
       let j = Json.of_string out in
       Json.(member "stop" j) = Json.String "end"
       && Json.(member "content" j |> index 0 |> member "text" |> to_string_value) = "echo: hi"
     | Error m -> print_endline m; false);
  (* ask in sh (mynos-wsd.1): the fake model proposes the request itself as
     the command; it runs only when the answer read is "y" (from a file
     here, a key on the console). Its output, "asked-ok", is not in the
     command shown, so tools/run-tests.sh can tell that it ran. *)
  let ask profile answer_file =
    let request = "X=ok; echo asked-$X" in
    match Mynos.spawn ~env:[| "MYNOS_STDIN=" ^ answer_file; "PATH=/" |] "ocamlrun"
            [| "ocamlrun"; "/bin/sh.byte"; "-c"; "ask -p " ^ profile ^ " '" ^ request ^ "'" |] with
    | pid -> Mynos.wait pid
    | exception e -> print_endline (error e); Mynos.Exited 99 in
  ok &&& check "ask: a command proposed and run (Claude's API)"
    (ask "claude" "/ask-yes.txt" = Mynos.Exited 0);
  ok &&& check "ask: and with Chat Completions" (ask "local" "/ask-yes.txt" = Mynos.Exited 0);
  ok &&& check "ask: not run without a yes" (ask "claude" "/ask-no.txt" = Mynos.Exited 1);
  (* the agent (mynos-wsd.3): the fake model calls its first tool,
     run_command, with the task as the command, then reports the result.
     The commands write "agent-ran" and "agent-local", which the tasks do
     not contain: tools/run-tests.sh looks for them. *)
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "tmpfs.byte" |]);
  Mynos.sleep 0.5;
  ok &&& check "C descriptors: eventfd, pread, pwrite (tests/net/fdio.c)"
    (match Mynos.spawn "fdio" [| "fdio"; "/tmp/fdio.tmp" |] with
     | pid -> Mynos.wait pid = Mynos.Exited 0
     | exception e -> print_endline (error e); false);
  ok &&& check "C sockets after a fork (tests/net/forksock.c)"
    (match Mynos.spawn "forksock" [| "forksock" |] with
     | pid -> Mynos.wait pid = Mynos.Exited 0
     | exception e -> print_endline (error e); false);
  let agent args answers =
    match Mynos.spawn ~env:[| "MYNOS_STDIN=" ^ answers; "PATH=/" |] "ocamlrun"
            (Array.append [| "ocamlrun"; "agent.byte" |] args) with
    | pid -> Mynos.wait pid
    | exception e -> print_endline (error e); Mynos.Exited 99 in
  ok &&& check "agent: a command confirmed, run, reported"
    (agent [| "-p"; "claude"; "X=ran; echo agent-$X" |] "/ask-yes.txt" = Mynos.Exited 0);
  ok &&& check "agent: with -y, Chat Completions"
    (agent [| "-y"; "-p"; "local"; "Y=local; echo agent-$Y" |] "/ask-no.txt" = Mynos.Exited 0);
  ok &&& check "agent: the recorder saw it call llmd, and llmd netd"
    (match Tracer.load "/tmp/agent.trc" with
     | r ->
       let calls = Tracer.calls r in
       (* billed (mynos-xz8z) *)
       List.exists (fun c -> String.starts_with ~prefix:"llm/1 Billed_chat \"local\"" c.Tracer.request) calls
       && List.exists (fun c -> String.starts_with ~prefix:"net/1 Connect" c.Tracer.request) calls
     | exception e -> print_endline (error e); false);
  ok &&& check "agent: a command refused is not run"
    (agent [| "-p"; "claude"; "echo agent-$NOT_RUN" |] "/ask-no.txt" = Mynos.Exited 0);
  (* pictures for the agent (mynos-hhmr.4): read_file on a PNG gives the
     model the picture itself, after the tool's result. No imaged here: the
     small picture goes as it is. The fake model calls the tool the task
     names, and quotes the result and the pictures it got. *)
  let pic = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x04\x00\x00\x00\x02\x08\x06\x00\x00\x00\x7f\xa8\x7d\x63\x00\x00\x00\x28IDAT\x78\xda\x05\xc1\x31\x01\x80\x20\x00\x00\xc1\x13\x37\x76\x56\x4a\x58\xc9\x22\xb6\xa3\xd5\x7b\x27\x92\x28\x18\xea\x9b\x6b\x3b\xef\xe3\x1a\x77\x3f\xd2\xda\x0b\x1d\x1e\xa1\x7f\xbe\x00\x00\x00\x00IEND\xae\x42\x60\x82" in
  Out_channel.with_open_bin "/tmp/pic.png" (fun oc -> output_string oc pic);
  let contains s sub =
    let n = String.length sub in
    let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
    go 0 in
  (* the agent command, its output into a file (the test does not link
     Agent: in the 32 MB of this machine, its 90 pages more left too few
     for the agent runs before) *)
  let sees_picture profile =
    let out = "/tmp/agent-pic-" ^ profile ^ ".out" in
    let code =
      match Mynos.spawn ~env:[| "MYNOS_STDIN=/ask-no.txt"; "MYNOS_STDOUT=>>" ^ out; "PATH=/" |]
              "ocamlrun" [| "ocamlrun"; "agent.byte"; "-p"; profile;
                            {|[read_file] {"path": "/tmp/pic.png"}|} |] with
      | pid -> Mynos.wait pid
      | exception e -> print_endline (error e); Mynos.Exited 99 in
    let t = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
    print_string t;
    code = Mynos.Exited 0 && contains t "/tmp/pic.png: a picture"
    && contains t (Printf.sprintf "[image/png %d]" (String.length pic)) in
  ok &&& check "agent: read_file gives a picture (Claude's API)" (sees_picture "claude");
  ok &&& check "agent: read_file gives a picture (Chat Completions)" (sees_picture "local");
  (* a task's budget (mynos-hhmr.6): the fake's first answer, a tool call,
     costs 11 + 7 tokens, (11 x 5 + 7 x 25) / 10^6 at claude's prices; past
     the budget its tool is not run *)
  let agent_out name args =
    let out = "/tmp/agent-" ^ name ^ ".out" in
    let code =
      match Mynos.spawn ~env:[| "MYNOS_STDIN=/ask-yes.txt"; "MYNOS_STDOUT=>>" ^ out;
                                "MYNOS_STDERR=>>" ^ out; "PATH=/" |]
              "ocamlrun" (Array.append [| "ocamlrun"; "agent.byte" |] args) with
      | pid -> Mynos.wait pid
      | exception e -> print_endline (error e); Mynos.Exited 99 in
    let t = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
    print_string t; (code, t) in
  ok &&& check "agent: a task's budget of tokens, reached"
    (let code, t = agent_out "budget" [| "-p"; "claude"; "-b"; "10"; "echo budget-$NOT_RUN" |] in
     code = Mynos.Exited 1
     && contains t "stopped: the task's budget of 10 tokens reached (18 used)"
     && not (contains t "  run:"));
  ok &&& check "agent: a task's budget of money, reached"
    (let code, t = agent_out "cost" [| "-p"; "claude"; "-c"; "0.0001"; "echo cost-$NOT_RUN" |] in
     code = Mynos.Exited 1 && contains t "stopped: the task's budget of 0.0001 reached (0.00023 spent)");
  ok &&& check "agent: a budget of money needs the profile's prices"
    (let code, t = agent_out "noprice" [| "-p"; "local"; "-c"; "1"; "echo x" |] in
     code = Mynos.Exited 1 && contains t "a budget in money needs the profile's prices");
  (* confirmations as a service (mynos-hhmr.7): the agent asks approvalsd,
     the test answers as a person would, with Approvals *)
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "approvalsd.byte" |]);
  let ap = let rec go n = match Approvals.connect () with
      | c -> Some c
      | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.2; go (n - 1)
      | exception _ -> None in go 25 in
  let asked name command =
    let out = "/tmp/agent-" ^ name ^ ".out" in
    let pid = Mynos.spawn ~env:[| "MYNOS_STDIN=/ask-no.txt"; "MYNOS_STDOUT=>>" ^ out;
                                  "MYNOS_STDERR=>>" ^ out; "PATH=/" |]
        "ocamlrun" [| "ocamlrun"; "agent.byte"; "-p"; "claude"; "-a"; "approvals"; command |] in
    (pid, out) in
  let question ap =
    let rec go n = match Approvals.call ap Approvals.Pending with
      | p :: _ -> Some p
      | [] when n > 0 -> Mynos.sleep 0.2; go (n - 1)
      | [] -> None in go 100 in
  let finished (pid, out) =
    let code = Mynos.wait pid in
    let t = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
    print_string t; (code, t) in
  ok &&& check "approvals: the agent asks, a yes, it runs"
    (match ap with
     | None -> print_endline "net: no approvals service"; false
     | Some ap ->
       let run = asked "approved" "X=ok; echo approved-$X" in
       match question ap with
       | None -> print_endline "net: no question"; false
       | Some p ->
         Approvals.call ap (Approvals.Answer (p.id, Approvals.Yes, "and say it twice"));
         let code, t = finished run in
         p.action = "run: X=ok; echo approved-$X"
         && String.starts_with ~prefix:"agent (pid " p.asker
         && p.task = "X=ok; echo approved-$X"
         && code = Mynos.Exited 0 && contains t "approved-ok"
         (* the note, to the model with the tool's result: the fake quotes it *)
         && contains t "The user's note on this: and say it twice");
  ok &&& check "approvals: a no, it does not run; an answer too late refused"
    (match ap with
     | None -> false
     | Some ap ->
       let run = asked "refused" "Y=ok; echo refused-$Y" in
       match question ap with
       | None -> print_endline "net: no question"; false
       | Some p ->
         Approvals.call ap (Approvals.Answer (p.id, Approvals.No, ""));
         let _, t = finished run in
         contains t "The user did not allow this command." && not (contains t "refused-ok")
         && Approvals.call ap Approvals.Pending = []
         && (match Approvals.call ap (Approvals.Answer (p.id, Approvals.Yes, "")) with
             | () -> false | exception Ipc.Remote_error _ -> true));
  ok &&& check "approvals: posted, answered elsewhere, its result; withdrawn"
    (match ap with
     | None -> false
     | Some ap ->
       let id = Approvals.call ap (Approvals.Post ("the test", "a task", "an action")) in
       let listed = List.exists (fun (p : Approvals.pending) -> p.id = id && p.asker = "the test")
           (Approvals.call ap Approvals.Pending) in
       let early = Approvals.call ap (Approvals.Result (id, 0.2)) in
       Approvals.call ap (Approvals.Answer (id, Approvals.All, "the note"));
       let got = Approvals.call ap (Approvals.Result (id, 5.)) in
       let gone = (match Approvals.call ap (Approvals.Result (id, 0.)) with
           | _ -> false | exception Ipc.Remote_error _ -> true) in
       let id2 = Approvals.call ap (Approvals.Post ("the test", "a task", "another")) in
       Approvals.call ap (Approvals.Withdraw id2);
       listed && early = None && got = Some (Approvals.All, "the note") && gone
       && Approvals.call ap Approvals.Pending = []);
  (* the Telegram bot (mynos-hhmr.8), against the host's fake Bot API
     (tools/net-peer.py telegram 47096): the pairing's code, a question with
     buttons and a click, a reply with a note, another chat ignored,
     /status, a message from another program *)
  let tg = "http://10.0.2.2:47096" in
  Out_channel.with_open_bin "/tmp/telegram.env" (fun oc ->
      output_string oc ("TELEGRAM_TOKEN=test-token\nTELEGRAM_URL=" ^ tg ^ "\n"));
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "telegramd.byte"; "/tmp/telegram.env" |]);
  let push update = ignore (Http.post ~body:(Json.to_string update) (tg ^ "/control/update")) in
  let calls () = match Json.of_string (Http.get (tg ^ "/control/calls")).Http.body with
    | Json.Array l -> l | _ -> [] | exception _ -> [] in
  let sent_to chat = List.filter_map (fun c ->
      let b = Json.member "body" c in
      if Json.member "method" c = Json.String "sendMessage"
      && Json.member "chat_id" b = Json.Number (float chat)
      then Some (Json.to_string_value (Json.member "text" b), c) else None) (calls ()) in
  let rec until n f = match f () with
    | Some x -> Some x
    | None when n > 0 -> Mynos.sleep 0.25; until (n - 1) f
    | None -> None in
  let read f = try Some (String.trim (In_channel.with_open_bin f In_channel.input_all)) with Sys_error _ -> None in
  let message chat ?reply text =
    Json.Object [ "message", Json.Object (
        [ "message_id", Json.Number 7.; "chat", Json.Object [ "id", Json.Number (float chat) ];
          "text", Json.String text ]
        @ (match reply with
            | Some m -> [ "reply_to_message", Json.Object [ "message_id", m ] ]
            | None -> [])) ] in
  ok &&& check "telegram: paired by its code"
    (match until 60 (fun () -> read "/tmp/telegram.code") with
     | None -> print_endline "net: no telegram.code"; false
     | Some code ->
       push (message 42 "/start 999999x");
       push (message 42 ("/start " ^ code));
       until 60 (fun () -> match read "/tmp/telegram.env" with
           | Some t when contains t "TELEGRAM_CHAT=42" -> Some () | _ -> None) = Some ()
       && until 20 (fun () -> List.find_opt (fun (t, _) -> String.starts_with ~prefix:"Paired" t)
                       (sent_to 42)) <> None);
  let asked action = match ap with
    | None -> None
    | Some ap ->
      let id = Approvals.call ap (Approvals.Post ("the test", "a task", action)) in
      Option.map (fun (_, c) -> (ap, id, Json.member "message_id" c))
        (until 60 (fun () -> List.find_opt (fun (t, _) -> contains t action) (sent_to 42))) in
  ok &&& check "telegram: a question with buttons, a click answers it"
    (match asked "an action for the phone" with
     | None -> print_endline "net: no question on telegram"; false
     | Some (ap, id, m) ->
       push (Json.Object [ "callback_query", Json.Object [
           "id", Json.String "cb1"; "from", Json.Object [ "id", Json.Number 42. ];
           "data", Json.String (Printf.sprintf "a:%d:yes" id);
           "message", Json.Object [ "message_id", m; "text", Json.String "q" ] ] ]);
       Approvals.call ap (Approvals.Result (id, 15.)) = Some (Approvals.Yes, "")
       && until 20 (fun () -> if List.exists (fun c ->
           Json.member "method" c = Json.String "answerCallbackQuery") (calls ()) then Some () else None)
          = Some ());
  ok &&& check "telegram: a reply with a note answers with it"
    (match asked "another action" with
     | None -> false
     | Some (ap, id, m) ->
       push (message 42 ~reply:m "n not now, later");
       Approvals.call ap (Approvals.Result (id, 15.)) = Some (Approvals.No, "not now, later"));
  ok &&& check "telegram: not a reply, with one question waiting: answers it"
    (match asked "a third action" with
     | None -> false
     | Some (ap, id, _) ->
       push (message 42 "y fine by me");
       Approvals.call ap (Approvals.Result (id, 15.)) = Some (Approvals.Yes, "fine by me"));
  ok &&& check "telegram: another chat ignored; /status answered"
    (push (message 99 "/status");
     push (message 42 "/status");
     until 40 (fun () -> List.find_opt (fun (t, _) -> String.starts_with ~prefix:"MyNOS, up" t)
                  (sent_to 42)) <> None
     && sent_to 99 = []);
  (* agentd (mynos-hhmr.9): this machine's agent as a service *)
  (* its rules in /tmp/agent.env, written as the checks go (read at each
     call) *)
  let rules text = Out_channel.with_open_bin "/tmp/agent.env" (fun oc -> output_string oc text) in
  rules "";
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "agentd.byte"; "/tmp/agent.env" |]);
  let ag = until 40 (fun () -> match Agents.connect () with c -> Some c | exception _ -> None) in
  let task ?(pre = false) ?(lease = 30.) goal =
    (* agentd's tasks have the tools to hand work on first: the fake
       model is told which tool to call *)
    { Agents.goal = "[run_command] " ^ goal; profile = "claude"; max_tokens = 5000; max_cost = 0.;
      pre_authorized = pre; lease; depth = 0 } in
  let rec follow ag id n acc =
    match Agents.call ag (Agents.Events (id, n, 10.)) with
    | evs, Agents.Running when n < 200 -> follow ag id (n + List.length evs) (acc @ evs)
    | evs, st -> (st, acc @ evs) in
  let said evs = String.concat "\n" (List.filter_map (function
      | Agents.Said s | Agents.Note s -> Some s | Agents.Result (s, _) -> Some s | _ -> None) evs) in
  ok &&& check "agentd: its card; a task without a budget refused"
    (match ag with
     | None -> print_endline "net: no agentd"; false
     | Some ag ->
       let c = Agents.call ag Agents.Card in
       List.mem_assoc "claude" c.profiles
       && (match Agents.call ag (Agents.Delegate { (task "x") with max_tokens = 0 }) with
           | _ -> false | exception Ipc.Remote_error (_, m) -> contains m "needs a budget"));
  ok &&& check "agentd: a task pre-authorized, carried out"
    (match ag with
     | None -> false
     | Some ag ->
       let id = Agents.call ag (Agents.Delegate (task ~pre:true "X=ok; echo delegated-$X")) in
       let st, evs = follow ag id 0 [] in
       print_endline ("net: " ^ said evs);
       st = Agents.Done && contains (said evs) "delegated-ok");
  let owner_answers a note =
    match ap with
    | None -> None
    | Some ap ->
      until 60 (fun () -> match List.find_opt (fun (p : Approvals.pending) ->
          String.starts_with ~prefix:"agentd task" p.asker) (Approvals.call ap Approvals.Pending) with
        | Some p -> Approvals.call ap (Approvals.Answer (p.id, a, note)); Some p
        | None -> None) in
  ok &&& check "agentd: its action asked of the owner; a no, not run"
    (match ag with
     | None -> false
     | Some ag ->
       let id = Agents.call ag (Agents.Delegate (task "Y=ok; echo owner-$Y")) in
       let asked = owner_answers Approvals.No "not on this machine" in
       let st, evs = follow ag id 0 [] in
       asked <> None && st = Agents.Done && not (contains (said evs) "owner-ok")
       && contains (said evs) "not on this machine");
  ok &&& check "agentd: a lease run out, a task cancelled; their questions withdrawn"
    (match ag, ap with
     | Some ag, Some apc ->
       let id1 = Agents.call ag (Agents.Delegate (task ~lease:3. "echo lease")) in
       let id2 = Agents.call ag (Agents.Delegate (task "echo cancel")) in
       Mynos.sleep 1.;
       Agents.call ag (Agents.Cancel id2);
       Mynos.sleep 9.;
       let s1 = Agents.call ag (Agents.Status id1) and s2 = Agents.call ag (Agents.Status id2) in
       let left = List.filter (fun (p : Approvals.pending) ->
           String.starts_with ~prefix:"agentd task" p.asker) (Approvals.call apc Approvals.Pending) in
       s1.state = Agents.Cancelled && s2.state = Agents.Cancelled && left = []
     | _ -> false);
  ok &&& check "agentd: an agent hands a task over (agent -d, delegate)"
    (let out = "/tmp/agent-delegate.out" in
     let pid = Mynos.spawn ~env:[| "MYNOS_STDIN=/ask-yes.txt"; "MYNOS_STDOUT=>>" ^ out; "PATH=/" |]
         "ocamlrun" [| "ocamlrun"; "agent.byte"; "-p"; "claude"; "-y"; "-d";
                       {|[delegate] {"machine": "here", "task": "[run_command] Z=ok; echo handed-$Z", "budget": "5000"}|} |] in
     let asked = owner_answers Approvals.Yes "" in
     let code = Mynos.wait pid in
     let t = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
     print_string t;
     asked <> None && code = Mynos.Exited 0 && contains t "here finished" && contains t "handed-ok");
  (* between peers (mynos-hhmr.10): a contract net *)
  let call ?(sees = false) tokens =
    { Agents.need = "[run_command] V=ok; echo offered-$V"; sees; budget_tokens = tokens;
      budget_cost = 0. } in
  ok &&& check "agentd: a call for offers answered (the cheapest model that fits), or declined"
    (match ag with
     | None -> false
     | Some ag ->
       (* claude costs, local has no prices; small's and dear's limits
          leave no room for 5000 tokens *)
       (match Agents.call ag (Agents.Call (call 5000)), Agents.call ag (Agents.Call (call 0)) with
        | Agents.Offer o, Agents.Decline "no budget" ->
          Agents.call ag (Agents.Reject o.offer_id);
          print_endline (Printf.sprintf "net: offer %d, model %s, price %g, held %g" o.offer_id
                           o.model o.price o.held);
          o.model = "local" && o.price = 0. && o.held > 0.
          && (match Agents.call ag (Agents.Accept (o.offer_id, task "x")) with
              | _ -> false | exception Ipc.Remote_error (_, m) -> contains m "no offer")
        | _ -> false));
  ok &&& check "agentd: an offer accepted, its budget no larger than called for; carried out"
    (match ag with
     | None -> false
     | Some ag ->
       match Agents.call ag (Agents.Call (call 5000)) with
       | Agents.Decline why -> print_endline ("net: declined: " ^ why); false
       | Agents.Offer o ->
         let c = call 5000 in
         let larger = match Agents.call ag (Agents.Accept (o.offer_id, { (task "x") with
                                                                         max_tokens = 6000 })) with
           | _ -> false | exception Ipc.Remote_error (_, m) -> contains m "budget other" in
         let id = Agents.call ag (Agents.Accept (o.offer_id, { (task "x") with
                                                               goal = c.need; max_tokens = 5000 })) in
         let s = Agents.call ag (Agents.Status id) in
         let asked = owner_answers Approvals.Yes "" in
         let st, evs = follow ag id 0 [] in
         larger && asked <> None && st = Agents.Done && contains (said evs) "offered-ok"
         && s.goal_of = c.need);
  ok &&& check "agentd: announce, a contract net in one call (Agents.announce)"
    (let r = Domain.spawn (fun () ->
         Agents.announce ~among:[ "here" ] ~max_tokens:5000 "[run_command] U=ok; echo announced-$U") in
     let asked = owner_answers Approvals.Yes "" in
     match Domain.join r with
     | m, st, words -> print_endline ("net: " ^ m ^ ": " ^ words);
       asked <> None && m = "here" && st = Agents.Done && contains words "announced-ok"
     | exception e -> print_endline ("net: " ^ Printexc.to_string e); false);
  ok &&& check "agentd: a task handed on too often refused; a picture's call goes to a model that sees"
    (match ag with
     | None -> false
     | Some ag ->
       (match Agents.call ag (Agents.Delegate { (task "x") with depth = Agents.max_depth + 1 }) with
        | _ -> false | exception Ipc.Remote_error (_, m) -> contains m "handed on more than")
       && (match Agents.call ag (Agents.Call (call ~sees:true 5000)) with
           | Agents.Offer o -> Agents.call ag (Agents.Reject o.offer_id); o.sees_pictures
           | Agents.Decline _ -> false));
  ok &&& check "agentd: the agent's offers tool (agent -d)"
    (let out = "/tmp/agent-offers.out" in
     let pid = Mynos.spawn ~env:[| "MYNOS_STDOUT=>>" ^ out; "PATH=/" |]
         "ocamlrun" [| "ocamlrun"; "agent.byte"; "-p"; "claude"; "-y"; "-d";
                       {|[offers] {"task": "a test", "pictures": "no", "budget": "3000"}|} |] in
     let code = Mynos.wait pid in
     let t = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
     print_string t;
     code = Mynos.Exited 0 && contains t "here: offer" && contains t "model local");
  (* llm/1's chat_for: agentd's chats for another machine's task, counted
     as that machine's *)
  ok &&& check "llmd: a chat on another machine's behalf (chat_for), counted as its use"
    (let l = Llm.connect () in
     match Llm.call l (Llm.Chat_for ("pc2", { Llm.chat with profile = "claude";
                                                           messages = [ Llm.user "for pc2" ] })) with
     | a -> contains (Llm.text a) "for pc2"
            && List.exists (fun (u : Llm.usage) -> u.u_profile = "claude@pc2" && u.tokens_in = 11)
              (Llm.call l Llm.Usage)
     | exception e -> print_endline ("net: " ^ Printexc.to_string e); false);
  (* agent/1's tell (mynos-hhmr.11): a message reaches a running task's
     model, with its next tool's result *)
  ok &&& check "agentd: a message for a running task (tell), given to its model"
    (match ag with
     | None -> false
     | Some ag ->
       let id = Agents.call ag (Agents.Delegate (task "T=ok; echo told-$T")) in
       Mynos.sleep 1.;
       Agents.call ag (Agents.Tell (id, "hello-tell"));
       let asked = owner_answers Approvals.Yes "" in
       let st, evs = follow ag id 0 [] in
       print_endline ("net: " ^ said evs);
       asked <> None && st = Agents.Done && contains (said evs) "told-ok"
       && contains (said evs) "meanwhile:\nfrom here: hello-tell");
  (* the board (mynos-hhmr.12) *)
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "boardd.byte" |]);
  let bd = until 40 (fun () -> match Board.connect () with c -> Some c | exception _ -> None) in
  let bcall r = match bd with Some b -> Board.call b r | None -> failwith "no board" in
  let item id = bcall (Board.Item id) in
  let refused f sub = match f () with
    | _ -> false | exception Ipc.Remote_error (_, m) -> contains m sub in
  ok &&& check "board: a task posted, taken by one, renewed, finished: its result"
    (bd <> None
     && refused (fun () -> bcall (Board.Post (Board.task ~budget:0 "x"))) "needs a budget"
     && (let t = bcall (Board.Post (Board.task ~budget:5000 "a task")) in
         let taken = item t in
         bcall (Board.Take (t, 30.));
         let again = refused (fun () -> bcall (Board.Take (t, 30.))) "not_open" in
         bcall (Board.Renew t);
         let r = bcall (Board.Finish (t, "it is done", false, 123)) in
         let ti = item t and ri = item r in
         taken.state = Board.Open && again && ti.state = Board.Done && ti.tokens = 123
         && ri.kind = Board.Result && ri.parent = t && ri.text = "it is done"));
  ok &&& check "board: a part's budget no larger than its task's; at most 3 deep"
    (bd <> None
     && (let t = bcall (Board.Post (Board.task ~budget:5000 "top")) in
         let larger = refused (fun () ->
             bcall (Board.Post (Board.task ~parent:t ~budget:6000 "part"))) "larger" in
         let p1 = bcall (Board.Post (Board.task ~parent:t ~budget:4000 "part 1")) in
         let p2 = bcall (Board.Post (Board.task ~parent:p1 ~budget:3000 "part 2")) in
         let p3 = bcall (Board.Post (Board.task ~parent:p2 ~budget:2000 "part 3")) in
         let deep = refused (fun () ->
             bcall (Board.Post (Board.task ~parent:p3 ~budget:1000 "part 4"))) "deep" in
         let n = List.length (Board.thread (Option.get bd) t) in
         larger && deep && n = 4));
  ok &&& check "board: a lease run out, the task open again; a release; stop drops what is open"
    (bd <> None
     && (let t = bcall (Board.Post (Board.task ~budget:5000 "leased")) in
         bcall (Board.Take (t, 5.));
         Mynos.sleep 7.5;
         let reopened = (item t).state = Board.Open && (item t).taker = "" in
         bcall (Board.Take (t, 30.));
         bcall (Board.Release t);
         let released = (item t).state = Board.Open in
         let open_ = List.length (List.filter (fun (i : Board.item) ->
             i.kind = Board.Task && i.state = Board.Open) (fst (bcall (Board.Changes (0, 0.))))) in
         let n = bcall (Board.Stop ()) in
         print_endline (Printf.sprintf "net: board: %d open, %d dropped" open_ n);
         reopened && released && n = open_ && (item t).state = Board.Dropped));
  (* (this machine is nearly full by here: how full, for who sees llmd killed;
     mynos-t6ra) *)
  let memory () =
    let ps = List.map (fun (p : Mynos.process) -> ((try (Mynos.process_stats p.p_pid).resident with Mynos.Error _ -> 0), p.name))
        (List.filter (fun (p : Mynos.process) -> p.p_pid > 0) (Mynos.processes ())) in
    Printf.printf "net: memory: %d KB free; %s\n%!" ((Mynos.stats ()).free_pages * 4)
      (String.concat ", " (List.map (fun (n, name) -> Printf.sprintf "%s %d" name (n * 4)) (List.sort (fun a b -> compare b a) ps))) in
  memory ();
  ok &&& check "board: agentd takes a task that fits (AGENT_BOARD), a note reaches it, its result posted"
    (bd <> None
     && (rules "AGENT_BOARD=board\n";
         let t = bcall (Board.Post (Board.task ~budget:5000 "[run_command] B=ok; echo board-$B")) in
         let taken = until 20 (fun () ->
             if (item t).state = Board.Taken then Some () else None) <> None in
         let n = bcall (Board.Post (Board.note ~parent:t "hello-board")) in
         Mynos.sleep 1.;
         let asked = owner_answers Approvals.Yes "" in
         let ended = until 60 (fun () ->
             match (item t).state with Board.Done | Board.Failed -> Some () | _ -> None) <> None in
         let th = Board.thread (Option.get bd) t in
         List.iter (fun i -> print_endline ("net: " ^ Board.show i)) th;
         let result = List.find_opt (fun (i : Board.item) -> i.kind = Board.Result) th in
         rules "";
         taken && n > t && asked <> None && ended && (item t).state = Board.Done
         && (item t).taker = "here"
         && (match result with
             | Some r -> contains r.text "board-ok"
                         && contains r.text "from here (on the board): hello-board"
             | None -> false)));
  (* the Agents window's view, as text (mynos-hhmr.13) *)
  ok &&& check "agents --once: the machines, their tasks, the board, the measures"
    (let out = "/tmp/agents.out" in
     let code = Mynos.wait (Mynos.spawn ~env:[| "MYNOS_STDOUT=>>" ^ out |]
                              "ocamlrun" [| "ocamlrun"; "agents.byte"; "--once" |]) in
     let t = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
     print_string t;
     code = Mynos.Exited 0 && contains t "1 machine · " && contains t " done · "
     && contains t "here: " && contains t " done, for board #"
     && contains t "board (board):" && contains t "result of #");
  ok &&& check "board: the agent's tools (agent -B): a task posted, read"
    (let out = "/tmp/agent-board.out" in
     let pid = Mynos.spawn ~env:[| "MYNOS_STDOUT=>>" ^ out; "PATH=/" |]
         "ocamlrun" [| "ocamlrun"; "agent.byte"; "-p"; "claude"; "-y"; "-b"; "4000"; "-B"; "board";
                       {|[board_post] {"kind": "task", "text": "from-the-agent", "under": "",
                                        "pictures": "no", "budget": "9000"}|} |] in
     let code = Mynos.wait pid in
     let t = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
     print_string t;
     let posted = List.find_opt (fun (i : Board.item) -> i.text = "from-the-agent")
         (fst (bcall (Board.Changes (0, 0.)))) in
     ignore (bcall (Board.Stop ()));
     code = Mynos.Exited 0 && contains t "posted"
     (* its budget: what the agent's has left, not the 9000 asked *)
     && (match posted with Some p -> p.budget < 4000 && p.budget > 0 | None -> false));
  (* the remote caller (mynos-3vfk.4), a bridge played here: llmd's
     limit for another machine, its use apart; approvalsd naming it *)
  ok &&& check "fakebridge: llmd and approvalsd see another machine"
    (Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "fakebridge.byte" |]) = Mynos.Exited 0);
  (* stop everything, from the phone: the tasks cancelled, new ones
     refused a while (the last of agentd's checks) *)
  ok &&& check "agentd: stop everything (Telegram's /tasks, /stop); new tasks refused a while"
    (match ag with
     | None -> false
     | Some ag ->
       let id = Agents.call ag (Agents.Delegate (task "echo waiting")) in
       Mynos.sleep 1.;
       (* a task on the board that agentd does not take (no room): dropped
          by the stop, passed on to the board *)
       rules "AGENT_BOARD=board\nAGENT_TASKS=0\n";
       let bt = try bcall (Board.Post (Board.task ~budget:100 "left on the board")) with _ -> 0 in
       (* from the phone: /tasks, then /stop *)
       push (message 42 "/tasks");
       let listed = until 40 (fun () -> List.find_opt (fun (t, _) ->
           contains t "running, for here" && contains t "echo waiting")
                                 (sent_to 42)) <> None in
       push (message 42 "/stop");
       let n = match until 40 (fun () -> List.find_opt (fun (t, _) ->
           String.starts_with ~prefix:"Stopped: " t) (sent_to 42)) with
         | Some (t, _) -> Scanf.sscanf t "Stopped: %d" Fun.id
         | None -> -1 in
       let again = Agents.call ag (Agents.Stop "the-same") in
       let again2 = Agents.call ag (Agents.Stop "the-same") in
       let st, _ = follow ag id 0 [] in
       let refused = match Agents.call ag (Agents.Delegate (task "x")) with
         | _ -> false | exception Ipc.Remote_error (_, m) -> contains m "stopped" in
       let declined = match Agents.call ag (Agents.Call (call 5000)) with
         | Agents.Decline m -> contains m "stopped" | Agents.Offer _ -> false in
       print_endline (Printf.sprintf "net: stop: %d %d %d %s" n again again2 (Agents.state_name st));
       let dropped = until 20 (fun () ->
           if bt > 0 && (item bt).state = Board.Dropped then Some () else None) <> None in
       print_endline (Printf.sprintf "net: the board's task dropped: %b" dropped);
       dropped && listed && n >= 1 && again = 0 && again2 = 0 && st = Agents.Cancelled && refused && declined);
  ok &&& check "telegram: a message from another program (telegram/1)"
    (Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "telegramd.byte"; "send"; "hello-from-the-test" |])
     = Mynos.Exited 0
     && until 20 (fun () -> List.find_opt (fun (t, _) -> t = "hello-from-the-test") (sent_to 42)) <> None);
  print_endline (if !ok then "net: all checks passed" else "net: FAIL")
