(* tests/ipc/wintest: a window of one machine's program on another
   machine's screen (remote IPC, phase 2: mynos-3vfk.3,
   doc/decisions/remote-ipc.md). Run by tools/run-tests.sh's sec_ipc_pair.

     wintest.byte draw    on B, MYNOS_DISPLAY=a/display: a window, red,
                          on A's screen; a key from A ("x"), then a green
                          square drawn; ends 4 s later without closing it
     wintest.byte look COLOUR MIN SECONDS
                          on A: the screen's pixels of that colour (hex),
                          at least MIN ("wintest: ok seen ..."), or, with
                          MIN 0, none ("wintest: ok gone"), looked at
                          again every second for up to SECONDS
     wintest.byte key     on A: "x" typed into the focused window
                          (run as vncd.byte: displayd takes keys from no other)
     wintest.byte peek    on B: A's screen read is refused (display is
                          exported for windows only)

   Lines "wintest: ok NAME" or "wintest: FAIL NAME: WHY". *)

let say ok name why =
  Printf.printf "wintest: %s %s%s\n%!" (if ok then "ok" else "FAIL") name
    (if ok then "" else ": " ^ why)

let red = 0xC03020 and green = 0x20C030

(* A's session: up when it answers (an emulated A takes its time to
   start it after "gui": up to 90 s, asked each 3 s) *)
let rec window n =
  match Display.window ~title:"remote" 160 100 with
  | exception Ipc.Remote_error (_, m)
    when n > 0 && String.starts_with ~prefix:"no graphical session" m ->
    Mynos.sleep 3.0; window (n - 1)
  | w -> w

let draw () =
  match window 30 with
  | exception e -> say false "window" (Printexc.to_string e)
  | win ->
    Gfx.fill win.Display.pixels 0 0 160 100 red;
    Display.damage win;
    say true "window" "";
    let rec wait n =
      if n = 0 then say false "key" "none within 120 s"
      else match Display.next_event ~timeout:1.0 win with
        | Display.Key "x" -> say true "key" ""
        | _ -> wait (n - 1) in
    wait 120;
    Gfx.fill win.Display.pixels 10 10 40 40 green;
    Display.damage ~x:10 ~y:10 ~w:40 ~h:40 win;
    say true "drew" "";
    Mynos.sleep 4.0

let count colour =
  let v = Display.screen_open () in
  Fun.protect ~finally:(fun () -> Display.screen_close v) (fun () ->
      let c = Display.changes v in
      let px = if c.Display.width = 0 then ""
        else Display.frame v 0 0 c.Display.width c.Display.height in
      let n = ref 0 in
      for i = 0 to String.length px / 4 - 1 do
        if Int32.to_int (String.get_int32_le px (i * 4)) land 0xFFFFFF = colour then incr n
      done;
      !n)

let look colour min seconds =
  let good n = if min = 0 then n = 0 else n >= min in
  let rec go t =
    let n = try count colour with _ -> -1 in
    if good n || t <= 0 then n else (Mynos.sleep 1.0; go (t - 1)) in
  let n = go seconds in
  if min = 0 then say (good n) "gone" (Printf.sprintf "%d pixels of %06x" n colour)
  else say (good n) (Printf.sprintf "seen %06x" colour)
      (Printf.sprintf "%d pixels, %d wanted" n min)

let peek () =
  match Display.screen_open () with
  | v -> Display.screen_close v; say false "peek refused" "A's screen could be read"
  | exception Ipc.Remote_error (_, m) ->
    let has p = let n = String.length p in
      let rec f i = i + n <= String.length m && (String.sub m i n = p || f (i + 1)) in f 0 in
    say (has "windows only") "peek refused" m

let key () =
  let v = Display.screen_open ~input:true () in
  Display.inject_keys v "x";
  Display.screen_close v;
  say true "typed" ""

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "draw" ] -> draw ()
  | [ "look"; c; m; t ] -> look (int_of_string ("0x" ^ c)) (int_of_string m) (int_of_string t)
  | [ "key" ] -> key ()
  | [ "peek" ] -> peek ()
  | _ -> prerr_endline "usage: wintest.byte draw | look COLOUR MIN SECONDS | key | peek"; exit 2
