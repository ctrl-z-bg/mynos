(* The Hardware window (mynos-ypwd, mynos-hb75), opened from Settings:
   at the left the machine's devices by kind, each with its support in a
   colour (green supported, amber partial, red unsupported) and its
   driver; at the right the chosen one: what works and what is missing,
   where it is, and its driver as it runs now (since when, how many
   restarts, its processor and memory, its last lines), asked again every
   second. Show all adds the parts that need no driver; Look again asks
   the services for the devices again.

   Nothing here touches the hardware: the devices are Report's (what the
   drivers and hwinfo publish), the drivers init's (supervisor/1), their
   figures the kernel's (Mynos.process_stats), their lines logd's. *)

let width = 860 and height = 580
let bar_h = 40
let list_w = 330
let row_h = 40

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

type st = {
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

(* the chosen device's drivers, asked again *)
let sample st (i : Report.item) =
  let details = try Supervisor.details () with _ -> [] in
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
                   log = (try Svclog.lines ~n:60 name with _ -> []) }))) i.by;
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
    | l -> String.concat ", " l ^ (if i.running then "" else ": not running") in
  i.place ^ "  \xc2\xb7  " ^ who

let device_row ui x y w ~selected (i : Report.item) =
  let g = ui.Gui.g in
  let over = Gui.hovered ui x y w row_h in
  if selected then Gfx.fill g x y w row_h Gui.accent
  else if over then Gfx.fill g x y w row_h 0xDCE6EF;
  Gfx.fill g x y 4 row_h (colour i);
  ignore (Gfx.label ~bold:true ~max_w:(w - 20) g (x + 12) (y + 3) i.verdict.name
            (if selected then 0xFFFFFF else Gui.foreground));
  ignore (Gfx.label ~max_w:(w - 20) g (x + 12) (y + 20) (second_line i)
            (if selected then 0xDCE8F4 else Gui.muted));
  let px, py = ui.Gui.press in
  ui.Gui.clicked && over && px >= x && py >= y && px < x + w && py < y + row_h

let device_list ui st current =
  let h = Gui.height ui - bar_h in
  Gfx.fill ui.Gui.g 0 bar_h list_w h list_colour;
  Gui.scroll ~colour:list_colour ui 1 0 bar_h list_w h (fun top ->
      let y = List.fold_left (fun y (kind, title) ->
          match shown st kind with
          | [] -> y
          | items ->
            ignore (Gfx.label ~bold:true ui.Gui.g 12 (y + 8) title Gui.muted);
            List.fold_left (fun y i ->
                let selected = match current with Some c -> key c = key i | None -> false in
                if device_row ui 6 y (list_w - 12 - Gui.bar_w) ~selected i then begin
                  st.picked <- key i; st.drivers <- []; st.ticks <- []; st.next <- 0.
                end;
                y + row_h + 2) (y + 28) items) top titles in
      (* (what could not be looked at: no USB controller, no list of the PCI's) *)
      let y = List.fold_left (fun y n ->
          y + Gui.paragraph ~colour:Gui.accent ui 12 y (list_w - 24 - Gui.bar_w) n + 8)
          (y + 12) st.r.notes in
      y - top + 10)

(* {1 The chosen one, at the right} *)

let fact ui x y label ?(colour = Gui.foreground) v =
  ignore (Gfx.label ui.Gui.g x y label Gui.muted);
  ignore (Gui.text ui (x + 84) y v colour)

let state_of (d : Supervisor.detail) =
  match d.info.state with
  | "running" -> ("running", green)
  | "no device" -> ("found nothing it drives", Gui.muted)
  | "failed" -> ("failed", red)
  | _ when not d.at_boot -> ("off at boot", Gui.muted)
  | "" -> ("not running", Gui.muted)
  | s -> (s, Gui.muted)

let driver_panel ui x y w (name, now) =
  let g = ui.Gui.g in
  let h = match now with Some n when n.detail.info.pid <> 0 -> 84 | _ -> 38 in
  Gui.panel ui x y w h;
  ignore (Gfx.label ~bold:true g (x + 12) (y + 10) name Gui.foreground);
  let sx = x + 24 + Gfx.label_width ~bold:true name in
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
    let y = List.fold_left (fun y d -> y + driver_panel ui x y w d + 8) (y + 20) st.drivers in
    let log = List.concat_map (fun (name, now) ->
        match now with
        | Some n when n.log <> [] ->
          if List.length st.drivers > 1 then List.map (fun l -> name ^ ": " ^ l) n.log else n.log
        | _ -> []) st.drivers in
    let room = Gui.height ui - y - 34 in
    if room > 50 then begin
      ignore (Gfx.label ~bold:true g x (y + 2) "Its last lines" Gui.muted);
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
  end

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
  if Gui.button ~h:26 ui (w - 236) 7 110 (if st.all then "Hide internal" else "Show all") then
    st.all <- not st.all;
  if Gui.button ~h:26 ui (w - 118) 7 106 "Look again" then begin
    st.r <- Report.collect (); st.next <- 0.
  end

let () =
  let st = { r = Report.collect (); all = false; picked = ""; drivers = []; ticks = []; next = 0. } in
  Gui.run ~title:"Hardware" ~tick:1. ~resizable:(640, 400) width height st (fun ui st ->
      bar ui st;
      let current = chosen st in
      device_list ui st current;
      (* (a click just now: the new one's) *)
      let current = chosen st in
      (match current with
       | Some i ->
         if Mynos.uptime () >= st.next then sample st i;
         device ui st i
       | None ->
         let x = list_w + 18 in
         ignore (List.fold_left (fun y n ->
             y + Gui.paragraph ui x y (Gui.width ui - x - 16) n + 8) (bar_h + 14) [ "No devices listed." ]));
      st)
