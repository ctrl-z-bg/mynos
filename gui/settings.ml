(* Settings (mynos-scmz.2; doc/decisions/gui.md, "Settings"): what was
   typed in a terminal or put in ~ by hand, set in a window.

   - Display: the screen's size, changed at once (display/1's set_size:
     the windows kept) and kept for the next sessions
     (~/.display, as gui WxH); the mode the screen is driven at
     and its own (its EDID's), and where they differ on a Pi, its own
     written into the card's config.txt for the next start (displayinfo
     mode).
   - Workspaces: how many (display/1's set_workspaces, at once), kept
     for the next sessions (~/.workspaces; gui applies it).
   - Text and controls: every Gui window's scale (~/.gui-scale:
     Guiscale), automatic from the screen's density or chosen.
   - Terminal: its text's size (~/.terminal: Termfont), automatic from
     the screen's density or chosen; the terminals follow at their focus.
   - Screensaver: when the Labyrinth starts and when the screen goes dark
     (~/.screensaver, as screensaver X Y), or off.
   - The display's backend: its switch files in ~, each with
     what it does, at the next session's start.
   - The others: the time zone (in the title), Wi-Fi, Services and Hardware
     (this machine's devices and their drivers; in the title too), their
     windows; the sound, in the top bar. *)

let display_file = Users.home () ^ "/.display"
let saver_file = Users.home () ^ "/.screensaver"
let desks_file = Users.home () ^ "/.workspaces"

