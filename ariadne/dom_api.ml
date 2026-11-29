(* The DOM's operations for JavaScript (M6; doc/decisions/browser.md, rule
   2): a page's scripts run in jsd, and reach the nodes through integer
   handles (a node's id), an operation and string arguments at a time
   (dom/1's call (op, args) -> strings, which Ariadne serves). The API
   scripts see (document, Element, querySelector...) is JavaScript over
   these operations: Js_prelude. No input or output here: the host tests
   it. An error is [Failure], its message the script's exception. *)

(* what scripts learn of the layout (the browser's: a layout of the page
   as it is now) *)
type geometry = {
  box : Dom.node -> (int * int * int * int * int array) option;
      (* the border box on the page, and the borders' widths (top, right,
         bottom, left); None: no box (display: none) *)
  viewport : unit -> int * int * int * int * int;   (* scroll x, y; width, height; the page's height *)
  offset_parent : Dom.node -> Dom.node option;
  computed : Dom.node -> string -> string;          (* getComputedStyle's value *)
  scroll_to : int -> int -> unit;                   (* window.scrollTo *)
  element_at : int -> int -> Dom.node option;       (* the element at a point of the viewport (elementFromPoint) *)
  media : string -> bool;                           (* a media query, as the viewport is (matchMedia) *)
}

let no_geometry = {
  box = (fun _ -> None); viewport = (fun () -> (0, 0, 0, 0, 0)); offset_parent = (fun _ -> None);
  computed = (fun _ _ -> ""); scroll_to = (fun _ _ -> ());
  element_at = (fun _ _ -> None); media = (fun _ -> false);
}

type t = {
  doc : Dom.node;
  mutable geometry : geometry;
  mutable version : int;                           (* one more at each change: a layout's freshness *)
  cookies : (unit -> string) * (string -> unit);   (* document.cookie: read, set (the Loader's jar) *)
  fetch : string list -> string list;              (* a request: the browser's (fetch, XMLHttpRequest) *)
  prefetch : string -> unit;                       (* a script's src: fetched ahead, from now *)
  ready : string -> bool;                          (* ... and its answer in *)
  nodes : (int, Dom.node) Hashtbl.t;        (* the handles given out *)
  mutable changed : bool;                    (* the tree, an attribute or a text changed *)
  mutable navigation : (string * bool) option;  (* a script asked to go to a URL (replacing this page or not) *)
  mutable opened : string list;              (* window.open's URLs, the last first: tabs to open *)
  mutable activation : float;                (* the user's last click (a time): what lets a page open a tab *)
  clock : unit -> float;
  mutable start_worker : string -> string -> string;   (* a Worker: its URL, its code if given (a blob's): its id *)
  mutable end_worker : string -> unit;                 (* terminate(), or the worker's close() ("self") *)
  mutable claim_port : string -> unit;                 (* a MessagePort (a global id) now lives here *)
  mutable frame_realm : Dom.node -> string list;
  mutable frame_window : Dom.node -> string list;
  mutable sheet_text : Dom.node -> string option;      (* a <link>'s sheet as fetched *)
  (* an iframe's window: its context, if a realm of this one's runtime *)
  (* an iframe's about:blank document made now, for its realm: its session, URL, size *)
  mutable set_realm_cx : string -> string -> unit;     (* that session's context (jsd's __realm) *)
  mutable prelude : unit -> string list;               (* the prelude's texts, for a realm to run *)
  mutable ever_active : bool;                          (* the user has clicked in it (navigator.userActivation) *)
  mutable storage : string list -> string list;        (* localStorage: the origin's, kept by Ariadne *)
  mutable submit_request : (Dom.node * Dom.node option * bool) option;
  (* form.submit() (no submit event) or requestSubmit() (one): the form, the submitter *)
  mutable outbox : (string * string * string) list;
  (* messages posted to other frames, the last first: to ("parent", "top",
     "frame:" ^ an iframe's handle), the data (JSON), the target origin *)
}

let create ?(cookies = ((fun () -> ""), ignore)) ?(fetch = fun _ -> failwith "NetworkError: no network here")
    ?(prefetch = ignore) ?(ready = fun _ -> true) ?(clock = fun () -> 0.) doc =
  let t = { doc; cookies; fetch; prefetch; ready; nodes = Hashtbl.create 256; changed = false; geometry = no_geometry; version = 0;
            navigation = None; outbox = []; opened = []; activation = neg_infinity; clock;
            start_worker = (fun _ _ -> failwith "no workers here"); end_worker = ignore; claim_port = ignore;
            ever_active = false; storage = (fun _ -> []); submit_request = None;
            frame_realm = (fun _ -> []); frame_window = (fun _ -> []); sheet_text = (fun _ -> None); set_realm_cx = (fun _ _ -> ()); prelude = (fun () -> []) } in
  Hashtbl.replace t.nodes doc.Dom.id doc;
  t

(* every handle given out, in any session: a same-origin frame's realm
   and its parent's share their objects, so a node one hands out may come
   back through the other *)
let all_nodes : (int, Dom.node) Hashtbl.t = Hashtbl.create 1024
let all_lock = Mutex.create ()

let handle t (n : Dom.node) =
  Hashtbl.replace t.nodes n.id n;
  Mutex.protect all_lock (fun () -> Hashtbl.replace all_nodes n.id n);
  string_of_int n.id

let node t s =
  match int_of_string_opt s with
  | None -> failwith ("no node " ^ s)
  | Some i ->
    match Hashtbl.find_opt t.nodes i with
    | Some n -> n
    | None ->
      match Mutex.protect all_lock (fun () -> Hashtbl.find_opt all_nodes i) with
      | Some n -> Hashtbl.replace t.nodes i n; n
      | None -> failwith ("no node " ^ s)

let fail fmt = Printf.ksprintf failwith fmt

(* ---- serializing (innerHTML, outerHTML; the HTML Standard's 13.3) ---- *)

let void_elements = [ "area"; "base"; "br"; "col"; "embed"; "hr"; "img"; "input"; "link"; "meta";
                      "source"; "track"; "wbr"; "basefont"; "bgsound"; "frame"; "keygen"; "param" ]
let raw_text = [ "style"; "script"; "xmp"; "iframe"; "noembed"; "noframes"; "plaintext" ]

let escape ~attr s =
  let b = Buffer.create (String.length s) in
  String.iter (fun c -> match c with
      | '&' -> Buffer.add_string b "&amp;"
      | '<' when not attr -> Buffer.add_string b "&lt;"
      | '>' when not attr -> Buffer.add_string b "&gt;"
      | '"' when attr -> Buffer.add_string b "&quot;"
      | c -> Buffer.add_char b c) s;
  (* a no-break space *)
  let s = Buffer.contents b in
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let i = ref 0 in
  while !i < n do
    if !i + 1 < n && s.[!i] = '\xc2' && s.[!i + 1] = '\xa0' then (Buffer.add_string b "&nbsp;"; i := !i + 2)
    else (Buffer.add_char b s.[!i]; incr i)
  done;
  Buffer.contents b

(* a node's children as HTML (a loop: Dom.walk) *)
let rec inner_html (root : Dom.node) =
  match root.kind, root.content with
  | Element _, Some c -> inner_html c
  | _ ->
  let b = Buffer.create 1024 in
  let raw = ref 0 in
  Dom.walk root
    ~enter:(fun n ->
        if n == root then true
        else match n.kind with
          | Element { name; attrs; _ } ->
            Buffer.add_char b '<'; Buffer.add_string b name;
            List.iter (fun (a : Dom.attr) ->
                Printf.bprintf b " %s=\"%s\"" a.name (escape ~attr:true a.value)) attrs;
            Buffer.add_char b '>';
            if List.mem name raw_text then incr raw;
            (* a template: its contents (a recursion as deep as templates nest) *)
            (match n.content with Some c -> Buffer.add_string b (inner_html c) | None -> ());
            not (List.mem name void_elements)
          | Text { data } ->
            let parent_raw = match n.parent with
              | Some p -> List.mem (Dom.name p) raw_text && Dom.ns p = Some Dom.Html | None -> false in
            Buffer.add_string b (if parent_raw then data else escape ~attr:false data); false
          | Comment { data } -> Printf.bprintf b "<!--%s-->" data; false
          | Pi { target; data } -> Printf.bprintf b "<?%s %s>" target data; false
          | Doctype { name; _ } -> Printf.bprintf b "<!DOCTYPE %s>" name; false
          | Document _ | Fragment -> true)
    ~leave:(fun n ->
        if n != root then
          match n.kind with
          | Element { name; _ } when not (List.mem name void_elements) ->
            if List.mem name raw_text then decr raw;
            Printf.bprintf b "</%s>" name
          | _ -> ());
  Buffer.contents b

let outer_html (n : Dom.node) =
  match n.kind with
  | Element { name; attrs; _ } ->
    let b = Buffer.create 256 in
    Buffer.add_char b '<'; Buffer.add_string b name;
    List.iter (fun (a : Dom.attr) -> Printf.bprintf b " %s=\"%s\"" a.name (escape ~attr:true a.value)) attrs;
    Buffer.add_char b '>';
    if not (List.mem name void_elements) then begin
      Buffer.add_string b (inner_html n);
      Printf.bprintf b "</%s>" name
    end;
    Buffer.contents b
  | Text { data } -> escape ~attr:false data
  | Comment { data } -> "<!--" ^ data ^ "-->"
  | _ -> inner_html n

(* ---- queries ---- *)

let selectors s =
  match Selector.parse_list (Css.parse_values s) with
  | Some l -> l
  | None -> fail "SyntaxError: '%s' is not a valid selector" s

(* the elements under [root] (not it) that match, in document order; the
   first only, with [first] *)
let query ?(first = false) root sels =
  let out = ref [] and found = ref false in
  Dom.walk root ~leave:ignore ~enter:(fun n ->
      if !found then false
      else begin
        if n != root && (match n.kind with Element _ -> true | _ -> false) && Selector.any sels n then begin
          out := n :: !out;
          if first then found := true
        end;
        true
      end);
  List.rev !out

let is_element (n : Dom.node) = match n.kind with Element _ -> true | _ -> false

let node_type = Nodes.node_type
let node_name = Nodes.node_name

(* the type as the script is told it: an element's, with its namespace
   (1: HTML's, 1s: SVG's, 1m: MathML's, 1n: another or none), so that it
   makes its object of the right interface at once *)
let type_tag (n : Dom.node) = match n.kind with
  | Element { ns = Dom.Html; _ } -> "1"
  | Element { ns = Dom.Svg; _ } -> "1s"
  | Element { ns = Dom.Mathml; _ } -> "1m"
  | Element _ -> "1n"
  | _ -> string_of_int (node_type n)

(* replace all (the DOM's, its mutation record too): [n]'s children, the
   fragment's or the node's now *)
let replace_children t (n : Dom.node) (node : Dom.node option) =
  Nodes.replace_all node n;
  t.changed <- true; t.version <- t.version + 1

(* a document's html, head, body elements (the HTML Standard's: the
   document element, if an html; its first head, body child) *)
let html_element_of (d : Dom.node) =
  match Nodes.document_element d with Some e when Dom.is_html e "html" -> Some e | _ -> None
let child_of d name = Option.bind (html_element_of d) (fun h ->
    List.find_opt (fun c -> List.exists (fun n -> Dom.is_html c n) name) (Dom.children h))
let body_of d = child_of d [ "body"; "frameset" ]
let head_of d = child_of d [ "head" ]
let html_element t = html_element_of t.doc
let body t = body_of t.doc
let head t = head_of t.doc

(* the XML Name production, as far as a byte test goes: what
   createProcessingInstruction's target must be *)
let xml_name s =
  let start c = Nodes.ascii_alpha c || c = '_' || c = ':' || Char.code c >= 0x80 in
  s <> "" && start s.[0]
  && String.for_all (fun c -> start c || Nodes.ascii_digit c || c = '-' || c = '.') s

let contains s sub =
  let n = String.length s and m = String.length sub in
  let rec go i = i + m <= n && (String.sub s i m = sub || go (i + 1)) in
  go 0

(* ---- CSSOM's rule tree: a sheet's rules as JSON for the script ---- *)

let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter (fun c -> match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | c when Char.code c < 0x20 -> Printf.bprintf b "\\u%04x" (Char.code c)
      | c -> Buffer.add_char b c) s;
  Buffer.add_char b '"';
  Buffer.contents b

(* a prelude's text: its tokens, whitespace one space *)
let prelude_text cvs =
  let s = Css.to_string (Css.trim cvs) in
  let b = Buffer.create (String.length s) in
  String.iteri (fun i c ->
      if Css.is_ws c then (if i > 0 && not (Css.is_ws s.[i - 1]) then Buffer.add_char b ' ')
      else Buffer.add_char b c) s;
  String.trim (Buffer.contents b)

let rec sheet_json (rules : Css.rule list) =
  let decls ?(check = true) (ds : Css.decl list) =
    "[" ^ String.concat "," (List.filter_map (fun (d : Css.decl) ->
        if check && not (Cssgrammar.valid d.name d.value) then None
        else Some (Printf.sprintf "[%s,%s,%b]" (json_string d.name) (json_string (Cssgrammar.serialize d.value)) d.important)) ds) ^ "]" in
  let obj fields = "{" ^ String.concat "," (List.map (fun (k, v) -> json_string k ^ ":" ^ v) fields) ^ "}" in
  "[" ^ String.concat "," (List.filter_map (fun (r : Css.rule) ->
      match r with
      | Css.Style { prelude; decls = ds } ->
        Some (obj [ ("t", json_string "style"); ("sel", json_string (prelude_text prelude)); ("decls", decls ds) ])
      | Css.At { name; prelude; block } ->
        let name = String.lowercase_ascii name in
        let cond = json_string (prelude_text prelude) in
        let inner () = match block with Some b -> sheet_json (Css.block_rules b) | None -> "[]" in
        let block_decls ?check () = match block with Some b -> decls ?check (Css.declarations b) | None -> "[]" in
        match name with
        | "media" | "supports" | "container" | "scope" | "document" | "-moz-document" | "starting-style" ->
          Some (obj [ ("t", json_string name); ("cond", cond); ("rules", inner ()) ])
        | "layer" when block <> None -> Some (obj [ ("t", json_string "layer"); ("cond", cond); ("rules", inner ()) ])
        | "layer" -> Some (obj [ ("t", json_string "layer-stmt"); ("cond", cond) ])
        | "import" -> Some (obj [ ("t", json_string "import"); ("cond", cond) ])
        | "namespace" -> Some (obj [ ("t", json_string "namespace"); ("cond", cond) ])
        | "font-face" | "page" | "property" | "counter-style" | "font-palette-values" | "view-transition" ->
          Some (obj [ ("t", json_string name); ("cond", cond); ("decls", block_decls ~check:false ()) ])
        | "keyframes" | "-webkit-keyframes" ->
          let frames = match block with
            | Some b -> "[" ^ String.concat "," (List.filter_map (function
                | Css.Style { prelude; decls = ds } ->
                  Some (obj [ ("t", json_string "keyframe"); ("sel", json_string (prelude_text prelude)); ("decls", decls ds) ])
                | _ -> None) (Css.block_rules b)) ^ "]"
            | None -> "[]" in
          Some (obj [ ("t", json_string "keyframes"); ("cond", cond); ("rules", frames) ])
        | _ -> None) rules) ^ "]"

(* ---- the operations ---- *)

(* nodes are answered as (handle, type, name) triples: the script makes
   its object of the right class without asking again *)
let call_ t op (args : string list) : string list =
  let h n = [ handle t n; type_tag n; node_name n ] in
  let opt = function Some n -> h n | None -> [] in
  let many l = List.concat_map h l in
  let changed () = t.changed <- true; t.version <- t.version + 1 in
  (* a mutation record: its type, target, added and removed nodes (counted),
     siblings, attribute's name, namespace, old value ("0": null, "1...") *)
  let records l =
    let o = function Some x -> "1" ^ x | None -> "0" in
    List.concat_map (fun (r : Nodes.record) ->
        [ r.mtype ] @ h r.target
        @ (string_of_int (List.length r.added) :: many r.added)
        @ (string_of_int (List.length r.removed) :: many r.removed)
        @ (match r.prev with Some n -> h n | None -> [ ""; ""; "" ])
        @ (match r.next with Some n -> h n | None -> [ ""; ""; "" ])
        @ [ o r.aname; o r.ans; o r.old ]) l in
  match op, args with
  | "document", [] -> h t.doc
  | "documentElement", [ d ] -> opt (Nodes.document_element (node t d))
  | "body", [ d ] -> opt (body_of (node t d))
  | "head", [ d ] -> opt (head_of (node t d))
  | "byId", [ root; id ] ->
    let root = node t root in
    if id = "" then []
    else opt (Dom.find (fun n -> n != root && is_element n && Dom.attr n "id" = Some id) root)
  | "byTagName", [ root; q ] ->
    (* the Standard's "list of elements with qualified name": HTML
       elements in an HTML document by its lower case *)
    let root = node t root in
    let html = match Dom.node_document root with Some d -> Dom.is_html_document d | None -> true in
    let lq = String.lowercase_ascii q in
    let out = ref [] in
    Dom.walk root ~leave:ignore ~enter:(fun n ->
        (match n.kind with
         | Element { ns; _ } when n != root ->
           let qn = Nodes.qualified_name n in
           if (html && ns = Dom.Html && qn = lq) || ((not html || ns <> Dom.Html) && qn = q) then out := n :: !out
         | _ -> ());
        true);
    many (List.rev !out)
  | "byTagNameNS", [ root; ns; local ] ->
    (* "*": any; "" the null namespace *)
    let root = node t root in
    let out = ref [] in
    Dom.walk root ~leave:ignore ~enter:(fun n ->
        (match n.kind with
         | Element { ns = ens; name; _ } when n != root ->
           let ns_ok = ns = "*" || Dom.ns_uri ens = (if ns = "" then None else Some ns) in
           if ns_ok && (local = "*" || name = local) then out := n :: !out
         | _ -> ());
        true);
    many (List.rev !out)
  | "getAttrNode", [ n; q ] ->
    (match Nodes.find_attr (node t n) q with
     | Some a -> [ Option.value (Dom.attr_ns_uri a.ans) ~default:""; Option.value (Dom.attr_prefix a) ~default:""; Dom.attr_local a ]
     | None -> [])
  | "content", [ n ] -> opt (node t n).content
  | "replaceAll", [ p; c ] ->
    let p = node t p and c = node t c in
    Nodes.ensure_pre_insert_validity c p None [];
    Nodes.replace_all (Some c) p; changed (); []
  | "parseDocument", [ text; ctype ] ->
    (* DOMParser: HTML's parser, or XML's (not well-formed: a parsererror document) *)
    if ctype = "text/html" then h (Html.parse text)
    else h (try Xml.parse ~ctype text with Xml.Error (line, m) -> Xml.error_document ~ctype (line, m))
  (* ---- documents, nodes made (the DOM Standard's §4.5, §4.5.1) ---- *)
  | "newDocument", [ ctype ] -> h (Dom.document ~ctype ())
  | "docInfo", [ d ] ->
    let d = node t d in
    [ Dom.content_type d;
      (match d.kind with Document { quirks = Dom.Quirks; _ } -> "BackCompat" | _ -> "CSS1Compat") ]
  | "setQuirks", [ d; q ] ->
    Dom.set_quirks (node t d) (match q with "quirks" -> Dom.Quirks | "limited" -> Dom.Limited_quirks | _ -> Dom.No_quirks); []
  | "create", [ d; name ] -> h (Nodes.create_element_simple (node t d) name)
  | "createNS", [ d; ns; qname ] -> h (Nodes.create_element_ns (node t d) (Some ns) qname)
  | "createText", [ d; s ] -> h (Nodes.made (node t d) (Dom.text s))
  | "createCdata", [ d; s ] -> h (Nodes.made (node t d) (Dom.cdata s))
  | "createComment", [ d; s ] -> h (Nodes.made (node t d) (Dom.comment s))
  | "createFragment", [ d ] -> h (Nodes.made (node t d) (Dom.fragment ()))
  | "createPi", [ d; target; data ] ->
    if not (xml_name target) then raise (Nodes.Dom_error ("InvalidCharacterError", "'" ^ target ^ "' is not a name"));
    if contains data "?>" then raise (Nodes.Dom_error ("InvalidCharacterError", "the data has ?>"));
    h (Nodes.made (node t d) (Dom.pi target data))
  | "createDoctype", [ d; name; public_id; system_id ] ->
    if not (Nodes.valid_doctype_name name) then
      raise (Nodes.Dom_error ("InvalidCharacterError", "'" ^ name ^ "' is not a valid doctype name"));
    h (Nodes.made (node t d) (Dom.doctype ~public_id ~system_id name))
  | "doctypeInfo", [ n ] ->
    (match (node t n).kind with
     | Doctype { name; public_id; system_id } -> [ name; public_id; system_id ]
     | _ -> [])
  | "ownerDocument", [ n ] ->
    let n = node t n in
    (match n.kind with
     | Document _ -> []
     | _ -> h (Option.value (Dom.node_document n) ~default:t.doc))
  | "elementNs", [ n ] ->
    (match (node t n).kind with
     | Element { name; ns; prefix; _ } ->
       [ (match Dom.ns_uri ns with Some u -> "1" ^ u | None -> "0"); prefix; name ]
     | _ -> [])
  | "adopt", [ d; n ] -> Nodes.adopt (node t n) (node t d); changed (); []
  | "clone", [ n; deep ] -> h (Nodes.clone ~deep:(deep = "1") (node t n))
  | "import", [ d; n; deep ] -> h (Nodes.clone ~doc:(node t d) ~deep:(deep = "1") (node t n))
  | "isEqual", [ a; b ] -> [ (if Nodes.equals (node t a) (node t b) then "1" else "0") ]
  | "position", [ a; b ] -> [ string_of_int (Nodes.position (node t a) (node t b)) ]
  | "lookupNs", [ n; prefix ] ->
    (* prefix: "0" null, "1..." a string *)
    let prefix = if prefix = "0" then None else Some (String.sub prefix 1 (String.length prefix - 1)) in
    (match Nodes.locate_namespace (node t n) prefix with Some u -> [ u ] | None -> [])
  | "lookupPrefix", [ n; ns ] -> (match Nodes.lookup_prefix (node t n) ns with Some p -> [ p ] | None -> [])
  | "replaceChild", [ p; nw; old ] ->
    let r = Nodes.replace (node t old) (node t nw) (node t p) in changed (); h r
  | "removeChild", [ p; c ] -> let r = Nodes.pre_remove (node t c) (node t p) in changed (); h r
  | "query", [ root; sel ] -> many (query ~first:true (node t root) (selectors sel))
  | "queryAll", [ root; sel ] -> many (query (node t root) (selectors sel))
  | "byTag", [ root; tag ] ->
    let tag = String.lowercase_ascii tag in
    many (query (node t root) (selectors (if tag = "*" then "*" else tag)))
  | "byClass", [ root; cls ] ->
    let names = List.filter (fun c -> c <> "") (String.split_on_char ' ' cls) in
    let out = ref [] in
    Dom.walk (node t root) ~leave:ignore ~enter:(fun n ->
        if is_element n && n != node t root && List.for_all (fun c -> List.mem c (Dom.classes n)) names then
          out := n :: !out;
        true);
    many (List.rev !out)
  | "matches", [ n; sel ] -> [ if Selector.any (selectors sel) (node t n) then "1" else "0" ]
  | "closest", [ n; sel ] ->
    let sels = selectors sel in
    let rec up (x : Dom.node) =
      if is_element x && Selector.any sels x then Some x
      else match x.parent with Some p -> up p | None -> None in
    opt (up (node t n))
  | "info", [ n ] -> let n = node t n in [ string_of_int (node_type n); node_name n ]
  | "parent", [ n ] -> opt (node t n).parent
  | "children", [ n ] -> many (Dom.children (node t n))
  | "elements", [ n ] -> many (List.filter is_element (Dom.children (node t n)))
  | "next", [ n ] -> opt (node t n).next
  | "prev", [ n ] -> opt (node t n).prev
  (* ---- attributes (§4.9): ns "" is null ---- *)
  | "getAttr", [ n; k ] -> (match Nodes.find_attr (node t n) k with Some a -> [ a.value ] | None -> [])
  | "getAttrNS", [ n; ns; local ] ->
    (match Nodes.find_attr_ns (node t n) (Some ns) local with Some a -> [ a.value ] | None -> [])
  | "setAttr", [ n; k; v ] -> Nodes.set_attribute (node t n) k v; changed (); []
  | "setAttrNS", [ n; ns; k; v ] -> Nodes.set_attribute_ns (node t n) (Some ns) k v; changed (); []
  | "removeAttr", [ n; k ] -> Nodes.remove_attribute (node t n) k; changed (); []
  | "removeAttrNS", [ n; ns; local ] -> Nodes.remove_attribute_ns (node t n) (Some ns) local; changed (); []
  | "attrNames", [ n ] -> List.map (fun (a : Dom.attr) -> a.name) (Dom.attrs (node t n))
  | "attrList", [ n ] ->
    (* each: its namespace ("" none), prefix ("" none), local name, value *)
    List.concat_map (fun (a : Dom.attr) ->
        [ Option.value (Dom.attr_ns_uri a.ans) ~default:""; Option.value (Dom.attr_prefix a) ~default:"";
          Dom.attr_local a; a.value ]) (Dom.attrs (node t n))
  | "text", [ n ] ->
    let n = node t n in
    (match n.kind with
     | Text { data } | Comment { data } | Pi { data; _ } -> [ data ]
     | Document _ | Doctype _ -> []
     | _ -> [ Dom.text_content n ])
  | "setText", [ n; s ] ->
    let n = node t n in
    (match n.kind with
     | Text _ -> Nodes.set_data n s; changed ()
     | Comment _ | Pi _ -> Nodes.set_data n s
     | Document _ | Doctype _ -> ()
     | _ ->
       let txt = if s = "" then None else Some (Nodes.made (Option.value (Dom.node_document n) ~default:t.doc) (Dom.text s)) in
       replace_children t n txt);
    []
  | "html", [ n ] -> [ inner_html (node t n) ]
  | "outerHtml", [ n ] -> [ outer_html (node t n) ]
  | "setHtml", [ n; s ] ->
    let n = node t n in
    let frag = Html.parse_fragment ~context:n s in
    (* a template's: into its contents *)
    replace_children t (Option.value n.content ~default:n) (Some frag); []
  | "insertHtml", [ n; where; s ] ->
    (* insertAdjacentHTML *)
    let n = node t n in
    let context = match where with "beforebegin" | "afterend" -> Option.value n.parent ~default:n | _ -> n in
    let frag = Html.parse_fragment ~context s in
    let put p c = ignore (Nodes.insert frag p c) in
    (match String.lowercase_ascii where with
     | "beforebegin" -> Option.iter (fun p -> put p (Some n)) n.parent
     | "afterbegin" -> put n n.first_child
     | "beforeend" -> put n None
     | "afterend" -> Option.iter (fun p -> put p n.next) n.parent
     | w -> fail "SyntaxError: '%s' is not a position" w);
    changed (); []
  | "insert", [ p; c; before ] ->
    let before = if before = "" then None else Some (node t before) in
    ignore (Nodes.pre_insert (node t c) (node t p) before);
    changed (); []
  | "remove", [ n ] -> Nodes.remove (node t n); changed (); []
  (* ---- mutation observers (§4.3): options as flags (c a d s A D: childList,
     attributes, characterData, subtree, attributeOldValue,
     characterDataOldValue), the filter's names joined by spaces ("-": none) ---- *)
  | "moNew", [] -> [ string_of_int (Nodes.mo_new ()) ]
  | "moObserve", [ ob; n; flags; filter ] ->
    let has c = String.contains flags c in
    let options = { Nodes.child_list = has 'c'; attributes = has 'a'; character_data = has 'd'; subtree = has 's';
                    attribute_old_value = has 'A'; character_data_old_value = has 'D';
                    attribute_filter = (if filter = "-" then None
                                        else Some (List.filter (( <> ) "") (String.split_on_char ' ' filter))) } in
    Nodes.mo_observe (int_of_string ob) (node t n) options; []
  | "moDisconnect", [ ob ] -> Nodes.mo_disconnect (int_of_string ob); []
  | "moTake", [ ob ] -> records (Nodes.mo_take (int_of_string ob))
  | "moNotify", obs ->
    (* each observer's records, after its id and their count *)
    List.concat_map (fun ob ->
        let r = Nodes.mo_notify (int_of_string ob) in
        if r = [] then [] else ob :: string_of_int (List.length r) :: records r) obs
  | "value", [ n ] -> [ Forms.value (node t n) ]
  | "setValue", [ n; v ] -> Forms.set_value (node t n) v; []
  | "checked", [ n ] -> [ if Forms.checked (node t n) then "1" else "0" ]
  | "setChecked", [ n; v ] ->
    let n = node t n in
    if v = "1" && Forms.kind n = Forms.Radio then (Forms.toggle n) else Forms.set_checked n (v = "1"); []
  | "title", [ d ] ->
    (match Dom.find (fun n -> Dom.is_html n "title") (node t d) with
     | Some n -> [ String.trim (Text.collapse (Dom.text_content n)) ] | None -> [ "" ])
  | "setTitle", [ d; s ] ->
    let d = node t d in
    (match Dom.find (fun n -> Dom.is_html n "title") d with
     | Some n -> replace_children t n (Some (Nodes.made d (Dom.text s)))
     | None ->
       Option.iter (fun hd ->
           let ti = Nodes.create_element d Dom.Html "title" in
           Dom.append ti (Nodes.made d (Dom.text s)); Dom.append hd ti) (head_of d));
    []
  (* ---- CSSOM: declarations validated by the grammar, serialized ---- *)
  | "cssParseDecls", [ text ] ->
    (* a declaration block's text: each valid declaration's name, value, priority ("1": important) *)
    List.concat_map (fun (d : Css.decl) ->
        if Cssgrammar.valid d.name d.value then [ d.name; Cssgrammar.serialize d.value; (if d.important then "1" else "") ]
        else []) (Css.parse_declarations text)
  | "cssParseValue", [ prop; text ] ->
    let v = Css.parse_values text in
    if Cssgrammar.valid prop v then [ Cssgrammar.serialize v ] else []
  | "cssParseSheet", [ text ] -> [ sheet_json (Css.parse_stylesheet text) ]
  | "cssParseRule", [ text ] ->
    (* insertRule's: one rule, nothing else *)
    (match Css.parse_stylesheet text with
     | [ r ] -> [ sheet_json [ r ] ]
     | _ -> raise (Nodes.Dom_error ("SyntaxError", "not one rule")))
  | "setSheetText", [ n; was; now ] ->
    Mutex.protect Style.overrides_lock (fun () -> Hashtbl.replace Style.overrides (node t n).id (was, now)); changed (); []
  | "clearSheetText", [ n ] ->
    Mutex.protect Style.overrides_lock (fun () -> Hashtbl.remove Style.overrides (node t n).id); changed (); []
  | "setAdopted", d :: texts ->
    Mutex.protect Style.overrides_lock (fun () -> Hashtbl.replace Style.adopted (node t d).id texts); changed (); []
  | "sheetText", [ n ] -> (match t.sheet_text (node t n) with Some s -> [ s ] | None -> [])
  | "cssSupports", [ cond ] -> [ (if Style.supports (Css.parse_values cond) then "1" else "0") ]
  | "cssSupports", [ prop; value ] ->
    [ (if Style.supports [ Css.Block ('(', Css.parse_values (prop ^ ": " ^ value)) ] then "1" else "0") ]
  | "cssProperties", [] ->
    (* each property: its name, its CSSOM attributes' names (space-separated) *)
    List.concat_map (fun (n, _, _, _, names) -> [ n; String.concat " " names ]) Css_data.properties
  | "fetch", args -> t.fetch args
  | "box", [ n ] ->
    (match t.geometry.box (node t n) with
     | Some (x, y, w, h, b) -> List.map string_of_int ([ x; y; w; h ] @ Array.to_list b)
     | None -> [])
  | "viewport", [] ->
    let sx, sy, w, h, ph = t.geometry.viewport () in List.map string_of_int [ sx; sy; w; h; ph ]
  | "offsetParent", [ n ] -> opt (t.geometry.offset_parent (node t n))
  | "computed", [ n; prop ] -> [ t.geometry.computed (node t n) (String.lowercase_ascii prop) ]
  | "scrollTo", [ x; y ] ->
    t.geometry.scroll_to (Option.value (int_of_string_opt x) ~default:0) (Option.value (int_of_string_opt y) ~default:0); []
  | "navigate", [ url; replace ] -> t.navigation <- Some (url, replace = "1"); []
  (* a tab opened: only within 5 s of the user's click, which it uses up
     (the HTML Standard's transient activation: popups' blocker) *)
  | "open", [ url ] ->
    if t.clock () -. t.activation < 5. then (t.activation <- neg_infinity; t.opened <- url :: t.opened; [ "1" ])
    else [ "0" ]
  | "postMessage", [ target; data; origin ] ->
    if List.length t.outbox < 200 then t.outbox <- (target, data, origin) :: t.outbox; []
  | "prefetch", [ url ] -> t.prefetch url; []
  | "worker", [ url; code ] -> [ t.start_worker url code ]
  | "workerEnd", [ id ] -> t.end_worker id; []
  | "portClaim", [ gid ] -> t.claim_port gid; []
  | "frameRealm", [ n ] -> t.frame_realm (node t n)
  | "frameWindow", [ n ] -> t.frame_window (node t n)
  | "node", [ n ] -> h (node t n)
  | "frameRealmCx", [ sid; id ] -> t.set_realm_cx sid id; []
  | "preludeSource", [] -> t.prelude ()
  | "elementAt", [ x; y ] ->
    opt (t.geometry.element_at (Option.value (int_of_string_opt x) ~default:0) (Option.value (int_of_string_opt y) ~default:0))
  | "matchMedia", [ q ] -> [ (if t.geometry.media q then "1" else "0") ]
  | "activation", [] ->
    [ (if t.ever_active then "1" else "0"); (if t.clock () -. t.activation < 5. then "1" else "0") ]
  | "storage", args -> t.storage args
  | "submitForm", [ f; submitter; fire ] ->
    t.submit_request <- Some (node t f, (if submitter = "" then None else Some (node t submitter)), fire = "1"); []
  | "ready", [ url ] -> [ (if t.ready url then "1" else "0") ]
  | "cookie", [] -> [ (fst t.cookies) () ]
  | "setCookie", [ c ] -> (snd t.cookies) c; []
  | op, args -> fail "no DOM operation %s/%d" op (List.length args)

(* the DOM Standard's exceptions, as the script will throw them *)
let call t op args =
  try call_ t op args
  with Nodes.Dom_error (name, m) -> failwith ("DOMException:" ^ name ^ ":" ^ m)
