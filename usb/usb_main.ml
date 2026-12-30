(* usb: the USB devices connected (usbd, usb/1; doc/decisions/usb.md).

     usb        each device: its place, ids, speed, name, what it is and
                who drives it
     usb -w     the same, then again whenever one comes or goes
     usb -v     each device's configuration besides, decoded: its
                interfaces and settings, endpoints, and for audio (class
                1 or 2) its terminals, channels, sample sizes and rates;
                the raw bytes after it *)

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

(* ---- a configuration's descriptors decoded (usb -v) ---- *)
let u8 s i = if i < String.length s then Char.code s.[i] else 0
let u16 s i = u8 s i lor (u8 s (i + 1) lsl 8)
let u24 s i = u16 s i lor (u8 s (i + 2) lsl 16)
let u32 s i = u16 s i lor (u16 s (i + 2) lsl 16)

let terminal_name = function
  | 0x0101 -> "USB streaming" | 0x0201 -> "microphone" | 0x0202 -> "desktop microphone"
  | 0x0203 -> "personal microphone" | 0x0204 -> "omni microphone" | 0x0205 -> "microphone array"
  | 0x0301 -> "speaker" | 0x0302 -> "headphones" | 0x0304 -> "desktop speaker"
  | 0x0402 -> "headset" | 0x0601 -> "analog connector" | 0x0602 -> "digital audio"
  | 0x0603 -> "line connector" | 0x0605 -> "S/PDIF" | 0x0606 -> "1394 stream"
  | 0x0710 -> "radio" | 0x0712 -> "synthesizer" | 0x0713 -> "instrument"
  | t -> Printf.sprintf "type 0x%04x" t

let ep_text s i =
  let addr = u8 s (i + 2) and attr = u8 s (i + 3) and mps = u16 s (i + 4) in
  let kind = match attr land 3 with 0 -> "control" | 1 -> "isochronous" | 2 -> "bulk" | _ -> "interrupt" in
  let sync = if attr land 3 = 1 then (match (attr lsr 2) land 3 with 1 -> " async" | 2 -> " adaptive" | 3 -> " sync" | _ -> "")
             ^ (match (attr lsr 4) land 3 with 1 -> " feedback" | 2 -> " implicit feedback" | _ -> "") else "" in
  let n = if mps land 0x1800 <> 0 then Printf.sprintf " x%d" (1 + (mps lsr 11) land 3) else "" in
  Printf.sprintf "endpoint 0x%02x %s (%s)%s, %d bytes%s, every %d" addr (if addr land 0x80 <> 0 then "IN" else "OUT")
    kind sync (mps land 0x7FF) n (u8 s (i + 6))

let decode conf =
  let len = String.length conf in
  let cls = ref (-1) and sub = ref (-1) and uac2 = ref false in
  let i = ref 0 in
  while !i + 2 <= len && u8 conf !i > 0 do
    let l = u8 conf !i and ty = u8 conf (!i + 1) and d = !i in
    let st = u8 conf (d + 2) in
    (match ty with
     | 2 -> Printf.printf "         configuration %d: %d interfaces, %d mA%s\n" (u8 conf (d + 5)) (u8 conf (d + 4))
              (2 * u8 conf (d + 8)) (if u8 conf (d + 7) land 0x40 <> 0 then ", self-powered" else "")
     | 11 -> Printf.printf "         interfaces %d to %d together (class %d)\n" (u8 conf (d + 2)) (u8 conf (d + 2) + u8 conf (d + 3) - 1) (u8 conf (d + 4))
     | 4 ->
       cls := u8 conf (d + 5); sub := u8 conf (d + 6);
       if !cls = 1 && u8 conf (d + 7) = 0x20 then uac2 := true;
       Printf.printf "         interface %d setting %d: %s%s, %d endpoints\n" (u8 conf (d + 2)) (u8 conf (d + 3))
         (Usb.class_name !cls)
         (if !cls = 1 then (match !sub with 1 -> " control" | 2 -> " streaming" | 3 -> " MIDI" | _ -> "")
                           ^ (if u8 conf (d + 7) = 0x20 then " (audio class 2)" else " (audio class 1)")
          else if !cls = 0xFF then Printf.sprintf " (vendor's: subclass %d, protocol %d)" !sub (u8 conf (d + 7)) else "")
         (u8 conf (d + 4))
     | 5 -> Printf.printf "           %s\n" (ep_text conf d)
     | 0x24 when !cls = 1 && !sub = 1 ->
       (match st with
        | 1 -> Printf.printf "           audio class %x.%02x\n" (u8 conf (d + 4)) (u8 conf (d + 3))
        | 2 -> let ch = if !uac2 then u8 conf (d + 8) else u8 conf (d + 7) in
          Printf.printf "           input terminal %d: %s, %d channel%s\n" (u8 conf (d + 3)) (terminal_name (u16 conf (d + 4))) ch (if ch = 1 then "" else "s")
        | 3 -> Printf.printf "           output terminal %d: %s (from %d)\n" (u8 conf (d + 3)) (terminal_name (u16 conf (d + 4))) (u8 conf (d + 7))
        | 4 -> Printf.printf "           mixer unit %d\n" (u8 conf (d + 3))
        | 5 -> Printf.printf "           selector unit %d\n" (u8 conf (d + 3))
        | 6 -> Printf.printf "           feature unit %d (from %d)\n" (u8 conf (d + 3)) (u8 conf (d + 4))
        | 10 when !uac2 -> Printf.printf "           clock source %d (%s)\n" (u8 conf (d + 3))
                             (match u8 conf (d + 4) land 3 with 0 -> "external" | 1 -> "internal, fixed" | 2 -> "internal, variable" | _ -> "internal, programmable")
        | 11 when !uac2 -> Printf.printf "           clock selector %d\n" (u8 conf (d + 3))
        | _ -> ())
     | 0x24 when !cls = 1 && !sub = 2 ->
       (match st with
        | 1 when !uac2 -> Printf.printf "           to/from terminal %d, %d channels\n" (u8 conf (d + 3)) (u8 conf (d + 10))
        | 1 -> Printf.printf "           to/from terminal %d, format 0x%04x\n" (u8 conf (d + 3)) (u16 conf (d + 5))
        | 2 when !uac2 -> Printf.printf "           %d bits in %d bytes (rates: the clock's)\n" (u8 conf (d + 5)) (u8 conf (d + 4))
        | 2 ->
          let n = u8 conf (d + 7) in
          let rates = if n = 0 then Printf.sprintf "%d to %d Hz" (u24 conf (d + 8)) (u24 conf (d + 11))
            else String.concat " " (List.init n (fun k -> string_of_int (u24 conf (d + 8 + 3 * k)))) ^ " Hz" in
          Printf.printf "           %d channel%s, %d bits in %d bytes, %s\n" (u8 conf (d + 4)) (if u8 conf (d + 4) = 1 then "" else "s")
            (u8 conf (d + 6)) (u8 conf (d + 5)) rates
        | _ -> ())
     | 0x24 when !cls = 1 && !sub = 3 ->
       (match st with
        | 2 -> Printf.printf "           MIDI in jack %d (%s)\n" (u8 conf (d + 4)) (if u8 conf (d + 3) = 1 then "embedded" else "external")
        | 3 -> Printf.printf "           MIDI out jack %d (%s)\n" (u8 conf (d + 4)) (if u8 conf (d + 3) = 1 then "embedded" else "external")
        | _ -> ())
     | _ -> ());
    ignore u32;
    i := !i + l
  done

let hex s =
  String.iteri (fun k c -> if k mod 16 = 0 then print_string (if k = 0 then "         " else "\n         ");
                 Printf.printf "%02x " (Char.code c)) s;
  print_newline ()

let list ?(verbose = false) t =
  let seen, devices = Usb.call t Usb.Devices in
  if devices = [] then print_endline "no USB devices"
  else List.iter (fun (d : Usb.device) ->
      show d;
      if verbose then
        match Usb.call t (Usb.Configuration d.id) with
        | conf -> decode conf; print_endline "         raw:"; hex conf
        | exception _ -> print_endline "         (its configuration not read)") devices;
  flush stdout;
  seen

let () =
  let t = try Usb.connect () with Mynos.Error _ -> fail "no USB (usbd: no controller)" in
  match List.tl (Array.to_list Sys.argv) with
  | [] -> ignore (list t)
  | [ "-v" ] -> ignore (list ~verbose:true t)
  | [ "-w" ] ->
    let rec go seen = ignore (Usb.call t (Usb.Changed seen)); print_newline (); go (list t) in
    go (list t)
  | _ -> prerr_endline "usage: usb [-w | -v]"; exit 2
