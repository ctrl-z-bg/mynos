(* The Hardware window (mynos-ypwd): hwsupport's report in a window,
   opened from Settings. Each device under its kind, its status in a
   colour (green supported, amber partial, red unsupported), what works
   and what is missing, its driver this boot; Show all adds the parts
   that need no driver; Look again asks the services again. *)

let width = 820 and height = 560
let line_h = 18

let colour (i : Report.item) =
  match i.verdict.status with
  | Table.Supported -> 0x2E7D32
  | Table.Partial -> 0xB26A00
  | Table.Unsupported | Table.Unknown -> 0xC62828
  | Table.Internal -> Gui.muted

let titles = [ "display", "Display"; "network", "Network"; "wifi", "Wi-Fi"; "storage", "Storage";
               "sound", "Sound"; "usb", "USB"; "input", "Input"; "power", "Power"; "other", "Other" ]

type st = { mutable r : Report.t; mutable all : bool }

(* the lines: (indent, text, colour, bold) *)
let lines st =
  let out = ref [] in
  let add ?(bold = false) x s c = out := (x, s, c, bold) :: !out in
  let sup, part, uns, unknown, internal = Report.counts st.r in
  add ~bold:true 0 (Printf.sprintf "%d supported, %d partial, %d unsupported%s" sup part uns
                      (if unknown > 0 then Printf.sprintf " (%d not in the table)" unknown else ""))
    Gui.foreground;
  if internal > 0 && not st.all then add 0 (Printf.sprintf "%d parts that need no driver not shown" internal) Gui.muted;
  List.iter (fun n -> add 0 n Gui.accent) st.r.notes;
  List.iter (fun (kind, title) ->
      let items = List.filter (fun (i : Report.item) ->
          i.kind = kind && (st.all || i.verdict.status <> Table.Internal)) st.r.items |> Report.grouped in
      let live = List.filter_map (fun (k, l) -> if k = kind then Some l else None) st.r.live in
      if items <> [] || live <> [] then begin
        add 0 "" Gui.foreground;
        add ~bold:true 0 title Gui.foreground;
        List.iter (fun (i : Report.item) ->
            add ~bold:true 12 (Printf.sprintf "%s: %s" (Report.status_words i) i.verdict.name) (colour i);
            add 28 (Printf.sprintf "%s  %s%s" i.place i.ids (if i.extra = "" then "" else "  " ^ i.extra)) Gui.muted;
            if i.verdict.note <> "" then add 28 i.verdict.note Gui.foreground;
            if i.verdict.status = Table.Unknown then add 28 "not in the table: report it, with its ids" Gui.accent;
            if i.driver <> "" then
              add 28 ((if i.running then "driver: " else "but: ") ^ i.driver)
                (if i.running then Gui.muted else Gui.accent)) items;
        List.iter (fun l -> add 12 l Gui.muted) live
      end) titles;
  List.rev !out

let () =
  let st = { r = Report.collect (); all = false } in
  Gui.run ~title:"Hardware" ~resizable:(420, 240) width height st (fun ui st ->
      let width = Gui.width ui and height = Gui.height ui in
      let g = ui.Gui.g in
      Gfx.fill g 0 0 width 36 0x1B3A57;
      Gui.label ~colour:0xFFFFFF ~bold:true ui 12 10 "This machine's hardware";
      if Gui.button ~h:24 ui (width - 236) 6 110 (if st.all then "Hide internal" else "Show all") then
        st.all <- not st.all;
      if Gui.button ~h:24 ui (width - 118) 6 106 "Look again" then st.r <- Report.collect ();
      let ls = lines st in
      (* (the long ones wrapped: their heights as drawn) *)
      Gui.scroll ui 1 8 44 (width - 16) (height - 52) (fun top ->
          let y = List.fold_left (fun y (x, s, c, bold) ->
              if bold || s = "" then begin
                if y > -line_h && y < height then
                  ignore (Gui.text ~bold ~max:((width - 40 - x) / Gfx.char_w) ui (14 + x) y s c);
                y + line_h
              end else
                y + max line_h (Gui.paragraph ~colour:c ui (14 + x) y (width - 48 - x) s + 2))
              (top + 4) ls in
          y - top + 8);
      st)
