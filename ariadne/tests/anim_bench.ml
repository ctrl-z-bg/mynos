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
