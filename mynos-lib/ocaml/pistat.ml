(* A Raspberry Pi's clock, temperature and throttling (pistat/1: pistatd, in C). *)

type status = { hz : int; max_hz : int; measured_hz : int; millidegrees : int;
                max_millidegrees : int; throttled : int }

type _ request = Status : status request

let status_codec =
  Wire.(conv
          (fun s -> ((s.hz, s.max_hz, s.measured_hz), (s.millidegrees, s.max_millidegrees, s.throttled)))
          (fun ((hz, max_hz, measured_hz), (millidegrees, max_millidegrees, throttled)) ->
             { hz; max_hz; measured_hz; millidegrees; max_millidegrees; throttled })
          (pair (triple (field "hz" int) (field "max_hz" int) (field "measured_hz" int))
             (triple (field "millidegrees" int) (field "max_millidegrees" int) (field "throttled" int))))

module Protocol = struct
  let id = "pistat/1"
  let summary = "A Raspberry Pi's clock, temperature and throttling (pistatd)."
  let requests = Ipc.[
      request ~safe:true 0 "status"
        "The ARM's clock now (the firmware's setting, its maximum, as measured), the temperature \
         and its limit (thousandths of a degree C), the throttling flags (bit 0 under-voltage, 1 \
         the clock capped, 2 throttled, 3 the soft temperature limit; 16-19 the same since boot); \
         -1 for what the firmware does not tell."
        Wire.unit status_codec ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) = match r with Status -> Wire.write w Wire.int 0
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Status
    | n -> raise (Wire.Error (Printf.sprintf "pistat: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function Status -> status_codec
end

module I = Ipc.Make (Protocol)

let status () = match I.call (I.connect "pistat") Status with s -> Some s | exception _ -> None

let describe s =
  let mhz h = h / 1000000 in
  let t = s.throttled land 0xFFFFF in
  let what = [ "under-voltage"; "clock capped"; "throttled"; "temperature limit" ] in
  let flags =
    if s.throttled < 0 then "throttling unknown"
    else if t = 0 then "no throttling"
    else String.concat ", " (List.concat (List.mapi (fun i w ->
        if t land (1 lsl i) <> 0 then [ w ^ " now" ]
        else if t land (1 lsl (16 + i)) <> 0 then [ w ^ " since boot" ] else []) what)) in
  (Printf.sprintf "ARM %d MHz of %d \xc2\xb7 %.1f C \xc2\xb7 %s" (mhz s.hz) (mhz s.max_hz)
     (float s.millidegrees /. 1000.) flags,
   s.throttled > 0 && t <> 0)
