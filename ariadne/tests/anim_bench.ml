(* A CSS animation's frames timed on the host (mynos-3a9g.83): a page
   styled and laid out once, then, at each frame, its animated elements
   restyled alone and the page laid out again with the last layout's
   cache, as the window does at each tick of a running animation. The
   mean of each step and of the layout's phases.
     anim_bench FILE.html [FRAMES] [--css FILE.css...]   (make -C ariadne tests/anim_bench.byte)
   tests/anim-page.html: 12 000 nodes, radio24's carousel bar animated.
   The page's <style> sheets count, and the --css files after them. BENCH_STYLE_PROFILE=1: the cascade's
   own profile too (it slows it); ARIADNE_LAYOUT_CHECK=1: each layout
   compared with a whole one, a difference told.
   BENCH_THRASH=ID: at each frame, instead, the element ID's width set
   (its style attribute) and the page laid out again, as a script's
   style write then offsetWidth does (tests/thrash-page.html: bench.html's
   2000 rows and box; mynos-3a9g.89). ARIADNE_DEBUG: layout's own parts. *)

let now = Unix.gettimeofday
let ms a b = (b -. a) *. 1000.

let () =
  let args = List.tl (Array.to_list Sys.argv) in
  let rec split acc = function "--css" :: css -> (List.rev acc, css) | a :: r -> split (a :: acc) r | [] -> (List.rev acc, []) in
  let args, css = split [] args in
  let file = List.hd args in
  let frames = match args with _ :: f :: _ -> int_of_string f | _ -> 20 in
  let width = 878 and height = 600 in
  let text = snd (Encoding.to_utf8 (In_channel.with_open_bin file In_channel.input_all)) in
  let doc = Html.parse text in
  let sheets = List.concat_map (function
      | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
      | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc)
    @ List.map (fun f -> Style.parse_sheet (In_channel.with_open_bin f In_channel.input_all)) css in
  Layout.phase_clock := Unix.gettimeofday;
  let style_profile = Sys.getenv_opt "BENCH_STYLE_PROFILE" <> None in
  if style_profile then (Style.profiling := true; Style.prof_clock := Unix.gettimeofday);
  Layout.on_check_fail := (fun m -> Printf.printf "LAYOUT CHECK FAILED: %s\n%!" m);
  let cache = Layout.new_cache () in
  let t0 = now () in
  let styles = Style.compute ~width ~height sheets doc in
  let t1 = now () in
  let p = Layout.layout ~cache ~width ~height styles doc in
  let t2 = now () in
  Printf.printf "%s: %d nodes; first: cascade %.0f ms, layout %.0f ms (%d items, %d hits, %d frags, %d links; pinned %d items, %d hits, %d frags)\n%!"
    (Filename.basename file) (Dom.count doc) (ms t0 t1) (ms t1 t2) (Array.length p.Layout.items)
    (Array.length p.Layout.hits) (Array.length p.Layout.frags) (Array.length p.Layout.links)
    (Array.length p.Layout.pins.pitems) (Array.length p.Layout.pins.phits) (Array.length p.Layout.pins.pfrags);
  let styles = ref styles and tot_c = ref 0. and tot_l = ref 0. in
  let phase_tot : (string, float) Hashtbl.t = Hashtbl.create 8 and phase_names = ref [] in
  let thrash = Option.map (fun id ->
      let found = ref None in
      Dom.iter (fun n -> if !found = None && Dom.attr n "id" = Some id then found := Some n) doc;
      match !found with Some n -> n | None -> failwith ("no element " ^ id)) (Sys.getenv_opt "BENCH_THRASH") in
  let by_id id =
    let found = ref None in
    Dom.iter (fun n -> if !found = None && Dom.attr n "id" = Some id then found := Some n) doc;
    match !found with Some n -> n | None -> failwith ("no element " ^ id) in
  (* BENCH_SHOW=K: at frame i, the element rK+i-1 shown (its style
     attribute taken away: a result added, as YouTube's lists grow);
     BENCH_TEXT=ID: the element ID's text changed, the same length (a
     counter). ARIADNE_BOUND: the ceiling of layout boundaries (mynos-x90v) *)
  let show = Option.map int_of_string (Sys.getenv_opt "BENCH_SHOW") in
  let text_el = Option.map by_id (Sys.getenv_opt "BENCH_TEXT") in
  Layout.bound_clock := Unix.gettimeofday;
  for frame = 1 to frames do
    let roots = Hashtbl.create 4 in
    let changed = Hashtbl.create 4 in
    (match thrash, show, text_el with
     | _, Some k, _ ->
       let n = by_id (Printf.sprintf "r%d" (k + frame - 1)) in
       Dom.set_attrs n (List.filter (fun (a : Dom.attr) -> a.name <> "style") (Dom.attrs n));
       Hashtbl.replace roots n.Dom.id n
     | _, _, Some n ->
       List.iter Dom.remove (Dom.children n);
       Dom.append n (Dom.text (Printf.sprintf "%d,%03d views" (1 + frame mod 9) (frame mod 1000)));
       Hashtbl.replace changed n.Dom.id ();
       Hashtbl.replace roots n.Dom.id n
     | Some n, _, _ ->
       let others = List.filter (fun (a : Dom.attr) -> a.name <> "style") (Dom.attrs n) in
       Dom.set_attrs n (others @ [ { Dom.name = "style"; value = Printf.sprintf "width: %dpx" (100 + frame mod 50);
                                     ans = Dom.attr_ns_of_uri None } ]);
       Hashtbl.replace roots n.Dom.id n
     | None, None, None ->
       Unix.sleepf 0.05;
       List.iter (fun (n : Dom.node) -> Hashtbl.replace roots n.id n) (Style.running_animations doc));
    let a = now () in
    let s = Style.compute ~prev:(!styles, roots, Hashtbl.create 1, Hashtbl.create 1) ~width ~height sheets doc in
    let b = now () in
    (* BENCH_STYLE_CHECK=1: the styles compared with a cascade of the whole *)
    if Sys.getenv_opt "BENCH_STYLE_CHECK" <> None then begin
      let whole = Style.compute ~width ~height sheets doc in
      let same (x : Style.t) (y : Style.t) = x == y || (try x = y with Invalid_argument _ -> x.custom == y.custom) in
      let differ = ref 0 and missing = ref 0 and extra = ref 0 in
      Hashtbl.iter (fun id (w : Style.t) -> match Hashtbl.find_opt s.Style.table id with
          | Some x -> if not (same x w) then incr differ
          | None -> incr missing) whole.Style.table;
      Hashtbl.iter (fun id _ -> if not (Hashtbl.mem whole.Style.table id) then incr extra) s.Style.table;
      let pd = ref 0 in
      Hashtbl.iter (fun k (w, wt) -> match Hashtbl.find_opt s.Style.pseudos k with
          | Some (x, xt) -> if not (same x w && xt = wt) then incr pd | None -> incr pd) whole.Style.pseudos;
      Hashtbl.iter (fun k _ -> if not (Hashtbl.mem whole.Style.pseudos k) then incr pd) s.Style.pseudos;
      Printf.printf "style check: %d differ, %d missing, %d extra, %d pseudo-elements differ\n%!" !differ !missing !extra !pd
    end;
    Hashtbl.iter (fun id _ -> Hashtbl.replace changed id ()) roots;
    ignore (Layout.layout ~cache ~changed ~width ~height s doc);
    let c = now () in
    styles := s;
    List.iter (fun (n, t) ->
        if not (Hashtbl.mem phase_tot n) then phase_names := n :: !phase_names;
        Hashtbl.replace phase_tot n (t +. Option.value (Hashtbl.find_opt phase_tot n) ~default:0.)) !Layout.phases;
    tot_c := !tot_c +. ms a b; tot_l := !tot_l +. ms b c
  done;
  if style_profile then Printf.printf "the last cascade: %s\n" !Style.last_profile;
  if Layout.bound_on then Printf.printf "bound: %s\n" (Layout.bound_take ());
  if Sys.getenv_opt "ARIADNE_DEBUG" <> None then Printf.printf "%s\n" (Layout.take_profile ());
  let mean x = x /. float frames in
  Printf.printf "mean of %d frames: cascade %.1f ms, layout %.1f ms (%s)\n" frames (mean !tot_c) (mean !tot_l)
    (String.concat ", " (List.rev_map (fun n -> Printf.sprintf "%s %.1f" n (mean (Hashtbl.find phase_tot n))) !phase_names))
