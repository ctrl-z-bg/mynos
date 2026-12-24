(* displayinfo: how the display shows things (mynos-e704), as xvinfo says
   what X's video extension has: the display's backend (its name, what it
   does in hardware, the switches in /home/user that change it), then each
   window on the screen, bottom to top, and its layers: shown by the
   display controller (an element, a plane, scaled by it) or composed by
   displayd, and why displayd composes it when it does. So what one
   expects of the hardware can be seen to be so, or not.

     displayinfo            the backend, the screen's modes and every window
                            (a viewer, no input: the top bar says SHARED
                            while it reads)
     displayinfo mode       a Pi's screen driven at another mode than its
                            own (its EDID's): its own written into the
                            card's config.txt, used from the next start
                            (mynos-1fj6) *)

(* (beside an ext2 disk the boot files are in /boot) *)
let boot = if Sys.file_exists "/boot/config.txt" then "/boot" else "/mnt/disk0"
let config = boot ^ "/config.txt"
let mark = "# MyNOS: the screen's own mode (displayinfo mode)"
let mark_end = "# (end of the screen's own mode)"

let size (w, h) = Printf.sprintf "%dx%d" w h

(* the screen's modes, said *)
let screen () =
  match Display.output () with
  | exception _ -> ()
  | o ->
    let own = match o.Display.own with
      | Some s -> Printf.sprintf "%s at %d Hz (its EDID%s)" (size s) o.hz
                    (if o.name = "" then "" else ": " ^ o.name)
      | None -> "not known" in
    Printf.printf "screen: driven at %s; its own mode %s\n"
      (match o.driven with Some s -> size s | None -> "a mode not known") own;
    match o.driven, o.own with
    | Some d, Some w when d <> w ->
      Printf.printf "  the picture is scaled to %s, perhaps distorted%s\n" (size d)
        (if Sys.file_exists config then ": displayinfo mode sets its own from the next start" else "")
    | _ -> ()

(* hdmi_cvt's aspect: the nearest of the firmware's (1 4:3, 2 14:9, 3
   16:9, 4 5:4, 5 16:10, 6 15:9) *)
let aspect (w, h) =
  let r = float w /. float h in
  let all = [ (1, 4. /. 3.); (2, 14. /. 9.); (3, 16. /. 9.); (4, 5. /. 4.); (5, 16. /. 10.); (6, 15. /. 9.) ] in
  fst (List.fold_left (fun (b, bd) (k, a) -> if abs_float (a -. r) < bd then (k, abs_float (a -. r)) else (b, bd))
         (1, infinity) all)

(* config.txt with our block (the last word: the firmware takes a
   setting's last line) instead of an earlier one of ours *)
let set_mode () =
  let o = try Display.output () with e ->
    prerr_endline ("displayinfo: the display service: " ^ Printexc.to_string e); exit 1 in
  match o.Display.own with
  | None -> prerr_endline "displayinfo: the screen's own mode is not known (no EDID from it)"; exit 1
  | Some own when o.driven = Some own ->
    Printf.printf "displayinfo: the screen is driven at its own mode already, %s\n" (size own)
  | Some ((w, h) as own) ->
    if not (Sys.file_exists config) then begin
      prerr_endline ("displayinfo: no " ^ config ^ " (a Raspberry Pi's card): the mode is the firmware's"); exit 1
    end;
    let old = In_channel.with_open_bin config In_channel.input_all in
    let rec drop inside = function
      | [] -> []
      | l :: rest when String.trim l = mark -> drop true rest
      | l :: rest when inside -> if String.trim l = mark_end then drop false rest else drop true rest
      | l :: rest -> l :: drop false rest in
    let lines = drop false (String.split_on_char '\n' old) in
    let rec trim = function "" :: r -> trim r | r -> r in
    let kept = List.rev (trim (List.rev lines)) in
    let hz = if o.hz > 0 then o.hz else 60 in
    let block = [ mark; "[all]"; "hdmi_group=2"; "hdmi_mode=87";
                  Printf.sprintf "hdmi_cvt=%d %d %d %d 0 0 0" w h hz (aspect own);
                  "hdmi_drive=2"; mark_end ] in
    Save.with_open_bin (boot ^ "/config.prev") (fun oc -> output_string oc old);
    Save.with_open_bin (boot ^ "/config.new") (fun oc ->
        output_string oc (String.concat "\n" (kept @ block) ^ "\n"));
    Sys.rename (boot ^ "/config.new") config;
    Printf.printf "displayinfo: %s: the screen's own mode, %s at %d Hz, from the next start \
                   (the old one in %s/config.prev)\n" config (size own) hz boot

let () =
  if Array.length Sys.argv > 1 then begin
    if Sys.argv.(1) = "mode" then (set_mode (); exit 0);
    prerr_endline "usage: displayinfo [mode]"; exit 2
  end;
  match Display.backend () with
  | exception e ->
    prerr_endline ("displayinfo: the display service: " ^ Printexc.to_string e);
    exit 1
  | name, can, switches ->
    Printf.printf "backend: %s\n" name;
    if can = [] then print_endline "  in hardware: nothing (displayd composes all)"
    else List.iter (Printf.printf "  in hardware: %s\n") can;
    List.iter (Printf.printf "  switch set: %s\n") switches;
    screen ();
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
