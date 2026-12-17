(* CSS shorthands, as CSSOM sees them (CSSOM 6.6.1: a declaration block
   holds longhands; CSS Cascade 5 1.2: a shorthand sets each of its
   longhands, an omitted one to its initial value). A shorthand's value
   split into its longhands' (the cascade applies shorthands itself:
   this is for scripts: el.style, a rule's style, cssText); serialized back
   by the script side (js_prelude), from the table below.

   Those whose grammar splits simply are here: the four sides' (margin,
   padding, inset, border-width...), two values' (gap, overflow, place-*,
   the logical ones), components in any order (border-top, outline,
   list-style, text-decoration...), border, border-radius, flex. The
   others (background, font, transition, animation, grid, mask...) stay as
   written, as before. A value with var() stays as written too (its
   longhands' values are not known until it is computed). *)

type kind =
  | Box          (* 1 to 4 values: top, right, bottom, left *)
  | Pair         (* 1 or 2 values: the second the first's if absent *)
  | Any          (* components in any order (||): each to a longhand it is valid for, the others initial *)
  | Border       (* border: the four sides' as border-top's, border-image initial *)
  | Image        (* border-image: none (or a CSS-wide keyword) only *)
  | Radius       (* border-radius: 1 to 4 values [ / 1 to 4 ] *)
  | Flex         (* none | [ grow shrink? || basis ] *)

(* name, kind, longhands (in CSSOM's order) *)
let sides p s = List.map (fun side -> p ^ side ^ s) [ "top"; "right"; "bottom"; "left" ]
let table = [
  ("margin", Box, sides "margin-" "");
  ("padding", Box, sides "padding-" "");
  ("inset", Box, [ "top"; "right"; "bottom"; "left" ]);
  ("border-width", Box, sides "border-" "-width");
  ("border-style", Box, sides "border-" "-style");
  ("border-color", Box, sides "border-" "-color");
  ("scroll-margin", Box, sides "scroll-margin-" "");
  ("scroll-padding", Box, sides "scroll-padding-" "");
  ("border-radius", Radius, [ "border-top-left-radius"; "border-top-right-radius"; "border-bottom-right-radius"; "border-bottom-left-radius" ]);
  ("gap", Pair, [ "row-gap"; "column-gap" ]);
  ("grid-gap", Pair, [ "row-gap"; "column-gap" ]);
  ("overflow", Pair, [ "overflow-x"; "overflow-y" ]);
  ("overscroll-behavior", Pair, [ "overscroll-behavior-x"; "overscroll-behavior-y" ]);
  ("place-content", Pair, [ "align-content"; "justify-content" ]);
  ("place-items", Pair, [ "align-items"; "justify-items" ]);
  ("place-self", Pair, [ "align-self"; "justify-self" ]);
  ("margin-block", Pair, [ "margin-block-start"; "margin-block-end" ]);
  ("margin-inline", Pair, [ "margin-inline-start"; "margin-inline-end" ]);
  ("padding-block", Pair, [ "padding-block-start"; "padding-block-end" ]);
  ("padding-inline", Pair, [ "padding-inline-start"; "padding-inline-end" ]);
  ("inset-block", Pair, [ "inset-block-start"; "inset-block-end" ]);
  ("inset-inline", Pair, [ "inset-inline-start"; "inset-inline-end" ]);
  ("border-top", Any, [ "border-top-width"; "border-top-style"; "border-top-color" ]);
  ("border-right", Any, [ "border-right-width"; "border-right-style"; "border-right-color" ]);
  ("border-bottom", Any, [ "border-bottom-width"; "border-bottom-style"; "border-bottom-color" ]);
  ("border-left", Any, [ "border-left-width"; "border-left-style"; "border-left-color" ]);
  ("outline", Any, [ "outline-width"; "outline-style"; "outline-color" ]);
  ("column-rule", Any, [ "column-rule-width"; "column-rule-style"; "column-rule-color" ]);
  ("list-style", Any, [ "list-style-position"; "list-style-image"; "list-style-type" ]);
  ("text-decoration", Any, [ "text-decoration-line"; "text-decoration-thickness"; "text-decoration-style"; "text-decoration-color" ]);
  ("flex-flow", Any, [ "flex-direction"; "flex-wrap" ]);
  ("border", Border, sides "border-" "-width" @ sides "border-" "-style" @ sides "border-" "-color"
                     @ [ "border-image-source"; "border-image-slice"; "border-image-width"; "border-image-outset"; "border-image-repeat" ]);
  ("border-image", Image, [ "border-image-source"; "border-image-slice"; "border-image-width"; "border-image-outset"; "border-image-repeat" ]);
  ("flex", Flex, [ "flex-grow"; "flex-shrink"; "flex-basis" ]);
]

let by_name = lazy (let h = Hashtbl.create 64 in List.iter (fun (n, k, l) -> Hashtbl.replace h n (k, l)) table; h)
let find name = Hashtbl.find_opt (Lazy.force by_name) name
let longhands name = Option.map snd (find name)

(* a longhand's initial value, as written (Css_data's) *)
let initials = lazy (let h = Hashtbl.create 64 in
                     List.iter (fun (n, _, i, _, _) -> Hashtbl.replace h n i) Css_data.properties; h)
let initial name =
  match name with
  (* (where webref's text is not a value) *)
  | "column-width" -> "auto"
  | _ -> Option.value (Hashtbl.find_opt (Lazy.force initials) name) ~default:"initial"

(* a value's components: what whitespace separates at its top level *)
let components (v : Css.cv list) =
  let out = ref [] and cur = ref [] in
  let flush () = if !cur <> [] then (out := List.rev !cur :: !out; cur := []) in
  List.iter (fun (c : Css.cv) -> match c with
      | Css.Tok Css.Whitespace -> flush ()
      | Css.Tok (Css.Delim "/") -> flush (); out := [ c ] :: !out
      | c -> cur := c :: !cur) v;
  flush ();
  List.rev !out

let ser (cs : Css.cv list list) = Cssgrammar.serialize (List.concat (List.mapi (fun i c -> if i = 0 then c else Css.Tok Css.Whitespace :: c) cs))
let valid p cs = Cssgrammar.valid p (List.concat (List.mapi (fun i c -> if i = 0 then c else Css.Tok Css.Whitespace :: c) cs))
let is_slash = function [ Css.Tok (Css.Delim "/") ] -> true | _ -> false

(* 1 to 4 values to the four sides *)
let box = function
  | [ t ] -> Some [ t; t; t; t ]
  | [ t; r ] -> Some [ t; r; t; r ]
  | [ t; r; b ] -> Some [ t; r; b; r ]
  | [ t; r; b; l ] -> Some [ t; r; b; l ]
  | _ -> None

(* components in any order: each run of them to the first longhand not yet
   set that takes it (a run as long as it can be: text-decoration-line's
   "underline overline"); None if one is left *)
let any longs comps =
  let set = Hashtbl.create 4 in
  let rec go = function
    | [] -> true
    | comps ->
      let n = List.length comps in
      let take k = List.filteri (fun i _ -> i < k) comps in
      let rec try_len k =
        if k = 0 then false
        else
          let run = take k in
          match List.find_opt (fun l -> not (Hashtbl.mem set l) && valid l run) longs with
          | Some l -> Hashtbl.replace set l run; go (List.filteri (fun i _ -> i >= k) comps) || (Hashtbl.remove set l; try_len (k - 1))
          | None -> try_len (k - 1) in
      try_len n in
  if go comps then Some (List.map (fun l -> (l, match Hashtbl.find_opt set l with Some r -> ser r | None -> initial l)) longs)
  else None

let flex comps =
  let num = function [ Css.Tok (Css.Number _) ] -> true | _ -> false in
  let basis c = valid "flex-basis" [ c ] in
  let s c = ser [ c ] in
  match comps with
  | [ [ Css.Tok (Css.Ident i) ] ] when String.lowercase_ascii i = "none" -> Some [ "0"; "0"; "auto" ]
  | [ g ] when num g -> Some [ s g; "1"; "0%" ]
  | [ b ] when basis b -> Some [ "1"; "1"; s b ]
  | [ g; sh ] when num g && num sh -> Some [ s g; s sh; "0%" ]
  | [ g; b ] when num g && basis b -> Some [ s g; "1"; s b ]
  | [ b; g ] when num g && basis b -> Some [ s g; "1"; s b ]
  | [ g; sh; b ] when num g && num sh && basis b -> Some [ s g; s sh; s b ]
  | [ b; g; sh ] when num g && num sh && basis b -> Some [ s g; s sh; s b ]
  | _ -> None

(* [name]'s longhands and their values for [v] (valid for [name]); None:
   not split (not a shorthand here, a substitution in it, a value this
   cannot split): kept as written *)
let expand name (v : Css.cv list) =
  match find name with
  | None -> None
  | Some _ when Cssgrammar.has_substitution v -> None
  | Some (kind, longs) ->
    let comps = components (Css.trim v) in
    let wide = match comps with
      | [ [ Css.Tok (Css.Ident i) ] ] when List.mem (String.lowercase_ascii i) Cssgrammar.css_wide -> Some (String.lowercase_ascii i)
      | _ -> None in
    match wide with
    | Some w -> Some (List.map (fun l -> (l, w)) longs)
    | None ->
      let zip vals = if List.length vals = List.length longs then Some (List.combine longs vals) else None in
      match kind with
      | Box -> Option.bind (box (List.map (fun c -> ser [ c ]) comps)) zip
      | Pair ->
        (* (each value one or more components: "first baseline", "safe center") *)
        let n = List.length comps in
        let a = List.nth longs 0 and b = List.nth longs 1 in
        let split k = (List.filteri (fun i _ -> i < k) comps, List.filteri (fun i _ -> i >= k) comps) in
        if valid a comps && (name <> "place-content" || valid b comps) then
          Some [ (a, ser comps); (b, ser comps) ]
        else if name = "place-content" && valid a comps then
          (* (a baseline alignment, justify-content's start: CSS Align 3) *)
          Some [ (a, ser comps); (b, "start") ]
        else
          let rec go k =
            if k >= n then None
            else let x, y = split k in
              if valid a x && valid b y then Some [ (a, ser x); (b, ser y) ] else go (k + 1) in
          go 1
      | Any -> any longs comps
      | Border ->
        (match any [ "border-top-width"; "border-top-style"; "border-top-color" ] comps with
         | Some [ (_, w); (_, s); (_, c) ] ->
           zip ([ w; w; w; w; s; s; s; s; c; c; c; c ]
                @ List.map initial [ "border-image-source"; "border-image-slice"; "border-image-width"; "border-image-outset"; "border-image-repeat" ])
         | _ -> None)
      | Image ->
        (match comps with
         | [ [ Css.Tok (Css.Ident i) ] ] when String.lowercase_ascii i = "none" -> zip (List.map initial longs)
         | _ -> None)
      | Radius ->
        let rec cut acc = function
          | c :: r when is_slash c -> (List.rev acc, Some r)
          | c :: r -> cut (c :: acc) r
          | [] -> (List.rev acc, None) in
        let h, v = cut [] comps in
        (match box (List.map (fun c -> ser [ c ]) h), Option.map (fun v -> box (List.map (fun c -> ser [ c ]) v)) v with
         | Some hs, None -> zip hs
         | Some hs, Some (Some vs) -> zip (List.map2 (fun a b -> if a = b then a else a ^ " " ^ b) hs vs)
         | _ -> None)
      | Flex -> Option.bind (flex comps) zip

(* the table for the script side: [[name, kind, [longhand, initial]...]...] *)
let json () =
  let str s = "\"" ^ String.concat "\\\"" (String.split_on_char '"' s) ^ "\"" in
  let kind = function Box -> "box" | Pair -> "pair" | Any -> "any" | Border -> "border" | Image -> "image" | Radius -> "radius" | Flex -> "flex" in
  "[" ^ String.concat "," (List.map (fun (n, k, l) ->
      Printf.sprintf "[%s,%s,[%s]]" (str n) (str (kind k))
        (String.concat "," (List.map (fun x -> Printf.sprintf "[%s,%s]" (str x) (str (initial x))) l))) table) ^ "]"
