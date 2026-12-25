(* xbridge's sound (mynos-1vvg.10): sound/1 for the programs whose windows
   are on an X screen, played there: by the PulseAudio or PipeWire that
   PULSE_SERVER leads to (pulse.ml; X itself carries none). The streams a
   program writes to; not a microphone, nor soundd's shared rings, whose
   memory does not go to another machine. Connected only while there are
   streams, and 2 s more. *)

module S = Sound
module I = Ipc.Make (Sound.Protocol)

type entry = { pid : int; s : Pulse.stream; p : Pulse.t; mutable own : int }

let m = Mutex.create ()
let locked f = Mutex.lock m; Fun.protect ~finally:(fun () -> Mutex.unlock m) f
let streams : (int, entry) Hashtbl.t = Hashtbl.create 4
let last = ref 0
let server : Pulse.t option ref = ref None
let used = ref 0.
let connecting = Mutex.create ()
let level = ref 100                               (* all of them *)

let connection () =
  Mutex.lock connecting;
  Fun.protect ~finally:(fun () -> Mutex.unlock connecting) (fun () ->
      used := Unix.gettimeofday ();
      match !server with
      | Some p when p.Pulse.down = None -> p
      | _ ->
        let p = Pulse.connect (Option.value (Sys.getenv_opt "PULSE_SERVER") ~default:"") in
        server := Some p; p)

let start pid rate =
  if rate < 8000 || rate > 96000 then failwith "invalid: a rate of 8000 to 96000 Hz";
  let p = connection () in
  let s = Pulse.open_stream p ~rate ~level:!level in
  locked (fun () -> incr last; Hashtbl.replace streams !last { pid; s; p; own = 100 }; !last)

let find pid id =
  match locked (fun () -> Hashtbl.find_opt streams id) with
  | Some e when e.pid = pid -> e
  | _ -> failwith "invalid: no such stream"

let drop id = locked (fun () -> Hashtbl.remove streams id; used := Unix.gettimeofday ())

let set_level e = Pulse.set_volume e.p e.s (e.own * !level / 100)

(* (nobody's: it plays on when the program has ended, as soundd's) *)
let tone hz ms =
  let pid = Mynos.getpid () in
  let rate = S.rate in
  let hz = max 20 (min hz 10000) and n = rate * max 0 (min ms 10000) / 1000 in
  let b = Bytes.create (4 * n) in
  for i = 0 to n - 1 do
    let v = if i * hz * 2 / rate land 1 = 0 then 6000 else -6000 in
    Bytes.set_int16_le b (4 * i) v; Bytes.set_int16_le b (4 * i + 2) v
  done;
  let id = start pid rate in
  let e = find pid id in
  ignore (Thread.create (fun () ->
      (try Pulse.write e.p e.s (Bytes.unsafe_to_string b); Pulse.close e.p e.s with Pulse.Error _ -> ());
      drop id) ())

let handle : type a. int -> a S.request -> a = fun pid req ->
  try match req with
    | S.Info -> S.rate, 2
    | S.Output -> 48000, 2
    | S.Open -> start pid S.rate
    | S.Open_at rate -> start pid rate
    | S.Write (id, d) -> let e = find pid id in Pulse.write e.p e.s d
    | S.Close id -> let e = find pid id in Fun.protect ~finally:(fun () -> drop id) (fun () -> Pulse.close e.p e.s)
    | S.Stop id -> let e = find pid id in Fun.protect ~finally:(fun () -> drop id) (fun () -> Pulse.stop e.p e.s)
    | S.Tone (hz, ms) -> tone hz ms
    | S.Volume v ->
      if v >= 0 then begin
        level := min v 100;
        List.iter (fun e -> try set_level e with Pulse.Error _ -> ())
          (locked (fun () -> List.of_seq (Hashtbl.to_seq_values streams)))
      end; !level
    | S.Stream_volume (id, v) ->
      let e = find pid id in
      if v >= 0 then begin e.own <- min v 100; set_level e end; e.own
    | S.Position id -> let e = find pid id in Pulse.position e.p e.s
    | S.Pause (id, on) -> let e = find pid id in Pulse.pause e.p e.s on
    | S.Input -> 0, 0, 0
    | _ -> failwith "denied: only streams that a program writes play on another machine's screen"
  with Pulse.Error why -> failwith ("the sound there: " ^ why)

(* each second: programs that ended; the connection nobody uses *)
let tidy alive =
  let gone = locked (fun () -> Hashtbl.fold (fun id e l -> if alive e.pid then l else (id, e) :: l) streams []) in
  List.iter (fun (id, e) -> drop id; try Pulse.stop e.p e.s with Pulse.Error _ -> ()) gone;
  if locked (fun () -> Hashtbl.length streams = 0) && Unix.gettimeofday () -. !used > 2. && Mutex.try_lock connecting
  then begin
    Option.iter Pulse.shut !server; server := None;
    Mutex.unlock connecting
  end

let idle () = !server = None
