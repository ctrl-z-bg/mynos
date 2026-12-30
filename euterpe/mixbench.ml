(* what the mix costs on a board, and what several cores give (mynos-dchy.32):
   a project of 16 tracks with chains, two FX returns and a bus, rendered
   as an export renders it (Mix.render_range, blocks of 2048, and of 64 as
   with automation); EUTERPE_DOMAINS=N sets the domains. A native program
   (tools/build-aarch64.sh "make -C euterpe mixbench"), run on the board. *)
open Edit
let rate = 48000
let () =
  let secs = if Array.length Sys.argv > 1 then float_of_string Sys.argv.(1) else 20. in
  let tracks = if Array.length Sys.argv > 2 then int_of_string Sys.argv.(2) else 16 in
  let total = int_of_float (secs *. float rate) in
  let p = ref (empty rate) in
  let q, ret = add_bus ~name:"Reverb" !p in
  let q, _ = add_effect q (Some ret) Fx.Reverb in
  let q, dly = add_bus ~name:"Delay" q in
  let q, _ = add_effect q (Some dly) Fx.Delay in
  let q, drums = add_bus ~name:"Drums" q in
  let q, _ = add_effect q (Some drums) Fx.Compressor in
  p := q;
  let extra = [| Fx.Delay; Fx.Chorus; Fx.Exciter; Fx.Multiband; Fx.DeEsser; Fx.Imager; Fx.Limiter; Fx.Gate |] in
  for i = 0 to tracks - 1 do
    let q, t = add_track !p in
    let q, _ = add_clip q t ~source:(i + 1) ~src_start:0 ~len:total ~at:0 in
    let q, _ = add_effect q (Some t) Fx.Eq in
    let q, _ = add_effect q (Some t) Fx.Compressor in
    let q, _ = add_effect q (Some t) extra.(i mod Array.length extra) in
    let q = set_send q t ret 0.2 in
    let q = if i mod 3 = 0 then set_send q t dly 0.3 else q in
    let q = if i < 4 then set_send ~pre:true q t drums 1. else q in
    p := set_volume q t 0.3
  done;
  let p = !p in
  if Sys.getenv_opt "EUTERPE_HEAP" <> Some "default" then Pool.small_heap ();
  (* EUTERPE_MONO=1: the tracks' sources mono (mynos-dchy.73); and
     EUTERPE_STEREO_CHAINS=1 their chains run in stereo all the same, as before *)
  let mono = Sys.getenv_opt "EUTERPE_MONO" = Some "1" in
  if Sys.getenv_opt "EUTERPE_STEREO_CHAINS" = Some "1" then Mix.mono_chains := false;
  let read src start k =
    if mono then (Array.init k (fun i -> 0.5 *. sin (float ((start + i) * (src + 3)) *. 0.0011)), 1)
    else (Array.init (2 * k) (fun i -> let f = start + i / 2 in
      0.5 *. sin (float (f * (src + 3)) *. 0.0011 +. float (i land 1))), 2) in
  Printf.printf "mixbench: %d tracks (EQ, compressor, one more)%s, 2 FX returns, a bus; %.0f s; %d domains\n%!" tracks
    (if not mono then "" else if !Mix.mono_chains then ", mono" else ", mono in stereo chains") secs Pool.size;
  List.iter (fun block ->
      let t0 = Unix.gettimeofday () in
      let sum = ref 0. in
      Mix.render_range ~block p read 0 total (fun b n -> for i = 0 to 2 * n - 1 do sum := !sum +. Float.abs b.(i) done);
      let dt = Unix.gettimeofday () -. t0 in
      Printf.printf "  blocks of %4d: %6.2f s, %5.2f x real time (sum %.6e)\n%!" block dt (secs /. dt) !sum) [ 2048; 64 ]
