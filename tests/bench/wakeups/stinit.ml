let rec up name n = match Mynos.lookup name with
  | _ -> true
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; up name (n - 1)
  | exception Mynos.Error _ -> false
let bb = "/bin/busybox "
let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (up "mount" 100);
  ignore (Mynos.spawn "ocamlrun" [| "ocamlrun"; "tmpfs.byte" |]);
  ignore (up "tmpfs" 100);
  let run s = ignore (Mynos.wait (Mynos.spawn "bin/busybox" [| "sh"; "-c"; s |])) in
  let timed k s =
    let u = Mynos.uptime () in run s;
    print_endline (Printf.sprintf "pipes: %-12s %.3f s" k (Mynos.uptime () -. u)) in
  let b = "/bin/busybox /bin/busybox /bin/busybox /bin/busybox" in
  run (bb ^ "dd if=/dev/zero of=/tmp/z bs=1024 count=8192 2>/dev/null; " ^ bb ^ "gzip < /bin/busybox > /tmp/g");
  for _ = 1 to 4 do
    timed "zeros|gz|md5" (bb ^ "cat /tmp/z /tmp/z /tmp/z /tmp/z | " ^ bb ^ "gzip | " ^ bb ^ "md5sum > /tmp/m");
    timed "zeros|gz|gun" (bb ^ "cat /tmp/z /tmp/z | " ^ bb ^ "gzip | " ^ bb ^ "gunzip | " ^ bb ^ "md5sum > /tmp/m");
    timed "real|gz|md5" (bb ^ "cat " ^ b ^ " | " ^ bb ^ "gzip | " ^ bb ^ "md5sum > /tmp/m");
    timed "gun|gz|md5" ("for i in 1 2 3 4; do " ^ bb ^ "gunzip < /tmp/g; done | " ^ bb ^ "gzip | " ^ bb ^ "md5sum > /tmp/m");
    timed "gun|sha512" ("for i in 1 2 3 4 5 6 7 8; do " ^ bb ^ "gunzip < /tmp/g; done | " ^ bb ^ "sha512sum > /tmp/m");
    timed "gun|sort|uniq" (bb ^ "strings /bin/busybox | " ^ bb ^ "sort | " ^ bb ^ "uniq -c | " ^ bb ^ "sort -n > /tmp/m")
  done;
  print_endline "pipes: over"
