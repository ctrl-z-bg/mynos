(* tm COMMAND...: the command run (through sh -c, as system(3) does in
   MyNOS), and its time and status printed: MyNOS's sh has no time.
   Part of the native toolchain (tools/build-toolchain-mynos.sh). *)
let () =
  let cmd = String.concat " " (List.tl (Array.to_list Sys.argv)) in
  let t0 = Unix.gettimeofday () in
  let r = Sys.command cmd in
  Printf.printf "tm: %.2f s, status %d: %s\n%!" (Unix.gettimeofday () -. t0) r cmd
