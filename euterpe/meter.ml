(* Euterpe's meters (doc/decisions/daw.md): sample peak, RMS, and loudness
   as ITU-R BS.1770-4 and EBU R128 say: the K-weighting (its two filters
   for any rate, as libebur128 computes them), momentary (400 ms),
   short-term (3 s), integrated (gated at -70 LUFS and 10 LU below);
   true peak, the signal 4 times oversampled (a windowed sinc, 12 taps a
   phase, as libebur128's), the overs between samples seen.
   Stereo, fed in blocks. No input or output here. *)

type biquad = { b0 : float; b1 : float; b2 : float; a1 : float; a2 : float;
                mutable x1 : float; mutable x2 : float; mutable y1 : float; mutable y2 : float }

let step q x =
  let y = q.b0 *. x +. q.b1 *. q.x1 +. q.b2 *. q.x2 -. q.a1 *. q.y1 -. q.a2 *. q.y2 in
  q.x2 <- q.x1; q.x1 <- x; q.y2 <- q.y1; q.y1 <- y; y

let biquad (b0, b1, b2) (a1, a2) = { b0; b1; b2; a1; a2; x1 = 0.; x2 = 0.; y1 = 0.; y2 = 0. }

(* the K-weighting's two stages at [rate]: a high shelf (+4 dB) and a
   high-pass (RLB) *)
let k_filters rate =
  let rate = float rate in
  let f0 = 1681.974450955533 and g = 3.999843853973347 and q = 0.7071752369554196 in
  let k = tan (Float.pi *. f0 /. rate) in
  let vh = 10. ** (g /. 20.) in
  let vb = vh ** 0.4996667741545416 in
  let a0 = 1. +. k /. q +. k *. k in
  let shelf = biquad ((vh +. vb *. k /. q +. k *. k) /. a0, 2. *. (k *. k -. vh) /. a0, (vh -. vb *. k /. q +. k *. k) /. a0)
      (2. *. (k *. k -. 1.) /. a0, (1. -. k /. q +. k *. k) /. a0) in
  let f0 = 38.13547087602444 and q = 0.5003270373238773 in
  let k = tan (Float.pi *. f0 /. rate) in
  let a0 = 1. +. k /. q +. k *. k in
  let hp = biquad (1., -2., 1.) (2. *. (k *. k -. 1.) /. a0, (1. -. k /. q +. k *. k) /. a0) in
  (shelf, hp)

type t = {
  rate : int;
  sub : int;                         (* frames in 100 ms *)
  fl : biquad * biquad; fr : biquad * biquad;
  mutable acc : float;               (* the 100 ms block's K-weighted energy so far *)
  mutable acc_n : int;
  ring : float array;                (* the last 30 blocks of 100 ms: their energy *)
  mutable ring_n : int;              (* how many there were, in all *)
  mutable blocks : float array;      (* every 400 ms block's mean energy (100 ms apart): integrated *)
  mutable nblocks : int;
  mutable peak_l : float; mutable peak_r : float;   (* since [reset_peaks] (a display may let them fall) *)
  mutable max_pk : float;                           (* the highest of both, since [reset_peaks]: held *)
  mutable sq : float; mutable sq_n : int;           (* RMS: since [reset_peaks] *)
  hist_l : float array; hist_r : float array;       (* the last 12 samples, for true peak *)
  mutable hw : int;
  mutable tp : float;                               (* true peak, linear: since [reset_peaks] *)
}

(* the interpolator: 4 phases of 12 taps, a Hann-windowed sinc *)
let taps = 12
let phases = 4
let interp =
  let n = taps * phases in
  Array.init phases (fun ph ->
      Array.init taps (fun k ->
          let i = k * phases + ph in
          let x = float i -. float (n - 1) /. 2. in
          let sinc = if Float.abs x < 1e-9 then 1. else sin (Float.pi *. x /. float phases) /. (Float.pi *. x /. float phases) in
          let w = 0.5 *. (1. -. cos (2. *. Float.pi *. (float i +. 0.5) /. float n)) in
          sinc *. w))
(* each phase summing to 1: a DC level kept *)
let () = Array.iter (fun c -> let s = Array.fold_left ( +. ) 0. c in Array.iteri (fun k v -> c.(k) <- v /. s) c) interp

let create rate =
  { rate; sub = rate / 10; fl = k_filters rate; fr = k_filters rate; acc = 0.; acc_n = 0;
    ring = Array.make 30 0.; ring_n = 0; blocks = Array.make 1024 0.; nblocks = 0;
    peak_l = 0.; peak_r = 0.; max_pk = 0.; sq = 0.; sq_n = 0;
    hist_l = Array.make taps 0.; hist_r = Array.make taps 0.; hw = 0; tp = 0. }

let reset m =
  let (a, b), (c, d) = (m.fl, m.fr) in
  List.iter (fun q -> q.x1 <- 0.; q.x2 <- 0.; q.y1 <- 0.; q.y2 <- 0.) [ a; b; c; d ];
  m.acc <- 0.; m.acc_n <- 0; m.ring_n <- 0; m.nblocks <- 0;
  m.peak_l <- 0.; m.peak_r <- 0.; m.max_pk <- 0.; m.sq <- 0.; m.sq_n <- 0;
  Array.fill m.hist_l 0 taps 0.; Array.fill m.hist_r 0 taps 0.; m.tp <- 0.

let reset_peaks m = m.peak_l <- 0.; m.peak_r <- 0.; m.max_pk <- 0.; m.sq <- 0.; m.sq_n <- 0; m.tp <- 0.

let mean_of_last m k =
  let k = min k m.ring_n in
  if k = 0 then 0.
  else begin
    let s = ref 0. in
    for i = 1 to k do s := !s +. m.ring.((m.ring_n - i) mod 30) done;
    !s /. float k
  end

let sub_block_done m =
  m.ring.(m.ring_n mod 30) <- m.acc /. float m.sub;
  m.ring_n <- m.ring_n + 1;
  m.acc <- 0.; m.acc_n <- 0;
  if m.ring_n >= 4 then begin
    if m.nblocks = Array.length m.blocks then begin
      let b = Array.make (2 * m.nblocks) 0. in
      Array.blit m.blocks 0 b 0 m.nblocks; m.blocks <- b
    end;
    m.blocks.(m.nblocks) <- mean_of_last m 4;
    m.nblocks <- m.nblocks + 1
  end

(* [n] stereo frames of [a] (L R interleaved, from [at]) measured *)
let feed m (a : float array) at n =
  let (s1, h1), (s2, h2) = (m.fl, m.fr) in
  for f = 0 to n - 1 do
    let l = a.(at + 2 * f) and r = a.(at + 2 * f + 1) in
    let al = Float.abs l and ar = Float.abs r in
    if al > m.peak_l then m.peak_l <- al;
    if ar > m.peak_r then m.peak_r <- ar;
    if al > m.max_pk then m.max_pk <- al;
    if ar > m.max_pk then m.max_pk <- ar;
    m.sq <- m.sq +. (l *. l +. r *. r) /. 2.;
    m.sq_n <- m.sq_n + 1;
    (* true peak: the 4 interpolated points of this sample's span *)
    m.hist_l.(m.hw) <- l; m.hist_r.(m.hw) <- r;
    m.hw <- (m.hw + 1) mod taps;
    (* (only near the true peak so far: between samples the signal rises
       some 3 dB above them at most, so a sample and its neighbours more
       than 3.5 dB below cannot make a new one) *)
    let near = 1.5 *. Float.max (Float.max al ar)
        (let j = (m.hw + taps - 7) mod taps in Float.max (Float.abs m.hist_l.(j)) (Float.abs m.hist_r.(j))) in
    if near >= m.tp then
    for ph = 0 to phases - 1 do
      let c = interp.(ph) in
      let yl = ref 0. and yr = ref 0. in
      for k = 0 to taps - 1 do
        let j = (m.hw + taps - 1 - k) mod taps in
        yl := !yl +. c.(k) *. m.hist_l.(j);
        yr := !yr +. c.(k) *. m.hist_r.(j)
      done;
      let v = Float.max (Float.abs !yl) (Float.abs !yr) in
      if v > m.tp then m.tp <- v
    done;
    if al > m.tp then m.tp <- al;
    if ar > m.tp then m.tp <- ar;
    let kl = step h1 (step s1 l) and kr = step h2 (step s2 r) in
    m.acc <- m.acc +. kl *. kl +. kr *. kr;
    m.acc_n <- m.acc_n + 1;
    if m.acc_n = m.sub then sub_block_done m
  done

let lufs_of e = if e <= 0. then neg_infinity else -0.691 +. 10. *. log10 e

let momentary m = if m.ring_n < 4 then neg_infinity else lufs_of (mean_of_last m 4)
let short_term m = if m.ring_n < 30 then neg_infinity else lufs_of (mean_of_last m 30)

let integrated m =
  let sum_over gate =
    let s = ref 0. and k = ref 0 in
    for i = 0 to m.nblocks - 1 do
      if lufs_of m.blocks.(i) > gate then (s := !s +. m.blocks.(i); incr k)
    done;
    if !k = 0 then None else Some (!s /. float !k) in
  match sum_over (-70.) with
  | None -> neg_infinity
  | Some e -> (match sum_over (lufs_of e -. 10.) with Some e -> lufs_of e | None -> neg_infinity)

let db x = if x <= 0. then neg_infinity else 20. *. log10 x
let peak_db m = db m.max_pk
let true_peak_db m = db m.tp
let rms_db m = if m.sq_n = 0 then neg_infinity else 10. *. log10 (m.sq /. float m.sq_n)
