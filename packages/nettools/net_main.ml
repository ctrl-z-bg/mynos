(* net: this MyNOS in a MyNOS network over WireGuard (mynos-o6qh.4;
   doc/decisions/wireguard.md, "Phase 2"), whose hub runs
   tools/mynos-hubd:

     net join CODE [HUB[:PORT]]
                           join with a code of the hub's (or a member's
                           net invite): HUB, else a hub or relay that
                           answers on the local network, else (in QEMU)
                           10.0.2.2. Writes /disk/wg0.conf and the members
                           in /disk/hosts, and brings wg0 up
     net invite            a code for another machine, 10 minutes
     net members           the network's machines
     net remove NAME       a machine taken out of the network
     net leave             this machine out of it: /disk/wg0.conf and the
                           members in /disk/hosts deleted, wg0 down
     net window            all of it in a window (net_window.ml)

   Joining is SPAKE2 (RFC 9382, edwards25519) on the code: someone who
   sees the datagrams cannot try codes offline. This machine's WireGuard
   key is made here and only its public half is sent. *)

open Big_int

let die m = prerr_endline ("net: " ^ m); exit 1

let join_port = 51821
let wg_port = 51820
(* the hub's ports as this machine reaches them: HUB:PORT given to join,
   PORT for joining and PORT - 1 for WireGuard (51821 and 51820; another
   pair where the hub is reached through a port forward) *)
let hub_port = ref join_port
let conf_file = "/disk/wg0.conf"
let hosts_file = "/disk/hosts"
let hosts_begin = "# net members: begin (net join writes these lines)"
let hosts_end = "# net members: end"

let message_of = function
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | Ipc.Remote_error (_, m) | Failure m | Sys_error m -> m
  | e -> Printexc.to_string e

(* the core raises Failure (the window shows it); the command dies *)
let fail m = failwith m

let call r =
  try Net.call (Net.connect ()) r with
  | Ipc.Remote_error (_, e) -> fail e
  | Mynos.Error _ -> fail "no network service (net)"

(* {1 edwards25519, for SPAKE2} *)

module C = Curve25519

let be s = Poly1305.le (String.init (String.length s) (fun i -> s.[String.length s - 1 - i])) 0 (String.length s)
let to_be x n = let s = Poly1305.to_le x n in String.init n (fun i -> s.[n - 1 - i])

let neg (a : C.point) = { a with C.x = C.(p -: a.x); t = C.(p -: a.t) }
let same a b = C.encode a = C.encode b
let is_zero a = same a C.zero

(* a point of the prime-order group, or None (RFC 9382: received points
   are checked) *)
let point s =
  match C.decode s with
  | Some pt when not (is_zero pt) && is_zero (C.mul_pt C.l pt) -> Some pt
  | _ -> None

let hex s = String.init (String.length s / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub s (2 * i) 2)))
let spake_m = lazy (Option.get (point (hex "d048032c6ea0b6d697ddc2e86bda85a33adac920f1bf18e1b0c6d166a5cecdaf")))
let spake_n = lazy (Option.get (point (hex "d3bfb518f44f3430f29d0c92af503865a1ed3281dc69b35dd868ba85f886c4ab")))
let hub_identity = "mynos-hub"

(* {1 codes} *)

let alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"     (* Crockford's base32 *)

let normal_code c =
  let c = String.uppercase_ascii c in
  let b = Buffer.create 12 in
  String.iter (function
      | '-' | ' ' -> ()
      | 'O' -> Buffer.add_char b '0'
      | 'I' | 'L' -> Buffer.add_char b '1'
      | ch -> Buffer.add_char b ch) c;
  let c = Buffer.contents b in
  if String.length c = 12 && String.for_all (fun ch -> String.contains alphabet ch) c then Some c
  else None

let code_w code = mod_big_int (be (Sha2.sha512 ("mynos-net-join/1" ^ code))) C.l

