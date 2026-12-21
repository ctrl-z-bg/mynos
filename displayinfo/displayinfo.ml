(* displayinfo: how the display shows things (mynos-e704), as xvinfo says
   what X's video extension has: the display's backend (its name, what it
   does in hardware, the switches in /home/user that change it), then each
   window on the screen, bottom to top, and its layers: shown by the
   display controller (an element, a plane, scaled by it) or composed by
   displayd, and why displayd composes it when it does. So what one
   expects of the hardware can be seen to be so, or not.

     displayinfo            the backend and every window (a viewer, no input:
                            the top bar says SHARED while it reads) *)

let () =
  match Display.backend () with
  | exception e ->
    prerr_endline ("displayinfo: the display service: " ^ Printexc.to_string e);
    exit 1
  | name, can, switches ->
    Printf.printf "backend: %s\n" name;
    if can = [] then print_endline "  in hardware: nothing (displayd composes all)"
    else List.iter (Printf.printf "  in hardware: %s\n") can;
    List.iter (Printf.printf "  switch set: %s\n") switches;
    match Display.screen_open () with
    | exception _ -> print_endline "\nno graphical session: no windows"
    | v ->
      Fun.protect ~finally:(fun () -> Display.screen_close v) (fun () ->
          match Display.how_all v with
          | [] -> print_endline "\nno windows"
          | ws ->
            List.iter (fun (id, title, items) ->
                Printf.printf "\nwindow %d \"%s\"\n" id title;
                List.iter (fun (h : Display.how) ->
                    Printf.printf "  %s: %s\n" h.what h.how;
                    if h.why <> "" then Printf.printf "    why: %s\n" h.why) items) ws)
