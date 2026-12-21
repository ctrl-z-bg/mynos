(* gui: the graphical session (doc/decisions/gui.md).

     gui           start it, with a welcome window; back to the text
                   console when it ends (the MyNOS menu's Exit); at the
                   size chosen last (/home/user/.display), or the
                   screen's own (1024x768 where it is not known); a size
                   chosen larger than the screen gives way to the
                   screen's (mynos-1fj6)
     gui WxH       start it with the screen at this size (1280x800,
                   1920x1080...), and keep it for the next times
     gui WxH once  this time only
     gui sizes     the sizes this machine's video memory holds
     gui stop      end it (from another program)
     gui check     compare displayd's description of its protocol with
                   display.ml's (the tests) *)

let () =
  match Array.to_list Sys.argv with
  | _ :: [ "stop" ] -> Display.call (Display.connect ()) Display.Stop
  | _ :: [ "sizes" ] ->
    let saved = try String.trim (In_channel.with_open_bin "/home/user/.display" In_channel.input_all)
      with Sys_error _ -> "1024x768" in
    List.iter (fun (w, h) ->
        let s = Printf.sprintf "%dx%d" w h in
        Printf.printf "%-10s%s\n" s (if s = saved then "  (gui starts so)" else ""))
      (Display.call (Display.connect ()) Display.Sizes);
    print_endline "gui WxH starts at that size and keeps it; other sizes fit too \
                   (a width multiple of 8, from 800x600)"
  | _ :: [ "check" ] ->
    let shape (rs : Ipc.request_doc list) =
      List.map (fun (r : Ipc.request_doc) -> (r.case, r.name, r.args, r.reply, r.safe)) rs in
    ignore (Display.connect ());
    let d = Ipc.describe "display" in
    if d.Ipc.protocol = "display/1" && shape d.requests = shape Display.Protocol.requests
    then print_endline "gui: displayd describes display/1 as display.ml does"
    else (print_endline "gui: displayd's description differs from display.ml's"; exit 1)
  | _ :: args when List.length args <= 2 ->
    let saved = "/home/user/.display" in
    let parse s = Scanf.sscanf_opt (String.trim s) "%dx%d%!" (fun w h -> (w, h)) in
    let size, keep = match args with
      | [] -> ((try parse (In_channel.with_open_bin saved In_channel.input_all)
                with Sys_error _ -> None), false)
      | [ s ] | [ s; "once" ] ->
        (match parse s with
         | Some _ as sz -> (sz, args = [ s ])
         | None -> prerr_endline "usage: gui [WIDTHxHEIGHT [once] | sizes | stop | check]"; exit 2)
      | _ -> prerr_endline "usage: gui [WIDTHxHEIGHT [once] | sizes | stop | check]"; exit 2 in
    (* the session at 1024 x 768 (or the screen's own size); refused (a
       Pi 5 whose firmware has no screen): said, and no session *)
    let start d =
      match Display.call d Display.Start with
      | () -> ()
      | exception Ipc.Remote_error (_, m) -> Printf.eprintf "gui: %s\n%!" m; exit 1 in
    (match Display.connect () with
     | exception Mynos.Error _ ->
       prerr_endline "gui: no display service (displayd: QEMU's standard VGA is needed)";
       exit 1
     | d ->
       (* (a size saved larger than the screen as driven: shrunk by the
          display, perhaps distorted; the screen's own size instead,
          this time: mynos-1fj6) *)
       let size = match size, args with
         | Some (w, h), [] ->
           (match (try (Display.output ~display:d ()).Display.driven with _ -> None) with
            | Some (ow, oh) when w > ow || h > oh ->
              Printf.eprintf "gui: %dx%d (the size chosen) is larger than the screen, %dx%d: \
                              the screen's own size this time\n%!" w h ow oh;
              None
            | _ -> size)
         | _ -> size in
       (match size with
        | None -> start d
        | Some (1024, 768) when (try (Display.output ~display:d ()).Display.driven = None with _ -> true) -> start d
        | Some (w, h) ->
          (match Display.call d (Display.Start_at (w, h)) with
           | () -> ()
           | exception Ipc.Remote_error (_, m) ->
             Printf.eprintf "gui: %dx%d: %s; the screen's own size, or 1024x768\n%!" w h m;
             start d));
       if keep then
         (try Out_channel.with_open_bin saved (fun oc ->
              Option.iter (fun (w, h) -> Printf.fprintf oc "%dx%d\n" w h) size)
          with Sys_error _ -> ());
       Gui.spawn "/bin/welcome.byte";
       Gui.spawn ~args:[ "watch" ] "/bin/screensaver.byte";
       Display.call d Display.Wait_session;
       print_endline "gui: the graphical session ended")
  | _ -> prerr_endline "usage: gui [WIDTHxHEIGHT [once] | sizes | stop | check]"; exit 2
