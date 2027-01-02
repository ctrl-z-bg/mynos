(* The machine's time zone (mynos-fskb; doc/decisions/time-zone.md): found by
   typing some of its name, set with a click through timed (time/1), an
   administrator's to do. From Settings; the command is date zone NAME. *)

let width = 420
let height = 470
let row = 20

let names = Array.of_list (Zone.names ())
let wanted = ref ""
let shown = ref names
let now = ref (try (Timed.zone ()).Timed.name with _ -> Zone.name ())
let message = ref ""

let plain s = String.map (function '_' | '-' -> ' ' | c -> Char.lowercase_ascii c) s

let contains s w =
  let n = String.length s and m = String.length w in
  let rec go i = i + m <= n && (String.sub s i m = w || go (i + 1)) in
  go 0

let find w =
  wanted := w;
  let w = plain (String.trim w) in
  shown := if w = "" then names else Array.of_list (List.filter (fun n -> contains (plain n) w) (Array.to_list names))

let set name =
  message := match Timed.set_zone name with
    | () -> now := name; name ^ ": the clocks follow in a few seconds"
    | exception Ipc.Remote_error (_, m) -> m
    | exception _ -> "timed does not answer"

let () =
  Gui.run ~title:"Time zone" ~tick:1.0 ~resizable:(320, 240) width height () (fun ui () ->
      let w = Gui.width ui and h = Gui.height ui in
      let m = Zone.moment (Zone.current ()) (Mynos.time ()) in
      Gui.label ~bold:true ui 12 12
        (Printf.sprintf "%s: %04d-%02d-%02d %02d:%02d:%02d %s" !now m.Zone.year m.month m.day m.hour m.minute m.second m.zone);
      Gui.label ~colour:Gui.muted ui 12 42 "Find:";
      let v = Gui.text_field ui 1 60 36 (w - 72) !wanted in
      if v <> !wanted then begin find v; Gui.scroll_to ui 2 0 end;
      let top = 70 and bottom = 40 in
      let tall = h - top - bottom in
      let content = row * Array.length !shown in
      Gui.scroll ui 2 12 top (w - 24) tall (fun y ->
          Array.iteri (fun i n ->
              let at = y + i * row in
              if at > top - row && at < top + tall && Gui.list_item ui 14 at (w - 30 - Gui.bar_w) ~selected:(n = !now) n then set n) !shown;
          content);
      Gui.label ~colour:Gui.muted ui 12 (h - 28)
        (if !message <> "" then !message else if names = [||] then "No /share/zoneinfo" else Printf.sprintf "%d zones" (Array.length !shown)))
