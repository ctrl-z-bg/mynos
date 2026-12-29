(* hwsupport's table (/share/hwsupport.txt, from system/hwsupport.txt):
   read, and a device looked up in it. Plain OCaml, no Mynos: the host's
   test (tests/hwsupport) runs it too.

   A line, its words apart by spaces:

     BUS MATCH KIND STATUS DRIVERS NAME [| NOTE]

   BUS      pci, usb, hda (an HD Audio codec), acpi (a _HID)
   MATCH    VVVV:DDDD          a vendor and device (hexadecimal)
            VVVV:DDDD-EEEE     a vendor, devices DDDD to EEEE
            VVVV:*             a vendor's, any device
            .../CC[.SS[.PP]]   (after one of those) and of that class
            CC[.SS[.PP]]       a class (pci, usb: class, subclass,
                               programming interface or protocol)
            an ACPI _HID       (acpi: PNP0C0A)
   KIND     where it is shown: display, network, wifi, storage, sound,
            usb, input, power, other
   STATUS   supported, partial, unsupported (known, no driver: its NOTE
            says why or what is planned), internal (needs no driver:
            hidden but with --all), unknown (a class's name only: what is
            matched only by it is "not in the table")
   DRIVERS  the services that drive it, apart by commas ("-": none)
   NAME     its name, to the end of the line or to " | "
   NOTE     what works, what is missing, the beads

   The most precise match wins: a device, then a range (the narrowest),
   then a vendor, then a class with more parts; of two alike, the first
   line. *)

type status = Supported | Partial | Unsupported | Internal | Unknown
type bus = Pci | Usb | Hda | Acpi

type pattern =
  | Device of int * int * int * int list   (* vendor, first, last; of that class *)
  | Vendor of int * int list
  | Class of int list                  (* class, subclass, interface *)
  | Hid of string

type entry = {
  bus : bus;
  pattern : pattern;
  kind : string;
  status : status;
  drivers : string list;
  name : string;
  note : string;
  line : int;
}

type t = entry list

let kinds = [ "display"; "network"; "wifi"; "storage"; "sound"; "usb"; "input"; "power"; "other" ]

let status_name = function
  | Supported -> "supported" | Partial -> "partial" | Unsupported -> "unsupported"
  | Internal -> "internal" | Unknown -> "unknown"

let status_of = function
  | "supported" -> Some Supported | "partial" -> Some Partial
  | "unsupported" -> Some Unsupported | "internal" -> Some Internal
  | "unknown" -> Some Unknown | _ -> None

let bus_of = function
  | "pci" -> Some Pci | "usb" -> Some Usb | "hda" -> Some Hda | "acpi" -> Some Acpi | _ -> None

