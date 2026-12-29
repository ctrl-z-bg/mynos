(* A PC's ACPI through acpid: see acpi.mli. *)

type part = { kind : string; path : string; hid : string; state : string }

type _ request =
  | Power_off : unit request
  | Parts : part list request

let part_codec =
  Wire.(conv (fun p -> (p.kind, p.path, (p.hid, p.state)))
          (fun (kind, path, (hid, state)) -> { kind; path; hid; state })
          (triple (field "kind" string) (field "path" string)
             (pair (field "hid" string) (field "state" string))))

module Protocol = struct
  let id = "acpi/1"
  let summary = "A PC's ACPI (acpid, ACPICA): the machine turned off as its firmware says."
  let requests = Ipc.[
      request 0 "power_off"
        "Turn the machine off: the firmware's _PTS, every GPE disabled and cleared, then sleep \
         state 5. Answered first, then done."
        Wire.unit Wire.unit;
      request ~safe:true 1 "parts"
        "What acpid found and serves (hwsupport): each battery (PNP0C0A), AC adapter (ACPI0003), \
         lid (PNP0C0D), power button (PNP0C0C, or the fixed one: hid \"fixed\") and embedded \
         controller (PNP0C09): its kind (battery, ac, lid, button, ec), its path in the namespace, \
         its _HID, and its state in a few words."
        Wire.unit (Wire.list part_codec) ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    Wire.write w Wire.int (match r with Power_off -> 0 | Parts -> 1)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Power_off
    | 1 -> Request Parts
    | n -> raise (Wire.Error (Printf.sprintf "acpi: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Power_off -> Wire.unit
    | Parts -> Wire.list part_codec
end

module I = Ipc.Make (Protocol)

let power_off () = I.call (I.connect "acpi") Power_off
let parts () = I.call (I.connect "acpi") Parts
