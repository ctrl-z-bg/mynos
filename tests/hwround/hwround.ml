(* hwround: a hardware round, all by itself (mynos-eblt). On a test stick
   (tools/make-usb-pc.sh with ROUND=1) /etc/autostart runs it at boot, as
   round/vncd.byte: it types and points as a person, and displayd lets
   only a program of that name (mynos-ljp7; copied elsewhere by hand, give
   it that name too, and viewer.byte: viewer/vncd.byte). The
   owner plugs the stick in, boots, watches, and at the end presses the
   power button. It does what a round's checklist asked of him:

   - Ariadne (installed with pkg if it is not: the stick's Wi-Fi) on
     long2.html, scrolled slowly then fast, as a person does;
   - windows of its own, with moving content, opened, dragged by their
     title bars, raised by clicks;
   - first, viewer.byte (display/1's viewers, buffers, layers), if it is
     there, alone on the screen;
   - a video in Orpheus for some seconds, if the stick has both; then
     the whole of it, with mediad's figures at its end;
   - the screen dark, then a touch of the pointer: it comes back (the
     backlight with it);
   - where the display has the switch igfxflip (Gemini Lake): the same
     again in a second session with the screen in two buffers, the switch
     taken away after;
   - what the display says it shows (displayinfo's: the backend, each
     window and layer) at each stage;
   - where the display is a Radeon Palm's: gpud's engines rung by rung
     (each switch, its self-tests), then displayd's copies and video by
     the GPU, their frame times (mynos-rawl.1);
   - where gpud runs on an Intel GPU: its probe, its GTT's test, its
     blitter's, its media engine's (the clips of /home/user/uvd, against
     FFmpeg's checksums; mynos-rawl.6), then displayd's frame times with
     gpuscreen and without (mynos-rawl.5);
   - the network's speed: a 9.5 MB file fetched twice, timed; with athd,
     its refinements one by one; with brcmsd, its variants, each joining;
   - vncd, and sshd (nettools) for the keys the stick has (a way in);
   - where gpud runs (a Radeon Palm), its UVD module: up in each
     variant of its switches, the clips of /home/user/uvd decoded by it
     and by openh264, compared, timed; a video played through it.

   Each step is a line "round: ..." in the kernel's log, which hwinfo
   writes into /var/hwinfo/MACHINE/log.txt every 10 s (all of them
   into round.txt: log.txt keeps the last 64 KB only), beside the
   drivers' own (igfx.txt): one stick, several machines, nothing to name
   by hand. At the end one question for the eyes (junk, flicker, a cut
   while things moved: Y or N), then the power button turns the machine
   off (ACPI's, through acpid: a check of its own); with the switch
   /home/user/roundauto, nothing to answer: the round turns the machine
   off itself. *)

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("round: " ^ s ^ "\n")) fmt

let exists f = Sys.file_exists f

(* a command line run by sh, as typed: its process *)
let sh_spawn line =
  let f = Printf.sprintf "/tmp/round-%d.sh" (int_of_float (Mynos.uptime () *. 1000.)) in
  Out_channel.with_open_bin f (fun oc -> output_string oc (line ^ "\n"));
  Mynos.spawn "ocamlrun" [| "ocamlrun"; "/bin/sh.byte"; f |]

let sh_run line =
  match Mynos.wait (sh_spawn line) with
  | Mynos.Exited c -> c
  | _ -> -1

(* the same within [secs]: past them the command is ended, its children
   first (pkg's, fetch's: sh waits for them), and -2 returned. A network
   that crawls (athd's refinements on the TravelMate, round 6) held the
   round at the welcome window for good *)
let sh_run_for secs line =
  let pid = sh_spawn line in
  let alive p = match Mynos.process_info p with Some i -> i.Mynos.alive | None -> false in
  let until = Mynos.uptime () +. secs in
  while alive pid && Mynos.uptime () < until do Mynos.sleep 0.5 done;
  let timed_out = alive pid in
  if timed_out then begin
    let rec tree p =
      List.iter (fun q -> if q.Mynos.parent = p then tree q.Mynos.p_pid)
        (try Mynos.processes () with _ -> []);
      (try Mynos.kill p with _ -> ())
    in
    tree pid
  end;
  match Mynos.wait pid with
  | _ when timed_out -> -2
  | Mynos.Exited c -> c
  | _ -> -1

(* ---- the screen, as a viewer with input sees it ---- *)

(* the display service: connected when first needed, again after an
   error (displayd not there yet, or restarted: the TravelMate's crashed) *)
let dref = ref None
let disp () =
  match !dref with
  | Some d -> d
  | None -> let d = Display.connect () in dref := Some d; d
let forget () = dref := None
let viewer = ref None

let rec session ?(tries = 120) () =
  match !viewer with
  | Some v -> v
  | None ->
    let v = try Some (Display.screen_open ~display:(disp ()) ~input:true ()) with _ -> forget (); None in
    (match v with
     | Some v when (try (Display.changes ~timeout:1. v).Display.active with _ -> false) ->
       viewer := Some v; v
     | Some v ->
       (try Display.screen_close v with _ -> ());
       if tries = 0 then failwith "no graphical session";
       Mynos.sleep 0.5; session ~tries:(tries - 1) ()
     | None ->
       if tries = 0 then failwith "no display";
       Mynos.sleep 0.5; session ~tries:(tries - 1) ())

let close_viewer () =
  (match !viewer with Some v -> (try Display.screen_close v with _ -> ()) | None -> ());
  viewer := None

let size () =
  let c = Display.changes ~timeout:(-1.) (session ()) in
  (c.Display.width, c.Display.height)

let pointer ?wheel x y b = Display.inject_pointer ?wheel (session ()) x y b
let keys s = Display.inject_keys (session ()) s

let click x y =
  pointer x y 0; Mynos.sleep 0.05;
  pointer x y 1; Mynos.sleep 0.08;
  pointer x y 0; Mynos.sleep 0.3

(* a drag, as a hand does it: steps of a few pixels, 60 a second *)
let drag (x0, y0) (x1, y1) =
  let n = max 1 (max (abs (x1 - x0)) (abs (y1 - y0)) / 6) in
  pointer x0 y0 0; Mynos.sleep 0.1;
  pointer x0 y0 1; Mynos.sleep 0.1;
  for i = 1 to n do
    pointer (x0 + (x1 - x0) * i / n) (y0 + (y1 - y0) * i / n) 1;
    Mynos.sleep 0.016
  done;
  pointer x1 y1 0; Mynos.sleep 0.3

(* where this colour is on the screen: its bounding box, if any *)
let find colour =
  let w, h = size () in
  let s = Display.frame (session ()) 0 0 w h in
  let x0 = ref w and y0 = ref h and x1 = ref (-1) and y1 = ref (-1) in
  for y = 0 to h - 1 do
    for x = 0 to w - 1 do
      let i = 4 * (y * w + x) in
      let p = Char.code s.[i] lor (Char.code s.[i + 1] lsl 8) lor (Char.code s.[i + 2] lsl 16) in
      if p = colour then begin
        if x < !x0 then x0 := x;
        if y < !y0 then y0 := y;
        if x > !x1 then x1 := x;
        if y > !y1 then y1 := y
      end
    done
  done;
  if !x1 < 0 then None else Some (!x0, !y0, !x1 - !x0 + 1, !y1 - !y0 + 1)

(* displayinfo's, into the log *)
let describe stage =
  (try
     let name, can, switches = Display.backend ~display:(disp ()) () in
     log "[%s] backend: %s; in hardware: %s; switches: %s" stage name
       (if can = [] then "nothing" else String.concat ", " can)
       (if switches = [] then "none" else String.concat ", " switches)
   with e -> log "[%s] backend: %s" stage (Printexc.to_string e));
  try
    List.iter (fun (id, title, items) ->
        log "[%s] window %d \"%s\"" stage id title;
        List.iter (fun (h : Display.how) ->
            log "[%s]   %s: %s%s" stage h.what h.how (if h.why = "" then "" else "; " ^ h.why))
          items)
      (Display.how_all (session ()))
  with e -> log "[%s] windows: %s" stage (Printexc.to_string e)

let titled pred =
  try List.exists (fun (_, t, _) -> pred t) (Display.how_all (session ())) with _ -> false

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
  go 0

let wait_for what ?(secs = 30.) f =
  let until = Mynos.uptime () +. secs in
  let rec loop () =
    if f () then true
    else if Mynos.uptime () > until then (log "%s: not in %.0f s" what secs; false)
    else (Mynos.sleep 0.5; loop ())
  in
  loop ()

(* ---- the steps ---- *)

let ariadne_bin = "/usr/local/bin/ariadne"

(* an address from DHCP (netd's config), within a minute: Wi-Fi joins some
   seconds after boot, and pkg run before it died in the console (the Y11) *)
(* netd says "0.0.0.0" when it has none: it answers without an address
   after 30 s (mynos-1xfw: the Samsung 305U, no cable and its Wi-Fi not
   driven, had the round wait forever) *)
let addressed (c : Net.config) = c.Net.address <> "" && c.Net.address <> "0.0.0.0"

let network () =
  let up () =
    try addressed (Net.call (Net.connect ()) Net.Config)
    with _ -> false in
  if wait_for "a network address" ~secs:60. up then begin
    log "the network: up";
    (* the clock too: the Aspire One's CMOS battery is dead, its clock
       starts in 2000 until timed's NTP sets it, and TLS refused every
       certificate before (round 7: "validity starts in the future") *)
    let set () = Mynos.time () > 1.75e9 in
    if not (set ()) then begin
      log "the clock: %.0f, not set yet: waiting for timed's NTP" (Mynos.time ());
      if wait_for "the clock set" ~secs:60. set then log "the clock: set"
    end;
    true
  end else false

(* Ariadne's package is for 64-bit MyNOS (x86-64, AArch64): on an i386
   (the Aspire One, the N510) its steps are left out, and so they are
   without a network (the Aspire One's card has no driver yet) *)
let install_ariadne () =
  if Sys.word_size = 32 then log "Ariadne: no package for a 32-bit MyNOS: its steps left out"
  else if not (exists ariadne_bin) && not (network ()) then
    log "Ariadne: not installed (no network): its steps left out"
  else
  let rec go k =
    if exists ariadne_bin then log "Ariadne: installed"
    else if k = 0 then log "Ariadne: not installed (no network?): its steps left out"
    else begin
      log "Ariadne: pkg install ariadne (try %d)" (7 - k);
      if sh_run_for 300. "pkg install ariadne" = -2 then log "Ariadne: pkg install: not in 5 minutes, ended";
      if not (exists ariadne_bin) then Mynos.sleep 10.;
      go (k - 1)
    end
  in
  go 6

(* the network's speed, as a program sees it: a package of 9.5 MB
   (Ariadne 0.17's archive) fetched from the packages' server into /tmp,
   timed; the Wi-Fi drivers' refinements measured by it (mynos-u03m) *)
let speed_url =
  "https://raw.githubusercontent.com/ctrl-z-bg/mynos-packages/main/packages/ariadne-0.17-51eb84968426.tar"

(* within [secs] (60): a fetch ended there says how far it got, which
   is a speed too *)
let speed ?(what = "") ?(secs = 60.) () =
  let what = if what = "" then "" else " (" ^ what ^ ")" in
  let up = try addressed (Net.call (Net.connect ()) Net.Config) with _ -> false in
  if not up then log "speed%s: no network: left out" what
  else begin
    let f = "/tmp/round-speed.bin" in
    let t0 = Mynos.uptime () in
    let out = "/tmp/round-fetch.txt" in
    let code = sh_run_for secs (Printf.sprintf "fetch -o %s %s > %s 2>&1" f speed_url out) in
    let dt = Mynos.uptime () -. t0 in
    let size = try Int64.to_int (In_channel.with_open_bin f In_channel.length) with _ -> -1 in
    (try Sys.remove f with Sys_error _ -> ());
    let rate () = Printf.sprintf "%.2f MB/s (%.1f Mb/s)"
        (float size /. dt /. 1e6) (float size *. 8. /. dt /. 1e6) in
    if code = 0 && size > 0 then log "speed%s: %d bytes in %.1f s: %s" what size dt (rate ())
    else if code = -2 && size > 0 then
      log "speed%s: not done in %.0f s, %d bytes by then: %s" what secs size (rate ())
    else begin
      (* what fetch said: the Aspire One's failed in 0.4 s, round 6 *)
      let said = try String.trim (In_channel.with_open_bin out In_channel.input_all) with _ -> "" in
      log "speed%s: the fetch failed (%d, %d bytes in %.1f s): %s" what code size dt
        (if said = "" then "(it said nothing)" else String.concat " / " (String.split_on_char '\n' said))
    end;
    (try Sys.remove out with Sys_error _ -> ())
  end

let ariadne_pid = ref None

let ariadne stage =
  if Sys.word_size = 64 && exists ariadne_bin && exists "/home/user/long2.html" then begin
    let is_ariadne t = contains t "Ariadne" || contains t "long" in
    if not (titled is_ariadne) then begin
      ariadne_pid := Some (sh_spawn "ariadne file:///home/user/long2.html");
      if wait_for "Ariadne's window" (fun () -> titled is_ariadne) then Mynos.sleep 6.
    end;
    (* the new window has the focus: the keys go to it; the wheel where
       the pointer is, the screen's middle (Ariadne's window, new, there) *)
    let w, h = size () in
    let t0 = Mynos.uptime () in
    for _ = 1 to 40 do keys "\027[B"; Mynos.sleep 0.06 done;      (* slowly: Down *)
    for _ = 1 to 20 do pointer ~wheel:(-1) (w / 2) (h / 2) 0; Mynos.sleep 0.05 done;
    for _ = 1 to 8 do keys "\027[6~"; Mynos.sleep 0.12 done;      (* fast: PgDn *)
    for _ = 1 to 8 do keys "\027[5~"; Mynos.sleep 0.12 done;      (* PgUp *)
    for _ = 1 to 30 do pointer ~wheel:3 (w / 2) (h / 2) 0; Mynos.sleep 0.03 done;
    log "[%s] Ariadne scrolled for %.1f s" stage (Mynos.uptime () -. t0);
    describe (stage ^ ", Ariadne focused")
  end

(* three windows of its own, their content moving: dragged, raised *)
let colours = [| 0x1E7BC8; 0xC8501E; 0x2EA05A |]

let own_windows stage =
  let w, h = size () in
  let ws = Array.mapi (fun i c ->
      let win = Display.window ~display:(disp ()) ~title:(Printf.sprintf "Round %c" (Char.chr (65 + i))) 300 180 in
      Gfx.fill win.Display.pixels 0 0 300 180 c;
      ignore (Gfx.text win.Display.pixels 10 10 (Printf.sprintf "window %c" (Char.chr (65 + i))) 0xFFFFFF);
      Display.damage win;
      Display.move win (60 + 140 * i) (90 + 70 * i);
      win) colours in
  let frame k =
    Array.iteri (fun i win ->
        let x = (k * (3 + i)) mod 280 in
        Gfx.fill win.Display.pixels 0 60 300 60 colours.(i);
        Gfx.fill win.Display.pixels x 60 20 60 0xFFFFFF;
        Display.damage ~x:0 ~y:60 ~w:300 ~h:60 win) ws in
  for k = 1 to 60 do frame k; Mynos.sleep 0.016 done;
  describe (stage ^ ", three windows");
  (* each dragged by its title bar (22 px above its content), across *)
  Array.iteri (fun i c ->
      match find c with
      | Some (x, y, _, _) ->
        let tx = x + 120 and ty = y - 11 in
        drag (tx, ty) (min (w - 200) (tx + 260 - 90 * i), min (h - 220) (ty + 120));
        frame (100 + i)
      | None -> log "[%s] window %d: not found on the screen" stage i) colours;
  (* raised by a click on each in turn, twice *)
  for _ = 1 to 2 do
    Array.iteri (fun i c ->
        match find c with
        | Some (x, y, cw, ch) -> click (x + cw - 20) (y + ch - 20); frame (200 + i); Mynos.sleep 0.5
        | None -> ()) colours
  done;
  describe (stage ^ ", windows moved and raised");
  Array.iter Display.destroy ws

(* viewer.byte starts the session itself and ends it: run before gui's,
   alone on the screen, as the tests run it (with gui's windows about,
   its checks of what is where failed) *)
let viewer_test () =
  (* displayd answers some seconds after boot (the Y11: viewer.byte, run
     before it did, died at once: exit 2) *)
  ignore (wait_for "the display service" ~secs:60.
            (fun () -> try ignore (Display.backend ~display:(disp ()) ()); true
              with _ -> forget (); false));
  if exists "/home/user/viewer/vncd.byte" then begin
    log "viewer.byte: started";
    let code = match Mynos.wait (Mynos.spawn "ocamlrun" [| "ocamlrun"; "/home/user/viewer/vncd.byte" |]) with
      | Mynos.Exited c -> c | _ -> -1 in
    log "viewer.byte: ended (%d): its checks are its lines \"viewer: ...\"" code
  end

let video () =
  let o = "/home/user/orpheus.byte" and v = "/home/user/video-small.webm" in
  if exists o && exists v then begin
    log "Orpheus: the video for 12 s";
    let p = Mynos.spawn "ocamlrun" [| "ocamlrun"; o; v |] in
    Mynos.sleep 6.;
    describe "a video playing";
    Mynos.sleep 6.;
    (try Mynos.kill p with _ -> ());
    ignore (Mynos.wait p);
    log "Orpheus: closed"
  end

(* the whole minute of the same video (640x360 VP9), Orpheus in its
   window, and mediad's own figures at its end: pictures shown, dropped,
   the decoding's and the conversion's time (the media session's
   mynos-048l: the N510's scalar converter took 23.8 s of the 60 on
   2026-12-18, 276 of 1800 dropped) *)
let video_whole () =
  let o = "/home/user/orpheus.byte" and v = "/home/user/video-small.webm" in
  if exists o && exists v then begin
    log "Orpheus: the whole video (a minute), for mediad's figures";
    let from = Mynos.log_position () in
    let mediad_lines () =
      let b = Buffer.create 4096 in
      let rec read pos =
        let s = try Mynos.log_read pos 16384 with _ -> "" in
        if s <> "" then (Buffer.add_string b s; read (pos + String.length s)) in
      read from;
      List.filter (fun l -> contains l "mediad: video ")
        (String.split_on_char '\n' (Buffer.contents b)) in
    (* its own end: "(ended)"; the 12-s video's line, "(closed)", comes
       once mediad has closed that session, after this step started (the
       ASUS X501U's, 2026-12-22: taken for this one's) *)
    let ended () =
      List.exists (fun l -> contains l "pictures shown" && contains l "(ended)") (mediad_lines ()) in
    let p = Mynos.spawn "ocamlrun" [| "ocamlrun"; o; v |] in
    let t0 = Mynos.uptime () in
    while not (ended ()) && Mynos.uptime () -. t0 < 80. do Mynos.sleep 1. done;
    let at_end = ended () in
    (try Mynos.kill p with _ -> ());
    ignore (Mynos.wait p);
    if not at_end then Mynos.sleep 2.;
    (match mediad_lines () with
     | [] -> log "Orpheus: no figures from mediad in %.0f s" (Mynos.uptime () -. t0)
     | ls -> List.iter (fun l -> log "Orpheus: %s" (String.trim l)) ls);
    log "Orpheus: closed (%s)" (if at_end then "the video ended" else "not ended in 80 s")
  end

(* where displayd's frame time goes (the media session's, mynos-6hp8:
   before a GPU's copy engine takes the copy into the screen): with
   /etc/drivers/displaytimes displayd logs every 10 s its frames, the time
   composing and the time copying into the screen. For 30 s each: a
   window dragged about, the video playing, a page scrolled; then 11 s
   still and the pointer nudged, so the stage's last lines come out (they
   come with a frame), each "displayd: times" line in round.txt under
   its stage's name *)
(* the kernel's log from a position: its lines with this text *)
let log_lines_from from text =
  let b = Buffer.create 4096 in
  let rec read pos =
    let s = try Mynos.log_read pos 16384 with _ -> "" in
    if s <> "" then (Buffer.add_string b s; read (pos + String.length s)) in
  read from;
  List.filter (fun l -> contains l text) (String.split_on_char '\n' (Buffer.contents b))

(* the media session's (mynos-6hp8): the memory types as the firmware left
   them (the kernel's boot lines, before the 64 KB log goes round) and
   displayd's memory bench (with displaytimes), into round.txt *)
let memory_lines () =
  List.iter (fun l -> log "memory: %s" (String.trim l))
    (log_lines_from 0 "Memory types:" @ log_lines_from 0 "displayd: memory:")

let display_times ?(label = "") () =
  if (exists "/etc/drivers/displaytimes" || exists "/home/user/displaytimes") then begin
    let lines_since from =
      let b = Buffer.create 4096 in
      let rec read pos =
        let s = try Mynos.log_read pos 16384 with _ -> "" in
        if s <> "" then (Buffer.add_string b s; read (pos + String.length s)) in
      read from;
      List.filter (fun l -> contains l "displayd: times")
        (String.split_on_char '\n' (Buffer.contents b)) in
    let w, h = size () in
    let measured name f =
      let name = if label = "" then name else label ^ ", " ^ name in
      let from = Mynos.log_position () in
      let t0 = Mynos.uptime () in
      (try f () with e -> log "[times: %s] stopped: %s" name (Printexc.to_string e));
      let secs = Mynos.uptime () -. t0 in
      Mynos.sleep 11.;
      pointer (w / 2) (h / 2) 0; pointer (w / 2 + 10) (h / 2 + 10) 0;
      Mynos.sleep 1.;
      match lines_since from with
      | [] -> log "[times: %s] %.0f s: no \"displayd: times\" lines" name secs
      | ls -> List.iter (fun l -> log "[times: %s] %s" name (String.trim l)) ls in
    log "displaytimes: displayd's frame times, four stages of 30 s%s" (if label = "" then "" else " (" ^ label ^ ")");
    (* the drag's cost depends on what is under it (round 15 and the
       QEMU checks: over Ariadne's alpha layers 5x what it is over the
       desktop): measured both ways, the same in every session *)
    let is_ariadne t = contains t "Ariadne" || contains t "long" in
    let open_ariadne () =
      if Sys.word_size = 64 && exists ariadne_bin && exists "/home/user/long2.html" && not (titled is_ariadne) then begin
        ariadne_pid := Some (sh_spawn "ariadne file:///home/user/long2.html");
        if wait_for "Ariadne's window" (fun () -> titled is_ariadne) then Mynos.sleep 6.
      end in
    let close_ariadne () =
      (try List.iter (fun p -> if p.Mynos.name = "ariadne" then (try Mynos.kill p.Mynos.p_pid with _ -> ()))
             (Mynos.processes ()) with _ -> ());
      ariadne_pid := None;
      ignore (wait_for "Ariadne's window gone" ~secs:10. (fun () -> not (titled is_ariadne))) in
    let drag_about () =
      let win = Display.window ~display:(disp ()) ~title:"Round times" 400 260 in
      Gfx.fill win.Display.pixels 0 0 400 260 0x7A2EA0;
      ignore (Gfx.text win.Display.pixels 10 10 "dragged about" 0xFFFFFF);
      Display.damage win;
      Display.move win 80 120;
      Mynos.sleep 1.;
      let t0 = Mynos.uptime () in
      let k = ref 0 in
      while Mynos.uptime () -. t0 < 30. do
        (match find 0x7A2EA0 with
         | Some (x, y, _, _) ->
           let tx = x + 150 and ty = y - 11 in
           let dx = if !k land 1 = 0 then 1 else -1 in
           drag (tx, ty) (max 20 (min (w - 260) (tx + dx * (w / 3))), max 20 (min (h - 280) (ty + dx * (h / 4))))
         | None -> Mynos.sleep 1.);
        incr k
      done;
      Display.destroy win in
    close_ariadne ();
    measured "a window dragged over the desktop" drag_about;
    if Sys.word_size = 64 && exists ariadne_bin && exists "/home/user/long2.html" then begin
      open_ariadne ();
      measured "a window dragged over Ariadne" drag_about
    end;
    let o = "/home/user/orpheus.byte" and v = "/home/user/video-small.webm" in
    if exists o && exists v then
      measured "the video" (fun () ->
          let p = Mynos.spawn "ocamlrun" [| "ocamlrun"; o; v |] in
          Mynos.sleep 30.;
          (try Mynos.kill p with _ -> ());
          ignore (Mynos.wait p));
    if Sys.word_size = 64 && exists ariadne_bin && exists "/home/user/long2.html" then
      measured "a page scrolled" (fun () ->
          open_ariadne ();
          let t0 = Mynos.uptime () in
          while Mynos.uptime () -. t0 < 30. do
            for _ = 1 to 20 do pointer ~wheel:(-1) (w / 2) (h / 2) 0; Mynos.sleep 0.05 done;
            for _ = 1 to 20 do pointer ~wheel:1 (w / 2) (h / 2) 0; Mynos.sleep 0.05 done
          done)
  end

let dark () =
  log "the screen dark for 8 s";
  (try Display.call (disp ()) Display.Screen_off with e -> log "screen_off: %s" (Printexc.to_string e));
  Mynos.sleep 8.;
  let w, h = size () in
  pointer (w / 2) (h / 2) 0; pointer (w / 2 + 40) (h / 2 + 20) 0;     (* somebody there *)
  Mynos.sleep 3.;
  log "the pointer moved: the screen back"

let stage name =
  log "== %s" name;
  ignore (session ());
  describe name;
  ariadne name;
  own_windows name

(* what only eyes see (no capture of Intel's output here): one question,
   one key, its answer in the log; then the power button *)
let done_window () =
  let win = Display.window ~display:(disp ()) ~title:"The round" 600 170 in
  let say lines =
    Gfx.fill win.Display.pixels 0 0 600 170 0x1B3A57;
    List.iteri (fun i (bold, l) -> ignore (Gfx.text ~bold win.Display.pixels 20 (24 + 30 * i) l 0xFFFFFF)) lines;
    Display.damage win in
  say [ (true, "Nearly done: one question.");
        (false, "While the pages and windows moved, did you see junk,");
        (false, "flicker, or a cut across the picture?");
        (true, "Press Y (yes, I saw some) or N (no, all clean).") ];
  let rec answer k =
    match Display.next_event ~timeout:5. win with
    | Display.Key ("y" | "Y") -> "yes: junk, flicker or a cut seen"
    | Display.Key ("n" | "N") -> "no: all clean"
    | Display.Tick -> if k >= 120 then "no answer in 10 minutes" else answer (k + 1)
    | _ -> answer k   (* (only the 5 s ticks count: the pointer's moves
                         ran the 120 out in seconds on the TravelMate,
                         round 7, the question gone before it was read) *)
  in
  log "[eyes] %s" (answer 0);
  (* the media session's (round 6, the TravelMate): a window leaving its
     plane showed the screen's stale pixels; displayinfo's picture cannot
     see that, eyes only *)
  say [ (true, "And one more.");
        (false, "Did the Welcome window flash junk as other");
        (false, "windows opened, closed or took the focus?");
        (true, "Press Y (yes) or N (no).") ];
  log "[eyes, Welcome window] %s" (answer 0);
  say [ (true, "Thank you: the round's log is being written..."); ];
  Mynos.sleep 12.;                  (* (hwinfo writes log.txt every 10 s) *)
  say [ (true, "The round is done.");
        (false, "Press the power button: the machine turns off.");
        (false, "Then the stick goes to the next machine.") ];
  let rec idle () = ignore (Display.next_event ~timeout:5. win); idle () in
  idle ()

(* each step on its own: one that fails (displayd gone: the TravelMate's
   crashed and init restarted it) is logged, the session started again,
   and the round goes on *)
let step name f =
  try f () with e ->
    log "%s: stopped: %s" name (Printexc.to_string e);
    close_viewer ();
    forget ();
    Mynos.sleep 3.;
    if not (try (Display.changes ~timeout:1. (session ~tries:4 ())).Display.active with _ -> false) then begin
      log "the session again (gui)";
      close_viewer ();
      ignore (sh_spawn "gui")
    end

(* athd's refinements, one by one (mynos-u03m): round 6 found the
   TravelMate's network crawling with them all and fine with
   /etc/drivers/athlegacy (athd as it was: legacy rates, CCMP on the host).
   On a machine whose Wi-Fi is athd's the round works with athlegacy
   (Ariadne and nettools installed, the speed measured), then measures the
   refinements all on, and some taken away alone (athnoqos,
   athnoampdu: athd reads them at each join, wifi off and on),
   each fetch within 45 s; at the end athlegacy again, which stays *)
let athd_here () =
  try List.exists (fun p -> p.Mynos.name = "athd") (Mynos.processes ()) with _ -> false

let rejoin () =
  ignore (sh_run "wifi off");
  Mynos.sleep 2.;
  ignore (sh_run "wifi on");
  ignore (network ());
  Mynos.sleep 5.

let switches = [ "athlegacy"; "athnoht"; "athnosgi"; "athswccmp"; "athnoampdu"; "athlegacytx"; "athnoqos" ]
let set_switches on =
  List.iter (fun s ->
      let f = "/etc/drivers/" ^ s in
      if List.mem s on then Out_channel.with_open_bin f (fun _ -> ())
      else (try Sys.remove f with Sys_error _ -> ())) switches

(* (until round 24 the round's own downloads went by athlegacy: HT
   carried none; since the WMM fix the default carries them) *)
let athd_legacy () =
  if athd_here () then log "athd: the default (HT) for the round's own downloads" 

let athd_each () =
  if athd_here () then begin
    List.iter (fun (what, on) ->
        log "athd: %s, the network joined again" what;
        set_switches on;
        rejoin ();
        speed ~what ~secs:45. ())
      (* round 7 found HT the cause (athnoht fine, the others not);
         then: HT with athd's A-MSDUs and resets, without the block ack
         sessions, and HT received but legacy rates sent *)
      (* round 8: HT's reception failed with every variant; athd now
         sends QoS data on HT links (athnoqos: plain data, as before) *)
      [ "all the refinements", [];
        "athnoqos", [ "athnoqos" ];
        "athnoampdu", [ "athnoampdu" ] ];
    (* round 24 (the WMM fix): HT carries the downloads at last, 19-25
       Mb/s against athlegacy's 6: the default stays for the round's
       other steps; athlegacy measured last *)
    log "athd: athlegacy, the network joined again";
    set_switches [ "athlegacy" ];
    rejoin ();
    speed ~what:"athlegacy" ();
    log "athd: the default (HT, it stays), the network joined again";
    set_switches [];
    rejoin ()
  end

(* rt2860d's 802.11n (mynos-9a4o): round 13 found HT reception with the
   block ack sessions declined 10 times slower than legacy (the access
   point asked again every second); round 18 found rtba working (WMM);
   round 20 found every mode at 15-17 Mb/s, the old receiver's gain
   (rtnotune) no different. HT with block acks is the driver's default
   now; its switches, read at each join: rtlegacy (a legacy station),
   rtht (HT, the sessions declined: stalls, left out), rtnotune (the old
   gain, removed here). Legacy once, then the default again, which
   stays *)
let rt_switches = [ "rtht"; "rtba"; "rtlegacy"; "rtnotune" ]
let set_rt on =
  List.iter (fun s ->
      let f = "/etc/drivers/" ^ s in
      if List.mem s on then Out_channel.with_open_bin f (fun _ -> ())
      else (try Sys.remove f with Sys_error _ -> ())) rt_switches

let rt2860_each () =
  if (try List.exists (fun p -> p.Mynos.name = "rt2860d") (Mynos.processes ()) with _ -> false) then begin
    List.iter (fun (what, on) ->
        log "rt2860d: %s, the network joined again" what;
        set_rt on;
        rejoin ();
        speed ~what ~secs:60. ())
      [ "rtlegacy (a legacy station)", [ "rtlegacy" ];
        "the default (HT, block acks accepted)", [] ];
    log "rt2860d: the default (it stays): the network's cap measured on it";
    set_rt []
  end

(* brcmsd's variants (mynos-6k1h): round 24 found the 305U's BCM4313
   joining never, its frames held in the chip for seconds and sent late;
   round 25 that its carrier sense never drops (99-100% busy), Bluetooth
   ruled out. Round 26: brcmsd's delays fixed (the cycle counter, not the
   millisecond clock), its probe's experiments in its lines, and a
   variant for each remaining suspect. Each variant a switch brcmsd reads
   at each join (its header says what each does), the network joined
   again (wifi off and on) and given 100 s to join, 30 more for an
   address, a short fetch if it comes; brcms.txt has the rest. The first
   variant that joined stays for the rest of the round, else the
   default; the network's name never logged. Round 25's variants
   (brcmsbtpull, brcmsgpio56, brcmsbtc, brcmsawake, brcmskick) are left
   out of the cycle: none changed carrier sense *)
let brcms_switches = [ "brcmsbtpull"; "brcmsgpio56"; "brcmsbtc"; "brcmsawake"; "brcmskick"; "brcmsfresh";
                       "brcmsbest"; "brcmsnotone"; "brcmsnocal"; "brcmsnoed"; "brcmsslow"; "brcmsepa"; "brcmsswbt";
                       "brcmsant0"; "brcmsant1" ]
let set_brcms on =
  List.iter (fun s ->
      let f = "/etc/drivers/" ^ s in
      if List.mem s on then Out_channel.with_open_bin f (fun _ -> ())
      else (try Sys.remove f with Sys_error _ -> ())) brcms_switches

let brcms_rejoin () =
  ignore (sh_run "wifi off");
  Mynos.sleep 2.;
  ignore (sh_run "wifi on")

let brcms_each () =
  if (try List.exists (fun p -> p.Mynos.name = "brcmsd") (Mynos.processes ()) with _ -> false) then begin
    let joined () = try fst (Wifi.call (Wifi.connect ()) Wifi.Status) with _ -> false in
    let address () = try addressed (Net.call (Net.connect ()) Net.Config) with _ -> false in
    let kept = ref None in
    List.iter (fun (what, on) ->
        log "brcmsd: %s, the network joined again" what;
        set_brcms on;
        brcms_rejoin ();
        let t0 = Mynos.uptime () in
        if wait_for ("brcmsd: " ^ what ^ ": joined") ~secs:100. joined then begin
          let tj = Mynos.uptime () -. t0 in
          (* (netd drops the address it had at the new link's DHCP:
             a second or two after the join) *)
          Mynos.sleep 3.;
          if wait_for ("brcmsd: " ^ what ^ ": an address") ~secs:30. address then begin
            log "brcmsd: %s: joined in %.0f s, an address in %.0f s" what tj (Mynos.uptime () -. t0);
            speed ~what ~secs:20. ()
          end else log "brcmsd: %s: joined in %.0f s, no address" what tj;
          if !kept = None then kept := Some (what, on)
        end)
      [ "the default", [];
        "brcmsbest (the probe's best experiment kept)", [ "brcmsbest" ];
        "brcmsnotone (any sample play stopped)", [ "brcmsnotone" ];
        "brcmsnocal (no periodic calibration)", [ "brcmsnocal" ];
        "brcmsnoed (Linux's energy threshold, 20 dB lower)", [ "brcmsnoed" ];
        "brcmsslow (every delay 4 times longer)", [ "brcmsslow" ];
        "brcmsepa (the plain ePA path)", [ "brcmsepa" ];
        "brcmsswbt (the older BT combo switch table)", [ "brcmsswbt" ];
        "brcmsant0 (antenna 0)", [ "brcmsant0" ];
        "brcmsant1 (antenna 1)", [ "brcmsant1" ] ];
    (match !kept with
     | Some (what, on) -> log "brcmsd: %s stays for the round" what; set_brcms on
     | None -> log "brcmsd: no variant joined: the default stays"; set_brcms []);
    brcms_rejoin ()
  end

(* the cap (mynos-thk3: 15-17 Mb/s in every mode on the ASUS, legacy and
   HT alike): the round trips to the gateway and to the packages' server;
   where the processors' time went during a fetch (idle, the busiest
   programs); two fetches at once, whose sum says whether one
   connection's window held it (more than one alone) or not (the
   processor, the radio). No address logged *)
(* gpud's engines on a Radeon Palm (mynos-rawl.1, doc/decisions/gpu.md):
   only where gpud runs (a Radeon Palm: elsewhere it ends at once). Each rung
   of gpud's switches in turn, gpud asked to read them again (gpud again:
   all given back, then up with them): the DMA engine, the CP, the 3D
   engine's copies, its converter; each logs its probe, its self-tests
   (a pattern written, copied, read back and compared) and its speed,
   gpud's lines ("gpud: ...") copied into round.txt. Then displayd's use,
   a session each, with the highest rung that came up: its copies into the
   screen (gpuscreen), then the video converted by the GPU too (gpuvideo):
   displayd's frame times with them (the round's own, without, measured
   before), mediad's figures for the whole video; at the end the switches
   taken away and the GPU given back (gpud again: "gpud: given back: yes"
   when its status says every engine off), the session as before. The 3D
   engine's rung 5 tries the 3D state's variants (gpud's lines "3D: rung 5
   [X]": right, or the wrong pixels' count, the texels they hold by
   offset, a map of the first 16 rows; "rung 5's ladder:" the verdict): H
   first (round 30: the CB's linear target with Mesa's
   NON_DISP_TILING_ORDER), then B, I, J; H wrong, A-G and I, J;
   /etc/drivers/gpu3dvariant (A-J) takes one at once *)
let gpud_rungs = [ "the DMA engine unpadded (round 15's way)", [ "gpudma"; "gpunopad" ];
                   "the DMA engine", [ "gpudma" ];
                   "the CP", [ "gpudma"; "gpucp" ];
                   "the 3D engine's copies", [ "gpudma"; "gpucp"; "gpu3d" ];
                   "the converter", [ "gpudma"; "gpucp"; "gpu3d"; "gpuyuv" ] ]
let gpud_switches = [ "gpudma"; "gpunopad"; "gpucp"; "gpu3d"; "gpuyuv"; "gpuscreen"; "gpuvideo" ]
let set_gpud on =
  List.iter (fun s ->
      let f = "/etc/drivers/" ^ s in
      if List.mem s on then Out_channel.with_open_bin f (fun _ -> ())
      else (try Sys.remove f with Sys_error _ -> ())) gpud_switches

(* gpud again, its status and its new lines in the kernel's log *)
let gpud_again what =
  let from = Mynos.log_position () in
  let out = "/tmp/round-gpud.txt" in
  let code = sh_run_for 90. ("gpud again > " ^ out ^ " 2>&1") in
  let said = try String.trim (In_channel.with_open_bin out In_channel.input_all) with _ -> "" in
  (try Sys.remove out with Sys_error _ -> ());
  List.iter (fun l -> log "gpud [%s]: %s" what (String.trim l)) (log_lines_from from "gpud: ");
  log "gpud [%s]: again: %s (%d)" what (String.concat " / " (String.split_on_char '\n' said)) code;
  said

let gpud_round () =
  if not (exists "/sbin/gpud") then log "gpud: not on this system: left out"
  else begin
    let best = ref [] in
    List.iter (fun (what, on) ->
        log "gpud: %s (%s)" what (String.concat ", " on);
        set_gpud on;
        let s = gpud_again what in
        (* (the rung up: its line in gpud's status) *)
        let up =
          if List.mem "gpuyuv" on then contains s "the converter"
          else if List.mem "gpu3d" on then contains s "3D engine: up"
          else if List.mem "gpucp" on then contains s "CP: up"
          else contains s "DMA engine: up" in
        log "gpud: %s: %s" what (if up then "up" else "not up");
        (* (the unpadded rung only tells; displayd's sessions use the padded) *)
        if up && not (List.mem "gpunopad" on) then best := on)
      gpud_rungs;
    let session_with what extra f =
      log "gpud: displayd's %s, a session" what;
      set_gpud (!best @ extra);
      close_viewer ();
      (try Display.call (disp ()) Display.Stop with _ -> ());
      Mynos.sleep 3.;
      ignore (gpud_again what);
      ignore (sh_spawn "gui");
      step ("the session, " ^ what) (fun () -> ignore (session ()); describe what);
      step ("displayd's frame times, " ^ what) (fun () -> display_times ~label:what ());
      f () in
    if !best = [] then log "gpud: no engine up: displayd's use left out"
    else begin
      session_with "gpuscreen" [ "gpuscreen" ] (fun () -> ());
      if List.mem "gpuyuv" !best then
        session_with "gpuvideo" [ "gpuscreen"; "gpuvideo" ] (fun () ->
            step "the whole video, gpuvideo" video_whole)
    end;
    log "gpud: the switches taken away, the GPU given back, the session again";
    set_gpud [];
    close_viewer ();
    (try Display.call (disp ()) Display.Stop with _ -> ());
    Mynos.sleep 3.;
    (* (round 29c's status still said the DMA engine and the CP up here,
       though gpud had brought nothing up: its strings were not reset) *)
    let s = gpud_again "none" in
    log "gpud: given back: %s" (if contains s ": up" then "NO: its status still says an engine up" else "yes, every engine off");
    ignore (sh_spawn "gui");
    step "the session, after gpud" (fun () -> ignore (session ()); describe "after gpud")
  end

(* gpud's engines on an Intel GPU (mynos-rawl.5, gpu.md's "Intel"): the
   TravelMate's Ivy Bridge (legacy rings), the Y11's Gemini Lake
   (execlists). Only where gpud runs on one (its status says "Intel"), apart
   from the Radeon's rungs. Each rung's switches, gpud again, its lines
   into round.txt: the probe (no switch: GMCH_CTRL, the GTT's size, stolen
   memory, the window, the engine as found); the GTT (gpugtt: a page in one
   of the aperture's entries, written through it and read back, both ways);
   the blitter (gpublt: its ring's fence, a 4 KB fill and copy compared, a
   copy between pitches, whether the GT sees the processor's caches, 2 MB
   copied against the processor's memcpy), then its probe: six batches'
   phases (forcewake asked to acked, ELSP, the GT's own stamps of the
   batch's begin and end, what the processor saw when: active, the
   barrier's word, the fence, idle), a line each, and the service path's
   4 KB fills and 2 MB copies. Then a rung for each variant of round 29c's
   ~7 ms a batch on the Y11 (mynos-rawl.5), the same lines under it:
   gpubltspin (waits spun 5 ms before sleeping), gpubltfw (forcewake held
   while the blitter is up), gpubltrc6 (RC6 off), gpubltpg (Gen9's power
   gating off: not applicable on Gen7), and all of them at once. Then, with
   the blitter up,
   displayd's frame times in two sessions, without the GPU and with
   gpuscreen; both with igfxvideo "off" (with Intel's planes ready
   displayd's copy keeps the screen's alpha and the video's key colour,
   which the blitter's copy does not: gpuscreen is used only where
   displayd copies plainly), igfxvideo given back after. At the end the
   switches taken away, gpud again: the GPU as the firmware left it *)
let gpud_intel_switches = [ "gpugtt"; "gpublt"; "gpumfx"; "gpu3d"; "gpuscreen"; "gpubltspin"; "gpubltfw"; "gpubltrc6"; "gpubltpg"; "gpubltslow" ]
let set_gpud_intel ?(ended = false) on =
  List.iter (fun s ->
      let f = "/etc/drivers/" ^ s in
      if List.mem s on then Out_channel.with_open_bin f (fun _ -> ())
      (* (the media and render engines are on by themselves on Ivy Bridge: off in the rungs without it) *)
      else if (s = "gpumfx" || s = "gpu3d") && not ended then Out_channel.with_open_bin f (fun oc -> output_string oc "off")
      else (try Sys.remove f with Sys_error _ -> ())) gpud_intel_switches

let gpud_status () =
  let out = "/tmp/round-gpud-status.txt" in
  ignore (sh_run_for 30. ("gpud status > " ^ out ^ " 2>&1"));
  let s = try In_channel.with_open_bin out In_channel.input_all with _ -> "" in
  (try Sys.remove out with Sys_error _ -> ());
  s

let gpud_intel () = String.starts_with ~prefix:"Intel" (gpud_status ())

let gpud_intel_round () =
  let blt = ref false in
  let gen7 = contains (gpud_status ()) "Gen7" in
  let b = [ "gpugtt"; "gpublt" ] in
  List.iter (fun (what, on, gen9_only) ->
      if gen9_only && gen7 then log "gpud: Intel: %s: not applicable (Gen7)" what
      else begin
        log "gpud: Intel: %s (%s)" what (if on = [] then "no switch" else String.concat ", " on);
        set_gpud_intel on;
        let s = gpud_again ("Intel, " ^ what) in
        let up = if List.mem "gpublt" on then contains s "the blitter: up"
          else if on <> [] then contains s "GTT: up" else true in
        log "gpud: Intel: %s: %s" what (if up then "up" else "not up");
        if up && on = b then blt := true
      end)
    [ "the probe", [], false; "the GTT", [ "gpugtt" ], false; "the blitter", b, false;
      "the blitter, waits spun 5 ms (gpubltspin)", b @ [ "gpubltspin" ], false;
      "the blitter, as before the hold and the clock (gpubltslow)", b @ [ "gpubltslow" ], false;
      "the blitter, forcewake held (gpubltfw)", b @ [ "gpubltfw" ], false;
      "the blitter, RC6 off (gpubltrc6)", b @ [ "gpubltrc6" ], false;
      "the blitter, the power gating off (gpubltpg)", b @ [ "gpubltpg" ], true;
      "the blitter, all the variants", b @ (if gen7 then [ "gpubltspin"; "gpubltfw"; "gpubltrc6" ]
                                             else [ "gpubltspin"; "gpubltfw"; "gpubltrc6"; "gpubltpg" ]), false ];
  (* the media engine (mynos-rawl.6): each clip of /home/user/uvd by it and
     by openh264; the engine's pictures together against FFmpeg's checksum
     (CLIP.sum, uvd-clips.sh's): that one says right or wrong *)
  let media () =
    log "gpud: Intel: the media engine (gpumfx)";
    set_gpud_intel [ "gpumfx" ];
    let s = gpud_again "Intel, the media engine" in
    let dir = "/home/user/uvd/" in
    let tool = dir ^ "mediatool" and o = "/tmp/round-mfx.txt" in
    let read f = try In_channel.with_open_bin f In_channel.input_all with Sys_error _ -> "" in
    if not (contains s "the media engine: up") then log "gpud: Intel: the media engine: not up"
    else if not (exists tool) then log "gpud: Intel: no %s on this stick: the clips left out" tool
    else List.iter (fun c ->
        let clip = dir ^ c ^ ".mp4" in
        if exists clip then begin
          let code = sh_run_for 60. (Printf.sprintf "MEDIATOOL_CHECK=1 %s %s > %s 2>&1" tool clip o) in
          let said = read o and want = String.trim (read (dir ^ c ^ ".sum")) in
          List.iter (fun l -> if contains l "check:" then log "gpud: Intel: %s: %s" c (String.trim l))
            (String.split_on_char '\n' said);
          log "gpud: Intel: the media engine: %s: %s" c
            (if code = -2 then "not done in 60 s, ended"
             else if not (contains said "together: ") then "NOT DECODED by it"
             else if want = "" then "no checksum on this stick"
             else if contains said ("together: " ^ want) then "right (FFmpeg's pictures)"
             else "WRONG (not FFmpeg's pictures)")
        end) [ "high"; "main"; "base"; "cqm" ];
    (try Sys.remove o with Sys_error _ -> ()) in
  step "Intel's media engine" media;
  let session_with what on =
    log "gpud: Intel: displayd %s, a session" what;
    set_gpud_intel on;
    close_viewer ();
    (try Display.call (disp ()) Display.Stop with _ -> ());
    Mynos.sleep 3.;
    ignore (gpud_again what);
    let from = Mynos.log_position () in
    ignore (sh_spawn "gui");
    step ("the session, " ^ what) (fun () -> ignore (session ()); describe what);
    List.iter (fun l -> log "gpud: Intel [%s]: %s" what (String.trim l)) (log_lines_from from "displayd: gpud");
    step ("displayd's frame times, " ^ what) (fun () -> display_times ~label:what ()) in
  if not !blt then log "gpud: Intel: the blitter not up: displayd's use left out"
  else if not (exists "/etc/drivers/displaytimes" || exists "/home/user/displaytimes") then
    log "gpud: Intel: no displaytimes on this stick: the frame times left out"
  else begin
    let vf = "/etc/drivers/igfxvideo" in
    let was = try Some (In_channel.with_open_bin vf In_channel.input_all) with Sys_error _ -> None in
    Out_channel.with_open_bin vf (fun oc -> output_string oc "off\n");
    session_with "without the GPU (igfxvideo off)" [ "gpugtt"; "gpublt" ];
    session_with "gpuscreen (igfxvideo off)" [ "gpugtt"; "gpublt"; "gpuscreen" ];
    (match was with
     | Some t -> Out_channel.with_open_bin vf (fun oc -> output_string oc t)
     | None -> (try Sys.remove vf with Sys_error _ -> ()));
    log "gpud: Intel: igfxvideo given back"
  end;
  log "gpud: Intel: the switches taken away, the GPU given back, the session again";
  set_gpud_intel ~ended:true [];
  close_viewer ();
  (try Display.call (disp ()) Display.Stop with _ -> ());
  Mynos.sleep 3.;
  ignore (gpud_again "Intel, none");
  ignore (sh_spawn "gui");
  step "the session, after gpud (Intel)" (fun () -> ignore (session ()); describe "after gpud")

let kill_tree pid =
  let rec tree p =
    List.iter (fun q -> if q.Mynos.parent = p then tree q.Mynos.p_pid)
      (try Mynos.processes () with _ -> []);
    (try Mynos.kill p with _ -> ())
  in
  tree pid

let cap_rtts what addr =
  let n = 10 in
  let got = ref [] and lost = ref 0 in
  (match Net.connect () with
   | exception _ -> lost := n
   | c ->
     for i = 1 to n do
       (match Net.call c (Net.Ping (addr, 2000)) with
        | ms -> got := ms :: !got
        | exception _ -> incr lost);
       if i < n then Mynos.sleep 0.5
     done);
  match List.sort compare !got with
  | [] -> log "cap: round trips to %s: %d sent, none answered" what n
  | l ->
    let k = List.length l in
    log "cap: round trips to %s: min %d, median %d, max %d ms (%d of %d lost)"
      what (List.hd l) (List.nth l (k / 2)) (List.nth l (k - 1)) !lost n

let cap_fetch what n =
  let files = List.init n (fun i -> Printf.sprintf "/tmp/round-cap%d.bin" i) in
  let t0 = Mynos.uptime () in
  let pids = List.map (fun f ->
      sh_spawn (Printf.sprintf "fetch -o %s %s > %s.txt 2>&1" f speed_url f)) files in
  let alive p = match Mynos.process_info p with Some i -> i.Mynos.alive | None -> false in
  (* each process's ticks when first and last seen; the kernel's (pid 0)
     are the processors' idle time *)
  let seen = Hashtbl.create 32 in
  let sample () =
    List.iter (fun (pid, name) ->
        match Mynos.process_stats pid with
        | s -> (match Hashtbl.find_opt seen pid with
            | Some (nm, a, _, c0, _) -> Hashtbl.replace seen pid (nm, a, s.Mynos.cpu_ticks, c0, s.Mynos.clock_ticks)
            | None -> Hashtbl.replace seen pid (name, s.Mynos.cpu_ticks, s.Mynos.cpu_ticks, s.Mynos.clock_ticks, s.Mynos.clock_ticks))
        | exception _ -> ())
      ((0, "idle") :: List.map (fun p -> p.Mynos.p_pid, p.Mynos.name) (try Mynos.processes () with _ -> [])) in
  sample ();
  let until = t0 +. 90. in
  while List.exists alive pids && Mynos.uptime () < until do Mynos.sleep 0.5; sample () done;
  let dt = Mynos.uptime () -. t0 in
  let late = List.exists alive pids in
  List.iter (fun p -> if alive p then kill_tree p) pids;
  List.iter (fun p -> ignore (try Mynos.wait p with _ -> Mynos.Exited (-1))) pids;
  let sizes = List.map (fun f ->
      let n = try Int64.to_int (In_channel.with_open_bin f In_channel.length) with _ -> 0 in
      (try Sys.remove f with Sys_error _ -> ());
      (try Sys.remove (f ^ ".txt") with Sys_error _ -> ());
      n) files in
  let total = List.fold_left ( + ) 0 sizes in
  log "cap: %s: %s bytes in %.1f s%s: %.1f Mb/s in all" what
    (String.concat " + " (List.map string_of_int sizes)) dt
    (if late then " (not done in 90 s, ended)" else "")
    (float total *. 8. /. dt /. 1e6);
  let clock = match Hashtbl.find_opt seen 0 with Some (_, _, _, c0, c1) -> c1 - c0 | None -> 0 in
  if clock > 0 then begin
    let pct t = 100. *. float t /. float clock in
    let d = Hashtbl.fold (fun pid (name, a, b, _, _) acc ->
        if pid = 0 || b - a <= 0 then acc else (name, b - a) :: acc) seen [] in
    let d = List.sort (fun (_, a) (_, b) -> compare b a) d in
    let idle = match Hashtbl.find_opt seen 0 with Some (_, a, b, _, _) -> b - a | None -> 0 in
    log "cap: %s: %d processors, idle %.0f%% (100%% = one processor), the busiest: %s" what
      (Domain.recommended_domain_count ()) (pct idle)
      (String.concat ", " (List.filteri (fun i _ -> i < 6) d
                           |> List.map (fun (nm, t) -> Printf.sprintf "%s %.0f%%" nm (pct t))))
  end

(* the built-in camera (mynos-3a9g.116.3.1.1): every laptop of the
   rounds has one, four of them on EHCI, whose isochronous transfers are
   new. camwatch shows it through mediad for 30 s (no picture kept);
   uvcd's, mediad's and usbd's new log lines say what came: pictures,
   packets, lost ones, a stream run dry *)
(* the microphone (mynos-y4eq): 3 s recorded through soundd, only their
   level in the log (each second's peak and RMS, each channel): no sound
   kept, none written. A working microphone hears the room (its noise, a
   peak of tens at least); 0 is a path that hears nothing *)
let microphone () =
  match Sound.input () with
  | exception e -> log "microphone: soundd: %s" (Printexc.to_string e)
  | 0, _, _ -> log "microphone: none (soundd has no input)"
  | rate, channels, _ ->
    log "microphone: soundd's input, %d Hz, %d channels" rate channels;
    match Sound.record 44100 with
    | exception Ipc.Remote_error (_, m) -> log "microphone: not recorded: %s" m
    | exception e -> log "microphone: not recorded: %s" (Printexc.to_string e)
    | st ->
      (try
         for second = 1 to 3 do
           let data, lost = Sound.read st 44100 in
           let n = String.length data / 4 in
           let peak = [| 0; 0 |] and sq = [| 0.; 0. |] in
           for i = 0 to n - 1 do
             for c = 0 to 1 do
               let v = String.get_int16_le data (4 * i + 2 * c) in
               if abs v > peak.(c) then peak.(c) <- abs v;
               sq.(c) <- sq.(c) +. float (v * v)
             done
           done;
           let rms c = if n = 0 then 0 else int_of_float (sqrt (sq.(c) /. float n)) in
           log "microphone: second %d: %d frames%s, left peak %d RMS %d, right peak %d RMS %d" second n
             (if lost > 0 then Printf.sprintf " (%d lost)" lost else "") peak.(0) (rms 0) peak.(1) (rms 1)
         done
       with Ipc.Remote_error (_, m) -> log "microphone: the recording ended: %s" m);
      (try Sound.stop st with _ -> ())

let camera () =
  let logs = [ "uvcd"; "mediad"; "usbd" ] in
  let file s = "/var/log/services/" ^ s ^ ".log" in
  let size f = try Int64.to_int (In_channel.with_open_bin f In_channel.length) with _ -> 0 in
  let uvcd = try List.exists (fun p -> p.Mynos.name = "uvcd") (Mynos.processes ()) with _ -> false in
  if not uvcd then log "camera: no uvcd (no USB camera found)"
  else if Sys.word_size <> 64 || not (exists "/home/user/camwatch") then log "camera: no camwatch here: left out"
  else begin
    let before = List.map (fun s -> s, size (file s)) logs in
    log "camera: camwatch 30";
    let pid = Mynos.spawn "/home/user/camwatch" [| "camwatch"; "30" |] in
    let alive p = match Mynos.process_info p with Some i -> i.Mynos.alive | None -> false in
    let until = Mynos.uptime () +. 60. in
    while alive pid && Mynos.uptime () < until do Mynos.sleep 0.5 done;
    if alive pid then (log "camera: camwatch not done in 60 s, ended"; kill_tree pid);
    (match Mynos.wait pid with Mynos.Exited c -> log "camera: camwatch ended (%d)" c | _ -> log "camera: camwatch killed");
    Mynos.sleep 4.;                     (* (mediad closes the camera 2 s after) *)
    List.iter (fun (s, from) ->
        let f = file s in
        let now = size f in
        if now > from then begin
          let text = try In_channel.with_open_bin f (fun ic ->
              In_channel.seek ic (Int64.of_int from); In_channel.input_all ic) with _ -> "" in
          let wanted l = s <> "usbd" || List.exists (contains l)
                           [ "isochronous"; "ran dry"; "FRINDEX"; "bandwidth"; "iTD"; "stream" ] in
          String.split_on_char '\n' text
          |> List.filter (fun l -> String.trim l <> "" && wanted l)
          |> List.filteri (fun i _ -> i < 40)
          |> List.iter (fun l -> log "camera: %s" (String.trim l))
        end) before
  end

let net_cap () =
  match Net.call (Net.connect ()) Net.Config with
  | exception _ -> log "cap: no network: left out"
  | c when not (addressed c) -> log "cap: no network: left out"
  | c ->
    if c.Net.gateway <> "" then cap_rtts "the gateway" c.Net.gateway;
    (match Net.call (Net.connect ()) (Net.Resolve "raw.githubusercontent.com") with
     | a -> cap_rtts "the packages' server" a
     | exception _ -> log "cap: the packages' server: not resolved");
    cap_fetch "one fetch" 1;
    cap_fetch "two fetches at once" 2;
    cap_fetch "one fetch again" 1

(* a way in for the stick master (the owner's wish, round 6): vncd, and
   sshd (package nettools), which lets in the keys of the stick's
   /etc/secrets/ssh/authorized_keys (secretsd shows them to nettools, not
   to the round: none there, sshd says so and does not start); the
   address logged *)
let remote () =
  ignore (sh_spawn "vncd");
  if not (network ()) then log "ssh: no network: no sshd"
  else begin
    if not (exists "/usr/local/bin/sshd") then begin
      log "ssh: pkg install nettools";
      if sh_run_for 180. "pkg install nettools" = -2 then log "ssh: pkg install nettools: not in 3 minutes, ended"
    end;
    if exists "/usr/local/bin/sshd" then begin
      let out = "/tmp/round-sshd.txt" in
      ignore (sh_run_for 20. ("service on sshd > " ^ out ^ " 2>&1; service start sshd >> " ^ out ^ " 2>&1"));
      let said = try String.trim (In_channel.with_open_bin out In_channel.input_all) with _ -> "" in
      (try Sys.remove out with Sys_error _ -> ());
      let addr = try (Net.call (Net.connect ()) Net.Config).Net.address with _ -> "?" in
      log "ssh: service on and start sshd, at %s: %s" addr (String.concat " / " (String.split_on_char '\n' said));
      Mynos.sleep 3.;
      ignore (sh_run_for 20. ("service log sshd > " ^ out ^ " 2>&1"));
      let said = try String.trim (In_channel.with_open_bin out In_channel.input_all) with _ -> "" in
      (try Sys.remove out with Sys_error _ -> ());
      log "ssh: sshd's log: %s" (String.concat " / " (String.split_on_char '\n' said))
    end else log "ssh: no sshd (nettools not installed)"
  end

(* the disks as the imager sees them (mynos-85gq, round 27): imager
   devices, which writes only a probe file on the system's own FAT (the
   stick) and reads the other disks' first sectors; nothing more is asked
   of it here: a write's check (sector 0 written back as it is) would reach
   a disk ata drives in IDE mode, unlocked (mynos-gqdz) *)
let disks () =
  let f = "/tmp/round-devices.txt" in
  let c = sh_run_for 120. ("imager devices > " ^ f ^ " 2>&1") in
  (try In_channel.with_open_bin f In_channel.input_all with _ -> "")
  |> String.split_on_char '\n'
  |> List.iter (fun l -> if String.trim l <> "" then log "imager: %s" l);
  log "imager devices: %s" (if c = 0 then "done" else Printf.sprintf "exit %d" c)

(* ---- MyNOS installed on this machine's own disk (mynos-85gq) ----

   Only where the stick says so: /etc/drivers/roundinstall, its first line
   this machine's name (hwinfo's folder for it in /var/hwinfo), and ahci0's
   serial in /etc/drivers/ahciwrite (ahcid writes no other disk). At the
   round's end, imager --yes PROFILE ahci0 --from self: this stick's MyNOS
   on the SATA disk, as a UEFI PC starts it, with the round's program,
   switches (roundauto, displaytimes, igfxwindows...), services (sshd) and
   ssh keys kept
   (the profile's keep), roundinstall not: started alone, the disk does the
   round and turns itself off. Not again while the disk holds this build.
   At the round's start, the disk's /var/hwinfo (read only, /mnt/ahci0:
   fatfs mounts a SATA disk holding MyNOS so) into this stick's
   /var/hwinfo/MACHINE/fromdisk. "round disk" runs these two steps alone
   (tests/imager/install.sh) *)

let first_line f =
  try String.trim (List.hd (String.split_on_char '\n' (In_channel.with_open_bin f In_channel.input_all)))
  with _ -> ""

let index_of text key =
  let n = String.length key in
  let rec at i = if i + n > String.length text then None else if String.sub text i n = key then Some i else at (i + 1) in
  at 0

(* hwinfo's name for this machine: its log says the folder it writes *)
let machine_name () =
  let out = "/tmp/round-hwinfo.txt" and key = "hwinfo: writing /var/hwinfo/" in
  let rec look n =
    ignore (sh_run_for 20. ("service log hwinfo > " ^ out ^ " 2>&1"));
    let text = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
    (try Sys.remove out with Sys_error _ -> ());
    match index_of text key with
    | Some i ->
      let j = i + String.length key in
      let e = ref j in
      while !e < String.length text && not (List.mem text.[!e] [ '\n'; '\r'; ' '; '/' ]) do incr e done;
      if !e > j then Some (String.sub text j (!e - j)) else None
    | None -> if n > 0 then (Mynos.sleep 5.; look (n - 1)) else None in
  look 6

(* ahci0's serial, as ahcid describes the disk *)
let ahci_serial () =
  match Ipc.describe "ahci0" with
  | d ->
    (match index_of d.Ipc.summary ", serial " with
     | Some i ->
       let j = i + 9 in
       let e = try String.index_from d.Ipc.summary j ';' with Not_found -> String.length d.Ipc.summary in
       let v = String.trim (String.sub d.Ipc.summary j (e - j)) in
       if v = "" || v = "(none)" then None else Some v
     | None -> None)
  | exception _ -> None

let roundinstall = "/etc/drivers/roundinstall"

let rec copy_tree src dst =
  if Sys.is_directory src then begin
    (try Sys.mkdir dst 0o755 with Sys_error _ -> ());
    Array.fold_left (fun n f -> n + copy_tree (Filename.concat src f) (Filename.concat dst f)) 0 (Sys.readdir src)
  end else begin
    let text = In_channel.with_open_bin src In_channel.input_all in
    Out_channel.with_open_bin dst (fun oc -> output_string oc text);
    1
  end

let rec remove_tree p =
  if Sys.file_exists p then
    if Sys.is_directory p then (Array.iter (fun f -> remove_tree (Filename.concat p f)) (Sys.readdir p); Sys.rmdir p)
    else Sys.remove p

let disk_hwinfo () =
  if exists roundinstall then begin
    let from = "/mnt/ahci0/var/hwinfo" in
    (* (the system mounts the disk a few seconds after it is there) *)
    let rec wait n = exists from || (n > 0 && (Mynos.sleep 2.; wait (n - 1))) in
    if not (wait 10) then log "fromdisk: no /mnt/ahci0/var/hwinfo (no MyNOS installed on ahci0): nothing copied"
    else match machine_name () with
      | None -> log "fromdisk: this machine's name not known (hwinfo's log): nothing copied"
      | Some me ->
        let dest = Printf.sprintf "/var/hwinfo/%s/fromdisk" me in
        (try
           remove_tree dest;
           let n = copy_tree from dest in
           log "fromdisk: ahci0's /var/hwinfo, %d files, into %s" n dest
         with e -> log "fromdisk: %s" (Printexc.to_string e))
  end

(* the disk holds the stick's build: its kernel and RAM disk the same *)
let same_build () =
  List.for_all (fun f ->
      try Digest.file ("/mnt/ahci0/boot/mynos/" ^ f) = Digest.file ("/mnt/disk0/boot/mynos/" ^ f) with _ -> false)
    [ "kernel.elf"; "ramdisk.dsk" ]

let disk_install () =
  if exists roundinstall then begin
    let want = first_line roundinstall in
    let lines f = try List.map String.trim (String.split_on_char '\n' (In_channel.with_open_bin f In_channel.input_all))
      with Sys_error _ -> [] in
    match machine_name (), ahci_serial () with
    | None, _ -> log "install: this machine's name not known (hwinfo's log): not installed"
    | Some me, _ when me <> want -> log "install: roundinstall names %s, this is %s: not installed" want me
    | _, None -> log "install: no SATA disk with a serial (ahci0): not installed"
    | _, Some serial when not (List.mem serial (lines "/etc/drivers/ahciwrite")) ->
      log "install: ahci0's serial is not in /etc/drivers/ahciwrite: not installed"
    | Some me, Some _ when same_build () -> log "install: ahci0 holds this build already (%s): not installed again" me
    | Some me, Some _ ->
      let prof = "/tmp/round-install.profile" and out = "/tmp/round-install.txt" in
      let switches = List.filter exists
          ([ "/etc/drivers/displaytimes"; "/etc/drivers/igfxwindows"; "/home/user/displaytimes" ]
           @ (try List.filter_map (fun f -> if String.starts_with ~prefix:"round" f then Some ("/home/user/" ^ f) else None)
                    (Array.to_list (Sys.readdir "/home/user")) with Sys_error _ -> [])) in
      let keep = List.filter exists [ "/etc/autostart"; "/etc/services"; "/home/user/viewer"; "/home/user/long2.html";
                                      "/home/user/camwatch" ]
                 @ switches @ [ "/etc/secrets/ssh" ]
                 (* (the stick's Wi-Fi settings on the disk only with
                    /etc/drivers/roundwifi: the owner's word, the
                    passphrase then on that machine's disk) *)
                 (* (named without looking: secretsd shows wifi.env to
                    no round, the imager takes it from the disk's copy,
                    and says if it is not there: the TravelMate's
                    install, 12-30, went without it) *)
                 @ (if exists "/etc/drivers/roundwifi" then [ "/etc/secrets/wifi.env" ] else []) in
      (* (the first user named, as on the round's stick: nothing asked at
         the disk's first start) *)
      let first = "/tmp/round-firstuser" in
      Out_channel.with_open_bin first (fun oc -> output_string oc "user\n");
      (* (the disk's round once: its first start from the disk runs the
         round and turns off; at that round's end roundonce takes the
         round away, and the disk is an ordinary MyNOS from then on: the
         TravelMate, 12-29, ran the round at every start and fought the
         owner's own use of it) *)
      let once = "/tmp/round-once" in
      Out_channel.with_open_bin once (fun oc -> output_string oc "the disk's round runs once (hwround)\n");
      Out_channel.with_open_bin prof (fun oc ->
          output_string oc "machine pc\n";
          output_string oc ("file " ^ first ^ " /etc/firstuser\n");
          output_string oc ("file " ^ once ^ " /home/user/roundonce\n");
          List.iter (fun k -> output_string oc ("keep " ^ k ^ "\n")) keep);
      log "install: %s, ahci0: imager --yes, --from self, keeping %s" me (String.concat " " keep);
      let t0 = Mynos.uptime () in
      let c = sh_run_for 3600. ("imager --yes " ^ prof ^ " ahci0 --from self > " ^ out ^ " 2>&1") in
      List.iter (fun l -> if String.trim l <> "" then log "install: %s" l) (lines out);
      List.iter (fun f -> try Sys.remove f with Sys_error _ -> ()) [ out; prof; first; once ];
      log "install: %s in %.0f s (code %d)" (if c = 0 then "done" else "FAILED") (Mynos.uptime () -. t0) c
  end

let () =
  if Array.length Sys.argv > 1 && Sys.argv.(1) = "disk" then begin
    log "the disk's steps alone (hwround disk)";
    disk_hwinfo ();
    disk_install ();
    exit 0
  end

(* the Radeon Palm's video decoder (mynos-rawl.2): gpud's UVD module,
   decoding H.264 for mediad through decode/1, up with /etc/drivers/uvd.
   Only where gpud runs (a Palm: the Samsung 305U, the ASUS X501U), after
   gpud's own step. For each variant (the firmware's clocks; the dividers
   of /etc/drivers/uvdclk if the stick brought one, ROUND_UVDCLK): the
   switches set, gpud again (the module's probe, its firmware, clocks,
   VCPU, ring and message test: gpud's lines "gpud: uvd: ..."); each clip
   of /home/user/uvd decoded by the UVD and by openh264, each picture
   compared, each one's time a picture (mediatool's MEDIATOOL_CHECK).
   Once, with the first variant up: play.mp4 in Orpheus through mediad and
   the UVD, mediad's figures and displayd's frame times (with
   displaytimes). At the end the switches taken away and gpud again: the
   UVD as the firmware left it. Its own lines "uvd: ..." *)
let uvd () =
  let out = "/tmp/round-uvd.txt" in
  let run ?(secs = 30.) what line =
    let code = sh_run_for secs (line ^ " > " ^ out ^ " 2>&1") in
    let said = try In_channel.with_open_bin out In_channel.input_all with _ -> "" in
    List.iter (fun l -> if String.trim l <> "" then log "uvd: %s%s" what (String.trim l))
      (String.split_on_char '\n' said);
    (try Sys.remove out with Sys_error _ -> ());
    if code = -2 then log "uvd: %snot done in %.0f s, ended" what secs;
    code in
  let clips = [ "high"; "main"; "base"; "cqm" ] in
  let clip c = "/home/user/uvd/" ^ c ^ ".mp4" in
  let mediatool = if Sys.word_size = 64 then "/home/user/uvd/mediatool" else "/home/user/uvd/mediatool-i386" in
  let sw n = "/etc/drivers/" ^ n in
  let clk = try Some (In_channel.with_open_bin (sw "uvdclk") In_channel.input_all) with Sys_error _ -> None in
  let set n v = match v with
    | None -> (try Sys.remove (sw n) with Sys_error _ -> ())
    | Some text -> Out_channel.with_open_bin (sw n) (fun oc -> output_string oc text) in
  let variants =
    [ ("the firmware's clocks", None) ]
    @ (match clk with Some t -> [ ("uvdclk " ^ String.trim t, clk) ] | None -> []) in
  let played = ref false in
  List.iter (fun (name, c) ->
      set "uvd" (Some "");
      set "uvdclk" c;
      let from = Mynos.log_position () in
      ignore (gpud_again ("uvd, " ^ name));
      let up = List.exists (fun l -> contains l "module uvd: up") (log_lines_from from "module uvd") in
      if not up then log "uvd: [%s] the module not up: its steps in gpud.txt" name
      else begin
        if exists mediatool then
          List.iter (fun c ->
              if exists (clip c) then
                ignore (run (c ^ ": ") ~secs:120. ("MEDIATOOL_CHECK=1 " ^ mediatool ^ " " ^ clip c)))
            clips
        else log "uvd: no %s on the stick: no comparison with openh264" mediatool;
        let o = "/home/user/orpheus.byte" and v = clip "play" in
        if not !played && exists o && exists v then begin
          played := true;
          log "uvd: [%s] play.mp4 in Orpheus, through mediad and the UVD" name;
          let from = Mynos.log_position () in
          let p = Mynos.spawn "ocamlrun" [| "ocamlrun"; o; v |] in
          let t0 = Mynos.uptime () in
          let ended () = List.exists (fun l -> contains l "(ended)") (log_lines_from from "pictures shown") in
          while not (ended ()) && Mynos.uptime () -. t0 < 45. do Mynos.sleep 1. done;
          (try Mynos.kill p with _ -> ());
          ignore (Mynos.wait p);
          Mynos.sleep 2.;
          List.iter (fun l -> log "uvd: play: %s" (String.trim l))
            (List.filter (fun l -> contains l "mediad: " || contains l "decode/1 (" || contains l "uvd: session"
                                   || contains l "displayd: times")
               (log_lines_from from ""))
        end
      end) variants;
  set "uvd" None;
  set "uvdclk" clk;
  ignore (gpud_again "uvd, taken away")

let () =
  log "started (hwround, mynos-eblt)";
  (try Sys.mkdir "/etc/drivers" 0o755 with Sys_error _ -> ());       (* (the switches' place) *)
  step "the memory types" memory_lines;
  step "the disk's hwinfo" disk_hwinfo;
  step "viewer.byte" viewer_test;
  step "the disks (imager devices)" disks;
  (* (ahcid's start-up line has the serial, but log.txt keeps its last
     64 KB only: round 27b lost it on the TravelMate) *)
  step "ahci0's serial" (fun () -> match ahci_serial () with
      | Some v -> log "ahci0: serial %s (for /etc/drivers/ahciwrite)" v | None -> ());
  (* hwsupport's report (mynos-ypwd): what of this machine MyNOS drives,
     beside hwinfo's files; its summary line in the round's log *)
  step "hwsupport" (fun () ->
      let out = match machine_name () with
        | Some me -> Printf.sprintf "/var/hwinfo/%s/hwsupport.txt" me | None -> "/tmp/round-hwsupport.txt" in
      ignore (sh_run_for 60. ("hwsupport --all > " ^ out ^ " 2>&1"));
      log "hwsupport: %s (all of it in %s)" (first_line out) out);
  (* then gui's session, Ariadne installed while it opens *)
  ignore (sh_spawn "gui");
  step "athd: athlegacy" athd_legacy;
  step "brcmsd: each variant" brcms_each;
  install_ariadne ();
  step "remote access" remote;
  step "the network's speed" (fun () -> speed (); speed ());
  step "athd: each refinement" athd_each;
  step "rt2860d: HT" rt2860_each;
  step "the network's cap" net_cap;
  step "the camera" camera;
  step "the first session" (fun () -> stage "first session");
  step "the video" video;
  step "the whole video" video_whole;
  step "displayd's frame times" (fun () -> display_times ());
  step "displayd's memory bench" (fun () ->
      List.iter (fun l -> log "memory: %s" (String.trim l)) (log_lines_from 0 "displayd: memory:"));
  (* the media session's: displayd's frame times again in a second
     session with a switch file (read at a session's start), then a
     session without it: /etc/drivers/dmaback (displayd's back buffer in
     DMA memory: the ASUS's drag 5x faster with it, round 15); the
     Radeon's engines are gpud's step's (mynos-rawl.1: round 15's DMA
     engine, which never fetched, is its first rung) *)
  let again_with sw =
    log "%s: on, a second session" sw;
    Out_channel.with_open_bin ("/etc/drivers/" ^ sw) (fun _ -> ());
    close_viewer ();
    (try Display.call (disp ()) Display.Stop with _ -> ());
    Mynos.sleep 3.;
    ignore (sh_spawn "gui");
    step ("the session, " ^ sw) (fun () -> ignore (session ()); describe sw);
    step ("displayd's frame times, " ^ sw) (fun () -> display_times ~label:sw ());
    (try Sys.remove ("/etc/drivers/" ^ sw) with Sys_error _ -> ());
    log "%s: taken away, the session again" sw;
    close_viewer ();
    (try Display.call (disp ()) Display.Stop with _ -> ());
    Mynos.sleep 3.;
    ignore (sh_spawn "gui");
    step ("the session, after " ^ sw) (fun () -> ignore (session ()); describe ("after " ^ sw)) in
  let radeon = try let _, can, _ = Display.backend ~display:(disp ()) () in
      List.exists (fun c -> contains c "mynos-6hp8") can with _ -> false in
  if (exists "/etc/drivers/displaytimes" || exists "/home/user/displaytimes") then begin
    (* (the back buffer's memory: noise, the QEMU checks of 2026-12-23;
       only with /home/user/roundbacks) *)
    if exists "/home/user/roundbacks" then again_with "dmaback"
  end;
  (* (the Radeon's DMA engine is gpud's now, its step this one, where gpud
     runs: it ends at once without a GPU it drives; mynos-rawl.1) *)
  let gpud_here = try List.exists (fun p -> p.Mynos.name = "gpud") (Mynos.processes ()) with _ -> false in
  let intel = gpud_here && gpud_intel () in
  if intel then step "gpud's engines (Intel)" gpud_intel_round
  else if gpud_here then step "gpud's engines" gpud_round
  else if radeon then log "gpud: not running on this Radeon: its step left out";
  if gpud_here && not intel then step "the UVD" uvd;
  step "the dark" (fun () -> dark (); describe "after the dark");
  let gemini = try let name, _, _ = Display.backend ~display:(disp ()) () in contains name "Gemini"
    with _ -> false in
  if gemini then begin
    log "igfxflip: on, a second session";
    Out_channel.with_open_bin "/etc/drivers/igfxflip" (fun oc -> output_string oc "\n");
    close_viewer ();
    (try Display.call (disp ()) Display.Stop with _ -> ());
    Mynos.sleep 3.;
    ignore (sh_spawn "gui");
    step "the second session" (fun () -> stage "second session, igfxflip");
    step "the dark, igfxflip" (fun () -> dark (); describe "igfxflip, after the dark");
    (try Sys.remove "/etc/drivers/igfxflip" with Sys_error _ -> ());
    log "igfxflip: taken away (the next boot without it)"
  end;
  close_viewer ();                  (* (the top bar no more REMOTE) *)
  step "the microphone" microphone;
  (* soundd's log: its codec's widgets at start (the microphones' paths
     among them, mynos-y4eq), what it played, what it heard *)
  step "soundd's log" (fun () ->
      match machine_name () with
      | None -> log "soundd's log: this machine's name not known"
      | Some me ->
        let dst = Printf.sprintf "/var/hwinfo/%s/soundd.txt" me in
        match In_channel.with_open_bin "/var/log/services/soundd.log" In_channel.input_all with
        | exception Sys_error _ -> log "soundd's log: none"
        | t -> Out_channel.with_open_bin dst (fun oc -> output_string oc t);
          log "soundd's log: %d bytes in %s" (String.length t) dst);
  step "MyNOS onto the disk" disk_install;
  let auto = exists "/home/user/roundauto" in
  if exists "/home/user/roundonce" then begin
    (* (a disk the imager installed: its one round done, the round taken
       away; the shutdown below still this once) *)
    List.iter (fun f -> try Sys.remove f with Sys_error _ -> ())
      [ "/etc/autostart"; "/home/user/roundauto"; "/etc/drivers/displaytimes"; "/home/user/displaytimes";
        (* (the sprite's windows too: the round's to try, not the
           owner's to use; their junk, mynos-cv6w) *)
        "/etc/drivers/igfxwindows"; "/home/user/roundonce" ];
    log "roundonce: the round taken away from this disk (autostart, roundauto): the next start is an ordinary one"
  end;
  if auto then begin
    (* the owner's (2026-12-22): a round with nothing to answer, which
       turns the machine off by itself, as the menu's Shut down would *)
    log "done: no questions (roundauto): the machine turned off by the round in 15 s";
    Mynos.sleep 15.;                (* (hwinfo writes log.txt and round.txt every 10 s) *)
    ignore (sh_run "shutdown");
    Mynos.sleep 30.;
    log "roundauto: shutdown came back: still on after 30 s"
  end else begin
    log "done: the question, then the power button";
    step "the question" done_window
  end
