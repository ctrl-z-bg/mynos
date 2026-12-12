(* The service explorer (doc/decisions/gui.md, phase 2). Every typed
   service describes its protocol (Ipc.describe): this window lists the
   services, their requests, and makes a form for a request from its
   arguments' shape. "Call" sends it as JSON (module Tools) and shows the
   reply. Nothing here knows any protocol in advance.

   Its second tab, Manage, is init's services (supervisor/1;
   doc/decisions/service-management.md): their state, what starts at boot,
   Start, Stop, Restart, At boot, Default, and the selected one's output
   (logd's svclog/1), live. *)

(* the typed services to ask: every name in the registry (registry/1),
   but the terminal windows' consoles ("term<pid>"), one per window *)
let candidates () =
  (try Mynos.registered () with Mynos.Error _ -> [])
  |> List.map (fun (name, _, _) -> name)
  |> List.filter (fun n -> not (String.starts_with ~prefix:"term" n))
  |> List.sort_uniq compare

type state = {
  mutable services : (string * Ipc.description * Tools.t list) list;
  mutable service : int;
  mutable request : int;
  mutable values : (string * string) list;    (* a field's text *)
  mutable result : (bool * string) option;    (* ok, text *)
  mutable tab : int;                          (* 0: the typed services, 1: Manage *)
}

(* the fields of a request's form: (name, JSON type) from its schema *)
let fields (t : Tools.t) =
  match Json.of_string t.Tools.tool.Llm.schema with
  | j ->
    (match Json.member "properties" j with
     | Json.Object props ->
       List.map (fun (n, s) ->
           (n, match s with
             | Json.Object _ -> (match Json.member "type" s with
                 | Json.String ty -> ty
                 | _ -> "json")
             | _ -> "json")) props
     | _ -> [])
  | exception Json.Error _ -> []

let to_json ty text =
  match ty with
  | "integer" -> (match int_of_string_opt (String.trim text) with
      | Some n -> Json.Number (float n)
      | None -> failwith (Printf.sprintf "%S is not a number" text))
  | "string" -> Json.String text
  | "boolean" -> Json.Bool (String.trim text = "true")
  | _ -> (try Json.of_string text with Json.Error m -> failwith m)

(* a reply's JSON, wrapped to the panel's width *)
let wrap width s =
  let per = max 1 (width / Gfx.char_w) in
  let rec go acc s =
    if String.length s <= per then List.rev (s :: acc)
    else go (String.sub s 0 per :: acc) (String.sub s per (String.length s - per)) in
  List.concat_map (go []) (String.split_on_char '\n' s)

(* the services asked: this machine's at once (1 s each); another
   machine's (MACHINE/SERVICE, remote IPC) apart, up to 10 s each, added as
   they answer: the first call to a machine opens its link (SSH, over
   WireGuard too), which took longer than 1 s and left ale/display out
   (mynos-a51u) *)
let lock = Mutex.create ()
let asking = Atomic.make 0                 (* a newer Refresh stops an older one's *)

let discover st =
  let round = Atomic.fetch_and_add asking 1 + 1 in
  let describe timeout name =
    match Ipc.describe ~timeout name with
    | d -> Some (name, d, Tools.of_description name d)
    | exception _ -> None in
  let remote, local = List.partition (fun n -> String.contains n '/') (candidates ()) in
  let found = List.filter_map (describe 1.0) local in
  Mutex.protect lock (fun () -> st.services <- found; st.service <- 0; st.request <- 0);
  if remote <> [] then
    ignore (Domain.spawn (fun () ->
        List.iter (fun name ->
            if Atomic.get asking = round then
              match describe 10.0 name with
              | Some s when Atomic.get asking = round ->
                Mutex.protect lock (fun () -> st.services <- st.services @ [ s ])
              | _ -> ()) remote))

(* ---- Manage: init's services ---- *)

type manage = {
  mutable details : Supervisor.detail list;
  mutable picked : string;                   (* the selected service's name *)
  mutable log : string list;
  mutable said : (bool * string) option;     (* ok, what happened *)
  mutable confirm : string;                  (* "stop NAME" / "off NAME": asked once *)
  mutable busy : bool;                       (* a request on its way *)
  mutable last : float;                      (* when the list was asked *)
}

let m = { details = []; picked = ""; log = []; said = None; confirm = ""; busy = false; last = -10. }

let state_colour = function
  | "running" -> 0x2E7D32
  | "failed" -> 0xC62828
  | "stopped" -> 0xE07B00
  | "off" -> 0x5A6670
  | _ -> Gui.muted

let age t =
  if t < 120. then Printf.sprintf "%.0f s" t
  else if t < 7200. then Printf.sprintf "%.0f min" (t /. 60.)
  else Printf.sprintf "%d h %02d" (int_of_float t / 3600) (int_of_float t mod 3600 / 60)

(* the list and the selected one's log, asked again (every 2 s, and after a
   request) *)
let ask_again () =
  (match Supervisor.details () with
   | ds -> m.details <- ds
   | exception _ -> ());
  m.log <- (if m.picked = "" then [] else try Svclog.lines ~n:200 m.picked with _ -> []);
  m.last <- Mynos.uptime ()

(* a request, from another domain: start waits for the service to be ready *)
let request what name f =
  m.busy <- true; m.said <- None; m.confirm <- "";
  ignore (Domain.spawn (fun () ->
      let said = match f name with
        | _ -> (true, Printf.sprintf "%s: %s" name what)
        | exception Ipc.Remote_error (_, e) -> (false, e)
        | exception Mynos.Error (_, code) -> (false, "init does not answer: " ^ Mynos.error_name code)
        | exception e -> (false, Printexc.to_string e) in
      Mutex.protect lock (fun () -> m.said <- Some said; m.busy <- false; m.last <- -10.)))

let manage ui =
  let g = ui.Gui.g in
  if Mynos.uptime () -. m.last > 2. then ask_again ();
  (* the list *)
  Gfx.fill g 0 30 330 520 0xE6EBF0;
  Gui.label ~colour:Gui.muted ui 12 34 "name          state     at boot";
  Gui.scroll ~colour:0xE6EBF0 ui 4 2 54 326 490 (fun top ->
      List.iteri (fun i (d : Supervisor.detail) ->
          let y = top + 4 + i * 22 in
          let boot = if d.essential then "always" else if d.at_boot then "on" else "off" in
          if Gui.list_item ui 6 y 300 ~selected:(d.info.name = m.picked)
              (Printf.sprintf "%-13s %-9s %s" d.info.name "" boot) then begin
            m.picked <- d.info.name; m.said <- None; m.confirm <- "";
            m.log <- (try Svclog.lines ~n:200 d.info.name with _ -> [])
          end;
          (* (on the selected row's blue: white) *)
          let c = if d.info.name = m.picked then 0xFFFFFF else state_colour d.info.state in
          Gfx.fill g 112 (y + 7) 8 8 c;
          ignore (Gfx.text g 124 (y + 2) d.info.state c))
        m.details;
      8 + 22 * List.length m.details);
  (* the selected one *)
  let x = 344 and w = 404 in
  match List.find_opt (fun (d : Supervisor.detail) -> d.info.name = m.picked) m.details with
  | None -> Gui.label ~colour:Gui.muted ui x 40 "Pick a service on the left."
  | Some d ->
    let i = d.info in
    Gui.label ~bold:true ui x 36 i.name;
    ignore (Gfx.text g (x + 8 * (String.length i.name + 2)) 36 i.state (state_colour i.state));
    let row k label v =
      Gui.label ~colour:Gui.muted ui x (60 + k * 18) label;
      ignore (Gui.text ~max:40 ui (x + 96) (60 + k * 18) v Gui.foreground) in
    row 0 "command" i.command;
    row 1 "kind" ((if i.package = "" then "the system's " else "package " ^ i.package ^ ", ")
                  ^ (if d.driver then "driver" else "service")
                  ^ (if d.essential then ", essential" else ""));
    row 2 "pid" (if i.pid = 0 then "-" else string_of_int i.pid);
    row 3 "running" (if d.since <= 0. then "-" else age (Mynos.uptime () -. d.since));
    row 4 "restarts" (string_of_int d.restarts);
    row 5 "memory" (if i.pid = 0 then "-" else
                      match Mynos.process_stats i.pid with
                      | st -> Printf.sprintf "%d KB" (st.Mynos.resident * 4)
                      | exception Mynos.Error _ -> "-");
    row 6 "needs" (if d.needs = [] then "-" else String.concat " " d.needs);
    row 7 "needed by" (if d.needed_by = [] then "-" else String.concat " " d.needed_by);
    row 8 "at boot" ((if d.essential then "always" else if d.at_boot then "on" else "off")
                     ^ if d.essential || d.at_boot = d.default_boot then "" else
                       Printf.sprintf " (by default %s)" (if d.default_boot then "on" else "off"));
    (* the buttons *)
    let by = 228 in
    let asked what = m.confirm = what ^ " " ^ i.name in
    (* stopping or turning off what others need: a second click *)
    let careful what f =
      if d.needed_by <> [] && not (asked what) then begin
        m.confirm <- what ^ " " ^ i.name;
        m.said <- Some (false, Printf.sprintf "%s is needed by %s: click %s again to %s it"
                          i.name (String.concat ", " d.needed_by)
                          (if what = "stop" then "Stop" else "At boot")
                          (if what = "stop" then "stop" else "turn off"))
      end else request (if what = "stop" then "stopped" else "off at boot") i.name f in
    (* the buttons that apply, side by side: a driver is only turned on
       or off at boot, an essential one only restarted *)
    if not m.busy then begin
      let running = i.pid <> 0 in
      let buttons =
        (if not d.driver && not running then
           [ ("Start", 70, fun () -> request "started" i.name Supervisor.start) ] else [])
        @ (if not d.driver && running && not d.essential then
             [ ("Stop", 70, fun () -> careful "stop" Supervisor.stop) ] else [])
        @ (if not d.driver && running then
             [ ("Restart", 84, fun () -> request "restarted" i.name Supervisor.restart) ] else [])
        @ (if d.essential then []
           else [ ((if d.at_boot then "At boot: on" else "At boot: off"), 116, fun () ->
               if d.at_boot then careful "off" Supervisor.off
               else request "on at boot" i.name Supervisor.on) ])
        @ (if d.essential || d.at_boot = d.default_boot then []
           else [ ("Default", 76, fun () -> request "as its default at boot" i.name Supervisor.default) ]) in
      ignore (List.fold_left (fun bx (label, bw, act) ->
          if Gui.button ui bx by bw label then act ();
          bx + bw + 6) x buttons)
    end else Gui.label ~colour:Gui.muted ui x (by + 6) "...";
    (match m.said with
     | Some (ok, t) ->
       ignore (Gui.paragraph ~colour:(if ok then 0x2E7D32 else 0xC62828) ui x (by + 32) w t)
     | None -> ());
    (* its output *)
    let ly = by + 70 in
    Gui.label ~colour:Gui.muted ui x ly "Its output (service log)";
    Gui.scroll ~colour:0xFFFFFF ui 5 x (ly + 18) w (550 - ly - 10) (fun top ->
        List.iteri (fun k l ->
            ignore (Gui.text ~max:((w - 20) / Gfx.char_w) ui (x + 6) (top + 4 + k * 16) l
                      Gui.foreground)) m.log;
        8 + 16 * List.length m.log)

let () =
  let st = { services = []; service = 0; request = 0; values = []; result = None;
             tab = (if Array.length Sys.argv > 1 && Sys.argv.(1) = "manage" then 1 else 0) } in
  discover st;
  Gui.run ~title:"Services" ~tick:0.5 760 550 st (fun ui st ->
      Mutex.protect lock @@ fun () ->
      let g = ui.Gui.g in
      (* the tabs *)
      Gfx.fill g 0 0 760 30 0xD5DBE1;
      if Gui.button ~h:24 ui 4 3 110 (if st.tab = 0 then "[Typed]" else "Typed") then st.tab <- 0;
      if Gui.button ~h:24 ui 118 3 110 (if st.tab = 1 then "[Manage]" else "Manage") then begin
        st.tab <- 1; m.last <- -10.
      end;
      if st.tab = 1 then (manage ui; st) else
      let g = g in
      (* the services *)
      Gfx.fill g 0 30 170 520 0xE6EBF0;
      Gui.label ~bold:true ui 12 40 "Services";
      (* in a box that scrolls: more services than rows (packages', a
         studio's, another machine's) went over the words below *)
      Gui.scroll ~colour:0xE6EBF0 ui 3 2 60 166 404 (fun top ->
          List.iteri (fun i (name, _, _) ->
              if Gui.list_item ui 4 (top + 4 + i * 24) 150 ~selected:(i = st.service) name then begin
                st.service <- i; st.request <- 0; st.values <- []; st.result <- None
              end) st.services;
          8 + 24 * List.length st.services);
      if Gui.button ui 10 470 150 "Refresh" then begin
        st.values <- []; st.result <- None;
        Mutex.unlock lock; discover st; Mutex.lock lock
      end;
      Gui.label ~colour:Gui.muted ui 12 510 "described by";
      Gui.label ~colour:Gui.muted ui 12 526 "themselves";
      match List.nth_opt st.services st.service with
      | None -> Gui.label ui 190 50 "No typed service answered."; st
      | Some (name, d, tools) ->
        (* the requests *)
        Gui.label ~bold:true ui 182 40 d.Ipc.protocol;
        Gui.scroll ~colour:Gui.background ui 1 176 60 178 450 (fun top ->
            List.iteri (fun i (t : Tools.t) ->
                let label = t.request.Ipc.name ^ (if t.request.safe then "" else " *") in
                if Gui.list_item ui 178 (top + i * 22) 160 ~selected:(i = st.request) label
                then begin
                  st.request <- i; st.values <- []; st.result <- None
                end) tools;
            22 * List.length tools);
        Gui.label ~colour:Gui.muted ui 182 526 "* changes things";
        (* the request's form *)
        let x = 362 and w = 386 in
        Gfx.fill g (x - 6) 30 1 520 0xD5DBE1;
        (match List.nth_opt tools st.request with
         | None -> ()
         | Some t ->
           Gui.label ~bold:true ui x 40 (name ^ " \xc2\xb7 " ^ t.request.Ipc.name);
           let y = 62 + Gui.paragraph ~colour:Gui.muted ui x 62 w t.request.doc + 8 in
           let fs = fields t in
           let y = List.fold_left (fun y (i, (fname, ty)) ->
               Gui.label ui x y (Printf.sprintf "%s (%s)" fname ty);
               let v = Option.value (List.assoc_opt fname st.values) ~default:"" in
               let v' = Gui.text_field ui i x (y + 18) w v in
               if v' <> v then st.values <- (fname, v') :: List.remove_assoc fname st.values;
               y + 48) y (List.mapi (fun i f -> (i, f)) fs) in
           if fs = [] then Gui.label ~colour:Gui.muted ui x y "(no arguments)";
           let y = y + (if fs = [] then 24 else 4) in
           if Gui.button ui x y 120 "Call" then begin
             st.result <-
               (match
                  let args = Json.Object (List.map (fun (fname, ty) ->
                      (fname, to_json ty (Option.value (List.assoc_opt fname st.values)
                                            ~default:""))) fs) in
                  Tools.call t (Json.to_string args)
                with
                | reply -> Some (true, reply)
                | exception Ipc.Remote_error (_, m) -> Some (false, m)
                | exception Failure m -> Some (false, m)
                | exception e -> Some (false, Printexc.to_string e))
           end;
           (match st.result with
            | None -> ()
            | Some (ok, text) ->
              let y = y + 40 in
              Gui.label ~bold:true ~colour:(if ok then 0x2E7D32 else 0xC62828) ui x y
                (if ok then "Reply" else "Error");
              let lines = wrap (w - 16 - 10) text in
              Gui.scroll ui 2 x (y + 20) w (max 40 (550 - y - 30)) (fun top ->
                  List.iteri (fun i l ->
                      ignore (Gui.text ui (x + 8) (top + 6 + i * 18) l Gui.foreground)) lines;
                  12 + 18 * List.length lines)));
        st)
