(* The disks service's protocol, disks/1 (doc/decisions/disks.md 2,
   mynos-onhm.2): the drives, their partitions and formats changed by an
   administrator. Its clients: the disk command, the Disks window, the
   installer; the file services ask whether it is at work on a drive before
   they mount it again (services/fs/drives.ml).

   A change is a job: a drive and a list of operations, checked first (the
   plan: what will be written, nothing written), then carried out. The
   service lets the drive's volumes go before it writes (refused while
   files are open there), never writes the drive MyNOS runs from, and
   announces the drive again after, so that its volumes are mounted. *)

type op =
  | New of Parttab.scheme
      (* a new, empty table: every partition of the old one gone *)
  | Add of int * int * string * string
      (* (size, at, kind, name): a partition of [size] sectors (0: the
         whole gap) at sector [at] (0: the first gap that holds it); [kind]
         what it is for: fat32, fat16, ext2, esp, linux, data, swap, ntfs,
         or an MBR type (0x0C) or a GPT type's GUID; [name] a GPT's *)
  | Remove of int                 (* partition n (from 1) *)
  | Resize of int * int           (* partition n to size sectors (0: as far as the room after it) *)
  | Active of int                 (* an MBR's partition n the active one *)
  | Name of int * string          (* a GPT's partition named *)
  | Type of int * string          (* its type, as Add's kind *)
  | Format of int * string * string
      (* partition n (0: the whole drive, no table) made an empty volume of
         a format (fat, fat16, fat32) with a label *)

type job = { drive : string; ops : op list; plan_only : bool }

type drive = {
  name : string;                  (* its block service: usb0, ahci0 *)
  sectors : int;
  model : string;
  system : bool;                  (* MyNOS runs from it: never written *)
  mounted : string list;          (* where its volumes are *)
  table : string list;            (* its table, described (Parttab.describe); [] if none *)
}

let service = "disks"

let scheme_codec = Wire.conv (function Parttab.Mbr -> 0 | Parttab.Gpt -> 1)
    (function 1 -> Parttab.Gpt | _ -> Parttab.Mbr) Wire.int

let op_codec : op Wire.t =
  let open Wire in
  variant [
    case ~name:"new" 0 scheme_codec (fun s -> New s) (function New s -> Some s | _ -> None);
    case ~name:"add" 1 (pair (pair int int) (pair string string))
      (fun ((size, at), (kind, name)) -> Add (size, at, kind, name))
      (function Add (size, at, kind, name) -> Some ((size, at), (kind, name)) | _ -> None);
    case ~name:"remove" 2 int (fun n -> Remove n) (function Remove n -> Some n | _ -> None);
    case ~name:"resize" 3 (pair int int) (fun (n, s) -> Resize (n, s)) (function Resize (n, s) -> Some (n, s) | _ -> None);
    case ~name:"active" 4 int (fun n -> Active n) (function Active n -> Some n | _ -> None);
    case ~name:"name" 5 (pair int string) (fun (n, s) -> Name (n, s)) (function Name (n, s) -> Some (n, s) | _ -> None);
    case ~name:"type" 6 (pair int string) (fun (n, s) -> Type (n, s)) (function Type (n, s) -> Some (n, s) | _ -> None);
    case ~name:"format" 7 (triple int string string) (fun (n, f, l) -> Format (n, f, l))
      (function Format (n, f, l) -> Some (n, f, l) | _ -> None) ]

let job_codec : job Wire.t =
  Wire.conv (fun j -> (j.drive, j.ops, j.plan_only)) (fun (drive, ops, plan_only) -> { drive; ops; plan_only })
    Wire.(triple (field "drive" string) (field "ops" (list op_codec)) (field "plan_only" bool))

let drive_codec : drive Wire.t =
  Wire.conv
    (fun d -> ((d.name, d.sectors, d.model), (d.system, d.mounted, d.table)))
    (fun ((name, sectors, model), (system, mounted, table)) -> { name; sectors; model; system; mounted; table })
    Wire.(pair (triple (field "name" string) (field "sectors" int) (field "model" string))
            (triple (field "system" bool) (field "mounted" (list string)) (field "table" (list string))))

let follow_reply = Wire.(triple (list string) int string)

module Protocol = struct
  type _ request =
    | Drives : drive list request
    | Start : job -> int request
    | Follow : int * int -> (string list * int * string) request
    | Busy : string -> bool request

  let id = "disks/1"
  let summary = "MyNOS's disks: the drives, their partitions and formats changed (an administrator's)."
  let requests = Ipc.[
      request ~safe:true 0 "drives"
        "The drives: name, sectors, model, whether MyNOS runs from it, where its volumes are \
         mounted, its partition table described."
        Wire.unit (Wire.list drive_codec);
      request 1 "start"
        "A job: a drive and its operations (new table, add, remove, resize, active, name, type, \
         format), planned only or carried out: its number."
        job_codec Wire.int;
      request ~safe:true 2 "follow"
        "A job's lines from the n-th; its state (0 at work, 1 done, 2 failed) and, at its end, \
         what was done or what went wrong. Waits a second for a new line."
        Wire.(pair (field "job" int) (field "from" int)) follow_reply;
      request ~safe:true 3 "busy" "Whether a job is at work on this drive."
        Wire.(field "drive" string) Wire.bool ]
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Drives -> Wire.write w Wire.int 0
    | Start j -> Wire.write w Wire.int 1; Wire.write w job_codec j
    | Follow (j, n) -> Wire.write w Wire.int 2; Wire.write w Wire.(pair int int) (j, n)
    | Busy d -> Wire.write w Wire.int 3; Wire.write w Wire.string d

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Drives
    | 1 -> Request (Start (Wire.read r job_codec))
    | 2 -> let j, n = Wire.read r Wire.(pair int int) in Request (Follow (j, n))
    | 3 -> Request (Busy (Wire.read r Wire.string))
    | n -> raise (Wire.Error (Printf.sprintf "disks: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Drives -> Wire.list drive_codec
    | Start _ -> Wire.int
    | Follow _ -> follow_reply
    | Busy _ -> Wire.bool
end

module I = Ipc.Make (Protocol)

(* whether the service is at work on [drive]: false when it is not running
   (it is started when asked, manual in init.rc) or does not answer *)
let busy drive =
  match Mynos.lookup service with
  | exception Mynos.Error _ -> false
  | _ -> (try I.call (I.connect service) (Protocol.Busy drive) with _ -> false)

(* the service, started if it is not running yet *)
let client () =
  (match Mynos.lookup service with
   | _ -> ()
   | exception Mynos.Error _ ->
     (try ignore (Supervisor.start service)
      with Ipc.Remote_error (_, m) -> failwith ("the disks service does not start: " ^ m));
     let rec wait n = match Mynos.lookup service with
       | _ -> ()
       | exception Mynos.Error _ when n > 0 -> Mynos.sleep 0.2; wait (n - 1)
       | exception Mynos.Error _ -> failwith "the disks service did not register" in
     wait 50);
  I.connect service

(* a job followed to its end: [line] for each line; what was done, or
   Failure with what went wrong *)
let run ?(line = fun _ -> ()) c job =
  let n = I.call c (Protocol.Start job) in
  let rec go from =
    let lines, state, result = I.call c (Protocol.Follow (n, from)) in
    List.iter line lines;
    match state with
    | 0 -> go (from + List.length lines)
    | 1 -> result
    | _ -> failwith result in
  go 0
