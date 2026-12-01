(* MyNOS BASIC's sound: PLAY's music in the background, as on the MSX
   (the program goes on while it plays), SOUND and BEEP. A thread makes
   square waves and gives them to soundd (Sound, a stream); Esc stops
   them at once.

   PLAY's music is the MSX's MML: notes C D E F G A B, with # or + (a
   sharp), - (a flat), a length (4 a quarter) and dots; R a rest; O the
   octave (1-8, 4 to start), < and > one down and up; L the length of the
   notes without one (4); T the tempo, quarters a minute (120); V the
   volume (0-15, 8). *)

let rate = Sound.rate

type note = { hz : float; secs : float; volume : int }    (* hz 0: a rest *)

type t = {
  queue : note Queue.t;
  lock : Mutex.t;
  ready : Condition.t;
  mutable stream : Sound.stream option;
  mutable generation : int;                 (* stop: what was queued before is dropped *)
}

(* {1 MML} *)

let parse mml =
  let s = String.uppercase_ascii mml in
  let n = String.length s in
  let i = ref 0 in
  let tempo = ref 120 and octave = ref 4 and length = ref 4 and volume = ref 8 in
  let out = ref [] in
  let number () =
    let st = !i in
    while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do incr i done;
    if !i = st then None else Some (int_of_string (String.sub s st (!i - st))) in
  let dots () = let d = ref 0 in while !i < n && s.[!i] = '.' do incr d; incr i done; !d in
  let duration len d =
    let quarter = 60. /. float !tempo in
    let base = quarter *. 4. /. float len in
    let rec add b k = if k = 0 then b else b +. add (b /. 2.) (k - 1) in
    add base d in
  let bad what = Error (Printf.sprintf "Bad music: %s at %d" what (!i + 1)) in
  let rec go () =
    if !i >= n then Ok (List.rev !out)
    else begin
      let c = s.[!i] in
      incr i;
      match c with
      | ' ' | '\t' -> go ()
      | 'A' .. 'G' | 'R' | 'N' ->
        let semis =
          if c = 'R' then None
          else if c = 'N' then (match number () with Some k -> Some (k - 1 - 12 * (!octave - 1)) | None -> Some (-1000))
          else begin
            let base = match c with 'C' -> 0 | 'D' -> 2 | 'E' -> 4 | 'F' -> 5 | 'G' -> 7 | 'A' -> 9 | _ -> 11 in
            let acc = if !i < n && (s.[!i] = '#' || s.[!i] = '+') then (incr i; 1)
              else if !i < n && s.[!i] = '-' then (incr i; -1) else 0 in
            Some (base + acc)
          end in
        (match semis with
         | Some k when k = -1000 -> bad "N needs a number"
         | _ ->
           let len = match (if c = 'N' then None else number ()) with Some l -> l | None -> !length in
           if len < 1 || len > 64 then bad "a length from 1 to 64"
           else begin
             let d = dots () in
             let secs = duration len d in
             let hz = match semis with
               | None -> 0.
               | Some k -> 440. *. Float.pow 2. (float ((!octave - 4) * 12 + k - 9) /. 12.) in
             out := { hz; secs; volume = !volume } :: !out;
             go ()
           end)
      | 'O' -> (match number () with Some o when o >= 1 && o <= 8 -> octave := o; go () | _ -> bad "an octave from 1 to 8")
      | 'L' -> (match number () with Some l when l >= 1 && l <= 64 -> length := l; go () | _ -> bad "a length from 1 to 64")
      | 'T' -> (match number () with Some t when t >= 32 && t <= 255 -> tempo := t; go () | _ -> bad "a tempo from 32 to 255")
      | 'V' -> (match number () with Some v when v >= 0 && v <= 15 -> volume := v; go () | _ -> bad "a volume from 0 to 15")
      | '<' -> if !octave > 1 then decr octave; go ()
      | '>' -> if !octave < 8 then incr octave; go ()
      | _ -> bad (Printf.sprintf "%c" c)
    end in
  go ()

(* {1 Samples} *)

(* a note's samples: a square wave, stereo, 16 bits; its last 5 ms fade *)
let samples note =
  let count = int_of_float (note.secs *. float rate) in
  let b = Bytes.create (count * 4) in
  let amp = float note.volume /. 15. *. 6000. in
  let fade = max 1 (rate / 200) in
  let period = if note.hz > 0. then float rate /. note.hz else 0. in
  for k = 0 to count - 1 do
    let v =
      if note.hz <= 0. || note.volume = 0 then 0
      else begin
        let phase = Float.rem (float k) period in
        let a = if k > count - fade then amp *. float (count - k) /. float fade else amp in
        int_of_float (if phase < period /. 2. then a else -. a)
      end in
    Bytes.set_int16_le b (4 * k) v;
    Bytes.set_int16_le b (4 * k + 2) v
  done;
  Bytes.to_string b

let player t =
  while true do
    let note, gen = Mutex.protect t.lock (fun () ->
        while Queue.is_empty t.queue do Condition.wait t.ready t.lock done;
        (Queue.pop t.queue, t.generation)) in
    let data = samples note in
    (* in pieces of a tenth of a second, so that a stop is felt *)
    let piece = rate / 10 * 4 in
    let n = String.length data in
    let i = ref 0 in
    while !i < n && Mutex.protect t.lock (fun () -> gen = t.generation) do
      let len = min piece (n - !i) in
      (match t.stream with
       | Some s -> (try Sound.write s (String.sub data !i len) with _ -> ())
       | None -> ());
      i := !i + len
    done
  done

let create () =
  match Sound.open_stream () with
  | exception _ -> None
  | stream ->
    let t = { queue = Queue.create (); lock = Mutex.create (); ready = Condition.create ();
              stream = Some stream; generation = 0 } in
    ignore (Thread.create (fun () -> try player t with _ -> ()) ());
    Some t

let add t notes =
  Mutex.protect t.lock (fun () ->
      List.iter (fun n -> Queue.add n t.queue) notes;
      Condition.signal t.ready)

let play t mml =
  match parse mml with
  | Ok notes -> add t notes; Ok ()
  | Error e -> Error e

let tone t hz secs = add t [ { hz; secs; volume = 10 } ]

(* everything stops: what is queued, what the stream holds *)
let stop t =
  Mutex.protect t.lock (fun () ->
      Queue.clear t.queue;
      t.generation <- t.generation + 1);
  match t.stream with
  | Some s ->
    (try Sound.stop s with _ -> ());
    t.stream <- (try Some (Sound.open_stream ()) with _ -> None)
  | None -> ()
