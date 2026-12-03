(* A CSS animation's frames timed on the host (mynos-3a9g.83): a page
   styled and laid out once, then, at each frame, its animated elements
   restyled alone and the page laid out again with the last layout's
   cache, as the window does at each tick of a running animation. The
   mean of each step and of the layout's phases.
     anim_bench FILE.html [FRAMES]   (make -C ariadne tests/anim_bench.byte)
   The page's <style> sheets count. BENCH_STYLE_PROFILE=1: the cascade's
   own profile too (it slows it); ARIADNE_LAYOUT_CHECK=1: each layout
   compared with a whole one, a difference told. *)

let now = Unix.gettimeofday
let ms a b = (b -. a) *. 1000.

let () =
  let file = Sys.argv.(1) in
  let frames = if Array.length Sys.argv > 2 then int_of_string Sys.argv.(2) else 20 in
  let width = 878 and height = 600 in
  let text = snd (Encoding.to_utf8 (In_channel.with_open_bin file In_channel.input_all)) in
  let doc = Html.parse text in
  let sheets = List.concat_map (function
      | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
      | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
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
  Printf.printf "%s: %d nodes; first: cascade %.0f ms, layout %.0f ms (%d items)\n%!"
    (Filename.basename file) (Dom.count doc) (ms t0 t1) (ms t1 t2) (Array.length p.Layout.items);
  let styles = ref styles and tot_c = ref 0. and tot_l = ref 0. in
  let phase_tot : (string, float) Hashtbl.t = Hashtbl.create 8 and phase_names = ref [] in
  for _ = 1 to frames do
    Unix.sleepf 0.05;
    let roots = Hashtbl.create 4 in
    List.iter (fun (n : Dom.node) -> Hashtbl.replace roots n.id n) (Style.running_animations doc);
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
    let changed = Hashtbl.create 4 in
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
  let mean x = x /. float frames in
  Printf.printf "mean of %d frames: cascade %.1f ms, layout %.1f ms (%s)\n" frames (mean !tot_c) (mean !tot_l)
    (String.concat ", " (List.rev_map (fun n -> Printf.sprintf "%s %.1f" n (mean (Hashtbl.find phase_tot n))) !phase_names))
