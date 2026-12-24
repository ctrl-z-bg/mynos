(* tests/bench/pipes, in a boot of its own (tools/bench-pipes.sh): each case,
   and the share of the processor of each process while it ran *)
let rec up name n = match Mynos.lookup name with
  | _ -> true
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; up name (n - 1)
  | exception Mynos.Error _ -> false

let cases = [ "fstat"; "write"; "read"; "self"; "pipe"; "pipe+20"; "pipe3" ]

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (up "mount" 100);
  let tmpfs = Mynos.spawn "ocamlrun" [| "ocamlrun"; "tmpfs.byte" |] in
  ignore (up "tmpfs" 100);
  Mynos.sleep 1.;
  let ticks pid = let s = Mynos.process_stats pid in s.Mynos.cpu_ticks, s.Mynos.clock_ticks in
  List.iter (fun k ->
      let t0, c0 = ticks tmpfs and i0, _ = ticks 0 in
      ignore (Mynos.wait (Mynos.spawn "pipes" [| "pipes"; k |]));
      let t1, c1 = ticks tmpfs and i1, _ = ticks 0 in
      let share a = 100 * a / max 1 (c1 - c0) in
      print_endline (Printf.sprintf "pipes: %-8s tmpfs %d%%, idle %d%% of %d ticks" k (share (t1 - t0)) (share (i1 - i0)) (c1 - c0)))
    cases;
  print_endline "pipes: over"
