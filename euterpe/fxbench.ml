(* fxbench: what Euterpe's effects cost on this machine: 10 s of stereo at
   48 kHz through each built-in effect (blocks of 256 frames, as playing),
   and through the time stretch; how many times faster than the sound
   itself. A native program for a board (tools/ocamlopt-mynos.sh):
     fxbench [SECONDS]                                  (10) *)
let rate = 48000
let () =
  let secs = if Array.length Sys.argv > 1 then float_of_string Sys.argv.(1) else 10. in
  let n = int_of_float (secs *. float rate) in
  Random.init 7;
  (* a mix of tones and noise, as music-like as a test needs *)
  let src = Array.init (2 * n) (fun i ->
      let t = float (i / 2) /. float rate in
      0.25 *. sin (2. *. Float.pi *. 110. *. t) +. 0.15 *. sin (2. *. Float.pi *. 1320. *. t +. float (i mod 2))
      +. 0.05 *. (Random.float 2. -. 1.)) in
  let block = 256 in
  let time f = let t = Unix.gettimeofday () in f (); Unix.gettimeofday () -. t in
  Printf.printf "fxbench: %.0f s of stereo at %d Hz, blocks of %d\n%!" secs rate block;
  let total = ref 0. in
  List.iter (fun k ->
      let v = Fx.defaults k in
      let st = Fx.make rate k in
      let a = Array.make (2 * block) 0. in
      let dt = time (fun () ->
          let f = ref 0 in
          while !f + block <= n do
            Array.blit src (2 * !f) a 0 (2 * block);
            Fx.process rate k v st a block;
            f := !f + block
          done) in
      total := !total +. dt;
      Printf.printf "  %-12s %7.1f x real time  (%.2f%% of a core)\n%!" (Fx.name k) (secs /. dt) (100. *. dt /. secs))
    (List.filter (function Fx.Plugin _ -> false | _ -> true) Fx.kinds);
  Printf.printf "  all of them in a row: %.1f x real time\n%!" (secs /. !total);
  let read s k = Array.init (2 * k) (fun i -> let f = s + i / 2 in if f < 0 || f >= n then 0. else src.(2 * f + i mod 2)) in
  let dt = time (fun () -> ignore (Stretch.run ~ch:2 ~frames:n ~ratio:1.5 ~read ~write:(fun _ _ -> ()) ())) in
  Printf.printf "  stretch x1.5  %7.1f x real time (seconds of input a second)\n%!" (secs /. dt)
