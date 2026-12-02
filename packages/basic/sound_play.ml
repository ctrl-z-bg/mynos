(* MyNOS BASIC's sound: PLAY's music in the background, as on the MSX
   (the program goes on while it plays), SOUND and BEEP; since phase 4
   (doc/decisions/basic.md, "Sound") on the MSX's own sound chip, the
   AY-3-8910 that MyNOS emulates for its MSX (packages/retro/ay8910.ml):
   three voices, the chip's channels A, B and C, each with its queue of
   notes (mml.ml reads them); one envelope and one noise for the three,
   as the chip has.

   A thread runs the chip 5 ms at a time: at each step a voice whose note
   has ended takes its next one, and the chip's registers are written for
   it; the samples go to soundd (Sound, a stream), 50 ms a write. Esc
   stops everything at once. *)

let cpu_clock = 3579545                 (* the MSX's: the chip counts T-states of it *)
let chip_clock = 1789772
let step_t = cpu_clock / 200            (* 5 ms *)
let step = float step_t /. float cpu_clock

type voice = {
  queue : Mml.note Queue.t;
  mutable cur : Mml.note option;
  mutable left : float;                 (* of the note sounding, in seconds *)
  mutable until : float;                (* when its music ends (uptime): PLAY(n) *)
}

type t = {
  chip : Ay8910.t;
  voices : voice array;
  lock : Mutex.t;                       (* the voices and the chip *)
  ready : Condition.t;
  mutable stream : Sound.stream option;
  mutable generation : int;             (* stop: what was being made is dropped *)
}

let reg t r v = Ay8910.select t.chip r; Ay8910.write t.chip ~tstate:0 v

(* a voice's note begins: its registers *)
let start t ch (n : Mml.note) =
  if n.hz > 0. then begin
    let p = max 1 (min 4095 (int_of_float (Float.round (float chip_clock /. (16. *. n.hz))))) in
    reg t (2 * ch) (p land 0xFF);
    reg t (2 * ch + 1) (p lsr 8)
  end;
  if n.mix > 0 then reg t 6 n.noise;
  match n.envelope with
  | Some (shape, period) when n.hz > 0. ->
    reg t 11 (period land 0xFF);
    reg t 12 (period lsr 8);
    reg t 13 shape;                     (* written again: the envelope starts again, as on the MSX *)
    reg t (8 + ch) 16
  | _ -> reg t (8 + ch) (if n.hz > 0. then n.volume else 0)

(* the mixer: each voice's note and noise, on or off (port A in, B out) *)
let mixer t =
  let v = ref 0xBF in
  Array.iteri (fun ch vc ->
      match vc.cur with
      | Some n when n.Mml.hz > 0. ->
        if n.mix <= 1 then v := !v land lnot (1 lsl ch);
        if n.mix >= 1 then v := !v land lnot (8 lsl ch)
      | _ -> ()) t.voices;
  reg t 7 !v

let busy t = Array.exists (fun v -> v.cur <> None || not (Queue.is_empty v.queue)) t.voices

(* one step of 5 ms, under the lock: the voices' notes, the chip's samples *)
let one_step t =
  Array.iteri (fun ch v ->
      let rec next () =
        if v.cur = None || v.left <= 0. then
          match Queue.take_opt v.queue with
          | Some n ->
            v.cur <- Some n;
            v.left <- v.left +. n.Mml.secs;
            start t ch n;
            if v.left <= 0. then next ()
          | None -> if v.cur <> None then (v.cur <- None; v.left <- 0.; reg t (8 + ch) 0) in
      next ()) t.voices;
  mixer t;
  let s = Ay8910.samples t.chip ~frame_tstates:step_t in
  Array.iter (fun v -> if v.cur <> None then v.left <- v.left -. step) t.voices;
  s

let player t =
  while true do
    let gen = Mutex.protect t.lock (fun () ->
        while not (busy t) do Condition.wait t.ready t.lock done;
        t.generation) in
    let b = Buffer.create 8820 in
    let k = ref 0 in
    while !k < 10 && Mutex.protect t.lock (fun () ->
        if busy t && gen = t.generation then (Buffer.add_string b (one_step t); true) else false) do
      incr k
    done;
    if Mutex.protect t.lock (fun () -> gen = t.generation) then
      match t.stream with
      | Some s -> (try Sound.write s (Buffer.contents b) with _ -> ())
      | None -> ()
  done

let create () =
  match Sound.open_stream () with
  | exception _ -> None
  | stream ->
    let chip = Ay8910.create ~clock:chip_clock ~cpu_clock in
    Ay8910.set_on chip true;
    let voices = Array.init 3 (fun _ -> { queue = Queue.create (); cur = None; left = 0.; until = 0. }) in
    let t = { chip; voices; lock = Mutex.create (); ready = Condition.create ();
              stream = Some stream; generation = 0 } in
    ignore (Thread.create (fun () -> try player t with _ -> ()) ());
    Some t

let total notes = List.fold_left (fun a n -> a +. n.Mml.secs) 0. notes

let rest secs = { Mml.hz = 0.; secs; volume = 0; envelope = None; mix = 0; noise = 16 }

(* the voices' music added, [given.(ch)]: those given start together *)
let add t (given : Mml.note list option array) =
  let now = Mynos.uptime () in
  Mutex.protect t.lock (fun () ->
      let begins = ref now in
      Array.iteri (fun ch g -> if g <> None then begins := Float.max !begins t.voices.(ch).until) given;
      Array.iteri (fun ch g ->
          match g with
          | None -> ()
          | Some notes ->
            let v = t.voices.(ch) in
            let from = Float.max now v.until in
            if !begins > from then Queue.add (rest (!begins -. from)) v.queue;
            List.iter (fun n -> Queue.add n v.queue) notes;
            v.until <- !begins +. total notes) given;
      Condition.signal t.ready)

(* PLAY a$, b$, c$: an empty string adds nothing to its voice *)
let play t strings =
  let parsed = List.map (fun s -> if s = "" then Ok None else Result.map Option.some (Mml.parse s)) strings in
  match List.find_map (function Error e -> Some e | Ok _ -> None) parsed with
  | Some e -> Error e
  | None ->
    let given = Array.make 3 None in
    List.iteri (fun ch p -> match p with Ok g when ch < 3 -> given.(ch) <- g | _ -> ()) parsed;
    add t given;
    Ok ()

let tone t hz secs =
  add t [| Some [ { (rest secs) with hz; volume = 10 } ]; None; None |]

(* PLAY(n): voice n's music still playing; 0: any voice's *)
let playing t n =
  let now = Mynos.uptime () in
  Mutex.protect t.lock (fun () ->
      if n = 0 then Array.exists (fun v -> v.until > now) t.voices
      else n >= 1 && n <= 3 && t.voices.(n - 1).until > now)

(* everything stops: what is queued, what the stream holds *)
let stop t =
  Mutex.protect t.lock (fun () ->
      Array.iter (fun v -> Queue.clear v.queue; v.cur <- None; v.left <- 0.; v.until <- 0.) t.voices;
      for ch = 0 to 2 do reg t (8 + ch) 0 done;
      t.generation <- t.generation + 1);
  match t.stream with
  | Some s ->
    (try Sound.stop s with _ -> ());
    t.stream <- (try Some (Sound.open_stream ()) with _ -> None)
  | None -> ()
