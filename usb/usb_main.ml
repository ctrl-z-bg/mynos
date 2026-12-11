(* usb: the USB devices connected (usbd, usb/1; doc/decisions/usb.md).

     usb        each device: its place, ids, speed, name, what it is and
                who drives it
     usb -w     the same, then again whenever one comes or goes *)

let fail fmt = Printf.ksprintf (fun m -> prerr_endline ("usb: " ^ m); exit 1) fmt

let show (d : Usb.device) =
  Printf.printf "%-8s %04x:%04x  %-5s  %s\n" d.place d.vendor d.product d.speed
    (if d.name = "" then "(no name)" else d.name);
  List.iter (fun (i : Usb.interface) ->
      Printf.printf "         %d: %s, %s\n" i.number (Usb.class_name i.cls)
        (match i.holder with
         | -1 -> "driven by usbd"
         | 0 -> "no driver"
         | p -> Printf.sprintf "driven by process %d" p)) d.interfaces

let list t =
  let seen, devices = Usb.call t Usb.Devices in
  if devices = [] then print_endline "no USB devices" else List.iter show devices;
  flush stdout;
  seen

let () =
  let t = try Usb.connect () with Mynos.Error _ -> fail "no USB (usbd: no controller)" in
  match List.tl (Array.to_list Sys.argv) with
  | [] -> ignore (list t)
  | [ "-w" ] ->
    let rec go seen = ignore (Usb.call t (Usb.Changed seen)); print_newline (); go (list t) in
    go (list t)
  | _ -> prerr_endline "usage: usb [-w]"; exit 2