type st = {
  mutable sizes : (int * int) list;
  mutable size : int * int;
  mutable out : Display.output option;
  mutable saver : (float * float) option;           (* None: off *)
  mutable desks : int * int;                         (* the current workspace, how many *)
  mutable term : Termfont.t;                         (* the Terminal's font size *)
  mutable scale : Guiscale.t;                        (* the windows' text and controls *)
  mutable scale_auto : int * float option;
  mutable auto : int * float option;                 (* the size from the screen, its density *)
  mutable message : string;
  mutable looked : float;                            (* when the display was last asked *)
}

let reason = function
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error _ -> "the display service does not answer"
  | e -> Printexc.to_string e

let exists f = Sys.file_exists f

(* the screensaver's times, as screensaver.ml reads them (10 and 20
   minutes when nothing is set) *)
let saver_read () =
  match In_channel.with_open_bin saver_file In_channel.input_all with
  | exception Sys_error _ -> Some (10., 20.)
  | s when String.trim s = "off" -> None
  | s -> (match Scanf.sscanf_opt (String.trim s) "%f %f%!" (fun x y -> (x, y)) with
      | Some (x, y) when x >= 0.05 && y > x -> Some (x, y)
      | _ -> Some (10., 20.))

let saver_write v =
  try Save.file saver_file (fun oc ->
      match v with
      | None -> output_string oc "off\n"
      | Some (x, y) -> Printf.fprintf oc "%g %g\n" x y)
  with Sys_error _ -> ()

(* the display's backend switches: the file, what it does. The machine's:
   in /etc/drivers, an administrator's to change (mynos_switch, libmynos:
   a disk from before may have them in the first user's home) *)
let place = "/etc/drivers"
let old_place = "/home/user"
let may_change = lazy (not (Users.there ()) || Identity.admin (Identity.of_pid 0))
let switches = [
  "nowinplanes", "Windows composed by displayd, not shown by the display controller itself (a Pi's)";
  "hvs5noscale", "A Pi 4's controller does not scale windows and layers: displayd does";
  "igfxwindows", "Intel: the focused window on the display engine's spare planes";
  "igfxflip", "Intel: the screen in two buffers, flipped at each frame (no tearing)";
]

let look d st =
  st.sizes <- (try Display.call d Display.Sizes with _ -> []);
  st.size <- (try Display.screen_size d with _ -> (0, 0));
  st.out <- (try Some (Display.output ~display:d ()) with _ -> None);
  st.desks <- (try Display.workspaces ~display:d () with _ -> (0, 0));
  st.term <- Termfont.read ();
  st.scale <- Guiscale.read ();
  st.scale_auto <- Guiscale.auto ~display:d ();
  st.auto <- Termfont.auto ~display:d ();
  st.looked <- Mynos.time ()

let size_text (w, h) = Printf.sprintf "%dx%d" w h

let () =
  let d = Display.connect () in
  let st = { sizes = []; size = (0, 0); out = None; saver = saver_read (); desks = (0, 0);
             term = Termfont.Auto; auto = (Uifont.default_size, None);
             scale = Guiscale.Auto; scale_auto = (100, None); message = ""; looked = 0. } in
  look d st;
  Gui.run ~title:"Settings" ~tick:2.0 ~resizable:(560, 520) 640 720 () (fun ui () ->
      if Mynos.time () -. st.looked > 2. then look d st;
      let g = ui.Gui.g in
      let w = Gui.width ui in
      Gfx.fill g 0 0 w 34 0x1B3A57;
      Gui.label ~colour:0xFFFFFF ~bold:true ui 12 9 "Settings";
      (* (in sight at once; "Elsewhere" has it too, with the others) *)
      if Gui.button ~h:24 ui (w - 300) 5 120 "Time zone..." then Gui.spawn "/bin/timezone.byte";
      if Gui.button ~h:24 ui (w - 172) 5 160 "This machine..." then Gui.spawn "/bin/hardware.byte";
      let y = ref 46 in
      let section title =
        Gui.label ~bold:true ui 12 !y title;
        y := !y + 22 in
      (* the display *)
      section "Display";
      let own, driven, name, hz = match st.out with
        | Some o -> o.Display.own, o.Display.driven, o.Display.name, o.Display.hz
        | None -> None, None, "", 0 in
      Gui.label ui 16 !y (Printf.sprintf "The screen: %s%s" (size_text st.size)
                            (match driven with
                             | Some s when s <> st.size -> Printf.sprintf " (the output driven at %s)" (size_text s)
                             | _ -> ""));
      y := !y + 18;
      (match own with
       | Some o ->
         Gui.label ~colour:Gui.muted ui 16 !y
           (Printf.sprintf "Its own mode: %s at %d Hz%s" (size_text o) hz (if name = "" then "" else " (" ^ name ^ ")"));
         y := !y + 18;
         (match driven with
          | Some dr when dr <> o && (exists "/mnt/disk0/config.txt" || exists "/boot/config.txt") ->
            if Gui.button ~h:24 ui 16 !y 300 "Use its own mode from the next start" then begin
              Gui.spawn ~args:[ "mode" ] "/bin/displayinfo.byte";
              st.message <- "Its own mode written into config.txt (the old one kept as config.prev): restart MyNOS to use it"
            end;
            y := !y + 30
          | _ -> ())
       | None -> ());
      Gui.label ~colour:Gui.muted ui 16 !y "Its size (at once, kept for the next sessions):";
      y := !y + 20;
      (* the sizes, three a row; the screen's own first if the display lists it *)
      let sizes = match own with
        | Some o when List.mem o st.sizes -> o :: List.filter (( <> ) o) st.sizes
        | _ -> st.sizes in
      List.iteri (fun i s ->
          let cx = 16 + (i mod 3) * 190 and cy = !y + (i / 3) * 26 in
          let label = size_text s ^ (if Some s = own then "  (its own)" else "") in
          if Gui.list_item ui cx cy 180 ~selected:(s = st.size) label && s <> st.size then begin
            match Display.set_size ~display:d (fst s) (snd s) with
            | () ->
              (try Save.file display_file (fun oc -> Printf.fprintf oc "%s\n" (size_text s))
               with Sys_error _ -> ());
              st.message <- Printf.sprintf "The screen is %s now, and will be at the next sessions" (size_text s);
              look d st
            | exception e -> st.message <- reason e
          end) sizes;
      y := !y + ((List.length sizes + 2) / 3) * 26 + 12;
      (* the screensaver *)
      (match st.desks with
       | (_, 0) -> ()
       | (c, n) ->
         section "Workspaces";
         Gui.label ui 16 !y (Printf.sprintf "%d (now the %d%s): Ctrl+Alt+Left, Right; with Shift, the window along" n (c + 1)
                               (match c + 1 with 1 -> "st" | 2 -> "nd" | 3 -> "rd" | _ -> "th"));
         let set n' =
           (match Display.set_workspaces ~display:d n' with
            | () -> (try Save.file desks_file (fun oc -> Printf.fprintf oc "%d\n" n') with Sys_error _ -> ());
              st.message <- ""
            | exception e -> st.message <- "Workspaces: " ^ reason e);
           look d st in
         y := !y + 26;
         if Gui.button ~h:22 ui 16 (!y - 3) 30 "-" && n > 1 then set (n - 1);
         if Gui.button ~h:22 ui 50 (!y - 3) 30 "+" && n < 8 then set (n + 1);
         Gui.label ~colour:Gui.muted ui 92 !y "from 1 to 8, kept for the next sessions";
         y := !y + 34);
      (* the windows' text and controls (mynos-69ff) *)
      section "Text and controls";
      let sauto, sdpi = st.scale_auto in
      let snow = match st.scale with Guiscale.Auto -> sauto | Guiscale.Percent p -> p in
      Gui.label ui 16 !y
        (match st.scale, sdpi with
         | Guiscale.Auto, Some dpi -> Printf.sprintf "Their size: %d%%, from the screen (%.0f pixels an inch)" sauto dpi
         | Guiscale.Auto, None -> Printf.sprintf "Their size: %d%% (the screen's size is not known)" sauto
         | Guiscale.Percent p, _ -> Printf.sprintf "Their size: %d%% (from the screen: %d%%)" p sauto);
      let set v = st.scale <- v; Guiscale.write v; Gui.follow_scale (); st.message <- "" in
      y := !y + 26;
      if Gui.button ~h:22 ui 16 (!y - 3) 30 "-" then set (Guiscale.Percent (Guiscale.smaller snow));
      if Gui.button ~h:22 ui 50 (!y - 3) 30 "+" then set (Guiscale.Percent (Guiscale.larger snow));
      if Gui.button ~h:22 ui 92 (!y - 3) 100 "Automatic" then set Guiscale.Auto;
      Gui.label ~colour:Gui.muted ui 204 !y "every window, as it gets the focus";
      y := !y + 34;
      (* the Terminal's font size (mynos-qmih) *)
      section "Terminal";
      let auto_n, dpi = st.auto in
      let now = match st.term with Termfont.Auto -> auto_n | Termfont.Size n -> n in
      Gui.label ui 16 !y
        (match st.term, dpi with
         | Termfont.Auto, Some dpi ->
           Printf.sprintf "Its text's size: %d, from the screen (%.0f pixels an inch)" auto_n dpi
         | Termfont.Auto, None -> Printf.sprintf "Its text's size: %d (the screen's size is not known)" auto_n
         | Termfont.Size n, _ -> Printf.sprintf "Its text's size: %d (from the screen: %d)" n auto_n);
      let set v = st.term <- v; Termfont.write v; st.message <- "" in
      y := !y + 26;
      if Gui.button ~h:22 ui 16 (!y - 3) 30 "-" then set (Termfont.Size (Termfont.smaller now));
      if Gui.button ~h:22 ui 50 (!y - 3) 30 "+" then set (Termfont.Size (Termfont.larger now));
      if Gui.button ~h:22 ui 92 (!y - 3) 100 "Automatic" then set Termfont.Auto;
      Gui.label ~colour:Gui.muted ui 204 !y "in a terminal: Ctrl+= Ctrl+- Ctrl+0";
      y := !y + 34;
      section "Screensaver";
      (match st.saver with
       | None ->
         Gui.label ui 16 !y "Off";
         if Gui.button ~h:24 ui 120 (!y - 4) 100 "Turn on" then begin
           st.saver <- Some (10., 20.); saver_write st.saver
         end
       | Some (a, b) ->
         let step v by = max 1. (v +. by) in
         Gui.label ui 16 !y (Printf.sprintf "The Labyrinth after %g minutes" a);
         if Gui.button ~h:22 ui 300 (!y - 3) 30 "-" then begin
           let a' = step a (-1.) in if a' < b then (st.saver <- Some (a', b); saver_write st.saver) end;
         if Gui.button ~h:22 ui 334 (!y - 3) 30 "+" then begin
           let a' = step a 1. in if a' < b then (st.saver <- Some (a', b); saver_write st.saver) end;
         y := !y + 26;
         Gui.label ui 16 !y (Printf.sprintf "The screen dark after %g minutes" b);
         if Gui.button ~h:22 ui 300 (!y - 3) 30 "-" then begin
           let b' = step b (-1.) in if b' > a then (st.saver <- Some (a, b'); saver_write st.saver) end;
         if Gui.button ~h:22 ui 334 (!y - 3) 30 "+" then begin
           st.saver <- Some (a, step b 1.); saver_write st.saver end;
         if Gui.button ~h:22 ui 380 (!y - 3) 100 "Turn off" then begin
           st.saver <- None; saver_write None end);
      y := !y + 34;
      (* the backend's switches *)
      section "The display's backend (from the next session)";
      List.iter (fun (f, what) ->
          let path = Filename.concat place f and before = Filename.concat old_place f in
          let on = exists path || exists before in
          if Gui.button ~h:22 ui 16 (!y - 3) 50 (if on then "On" else "Off") then
            st.message <-
              (if not (Lazy.force may_change) then f ^ ": an administrator's to change, it is the machine's"
               else match
                   if on then List.iter (fun p -> if exists p then Sys.remove p) [ path; before ]
                   else begin
                     if not (exists place) then Sys.mkdir place 0o755;
                     Save.with_open_bin path (fun _ -> ())
                   end
                 with
                 | () -> Printf.sprintf "%s %s: at the next session's start" f (if on then "off" else "on")
                 | exception Sys_error m -> m);
          let used = Gui.paragraph ~colour:(if on then Gui.foreground else Gui.muted) ui 74 !y (w - 90) (f ^ ": " ^ what) in
          y := !y + max 26 (used + 8)) switches;
      y := !y + 8;
      (* the others *)
      section "Elsewhere";
      if Gui.button ~h:24 ui 16 !y 110 "Wi-Fi" then Gui.spawn "/bin/wifi_window.byte";
      if Gui.button ~h:24 ui 134 !y 110 "Services" then Gui.spawn "/bin/services.byte";
      if Gui.button ~h:24 ui 252 !y 110 "Hardware" then Gui.spawn "/bin/hardware.byte";
      Gui.label ~colour:Gui.muted ui 374 (!y + 4) "The sound: in the top bar";
      y := !y + 36;
      if st.message <> "" then ignore (Gui.paragraph ~colour:Gui.accent ui 12 !y (w - 24) st.message);
      ())
