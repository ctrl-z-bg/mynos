(* viewer: display/1's viewers (mynos-c9g3.2), checked from inside. It
   starts the graphical session, opens a red window, and reads the screen
   as a viewer does (vncd, screenshot): the first changes is the whole
   screen, frame has the window's pixels, a damage comes back as a
   rectangle, the top bar says REMOTE; keys and the pointer injected reach
   the window; on the whole screen (fullscreen), no top bar but REMOTE
   still, the clicks to the window; a viewer without input may not inject. Then screenshot
   (from the RAM disk) writes /disk/shot.png, and the session ends. Each
   check is a line "viewer: ok ..." or "viewer: FAIL ..." in the kernel's
   log, then "viewer: done N failed". *)

let fails = ref 0
let check name ok =
  if not ok then incr fails;
  Mynos.log (Printf.sprintf "viewer: %s %s\n" (if ok then "ok" else "FAIL") name)

let px s w x y =
  let i = 4 * (y * w + x) in
  Char.code s.[i] lor (Char.code s.[i + 1] lsl 8) lor (Char.code s.[i + 2] lsl 16)

let count s w h c =
  let n = ref 0 in
  for y = 0 to h - 1 do for x = 0 to w - 1 do if px s w x y = c then incr n done done;
  !n

let rec event_until ?(tries = 20) win f =
  if tries = 0 then None
  else match Display.next_event ~timeout:0.5 win with
    | e when f e -> Some e
    | _ -> event_until ~tries:(tries - 1) win f

let () =
  let d = Display.connect () in
  Display.call d Display.Start;
  let win = Display.window ~display:d ~title:"Viewer" 200 100 in
  Gfx.fill win.Display.pixels 0 0 200 100 0xFF0000;
  Display.damage win;
  Display.raw_keys win true;
  let v = Display.screen_open ~display:d ~input:true () in
  let c = Display.changes ~timeout:2. v in
  check "first changes: the whole screen"
    (c.Display.active && c.rects = [ (0, 0, c.width, c.height) ]);
  let w = c.width and h = c.height in
  let all = Display.frame v 0 0 w h in
  check "frame: the screen's size" (String.length all = 4 * w * h);
  check "frame: the window's red pixels" (count all w h 0xFF0000 >= 200 * 100);
  let bar = Display.frame v 0 0 w 24 in
  check "the top bar says REMOTE" (count bar w 24 0xB0452E > 100);
  Gfx.fill win.Display.pixels 10 10 20 20 0x00FF00;
  Display.damage ~x:10 ~y:10 ~w:20 ~h:20 win;
  let c2 = Display.changes ~timeout:2. v in
  check "changes: the damage comes back"
    (List.exists (fun (x, y, rw, rh) -> rw >= 20 && rh >= 20 && rw * rh < w * h / 4
                                        && x >= 0 && y >= 0) c2.rects);
  (* (the clock in the top bar is drawn again every second: that may come) *)
  let c3 = Display.changes ~timeout:0.3 v in
  check "changes: nothing more, in time (but the top bar's clock)"
    (List.for_all (fun (_, y, _, rh) -> y + rh <= 24) c3.rects);
  Display.inject_keys v "a";
  check "inject_keys: a key"
    (event_until win (function Display.Key "a" -> true | _ -> false) <> None);
  Display.inject_keys v "\027[97;1:3u";
  check "inject_keys: its release"
    (event_until win (function Display.Key_up "a" -> true | _ -> false) <> None);
  Display.inject_keys v "\027[>30k";
  check "inject_keys: a scan code"
    (event_until win (function Display.Scan 30 -> true | _ -> false) <> None);
  (* the window's content: where its red pixels are *)
  let rx = ref (-1) and ry = ref (-1) in
  for y = h - 1 downto 0 do for x = w - 1 downto 0 do
      if px all w x y = 0xFF0000 then (rx := x; ry := y) done done;
  Display.inject_pointer v (!rx + 100) (!ry + 50) 1;
  Display.inject_pointer v (!rx + 100) (!ry + 50) 0;
  check "inject_pointer: a click in the window"
    (event_until win (function Display.Mouse { buttons = 1; _ } -> true | _ -> false) <> None);
  (* the whole screen (fullscreen, mynos-pa14.6): a resize to the
     screen's size, the window's pixels up to the top (no top bar), the
     REMOTE warning still there in the top right corner, the pointer's
     clicks to the window; then its place back *)
  Display.fullscreen win true;
  check "fullscreen: a resize to the screen's size"
    (event_until win (function Display.Resize (rw, rh) -> rw = w && rh = h | _ -> false) <> None);
  let full = Display.resize win w h in
  Gfx.fill full.Display.pixels 0 0 w h 0x0000FF;
  Display.damage full;
  ignore (Display.changes ~timeout:1. v);
  let row = Display.frame v 0 30 w 1 in
  check "fullscreen: the window's pixels where the top bar was" (count row w 1 0x0000FF = w);
  let corner = Display.frame v (w - 80) 0 80 24 in
  check "fullscreen: REMOTE still shows" (count corner 80 24 0xB0452E > 100);
  Display.inject_pointer v 5 5 1;
  Display.inject_pointer v 5 5 0;
  check "fullscreen: a click to the window, at its own coordinates"
    (event_until full (function Display.Mouse { x = 5; y = 5; buttons = 1 } -> true | _ -> false) <> None);
  Display.fullscreen full false;
  check "fullscreen off: a resize back"
    (event_until full (function Display.Resize (200, 100) -> true | _ -> false) <> None);
  let win = Display.resize full 200 100 in
  Gfx.fill win.Display.pixels 0 0 200 100 0xFF0000;
  Display.damage win;
  let ro = Display.screen_open ~display:d () in
  check "a viewer without input may not inject"
    (match Display.inject_keys ro "x" with
     | () -> false | exception Ipc.Remote_error _ -> true);
  Display.screen_close ro;
  Display.screen_close v;
  let code = match Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/screenshot.byte"; "/disk/shot.png" |]) with
    | Mynos.Exited n -> n | _ -> 255 in
  check "screenshot: written" (code = 0 && Sys.file_exists "/disk/shot.png");
  Display.destroy win;
  Display.call d Display.Stop;
  Mynos.log (Printf.sprintf "viewer: done %d failed\n" !fails)
