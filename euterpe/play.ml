(* Euterpe's playing (doc/decisions/daw.md): a thread renders the mix
   (Mix.render: what a render writes) a block at a time, some 125 ms ahead
   of the card, measures it (Meter), and writes it to a soundd stream at
   the project's rate (soundd resamples to the card's). A knob turned is
   heard after what is queued: a fraction of a second. The playhead is the
   card's own count of frames played. *)

type t = {
  mutable stream : Sound.stream option;
  mutable stop : bool;
  mutable from : int;                  (* the timeline's frame where it began *)
  mutable rendered : int;              (* frames written so far *)
  mutable thread : (unit -> unit) option;   (* its join: a domain of its own where there are cores to spare *)
  mutable failed : string;
  mutable ended : int option;          (* it played to the project's end there (not stopped): the playhead's place *)
}

let make () = { stream = None; stop = false; from = 0; rendered = 0; thread = None; failed = ""; ended = None }

let playing t = t.thread <> None && not t.stop

let block = 2048

(* a function run apart: in a domain of its own where there are cores to
   spare (mynos-dchy.32: the mix not sharing a core with the window), else
   a thread (one processor: as before); its join *)
let apart (f : unit -> unit) : unit -> unit =
  if Pool.size > 1 then (let d = Domain.spawn (fun () -> Pool.small_heap (); f ()) in fun () -> Domain.join d)
  else (let t = Thread.create f () in fun () -> Thread.join t)
let detach f = let (_join : unit -> unit) = apart f in ()

(* the mix as 16-bit stereo, clipped *)
let to_pcm16 (a : float array) n =
  let b = Bytes.create (4 * n) in
  for i = 0 to 2 * n - 1 do
    let v = a.(i) in
    let v = if v > 1. then 1. else if v < -1. then -1. else v in
    Bytes.set_int16_le b (2 * i) (int_of_float (v *. 32767.))
  done;
  Bytes.unsafe_to_string b

(* playing from [from]: [project ()] read at every block (an edit heard at
   once), [read] the sources, [meter] fed (under [meter_lock]) *)
(* (~endless: past the project's end, silence, until stopped: recording
   from a microphone against it; else it ends with the project's last clip,
   what it holds played out, mynos-dchy.58) *)
let start ?(endless = false) t ~(project : unit -> Edit.project) ~(read : Mix.reader) ~meter ~meter_lock ~master ~from =
  (* (a playing that ended by itself: its thread joined first) *)
  if t.stop then begin
    (match t.thread with Some join -> join () | None -> ());
    t.thread <- None
  end;
  if t.thread = None then begin
    t.stop <- false; t.from <- from; t.rendered <- 0; t.failed <- ""; t.ended <- None;
    let rate = (project ()).Edit.rate in
    match Sound.open_stream ~rate () with
    | exception e -> t.failed <- "no sound: " ^ Printexc.to_string e
    | st ->
      t.stream <- Some st;
      let buf = Array.make (2 * block) 0. in
      let fx_state = Mix.state ~live:true rate in              (* (its effects' tails and memories, its own) *)
      let ahead = rate / 8 in
      let body () =
        let finish = ref false in
        (try
           while not t.stop && not !finish do
             let _, queued = Sound.position st in
             if queued < ahead then begin
               let p = project () in
               let pos = from + t.rendered in
               if not endless && pos >= Edit.length p then finish := true
               else begin
                 Mix.render ~master:(master ()) ~measure:true ~st:fx_state p read pos block buf;
                 Mutex.protect meter_lock (fun () -> Meter.feed meter buf 0 block);
                 Sound.write st (to_pcm16 buf block);
                 t.rendered <- t.rendered + block
               end
             end else Unix.sleepf 0.01
           done
         with e -> t.failed <- Printexc.to_string e);
        (* (at the end: what is queued heard first; stopped: at once) *)
        (try if !finish && not t.stop then Sound.close st else Sound.stop st with _ -> ());
        (* (played to the end: the playhead there, not where the card's count
           last was, a little short of it) *)
        if !finish && not t.stop then t.ended <- Some (max from (Edit.length (project ())));
        Mix.close fx_state;
        t.stream <- None;
        t.stop <- true in
      t.thread <- Some (apart body)
  end

let stop t =
  t.stop <- true;
  (match t.thread with Some join -> join () | None -> ());
  t.thread <- None

(* where the sound heard now is on the timeline *)
let position t =
  match t.stream with
  | Some st -> (try t.from + fst (Sound.position st) with _ -> t.from + t.rendered)
  | None -> t.from + t.rendered
