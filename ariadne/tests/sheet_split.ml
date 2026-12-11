(* A large sheet parsed whole and in parts (Style.split_parse, in the
   worker domains): the same rules, faces and keyframes, in the same order;
   both timed.   ocamlrun tests/sheet_split.byte FILE.css... *)
let now = Unix.gettimeofday
let () =
  Style.prepare ();
  let bad = ref 0 in
  for i = 1 to Array.length Sys.argv - 1 do
    let f = Sys.argv.(i) in
    let text = In_channel.with_open_bin f In_channel.input_all in
    let parse min = Style.split_min := min; let t = now () in
      let s = Style.parse_sheet_unnumbered ~base:"https://example.com/" text in (s, now () -. t) in
    let w, tw = parse max_int and p, tp = parse 0 in
    let same = w.Style.rules = p.Style.rules && w.faces = p.faces && w.keyframes = p.keyframes && w.imports = p.imports in
    if not same then incr bad;
    Printf.printf "%s: %d bytes, %d rules; whole %.0f ms, in parts %.0f ms (%d domains); %s\n%!" (Filename.basename f)
      (String.length text) (List.length w.rules) (tw *. 1000.) (tp *. 1000.) (Par.workers () + 1) (if same then "the same" else "DIFFERENT")
  done;
  exit (if !bad = 0 then 0 else 1)
