let rec up name n = match Mynos.lookup name with
  | _ -> true
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; up name (n - 1)
  | exception Mynos.Error _ -> false
let bb = "/bin/busybox "
let prog = "for (b = 2; b <= 24; ++b) { if (b == 10) continue; s = b * b; print \\\"obase = \\\", b, \\\"\\\\n\\\"; for (i = 0; i <= s; ++i) { i; print \\\"0.\\\", i, \\\"\\\\n\\\"; print \\\"1.\\\", i, \\\"\\\\n\\\"; print i, \\\".\\\", i, \\\"\\\\n\\\" } }"
let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (up "mount" 100);
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "tmpfs.byte" |]);
  ignore (up "tmpfs" 100);
  let run s = ignore (Mynos.wait (Mynos.spawn "bin/busybox" [| "sh"; "-c"; s |])) in
  let timed k s =
    let u = Mynos.uptime () in run s;
    print_endline (Printf.sprintf "pipes: %-12s %.3f s" k (Mynos.uptime () -. u)) in
  run ("echo \"" ^ prog ^ "\" > /tmp/p");
  ignore (Mynos.wait (Mynos.spawn "kcount" [| "kcount"; "true" |]));
  for _ = 1 to 3 do
    timed "bc|bc|md5" (bb ^ "bc < /tmp/p | " ^ bb ^ "bc | " ^ bb ^ "md5sum > /tmp/m");
    timed "seq|dd|wc" (bb ^ "seq 5000 | " ^ bb ^ "dd bs=1 2>/dev/null | " ^ bb ^ "wc -l > /tmp/w");
    timed "100 pipes" ("i=0; while [ $i -lt 100 ]; do " ^ bb ^ "echo a | " ^ bb ^ "cat > /tmp/z; i=$((i+1)); done");
    timed "bc>file" (bb ^ "bc < /tmp/p > /tmp/x")
  done;
  ignore (Mynos.wait (Mynos.spawn "bench" [| "bench"; "/bench" |]));
  print_endline "pipes: over"
