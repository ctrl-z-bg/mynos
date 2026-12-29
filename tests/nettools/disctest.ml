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
  let d = { Ipc_disc.kind = Ipc_disc.Here; name = "pi400"; ssh_port = 22; pub = a.pub; files = []; hash = ""; number = "" } in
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
  (* a pairing: two sides, and what goes from one to the other; [between] may change it *)
  let open Ipc_disc in
  let n c = String.make 32 c in
  let dg (k : Ssh_keys.key) name (kind, hash, number) = { d with kind; name; pub = k.pub; hash; number } in
  let begin_ (k : Ssh_keys.key) who number = pairing ~who ~key:k.pub ~number in
  let pass ?(now = 0.) from_k name from to_ = List.iter (fun x -> pair_heard to_ ~now "addr" (dg from_k name x)) (pair_says from) in
  let code_of p = match pair_state p ~now:0. with `Code (c, _) -> Some c | _ -> None in
  let ended p = match pair_state p ~now:0. with `Ended _ -> true | _ -> false in
  let pa = begin_ a "b" (n '1') and pb = begin_ b "a" (n '2') in
  List.iter (fun x -> check "commit and reveal: round trip" (decode ~group:None (enc (dg a "a" x)) = Ok (dg a "a" x)))
    [ Commit, n 'h', ""; Commit, n 'h', n 'o'; Reveal, n 'h', n 'r' ];
  let reveals p = List.exists (fun (k, _, _) -> k = Reveal) (pair_says p) in
  (* what goes to and fro, [t] times each way *)
  let talk ?(t = 3) ka pa kb pb = for _ = 1 to t do pass ka "a" pa pb; pass kb "b" pb pa done in
  check "a short number" (Result.is_error (decode ~group:None (enc (dg a "a" (Reveal, n 'h', "short")))));
  check "before the other binds itself, no number is said" (not (reveals pa));
  pass a "a" pa pb; check "nor to a commit that does not answer ours" (not (reveals pb));
  pass b "b" pb pa; check "who has a commit that answers ours reveals" (reveals pa);
  check "no code yet" (code_of pa = None && code_of pb = None);
  talk a pa b pb;
  check "the same code on both" (code_of pa <> None && code_of pa = code_of pb);
  check "it is this one (python/tests/test_pair.py has the same)"
    (code (n 'a', n '1') (n 'b', n '2') = code (n 'b', n '2') (n 'a', n '1') && code (n 'a', n '1') (n 'b', n '2') = "397 682");
  let again = begin_ a "b" (n '3') and pb' = begin_ b "a" (n '4') in
  talk a again b pb';
  check "another pairing, another code" (code_of again <> None && code_of again = code_of pb' && code_of again <> code_of pa);
  (* people in a hurry. What the first attempt still says is heard by the second *)
  let pa = begin_ a "b" (n '1') and pb = begin_ b "a" (n '2') in talk a pa b pb;
  let pb' = begin_ b "a" (n '4') in pass a "a" pa pb'; ignore (pair_says pb');
  let pa' = begin_ a "b" (n '3') in talk a pa' b pb';
  check "a late datagram of the pairing before: the same code, a new one" (code_of pa' <> None && code_of pa' = code_of pb' && code_of pa' <> code_of pa);
  pass a "a" pa pb'; check "and one that comes later still is nothing" (code_of pa' = code_of pb' && not (ended pb'));
  (* one begins again while the other is still asked about the first *)
  let pa = begin_ a "b" (n '1') and pb = begin_ b "a" (n '2') in talk a pa b pb;
  let pa' = begin_ a "b" (n '3') in pass b "b" pb pa'; check "no number for the pairing before" (not (reveals pa'));
  pass a "a" pa' pb; check "the other's first one is over" (ended pb);
  let pb' = begin_ b "a" (n '4') in talk a pa' b pb';
  check "and once it has begun again too, the same code" (code_of pa' <> None && code_of pa' = code_of pb');
  (* the one in the middle, m, who is b for a, with a key and numbers of its own *)
  let m = Ssh_keys.generate ~comment:"m" in
  let to_a = begin_ a "b" (n '5') in
  let first = begin_ m "a" (n '6') and second = begin_ m "a" (n '7') in
  (* (m answers: it has heard a's commit) *)
  let answering p to_ = pass a "a" to_ p; pass m "b" p to_; ignore (pair_says to_) in
  answering first to_a;
  pass m "b" second to_a; check "a second commit after our number is out: ended" (ended to_a);
  check "and it takes nobody's place" (to_a.theirs = Some (m.pub, bound m.pub (n '6')) && code_of to_a = None && pair_says to_a = []);
  let to_a = begin_ a "b" (n '5') in
  let first = begin_ m "a" (n '6') in answering first to_a; let h = match pair_says to_a with [ _; _ ] -> bound a.pub (n '5') | _ -> "" in
  pair_heard to_a ~now:0. "addr" (dg m "b" (Reveal, h, n '9')); check "a number that is not the one bound: ended" (ended to_a);
  let to_a = begin_ a "b" (n '5') in
  let first = begin_ m "a" (n '6') in answering first to_a;
  pair_heard to_a ~now:0. "addr" (dg b "b" (Reveal, h, n '6')); check "a reveal by another key is nothing" (code_of to_a = None && not (ended to_a));
  pair_heard to_a ~now:0. "addr" (dg m "b" (Reveal, n 'x', n '6')); check "nor one that answers another pairing" (code_of to_a = None && not (ended to_a));
  let to_a = begin_ a "b" (n '5') in
  pass m "b" first to_a; pass m "b" second to_a; check "before our number is out, the last commit counts" (not (ended to_a));
  let to_a = begin_ a "b" (n '5') in
  pair_heard to_a ~now:0. "addr" (dg m "b" (Pair, "", ""));
  check "commits withheld: first it is waited for" (pair_state to_a ~now:1. = `Waiting);
  check "then the whole key, never six digits" (pair_state to_a ~now:20. = `Before m.pub);
  pass ~now:21. m "b" first to_a; check "and a commit that comes late is a pairing as any" (pair_state to_a ~now:22. = `Waiting);
  let to_a = begin_ a "b" (n '5') in
  pair_heard to_a ~now:0. "addr" (dg b "b" (Pair, "", "")); (match pair_state to_a ~now:20. with `Before k -> pair_shown to_a k | _ -> ());
  let first = begin_ m "a" (n '6') in for _ = 1 to 3 do pass m "b" first to_a; pass a "a" to_a first done;
  check "what the person was asked about is what may be trusted" (Option.map fst to_a.shown = Some b.pub && code_of to_a <> None);
  let other = begin_ a "b" (n '5') in
  pass m "c" first other; check "another name's is not heard" (pair_state other ~now:0. = `Waiting && other.theirs = None);
  (* who is in the middle, with a machine on each side, cannot make the two codes agree *)
  let same = ref 0 in
  for i = 1 to 300 do
    let r c = Sha2.sha256 (Printf.sprintf "%c%d" c i) in
    let pa = begin_ a "b" (r 'a') and pb = begin_ b "a" (r 'b') and ma = begin_ m "a" (r 'x') and mb = begin_ m "b" (r 'y') in
    for _ = 1 to 3 do pass m "b" ma pa; pass a "a" pa ma; pass m "a" mb pb; pass b "b" pb mb done;
    if code_of pa = None || code_of pa = code_of pb then incr same
  done;
  check "300 times in the middle: never the same code" (!same = 0);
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
