(* Euterpe's effects, checked on the host (make test): each against what
   it must do *)
let failures = ref 0
let check name ok = if not ok then begin incr failures; Printf.printf "FAIL %s\n%!" name end
let rate = 48000
let sine ?(amp = 1.) hz n = Array.init (2 * n) (fun i -> amp *. sin (2. *. Float.pi *. hz *. float (i / 2) /. float rate))
let peak a from = let m = ref 0. in Array.iteri (fun i v -> if i >= 2 * from then m := Float.max !m (Float.abs v)) a; !m
let db = Fx.to_db
let run k v a = let s = Fx.make rate k in Fx.process rate k v s a (Array.length a / 2); a

(* the analyser: a full-scale sine on a bin reads 0 dB there, far below elsewhere *)
let () =
  let n = 4096 in
  let x = Array.init n (fun i -> sin (2. *. Float.pi *. 100. *. float i /. float n)) in
  let d = Spectrum.db x in
  Printf.printf "%s spectrum: a full-scale sine %.2f dB on its bin, %.1f dB 20 bins off\n"
    (if Float.abs d.(100) < 0.05 && d.(120) < -100. then "ok  " else "FAIL") d.(100) d.(120);
  if not (Float.abs d.(100) < 0.05 && d.(120) < -100.) then exit 1

let () =
  (* EQ: a peak of +6 dB at 1 kHz *)
  let v = Fx.defaults Fx.Eq in
  for b = 0 to Fx.eq_bands - 1 do v.(4 * b) <- 0. done;
  v.(0) <- 2.; v.(1) <- 1000.; v.(2) <- 6.; v.(3) <- 1.;
  let q = Fx.bq () in
  Fx.design q (float rate) 2. 1000. 6. 1.;
  check (Printf.sprintf "eq: +6 dB at 1 kHz (%.2f)" (Fx.response q (float rate) 1000.)) (Float.abs (Fx.response q (float rate) 1000. -. 6.) < 0.05);
  check (Printf.sprintf "eq: flat at 100 Hz (%.2f)" (Fx.response q (float rate) 100.)) (Float.abs (Fx.response q (float rate) 100.) < 0.3);
  let out = run Fx.Eq v (sine ~amp:0.25 1000. 24000) in
  check (Printf.sprintf "eq: a 1 kHz sine 6 dB louder (%.2f)" (db (peak out 12000) -. db 0.25)) (Float.abs (db (peak out 12000) -. db 0.25 -. 6.) < 0.1);
  (* a high pass at 200 Hz: 50 Hz far down *)
  Fx.design q (float rate) 4. 200. 0. 0.707;
  check (Printf.sprintf "eq: a high pass, 50 Hz down (%.1f)" (Fx.response q (float rate) 50.)) (Fx.response q (float rate) 50. < -20.);
  (* compressor: threshold -20, 4:1, no knee: -8 dBFS in, -17 out *)
  let v = Fx.defaults Fx.Compressor in
  v.(0) <- -20.; v.(1) <- 4.; v.(2) <- 0.; v.(3) <- 1.; v.(4) <- 50.; v.(5) <- 0.; v.(6) <- 0.;
  let out = run Fx.Compressor v (sine ~amp:(Fx.db_to (-8.)) 1000. 48000) in
  let got = db (peak out 36000) in
  check (Printf.sprintf "compressor: -8 dB in, -17 out (%.2f)" got) (Float.abs (got +. 17.) < 0.5);
  let quiet = run Fx.Compressor v (sine ~amp:(Fx.db_to (-30.)) 1000. 48000) in
  check "compressor: below the threshold, untouched" (Float.abs (db (peak quiet 36000) +. 30.) < 0.05);
  (* limiter: +6 dB of peaks over a -1 dB ceiling, never passed *)
  let v = Fx.defaults Fx.Limiter in
  v.(0) <- -1.; v.(1) <- 0.;
  let loud = Array.init (2 * 48000) (fun i -> let f = i / 2 in (if f mod 4800 < 10 then 2.0 else 0.3) *. sin (float f *. 0.05)) in
  let out = run Fx.Limiter v loud in
  check (Printf.sprintf "limiter: never over its ceiling (%.4f dB)" (db (peak out 0))) (peak out 0 <= Fx.db_to (-1.) +. 1e-12);
  check "limiter: the quiet parts' level kept" (peak (Array.sub out 48000 4000) 0 > 0.25);
  (* reverb: an impulse, a tail that fades *)
  let v = Fx.defaults Fx.Reverb in
  v.(3) <- 1.;
  let imp = Array.make (2 * rate * 3) 0. in
  imp.(0) <- 1.; imp.(1) <- 1.;
  let out = run Fx.Reverb v imp in
  let energy a b = let e = ref 0. in for i = 2 * a to 2 * b - 1 do e := !e +. out.(i) *. out.(i) done; !e in
  let e1 = energy (rate / 10) (rate / 2) and e2 = energy (2 * rate) (rate * 3) in
  check (Printf.sprintf "reverb: a tail (%.2e), fading (%.2e)" e1 e2) (e1 > 1e-4 && e2 < e1 /. 10.);
  (* delay: an echo at its time *)
  let v = Fx.defaults Fx.Delay in
  v.(0) <- 100.; v.(1) <- 0.; v.(2) <- 20000.; v.(3) <- 0.5;
  let imp = Array.make (2 * rate) 0. in
  imp.(0) <- 1.; imp.(1) <- 1.;
  let out = run Fx.Delay v imp in
  check (Printf.sprintf "delay: the echo 100 ms later (%.3f)" out.(2 * 4800)) (Float.abs (out.(2 * 4800) -. 0.5) < 0.01 && Float.abs out.(2 * 4700) < 1e-9);
  (* width 0: mono *)
  let v = [| 0. |] in
  let st = Array.init 2000 (fun i -> if i mod 2 = 0 then sin (float i) else cos (float i)) in
  let out = run Fx.Width v st in
  check "width 0: the sides equal" (let ok = ref true in for f = 0 to 999 do if Float.abs (out.(2 * f) -. out.(2 * f + 1)) > 1e-12 then ok := false done; !ok);
  (* every effect twice from a fresh state: the same samples (a render is what was heard) *)
  List.iter (fun k ->
      let v = Fx.defaults k in
      let input () = Array.init (2 * 20000) (fun i -> 0.4 *. sin (float i *. 0.013) +. 0.2 *. sin (float i *. 0.0041)) in
      let a = run k v (input ()) and b = run k v (input ()) in
      check ("deterministic: " ^ Fx.name k) (a = b))
    Fx.kinds;
  if !failures = 0 then print_endline "euterpe fx: all checks passed"
  else (Printf.printf "euterpe fx: %d failed\n" !failures; exit 1)
