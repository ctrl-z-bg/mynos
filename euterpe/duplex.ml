(* Euterpe's side of soundd's duplex stream (sound.md's 9, mynos-nxp9.3):
   the card's input and output on its clock, in periods, through rings
   shared with soundd. The runtime's primitives for shared floats are
   called by name, so Euterpe still starts on a MyNOS without them (no
   recording there). *)

external has : string -> bool = "caml_mynos_has_primitive"
external call1 : string -> 'a -> 'r = "caml_mynos_call_primitive1"
external call2 : string -> 'a -> 'b -> 'r = "caml_mynos_call_primitive2"
external call3 : string -> 'a -> 'b -> 'c -> 'r = "caml_mynos_call_primitive3"

type floats = (float, Bigarray.float32_elt, Bigarray.c_layout) Bigarray.Array1.t

type t = {
  ch : int;                (* the stream's connection: soundd's word each period *)
  port : int;
  stream : int;
  mem : floats;            (* the header (16 words), then 16 input and 16 output periods *)
  period : int;
  rate : int;
}

let slots = 16
let header = 16                                   (* words: 64 bytes *)
(* the header's words (mynos_sound.h's mynos_sound_duplex_header) *)
let w_recorded = 0 and w_lead = 4 and w_round_trip = 5 and w_xruns = 6 and w_answered = 8

let available () = (try has "caml_mynos_floats_shared" with _ -> false)

let load d i : int = call2 "caml_mynos_floats_load32" d.mem i
let store d i (v : int) : unit = call3 "caml_mynos_floats_store32" d.mem i v

let recorded d = load d w_recorded
let lead d = load d w_lead
let round_trip d = load d w_round_trip
let xruns d = load d w_xruns

(* where input period i's frames are, and the output slot for it (stereo,
   interleaved: 2 period floats) *)
let input_at d i = header + (i mod slots) * d.period * 2
let output_at d i = header + slots * d.period * 2 + ((i + lead d) mod slots) * d.period * 2

(* the output for input period i written *)
let answer d i = store d w_answered ((i + lead d + 1) land 0xFFFFFFFF)

let open_ ~period =
  if not (available ()) then Error "this MyNOS records with no duplex stream (an older system)"
  else
    match Mynos.lookup "sound" with
    | exception _ -> Error "no sound service"
    | port ->
      let mem : floats = call1 "caml_mynos_floats_shared" (header + 2 * slots * period * 2) in
      let ch = Mynos.connect port in
      let w = Wire.writer () in
      Wire.write w Wire.string "sound/1";
      Wire.write w Wire.int 25;                    (* duplex *)
      Wire.write w Wire.int period;
      match
        Mynos.send ch (Wire.contents w);
        let sent : int = call2 "caml_mynos_floats_send_shared" ch mem in
        if sent < 0 then failwith "the rings not shared";
        Wire.reader (Mynos.recv ~timeout:5. ch)
      with
      | exception e -> (try Mynos.free_channel ch with _ -> ()); Error (Printexc.to_string e)
      | r ->
        if Wire.read r Wire.int = 0 then begin
          let stream = Wire.read r Wire.int in
          let rate = Wire.read r Wire.int in
          ignore (Wire.read r Wire.int);
          Ok { ch; port; stream; mem; period; rate }
        end else begin
          let why = try Wire.read r Wire.string with _ -> "refused" in
          (try Mynos.free_channel ch with _ -> ());
          Error why
        end

(* waits for the next input period: the periods recorded, or None (the
   stream ended) *)
let wait d = match Mynos.recv d.ch with _ -> Some (recorded d) | exception _ -> None

let close d =
  (try
     let c = Mynos.connect d.port in
     let w = Wire.writer () in
     Wire.write w Wire.string "sound/1";
     Wire.write w Wire.int 4;                     (* stop *)
     Wire.write w Wire.int d.stream;
     Mynos.send c (Wire.contents w);
     ignore (Mynos.recv ~timeout:3. c);
     Mynos.free_channel c
   with _ -> ());
  (try Mynos.free_channel d.ch with _ -> ())
