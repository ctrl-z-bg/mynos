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
     gui sizes     the sizes this machine's video memory holds (on a
                   Pi 4, up to the output driven)
     gui stop      end it (from another program)
     gui check     compare displayd's description of its protocol with
                   display.ml's (the tests) *)

(* another user's than who the screen is for (doc/decisions/users.md): its own
   desktop, in memory, seen by VNC through ssh. Its displayd, "display" in the
   user's session, is started apart from us (by a sh that ends at once), so
   that it stays when this ssh ends; the next gui finds it *)
let mine () =
  let me = Identity.of_pid 0 in
  me.user <> 0 && Users.there ()
  && (match Users.call Users.List with u :: _ -> u.number <> me.user | [] -> false)

let desktop args =
  let me = (Identity.of_pid 0).user in
  let port = 5900 + me - 1000 in
  let name = try List.find_map (fun (u : Users.user) -> if u.number = me then Some u.name else None) (Users.call Users.List)
    with _ -> None in
  let size = match args with
    | [] -> "1280x800"
    | s :: _ -> s in
  let there () = match Display.call (Display.connect ()) Display.Info with
    | _ -> true | exception (Ipc.Remote_error _ | Mynos.Error _) -> false in
  if not (there ()) then begin
    ignore (Mynos.wait (Mynos.spawn "ocamlrun"
                          [| "ocamlrun"; "/bin/sh.byte"; "-c"; Printf.sprintf "MYNOS_CONSOLE= MYNOS_SVCOUT=svcout /sbin/displayd -m %s -p %d &" size port |]));
    let rec wait n = there () || (n > 0 && (Mynos.sleep 0.1; wait (n - 1))) in
    if not (wait 100) then (prerr_endline "gui: your desktop does not start (service log)"; exit 1);
    let d = Display.connect () in
    Scanf.sscanf_opt size "%dx%d%!" (fun w h -> Display.call d (Display.Start_at (w, h))) |> ignore
  end;
  Printf.printf "Your desktop is on this machine's port %d, for you only. From yours:\n\
                \  ssh -L %d:127.0.0.1:%d %s@THIS-MACHINE\n\
                 and, while that is open, a VNC viewer on 127.0.0.1:%d. It stays when you leave: gui stop ends it.\n"
    port port port (Option.value ~default:"you" name) port

let () =
  match Array.to_list Sys.argv with
  | _ :: ([] | [ _ ] as args) when (match args with [ s ] -> Scanf.sscanf_opt s "%dx%d%!" (fun _ _ -> ()) <> None | _ -> true) && mine () ->
    desktop args
  | _ :: [ "stop" ] -> Display.call (Display.connect ()) Display.Stop
  | _ :: [ "sizes" ] ->
    let d = Display.connect () in
    let sizes = Display.call d Display.Sizes in
    (* where gui starts: the size kept, if it fits the screen; else the
       screen's own if it is one of them; else 1024x768 *)
    let driven = try (Display.output ~display:d ()).Display.driven with _ -> None in
    let kept = try Scanf.sscanf_opt (String.trim (In_channel.with_open_bin "/home/user/.display" In_channel.input_all))
                     "%dx%d%!" (fun w h -> (w, h)) with Sys_error _ -> None in
    let starts = match kept, driven with
      | Some (w, h), Some (ow, oh) when w > ow || h > oh -> if List.mem (ow, oh) sizes then (ow, oh) else (1024, 768)
      | Some s, _ -> s
      | None, Some s when List.mem s sizes -> s
      | None, _ -> (1024, 768) in
    List.iter (fun (w, h) ->
        Printf.printf "%-10s%s\n" (Printf.sprintf "%dx%d" w h) (if (w, h) = starts then "  (gui starts so)" else ""))
      sizes;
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
              Printf.eprintf "gui: %dx%d (the size chosen) is larger than the screen, %dx%d: %s\n%!" w h ow oh
                (if ow >= 800 && oh >= 600 then "the screen's size this time"
                 else "1024x768 this time (a session needs 800x600)");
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
         (try Save.with_open_bin saved (fun oc ->
              Option.iter (fun (w, h) -> Printf.fprintf oc "%dx%d\n" w h) size)
          with Sys_error _ -> ());
       (* the workspaces chosen in Settings (mynos-3ko8): 4 when none *)
       (match Scanf.sscanf_opt (String.trim (In_channel.with_open_bin "/home/user/.workspaces" In_channel.input_all)) "%d%!" Fun.id with
        | Some n -> (try Display.set_workspaces ~display:d n
                     with Ipc.Remote_error (_, m) -> Printf.eprintf "gui: %d workspaces: %s\n%!" n m)
        | None | exception Sys_error _ -> ());
       Gui.spawn "/bin/welcome.byte";
       Gui.spawn ~args:[ "watch" ] "/bin/screensaver.byte";
       Display.call d Display.Wait_session;
       print_endline "gui: the graphical session ended")
  | _ -> prerr_endline "usage: gui [WIDTHxHEIGHT [once] | sizes | stop | check]"; exit 2
