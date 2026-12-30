(* pantheon/1: see pantheon.mli *)

type answer = { status : int; output : string; errors : string; seconds : float }

type _ request =
  | Machines : (string * string) list request
  | Run : string * string * string * float -> answer request

let answer_codec =
  Wire.(conv
          (fun a -> ((a.status, a.output), (a.errors, a.seconds)))
          (fun ((status, output), (errors, seconds)) -> { status; output; errors; seconds })
          (pair (pair (field "status" int) (field "output" string))
             (pair (field "errors" string) (field "seconds" float))))

let run_codec =
  Wire.(pair (pair (field "machine" string) (field "command" string))
          (pair (field "input" string) (field "limit" float)))

let machines_codec = Wire.(list (pair (field "name" string) (field "what" string)))

module Protocol = struct
  let id = "pantheon/1"
  let summary =
    "Computers of the past (Pantheon): a command and a text in, what the command printed \
     out. Each request has a machine of its own, clean, thrown away after."
  let requests = Ipc.[
      request ~safe:true 0 "machines" "The machines there are: name, and what each is."
        Wire.unit machines_codec;
      request 1 "run"
        "Run a command on a machine, with a text as its standard input: its exit status, \
         output, errors, and the seconds it took. The command is for the machine's own \
         shell (on unix-v7, 1979: pr, nroff, spell, awk, sed, ed, cc...). limit: seconds, \
         0 for 10. Nothing stays on the machine after."
        run_codec answer_codec ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Machines -> Wire.write w Wire.int 0
    | Run (m, c, i, l) -> Wire.write w Wire.int 1; Wire.write w run_codec ((m, c), (i, l))

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Machines
    | 1 -> let (m, c), (i, l) = Wire.read r run_codec in Request (Run (m, c, i, l))
    | n -> raise (Wire.Error (Printf.sprintf "pantheon: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Machines -> machines_codec
    | Run _ -> answer_codec
end

module I = Ipc.Make (Protocol)

let call r = I.call (I.connect "pantheon") r
let machines () = call Machines
let run ?(limit = 0.) ~machine command text = call (Run (machine, command, text, limit))

type handler = I.handler = { handle : 'a. Ipc.caller -> 'a request -> 'a }
let serve h = I.serve "pantheon" h
