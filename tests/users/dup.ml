(* dup SECONDS: records as Euterpe does, with its own module (euterpe/duplex.ml):
   "dup: recording", "dup: N periods, ended: WHY" (tests/users/calls.py) *)
let () =
  match Duplex.open_ ~period:256 with
  | Error e -> Printf.printf "dup: refused: %s\n" e
  | Ok d ->
    Printf.printf "dup: recording at %d Hz\n%!" d.Duplex.rate;
    let until = Mynos.uptime () +. float_of_string Sys.argv.(1) in
    let seen = ref 0 in
    let rec go () =
      if Mynos.uptime () > until then "nobody" else
        match Duplex.wait d with
        | None -> Duplex.why_ended d
        | Some k ->
          while !seen < k do
            Bigarray.Array1.fill (Bigarray.Array1.sub d.Duplex.mem (Duplex.output_at d !seen) 512) 0.;
            Duplex.answer d !seen; incr seen
          done; go () in
    let why = go () in
    Duplex.close d;
    Printf.printf "dup: %d periods, ended: %s\n" !seen why
