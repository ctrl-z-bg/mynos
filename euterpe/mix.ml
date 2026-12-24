(* Euterpe's mix (doc/decisions/daw.md): a block of the timeline into
   stereo floats, as it plays and as it renders (the same code: a render
   is what was heard). No input or output here: the sources are read
   through [read]. *)

open Edit

(* [read source start n]: [n] frames of a source from [start],
   interleaved floats, and its channels (frames past its end: zeros) *)
type reader = int -> int -> int -> float array * int

(* balance, as for stereo material: the centre unity, the side panned
   away from lowered to nothing at the end, the other kept (no boost) *)
let pan_gains pan = (Float.min 1. (1. -. pan), Float.min 1. (1. +. pan))

(* a clip's gain at its frame [k] (from its start): its own gain through
   its fades, linear *)
let clip_gain c k =
  let g = c.gain in
  let g = if c.fade_in > 0 && k < c.fade_in then g *. float k /. float c.fade_in else g in
  let from_end = c.len - k in
  if c.fade_out > 0 && from_end <= c.fade_out then g *. float (from_end - 1) /. float c.fade_out else g

let audible p =
  let solo = List.exists (fun t -> t.solo) p.tracks in
  List.filter (fun t -> not t.mute && (not solo || t.solo)) p.tracks

(* the tracks' levels, for the mixer's meters: each track's loudest
   sample (L, R) since its reader last took it *)
let levels : (int, float * float) Hashtbl.t = Hashtbl.create 16
let levels_lock = Mutex.create ()

let take_levels () =
  Mutex.protect levels_lock (fun () ->
      let l = Hashtbl.fold (fun k v acc -> (k, v) :: acc) levels [] in
      Hashtbl.reset levels; l)

(* [n] frames of the timeline from [t] into [out] (2n floats, L R),
   overwritten; [master]: the master's gain. Each track summed apart
   first: its level measured (when [measure]) *)
let render ?(master = 1.) ?(measure = false) p (read : reader) t n (out : float array) =
  Array.fill out 0 (2 * n) 0.;
  let tb = Array.make (2 * n) 0. in              (* (each call its own: playing and a render at once) *)
  List.iter (fun tr ->
      let gl, gr = pan_gains tr.pan in
      let gl = gl *. tr.volume and gr = gr *. tr.volume in
      Array.fill tb 0 (2 * n) 0.;
      List.iter (fun c ->
          let a = max t c.at and b = min (t + n) (clip_end c) in
          if a < b then begin
            let s, ch = read c.source (c.src_start + (a - c.at)) (b - a) in
            for f = 0 to b - a - 1 do
              let g = clip_gain c (a - c.at + f) in
              let l = s.(f * ch) in
              let r = if ch > 1 then s.(f * ch + 1) else l in
              let o = 2 * (a - t + f) in
              tb.(o) <- tb.(o) +. l *. g *. gl;
              tb.(o + 1) <- tb.(o + 1) +. r *. g *. gr
            done
          end)
        tr.clips;
      let pl = ref 0. and pr = ref 0. in
      for f = 0 to n - 1 do
        let l = tb.(2 * f) and r = tb.(2 * f + 1) in
        if measure then begin
          if Float.abs l > !pl then pl := Float.abs l;
          if Float.abs r > !pr then pr := Float.abs r
        end;
        out.(2 * f) <- out.(2 * f) +. l *. master;
        out.(2 * f + 1) <- out.(2 * f + 1) +. r *. master
      done;
      if measure then
        Mutex.protect levels_lock (fun () ->
            let l0, r0 = Option.value (Hashtbl.find_opt levels tr.tid) ~default:(0., 0.) in
            Hashtbl.replace levels tr.tid (Float.max l0 !pl, Float.max r0 !pr)))
    (audible p)

(* the timeline's [a, b) rendered in blocks, each given to [emit buf n] *)
let render_range ?master ?(block = 4096) p read a b emit =
  let buf = Array.make (2 * block) 0. in
  let rec go t =
    if t < b then begin
      let n = min block (b - t) in
      render ?master p read t n buf;
      emit buf n;
      go (t + n)
    end in
  go a
