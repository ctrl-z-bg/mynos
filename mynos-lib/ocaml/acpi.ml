(* A PC's ACPI through acpid: see acpi.mli. *)

type _ request =
  | Power_off : unit request

module Protocol = struct
  let id = "acpi/1"
  let summary = "A PC's ACPI (acpid, ACPICA): the machine turned off as its firmware says."
  let requests = Ipc.[
      request 0 "power_off"
        "Turn the machine off: the firmware's _PTS, every GPE disabled and cleared, then sleep \
         state 5. Answered first, then done."
        Wire.unit Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    Wire.write w Wire.int (match r with Power_off -> 0)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Power_off
    | n -> raise (Wire.Error (Printf.sprintf "acpi: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Power_off -> Wire.unit
end

module I = Ipc.Make (Protocol)

let power_off () = I.call (I.connect "acpi") Power_off
