(* The menu's Shut down and Reboot (mynos-6f9x, doc/decisions/users.md).

     turnoff.byte        turn the machine off
     turnoff.byte -r     restart it

   init says whether it would be done at once: an administrator's, or that of who
   sits here alone. If not, a window: who else is in and would be interrupted,
   and an administrator's password, which init has userd look at. This window has
   no right that its user has not: it carries the password, no more. *)

let restart = Array.length Sys.argv > 1 && Sys.argv.(1) = "-r"
let doing = if restart then "Restart" else "Shut down"
let width = 460

type state = {
  mutable people : Power.people;
  mutable admin : int;                  (* the one chosen, in people.admins *)
  mutable password : string;
  mutable busy : bool;
  mutable said : string;
}

let reason = function
  | Ipc.Remote_error (_, m) | Ipc.Protocol_error m -> m
  | e -> Printexc.to_string e

let window people problem =
  let st = { people; admin = 0; password = ""; busy = false; said = problem } in
  let lock = Mutex.create () in
  let shown = min 6 (List.length people.Power.others) and names = min 5 (List.length people.Power.admins) in
  let height = 236 + (shown * 20) + (names * 24) in
  Gui.run ~title:doing ~tick:0.2 width height st (fun ui st ->
      Mutex.protect lock (fun () ->
          let w = width - 32 in
          let y = ref 14 in
          let line ?colour ?bold t = Gui.label ?colour ?bold ui 16 !y t; y := !y + 20 in
          let words ?colour t = y := !y + Gui.paragraph ?colour ui 16 !y w t in
          if people.others = [] then line ~bold:true "You are not sitting at this machine."
          else begin
            line ~bold:true (if List.length people.others = 1 then "Somebody else is in, and would be interrupted:"
                             else "Others are in, and would be interrupted:");
            List.iteri (fun i (name, what) ->
                if i < shown then begin
                  ignore (Gui.text ~max:(w / Gfx.char_w) ui 28 !y (name ^ ": " ^ what) Gui.foreground);
                  y := !y + 20
                end) people.others
          end;
          y := !y + 8;
          let close = Gui.button ui (width - 16 - 100) (height - 42) 100 "Cancel" || List.mem "\027" ui.Gui.keys in
          if people.admins = [] then
            words "No administrator has a password (user password): one of them has to do it."
          else begin
            words "An administrator can allow it, with the password of:";
            y := !y + 4;
            let n = List.length people.admins in
            List.iteri (fun i name ->
                if i < names then begin
                  if Gui.list_item ui 16 !y w ~selected:(i = st.admin) name && not st.busy then st.admin <- i;
                  y := !y + 24
                end) people.admins;
            if List.mem "\027[A" ui.keys && not st.busy then st.admin <- max 0 (st.admin - 1);
            if List.mem "\027[B" ui.keys && not st.busy then st.admin <- min (min n names - 1) (st.admin + 1);
            y := !y + 6;
            (* (the keys are the password's from the start) *)
            if ui.field < 0 then ui.field <- 1;
            let before = st.password in
            let after = Gui.text_field ~secret:true ui 1 16 !y w st.password in
            if not st.busy then st.password <- after else st.password <- before;
            y := !y + 32;
            words ~colour:(if st.busy then Gui.muted else 0xB03020) st.said;
            let go = Gui.button ui (width - 16 - 100 - 8 - 130) (height - 42) 130 doing
                     || List.exists (fun k -> k = "\n" || k = "\r") ui.keys in
            if go && not st.busy && st.password <> "" then begin
              let name = List.nth people.admins st.admin and password = st.password in
              st.busy <- true; st.password <- ""; st.said <- "One moment...";
              (* (a wrong password takes a second) *)
              ignore (Domain.spawn (fun () ->
                  let said = match Power.call (Power.Allowed (restart, name, password)) with
                    | () -> if restart then "Restarting..." else "Turning the machine off..."
                    | exception Ipc.Remote_error (_, "denied: wrong password") ->
                      Printf.sprintf "Not %s's password. Nothing was done." name
                    | exception e -> reason e ^ ". Nothing was done." in
                  Mutex.protect lock (fun () -> st.said <- said; st.busy <- String.ends_with ~suffix:"..." said)))
            end
          end;
          if close && not st.busy then raise Gui.Quit;
          st))

let () =
  match Power.call Power.People with
  | { at_once = true; _ } ->
    (try Power.call (if restart then Power.Reboot else Power.Shutdown)
     with e -> window { Power.at_once = false; others = []; admins = [] } (reason e))
  | people -> window people ""
  | exception e -> prerr_endline ("turnoff: " ^ reason e); exit 1
