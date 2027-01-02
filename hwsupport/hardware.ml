(* The Hardware window (mynos-ypwd, mynos-hb75), opened from Settings.

   - Devices: at the left the machine's devices by kind, each with its
     support in a colour (green supported, amber partial, red
     unsupported) and its driver; at the right the chosen one: what works
     and what is missing, where it is, and its driver as it runs now
     (since when, how many restarts, its processor and memory, its last
     lines), asked again every second.
   - Drivers: at the left the drivers, those running first; at the right
     the chosen one, the same figures, and the devices it drives.

   A device plugged in or taken out is seen within 2 s, and said at the
   left's bottom for a minute: who drives it, or that nobody does. Show
   all adds the parts that need no driver, and the drivers that found
   nothing. No control here (Cesare, 2027-01-02): Services starts and
   stops.

     hardware [drivers | --pid PID]     (--pid: the driver that process is)

   Nothing here touches the hardware: the devices are Report's (what the
   drivers and hwinfo publish), the drivers init's (supervisor/1), their
   figures the kernel's (Mynos.process_stats), their lines logd's. *)

let width = 860 and height = 580
let bar_h = 40
let list_w = 330
let row_h = 40
let tab_h = 30

let green = 0x2E7D32 and amber = 0xB26A00 and red = 0xC62828
let list_colour = 0xE9EEF3

let colour (i : Report.item) =
  match i.verdict.status with
  | Table.Supported -> green
  | Table.Partial -> amber
  | Table.Unsupported | Table.Unknown -> red
  | Table.Internal -> Gui.muted

let titles = [ "display", "Display"; "network", "Network"; "wifi", "Wi-Fi"; "storage", "Storage";
               "sound", "Sound"; "usb", "USB"; "input", "Input"; "power", "Power"; "other", "Other" ]

(* a driver as it is now *)
type now = {
  detail : Supervisor.detail;
  cpu : float option;                 (* % of one processor; None: not measured yet *)
  memory_kb : int;
  log : string list;
}

(* a device that came or went, said for a minute *)
type news = { at : float; item : Report.item; gone : bool }

type view = Devices | Drivers

