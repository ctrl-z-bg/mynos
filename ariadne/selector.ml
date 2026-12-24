(* Selectors Level 4, as far as Ariadne needs them: parsed from CSS
   component values (Css), matched right to left against Dom elements, with
   their specificity and the key the cascade indexes rules by.

   Dynamic pseudo-classes (:hover, :focus, :visited...) are valid and never
   match yet. A selector with a pseudo-element (::before...) is valid but
   applies to no element, until generated content exists. An unknown
   pseudo-class or pseudo-element makes the selector invalid, and its rule
   is dropped, as the specification says. *)

open Css

type attr_op = Exists | Equals | Includes | Dash | Prefix | Suffix | Substring

type simple =
  | Universal
  | Type of string                         (* lower case *)
  | Id of string
  | Class of string
  | Attr of string * attr_op * string * bool   (* name (lower case), op, value, case-insensitive *)
  | Root | First_child | Last_child | Only_child
  | First_of_type | Last_of_type | Only_of_type
  | Nth_child of int * int * complex list option * bool   (* a, b, "of S", from the end *)
  | Nth_of_type of int * int * bool
  | Not of complex list
  | Is of complex list                     (* :is :matches :any *)
  | Where of complex list
  | Has of (combinator * complex) list
  | Empty | Link | Any_link | Visited | Checked | Disabled | Enabled | Defined | Focus | Focus_within | Focus_visible
  | Hover                     (* the element under the pointer or its ancestor (Nodes.hovered) *)
  | Popover_open
  | Modal                     (* a dialog shown modal (Nodes.dialog_modal) *)
  | Fullscreen                (* an element fullscreen (Nodes.fullscreen) *)
  | Host of complex list option            (* :host, :host(S): the shadow host, as its tree's rules see it *)
  | Never                                  (* :hover, :focus...: no state yet *)
  | Anchor                                 (* :has's subject, while it is matched *)
  | Scope                                  (* :scope: the scoping root (querySelector's, matches' element), else :root *)
  | Pseudo_element of string

and combinator = Descendant | Child | Next | Subsequent

(* compounds left to right; combs.(i) is between compounds i and i + 1 *)
and complex = { comps : simple list array; combs : combinator array }

exception Invalid

(* ---- parsing ---- *)

let lower = String.lowercase_ascii

(* An+B, from its text ("2n+1", "odd", "-n + 3") *)
let parse_anb text =
  let t = lower (String.concat "" (String.split_on_char ' ' text)) in
  match t with
  | "odd" -> (2, 1)
  | "even" -> (2, 0)
  | _ ->
    match String.index_opt t 'n' with
    | None -> (match int_of_string_opt t with Some b -> (0, b) | None -> raise Invalid)
    | Some i ->
      let a = match String.sub t 0 i with
        | "" | "+" -> 1 | "-" -> -1
        | s -> (match int_of_string_opt s with Some a -> a | None -> raise Invalid) in
      let rest = String.sub t (i + 1) (String.length t - i - 1) in
      let b = if rest = "" then 0
        else match int_of_string_opt (if rest.[0] = '+' then String.sub rest 1 (String.length rest - 1) else rest) with
          | Some b -> b | None -> raise Invalid in
      (a, b)

let rec parse_complex_list ?(forgiving = false) (cvs : cv list) : complex list =
  (* split at top-level commas *)
  let rec split acc cur = function
    | [] -> List.rev (List.rev cur :: acc)
    | Tok Comma :: r -> split (List.rev cur :: acc) [] r
    | c :: r -> split acc (c :: cur) r in
  let parts = split [] [] cvs in
  if forgiving then List.filter_map (fun p -> try Some (parse_complex p) with Invalid -> None) parts
  else List.map parse_complex parts

and parse_complex (cvs : cv list) : complex =
  let cvs = Css.trim cvs in
  if cvs = [] then raise Invalid;
  let comps = ref [] and combs = ref [] and cur = ref [] in
  let pending = ref None in       (* a combinator read, waiting for its compound *)
  let push_simple s =
    (match !pending with
     | Some c ->
       if !cur = [] && !comps = [] then raise Invalid;
       if !cur <> [] then (comps := List.rev !cur :: !comps; cur := []);
       combs := c :: !combs; pending := None
     | None -> ());
    cur := s :: !cur in
  let combinator c =
    if !cur = [] && !pending = None then raise Invalid;
    (match !pending with Some Descendant | None -> pending := Some c | Some _ -> raise Invalid) in
  let rec go = function
    | [] -> ()
    | Tok Whitespace :: r ->
      if !cur <> [] && !pending = None then pending := Some Descendant;
      go r
    | Tok (Delim ">") :: r -> combinator Child; go r
    | Tok (Delim "+") :: r -> combinator Next; go r
    | Tok (Delim "~") :: r -> combinator Subsequent; go r
    | Tok (Delim "*") :: r -> push_simple Universal; go r
    | Tok (Ident name) :: r -> push_simple (Type (lower name)); go r
    | Tok (Hash (id, true)) :: r -> push_simple (Id id); go r
    | Tok (Delim ".") :: Tok (Ident c) :: r -> push_simple (Class c); go r
    | Block ('[', inner) :: r -> push_simple (attribute inner); go r
    | Tok Colon :: Tok Colon :: Tok (Ident pe) :: r -> push_simple (pseudo_element (lower pe)); go r
    | Tok Colon :: Tok (Ident pc) :: r -> push_simple (pseudo_class (lower pc)); go r
    | Tok Colon :: Func (f, args) :: r -> push_simple (pseudo_function f args); go r
    | _ -> raise Invalid in
  go cvs;
  if !pending <> None && !pending <> Some Descendant then raise Invalid;
  if !cur = [] then raise Invalid;
  comps := List.rev !cur :: !comps;
  { comps = Array.of_list (List.rev !comps); combs = Array.of_list (List.rev !combs) }

and attribute inner =
  match List.filter (fun c -> c <> Tok Whitespace) inner with
  | [ Tok (Ident name) ] -> Attr (lower name, Exists, "", false)
  | Tok (Ident name) :: rest ->
    let op, rest = match rest with
      | Tok (Delim "=") :: r -> (Equals, r)
      | Tok (Delim d) :: Tok (Delim "=") :: r ->
        ((match d with "~" -> Includes | "|" -> Dash | "^" -> Prefix | "$" -> Suffix
                     | "*" -> Substring | _ -> raise Invalid), r)
      | _ -> raise Invalid in
    let value, rest = match rest with
      | Tok (Ident v) :: r | Tok (String v) :: r -> (v, r)
      | _ -> raise Invalid in
    let ci = match rest with
      | [] -> false
      | [ Tok (Ident f) ] when lower f = "i" -> true
      | [ Tok (Ident f) ] when lower f = "s" -> false
      | _ -> raise Invalid in
    Attr (lower name, op, (if ci then lower value else value), ci)
  | _ -> raise Invalid

and pseudo_element = function
  | "before" | "after" | "marker" | "placeholder" | "selection" | "first-line" | "first-letter"
  | "backdrop" | "file-selector-button" | "cue" | "target-text" | "spelling-error"
  | "grammar-error" as p -> Pseudo_element p
  | _ -> raise Invalid

and pseudo_class = function
  | "root" -> Root
  | "first-child" -> First_child | "last-child" -> Last_child | "only-child" -> Only_child
  | "first-of-type" -> First_of_type | "last-of-type" -> Last_of_type | "only-of-type" -> Only_of_type
  | "empty" -> Empty
  | "link" -> Link | "any-link" -> Any_link | "visited" -> Visited
  | "checked" -> Checked
  | "disabled" -> Disabled | "enabled" -> Enabled
  | "defined" -> Defined
  | "focus" -> Focus | "focus-within" -> Focus_within | "focus-visible" -> Focus_visible
  | "scope" -> Scope
  | "host" -> Host None
  | "hover" -> Hover
  | "active" | "target"
  | "target-within" | "placeholder-shown" | "autofill" | "invalid" | "valid" | "user-invalid"
  | "user-valid" | "required" | "optional" | "read-only" | "read-write" | "indeterminate" -> Never
  | "popover-open" -> Popover_open
  | "modal" -> Modal
  | "fullscreen" -> Fullscreen
  | "default" | "in-range" | "out-of-range"
  | "playing" | "paused" | "open" | "closed" | "picture-in-picture" | "blank" | "current"
  | "past" | "future" | "local-link" | "muted" | "seeking" | "buffering" | "stalled"
  | "volume-locked" -> Never
  (* the old single-colon pseudo-elements *)
  | "before" | "after" | "first-line" | "first-letter" as p -> Pseudo_element p
  | _ -> raise Invalid

and pseudo_function f args =
  match f with
  | "not" -> Not (parse_complex_list args)
  | "is" | "matches" | "-webkit-any" | "-moz-any" -> Is (parse_complex_list ~forgiving:true args)
  | "where" -> Where (parse_complex_list ~forgiving:true args)
  | "has" -> Has (relative_list args)
  | "nth-child" | "nth-last-child" ->
    (* "An+B" or "An+B of S" *)
    let rec split acc = function
      | Tok Whitespace :: Tok (Ident o) :: r when lower o = "of" -> (List.rev acc, Some r)
      | c :: r -> split (c :: acc) r
      | [] -> (List.rev acc, None) in
    let anb, of_s = split [] args in
    let a, b = parse_anb (Css.to_string anb) in
    Nth_child (a, b, Option.map parse_complex_list of_s, f = "nth-last-child")
  | "nth-of-type" | "nth-last-of-type" ->
    let a, b = parse_anb (Css.to_string args) in
    Nth_of_type (a, b, f = "nth-last-of-type")
  | "host" -> Host (Some (parse_complex_list args))
  | "lang" | "dir" | "host-context" | "state" -> Never
  | _ -> raise Invalid

(* :has's relative selectors: "> a", "+ b", "c" (a descendant) *)
and relative_list args =
  let rec split acc cur = function
    | [] -> List.rev (List.rev cur :: acc)
    | Tok Comma :: r -> split (List.rev cur :: acc) [] r
    | c :: r -> split acc (c :: cur) r in
  List.filter_map (fun part ->
      try
        match Css.trim part with
        | Tok (Delim ">") :: r -> Some (Child, parse_complex r)
        | Tok (Delim "+") :: r -> Some (Next, parse_complex r)
        | Tok (Delim "~") :: r -> Some (Subsequent, parse_complex r)
        | r -> Some (Descendant, parse_complex r)
      with Invalid -> None) (split [] [] args)

let parse_list cvs = try Some (parse_complex_list cvs) with Invalid -> None

(* ---- specificity: ids, classes and the like, types; as one number ---- *)

let rec specificity (c : complex) =
  Array.fold_left (fun acc comp -> acc + List.fold_left (fun a s -> a + simple_spec s) 0 comp) 0 c.comps

and simple_spec = function
  | Universal | Where _ | Anchor -> 0
  | Type _ | Pseudo_element _ -> 1
  | Id _ -> 10000
  | Not l | Is l -> max_spec l
  | Has l -> max_spec (List.map snd l)
  | Nth_child (_, _, Some l, _) -> 100 + max_spec l
  | _ -> 100

and max_spec l = List.fold_left (fun m c -> max m (specificity c)) 0 l

(* ---- the key a rule is indexed by: its rightmost compound's best part ---- *)

type key = K_id of string | K_class of string | K_tag of string | K_any

let key (c : complex) =
  let last = c.comps.(Array.length c.comps - 1) in
  match List.find_map (function Id i -> Some (K_id i) | _ -> None) last with
  | Some k -> k
  | None ->
    match List.find_map (function Class cl -> Some (K_class cl) | _ -> None) last with
    | Some k -> k
    | None -> match List.find_map (function Type t -> Some (K_tag t) | _ -> None) last with
      | Some k -> k
      | None -> K_any

(* the keys the cascade files a rule by (Style.build_index): Selector.key's,
   and for a subject with no id, class or type, an attribute's name it
   needs; else those of an :is() or :where() in it whose every selector's
   subject has one (the rule may match an element that has one of them
   alone). [] (any element): none such, a :not(), :has(), a state's
   pseudo-class, a structural one, * alone; or an :is() of none *)
type ikey = I_id of string | I_class of string | I_tag of string | I_attr of string

let rec compound_keys (comp : simple list) =
  match List.find_map (function Id i -> Some (I_id i) | _ -> None) comp with
  | Some k -> [ k ]
  | None ->
    match List.find_map (function Class cl -> Some (I_class cl) | _ -> None) comp with
    | Some k -> [ k ]
    | None ->
      match List.find_map (function Type t -> Some (I_tag t) | _ -> None) comp with
      | Some k -> [ k ]
      | None ->
        match List.find_map (function Attr (a, _, _, _) -> Some (I_attr a) | _ -> None) comp with
        | Some k -> [ k ]
        | None ->
          (* (each :is() or :where() tried: the first whose every branch is keyed) *)
          let branches l =
            let ks = List.map (fun (c : complex) -> compound_keys c.comps.(Array.length c.comps - 1)) l in
            if l <> [] && List.for_all (fun k -> k <> []) ks then Some (List.sort_uniq compare (List.concat ks)) else None in
          Option.value ~default:[] (List.find_map (function Is l | Where l -> branches l | _ -> None) comp)

let index_keys (c : complex) = compound_keys c.comps.(Array.length c.comps - 1)

(* the keys as the invalidation sets name them: "i:", "c:", "t:", "a:" *)
let key_name = function I_id k -> "i:" ^ k | I_class k -> "c:" ^ k | I_tag t -> "t:" ^ t | I_attr a -> "a:" ^ a

(* the ancestor filter's keys: the tags, classes and ids that an element's
   ancestors must have for the selector to match it ("#id", ".class",
   "tag"); taken from the compounds joined to the right by a descendant or
   child combinator *)
(* a selector with :has() in it (an element's style then hangs on its
   descendants and later siblings: no restyle of a part) *)
let rec uses_has (c : complex) =
  Array.exists (List.exists (function
      | Has _ -> true
      | Not l | Is l | Where l | Nth_child (_, _, Some l, _) -> List.exists uses_has l
      | _ -> false)) c.comps

(* each :has() of a selector: the keys of its anchor (the element it is
   on: a class "c:", an id "i:", a type "t:"; None: it may be any), and
   the keys of what it looks for, its argument's subjects (None: its match
   may change otherwise than by such an element in a change's subtree: a
   sibling combinator, a structural pseudo-class, a subject without keys,
   a :has() within). Style's rechecks of a change's ancestors; and the
   elements a flipped one restyles, beside its anchor itself: in a
   compound before a combinator (.a:has(.on) .z), the anchor's subtree or
   its later siblings', those the rule's subject may be *)
type has_use = {
  h_anchor : string list option;   (* its anchor's keys (None: any element) *)
  h_arg : string list option;      (* its argument's subjects' keys (None: any change may flip it) *)
  h_sib : bool;                    (* its anchor may be an earlier sibling of a change's ancestor or of the change *)
  h_ctx : string list;             (* the keys its anchor's ancestors must have (the compounds before it, joined to it by descendant or child combinators) *)
  h_where : int;                   (* what its match restyles: 1 the anchor, 2 its subtree, 4 its later siblings and theirs, 8 its parent's subtree *)
  h_reads : string list option;    (* the keys its argument reads anywhere ("a:" an attribute's name; None: it may read more, a state, a place) *)
  h_targets : (string, unit) Hashtbl.t option; (* the rule's subject's keys (index_keys, one of them needed; None: any element) *)
}

let has_uses (c : complex) =
  let keys comp = List.filter_map (function
      | Class k -> Some ("c:" ^ k) | Id k -> Some ("i:" ^ k) | Type t -> Some ("t:" ^ t) | _ -> None) comp in
  let opt = function [] -> None | l -> Some l in
  let rec plain_simple = function
    | Universal | Type _ | Id _ | Class _ | Attr _ -> true
    | Not l | Is l | Where l -> List.for_all (fun (x : complex) -> Array.length x.comps = 1 && List.for_all plain_simple x.comps.(0)) l
    | _ -> false in
  let plain (x : complex) =
    Array.for_all (fun cb -> cb = Descendant || cb = Child) x.combs && Array.for_all (List.for_all plain_simple) x.comps in
  let arg l =
    if List.for_all (fun (comb, (x : complex)) -> (comb = Descendant || comb = Child) && plain x) l then
      (* (each argument's subject needs one of its keys: any of them) *)
      let ks = List.map (fun (_, (x : complex)) -> keys x.comps.(Array.length x.comps - 1)) l in
      if List.exists (fun k -> k = []) ks then None else Some (List.concat ks)
    else None in
  (* (every key an argument reads, in any of its compounds: a class, id,
     type or attribute name changed elsewhere does not change its match;
     nor do :hover's, the focus' (their own changes, Style's), the tree's
     places (an insertion's walk). None: one whose match may hang on an
     attribute otherwise (:checked, :disabled, :link...) or a :has()) *)
  let reads l =
    let exception Any in
    let rec simple = function
      | Class k -> [ "c:" ^ k ] | Id k -> [ "i:" ^ k ] | Type t -> [ "t:" ^ t ] | Attr (a, _, _, _) -> [ "a:" ^ a ]
      | Universal | Root | First_child | Last_child | Only_child | First_of_type | Last_of_type | Only_of_type
      | Nth_child (_, _, None, _) | Nth_of_type _ | Empty | Hover | Never
      | Anchor | Pseudo_element _ -> []
      (* (the focus as the attributes Dom_api's setFocus tells, features') *)
      | Focus | Focus_visible -> [ "a::focus" ] | Focus_within -> [ "a::focus-within" ]
      | Not l | Is l | Where l | Nth_child (_, _, Some l, _) -> List.concat_map complex l
      | _ -> raise Any
    and complex (x : complex) = List.concat_map (List.concat_map simple) (Array.to_list x.comps) in
    try Some (List.sort_uniq compare (List.concat_map (fun (_, x) -> complex x) l)) with Any -> None in
  let out = ref [] in
  let targets = match index_keys c with
    | [] -> None
    | ks -> let t = Hashtbl.create 4 in List.iter (fun k -> Hashtbl.replace t (key_name k) ()) ks; Some t in
  let rec in_comp ~anchor ~subject ~ctx ~where comp =
    List.iter (function
        | Has l ->
          (* (its anchor an ancestor of the change, or an earlier sibling
             of one if its argument begins with + or ~) *)
          let sib = List.exists (fun (cb, _) -> cb = Next || cb = Subsequent) l in
          out := { h_anchor = anchor; h_arg = arg l; h_sib = sib; h_ctx = (if subject then ctx else []);
                   h_where = where; h_targets = targets; h_reads = reads l } :: !out
        | (Not l | Is l | Where l | Nth_child (_, _, Some l, _)) as s ->
          let nth = match s with Nth_child _ -> true | _ -> false in
          List.iter (fun (x : complex) ->
              (* (within a :not() of one compound: the same anchor and
                 place; else any element's, restyling its subtree and later
                 siblings' (what follows it in the selector within, and
                 after: below or after it). Within :nth-child(of): its
                 siblings', their parent's subtree) *)
              let one = Array.length x.comps = 1 in
              let anchor = if one then anchor else None in
              let where = if nth then 8 else if one then where else where lor 7 in
              Array.iter (in_comp ~anchor ~subject:(subject && one && not nth) ~ctx ~where) x.comps) l
        | _ -> ()) comp in
  let n = Array.length c.comps in
  (* (the keys of the compounds before the subject joined to it, or to one
     of its ancestors, by a descendant or child combinator: its ancestors') *)
  let ctx = List.concat (List.filteri (fun j _ -> j < n - 1 && (c.combs.(j) = Descendant || c.combs.(j) = Child))
                           (Array.to_list (Array.map keys c.comps))) in
  Array.iteri (fun i comp ->
      let where = if i = n - 1 then 1 else (match c.combs.(i) with Descendant | Child -> 2 | Next | Subsequent -> 4) in
      in_comp ~anchor:(opt (keys comp)) ~subject:(i = n - 1) ~ctx ~where comp) c.comps;
  !out

(* where :hover sits in a selector (the elements a change of the hovered
   element may restyle): 1 its subject, 2 before a descendant or child
   combinator (the subtree), 4 before a sibling combinator (later
   siblings); within :is(), :not(), :has()...: anywhere (7); 0 none *)
(* an element :any-link matches: a or area with an href *)
let is_link (n : Dom.node) = (Dom.is_html n "a" || Dom.is_html n "area") && Dom.attr n "href" <> None

(* a selector :link or :visited sit in: its matches differ for a visited
   link (the cascade's colour pass tests only these again) *)
let rec visited_in (c : complex) = Array.exists (List.exists visited_simple) c.comps
and visited_simple = function
  | Link | Visited -> true
  | Not l | Is l | Where l | Nth_child (_, _, Some l, _) | Host (Some l) -> List.exists visited_in l
  | Has l -> List.exists (fun (_, c) -> visited_in c) l
  | _ -> false

let rec hover_in (c : complex) = Array.exists (List.exists hover_simple) c.comps
and hover_simple = function
  | Hover -> true
  | Not l | Is l | Where l | Nth_child (_, _, Some l, _) -> List.exists hover_in l
  | Has l -> List.exists (fun (_, c) -> hover_in c) l
  | _ -> false
let hover_where (c : complex) =
  let n = Array.length c.comps and w = ref 0 in
  Array.iteri (fun i comp ->
      if List.exists (function Hover -> true | _ -> false) comp then
        w := !w lor (if i = n - 1 then 1 else match c.combs.(i) with Descendant | Child -> 2 | Next | Subsequent -> 4);
      if List.exists (function Hover -> false | x -> hover_simple x) comp then w := !w lor 7) c.comps;
  !w

(* whether a selector reads the focus (:focus, :focus-visible,
   :focus-within), anywhere in it *)
let rec focus_in (c : complex) = Array.exists (List.exists focus_simple) c.comps
and focus_simple = function
  | Focus | Focus_within | Focus_visible -> true
  | Not l | Is l | Where l | Nth_child (_, _, Some l, _) | Host (Some l) -> List.exists focus_in l
  | Has l -> List.exists (fun (_, c) -> focus_in c) l
  | _ -> false

(* the features a selector reads (classes "c:", ids "i:", attribute
   names "a:"), each with where it sits: 1 its subject (the element
   itself), 2 before a descendant or child combinator (its subtree), 4
   before a sibling combinator (its later siblings); in :is(), :not(),
   :has()...: anywhere (7). The focus as two attributes of the elements
   whose state it changes (Dom_api's setFocus): ":focus" (:focus,
   :focus-visible), ":focus-within"; ":focus-has", one of them in a :has();
   ":empty", an element's children changed (Dom_api's mark_dirt); and
   ":hover", the elements whose :hover flipped (Ariadne's set_hover), with
   the keys its compound needs (compound_keys: one of them; an id, a
   class, a type, an attribute's name, or those of an :is() whose every
   branch has one): "a::hover@c:menu" for .menu:hover, read only for a
   flipped element of class menu ("a::hover@": any element); in :is(),
   :not(), :where() of compounds alone, the branch's own keys, else the
   compound's (the :hover of the same element); within other selectors
   there: any element, anywhere. A :has() with :hover in it, in a compound of the selector
   itself: ":has-hover", its anchor's (Ariadne's set_hover tells the
   elements whose :has() matches otherwise, hover_has below), with the
   compound's key as for :hover ("a::has-hover@c:menu" for
   .menu:has(.x:hover) .y); one within :is(), :not()...: ":hover-has" *)
(* Before a sibling combinator, 4 with what of the later siblings: 32
   their subtrees too (a descendant or child combinator after it), else
   the siblings themselves alone; 64 any later sibling (a ~ in the
   siblings' run that follows), else bit 7 + k for the k-th next element
   sibling alone (k + in a row, k at most 8: these bits or'ed, one rule's
   and another's, are the distances any of them reach). Gmail's attributes
   before + or ~ had all later siblings and their subtrees rechecked: 3,600
   rechecks in three Composes, none changed. Within :is(), :not(), :has()
   and the like: anywhere, all of it ([anywhere]) *)
let anywhere = 7 lor 32 lor 64
let sibling_where (c : complex) i =
  let n = Array.length c.comps in
  let rec run j k any = if j < n - 1 && (c.combs.(j) = Next || c.combs.(j) = Subsequent) then run (j + 1) (k + 1) (any || c.combs.(j) = Subsequent) else (k, any) in
  let k, any = run i 0 false in
  let sub = ref false in
  for j = i to n - 2 do if c.combs.(j) = Descendant || c.combs.(j) = Child then sub := true done;
  4 lor (if !sub then 32 else 0) lor (if any || k > 8 then 64 else 1 lsl (7 + k))
let features (c : complex) (add : string -> int -> unit) =
  (* (in a :has()'s argument, a class, an id, an attribute, the focus:
     not told. Their changes reach the :has() through its own sets, the
     elements whose attributes changed with their keys (Style.compute's
     has_src, the uses that read them), which restyle its anchors as its
     place says; as anywhere here they had the changed element's subtree
     and later siblings rechecked, never an anchor: Gmail's 3,900 rechecks
     in three Composes, one changed. :empty, :hover and the like: told,
     as before) *)
  let in_has = ref 0 in
  let add k w =
    let told = !in_has = 0 || String.length k < 2 || k.[1] <> ':'
               || (k.[0] = 'a' && String.length k > 2 && k.[2] = ':' && k <> "a::focus" && k <> "a::focus-within")
               || (k.[0] <> 'c' && k.[0] <> 'i' && k.[0] <> 'a') in
    if told then add k w in
  let n = Array.length c.comps in
  Array.iteri (fun i comp ->
      let where = if i = n - 1 then 1 else (match c.combs.(i) with Descendant | Child -> 2 | Next | Subsequent -> sibling_where c i) in
      (* (the compound's keys for its :hover; [""]: none) *)
      let keys_of comp = match compound_keys comp with [] -> [ "" ] | ks -> List.map key_name ks in
      let anchor = keys_of comp in
      (* (hw: where and with which keys a :hover found here acts) *)
      let rec simple ?(top = false) ((anchor, hw) as h) w = function
        | Class k -> add ("c:" ^ k) w
        | Id k -> add ("i:" ^ k) w
        | Attr (name, _, _, _) -> add ("a:" ^ name) w
        | Focus | Focus_visible -> add "a::focus" w
        | Focus_within -> add "a::focus-within" w
        | Empty -> add "a::empty" w
        | Hover -> if hw > 0 then List.iter (fun a -> add ("a::hover@" ^ a) hw) anchor
        | Not l | Is l | Where l when List.for_all (fun (c : complex) -> Array.length c.comps = 1) l ->
          List.iter (fun (c : complex) ->
              let h = match compound_keys c.comps.(0) with [] -> h | ks -> (List.map key_name ks, hw) in
              (* (the same element's, as if in the compound itself: its
                 place's bits; Gmail's .x:not([aria-...]) and the like, as
                 anywhere, had their subtrees and later siblings' and
                 subtrees rechecked at each change, 4,600 in three
                 Composes, none changed) *)
              Array.iter (List.iter (simple h w)) c.comps) l
        | Not l | Is l | Where l | Nth_child (_, _, Some l, _) ->
          List.iter (fun (c : complex) -> Array.iter (List.iter (simple ([ "" ], anywhere) anywhere)) c.comps) l
        | Has l ->
          if List.exists (fun (_, c) -> focus_in c) l then add "a::focus-has" anywhere;
          let hov = List.exists (fun (_, c) -> hover_in c) l in
          if hov && top then List.iter (fun a -> add ("a::has-hover@" ^ a) where) anchor
          else if hov then add "a::hover-has" anywhere;
          (* (its :hover's: the anchors' told, ":has-hover") *)
          incr in_has;
          List.iter (fun (_, (c : complex)) -> Array.iter (List.iter (simple ([ "" ], if top then 0 else anywhere) anywhere)) c.comps) l;
          decr in_has
        | _ -> () in
      List.iter (simple ~top:true (anchor, where) where) comp) c.comps

(* the compounds of a selector with a :has() that has :hover in it (not
   within :is(), :not()...: those restyle as ":hover-has"), each with its
   keys as features has them ([]: none) and whether its anchor may be an earlier
   sibling of the element its argument finds (+ or ~ in it). The elements
   whose :has() may flip when the pointer moves: those of the key among
   the flipped elements' ancestors (and their earlier siblings) *)
let hover_has (c : complex) =
  List.filter_map (fun comp ->
      let hl = List.filter_map (function Has l when List.exists (fun (_, c) -> hover_in c) l -> Some l | _ -> None) comp in
      if hl = [] then None
      else
        let key = List.map key_name (compound_keys comp) in
        let sib = List.exists (List.exists (fun (cb, (x : complex)) ->
            cb = Next || cb = Subsequent || Array.exists (fun b -> b = Next || b = Subsequent) x.combs)) hl in
        Some (comp, key, sib)) (Array.to_list c.comps)

(* what a selector's subject needs: a class, an id, a type (any of
   them: enough to rule an element out); None: it may be any element *)
let subject_keys (c : complex) =
  let last = c.comps.(Array.length c.comps - 1) in
  let keys = List.filter_map (function
      | Class k -> Some ("c:" ^ k) | Id k -> Some ("i:" ^ k) | Type t -> Some ("t:" ^ t) | _ -> None) last in
  match keys with [] -> None | k :: _ -> Some k

(* whether a selector's subject may match or not by its place among its
   siblings: a structural pseudo-class in its compound (or within a :not(),
   :is(), :where() there; a :has() that looks at the next siblings), or
   reached through + or ~. A child inserted or removed: its siblings'
   styles rechecked only if such a rule may be theirs (Style.sibling_keys) *)
let rec structural_simple = function
  | First_child | Last_child | Only_child | First_of_type | Last_of_type | Only_of_type | Nth_child _ | Nth_of_type _ -> true
  | Not l | Is l | Where l -> List.exists (fun (c : complex) -> sibling_sensitive c || Array.exists (List.exists structural_simple) c.comps) l
  | Has l -> List.exists (fun (comb, (c : complex)) -> comb = Next || comb = Subsequent || sibling_sensitive c) l
  | _ -> false
and sibling_sensitive (c : complex) =
  let n = Array.length c.comps in
  List.exists structural_simple c.comps.(n - 1)
  || (n >= 2 && (match c.combs.(n - 2) with Next | Subsequent -> true | _ -> false))

let ancestor_keys (c : complex) =
  let keys = ref [] in
  Array.iteri (fun i comp ->
      if i < Array.length c.combs && (c.combs.(i) = Descendant || c.combs.(i) = Child) then
        List.iter (function
            | Id x -> keys := ("#" ^ x) :: !keys
            | Class x -> keys := ("." ^ x) :: !keys
            | Type t -> keys := t :: !keys
            | _ -> ()) comp) c.comps;
  List.sort_uniq compare !keys

let pseudo_element (c : complex) =
  List.find_map (function Pseudo_element p -> Some p | _ -> None) c.comps.(Array.length c.comps - 1)

(* ---- matching ---- *)

let element_parent (n : Dom.node) =
  match n.parent with Some ({ kind = Element _; _ } as p) -> Some p | _ -> None

let rec prev_element (n : Dom.node) =
  match n.prev with
  | Some ({ kind = Element _; _ } as p) -> Some p
  | Some p -> prev_element p
  | None -> None

let rec next_element (n : Dom.node) =
  match n.next with
  | Some ({ kind = Element _; _ } as p) -> Some p
  | Some p -> next_element p
  | None -> None

(* :has()'s element, while its relative selectors are tried: each
   domain's own (a cascade's subtrees in several, Par) *)
let anchor_key : Dom.node option ref Domain.DLS.key = Domain.DLS.new_key (fun () -> ref None)
(* the scoping root of a query (:scope), while it runs *)
let scope_key : Dom.node option ref Domain.DLS.key = Domain.DLS.new_key (fun () -> ref None)
(* :has()'s results while a cascade runs (with_has_memo): each anchor's,
   by its relative selectors (physically), the scope and the visited mode;
   dropped when the trees change (Dom.mutations). Gmail's and YouTube's
   rules with a :has() before a combinator (.a:has(.b) .c): each element
   the rule may match tried each ancestor's :has(), its subtree walked
   again for each *)
type has_memo = { mutable hm_stamp : int; hm_tbl : (int, ((combinator * complex) list * int * bool * bool) list) Hashtbl.t }
let has_memo_key : has_memo option ref Domain.DLS.key = Domain.DLS.new_key (fun () -> ref None)
let with_has_memo f =
  let r = Domain.DLS.get has_memo_key in
  let saved = !r in
  r := Some { hm_stamp = Atomic.get Dom.mutations; hm_tbl = Hashtbl.create 256 };
  Fun.protect ~finally:(fun () -> r := saved) f
let with_scope (root : Dom.node) f =
  let r = Domain.DLS.get scope_key in
  let saved = !r in
  r := Some root;
  Fun.protect ~finally:(fun () -> r := saved) f

(* the position (1-based) among the element siblings that satisfy [p] *)
let index ~from_end p (n : Dom.node) =
  let step = if from_end then next_element else prev_element in
  let rec go k m = match step m with Some s -> go (if p s then k + 1 else k) s | None -> k in
  go 1 n

let nth a b k = if a = 0 then k = b else (k - b) mod a = 0 && (k - b) / a >= 0

let has_class n c = List.mem c (Dom.classes n)

let attr_value (n : Dom.node) name =
  (* HTML attribute names are lower case already; foreign ones may not be *)
  match Dom.attr n name with
  | Some v -> Some v
  | None -> List.find_map (fun (a : Dom.attr) -> if lower a.name = name then Some a.value else None) (Dom.attrs n)

let rec simple_matches (n : Dom.node) s =
  match s with
  | Universal -> true
  | Type t ->
    (match n.kind with
     | Element { ns = Dom.Html; name; _ } -> name = t
     | Element { name; _ } -> name = t || lower name = t
     | _ -> false)
  | Id i -> Dom.attr n "id" = Some i
  | Class c -> has_class n c
  | Attr (name, op, v, ci) ->
    (match attr_value n name with
     | None -> false
     | Some actual ->
       let actual = if ci then lower actual else actual in
       let lv = String.length v and la = String.length actual in
       match op with
       | Exists -> true
       | Equals -> actual = v
       | Includes -> v <> "" && not (String.contains v ' ')
                     && List.mem v (String.split_on_char ' ' actual)
       | Dash -> actual = v || (la > lv && String.sub actual 0 lv = v && actual.[lv] = '-')
       | Prefix -> v <> "" && String.starts_with ~prefix:v actual
       | Suffix -> v <> "" && String.ends_with ~suffix:v actual
       | Substring -> v <> "" && (let rec find i = i + lv <= la && (String.sub actual i lv = v || find (i + 1)) in find 0))
  | Root -> (match n.parent with Some { kind = Document _; _ } -> true | _ -> false)
  (* (Selectors 4: the scoping root, the element querySelectorAll, matches
     or closest was called on; none (a style sheet's): the root) *)
  | Scope ->
    (match !(Domain.DLS.get scope_key) with
     | Some r -> r == n
     | None -> (match n.parent with Some { kind = Document _; _ } -> true | _ -> false))
  | First_child -> prev_element n = None
  | Last_child -> next_element n = None
  | Only_child -> prev_element n = None && next_element n = None
  | First_of_type -> index ~from_end:false (fun s -> Dom.name s = Dom.name n) n = 1
  | Last_of_type -> index ~from_end:true (fun s -> Dom.name s = Dom.name n) n = 1
  | Only_of_type -> index ~from_end:false (fun s -> Dom.name s = Dom.name n) n = 1
                    && index ~from_end:true (fun s -> Dom.name s = Dom.name n) n = 1
  | Nth_child (a, b, of_s, from_end) ->
    (match of_s with
     | None -> nth a b (index ~from_end (fun _ -> true) n)
     | Some l -> any l n && nth a b (index ~from_end (any l) n))
  | Nth_of_type (a, b, from_end) -> nth a b (index ~from_end (fun s -> Dom.name s = Dom.name n) n)
  | Not l -> not (any l n)
  | Is l | Where l -> any l n
  | Has rels -> has rels n
  | Empty ->
    List.for_all (fun (c : Dom.node) -> match c.kind with
        | Element _ -> false | Text { data } -> data = "" | _ -> true) (Dom.children n)
  | Any_link -> is_link n
  (* (a visited link matches :link but in the colour pass of Nodes.visited_mode) *)
  | Link -> is_link n && not (Domain.DLS.get Nodes.visited_mode && !Nodes.link_visited n)
  | Visited -> Domain.DLS.get Nodes.visited_mode && is_link n && !Nodes.link_visited n
  | Checked ->
    (* checkedness and selectedness (the controls' state), not the attributes *)
    (Dom.is_html n "input" && Nodes.checkedness n)
    || (Dom.is_html n "option" && Nodes.selectedness n)
  | Disabled -> List.mem (Dom.name n) [ "button"; "input"; "select"; "textarea"; "optgroup"; "option"; "fieldset" ]
                && Dom.attr n "disabled" <> None
  | Enabled -> List.mem (Dom.name n) [ "button"; "input"; "select"; "textarea"; "optgroup"; "option"; "fieldset" ]
               && Dom.attr n "disabled" = None
  | Defined -> Nodes.defined n
  | Focus -> Nodes.is_focused n
  | Popover_open ->
    (* (one out of its document is not showing: its removing steps) *)
    Nodes.is_popover_open n
    && (let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
        match (root n).kind with Dom.Document _ -> true | _ -> false)
  | Modal ->
    Nodes.is_modal n
    && (let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
        match (root n).kind with Dom.Document _ -> true | _ -> Nodes.is_shadow_root (root n))
  | Fullscreen -> Nodes.is_fullscreen n
  | Focus_within -> Nodes.focus_within n
  | Hover -> Nodes.is_hovered n
  (* :focus-visible: a focused text control (a pointer's focus elsewhere shows no ring) *)
  | Focus_visible ->
    Nodes.is_focused n && (!Nodes.focus_by_key || Dom.is_html n "textarea" || (Dom.is_html n "input"
                                                         && not (List.mem (String.lowercase_ascii (Option.value (Dom.attr n "type") ~default:"text"))
                                                                   [ "checkbox"; "radio"; "button"; "submit"; "reset"; "image"; "file"; "range"; "color" ])))
  | Never -> false
  (* (the host is matched only across its shadow tree's edge: match_at) *)
  | Host _ -> false
  | Anchor -> (match !(Domain.DLS.get anchor_key) with Some a -> a == n | None -> false)
  | Pseudo_element _ -> true

and compound_matches n comp = List.for_all (simple_matches n) comp

(* compound i matches n, and so does everything left of it. An element at
   the top of a shadow tree has its host as parent (CSS Scoping), which is
   featureless there: only :host and :host(S) match it (host) *)
and match_at ?(host = false) (c : complex) i (n : Dom.node) =
  (if host then c.comps.(i) <> [] && List.for_all (function
       | Host None -> true
       | Host (Some sels) -> any sels n
       | _ -> false) c.comps.(i)
   else compound_matches n c.comps.(i))
  && (i = 0
      || match c.combs.(i - 1) with
      | Child -> (match parent_across n with Some (p, h) when not host -> match_at ~host:h c (i - 1) p | _ -> false)
      | Descendant ->
        let rec up m = match parent_across m with
          | Some (p, h) -> match_at ~host:h c (i - 1) p || (not h && up p)
          | None -> false in
        not host && up n
      | Next -> (match prev_element n with Some s when not host -> match_at c (i - 1) s | _ -> false)
      | Subsequent ->
        let rec back m = match prev_element m with Some s -> match_at c (i - 1) s || back s | None -> false in
        not host && back n)

(* an element's parent for combinators: its parent element, or its shadow
   tree's host (true) *)
and parent_across (n : Dom.node) =
  match n.parent with
  | Some ({ kind = Element _; _ } as p) -> Some (p, false)
  | Some p when Nodes.is_shadow_root p -> Option.map (fun h -> (h, true)) p.host
  | _ -> None

and matches (c : complex) n =
  match n.Dom.kind with
  | Element _ -> match_at c (Array.length c.comps - 1) n
  | _ -> false

and any l n = List.exists (fun c -> matches c n) l

(* :has: an element related to [n] as each relative selector says *)
and has rels n =
  match !(Domain.DLS.get has_memo_key) with
  | None -> has_now rels n
  | Some m ->
    let stamp = Atomic.get Dom.mutations in
    if m.hm_stamp <> stamp then (Hashtbl.reset m.hm_tbl; m.hm_stamp <- stamp);
    let scope = match !(Domain.DLS.get scope_key) with Some x -> x.id | None -> -1 in
    let visited = Domain.DLS.get Nodes.visited_mode in
    let known = match Hashtbl.find_opt m.hm_tbl n.id with
      | Some l -> List.find_map (fun (r, sc, v, res) -> if r == rels && sc = scope && v = visited then Some res else None) l
      | None -> None in
    match known with
    | Some res -> res
    | None ->
      let res = has_now rels n in
      let l = Option.value (Hashtbl.find_opt m.hm_tbl n.id) ~default:[] in
      Hashtbl.replace m.hm_tbl n.id ((rels, scope, visited, res) :: l);
      res
and has_now rels n =
  let anchor = Domain.DLS.get anchor_key in
  let saved = !anchor in
  anchor := Some n;
  let result = List.exists (fun (comb, (c : complex)) ->
      (* the relative selector, with [n] as an extra leftmost compound *)
      let anchored = { comps = Array.append [| [ Anchor ] |] c.comps;
                       combs = Array.append [| comb |] c.combs } in
      match comb with
      | Descendant | Child ->
        let found = ref false in
        (try
           Dom.iter (fun d -> if d != n && matches anchored d then (found := true; raise Exit)) n
         with Exit -> ());
        !found
      | Next | Subsequent ->
        let rec sib m = match next_element m with
          | Some s -> matches anchored s || sib s | None -> false in
        sib n) rels in
  anchor := saved;
  result
