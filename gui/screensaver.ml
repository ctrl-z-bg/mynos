(* screensaver: the Labyrinth when nobody is there, then the screen off; who
   comes back gives the password, if there is one (displayd's gate)
   (mynos-o31g; doc/decisions/gui.md).

     screensaver          show it now
     screensaver X Y      after X minutes the Labyrinth, after Y the screen
                          off (Y > X; 0.5: half a minute); kept in
                          ~/.screensaver
     screensaver off      neither
     screensaver when     what is set
     screensaver watch    wait, and show it when it is time: gui starts this
                          with the graphical session

   displayd says when nobody was there for so long (wait_idle), and turns the
   screen off (screen_off); when, and what is shown, is decided here. *)

let file = Users.home () ^ "/.screensaver"
let default = (10., 20.)

let parse s =
  match Scanf.sscanf_opt (String.trim s) "%f %f%!" (fun x y -> (x, y)) with
  | Some (x, y) when x >= 0.05 && y > x && y <= 10000. -> Some (x, y)
  | _ -> None

(* None: off *)
let settings () =
  match In_channel.with_open_bin file In_channel.input_all with
  | exception Sys_error _ -> Some default
  | s when String.trim s = "off" -> None
  | s -> (match parse s with None -> Some default | some -> some)

let say = function
  | None -> print_endline "screensaver: off"
  | Some (x, y) -> Printf.printf "screensaver: the Labyrinth after %g minutes, the screen off after %g\n%!" x y

(* ---- shown ---- *)

(* the rectangles that changed, as few: for each band of the screen, one *)
let band = 64
let show_changes win rects =
  let h = win.Display.pixels.Gfx.height in
  let n = (h + band - 1) / band in
  let x0 = Array.make n max_int and x1 = Array.make n 0 and y0 = Array.make n max_int and y1 = Array.make n 0 in
  List.iter (fun (x, y, w, h) ->
      for b = y / band to (y + h - 1) / band do
        x0.(b) <- min x0.(b) x;
        x1.(b) <- max x1.(b) (x + w);
        y0.(b) <- min y0.(b) (max y (b * band));
        y1.(b) <- max y1.(b) (min (y + h) ((b + 1) * band))
      done) rects;
  for b = 0 to n - 1 do
    if x1.(b) > x0.(b) then
      Display.damage ~x:x0.(b) ~y:y0.(b) ~w:(x1.(b) - x0.(b)) ~h:(y1.(b) - y0.(b)) win
  done

let frame_time = 1. /. 30.

(* until a key or the mouse; after [dark] seconds, the screen off *)
let show d dark =
  let w, h = Display.call d Display.Info in
  let win = Display.window ~display:d ~title:"Labyrinth" 64 64 in
  Fun.protect ~finally:(fun () -> Display.destroy win) @@ fun () ->
  Gfx.fill win.pixels 0 0 64 64 0;
  Display.fullscreen win true;
  let win = Display.resize win w h in
  Gfx.fill win.pixels 0 0 w h 0;
  Display.damage win;
  Display.raw_keys win true;
  let start = Mynos.uptime () in
  let pressed = ref false and at = ref None in
  (* somebody is there: a key (Shift alone too, once it is let go: closed
     before, a letter's own event would go to the window below), the mouse.
     Not in the first moments: the Enter that started it, let go *)
  let wakes e =
    let early = Mynos.uptime () -. start < 0.7 in
    match e with
    | Display.Close -> true
    | Key _ | Wheel _ -> not early
    | Scan c when c land 0x80 = 0 -> pressed := not early; false
    | Scan _ -> !pressed
    | Mouse { x; y; buttons } ->
      let moved = !at <> Some (x, y, buttons) in
      at := Some (x, y, buttons);
      moved && not early
    | Tick | Focus _ | Key_up _ | Resize _ | Moved _ | Motion _ | Animation_ended _ -> false in
  let rec until_woken () = if not (wakes (Display.next_event win)) then until_woken () in
  (* from now on who is back finds the gate (displayd's, where there is a
     password): asked when the Enter that started us is let go *)
  let locked = ref false in
  let lock () = if not !locked && Mynos.uptime () -. start >= 0.7 then begin
      locked := true;
      try Display.call d Display.Lock with Ipc.Remote_error _ -> ()
    end in
  let picture = Labyrinth.start (Gfx.load_mask "/share/mynos-logo-2x.pgm") w h in
  let rec go next =
    let now = Mynos.uptime () in
    lock ();
    if now -. start >= dark then begin
      Gfx.fill win.pixels 0 0 w h 0;
      Display.damage win;
      Display.call d Display.Screen_off;
      until_woken ()
    end else if now >= next then begin
      show_changes win (Labyrinth.frame picture win.pixels);
      (* late: the next one from now, not all those missed *)
      if not (wakes (Display.poll win)) then go (Float.max (next +. frame_time) now)
    end else if not (wakes (Display.next_event ~timeout:(Float.max 0.001 (next -. now)) win)) then go next in
  go start

let rec watch d =
  match settings () with
  | None -> ()
  | Some (x, y) as set ->
    if Display.call d (Display.Wait_idle (max 1 (int_of_float (60. *. x)))) then begin
      (* set anew while it waited: wait again, so *)
      if settings () = set then begin
        (* (another window may have taken the whole screen just now) *)
        (try show d (60. *. (y -. x)) with Ipc.Remote_error _ -> Mynos.sleep 1.);
        Gc.compact ()                            (* the pictures: some MB *)
      end;
      watch d
    end

let connect () =
  match Display.connect () with
  | d -> d
  | exception Mynos.Error _ -> prerr_endline "screensaver: no display service"; exit 1

let save set text =
  (try Save.text file (text ^ "\n")
   with Sys_error m -> Printf.eprintf "screensaver: not kept: %s\n" m; exit 1);
  say set;
  (* it takes the place of the one that waits (none outside the session) *)
  if set <> None then Gui.spawn ~args:[ "watch" ] "/bin/screensaver.byte"

let () =
  Random.self_init ();
  match List.tl (Array.to_list Sys.argv) with
  | [] ->
    let dark = match settings () with Some (x, y) -> 60. *. (y -. x) | None -> infinity in
    (try show (connect ()) dark
     with Ipc.Remote_error (_, m) -> Printf.eprintf "screensaver: %s\n" m; exit 1)
  | [ "watch" ] -> watch (connect ())
  | [ "when" ] -> say (settings ())
  | [ "off" ] -> save None "off"
  | [ x; y ] when parse (x ^ " " ^ y) <> None -> save (parse (x ^ " " ^ y)) (x ^ " " ^ y)
  | _ ->
    prerr_endline "usage: screensaver [X Y | off | when]: after X minutes the Labyrinth, after Y (more \
                   than X) the screen off; alone, show it now";
    exit 2
