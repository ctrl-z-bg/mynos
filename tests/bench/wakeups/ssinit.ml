(* wake-ups under load: four kinds of rendezvous at once, each round timed by
   its own program; a round that never ends is the lost one *)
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
  let sh s = Mynos.spawn "bin/busybox" [| "sh"; "-c"; s |] in
  let each = Array.make 4 0. in
  let t0 = Mynos.uptime () and rounds = ref 0 and worst = ref 0. in
  while Mynos.uptime () -. t0 < 55. do
    let u = Mynos.uptime () in
    let l = [
      sh (bb ^ "seq 1500 | " ^ bb ^ "dd bs=1 2>/dev/null | " ^ bb ^ "md5sum > /tmp/a" ^ string_of_int (!rounds mod 3));
      sh ("i=0; while [ $i -lt 40 ]; do " ^ bb ^ "echo a | " ^ bb ^ "cat > /tmp/z; i=$((i+1)); done");
      sh ("i=0; while [ $i -lt 5 ]; do " ^ bb ^ "sleep 0.01; i=$((i+1)); done");
      Mynos.spawn "ocamlrun" [| "ocamlrun"; "pp.byte" |] ] in
    List.iteri (fun i p -> 
        (match Mynos.wait p with
         | Mynos.Exited 0 -> ()
         | _ -> print_endline "pipes: FAIL a program ended badly");
        let d = Mynos.uptime () -. u in
        if d > each.(i) then each.(i) <- d) l;
    incr rounds;
    let d = Mynos.uptime () -. u in
    if d > !worst then worst := d
  done;
  ignore (Mynos.wait (sh (bb ^ "md5sum /tmp/a0 /tmp/a1 /tmp/a2 | " ^ bb ^ "cut -c1-32 | " ^ bb ^ "uniq -c")));
  print_endline (Printf.sprintf "pipes: %d rounds, the longest %.2f s, the mean %.2f" !rounds !worst ((Mynos.uptime () -. t0) /. float !rounds));
  print_endline (Printf.sprintf "pipes: rounds' worst, after dd %.2f, 40 pipes %.2f, sleeps %.2f, domains %.2f" each.(0) each.(1) each.(2) each.(3));
  print_endline "pipes: over"
