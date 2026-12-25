(* xbridge's sound (mynos-1vvg.10): sound/1 for the programs whose windows
   are on an X screen, played there: by the PulseAudio or PipeWire that
   PULSE_SERVER leads to (pulse.ml; X itself carries none). The streams a
   program writes to; not a microphone, nor soundd's shared rings, whose
   memory does not go to another machine. Connected only while there are
   streams, and 2 s more. *)

module S = Sound
module I = Ipc.Make (Sound.Protocol)

(* for: the program it plays for, when mediad plays on its behalf *)
type entry = { pid : int; on_behalf : int; s : Pulse.stream; p : Pulse.t; mutable own : int }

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

let start ?on_behalf pid rate =
  if rate < 8000 || rate > 96000 then failwith "invalid: a rate of 8000 to 96000 Hz";
  let p = connection () in
  let s = Pulse.open_stream p ~rate ~level:!level in
  locked (fun () -> incr last; Hashtbl.replace streams !last { pid; on_behalf = Option.value on_behalf ~default:pid; s; p; own = 100 }; !last)

let find pid id =
  match locked (fun () -> Hashtbl.find_opt streams id) with
  | Some e when e.pid = pid -> e
  | _ -> failwith "invalid: no such stream"

let drop id = locked (fun () -> Hashtbl.remove streams id; used := Unix.gettimeofday ())

(* passes: a program of the session gives one to a service that plays on
   its behalf (mediad), which is not of the session; bound to who first
   shows it, for one stream at a time *)
type pass = { granter : int; mutable bearer : int; mutable stream : int }
let passes : (string, pass) Hashtbl.t = Hashtbl.create 4

let new_pass granter =
  let key = Ssh_x11.hex (Ssh_wire.random 16) in
  locked (fun () -> Hashtbl.replace passes key { granter; bearer = 0; stream = 0 });
  key

let pass_of pid key =
  match locked (fun () -> Hashtbl.find_opt passes key) with
  | Some p when p.bearer = 0 || p.bearer = pid || p.granter = pid -> p
  | _ -> failwith "invalid: no such pass"

let end_stream id =
  match locked (fun () -> Hashtbl.find_opt streams id) with
  | None -> ()
  | Some e -> Fun.protect ~finally:(fun () -> drop id) (fun () -> try Pulse.stop e.p e.s with Pulse.Error _ -> ())

(* what a program that is not of the session may ask: with a pass, and of
   its own streams (find) *)
let guest : type a. a S.request -> bool = function
  | S.Open_pass _ | S.Pass_over _ | S.Write _ | S.Close _ | S.Stop _
  | S.Stream_volume _ | S.Position _ | S.Pause _ -> true
  | _ -> false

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
    (* (the server asked now: who plays with the pass has nobody to tell) *)
    | S.Pass -> ignore (connection ()); new_pass pid
    | S.Open_pass (key, rate) ->
      let p = pass_of pid key in
      p.bearer <- pid;
      end_stream p.stream;
      p.stream <- start ~on_behalf:p.granter pid rate;
      p.stream
    | S.Pass_over key ->
      let p = pass_of pid key in
      locked (fun () -> Hashtbl.remove passes key);
      end_stream p.stream
    | _ -> failwith "denied: only streams that a program writes play on another machine's screen"
  with Pulse.Error why -> failwith ("the sound there: " ^ why)

(* each second: programs that ended; the connection nobody uses *)
let tidy alive =
  let mine = locked (fun () -> List.of_seq (Hashtbl.to_seq passes)) in
  List.iter (fun (key, p) -> if not (alive p.granter) then locked (fun () -> Hashtbl.remove passes key)) mine;
  let gone = locked (fun () -> Hashtbl.fold (fun id e l -> if alive e.pid && alive e.on_behalf then l else (id, e) :: l) streams []) in
  List.iter (fun (id, e) -> drop id; try Pulse.stop e.p e.s with Pulse.Error _ -> ()) gone;
  if locked (fun () -> Hashtbl.length streams = 0) && Unix.gettimeofday () -. !used > 2. && Mutex.try_lock connecting
  then begin
    Option.iter Pulse.shut !server; server := None;
    Mutex.unlock connecting
  end

let idle () = !server = None
