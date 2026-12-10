(* late: asks tmpfs something and takes the answer two seconds later. Stopped
   in between (kill -STOP), it must not keep tmpfs waiting: a service's answer
   to a stopped process stays in the channel (mynos-nxzl; run-tests.sh,
   sec_jobs) *)
let () =
  let ch = Mynos.connect (Mynos.lookup "tmpfs") in
  Mynos.send ch (Wire.to_string Wire.string "describe");
  Mynos.sleep 2.;
  let n = String.length (Mynos.recv ch) in
  print_endline (if n > 100 then "late: answered" else "late: FAIL")
