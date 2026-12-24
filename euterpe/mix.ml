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

(* [n] frames of the timeline from [t] into [out] (2n floats, L R),
   overwritten; [master]: the master's gain *)
let render ?(master = 1.) p (read : reader) t n (out : float array) =
  Array.fill out 0 (2 * n) 0.;
  List.iter (fun tr ->
      let gl, gr = pan_gains tr.pan in
      let gl = gl *. tr.volume *. master and gr = gr *. tr.volume *. master in
      List.iter (fun c ->
          let a = max t c.at and b = min (t + n) (clip_end c) in
          if a < b then begin
            let s, ch = read c.source (c.src_start + (a - c.at)) (b - a) in
            for f = 0 to b - a - 1 do
              let g = clip_gain c (a - c.at + f) in
              let l = s.(f * ch) in
              let r = if ch > 1 then s.(f * ch + 1) else l in
              let o = 2 * (a - t + f) in
              out.(o) <- out.(o) +. l *. g *. gl;
              out.(o + 1) <- out.(o + 1) +. r *. g *. gr
            done
          end)
        tr.clips)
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
