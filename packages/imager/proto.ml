(* The imager's protocol, imager/1 (mynos-36y6.2): the service's requests,
   shared by the command (imager.ml) and the installer's window
   (wizard.ml, mynos-85gq.1). *)

type device = (string * int * string) * (string * string)     (* name, sectors, model; boot, mounted *)

let job_codec : Engine.job Wire.t =
  let open Wire in
  let source = conv
      (function Engine.Self -> (0, "") | Engine.Release t -> (1, t) | Engine.Image f -> (2, f))
      (function (1, t) -> Engine.Release t | (2, f) -> Engine.Image f | _ -> Engine.Self)
      (pair int string) in
  conv
    (fun (j : Engine.job) ->
       ((j.path, j.text, j.names), (j.contents, j.wifi_pass, j.target),
        ((j.source, j.plan_only), (j.show_plan, j.releases))))
    (fun ((path, text, names), (contents, wifi_pass, target), ((source, plan_only), (show_plan, releases))) ->
       { Engine.path; text; names; contents; wifi_pass; target; source; plan_only; show_plan; releases })
    (triple
       (triple (field "path" string) (field "text" string) (field "names" (list (pair string string))))
       (triple (field "contents" (list (pair string string))) (field "wifi_pass" (option string)) (field "target" string))
       (pair (pair (field "source" source) (field "plan_only" bool)) (pair (field "show_plan" bool) (field "releases" string))))

module P = struct
  type _ request =
    | Devices : (device list * string) request
    | Start : Engine.job -> int request
    | Follow : int * int -> (string list * int * string) request

  let device_codec = Wire.(pair (triple string int string) (pair string string))
  let follow_reply = Wire.(triple (list string) int string)

  let id = "imager/1"
  let summary = "The MyNOS Imager: block devices written with MyNOS from a profile (an administrator's)."
  let requests = Ipc.[
      request ~safe:true 0 "devices"
        "The block devices: name, sectors, model; where MyNOS started from it (\"\": not), where \
         it is mounted; and a note."
        Wire.unit Wire.(pair (list device_codec) string);
      request 1 "start" "A job: a profile onto a device (imager's command makes it): its number."
        job_codec Wire.int;
      request ~safe:true 2 "follow"
        "A job's lines from the n-th; its state (0 at work, 1 done, 2 failed) and, at its end, \
         the device's summary or what went wrong. Waits a second for a new line."
        Wire.(pair (field "job" int) (field "from" int)) follow_reply ]
  type packed = Request : 'a request -> packed

  let write_request (type a) w (r : a request) =
    match r with
    | Devices -> Wire.write w Wire.int 0
    | Start j -> Wire.write w Wire.int 1; Wire.write w job_codec j
    | Follow (j, n) -> Wire.write w Wire.int 2; Wire.write w Wire.(pair int int) (j, n)

  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Devices
    | 1 -> Request (Start (Wire.read r job_codec))
    | 2 -> let j, n = Wire.read r Wire.(pair int int) in Request (Follow (j, n))
    | n -> raise (Wire.Error (Printf.sprintf "imager: unknown request %d" n))

  let reply : type a. a request -> a Wire.t = function
    | Devices -> Wire.(pair (list device_codec) string)
    | Start _ -> Wire.int
    | Follow _ -> follow_reply
end

module I = Ipc.Make (P)

let service = "imager"
