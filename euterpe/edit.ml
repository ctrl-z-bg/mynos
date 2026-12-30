(* Euterpe's project (doc/decisions/daw.md): tracks of clips over sources,
   markers and regions; the editing operations, non-destructive; undo.
   Immutable: an edit gives a new project, undo keeps the ones before. No
   input or output here. Times are frames at the project's rate. *)

type clip = {
  cid : int;
  source : int;            (* the source's number (Cache's) *)
  src_start : int;         (* its first frame in the source *)
  len : int;               (* frames *)
  at : int;                (* where it starts on the timeline *)
  gain : float;            (* linear *)
  fade_in : int;           (* frames *)
  fade_out : int;
  stretch : float;         (* its length to its source's (1: as it was), the pitch kept *)
  pitch : float;           (* semitones up (0: as it was), the length kept; with either,
                              src_start and len count the source made so (mynos-dchy.21) *)
  chan : int;              (* what of its source it plays: 0 all, 1 the left alone,
                              2 the right alone, in the middle (a stereo track split) *)
}

(* an effect in a chain: its kind and settings (Fx's); bypassed: heard
   without it. Its state is the mixing's (Mix.state), by [eid] *)
type insert = { eid : int; kind : Fx.kind; values : float array; bypass : bool }

type track = {
  tid : int;
  name : string;
  clips : clip list;       (* by [at] *)
  volume : float;          (* linear *)
  pan : float;             (* -1 left .. 1 right *)
  mute : bool;
  solo : bool;
  fx : insert list;        (* its inserts, in order, before its fader *)
  bus : bool;              (* a bus: no clips of its own, what tracks send it *)
  sends : send list;       (* to buses *)
  auto : lane list;        (* its automation: a lane a setting *)
  fx_off : bool;           (* its whole chain bypassed (A/B), each insert's own bypass kept *)
  instr : instrument option;   (* a MIDI track's: what plays its notes (mynos-dchy.23) *)
  mclips : mclip list;     (* its MIDI clips, by [m_at] *)
  invert : bool;           (* its polarity inverted (before its inserts) *)
  input : int;             (* what it records (mynos-dchy.75): 1 the card's input 1, 2 its input 2, 3 both (stereo) *)
}

(* a MIDI clip: on the timeline in frames, as an audio clip; its notes in
   ticks from its start (960 a quarter note), so the tempo moves them *)
and mclip = { mcid : int; m_at : int; m_len : int; notes : note list;
              loop : int;          (* ticks: its notes in [0, loop) repeated across it (0: none; a drum pattern's) *)
              swing : int }        (* percent: the off-beat sixteenths later by up to half a sixteenth *)
and note = { key : int; vel : int; tick : int; dur : int }
(* a SoundFont's preset: its file, bank (128: drums), program *)
and instrument = { font : string; bank : int; program : int }

and send = { to_bus : int; level : float; pre : bool }   (* linear; before the fader or after *)

(* automation: what a lane drives (its values: dB for the volume, -60 or
   less silent; -1 .. 1 for the pan; an effect setting in its own unit),
   its points by frame, the value between two read on the line *)
and target = Volume | Pan | Param of int * int          (* an insert's number, its setting *)
and lane = { target : target; points : (int * float) list }

type region = { rid : int; rname : string; rstart : int; rend : int }   (* [rstart, rend) *)
type marker = { mid : int; mname : string; mat : int }

type project = {
  rate : int;
  tracks : track list;
  regions : region list;   (* by [rstart] *)
  markers : marker list;   (* by [mat] *)
  master_fx : insert list; (* the master's chain, before its fader *)
  master_fx_off : bool;    (* the master's chain bypassed (A/B) *)
  master_gain : float;     (* the master's fader, linear (in the project: undone with the rest) *)
  next : int;              (* the next number for a clip, track, region, marker, effect *)
  tempo : float;           (* beats a minute (the grid: mynos-dchy.14), from the start *)
  meter : int * int;       (* beats a bar, the note a beat, from the start *)
  tmap : tchange list;     (* the tempo map: changes at bars' starts, by bar (mynos-dchy.62) *)
}

(* a change of tempo and meter at a bar's start (counted from 0): from
   there on, until the next. A shortened bar: a meter for one bar, the
   next bar's change back *)
and tchange = { tbar : int; bpm : float; tmeter : int * int }

let empty rate = { rate; tracks = []; regions = []; markers = []; master_fx = []; master_fx_off = false; master_gain = 1.; next = 1;
                   tempo = 120.; meter = (4, 4); tmap = [] }

(* ---- the grid: bars and beats from the tempo map ----
   The map in segments: each from a bar where the tempo or the meter
   changes, where it begins in frames and in MIDI ticks (960 a quarter
   note), its tempo and meter *)
type seg = { s_bar : int; s_frame : float; s_tick : float; s_bpm : float; s_meter : int * int }
let ppq = 960
let seg_beat rate s = float rate *. 60. /. Float.max 1. s.s_bpm *. 4. /. float (max 1 (snd s.s_meter))
let seg_bar rate s = seg_beat rate s *. float (max 1 (fst s.s_meter))
let seg_bar_ticks s = float (ppq * 4 * max 1 (fst s.s_meter)) /. float (max 1 (snd s.s_meter))
let seg_frames_per_tick rate s = float rate *. 60. /. (Float.max 1. s.s_bpm *. float ppq)

let segs_cache = ref (0, 0., (4, 4), [], [||])
let segs p : seg array =
  let r, t, m, map, a = !segs_cache in
  if r = p.rate && t = p.tempo && m = p.meter && map == p.tmap && a <> [||] then a
  else begin
    let changes = List.sort_uniq (fun a b -> compare a.tbar b.tbar) (List.filter (fun c -> c.tbar > 0) p.tmap) in
    let s0 = { s_bar = 0; s_frame = 0.; s_tick = 0.; s_bpm = p.tempo; s_meter = p.meter } in
    let l = List.fold_left (fun acc c ->
        let s = List.hd acc in
        let bars = float (c.tbar - s.s_bar) in
        { s_bar = c.tbar; s_frame = s.s_frame +. bars *. seg_bar p.rate s; s_tick = s.s_tick +. bars *. seg_bar_ticks s;
          s_bpm = c.bpm; s_meter = c.tmeter } :: acc) [ s0 ] changes in
    let a = Array.of_list (List.rev l) in
    segs_cache := (p.rate, p.tempo, p.meter, p.tmap, a);
    a
  end
(* the segment in force at frame [f], at tick [t], at bar [b] *)
let seg_find a key v = let i = ref 0 in Array.iteri (fun k s -> if key s <= v then i := k) a; a.(!i)
let seg_at p f = seg_find (segs p) (fun s -> s.s_frame) (float f)
let seg_at_tick p t = seg_find (segs p) (fun s -> s.s_tick) t
let seg_at_bar p b = seg_find (segs p) (fun s -> float s.s_bar) (float b)

(* a beat's and a bar's length where frame [f] is (the start by default) *)
let beat_frames ?(at = 0) p = seg_beat p.rate (seg_at p at)
let bar_frames ?(at = 0) p = seg_bar p.rate (seg_at p at)
(* where bar [b] (from 0) begins *)
let frame_of_bar p b = let s = seg_at_bar p b in s.s_frame +. float (b - s.s_bar) *. seg_bar p.rate s
(* the beat nearest frame [f] *)
let nearest_beat p f =
  let s = seg_at p f in
  let b = seg_beat p.rate s in
  int_of_float (s.s_frame +. Float.round ((float f -. s.s_frame) /. b) *. b)
(* bar.beat (from 1) of frame [f] *)
let bar_beat p f =
  let s = seg_at p f in
  let b = seg_beat p.rate s and per = max 1 (fst s.s_meter) in
  let k = int_of_float (Float.floor ((float f -. s.s_frame) /. b +. 1e-9)) in
  (s.s_bar + k / per + 1, k mod per + 1)
(* the beats in [a, b): each one's frame, whether a bar begins there, and
   that bar's number (from 1) *)
let beats_between p a b =
  let acc = ref [] and a = float a and b = float b in
  let ss = segs p in
  Array.iteri (fun i s ->
      let e = if i + 1 < Array.length ss then ss.(i + 1).s_frame else infinity in
      if e > a && s.s_frame < b then begin
        let bt = seg_beat p.rate s and per = max 1 (fst s.s_meter) in
        let k = ref (max 0 (int_of_float (Float.floor ((Float.max a s.s_frame -. s.s_frame) /. bt)))) in
        let stop = ref false in
        while not !stop do
          let f = s.s_frame +. float !k *. bt in
          if f >= Float.min b e then stop := true
          else begin
            if f >= a then acc := (int_of_float f, !k mod per = 0, s.s_bar + !k / per + 1) :: !acc;
            incr k
          end
        done
      end) ss;
  List.rev !acc
(* MIDI ticks from the start, and back, through the map *)
let tick_of_frame p f =
  let s = seg_at p f in s.s_tick +. (float f -. s.s_frame) /. seg_frames_per_tick p.rate s
let frame_of_tick p t =
  let s = seg_at_tick p t in s.s_frame +. (t -. s.s_tick) *. seg_frames_per_tick p.rate s
(* frames of [ticks] from frame [at], and the ticks of [frames] from [at] *)
let frames_of_ticks_at p at ticks =
  int_of_float (Float.round (frame_of_tick p (tick_of_frame p at +. float ticks))) - at
let ticks_of_frames_at p at frames =
  int_of_float (Float.round (tick_of_frame p (at + frames) -. tick_of_frame p at))
(* the change at bar [b] set (bar 0: the start's tempo and meter), or taken away *)
let set_tchange p b bpm meter =
  if b <= 0 then { p with tempo = bpm; meter }
  else { p with tmap = List.sort (fun a b -> compare a.tbar b.tbar)
                    ({ tbar = b; bpm; tmeter = meter } :: List.filter (fun c -> c.tbar <> b) p.tmap) }
let remove_tchange p b = { p with tmap = List.filter (fun c -> c.tbar <> b) p.tmap }

(* the meter where frame [f] is, its bar in ticks; whether tick [t] (from
   the start) begins a bar, a beat (the MIDI editors' grids, mynos-dchy.63) *)
let meter_at p f = (seg_at p f).s_meter
let bar_ticks_at p f = let a, d = meter_at p f in ppq * 4 * max 1 a / max 1 d
let tick_kind p t =
  let s = seg_at_tick p (float t) in
  let a, d = s.s_meter in
  let beat = ppq * 4 / max 1 d and rel = t - int_of_float (Float.round s.s_tick) in
  (rel >= 0 && rel mod (beat * max 1 a) = 0, rel mod beat = 0)

(* a MIDI file's tempos (tick, BPM) and time signatures (tick, beats,
   note) as the start's tempo and meter and the map's changes: each at the
   bar its tick falls in (the nearest bar's start: the map's changes are
   at bars' starts), the meter's bars counted as they change
   (mynos-dchy.63) *)
let tmap_of_midi ~tempo tempos meters =
  let bar_ticks (a, d) = float (ppq * 4 * max 1 a) /. float (max 1 d) in
  let evs = List.stable_sort (fun (a, _) (b, _) -> compare a b)
      (List.map (fun (t, a, d) -> (t, `M (a, d))) meters @ List.map (fun (t, b) -> (t, `T b)) tempos) in
  let seg_tick = ref 0. and seg_bar = ref 0 and meter = ref (4, 4) and bpm = ref tempo in
  let at = Hashtbl.create 8 in            (* bar -> (BPM, meter) in force from it *)
  List.iter (fun (t, e) ->
      let b = !seg_bar + int_of_float (Float.round ((float t -. !seg_tick) /. bar_ticks !meter)) in
      (match e with
       | `M m -> seg_tick := !seg_tick +. float (b - !seg_bar) *. bar_ticks !meter; seg_bar := b; meter := m
       | `T x -> bpm := x);
      Hashtbl.replace at b (!bpm, !meter)) evs;
  let bars = List.sort_uniq compare (Hashtbl.fold (fun b _ acc -> b :: acc) at []) in
  let start_bpm, start_meter = match Hashtbl.find_opt at 0 with Some x -> x | None -> (tempo, (4, 4)) in
  let _, changes = List.fold_left (fun ((pb, pm), acc) b ->
      if b = 0 then ((pb, pm), acc)
      else let x, m = Hashtbl.find at b in
        if x = pb && m = pm then ((pb, pm), acc) else ((x, m), { tbar = b; bpm = x; tmeter = m } :: acc))
      ((start_bpm, start_meter), []) bars in
  (start_bpm, start_meter, List.rev changes)

(* the map as a MIDI file's tempos and time signatures, by tick *)
let midi_of_tmap p =
  let tick_of_bar b = int_of_float (Float.round (tick_of_frame p (int_of_float (Float.round (frame_of_bar p b))))) in
  let tempos = ref [ (0, p.tempo) ] and meters = ref [ (0, fst p.meter, snd p.meter) ] in
  let cur = ref (p.tempo, p.meter) in
  List.iter (fun c ->
      let t = tick_of_bar c.tbar in
      if c.bpm <> fst !cur then tempos := (t, c.bpm) :: !tempos;
      if c.tmeter <> snd !cur then meters := (t, fst c.tmeter, snd c.tmeter) :: !meters;
      cur := (c.bpm, c.tmeter)) (List.sort (fun a b -> compare a.tbar b.tbar) p.tmap);
  (List.rev !tempos, List.rev !meters)

let fresh p = (p.next, { p with next = p.next + 1 })

let clip_end c = c.at + c.len

let sort_clips l = List.sort (fun a b -> compare (a.at, a.cid) (b.at, b.cid)) l

let map_track p tid f = { p with tracks = List.map (fun t -> if t.tid = tid then f t else t) p.tracks }

let find_track p tid = List.find_opt (fun t -> t.tid = tid) p.tracks

let length p =
  List.fold_left (fun m t ->
      let m = List.fold_left (fun m c -> max m (clip_end c)) m t.clips in
      List.fold_left (fun m c -> max m (c.m_at + c.m_len)) m t.mclips) 0 p.tracks

(* ---- tracks ---- *)

let add_track ?(name = "") p =
  let tid, p = fresh p in
  let name = if name = "" then Printf.sprintf "Track %d" (List.length p.tracks + 1) else name in
  ({ p with tracks = p.tracks @ [ { tid; name; clips = []; volume = 1.; pan = 0.; mute = false; solo = false; fx = [];
                                    bus = false; sends = []; auto = []; fx_off = false; instr = None; mclips = []; invert = false; input = 1 } ] }, tid)

(* ---- MIDI ---- *)
(* frames of [ticks] (and back) from the start, through the tempo map *)
let frames_of_ticks p ticks = frames_of_ticks_at p 0 ticks
let ticks_of_frames p frames = ticks_of_frames_at p 0 frames

let add_midi_track ?(name = "") p instr =
  let p, tid = add_track ~name p in
  (map_track p tid (fun t -> { t with instr = Some instr }), tid)

let set_instrument p tid instr = map_track p tid (fun t -> { t with instr = Some instr })

(* a MIDI clip on a track, its notes given *)
let add_mclip p tid ~at ~len notes =
  let mcid, p = fresh p in
  (map_track p tid (fun t -> { t with mclips = List.sort (fun a b -> compare a.m_at b.m_at) ({ mcid; m_at = at; m_len = len; notes; loop = 0; swing = 0 } :: t.mclips) }), mcid)

(* a clip's notes as they sound over the timeline's [from, upto): (start,
   end, key, velocity) in frames, repeated by its loop, the swing applied,
   cut at the clip's end *)
let sounding p c ~from ~upto =
  (* (ticks from the clip's start through the tempo map: a change in the
     clip moves the notes after it) *)
  let fr = frames_of_ticks_at p c.m_at in
  let stop = c.m_at + c.m_len in
  let sw tk = if c.swing > 0 && tk mod (ppq / 2) = ppq / 4 then tk + c.swing * (ppq / 4) / 200 else tk in
  let one base acc (n : note) =
    let s = c.m_at + fr (base + sw n.tick) in
    let e = min stop (c.m_at + fr (base + sw n.tick + n.dur)) in
    if s < stop && s < upto && e > from then (s, e, n.key, n.vel) :: acc else acc in
  if c.loop <= 0 then List.fold_left (one 0) [] c.notes
  else begin
    let lf = max 1 (fr c.loop) in
    let k0 = max 0 ((from - c.m_at) / lf - 1) and k1 = (upto - c.m_at) / lf + 1 in
    let acc = ref [] in
    for k = k0 to k1 do
      if c.m_at + k * lf < stop then
        acc := List.fold_left (one (k * c.loop)) !acc (List.filter (fun (n : note) -> n.tick < c.loop) c.notes)
    done;
    !acc
  end

let find_mclip p mcid =
  List.find_map (fun t -> List.find_map (fun c -> if c.mcid = mcid then Some (t, c) else None) t.mclips) p.tracks

let update_mclip p mcid f =
  { p with tracks = List.map (fun t -> { t with mclips = List.map (fun c -> if c.mcid = mcid then f c else c) t.mclips }) p.tracks }

let remove_mclip p mcid = { p with tracks = List.map (fun t -> { t with mclips = List.filter (fun c -> c.mcid <> mcid) t.mclips }) p.tracks }

(* a bus: a track that only gathers what is sent to it *)
let add_bus ?(name = "") p =
  let name = if name = "" then Printf.sprintf "Bus %d" (1 + List.length (List.filter (fun t -> t.bus) p.tracks)) else name in
  let p, tid = add_track ~name p in
  (map_track p tid (fun t -> { t with bus = true }), tid)

(* a track's send to a bus: its level (0: none, taken away) *)
let set_send ?(pre = false) p tid bus level =
  map_track p tid (fun t ->
      let others = List.filter (fun s -> s.to_bus <> bus) t.sends in
      (* (off and after the fader: no send kept; off but before it: kept,
         its choice remembered for when it is turned up, mynos-dchy.69) *)
      { t with sends = (if level <= 0. && not pre then others else others @ [ { to_bus = bus; level = Float.max 0. level; pre } ]) })

let remove_track p tid =
  { p with tracks = List.filter_map (fun t -> if t.tid = tid then None else Some { t with sends = List.filter (fun s -> s.to_bus <> tid) t.sends }) p.tracks }

let rename_track p tid name = map_track p tid (fun t -> { t with name })

(* the track [tid] moved to place [i] among the tracks (0: the first; past
   the last: the last): the mixer's strips follow their order *)
let move_track p tid i =
  match List.partition (fun t -> t.tid = tid) p.tracks with
  | [ t ], rest ->
    let i = max 0 (min i (List.length rest)) in
    { p with tracks = List.filteri (fun k _ -> k < i) rest @ [ t ] @ List.filteri (fun k _ -> k >= i) rest }
  | _ -> p

(* a copy of the track [tid] under it: its clips, effects and automation
   with numbers of their own; its name with " copy" *)
let duplicate_track p tid =
  match find_track p tid with
  | None -> (p, None)
  | Some t ->
    let p = ref p in
    let next () = let n, p' = fresh !p in p := p'; n in
    let ntid = next () in
    let clips = List.map (fun c -> { c with cid = next () }) t.clips in
    let eids = List.map (fun e -> (e.eid, next ())) t.fx in
    let fx = List.map (fun e -> { e with eid = List.assoc e.eid eids }) t.fx in
    let auto = List.map (fun l -> match l.target with
        | Param (e, k) -> { l with target = Param ((match List.assoc_opt e eids with Some e' -> e' | None -> e), k) }
        | _ -> l) t.auto in
    let mclips = List.map (fun c -> { c with mcid = next () }) t.mclips in
    let copy = { t with tid = ntid; name = t.name ^ " copy"; clips; fx; auto; mclips } in
    let rec ins = function [] -> [] | x :: r when x.tid = tid -> x :: copy :: r | x :: r -> x :: ins r in
    ({ !p with tracks = ins !p.tracks }, Some ntid)

let set_volume p tid v = map_track p tid (fun t -> { t with volume = Float.max 0. v })
let set_pan p tid v = map_track p tid (fun t -> { t with pan = Float.max (-1.) (Float.min 1. v) })
let toggle_invert p tid = map_track p tid (fun t -> { t with invert = not t.invert })
let set_input p tid i = map_track p tid (fun t -> { t with input = (if i = 2 || i = 3 then i else 1) })

(* a track's clips moved by [d] frames (later if above 0): those that would
   begin before 0 cut there *)
let shift_track p tid d =
  map_track p tid (fun t -> { t with clips = List.filter_map (fun c ->
      let at = c.at + d in
      if at >= 0 then Some { c with at }
      else if c.len + at > 0 then Some { c with at = 0; src_start = c.src_start - at; len = c.len + at; fade_in = 0 }
      else None) t.clips })

let toggle_mute p tid = map_track p tid (fun t -> { t with mute = not t.mute })
let toggle_solo p tid = map_track p tid (fun t -> { t with solo = not t.solo })

(* a source's whole length placed on a track at [at] *)
let add_clip p tid ~source ~src_start ~len ~at =
  let cid, p = fresh p in
  let c = { cid; source; src_start; len; at; gain = 1.; fade_in = 0; fade_out = 0; stretch = 1.; pitch = 0.; chan = 0 } in
  (map_track p tid (fun t -> { t with clips = sort_clips (c :: t.clips) }), cid)

(* ---- the pieces of a clip ---- *)

(* the part of [c] in [a, b) of the timeline, or None; its fades kept
   where they still are *)
let slice c a b =
  let a = max a c.at and b = min b (clip_end c) in
  if b <= a then None
  else
    let cut_left = a - c.at and cut_right = clip_end c - b in
    Some { c with at = a; src_start = c.src_start + cut_left; len = b - a;
                  fade_in = (if cut_left = 0 then min c.fade_in (b - a) else 0);
                  fade_out = (if cut_right = 0 then min c.fade_out (b - a) else 0) }

(* splits removed (the owner's, 2026-12-29): of the clips [cids], those that
   follow each other on a track with nothing between, the second going on
   where the first ends in the same source (the same gain, stretch, pitch,
   channel), joined into one: the first's fade in, the last's fade out.
   The project, and how many joints went *)
let join_clips p cids =
  let joinable d c =
    clip_end d = c.at && d.source = c.source && d.src_start + d.len = c.src_start
    && d.gain = c.gain && d.stretch = c.stretch && d.pitch = c.pitch && d.chan = c.chan in
  let n = ref 0 in
  let p = { p with tracks = List.map (fun t ->
      let rec go = function
        | d :: c :: rest when List.mem d.cid cids && List.mem c.cid cids && joinable d c ->
          incr n;
          go ({ d with len = d.len + c.len; fade_out = c.fade_out } :: rest)
        | x :: rest -> x :: go rest
        | [] -> [] in
      { t with clips = go (sort_clips t.clips) }) p.tracks } in
  (p, !n)

(* the clips of [l] with [a, b) taken out; those cut in two keep both
   sides, the right one renumbered *)
let carve p l a b =
  List.fold_left (fun (p, acc) c ->
      if clip_end c <= a || c.at >= b then (p, c :: acc)
      else
        let left = slice c c.at a and right = slice c b (clip_end c) in
        let p, right = match right with
          | Some r when left <> None -> let cid, p = fresh p in (p, Some { r with cid })
          | r -> (p, r) in
        (p, List.filter_map Fun.id [ right; left ] @ acc))
    (p, []) l

let split p tid t =
  match find_track p tid with
  | None -> p
  | Some tr ->
    let p, clips = List.fold_left (fun (p, acc) c ->
        if t <= c.at || t >= clip_end c then (p, c :: acc)
        else
          let cid, p = fresh p in
          match slice c c.at t, slice c t (clip_end c) with
          | Some l, Some r -> (p, { r with cid } :: l :: acc)
          | _ -> (p, c :: acc))
        (p, []) tr.clips in
    map_track p tid (fun tr -> { tr with clips = sort_clips clips })

(* ---- ripple: what follows a point moved with an edit ---- *)

(* automation points of track [tid]: those in [a, b) dropped, those from
   [from] on moved by [by] *)
let shift_lanes tr ?(drop = (0, 0)) from by =
  let a, b = drop in
  { tr with auto = List.map (fun l ->
        { l with points = List.filter_map (fun (f, v) ->
              if f >= a && f < b then None else if f >= from then Some (max 0 (f + by), v) else Some (f, v)) l.points }) tr.auto }

(* the tracks not in [tids]: their clips that start from [from] on moved by
   [by], and markers and regions (ripple across all tracks) *)
let shift_others p tids from by =
  let p = { p with tracks = List.map (fun t ->
      if List.mem t.tid tids then t
      else shift_lanes { t with clips = sort_clips (List.map (fun c -> if c.at >= from then { c with at = max 0 (c.at + by) } else c) t.clips) } from by)
      p.tracks } in
  let mv f = if f >= from then max 0 (f + by) else f in
  { p with markers = List.map (fun m -> { m with mat = mv m.mat }) p.markers;
           regions = List.map (fun r -> { r with rstart = mv r.rstart; rend = (if r.rend >= from then max 0 (r.rend + by) else r.rend) }) p.regions }

(* [a, b) taken out of the tracks [tids]: a gap left, or (ripple) what
   follows moved back by its length, their automation too; ~all: on every
   track, with markers and regions *)
let delete ?(ripple = false) ?(all = false) p tids a b =
  if b <= a then p
  else
    let ripple = ripple || all in
    let p = List.fold_left (fun p tid ->
        match find_track p tid with
        | None -> p
        | Some tr ->
          let p, clips = carve p tr.clips a b in
          let clips = if ripple then List.map (fun c -> if c.at >= b then { c with at = c.at - (b - a) } else c) clips else clips in
          map_track p tid (fun tr ->
              let tr = { tr with clips = sort_clips clips } in
              if ripple then shift_lanes tr ~drop:(a, b) b (a - b) else tr))
        p tids in
    if all then shift_others p tids b (a - b) else p

(* the copy of [a, b) of the tracks [tids]: for each, its clips relative
   to [a] (pasted where the copy's first track goes) *)
type clipboard = { span : int; parts : clip list list }

let copy p tids a b =
  let parts = List.map (fun tid ->
      match find_track p tid with
      | None -> []
      | Some tr -> List.filter_map (fun c -> Option.map (fun s -> { s with at = s.at - a }) (slice c a b)) tr.clips)
      tids in
  { span = b - a; parts }

(* the clipboard pasted at [at] over the tracks [tids] (the first part on
   the first...): what was there replaced, or (ripple) moved on; ~all:
   every track moved on, with markers and regions *)
let rec paste ?(ripple = false) ?(all = false) p tids at cb =
  if all then begin
    let used = List.filteri (fun i _ -> i < List.length cb.parts) tids in
    let p = paste ~ripple:true p tids at cb in
    shift_others p used at cb.span
  end else
  let p = if ripple then { p with tracks = List.map (fun t ->
      if List.mem t.tid (List.filteri (fun i _ -> i < List.length cb.parts) tids) then shift_lanes t at cb.span else t) p.tracks } else p in
  let rec go p tids parts =
    match tids, parts with
    | tid :: tids, part :: parts ->
      let p = match find_track p tid with
        | None -> p
        | Some tr ->
          let p, clips =
            if ripple then (p, List.concat_map (fun c ->
                if c.at >= at then [ { c with at = c.at + cb.span } ]
                else if clip_end c > at then
                  List.filter_map Fun.id [ slice c c.at at;
                                           Option.map (fun r -> { r with at = r.at + cb.span }) (slice c at (clip_end c)) ]
                else [ c ]) tr.clips)
            else carve p tr.clips at (at + cb.span) in
          (* (a cut clip's right side renumbered) *)
          let p, clips = List.fold_left (fun (p, acc) c ->
              if List.exists (fun d -> d.cid = c.cid) acc then let cid, p = fresh p in (p, { c with cid } :: acc)
              else (p, c :: acc)) (p, []) clips in
          let p, pasted = List.fold_left (fun (p, acc) c -> let cid, p = fresh p in (p, { c with cid; at = c.at + at } :: acc)) (p, []) part in
          map_track p tid (fun tr -> { tr with clips = sort_clips (pasted @ clips) }) in
      go p tids parts
    | _ -> p in
  go p tids cb.parts

let find_clip p cid =
  List.find_map (fun t -> Option.map (fun c -> (t.tid, c)) (List.find_opt (fun c -> c.cid = cid) t.clips)) p.tracks

let update_clip p cid f =
  { p with tracks = List.map (fun t -> { t with clips = sort_clips (List.map (fun c -> if c.cid = cid then f c else c) t.clips) }) p.tracks }

(* a clip moved by [dt] (not before 0), onto track [to_tid] if given *)
let move p cid ?to_tid dt =
  match find_clip p cid with
  | None -> p
  | Some (tid, c) ->
    let c = { c with at = max 0 (c.at + dt) } in
    let dest = Option.value to_tid ~default:tid in
    let p = map_track p tid (fun t -> { t with clips = List.filter (fun d -> d.cid <> cid) t.clips }) in
    map_track p dest (fun t -> { t with clips = sort_clips (c :: t.clips) })

(* clips moved together by [dt] (none before 0), each [dtrack] tracks down
   (one that would leave the tracks stays on its own) *)
let move_many p cids ?(dtrack = 0) dt =
  let found = List.filter_map (fun cid -> Option.map (fun (tid, c) -> (tid, c)) (find_clip p cid)) cids in
  let dt = List.fold_left (fun dt (_, c) -> max dt (- c.at)) dt found in
  let index tid = Option.value (List.find_index (fun t -> t.tid = tid) p.tracks) ~default:0 in
  let n = List.length p.tracks in
  let p = { p with tracks = List.map (fun t -> { t with clips = List.filter (fun c -> not (List.mem c.cid cids)) t.clips }) p.tracks } in
  List.fold_left (fun p (tid, c) ->
      let i = index tid + dtrack in
      let dest = if i >= 0 && i < n then (List.nth p.tracks i).tid else tid in
      map_track p dest (fun t -> { t with clips = sort_clips ({ c with at = c.at + dt } :: t.clips) }))
    p found

(* a clip's edges moved: its start (the source's frames with it) and its
   end, within its source's [0, source_len) *)
let trim p cid ~source_len ~start_by ~end_by =
  update_clip p cid (fun c ->
      let start_by = max start_by (- c.src_start) in
      let start_by = min start_by (c.len - 1) in
      let c = { c with at = c.at + start_by; src_start = c.src_start + start_by; len = c.len - start_by } in
      let len = max 1 (min (c.len + end_by) (source_len - c.src_start)) in
      { c with len; fade_in = min c.fade_in len; fade_out = min c.fade_out len })

(* a clip stretched and transposed: its start and length in the source
   made so (a stretch's ratio to the last), its fades as long as they were *)
let set_stretch p cid ~stretch ~pitch =
  update_clip p cid (fun c ->
      let stretch = Float.max 0.25 (Float.min 4. stretch) and pitch = Float.max (-24.) (Float.min 24. pitch) in
      let k = stretch /. c.stretch in
      let scale x = int_of_float (Float.round (float x *. k)) in
      let len = max 1 (scale c.len) in
      { c with stretch; pitch; src_start = scale c.src_start; len;
               fade_in = min (scale c.fade_in) len; fade_out = min (scale c.fade_out) len })

let set_gain p cid g = update_clip p cid (fun c -> { c with gain = Float.max 0. g })

let remove_clip p cid = { p with tracks = List.map (fun t -> { t with clips = List.filter (fun c -> c.cid <> cid) t.clips }) p.tracks }
let set_fades p cid ~fade_in ~fade_out =
  update_clip p cid (fun c -> { c with fade_in = max 0 (min fade_in c.len); fade_out = max 0 (min fade_out c.len) })

(* normalize: the clip's gain such that its peak (as measured: [peak],
   linear) reaches [target] (linear, 1.0 = 0 dBFS) *)
let normalize p cid ~peak ~target = if peak <= 0. then p else set_gain p cid (target /. peak)

(* ---- regions and markers ---- *)

let add_region p ~name a b =
  let rid, p = fresh p in
  let a, b = (min a b, max a b) in
  ({ p with regions = List.sort (fun x y -> compare x.rstart y.rstart) ({ rid; rname = name; rstart = a; rend = b } :: p.regions) }, rid)

let remove_region p rid = { p with regions = List.filter (fun r -> r.rid <> rid) p.regions }
let rename_region p rid name = { p with regions = List.map (fun r -> if r.rid = rid then { r with rname = name } else r) p.regions }

let add_marker p ~name at =
  let mid, p = fresh p in
  ({ p with markers = List.sort (fun x y -> compare x.mat y.mat) ({ mid; mname = name; mat = at } :: p.markers) }, mid)

let remove_marker p mid = { p with markers = List.filter (fun m -> m.mid <> mid) p.markers }
let move_marker p mid at =
  { p with markers = List.sort (fun x y -> compare x.mat y.mat)
               (List.map (fun m -> if m.mid = mid then { m with mat = max 0 at } else m) p.markers) }
(* a region's edges set (kept in order, at least a frame long) *)
let set_region p rid a b =
  let a = max 0 a and b = max 0 b in
  let a, b = (min a b, max (max a b) (min a b + 1)) in
  { p with regions = List.sort (fun x y -> compare x.rstart y.rstart)
               (List.map (fun r -> if r.rid = rid then { r with rstart = a; rend = b } else r) p.regions) }

(* ---- undo ---- *)

type history = { now : project; before : project list; after : project list }

let start p = { now = p; before = []; after = [] }
let apply h p = if p == h.now then h else { now = p; before = h.now :: h.before; after = [] }
let undo h = match h.before with p :: r -> { now = p; before = r; after = h.now :: h.after } | [] -> h
let redo h = match h.after with p :: r -> { now = p; before = h.now :: h.before; after = r } | [] -> h

(* ---- effects: a track's chain (Some tid) or the master's (None) ---- *)

let map_chain p where f =
  match where with
  | None -> { p with master_fx = f p.master_fx }
  | Some tid -> map_track p tid (fun t -> { t with fx = f t.fx })

let add_effect p where kind =
  let eid, p = fresh p in
  (map_chain p where (fun l -> l @ [ { eid; kind; values = Fx.defaults kind; bypass = false } ]), eid)

let map_effect p eid f =
  let g l = List.map (fun e -> if e.eid = eid then f e else e) l in
  { p with master_fx = g p.master_fx; tracks = List.map (fun t -> { t with fx = g t.fx }) p.tracks }

let remove_effect p eid =
  let g l = List.filter (fun e -> e.eid <> eid) l in
  let lanes l = List.filter (fun a -> match a.target with Param (e, _) -> e <> eid | _ -> true) l in
  { p with master_fx = g p.master_fx; tracks = List.map (fun t -> { t with fx = g t.fx; auto = lanes t.auto }) p.tracks }

let toggle_bypass p eid = map_effect p eid (fun e -> { e with bypass = not e.bypass })

(* a whole chain bypassed or back (a track's, or the master's: None),
   each insert keeping its own bypass *)
let toggle_chain p where =
  match where with
  | None -> { p with master_fx_off = not p.master_fx_off }
  | Some tid -> map_track p tid (fun t -> { t with fx_off = not t.fx_off })

let chain_off p where =
  match where with
  | None -> p.master_fx_off
  | Some tid -> (match find_track p tid with Some t -> t.fx_off | None -> false)

(* one setting changed: a new array (the project before keeps its own) *)
let set_param p eid i v =
  map_effect p eid (fun e ->
      let a = Array.copy e.values in
      if i < Array.length a then
        a.(i) <- (match List.nth_opt (Fx.params e.kind) i with
            | Some q -> Float.max q.Fx.lo (Float.min q.Fx.hi v)
            | None -> v);                       (* (a plugin not found now: as it is) *)
      { e with values = a })

(* an effect's kind changed, its settings kept (a convolution's response) *)
let set_kind p eid kind = map_effect p eid (fun e -> { e with kind })

(* an effect moved within its chain, to be its [k]th *)
let move_effect p eid k =
  let g l =
    match List.find_opt (fun e -> e.eid = eid) l with
    | None -> l
    | Some e ->
      let rest = List.filter (fun x -> x.eid <> eid) l in
      let k = max 0 (min (List.length rest) k) in
      List.filteri (fun i _ -> i < k) rest @ [ e ] @ List.filteri (fun i _ -> i >= k) rest in
  { p with master_fx = g p.master_fx; tracks = List.map (fun t -> { t with fx = g t.fx }) p.tracks }

(* an effect added with some settings of its own (the others its defaults) *)
let add_effect_with p where kind settings =
  let p, eid = add_effect p where kind in
  (map_effect p eid (fun e ->
       let v = Array.copy e.values in
       List.iter (fun (i, x) -> if i < Array.length v then v.(i) <- x) settings;
       { e with values = v }), eid)

(* plugins' settings fitted to what they are now (a project opened before
   the plugins were looked at, or a plugin changed since): those it had kept,
   its defaults for the rest; [p] itself when nothing is to fit *)
let fit_plugins p =
  let fit e = match e.kind with
    | Fx.Plugin _ ->
      let d = Fx.defaults e.kind in
      if d = [||] || Array.length d = Array.length e.values then e
      else { e with values = Array.mapi (fun i x -> if i < Array.length e.values then e.values.(i) else x) d }
    | _ -> e in
  let changed = ref false in
  let fitl l = List.map (fun e -> let e' = fit e in if e' != e then changed := true; e') l in
  let p' = { p with master_fx = fitl p.master_fx; tracks = List.map (fun t -> { t with fx = fitl t.fx }) p.tracks } in
  if !changed then p' else p

let find_effect p eid =
  match List.find_opt (fun e -> e.eid = eid) p.master_fx with
  | Some e -> Some (None, e)
  | None -> List.find_map (fun t -> Option.map (fun e -> (Some t.tid, e)) (List.find_opt (fun e -> e.eid = eid) t.fx)) p.tracks


(* ---- automation ---- *)

(* a lane's value at frame [t]: the line through its points; before the
   first and after the last, theirs *)
let value_at points t =
  let rec go = function
    | [] -> 0.
    | [ (_, v) ] -> v
    | (f0, v0) :: ((f1, v1) :: _ as rest) ->
      if t <= f0 then v0
      else if t < f1 then v0 +. (v1 -. v0) *. float (t - f0) /. float (f1 - f0)
      else go rest in
  go points

let lane_of tr target = List.find_opt (fun a -> a.target = target) tr.auto

let map_lane p tid target f =
  map_track p tid (fun t ->
      let pts = match lane_of t target with Some a -> a.points | None -> [] in
      let pts = List.sort (fun (a, _) (b, _) -> compare a b) (f pts) in
      let others = List.filter (fun a -> a.target <> target) t.auto in
      { t with auto = (if pts = [] then others else others @ [ { target; points = pts } ]) })

(* a point at frame [f] (one already there: replaced) *)
let set_point p tid target f v = map_lane p tid target (fun pts -> (max 0 f, v) :: List.filter (fun (g, _) -> g <> max 0 f) pts)

let remove_point p tid target f = map_lane p tid target (List.filter (fun (g, _) -> g <> f))

(* the point at [f] moved to [f'] with [v] *)
let move_point p tid target f f' v = set_point (remove_point p tid target f) tid target f' v

let clear_lane p tid target = map_lane p tid target (fun _ -> [])

let automated p = List.exists (fun t -> t.auto <> []) p.tracks

(* the project as its automation makes it at frame [t]: the settings the
   lanes drive set to their values *)
let at_time p t =
  if not (automated p) then p
  else
    { p with tracks = List.map (fun tr ->
          if tr.auto = [] then tr
          else
            List.fold_left (fun tr a ->
                let v = value_at a.points t in
                match a.target with
                | Volume -> { tr with volume = (if v <= -60. then 0. else 10. ** (v /. 20.)) }
                | Pan -> { tr with pan = Float.max (-1.) (Float.min 1. v) }
                | Param (eid, i) ->
                  { tr with fx = List.map (fun e ->
                        if e.eid = eid && i < Array.length e.values then begin
                          let vs = Array.copy e.values in vs.(i) <- v; { e with values = vs }
                        end else e) tr.fx })
              tr tr.auto) p.tracks }