(* {1 SPAKE2's keys, and the box} *)

let le64 n = String.init 8 (fun i -> if i < 4 then Char.chr ((n lsr (8 * i)) land 255) else '\000')
let lp s = le64 (String.length s) ^ s

let hkdf ikm info n =
  let prk = Sha2.hmac_sha256 ~key:(String.make 32 '\000') ikm in
  let rec go t i acc =
    if String.length acc >= n then String.sub acc 0 n
    else let t = Sha2.hmac_sha256 ~key:prk (t ^ info ^ String.make 1 (Char.chr i)) in
      go t (i + 1) (acc ^ t) in
  go "" 1 ""

(* the box's key, cA and cB, from the transcript (RFC 9382's TT, Ke, Ka,
   KcA, KcB) *)
let spake_keys a_id b_id pa pb k w =
  let tt = lp a_id ^ lp b_id ^ lp pa ^ lp pb ^ lp (C.encode k) ^ lp (to_be w 32) in
  let digest = Sha2.sha256 tt in
  let ke = String.sub digest 0 16 and ka = String.sub digest 16 16 in
  let kc = hkdf ka "ConfirmationKeys" 32 in
  hkdf ke "mynos-net-join box" 32,
  Sha2.hmac_sha256 ~key:(String.sub kc 0 16) tt,
  Sha2.hmac_sha256 ~key:(String.sub kc 16 16) tt

(* ChaCha20-Poly1305 (RFC 8439), no associated data; nonce n *)
let nonce n = String.make 4 '\000' ^ le64 n
let iv counter n = String.sub (le64 counter) 0 4 ^ nonce n
let tag key n ct =
  let otk = Chacha20.stream (Chacha20.create ~key ~iv:(iv 0 n)) 32 in
  Poly1305.mac ~key:otk (ct ^ String.make ((16 - String.length ct mod 16) mod 16) '\000'
                         ^ le64 0 ^ le64 (String.length ct))
let seal key n plain =
  let ct = Chacha20.xor (Chacha20.create ~key ~iv:(iv 1 n)) plain in
  ct ^ tag key n ct
let open_ key n sealed =
  let l = String.length sealed in
  if l < 16 then None else
  let ct = String.sub sealed 0 (l - 16) in
  if Poly1305.equal (tag key n ct) (String.sub sealed (l - 16) 16)
  then Some (Chacha20.xor (Chacha20.create ~key ~iv:(iv 1 n)) ct) else None

(* {1 datagrams to the hub} *)

let b64 = Ssh_wire.base64
let unb64 s = try Ssh_wire.unbase64 s with _ -> ""
let str k j = match Json.member k j with Json.String s -> s | _ -> ""

(* send [msg] until an answer comes from [addr] (5 tries, 2 s each) *)
let exchange u addr msg =
  let rec go n =
    if n = 0 then fail (Printf.sprintf "no answer from %s:%d" addr !hub_port);
    ignore (call (Net.Send_to (u, addr, !hub_port, Json.to_string msg)));
    match Net.call (Net.connect ()) (Net.Recv_from (u, 4096)) with
    | from, _, data when from = addr ->
      (match Json.of_string data with
       | j when str "t" j = "error" -> fail ("the hub says: " ^ str "error" j)
       | j -> j
       | exception Json.Error _ -> go (n - 1))
    | _ -> go (n - 1)
    | exception _ -> go (n - 1) in
  go 5

(* where the hub is: given, or who answers "where" on the local network,
   or 10.0.2.2 (QEMU's host, a relay there) *)
let find_hub u = function
  | Some h ->
    let h = match String.rindex_opt h ':' with
      | Some i ->
        (match int_of_string_opt (String.sub h (i + 1) (String.length h - i - 1)) with
         | Some p when p > 1 && p < 65536 -> hub_port := p; String.sub h 0 i
         | _ -> fail ("not a port: " ^ h))
      | None -> h in
    if Wg_main.is_address h then h else call (Net.Resolve h)
  | None ->
    let where = Json.to_string (Json.Object [ "t", Json.String "where" ]) in
    let ask addr =
      ignore (call (Net.Send_to (u, addr, join_port, where)));
      match Net.call (Net.connect ()) (Net.Recv_from (u, 4096)) with
      | from, _, data when str "t" (Json.of_string data) = "here" -> Some from
      | _ -> None
      | exception _ -> None in
    match ask "255.255.255.255" with
    | Some a -> a
    | None ->
      match ask "10.0.2.2" with
      | Some a -> a
      | None -> fail "no hub or relay answers here: net join CODE HUB (its address)"

(* {1 /disk/hosts: the members between two lines of ours} *)

let read_lines f =
  try In_channel.with_open_bin f In_channel.input_all |> String.split_on_char '\n'
  with Sys_error _ -> []

let write_hosts members =
  let rec outside = function
    | [] -> []
    | l :: rest when l = hosts_begin ->
      let rec skip = function [] -> [] | l :: rest when l = hosts_end -> rest | _ :: rest -> skip rest in
      outside (skip rest)
    | l :: rest -> l :: outside rest in
  let kept = outside (read_lines hosts_file) |> List.filter (fun l -> l <> "") in
  let ours = match members with
    | [] -> []
    | ms -> hosts_begin :: List.map (fun (name, addr) -> Printf.sprintf "%s %s.mynos %s" addr name name) ms
            @ [ hosts_end ] in
  Out_channel.with_open_bin hosts_file (fun oc ->
      List.iter (fun l -> output_string oc (l ^ "\n")) (kept @ ours))

(* the members as the hub tells them: name, address, ipc key ("" none) *)
let members_full j =
  match Json.member "members" j with
  | Json.Array l -> List.map (fun m -> str "name" m, str "address" m, str "ipc" m) l
  | _ -> []

let members_of j = List.map (fun (n, a, _) -> n, a) (members_full j)

(* {1 /disk/ipc/peers: the members, trusted for remote IPC (mynos-o6qh.7)} *)

let peers_begin = "# net members: begin (net writes these lines: the network's machines, trusted)"
let peers_end = "# net members: end"

(* this machine's ipc key, as a peers line has it ("ssh-ed25519 BASE64") *)
let my_ipc () =
  try Ssh_keys.alg ^ " " ^ Ssh_wire.base64 (Ssh_keys.blob (Ipcd.my_key ()).Ssh_keys.pub)
  with _ -> ""

(* the members with a key, but this machine and the names a line of the
   user's has already (theirs is kept) *)
let write_peers members =
  let file = Ipc_disc.peers_file in
  let rec outside = function
    | [] -> []
    | l :: rest when l = peers_begin ->
      let rec skip = function [] -> [] | l :: rest when l = peers_end -> rest | _ :: rest -> skip rest in
      outside (skip rest)
    | l :: rest -> l :: outside rest in
  let kept = outside (read_lines file) |> List.filter (fun l -> String.trim l <> "") in
  let named = List.filter_map (fun l -> match Ipc_disc.words l with n :: _ -> Some n | [] -> None) kept in
  let me = my_ipc () in
  let ours = List.filter_map (fun (name, addr, ipc) ->
      if ipc = "" || ipc = me || List.mem name named then None
      else Some (Printf.sprintf "%s %s %s" name ipc addr)) members in
  let ours = if ours = [] then [] else peers_begin :: ours @ [ peers_end ] in
  if kept <> [] || ours <> [] || Sys.file_exists file then begin
    if not (Sys.file_exists Ipc_disc.dir) then Sys.mkdir Ipc_disc.dir 0o755;
    Out_channel.with_open_bin file (fun oc ->
        List.iter (fun l -> output_string oc (l ^ "\n")) (kept @ ours))
  end

(* {1 the commands} *)

let join ?(say = fun (_ : string) -> ()) code hub =
  let code = match normal_code code with
    | Some c -> c | None -> fail "a code is 12 letters and digits (K7QM-2XRF-9TBD)" in
  if Sys.file_exists conf_file then
    fail (conf_file ^ " is there: this machine is in a network already (net leave first)");
  let name = String.lowercase_ascii (Ipcd.my_name ()) in
  let u = call (Net.Udp_bind 0) in
  call (Net.Set_timeout (u, 2000));
  let hub = find_hub u hub in
  say (Printf.sprintf "joining through %s as %s..." hub name);
  let w = code_w code in
  let x = mod_big_int (Poly1305.le (Ssh_wire.random 64) 0 64) C.l in
  let pa = C.encode (C.add_pt (C.mul_pt w (Lazy.force spake_m)) (C.mul_pt x C.base)) in
  let r = exchange u hub (Json.Object [ "t", Json.String "join1"; "v", Json.Number 1.;
                                       "id", Json.String (String.sub code 0 2);
                                       "name", Json.String name; "pA", Json.String (b64 pa) ]) in
  let pb = unb64 (str "pB" r) in
  let k = match point pb with
    | None -> fail "the hub's pB is not a point of the group"
    | Some p ->
      let k = C.mul_pt (mult_int_big_int 8 x)
          (C.add_pt p (neg (C.mul_pt w (Lazy.force spake_n)))) in
      if is_zero k then fail "a bad pB" else k in
  let box, ca, cb = spake_keys name hub_identity pa pb k w in
  if not (Poly1305.equal (unb64 (str "cB" r)) cb) then
    fail "the hub does not know this code (mistyped, used, or older than 10 minutes)";
  let seed = Bytes.of_string (Ssh_wire.random 32) in
  Bytes.set seed 0 (Char.chr (Char.code (Bytes.get seed 0) land 248));
  Bytes.set seed 31 (Char.chr (Char.code (Bytes.get seed 31) land 127 lor 64));
  let priv = Bytes.to_string seed in
  let inner = Json.to_string (Json.Object [ "key", Json.String (b64 (C.x25519_public priv));
                                            "ipc", Json.String (my_ipc ()) ]) in
  let r = exchange u hub (Json.Object [ "t", Json.String "join3"; "id", Json.String (String.sub code 0 2);
                                       "cA", Json.String (b64 ca);
                                       "box", Json.String (b64 (seal box 0 inner)) ]) in
  (try call (Net.Close u) with _ -> ());
  let j = match open_ box 1 (unb64 (str "box" r)) with
    | Some s -> (try Json.of_string s with Json.Error _ -> fail "a bad answer")
    | None -> fail "a bad answer (its box)" in
  let address = str "address" j in
  Out_channel.with_open_bin conf_file (fun oc ->
      Printf.fprintf oc "# net join (%s): this machine in the MyNOS network\n\
                         [Interface]\nPrivateKey = %s\nAddress = %s\n\n\
                         [Peer]\n# the hub, %s\nPublicKey = %s\nEndpoint = %s:%d\n\
                         AllowedIPs = 10.77.0.0/24\nPersistentKeepalive = 25\n"
        name (b64 priv) address (str "hub_address" j) (str "hub_key" j) hub (!hub_port - 1));
  write_hosts (members_of j);
  write_peers (members_full j);
  say (Printf.sprintf "%s is %s in the network; its members in %s" name address hosts_file);
  call (Net.Wg_up (In_channel.with_open_bin conf_file In_channel.input_all));
  name, address

(* a command to the hub, over the tunnel: its answer, or Failure *)
let ask_hub fields =
  let n = Net.connect () in
  let fail m = failwith ("the hub (10.77.0.1): " ^ m) in
  let s = try Net.call n (Net.Connect ("10.77.0.1", join_port))
    with e -> fail (message_of e ^ " (wg0 up? net join first)") in
  Fun.protect ~finally:(fun () -> try Net.call n (Net.Close s) with _ -> ()) (fun () ->
      Net.call n (Net.Set_timeout (s, 10000));
      ignore (Net.call n (Net.Send (s, Json.to_string (Json.Object fields) ^ "\n")));
      let b = Buffer.create 1024 in
      let rec read () =
        match Net.call n (Net.Recv (s, 4096)) with
        | "" -> ()
        | d -> Buffer.add_string b d; if not (String.contains d '\n') then read ()
        | exception e -> fail (message_of e) in
      read ();
      match Json.of_string (Buffer.contents b) with
      | j when str "error" j <> "" -> failwith ("the hub says: " ^ str "error" j)
      | j -> j
      | exception Json.Error _ -> fail "a bad answer")

let ask fields = try ask_hub fields with Failure m -> fail m

(* {1 for the window too} *)

let joined () = Sys.file_exists conf_file

(* a key's value in /disk/wg0.conf ("" none) *)
let conf_value key =
  List.fold_left (fun acc line ->
      match String.index_opt line '=' with
      | Some i when String.lowercase_ascii (String.trim (String.sub line 0 i)) = key ->
        String.trim (String.sub line (i + 1) (String.length line - i - 1))
      | _ -> acc) "" (read_lines conf_file)

(* the members as /disk/hosts has them (no network) *)
let local_members () =
  let rec inside acc = function
    | [] -> List.rev acc
    | l :: _ when l = hosts_end -> List.rev acc
    | l :: rest ->
      (match String.split_on_char ' ' l with
       | addr :: _ :: name :: _ -> inside ((name, addr) :: acc) rest
       | _ -> inside acc rest) in
  let rec find = function
    | [] -> [] | l :: rest when l = hosts_begin -> inside [] rest | _ :: rest -> find rest in
  find (read_lines hosts_file)

let invite () = str "code" (ask_hub [ "t", Json.String "invite" ])

let members () =
  let j = ask_hub [ "t", Json.String "members"; "ipc", Json.String (my_ipc ()) ] in
  let ms = members_of j in
  write_hosts ms;
  write_peers (members_full j);
  ms

let remove name =
  ignore (ask_hub [ "t", Json.String "remove"; "name", Json.String name ]);
  ignore (members ())

(* out of the network; Some warning when the hub was not told *)
let leave () =
  let warning = try ignore (ask_hub [ "t", Json.String "leave" ]); None
    with Failure m -> Some (m ^ " (left here only)") in
  (try Net.call (Net.connect ()) Net.Wg_down with _ -> ());
  (try Sys.remove conf_file with Sys_error _ -> ());
  write_hosts [];
  write_peers [];
  warning

(* the window (net_window.ml sets it) *)
let window = ref (fun () -> die "no window here")

let main args =
  try match args with
    | [ "join"; code ] | [ "join"; code; _ ] ->
      let hub = match args with [ _; _; h ] -> Some h | _ -> None in
      ignore (join ~say:(fun m -> print_endline ("net: " ^ m)) code hub);
      print_string (call Net.Wg_show)
    | [ "invite" ] ->
      let c = invite () in
      Printf.printf "%s\n(for 10 minutes, once: on the other machine, net join %s)\n" c c
    | [ "members" ] -> List.iter (fun (name, addr) -> Printf.printf "%-12s %s\n" addr name) (members ())
    | [ "remove"; name ] -> remove name
    | [ "leave" ] ->
      (match leave () with Some w -> prerr_endline ("net: " ^ w) | None -> ());
      print_endline "net: out of the network (wg0 down, /disk/wg0.conf deleted)"
    | [ "window" ] -> !window ()
    | _ ->
      prerr_endline "usage: net join CODE [HUB[:PORT]] | net invite | net members | net remove NAME | net leave | net window";
      exit 2
  with Failure m -> die m
