(* the declarations of style sheets that Cssgrammar finds invalid, one a
   line (a check of the grammar against real sheets, by hand):
     cssvalid.byte FILE.css... *)
let rec decls_of (rules : Css.rule list) =
  List.concat_map (function
      | Css.Style { decls; _ } -> decls
      | Css.At { block = Some b; name; _ } when List.mem (String.lowercase_ascii name) [ "media"; "supports"; "layer"; "container"; "scope"; "document" ] ->
        decls_of (Css.block_rules b)
      | Css.At _ -> []) rules

let () =
  let total = ref 0 and bad = ref 0 in
  for i = 1 to Array.length Sys.argv - 1 do
    let text = In_channel.with_open_bin Sys.argv.(i) In_channel.input_all in
    List.iter (fun (d : Css.decl) ->
        incr total;
        if not (Cssgrammar.valid d.name d.value) then begin
          incr bad;
          Printf.printf "%s: %s\n" d.name (Css.to_string d.value)
        end) (decls_of (Css.parse_stylesheet text))
  done;
  Printf.eprintf "%d of %d declarations invalid\n" !bad !total
