(* Game controllers over typed IPC (gamepad/1: hidpadd, in C). *)

type pad = { pad : int; name : string; axes : int; dpad : bool; buttons : int }
type state = { version : int; pressed : int; hat : int; axis : int array }

type _ request =
  | Pads : pad list request
  | State : int -> state request
  | Changed : int * int * int -> state request

let pad_codec =
  Wire.(conv
          (fun p -> ((p.pad, p.name), (p.axes, (if p.dpad then 1 else 0), p.buttons)))
          (fun ((pad, name), (axes, dpad, buttons)) -> { pad; name; axes; dpad = dpad <> 0; buttons })
          (pair (pair (field "pad" int) (field "name" string))
             (triple (field "axes" int) (field "dpad" int) (field "buttons" int))))

let state_codec =
  Wire.(conv
          (fun s -> ((s.version, s.pressed), (s.hat, Array.to_list s.axis)))
          (fun ((version, pressed), (hat, axis)) -> { version; pressed; hat; axis = Array.of_list axis })
          (pair (pair (field "version" int) (field "buttons" int))
             (pair (field "dpad" int) (field "axes" (list int)))))

let changed_args = Wire.(triple (field "pad" int) (field "version" int) (field "timeout" int))

module Protocol = struct
  let id = "gamepad/1"
  let summary = "Game controllers (hidpadd): their buttons, D-pads and sticks."
  let requests = Ipc.[
      request ~safe:true 0 "pads"
        "The game controllers plugged in: each one's number, name, how many axes (sticks, \
         triggers), whether it has a D-pad, how many buttons."
        Wire.unit (Wire.list pad_codec);
      request ~safe:true 1 "state"
        "A controller's state: its buttons (bit 0 the first), its D-pad (0 up to 7 clockwise, -1 \
         none pressed), its axes (-32767 to 32767, 0 in the middle); version moves at each change."
        Wire.(field "pad" int) state_codec;
      request ~safe:true 2 "changed"
        "The same, once it differs from that version (or timeout ms have passed, at most 10000)."
        changed_args state_codec ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Pads -> case 0
    | State p -> case 1; Wire.write w Wire.int p
    | Changed (p, v, t) -> case 2; Wire.write w changed_args (p, v, t)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Pads
    | 1 -> Request (State (Wire.read r Wire.int))
    | 2 -> let p, v, t = Wire.read r changed_args in Request (Changed (p, v, t))
    | n -> raise (Wire.Error (Printf.sprintf "gamepad: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Pads -> Wire.list pad_codec
    | State _ -> state_codec
    | Changed _ -> state_codec
end

module I = Ipc.Make (Protocol)
type t = I.client
let connect () = I.connect "gamepad"
let call = I.call

let first () =
  match connect () with
  | exception _ -> None
  | g -> (match call g Pads with p :: _ -> Some (g, p.pad) | [] -> None | exception _ -> None)

let state g pad = call g (State pad)

let up = 1 and down = 2 and left = 4 and right = 8

let directions s =
  let hat = match s.hat with
    | 0 -> up | 1 -> up lor right | 2 -> right | 3 -> down lor right | 4 -> down
    | 5 -> down lor left | 6 -> left | 7 -> up lor left | _ -> 0 in
  let stick =
    if Array.length s.axis < 2 then 0
    else (if s.axis.(0) < -16384 then left else if s.axis.(0) > 16384 then right else 0)
         lor (if s.axis.(1) < -16384 then up else if s.axis.(1) > 16384 then down else 0) in
  hat lor stick
