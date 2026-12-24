(* How the core's stages scale over OCaml 5 domains (mynos-3a9g.70, step 0):
   the same work (a saved page's sheets parsed, its cascade, its layout)
   run in D domains at once, each on its own copy, for D = 1 .. MAX. With
   D processors free and nothing shared, D domains take the time of one;
   what they lose is the minor collections (every domain stopped together)
   and the locks they share (Fonts', Style's).
   Then the realistic split: the page's sheets parsed by D domains between
   them, against one.
     parbench [--max D] [--repeat R] DIR...   (make -C ariadne tests/parbench.byte)
   DIR holds page.html and its linked sheets, NN.css, in order. *)

let read f = In_channel.with_open_bin f In_channel.input_all

let now = Unix.gettimeofday

(* D domains, each running [work i], started together; the wall time *)
let run_domains d work =
  let ready = Atomic.make 0 and go = Atomic.make false in
  let ds = List.init d (fun i -> Domain.spawn (fun () ->
      Atomic.incr ready;
      while not (Atomic.get go) do Domain.cpu_relax () done;
      work i)) in
  while Atomic.get ready < d do Domain.cpu_relax () done;
  let t0 = now () in
  Atomic.set go true;
  List.iter Domain.join ds;
  now () -. t0

let minors () = (Gc.quick_stat ()).Gc.minor_collections

let () =
  let max_d = ref 3 and repeat = ref 1 and dirs = ref [] in
  Arg.parse [ "--max", Arg.Set_int max_d, "D  domains at most (3)";
              "--repeat", Arg.Set_int repeat, "R  each domain's work done R times (1)" ]
    (fun d -> dirs := d :: !dirs) "parbench [--max D] [--repeat R] DIR...";
  Printf.printf "parbench: %d processors (recommended domains), OCAMLRUNPARAM=%s\n%!"
    (Domain.recommended_domain_count ()) (Option.value (Sys.getenv_opt "OCAMLRUNPARAM") ~default:"");
  List.iter (fun dir ->
      let html = read (Filename.concat dir "page.html") in
      let css = List.sort compare (List.filter (fun f -> Filename.check_suffix f ".css") (Array.to_list (Sys.readdir dir))) in
      let css_texts = List.map (fun f -> read (Filename.concat dir f)) css in
      let parse_doc () = Html.parse (snd (Encoding.to_utf8 html)) in
      let doc0 = parse_doc () in
      let inline = List.filter_map (function
          | Style.Inline_sheet (t, media) -> Some (t, media) | _ -> None) (Style.sources doc0) in
      let texts = List.map (fun t -> (t, None)) css_texts @ inline in
      let parse_sheets l = List.map (fun (t, media) -> Style.parse_sheet ?media t) l in
      let sheets = parse_sheets texts in
      let rules = List.fold_left (fun a (s : Style.sheet) -> a + List.length s.rules) 0 sheets in
      Printf.printf "%s: %d bytes, %d nodes; %d sheets (%d bytes), %d rules\n%!" (Filename.basename dir)
        (String.length html) (Dom.count doc0) (List.length texts)
        (List.fold_left (fun a (t, _) -> a + String.length t) 0 texts) rules;
      (* each domain's own copies, made here (the node ids from one counter) *)
      let docs = Array.init !max_d (fun _ -> parse_doc ()) in
      let styles = Array.map (fun doc -> Style.compute ~width:866 ~height:600 sheets doc) docs in
      (* the cascade in parts (Par) against the whole, element by element *)
      let cascade ~parts doc =
        let saved = !Style.par_min in
        Style.par_min := (if parts then 1 else max_int);
        let st = Style.compute ~width:866 ~height:600 sheets doc in
        Style.par_min := saved; st in
      let whole = cascade ~parts:false docs.(0) in
      let t0 = now () in
      let parted = cascade ~parts:true docs.(0) in
      let t_parted = now () -. t0 in
      let t0 = now () in
      ignore (cascade ~parts:false docs.(0));
      let t_whole = now () -. t0 in
      let differ = ref 0 and missing = ref 0 in
      Style.ST.iter (fun id (a : Style.t) -> match Style.ST.find_opt parted.Style.table id with
          | Some b -> if a <> b then incr differ
          | None -> incr missing) whole.Style.table;
      let pd = ref 0 in
      Style.SP.iter (fun k (a, ta) -> match Style.SP.find_opt parted.Style.pseudos k with
          | Some (b, tb) when a = b && ta = tb -> () | _ -> incr pd) whole.Style.pseudos;
      Printf.printf "  cascade in %d parts (%d workers): %.0f ms, whole %.0f ms; %d styles, %d differ, %d missing, %d extra; pseudos %d differ%s\n%!"
        !Style.last_parts (Par.workers ()) (t_parted *. 1000.) (t_whole *. 1000.) (Style.ST.length whole.Style.table) !differ !missing
        (Style.ST.length parted.Style.table - Style.ST.length whole.Style.table) !pd
        (if !differ + !missing + !pd = 0 && Style.ST.length parted.Style.table = Style.ST.length whole.Style.table then "" else "  MISMATCH");
      let image _ = Some (100, 100) in
      (* the layout with the worker domains (measuring ahead) against without *)
      let lay () = Layout.dump (Layout.layout ~image ~width:866 ~height:600 styles.(0) docs.(0)) in
      (* (a first one for the fonts' caches; then each twice, in turn, the best) *)
      ignore (lay ());
      let run seq = Par.sequential := seq; let t0 = now () in let d = lay () in Par.sequential := false; (d, now () -. t0) in
      let alone, a1 = run true in
      let shared, s1 = run false in
      let _, a2 = run true in
      let _, s2 = run false in
      let t_alone = Float.min a1 a2 and t_shared = Float.min s1 s2 in
      Printf.printf "  layout with %d workers: %.0f ms, alone %.0f ms; dumps %s (%d bytes)\n%!" (Par.workers ())
        (t_shared *. 1000.) (t_alone *. 1000.) (if alone = shared then "equal" else "DIFFER") (String.length alone);
      let stages = [
        ("css", fun _ -> ignore (parse_sheets texts));
        ("cascade", fun i -> ignore (Style.compute ~width:866 ~height:600 sheets docs.(i)));
        ("layout", fun i -> ignore (Layout.layout ~image ~width:866 ~height:600 styles.(i) docs.(i))) ] in
      List.iter (fun (name, work) ->
          let work i = for _ = 1 to !repeat do work i done in
          let base = ref 0. in
          for d = 1 to !max_d do
            Gc.full_major ();
            let m0 = minors () in
            let t = run_domains d work in
            if d = 1 then base := t;
            Printf.printf "  %-8s %d domain%s at once: %6.0f ms  (%.2fx the work of one in %.2fx its time; %d minor GCs)\n%!"
              name d (if d = 1 then " " else "s") (t *. 1000.) (float d) (t /. !base) (minors () - m0)
          done) stages;
      (* one page's sheets shared out: the biggest first, to the least loaded *)
      let sorted = List.sort (fun (a, _) (b, _) -> compare (String.length b) (String.length a)) texts in
      let base = ref 0. in
      for d = 1 to !max_d do
        let parts = Array.make d [] and load = Array.make d 0 in
        List.iter (fun ((t, _) as s) ->
            let k = ref 0 in
            Array.iteri (fun i l -> if l < load.(!k) then k := i) load;
            parts.(!k) <- s :: parts.(!k); load.(!k) <- load.(!k) + String.length t) sorted;
        Gc.full_major ();
        let t = run_domains d (fun i -> for _ = 1 to !repeat do ignore (parse_sheets parts.(i)) done) in
        if d = 1 then base := t;
        Printf.printf "  sheets shared by %d: %6.0f ms  (%.2fx faster; the largest part %d of %d bytes)\n%!"
          d (t *. 1000.) (!base /. t) (Array.fold_left max 0 load) (Array.fold_left ( + ) 0 load)
      done) (List.rev !dirs)
