(* A sheet a script grows (insertRule) parsed again at each change, timed
   (mynos-3a9g.89): a synthetic atomic sheet (react-native-web's, as
   bsky.app's: 450 KB), then a rule added, parsed again (the rules' kept
   parses); and its parts.   ocamlrun tests/sheet_bench.byte [RULES] *)
let now = Unix.gettimeofday
let () =
  let n = try int_of_string Sys.argv.(1) with _ -> 8000 in
  let rule i = Printf.sprintf ".r-%06x{display:flex;flex-direction:column;align-items:stretch;margin:%dpx}" (i * 7919) (i mod 9) in
  let text = String.concat "\n" (List.init n rule) in
  let t ms f = let a = now () in let r = f () in Printf.printf "%-34s %6.1f ms\n%!" ms ((now () -. a) *. 1000.); r in
  Printf.printf "%d rules, %d bytes\n" n (String.length text);
  ignore (t "parsed whole" (fun () -> Style.flatten ~origin:Style.Author ~media:[] (Css.parse_stylesheet text)));
  ignore (t "split" (fun () -> Style.split_rules text));
  ignore (t "first (rule by rule)" (fun () -> Style.parse_sheet_unnumbered ~memo:true text));
  let text2 = text ^ "\n" ^ rule (n + 1) in
  ignore (t "again, a rule added" (fun () -> Style.parse_sheet_unnumbered ~memo:true text2));
  ignore (t "again, a rule added (2)" (fun () -> Style.parse_sheet_unnumbered ~memo:true (text2 ^ "\n" ^ rule (n + 2))))
