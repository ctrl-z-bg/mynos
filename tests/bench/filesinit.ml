(* tests/bench/files, in a boot of its own (tools/bench-files.sh): each case
   with few files in /tmp, then with 10000 more, and tmpfs's share of the
   processor while it ran *)
let rec up name n = match Mynos.lookup name with
  | _ -> true
  | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.05; up name (n - 1)
  | exception Mynos.Error _ -> false

let cases = [ "fstat"; "stat"; "statdir"; "missing"; "list"; "open"; "create"; "mkdir"; "rename"; "pipe"; "space" ]

let () =
  ignore (Mynos.spawn ~ns:true "mountd" [| "mountd" |]);
  ignore (up "mount" 100);
  let tmpfs = Mynos.spawn "ocamlrun" [| "ocamlrun"; "tmpfs.byte" |] in
  ignore (up "tmpfs" 100);
  Mynos.sleep 1.;
  let ticks pid = let s = Mynos.process_stats pid in s.Mynos.cpu_ticks, s.Mynos.clock_ticks in
  let round () =
    List.iter (fun k ->
        let t0, c0 = ticks tmpfs in
        ignore (Mynos.wait (Mynos.spawn "files" [| "files"; k |]));
        let t1, c1 = ticks tmpfs in
        print_endline (Printf.sprintf "files: %-8s tmpfs %d%% of %d ticks" k (100 * (t1 - t0) / max 1 (c1 - c0)) (c1 - c0)))
      cases in
  print_endline "files: few files in /tmp";
  round ();
  ignore (Mynos.wait (Mynos.spawn "files" [| "files"; "fill"; "10000" |]));
  round ();
  print_endline "files: over"
