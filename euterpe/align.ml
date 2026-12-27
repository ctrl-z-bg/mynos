(* Euterpe's alignment of tracks recorded of one sound (mynos-dchy.27): the
   delay between two by GCC-PHAT, the cross-spectrum's phase alone, whose
   peak stays sharp in a room's reverberation; the plain correlation's
   sign there, the polarity. *)

(* the lag (frames) that best lines [y] up with [x]: [y] moved by it; the
   correlation's sign there; how far its peak stands above the rest *)
let delay_between (x : float array) (y : float array) max_lag =
  (* (the first [n] frames, its FFT within a float array's reach: on a
     32-bit OCaml 2^21 floats, some 11 s at 48 kHz) *)
  let fits n = let s = ref 1 in while !s < 2 * n do s := !s * 2 done; !s <= Sys.max_floatarray_length in
  let n = ref (min (Array.length x) (Array.length y)) in
  while not (fits !n) do n := !n / 2 done;
  let n = !n in
  let size = let s = ref 1 in while !s < 2 * n do s := !s * 2 done; !s in
  let xr = Array.make size 0. and xi = Array.make size 0. and yr = Array.make size 0. and yi = Array.make size 0. in
  (* both faded in and out (a Tukey window, 10% each end): their cut ends,
     at one moment in both, are broadband clicks that whitening would
     raise above the music's thin top and so draw the peak to 0 *)
  let taper = max 1 (n / 10) in
  let w t = if t < taper then 0.5 *. (1. -. cos (Float.pi *. float t /. float taper))
    else if t >= n - taper then 0.5 *. (1. -. cos (Float.pi *. float (n - 1 - t) /. float taper)) else 1. in
  for t = 0 to n - 1 do let k = w t in xr.(t) <- x.(t) *. k; yr.(t) <- y.(t) *. k done;
  Spectrum.fft xr xi; Spectrum.fft yr yi;
  (* X conj Y, its magnitude away: the phase alone *)
  for k = 0 to size - 1 do
    let a = xr.(k) and b = xi.(k) and c = yr.(k) and d = yi.(k) in
    let re = a *. c +. b *. d and im = b *. c -. a *. d in
    let m = sqrt (re *. re +. im *. im) +. 1e-12 in
    xr.(k) <- re /. m; xi.(k) <- -. (im /. m)                (* (conjugated: the inverse by a forward FFT) *)
  done;
  Spectrum.fft xr xi;
  let best = ref 0 and bv = ref (-1.) and sum = ref 0. and cnt = ref 0 in
  for l = - max_lag to max_lag do
    let k = (l + size) mod size in
    let v = xr.(k) in
    sum := !sum +. Float.abs v; incr cnt;
    if Float.abs v > !bv then (bv := Float.abs v; best := l)
  done;
  let mean = !sum /. float (max 1 !cnt) in
  (* (an inverted copy: the peak a negative one; its sign the polarity) *)
  let l = !best in
  let peak = xr.((l + size) mod size) in
  (l, peak < 0., !bv /. Float.max 1e-12 mean)

