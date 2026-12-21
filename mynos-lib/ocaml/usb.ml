(* The USB devices over typed IPC: see usb.mli. The service is in C
   (services/usb/usbd.c), which follows the case numbers below; its claim,
   release and control (3 to 5) are for class drivers, in C too so far. *)

type interface = { number : int; cls : int; subclass : int; protocol : int; holder : int }

type device = {
  id : int; place : string; vendor : int; product : int; dclass : int;
  speed : string; name : string; interfaces : interface list;
}

type _ request =
  | Devices : (int * device list) request
  | Changed : int -> int request
  | Configuration : int -> string request
  | Configuration_at : (int * int) -> string request
  | Off : unit request

let interface_codec =
  Wire.(conv
          (fun i -> ((i.number, i.cls), (i.subclass, i.protocol, i.holder)))
          (fun ((number, cls), (subclass, protocol, holder)) ->
             { number; cls; subclass; protocol; holder })
          (pair (pair (field "number" int) (field "class" int))
             (triple (field "subclass" int) (field "protocol" int) (field "holder" int))))

let device_codec =
  Wire.(conv
          (fun d -> ((d.id, d.place), (d.vendor, d.product, d.dclass), (d.speed, d.name, d.interfaces)))
          (fun ((id, place), (vendor, product, dclass), (speed, name, interfaces)) ->
             { id; place; vendor; product; dclass; speed; name; interfaces })
          (triple (pair (field "id" int) (field "place" string))
             (triple (field "vendor" int) (field "product" int) (field "class" int))
             (triple (field "speed" string) (field "name" string)
                (field "interfaces" (list interface_codec)))))

let devices_codec = Wire.(pair (field "changes" int) (field "devices" (list device_codec)))

module Protocol = struct
  let id = "usb/1"
  let summary = "The USB devices, for the drivers of each kind of them."
  let requests = Ipc.[
      request ~safe:true 0 "devices"
        "The devices connected, and the counter that changed takes."
        Wire.unit devices_codec;
      request ~safe:true 1 "changed"
        "Waits until a device comes or goes, if none has since that counter: the counter now."
        Wire.(field "changes" int) Wire.int;
      request ~safe:true 2 "configuration"
        "A device's configuration descriptors, as it gave them."
        Wire.(field "id" int) Wire.string;
      request ~safe:true 11 "configuration at"
        "A device's configuration number index (0 to its count less 1), its descriptors, as it \
         gave them: to choose another than the first."
        Wire.(pair (field "id" int) (field "index" int)) Wire.string;
      request 14 "off"
        "The controllers stopped, their ports given back to the firmware: init's, at the \
         machine's power-off, after the disks wrote what they had."
        Wire.unit Wire.unit ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    let case n = Wire.write w Wire.int n in
    match r with
    | Devices -> case 0
    | Changed n -> case 1; Wire.write w Wire.int n
    | Configuration id -> case 2; Wire.write w Wire.int id
    | Configuration_at (id, i) -> case 11; Wire.write w Wire.int id; Wire.write w Wire.int i
    | Off -> case 14

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Devices
    | 1 -> Request (Changed (Wire.read r Wire.int))
    | 2 -> Request (Configuration (Wire.read r Wire.int))
    | 11 -> let id = Wire.read r Wire.int in Request (Configuration_at (id, Wire.read r Wire.int))
    | 14 -> Request Off
    | n -> raise (Wire.Error (Printf.sprintf "usb: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Devices -> devices_codec
    | Changed _ -> Wire.int
    | Configuration _ -> Wire.string
    | Configuration_at _ -> Wire.string
    | Off -> Wire.unit
end

module I = Ipc.Make (Protocol)
type t = I.client
let connect () = I.connect "usb"
let call = I.call

let class_name = function
  | 1 -> "audio" | 2 | 10 -> "communications" | 3 -> "input (HID)" | 6 -> "camera (pictures)"
  | 7 -> "printer" | 8 -> "storage" | 9 -> "hub" | 11 -> "smart card" | 14 -> "video"
  | 0xE0 -> "wireless" | 0xFF -> "its maker's own" | n -> Printf.sprintf "class %d" n