type st = {
  mutable view : view;
  mutable picked_driver : string;     (* "": the first *)
  mutable details : Supervisor.detail list;
  mutable news : news list;           (* the newest first *)
  mutable r : Report.t;
  mutable all : bool;
  mutable picked : string;            (* the chosen device's key; "": the first *)
  mutable drivers : (string * now option) list;   (* the chosen one's *)
  mutable ticks : (int * (int * int)) list;       (* pid -> its ticks, the clock's *)
  mutable next : float;
}

(* a device's name between two looks: its place, its ids *)
let key (i : Report.item) = i.place ^ " " ^ i.ids ^ " " ^ i.verdict.name

let shown st kind =
  List.filter (fun (i : Report.item) ->
      i.kind = kind && (st.all || i.verdict.status <> Table.Internal)) st.r.items |> Report.grouped

let chosen st =
  let all = List.concat_map (fun (k, _) -> shown st k) titles in
  match List.find_opt (fun i -> key i = st.picked) all with
  | Some i -> Some i
  | None -> (match all with i :: _ -> Some i | [] -> None)

(* {1 The devices, looked at again by themselves}

   In a domain of its own (a service slow to answer does not hold the
   window): every 2 s usbd's devices and init's processes are asked, two
   short messages; the whole report again only when they changed, or after
   15 s (the network's and the disks' lines). *)

let latest : Report.t option Atomic.t = Atomic.make None

let watch live =
  let said = ref live in
  let signature () =
    ((try List.map (fun (d : Usb.device) -> (d.id, List.map (fun (i : Usb.interface) -> i.holder) d.interfaces))
            (snd (Usb.call (Usb.connect ()) Usb.Devices)) with _ -> []),
     (try List.map (fun (d : Supervisor.detail) -> (d.info.name, d.info.pid)) (Supervisor.details ()) with _ -> [])) in
  let rec go before collected =
    Mynos.sleep 2.;
    let now = signature () in
    if now <> before || Mynos.uptime () -. collected > 15. then begin
      let show r = Atomic.set latest (Some r) in
      (* (the devices at once; their services' lines, as they were till then) *)
      (match Report.collect ~early:(fun r -> show { r with live = !said }) () with
       | r -> said := r.live; show r
       | exception _ -> ());
      go now (Mynos.uptime ())
    end else go before collected in
  go (signature ()) (Mynos.uptime ())

(* a new report: what came and what went since the last *)
let take st r =
  let at = Mynos.uptime () in
  let missing_in l (i : Report.item) = not (List.exists (fun j -> key j = key i) l) in
  let came = List.filter (missing_in st.r.items) r.Report.items
  and went = List.filter (missing_in r.Report.items) st.r.items in
  st.news <- List.map (fun item -> { at; item; gone = false }) came
             @ List.map (fun item -> { at; item; gone = true }) went
             (* (the ones before, as they are now: taken by a driver since) *)
             @ List.filter_map (fun n ->
                 if n.gone then Some n
                 else List.find_opt (fun i -> key i = key n.item) r.items
                      |> Option.map (fun item -> { n with item })) st.news;
  st.r <- r

(* these drivers, asked again *)
let sample st names =
  let details = try Supervisor.details () with _ -> [] in
  st.details <- details;
  let before = st.ticks in
  st.ticks <- [];
  st.drivers <- List.map (fun name ->
      (name, List.find_opt (fun (d : Supervisor.detail) -> d.info.name = name) details
             |> Option.map (fun (d : Supervisor.detail) ->
                 let cpu, memory_kb =
                   if d.info.pid = 0 then (None, 0) else
                   match Mynos.process_stats d.info.pid with
                   | exception Mynos.Error _ -> (None, 0)
                   | s ->
                     st.ticks <- (d.info.pid, (s.cpu_ticks, s.clock_ticks)) :: st.ticks;
                     ((match List.assoc_opt d.info.pid before with
                         | Some (t, c) when s.clock_ticks > c ->
                           Some (100. *. float (s.cpu_ticks - t) /. float (s.clock_ticks - c))
                         | _ -> None), s.resident * 4) in
                 { detail = d; cpu; memory_kb;
                   log = (try Svclog.lines ~n:60 name with _ -> []) }))) names;
  st.next <- Mynos.uptime () +. 1.

let age t =
  if t < 120. then Printf.sprintf "%.0f s" t
  else if t < 7200. then Printf.sprintf "%.0f min" (t /. 60.)
  else Printf.sprintf "%d h %02d" (int_of_float t / 3600) (int_of_float t mod 3600 / 60)

let size kb = if kb >= 10240 then Printf.sprintf "%d MB" (kb / 1024)
  else Printf.sprintf "%.1f MB" (float kb /. 1024.)

(* a word on a pale ground of its colour: its width *)
let pill ui x y s c =
  let w = Gfx.label_width ~bold:true s + 16 in
  Gfx.fill ui.Gui.g x y w 20 (Gfx.mix c 0xFFFFFF 0.85);
  ignore (Gfx.label ~bold:true ui.Gui.g (x + 8) (y + 2) s c);
  w

(* {1 The devices, at the left} *)

let second_line (i : Report.item) =
  let who = match i.by with
    | [] -> if i.verdict.status = Table.Internal then "needs no driver" else "no driver"
    | l -> String.concat ", " l ^ (if not i.running then ": not running" else if i.taken then "" else ": not taken") in
  i.place ^ "  \xc2\xb7  " ^ who

let row ui x y w ~selected c first second =
  let g = ui.Gui.g in
  let over = Gui.hovered ui x y w row_h in
  if selected then Gfx.fill g x y w row_h Gui.accent
  else if over then Gfx.fill g x y w row_h 0xDCE6EF;
  Gfx.fill g x y 4 row_h c;
  ignore (Gfx.label ~bold:true ~max_w:(w - 20) g (x + 12) (y + 3) first
            (if selected then 0xFFFFFF else Gui.foreground));
  ignore (Gfx.label ~max_w:(w - 20) g (x + 12) (y + 20) second
            (if selected then 0xDCE8F4 else Gui.muted));
  let px, py = ui.Gui.press in
  ui.Gui.clicked && over && px >= x && py >= y && px < x + w && py < y + row_h

let device_row ui x y w ~selected (i : Report.item) =
  row ui x y w ~selected (colour i) i.verdict.name (second_line i)

let forget st = st.drivers <- []; st.ticks <- []; st.next <- 0.
let pick_device st i = st.view <- Devices; st.picked <- key i; forget st
let pick_driver st name = st.view <- Drivers; st.picked_driver <- name; forget st

let inner_w = list_w - 12 - Gui.bar_w

let device_list ui st current top =
  let y = List.fold_left (fun y (kind, title) ->
      let items = shown st kind in
      (* (a kind without a device listed, a Raspberry Pi's board: what its
         service says) *)
      let live = if items <> [] then [] else
          List.filter_map (fun (k, l) -> if k = kind then Some l else None) st.r.live in
      if items = [] && live = [] then y else begin
        ignore (Gfx.label ~bold:true ui.Gui.g 12 (y + 8) title Gui.muted);
        let y = List.fold_left (fun y l -> y + Gui.paragraph ui 18 y (inner_w - 16) l + 4) (y + 28) live in
        List.fold_left (fun y i ->
            let selected = match current with Some c -> key c = key i | None -> false in
            if device_row ui 6 y inner_w ~selected i then pick_device st i;
            y + row_h + 2) y items
      end) top titles in
  (* (what could not be looked at: no USB controller, no list of the PCI's) *)
  let y = List.fold_left (fun y n ->
      y + Gui.paragraph ~colour:Gui.accent ui 12 y (inner_w - 12) n + 8) (y + 12) st.r.notes in
  y - top + 10

(* {1 The drivers, at the left} *)

(* the devices of this driver *)
let drives st name = List.filter (fun (i : Report.item) -> List.mem name i.by) st.r.items |> Report.grouped

(* the drivers: with the io privilege, or that drive a device through
   another (umsd, through usbd): those running that drive a device listed,
   the others running, those not running though their device is here (or
   that failed), and with Show all those that found nothing *)
let driver_groups st =
  let of_hardware (d : Supervisor.detail) = d.driver || drives st d.info.name <> [] in
  let ds = List.filter of_hardware st.details in
  let running, still = List.partition (fun (d : Supervisor.detail) -> d.info.pid <> 0) ds in
  let running, others = List.partition (fun (d : Supervisor.detail) -> drives st d.info.name <> []) running in
  let wanted, idle = List.partition (fun (d : Supervisor.detail) ->
      d.info.state = "failed" || drives st d.info.name <> []) still in
  (running, others, wanted, idle)

let chosen_driver st =
  let running, others, wanted, idle = driver_groups st in
  let all = running @ others @ wanted @ idle in
  match List.find_opt (fun (d : Supervisor.detail) -> d.info.name = st.picked_driver) all with
  | Some d -> Some d
  | None -> (match all with d :: _ -> Some d | [] -> None)

let state_of (d : Supervisor.detail) =
  match d.info.state with
  | "running" -> ("running", green)
  | "no device" -> ("found nothing it drives", Gui.muted)
  | "failed" -> ("failed", red)
  | _ when not d.at_boot -> ("off at boot", Gui.muted)
  | "" -> ("not running", Gui.muted)
  | s -> (s, Gui.muted)

let driver_list ui st current top =
  let running, others, wanted, idle = driver_groups st in
  let group y title = function
    | [] -> y
    | ds ->
      ignore (Gfx.label ~bold:true ui.Gui.g 12 (y + 8) title Gui.muted);
      List.fold_left (fun y (d : Supervisor.detail) ->
          let name = d.info.name in
          let what, c = state_of d in
          let second = match drives st name with
            | [] -> what
            | [ i ] -> i.verdict.name
            | l -> Printf.sprintf "%d devices" (List.length l) in
          let selected = match current with
            | Some (c : Supervisor.detail) -> c.info.name = name | None -> false in
          if row ui 6 y inner_w ~selected c name second then pick_driver st name;
          y + row_h + 2) (y + 28) ds in
  let y = group top "Running" running in
  let y = group y "Running, for no device listed" others in
  let y = group y "Not running" wanted in
  let y = if st.all then group y "Found nothing here" idle
    else if idle = [] then y
    else begin
      ignore (Gfx.label ui.Gui.g 12 (y + 10)
                (Printf.sprintf "%d more found nothing here" (List.length idle)) Gui.muted);
      y + 30
    end in
  y - top + 10

(* {1 The left column: the two views, the list, what came and went} *)

let news_h = 42

let left ui st device driver =
  let g = ui.Gui.g in
  let tab x label v =
    let w = list_w / 2 in
    let on = st.view = v in
    let over = Gui.hovered ui x bar_h w tab_h in
    Gfx.fill g x bar_h w tab_h (if on then list_colour else if over then 0xDCE6EF else 0xCFD8E0);
    let tw = Gfx.label_width ~bold:true label in
    ignore (Gfx.label ~bold:true g (x + (w - tw) / 2) (bar_h + 7) label (if on then Gui.accent else Gui.muted));
    if on then Gfx.fill g x bar_h w 3 Gui.accent;
    if over && ui.Gui.clicked && not on then begin st.view <- v; forget st end in
  tab 0 "Devices" Devices;
  tab (list_w / 2) "Drivers" Drivers;
  let now = Mynos.uptime () in
  st.news <- List.filteri (fun i n -> i < 3 && now -. n.at < 60.) st.news;
  let said = news_h * List.length st.news in
  let y = bar_h + tab_h in
  let h = Gui.height ui - y - said in
  Gfx.fill g 0 y list_w h list_colour;
  Gui.scroll ~colour:list_colour ui (match st.view with Devices -> 1 | Drivers -> 4) 0 y list_w h (fun top ->
      match st.view with
      | Devices -> device_list ui st device top
      | Drivers -> driver_list ui st driver top);
  List.iteri (fun k n ->
      let y = y + h + k * news_h in
      let i = n.item in
      let ground, c, what =
        if n.gone then (0xDDE3E9, Gui.muted, "taken out")
        else if i.taken then (0xDDF0DE, green, "plugged in: " ^ String.concat ", " i.by ^ " drives it")
        else if i.by = [] then (0xF9DEDC, red, "plugged in: no driver takes it")
        else (0xF9EBD2, amber, "plugged in: waiting for " ^ String.concat ", " i.by) in
      Gfx.fill g 0 y list_w news_h ground;
      Gfx.fill g 0 y list_w 1 (Gfx.mix ground 0 0.15);
      ignore (Gfx.label ~bold:true ~max_w:(list_w - 20) g 12 (y + 5) i.verdict.name Gui.foreground);
      ignore (Gfx.label ~max_w:(list_w - 20) g 12 (y + 22) (i.place ^ "  \xc2\xb7  " ^ what) c);
      if not n.gone && Gui.hovered ui 0 y list_w news_h && ui.Gui.clicked then pick_device st i)
    st.news

(* {1 The chosen one, at the right} *)

let fact ui x y label ?(colour = Gui.foreground) v =
  ignore (Gfx.label ui.Gui.g x y label Gui.muted);
  ignore (Gui.text ui (x + 84) y v colour)

let driver_panel ?link ui x y w (name, now) =
  let g = ui.Gui.g in
  let h = match now with Some n when n.detail.info.pid <> 0 -> 84 | _ -> 38 in
  Gui.panel ui x y w h;
  let nw = Gfx.label_width ~bold:true name in
  ignore (Gfx.label ~bold:true g (x + 12) (y + 10) name (if link = None then Gui.foreground else Gui.accent));
  (* (its name: a link to it among the drivers) *)
  (match link with
   | Some go when now <> None && Gui.hovered ui (x + 12) (y + 6) nw 24 ->
     Gfx.fill g (x + 12) (y + 27) nw 1 Gui.accent;
     ui.Gui.pointer <- Display.Hand;
     if ui.Gui.clicked then go name
   | _ -> ());
  let sx = x + 24 + nw in
  (match now with
   | None -> ignore (Gfx.label g sx (y + 10) "not a service of this system" Gui.muted)
   | Some n ->
     let s, c = state_of n.detail in
     ignore (pill ui sx (y + 8) s c);
     if n.detail.info.pid <> 0 then begin
       let half = (w - 24) / 2 in
       fact ui (x + 12) (y + 36) "started" (age (Mynos.uptime () -. n.detail.since) ^ " ago");
       fact ui (x + 12 + half) (y + 36) "processor"
         (match n.cpu with Some c -> Printf.sprintf "%.1f%%" c | None -> "...");
       fact ui (x + 12) (y + 58) "restarts" (string_of_int n.detail.restarts)
         ~colour:(if n.detail.restarts > 0 then amber else Gui.foreground);
       fact ui (x + 12 + half) (y + 58) "memory" (size n.memory_kb)
     end);
  h

(* their output, from y to the window's bottom *)
let last_lines ui st x y w =
  let log = List.concat_map (fun (name, now) ->
      match now with
      | Some n when n.log <> [] ->
        if List.length st.drivers > 1 then List.map (fun l -> name ^ ": " ^ l) n.log else n.log
      | _ -> []) st.drivers in
  let room = Gui.height ui - y - 34 in
  if room > 50 then begin
    ignore (Gfx.label ~bold:true ui.Gui.g x (y + 2) "Its last lines" Gui.muted);
    Gui.scroll ui 2 x (y + 22) w room (fun top ->
        if log = [] then begin
          ignore (Gui.text ui (x + 8) (top + 6) "nothing written this boot" Gui.muted); 28
        end else begin
          (* (the long ones wrapped) *)
          let y = List.fold_left (fun y l ->
              y + Gui.paragraph ui (x + 8) y (w - 20 - Gui.bar_w) l) (top + 6) log in
          y - top + 6
        end)
  end

let device ui st (i : Report.item) =
  let g = ui.Gui.g in
  let x = list_w + 18 in
  let w = Gui.width ui - x - 16 in
  ignore (Gfx.label ~bold:true ~max_w:w g x (bar_h + 14) i.verdict.name Gui.foreground);
  ignore (pill ui x (bar_h + 36) (Report.status_words i) (colour i));
  let y = bar_h + 66 in
  let y = if i.verdict.note = "" then y else y + Gui.paragraph ui x y w i.verdict.note + 8 in
  let y = if i.verdict.status <> Table.Unknown then y
    else y + Gui.paragraph ~colour:red ui x y w
        "MyNOS's table does not know it: worth reporting, with its ids." + 8 in
  let row y label v =
    ignore (Gfx.label g x y label Gui.muted);
    y + max 20 (Gui.paragraph ui (x + 84) y (w - 84) v + 2) in
  let y = row y "place" i.place in
  let y = row y "ids" i.ids in
  let y = if i.extra = "" then y else row y "is" i.extra in
  (* (what its kind's service says: another's, where no driver of this one runs) *)
  let live = if i.by = [] || not i.running then [] else
      List.filter_map (fun (k, l) -> if k = i.kind then Some l else None) st.r.live in
  let y = List.fold_left (fun (y, label) l -> (row y label l, "")) (y, "now") live |> fst in
  let y = y + 10 in
  if st.drivers = [] then
    ignore (Gui.paragraph ~colour:Gui.muted ui x y w
              (if i.verdict.status = Table.Internal then "It needs no driver."
               else "No driver of MyNOS's drives it."))
  else begin
    ignore (Gfx.label ~bold:true g x y (if List.length st.drivers > 1 then "Its drivers" else "Its driver") Gui.muted);
    let y = List.fold_left (fun y d -> y + driver_panel ~link:(pick_driver st) ui x y w d + 8) (y + 20) st.drivers in
    last_lines ui st x y w
  end

let driver ui st (d : Supervisor.detail) =
  let g = ui.Gui.g in
  let x = list_w + 18 in
  let w = Gui.width ui - x - 16 in
  let i = d.info in
  ignore (Gfx.label ~bold:true ~max_w:w g x (bar_h + 14) i.name Gui.foreground);
  ignore (Gfx.label ~max_w:w g x (bar_h + 36)
            ((if i.package = "" then "the system's" else "of the package " ^ i.package)
             ^ (if d.driver then "; it reaches the hardware itself" else "; it reaches its device through another driver"))
            Gui.muted);
  let y = bar_h + 62 in
  let y = List.fold_left (fun y n -> y + driver_panel ui x y w n + 10) y st.drivers in
  let mine = drives st i.name in
  ignore (Gfx.label ~bold:true g x y "What it drives" Gui.muted);
  let y = y + 20 in
  let y = if mine = [] then begin
      ignore (Gfx.label ~max_w:w g x y "None of the devices listed." Gui.foreground); y + 28
    end else begin
      (* (acpid's are many: four shown, the others scrolled to) *)
      let h = (row_h + 2) * min 4 (List.length mine) + 2 in
      Gui.scroll ui 3 x y w h (fun top ->
          List.iteri (fun k i ->
              if device_row ui (x + 1) (top + 1 + k * (row_h + 2)) (w - 2 - Gui.bar_w) ~selected:false i then
                pick_device st i) mine;
          (row_h + 2) * List.length mine);
      y + h + 10
    end in
  last_lines ui st x y w

(* {1 The window} *)

let bar ui st =
  let g = ui.Gui.g and w = Gui.width ui in
  Gfx.fill g 0 0 w bar_h 0x1B3A57;
  let sup, part, uns, _, _ = Report.counts st.r in
  let count x n what c =
    Gfx.fill g x 15 10 10 c;
    let s = Printf.sprintf "%d %s" n what in
    x + 16 + Gfx.label ~bold:true g (x + 16) 12 s 0xFFFFFF + 18 in
  let x = count 12 sup "supported" 0x66BB6A in
  let x = count x part "partial" 0xFFB300 in
  ignore (count x uns "unsupported" 0xEF5350);
  if Gui.button ~h:26 ui (w - 118) 7 106 (if st.all then "Show fewer" else "Show all") then
    st.all <- not st.all

let () =
  let st = { view = Devices; picked_driver = ""; details = []; news = [];
             r = Report.collect (); all = false; picked = ""; drivers = []; ticks = []; next = 0. } in
  (match Array.to_list Sys.argv with
   | _ :: "drivers" :: _ -> st.view <- Drivers
   | _ :: "--pid" :: p :: _ ->
     let pid = Option.value ~default:0 (int_of_string_opt p) in
     (match List.find_opt (fun (d : Supervisor.detail) -> pid > 0 && d.info.pid = pid)
              (try Supervisor.details () with _ -> []) with
      | Some d -> pick_driver st d.info.name
      | None -> ())
   | _ -> ());
  ignore (Domain.spawn (fun () -> watch st.r.live));
  Gui.run ~title:"Hardware" ~tick:1. ~resizable:(680, 420) width height st (fun ui st ->
      Option.iter (take st) (Atomic.exchange latest None);
      bar ui st;
      if st.details = [] then st.details <- (try Supervisor.details () with _ -> []);
      left ui st (chosen st) (chosen_driver st);
      (* (a click just now: the new one's) *)
      let again names = if Mynos.uptime () >= st.next then sample st names in
      (match st.view with
       | Devices ->
         (match chosen st with
          | Some i -> again i.by; device ui st i
          | None ->
            ignore (Gui.paragraph ~colour:Gui.muted ui (list_w + 18) (bar_h + 14)
                      (Gui.width ui - list_w - 34) "No device is listed one by one on this machine."))
       | Drivers ->
         (match chosen_driver st with
          | Some d -> again [ d.info.name ]; driver ui st d
          | None ->
            ignore (Gui.paragraph ~colour:Gui.muted ui (list_w + 18) (bar_h + 14)
                      (Gui.width ui - list_w - 34) "init does not say its services.")));
      st)