let hex s =
  if s = "" || String.length s > 8
     || not (String.for_all (function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false) s)
  then None
  else int_of_string_opt ("0x" ^ s)          (* (an i386's int: 31 bits) *)

(* CC[.SS[.PP]], each two hexadecimal digits *)
let class_of w =
  let parts = String.split_on_char '.' w in
  if List.length parts > 3 then None
  else
    let vals = List.map (fun p -> if String.length p = 2 then hex p else None) parts in
    if List.mem None vals then None else Some (List.map Option.get vals)

let pattern bus w =
  let ( let* ) = Option.bind in
  match bus, String.index_opt w ':' with
  | Acpi, _ ->
    if w <> "" && String.for_all (function 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false) w
    then Some (Hid w) else None
  | _, Some i ->
    let v = String.sub w 0 i and d = String.sub w (i + 1) (String.length w - i - 1) in
    let* v = hex v in
    let* d, c = match String.index_opt d '/' with
      | None -> Some (d, [])
      | Some k ->
        let* c = class_of (String.sub d (k + 1) (String.length d - k - 1)) in
        Some (String.sub d 0 k, c) in
    if d = "*" then Some (Vendor (v, c))
    else (match String.index_opt d '-' with
        | None -> let* d = hex d in Some (Device (v, d, d, c))
        | Some j ->
          let* a = hex (String.sub d 0 j) in
          let* b = hex (String.sub d (j + 1) (String.length d - j - 1)) in
          if a <= b then Some (Device (v, a, b, c)) else None)
  | Hda, None -> None
  | _, None -> let* c = class_of w in Some (Class c)

(* the words of a line: BUS MATCH KIND STATUS DRIVERS, then the rest *)
let words s =
  let n = String.length s in
  let rec skip i = if i < n && (s.[i] = ' ' || s.[i] = '\t') then skip (i + 1) else i in
  let rec word i = if i < n && s.[i] <> ' ' && s.[i] <> '\t' then word (i + 1) else i in
  let rec go i k acc =
    let i = skip i in
    if k = 0 then (List.rev acc, String.sub s i (n - i))
    else if i >= n then (List.rev acc, "")
    else let j = word i in go j (k - 1) (String.sub s i (j - i) :: acc) in
  go 0 5 []

let split_note rest =
  let n = String.length rest in
  let rec find i =
    if i + 3 > n then None
    else if String.sub rest i 3 = " | " then Some i
    else find (i + 1) in
  if String.length rest >= 2 && String.sub rest 0 2 = "| " then ("", String.trim (String.sub rest 2 (n - 2)))
  else
    match find 0 with
    | Some i -> (String.trim (String.sub rest 0 i), String.trim (String.sub rest (i + 3) (n - i - 3)))
    | None -> (String.trim rest, "")

(* the table and its lines' faults ("line 12: ..."); a faulty line left out *)
let parse text =
  let errors = ref [] in
  let fault n fmt = Printf.ksprintf (fun m -> errors := Printf.sprintf "line %d: %s" n m :: !errors) fmt in
  let entries = List.concat (List.mapi (fun i l ->
      let n = i + 1 in
      let l = String.trim l in
      if l = "" || l.[0] = '#' then []
      else
        match words l with
        | [ b; m; k; st; dr ], rest ->
          (match bus_of b, status_of st with
           | None, _ -> fault n "%S: not a bus (pci, usb, hda, acpi)" b; []
           | _, None -> fault n "%S: not a status" st; []
           | Some bus, Some status ->
             match pattern bus m with
             | None -> fault n "%S: not a match for %s" m b; []
             | Some pattern ->
               if not (List.mem k kinds) then (fault n "%S: not a kind" k; [])
               else
                 let name, note = split_note rest in
                 if name = "" then (fault n "no name"; [])
                 else
                   let drivers = if dr = "-" then [] else String.split_on_char ',' dr in
                   [ { bus; pattern; kind = k; status; drivers; name; note; line = n } ])
        | _ -> fault n "too few words (BUS MATCH KIND STATUS DRIVERS NAME)"; [])
      (String.split_on_char '\n' text)) in
  (entries, List.rev !errors)

let load file =
  match In_channel.with_open_bin file In_channel.input_all with
  | text -> parse text
  | exception Sys_error e -> ([], [ e ])

(* how precise a match is: the higher the better; None, no match *)
let score e ~bus ?(vendor = -1) ?(device = -1) ?(cls = []) ?(hid = "") () =
  let rec prefix = function
    | [], _ -> true
    | x :: xs, y :: ys -> x = y && prefix (xs, ys)
    | _ :: _, [] -> false in
  if e.bus <> bus then None
  else
    match e.pattern with
    | Device (v, a, b, c) ->
      if v = vendor && device >= a && device <= b && prefix (c, cls) then
        Some ((if a = b then 1_000_000 else 500_000 - (b - a)) + List.length c)
      else None
    | Vendor (v, c) -> if v = vendor && prefix (c, cls) then Some (1000 + List.length c) else None
    | Class c -> if prefix (c, cls) then Some (10 * List.length c) else None
    | Hid h -> if h = hid then Some 1_000_000 else None

let find t ~bus ?vendor ?device ?cls ?hid () =
  List.fold_left (fun best e ->
      match score e ~bus ?vendor ?device ?cls ?hid (), best with
      | None, _ -> best
      | Some s, Some (b, _) when b >= s -> best
      | Some s, _ -> Some (s, e)) None t
  |> Option.map snd

(* matched by its class's name only, or not at all: "not in the table" *)
let known = function Some { status = Unknown; _ } | None -> false | Some _ -> true

(* {1 A device's verdict} *)

type verdict = {
  status : status;          (* Unknown: not in the table *)
  kind : string;
  name : string;
  note : string;
  drivers : string list;
}

let of_entry (e : entry) : verdict = { status = e.status; kind = e.kind; name = e.name; note = e.note; drivers = e.drivers }

let class_hex c = String.concat "." (List.map (Printf.sprintf "%02x") c)

(* a device matched by its ids, else by its class: an Unknown class line
   gives its kind and name, and "not in the table" *)
let classify t ~bus ~vendor ~device ~cls =
  match find t ~bus ~vendor ~device ~cls () with
  | Some (e : entry) when e.status <> Unknown -> of_entry e
  | Some (e : entry) -> { (of_entry e) with status = Unknown; drivers = []; note = "" }
  | None -> { status = Unknown; kind = "other"; name = "class " ^ class_hex cls; note = ""; drivers = [] }

(* {2 PCI}: hwinfo's pci.txt, a line each function: "bus:dev.fn
   vendor:device class.subclass.progif subsystem ..." *)

type pci = { place : string; vendor : int; device : int; cls : int list; subsystem : string }

let parse_pci text =
  List.filter_map (fun l ->
      match String.split_on_char ' ' (String.trim l) |> List.filter (( <> ) "") with
      | place :: ids :: c :: rest when l.[0] <> '#' ->
        (match String.split_on_char ':' ids, List.map hex (String.split_on_char '.' c) with
         | [ v; d ], ([ Some _; Some _; Some _ ] as cl) ->
           (match hex v, hex d with
            | Some vendor, Some device ->
              Some { place; vendor; device; cls = List.map Option.get cl;
                     subsystem = (match rest with s :: _ -> s | [] -> "") }
            | _ -> None)
         | _ -> None)
      | _ -> None) (String.split_on_char '\n' text)

let pci t p = classify t ~bus:Pci ~vendor:p.vendor ~device:p.device ~cls:p.cls

(* {2 USB}: a device by its ids, else by its interfaces' classes: all of
   them supported, supported; some, partial *)

let usb_interface t (c, s, p) = classify t ~bus:Usb ~vendor:(-1) ~device:(-1) ~cls:[ c; s; p ]

let usb t ~vendor ~product ~dclass ~interfaces =
  match find t ~bus:Usb ~vendor ~device:product () with
  | Some (e : entry) when e.status <> Unknown -> of_entry e
  | _ ->
    let all = List.map (usb_interface t)
        (if interfaces = [] then [ (dclass, 0, 0) ] else interfaces) in
    let real = List.filter (fun v -> v.status <> Internal) all in
    let has st = List.exists (fun v -> v.status = st) real in
    let first = match real with v :: _ -> v | [] -> List.hd all in
    let status =
      if real = [] then Internal
      else if List.for_all (fun v -> v.status = Supported) real then Supported
      else if has Supported || has Partial then Partial
      else if has Unsupported then Unsupported
      else Unknown in
    let best = match List.find_opt (fun v -> v.status = Supported || v.status = Partial) real with
      | Some v -> v | None -> first in
    { status; kind = best.kind; name = best.name;
      note = (if List.length real > 1 then "" else best.note);
      drivers = List.sort_uniq compare (List.concat_map (fun v -> v.drivers) real) }

(* {2 HD Audio}: a codec, its vendor and device *)

let hda t ~vendor ~device =
  match find t ~bus:Hda ~vendor ~device () with
  | Some (e : entry) when e.status <> Unknown -> of_entry e
  | _ -> { status = Unknown; kind = "sound"; name = "an HD Audio codec"; note = ""; drivers = [] }

let acpi t hid =
  match find t ~bus:Acpi ~hid:(String.uppercase_ascii hid) () with
  | Some (e : entry) when e.status <> Unknown -> of_entry e
  | _ -> { status = Unknown; kind = "power"; name = hid; note = ""; drivers = [] }
