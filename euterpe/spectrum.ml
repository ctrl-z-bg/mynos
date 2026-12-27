(* Euterpe's analyser (doc/decisions/daw.md): a signal's spectrum, by a
   radix-2 FFT of a Hann-windowed block; dB a bin, a full-scale sine 0 *)

(* the twiddles a size: cos and sin of -2 pi k / n, k < n/2 *)
let twiddles = Hashtbl.create 2
let tables_lock = Mutex.create ()                (* (FFTs in several domains at once: mynos-dchy.32) *)
let table n =
  Mutex.protect tables_lock @@ fun () ->
  match Hashtbl.find_opt twiddles n with
  | Some t -> t
  | None ->
    let a = -2. *. Float.pi /. float n in
    let t = (Array.init (n / 2) (fun k -> cos (a *. float k)), Array.init (n / 2) (fun k -> sin (a *. float k))) in
    Hashtbl.replace twiddles n t; t

let fft re im =
  let n = Array.length re in
  let cs, sn = table n in
  (* bit reversal *)
  let j = ref 0 in
  for i = 0 to n - 2 do
    if i < !j then begin
      let t = re.(i) in re.(i) <- re.(!j); re.(!j) <- t;
      let t = im.(i) in im.(i) <- im.(!j); im.(!j) <- t
    end;
    let m = ref (n lsr 1) in
    while !m >= 1 && !j land !m <> 0 do j := !j lxor !m; m := !m lsr 1 done;
    j := !j lor !m
  done;
  let len = ref 2 in
  while !len <= n do
    let h = !len / 2 and step = n / !len in
    for k = 0 to h - 1 do
      let wr = Array.unsafe_get cs (k * step) and wi = Array.unsafe_get sn (k * step) in
      let i = ref k in
      while !i < n do
        let i1 = !i in
        let i2 = i1 + h in
        let r2 = Array.unsafe_get re i2 and m2 = Array.unsafe_get im i2 in
        let xr = r2 *. wr -. m2 *. wi and xi = r2 *. wi +. m2 *. wr in
        let r1 = Array.unsafe_get re i1 and m1 = Array.unsafe_get im i1 in
        Array.unsafe_set re i2 (r1 -. xr); Array.unsafe_set im i2 (m1 -. xi);
        Array.unsafe_set re i1 (r1 +. xr); Array.unsafe_set im i1 (m1 +. xi);
        i := i1 + !len
      done
    done;
    len := !len * 2
  done

let windows = Hashtbl.create 2
let hann n =
  Mutex.protect tables_lock @@ fun () ->
  match Hashtbl.find_opt windows n with
  | Some w -> w
  | None ->
    let w = Array.init n (fun i -> 0.5 -. 0.5 *. cos (2. *. Float.pi *. float i /. float n)) in
    Hashtbl.replace windows n w; w

(* the magnitudes in dB of [x]'s bins 0 .. n/2 (n: a power of 2) into [out] *)
let db_into x out =
  let n = Array.length x in
  let w = hann n in
  let re = Array.init n (fun i -> Array.unsafe_get x i *. Array.unsafe_get w i) and im = Array.make n 0. in
  fft re im;
  let k = 4. /. float n in                       (* Hann's gain 1/2, one side *)
  for i = 0 to n / 2 do
    let p = re.(i) *. re.(i) +. im.(i) *. im.(i) in
    out.(i) <- (if p < 1e-20 then -200. else 10. *. log10 (k *. k *. p))
  done

let db x = let out = Array.make (Array.length x / 2 + 1) 0. in db_into x out; out
