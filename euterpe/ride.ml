(* Vocal riding (mynos-dchy.30): from a vocal's power and the music's in
   short windows, the fader's moves (dB a window) that keep the vocal at a
   set distance above the music, or at its own level; and those moves as
   a few points (a volume lane's). *)

let db pw = if pw <= 1e-12 then -120. else 10. *. log10 pw

(* a moving mean over [k] windows each side *)
let mean_around (a : float array) k =
  let n = Array.length a in
  let sum = Array.make (n + 1) 0. in
  Array.iteri (fun i v -> sum.(i + 1) <- sum.(i) +. v) a;
  Array.init n (fun i ->
      let lo = max 0 (i - k) and hi = min n (i + k + 1) in
      (sum.(hi) -. sum.(lo)) /. float (hi - lo))

let median l =
  match List.sort compare l with
  | [] -> 0.
  | s -> List.nth s (List.length s / 2)

type plan = {
  gains : float array;   (* dB a window: the fader's move *)
  offset : float;        (* the vocal over the music it was ridden to, dB (following) *)
  level : float;         (* or its own level, dBFS (not following) *)
  sung : int;            (* the windows it was heard in *)
}

(* [win] seconds a window; [vocal], [music]: mean powers a window (the
   vocal after its inserts, before its fader; the rest of the mix as
   heard). [offset]: the vocal over the music wanted, dB (None: as it sits
   now, the median); [follow]: the music followed, or the vocal only made
   even; [range]: the most the fader moves either way; [tau]: how slowly,
   seconds. Gaps and breaths (under -50 dBFS, or 20 dB under the sung
   part) are not ridden: the moves either side joined across them. *)
let plan ~win ~vocal ~music ?offset ~follow ~range ~tau () =
  let n = Array.length vocal in
  (* a word's level (150 ms), the music's bed (a second) *)
  let kv = max 0 (int_of_float (Float.round (0.075 /. win))) in
  let km = max 1 (int_of_float (Float.round (0.5 /. win))) in
  let lv = Array.map db (mean_around vocal kv) in
  let lm = Array.map db (mean_around music km) in
  let loud = List.filter (fun v -> v > -50.) (Array.to_list lv) in
  let mean l = if l = [] then -120. else List.fold_left ( +. ) 0. l /. float (List.length l) in
  let gate = Float.max (-50.) (mean loud -. 20.) in
  let sung = Array.init n (fun i -> lv.(i) > gate && db vocal.(i) > -60.) in
  let sung_idx = List.filter (fun i -> sung.(i)) (List.init n Fun.id) in
  let level = median (List.map (fun i -> lv.(i)) sung_idx) in
  let with_music = List.filter (fun i -> lm.(i) > -60.) sung_idx in
  let offset = match offset with
    | Some o -> o
    | None -> median (List.map (fun i -> lv.(i) -. lm.(i)) with_music) in
  let raw = Array.init n (fun i ->
      if not sung.(i) then Float.nan
      else
        let target = if follow && lm.(i) > -60. then lm.(i) +. offset else level in
        Float.max (-. range) (Float.min range (target -. lv.(i)))) in
  (* the gaps: joined on a line between the moves either side, held at the ends *)
  let g = Array.make n 0. in
  (match sung_idx with
   | [] -> ()
   | first :: _ ->
     let last = List.fold_left (fun _ i -> i) first sung_idx in
     for i = 0 to first do g.(i) <- raw.(first) done;
     for i = last to n - 1 do g.(i) <- raw.(last) done;
     let prev = ref first in
     for i = first + 1 to last do
       if sung.(i) then begin
         let p = !prev in
         for j = p + 1 to i do
           g.(j) <- raw.(p) +. (raw.(i) -. raw.(p)) *. float (j - p) /. float (i - p)
         done;
         prev := i
       end
     done);
  (* smoothed both ways (no lag): a word not pumped *)
  let c = if tau <= 0. then 0. else exp (-. win /. tau) in
  let s = ref (if n > 0 then g.(0) else 0.) in
  for i = 0 to n - 1 do s := c *. !s +. (1. -. c) *. g.(i); g.(i) <- !s done;
  s := (if n > 0 then g.(n - 1) else 0.);
  for i = n - 1 downto 0 do s := c *. !s +. (1. -. c) *. g.(i); g.(i) <- !s done;
  { gains = g; offset; level; sung = List.length sung_idx }

(* the moves as few points: those the line between kept ones misses by
   more than [tol] dB (Ramer-Douglas-Peucker); the first and last kept *)
let points ?(tol = 0.3) (g : float array) =
  let n = Array.length g in
  if n = 0 then []
  else if n = 1 then [ (0, g.(0)) ]
  else begin
    let keep = Array.make n false in
    keep.(0) <- true; keep.(n - 1) <- true;
    let rec go a b =
      if b > a + 1 then begin
        let worst = ref (-1) and d = ref tol in
        for i = a + 1 to b - 1 do
          let line = g.(a) +. (g.(b) -. g.(a)) *. float (i - a) /. float (b - a) in
          let e = Float.abs (g.(i) -. line) in
          if e > !d then (d := e; worst := i)
        done;
        if !worst >= 0 then (keep.(!worst) <- true; go a !worst; go !worst b)
      end in
    go 0 (n - 1);
    List.filter_map (fun i -> if keep.(i) then Some (i, g.(i)) else None) (List.init n Fun.id)
  end
