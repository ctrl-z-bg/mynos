(* nettools' ipc_disc.ml on the host (tests/nettools/run.sh): the
   datagrams ipcd broadcasts and sends to pair (doc/decisions/remote-ipc.md,
   phase 1b), the code both machines show, the lines of /etc/ipc/peers.
   Prints "disctest: ok NAME" or "disctest: FAIL NAME", then
   "disctest: done N failed". *)

let failed = ref 0
let check name ok =
  Printf.printf "disctest: %s %s\n%!" (if ok then "ok" else "FAIL") name;
  if not ok then incr failed

let () =
  let a = Ssh_keys.generate ~comment:"a" and b = Ssh_keys.generate ~comment:"b" in
  let d = { Ipc_disc.kind = Ipc_disc.Here; name = "pi400"; ssh_port = 22; pub = a.pub; files = [] } in
  let enc ?(group = None) ?(seed = a.seed) d = Ipc_disc.encode ~group ~seed d in
  check "round trip" (Ipc_disc.decode ~group:None (enc d) = Ok d);
  let p = { d with kind = Ipc_disc.Pair; ssh_port = 2222 } in
  check "a pairing, another port" (Ipc_disc.decode ~group:None (enc p) = Ok p);
  (* signed by another key than the one it carries *)
  check "a forged signature" (Result.is_error (Ipc_disc.decode ~group:None (enc ~seed:b.seed d)));
  (* one byte changed: the name *)
  let s = Bytes.of_string (enc d) in
  let i = 4 + String.length Ipc_disc.magic + 4 + 4 + 4 in
  Bytes.set s i 'q';
  check "a changed name" (Result.is_error (Ipc_disc.decode ~group:None (Bytes.to_string s)));
  check "garbage" (Result.is_error (Ipc_disc.decode ~group:None "hello"));
  check "a bad name" (Result.is_error
                        (Ipc_disc.decode ~group:None (enc { d with name = "a b" })));
  (* groups *)
  let g = Some ("aula-3", "secret") in
  let gd = enc ~group:g d in
  check "a group's, in the group" (Ipc_disc.decode ~group:g gd = Ok d);
  check "a group's, without a group" (Result.is_error (Ipc_disc.decode ~group:None gd));
  check "no group's, in a group" (Result.is_error (Ipc_disc.decode ~group:g (enc d)));
  check "another group's" (Result.is_error
                             (Ipc_disc.decode ~group:(Some ("aula-4", "secret")) gd));
  check "the group's name, another secret"
    (Result.is_error (Ipc_disc.decode ~group:(Some ("aula-3", "guess")) gd));
  (* the code *)
  let c = Ipc_disc.code a.pub b.pub in
  check "the code is the same both ways" (c = Ipc_disc.code b.pub a.pub);
  check "the code: six digits" (String.length c = 7 && c.[3] = ' ');
  check "another pair, another code" (c <> Ipc_disc.code a.pub a.pub);
  (* peers' lines *)
  let pa = { Ipc_disc.pname = "pi400"; key = Some a.pub; host = Some "192.168.1.40";
             ssh_port = Some 2222; user = None } in
  check "a trusted line" (Ipc_disc.peer_of_line (Ipc_disc.peer_line pa) = Some pa);
  let pk = { pa with host = None; ssh_port = None } in
  check "a trusted line, no address" (Ipc_disc.peer_of_line (Ipc_disc.peer_line pk) = Some pk);
  check "phase 1's line" (Ipc_disc.peer_of_line "self 127.0.0.1 22 root  # me"
                          = Some { Ipc_disc.pname = "self"; key = None; host = Some "127.0.0.1";
                                   ssh_port = Some 22; user = Some "root" });
  check "a comment" (Ipc_disc.peer_of_line "  # nothing" = None);
  check "a bad key" (Ipc_disc.peer_of_line "x ssh-ed25519 !!!" = None);
  Printf.printf "disctest: done %d failed\n%!" !failed;
  if !failed > 0 then exit 1
