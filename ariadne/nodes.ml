(* The DOM Standard's node algorithms (§1.4 name validation, §4.2.3 the
   mutation algorithms, §4.4 Node's cloning, equality, positions and
   namespace lookups, §4.5 creating elements, §4.9 attributes), over Dom's
   tree. Errors are the DOMExceptions the Standard throws: [Dom_error (name,
   message)]. Dom_api serves them to the scripts; Dom is the tree itself. *)

exception Dom_error of string * string

let error name fmt = Printf.ksprintf (fun m -> raise (Dom_error (name, m))) fmt

(* ---- §1.4 name validation ---- *)

let ascii_whitespace c = c = ' ' || c = '\t' || c = '\n' || c = '\012' || c = '\r'
let ascii_alpha c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
let ascii_digit c = c >= '0' && c <= '9'
let has p s = String.exists p s

let valid_namespace_prefix s =
  s <> "" && not (has (fun c -> ascii_whitespace c || c = '\000' || c = '/' || c = '>') s)

let valid_attribute_local_name s =
  s <> "" && not (has (fun c -> ascii_whitespace c || c = '\000' || c = '/' || c = '=' || c = '>') s)

(* the code points from U+0080 up are bytes from 0x80 up in UTF-8: the
   test of each byte is the test of each code point *)
let valid_element_local_name s =
  s <> ""
  && (if ascii_alpha s.[0] then not (has (fun c -> ascii_whitespace c || c = '\000' || c = '/' || c = '>') s)
      else
        (s.[0] = ':' || s.[0] = '_' || Char.code s.[0] >= 0x80)
        && String.for_all (fun c ->
            ascii_alpha c || ascii_digit c || c = '-' || c = '.' || c = ':' || c = '_' || Char.code c >= 0x80) s)

let valid_doctype_name s = not (has (fun c -> ascii_whitespace c || c = '\000' || c = '>') s)

(* validate and extract: (namespace, prefix, local name) *)
let validate_and_extract ~context ns qname =
  let ns = match ns with Some "" -> None | n -> n in
  let prefix, local = match String.index_opt qname ':' with
    | None -> (None, qname)
    | Some i ->
      let p = String.sub qname 0 i in
      if not (valid_namespace_prefix p) then error "InvalidCharacterError" "'%s' is not a valid namespace prefix" p;
      (Some p, String.sub qname (i + 1) (String.length qname - i - 1)) in
  (match context with
   | `Attribute -> if not (valid_attribute_local_name local) then
       error "InvalidCharacterError" "'%s' is not a valid attribute name" local
   | `Element -> if not (valid_element_local_name local) then
       error "InvalidCharacterError" "'%s' is not a valid element name" local);
  if prefix <> None && ns = None then error "NamespaceError" "a prefix with no namespace";
  if prefix = Some "xml" && ns <> Some Dom.xml_ns then error "NamespaceError" "the prefix xml in another namespace";
  if (qname = "xmlns" || prefix = Some "xmlns") && ns <> Some Dom.xmlns_ns then
    error "NamespaceError" "xmlns outside the XMLNS namespace";
  if ns = Some Dom.xmlns_ns && qname <> "xmlns" && prefix <> Some "xmlns" then
    error "NamespaceError" "the XMLNS namespace without xmlns";
  (ns, prefix, local)

(* ---- what a node is ---- *)

let is_element (n : Dom.node) = match n.kind with Element _ -> true | _ -> false
let is_document (n : Dom.node) = match n.kind with Document _ -> true | _ -> false
let is_doctype (n : Dom.node) = match n.kind with Doctype _ -> true | _ -> false
let is_text (n : Dom.node) = match n.kind with Text _ -> true | _ -> false
let is_character_data (n : Dom.node) = match n.kind with Text _ | Comment _ | Pi _ -> true | _ -> false

let parent_element (n : Dom.node) = match n.parent with Some p when is_element p -> Some p | _ -> None

let document_element (d : Dom.node) = List.find_opt is_element (Dom.children d)

(* an element's qualified name, and its HTML-uppercased one (tagName,
   nodeName: in upper case for an HTML element in an HTML document) *)
let qualified_name (n : Dom.node) = match n.kind with
  | Element { name; prefix = ""; _ } -> name
  | Element { name; prefix; _ } -> prefix ^ ":" ^ name
  | _ -> ""

let in_html_document (n : Dom.node) =
  match Dom.node_document n with Some d -> Dom.is_html_document d | None -> true

let tag_name (n : Dom.node) = match n.kind with
  | Element { ns = Dom.Html; _ } when in_html_document n -> String.uppercase_ascii (qualified_name n)
  | _ -> qualified_name n

let node_type (n : Dom.node) = match n.kind with
  | Element _ -> 1 | Text { cdata = true; _ } -> 4 | Text _ -> 3 | Pi _ -> 7 | Comment _ -> 8 | Document _ -> 9 | Doctype _ -> 10 | Fragment -> 11

let node_name (n : Dom.node) = match n.kind with
  | Element _ -> tag_name n
  | Text { cdata = true; _ } -> "#cdata-section"
  | Text _ -> "#text" | Comment _ -> "#comment" | Document _ -> "#document"
  | Doctype { name; _ } -> name | Fragment -> "#document-fragment" | Pi { target; _ } -> target

(* ---- template contents: their own document (an inert one, the
   Standard's "appropriate template contents owner document") ---- *)

let inert : (int, Dom.node) Hashtbl.t = Hashtbl.create 8

let template_document (d : Dom.node) =
  match Hashtbl.find_opt inert d.id with
  | Some i -> i
  | None ->
    let i = Dom.document ~ctype:(Dom.content_type d) () in
    Hashtbl.replace inert d.id i;
    Hashtbl.replace inert i.id i;          (* its own templates' too *)
    i

(* ---- §4.5 creating an element ---- *)

let create_element (doc : Dom.node) ?(prefix = "") ns local =
  let e = Dom.element_with ~prefix ns local [] in
  Dom.set_owner e (Some doc);
  if ns = Dom.Html && local = "template" then begin
    let f = Dom.fragment () in
    Dom.set_owner f (Some (template_document doc));
    Dom.set_content e f
  end;
  e

(* createElement(localName): the HTML namespace in an HTML document or an
   XHTML one, else none; lower case in an HTML document *)
let create_element_simple (doc : Dom.node) local =
  if not (valid_element_local_name local) then error "InvalidCharacterError" "'%s' is not a valid element name" local;
  let html = Dom.is_html_document doc in
  let local = if html then String.lowercase_ascii local else local in
  let ns = if html || Dom.content_type doc = "application/xhtml+xml" then Dom.Html else Dom.Null_ns in
  create_element doc ns local

let create_element_ns (doc : Dom.node) ns qname =
  let ns, prefix, local = validate_and_extract ~context:`Element ns qname in
  create_element doc ?prefix (Dom.ns_of_uri ns) local

let made (doc : Dom.node) n = Dom.set_owner n (Some doc); n

(* ---- §4.2.3 the mutation algorithms ---- *)

(* the host-including inclusive ancestors: up through parents, and from a
   template's contents to the template *)
let rec host_including_inclusive_ancestor (a : Dom.node) (b : Dom.node) =
  a == b
  || (match b.parent, b.host with
      | Some p, _ | None, Some p -> host_including_inclusive_ancestor a p
      | None, None -> false)

let children = Dom.children

let ensure_pre_insert_validity (node : Dom.node) (parent : Dom.node) (child : Dom.node option) exclude =
  let hre fmt = error "HierarchyRequestError" fmt in
  (match parent.kind with
   | Document _ | Fragment | Element _ -> ()
   | _ -> hre "this node cannot have children");
  if host_including_inclusive_ancestor node parent then hre "the new child contains the parent";
  (match child with
   | Some c when not (match c.parent with Some p -> p == parent | None -> false) ->
     error "NotFoundError" "the reference is not a child of this node"
   | _ -> ());
  (match node.kind with
   | Fragment | Doctype _ | Element _ | Text _ | Comment _ | Pi _ -> ()
   | Document _ -> hre "a document cannot be a child");
  if not (is_document parent) then begin
    if is_doctype node then hre "a doctype must be a document's child"
  end else begin
    if is_text node then hre "text cannot be a document's child";
    let excluded n = List.exists (fun x -> x == n) exclude in
    let kids = children parent in
    let has_element () = List.exists (fun k -> is_element k && not (excluded k)) kids in
    let doctype_following c =
      let rec go = function None -> false | Some (n : Dom.node) -> is_doctype n || go n.next in
      go c.Dom.next in
    let element_preceding c =
      let rec go = function None -> false | Some (n : Dom.node) -> is_element n || go n.prev in
      go c.Dom.prev in
    let element_case () =
      if has_element ()
      || (match child with Some c -> doctype_following c | None -> false)
      || (match child with Some c -> is_doctype c && not (excluded c) | None -> false)
      then hre "a document has one element, after its doctype" in
    match node.kind with
    | Text _ | Comment _ | Pi _ -> ()
    | Fragment ->
      let fk = children node in
      let elements = List.length (List.filter is_element fk) in
      if elements > 1 || List.exists is_text fk then hre "a document has one element and no text";
      if elements = 1 then element_case ()
    | Element _ -> element_case ()
    | Doctype _ ->
      if List.exists (fun k -> is_doctype k && not (excluded k)) kids
      || (match child with Some c -> element_preceding c | None -> has_element ())
      then hre "a document has one doctype, before its element"
    | Document _ -> ()
  end

(* insert: a fragment's children, else the node; adopted into the parent's
   document (Dom.insert_before does it) *)
let insert (node : Dom.node) (parent : Dom.node) (child : Dom.node option) =
  let nodes = match node.kind with Fragment -> children node | _ -> [ node ] in
  List.iter (fun n -> Dom.insert_before parent n child) nodes;
  nodes

let pre_insert node parent child =
  ensure_pre_insert_validity node parent child [];
  let child = match child with Some c when c == node -> node.Dom.next | c -> c in
  ignore (insert node parent child);
  node

let append node parent = pre_insert node parent None

let replace (child : Dom.node) (node : Dom.node) (parent : Dom.node) =
  ensure_pre_insert_validity node parent (Some child) [ child ];
  let reference = match child.next with Some r when r == node -> node.next | r -> r in
  if child.parent <> None then Dom.remove child;
  ignore (insert node parent reference);
  child

let pre_remove (child : Dom.node) (parent : Dom.node) =
  (match child.parent with
   | Some p when p == parent -> ()
   | _ -> error "NotFoundError" "the node is not a child of this node");
  Dom.remove child;
  child

(* replace all (textContent, innerHTML): the children out, [node]'s in *)
let replace_all (node : Dom.node option) (parent : Dom.node) =
  List.iter Dom.remove (children parent);
  Option.iter (fun n -> ignore (insert n parent None)) node

(* adopt: out of its parent, into [doc] *)
let adopt (node : Dom.node) (doc : Dom.node) =
  if node.parent <> None then Dom.remove node;
  Dom.set_owner_tree node (Some doc)

(* ---- §4.4 cloning ---- *)

(* a single node, in [doc] (a document's clone: a new document, [doc] of
   its children) *)
let clone_single (n : Dom.node) (doc : Dom.node) =
  let copy = match n.kind with
    | Element { name; ns; prefix; attrs } ->
      let e = create_element doc ~prefix ns name in
      Dom.set_attrs e attrs; e
    | Document { quirks; ctype } -> let d = Dom.document ~ctype () in Dom.set_quirks d quirks; d
    | Doctype { name; public_id; system_id } -> Dom.doctype ~public_id ~system_id name
    | Text { data; cdata } -> if cdata then Dom.cdata data else Dom.text data
    | Comment { data } -> Dom.comment data
    | Pi { target; data } -> Dom.pi target data
    | Fragment -> Dom.fragment () in
  let doc = if is_document copy then copy else doc in
  Dom.set_owner copy (Some doc);
  (copy, doc)

let rec clone ?doc ~deep (root : Dom.node) =
  let doc = match doc, Dom.node_document root with
    | Some d, _ -> d | None, Some d -> d | None, None -> Dom.document () in
  let copy, doc = clone_single root doc in
  if deep then begin
    (* the children's copies, under their parents' (a walk: no recursion) *)
    let copies = Hashtbl.create 16 in
    Hashtbl.replace copies root.id copy;
    template_steps root copy;
    Dom.walk root ~leave:ignore ~enter:(fun n ->
        if n != root then begin
          let c, _ = clone_single n doc in
          (match n.parent with
           | Some p -> Option.iter (fun pc -> Dom.append pc c) (Hashtbl.find_opt copies p.id)
           | None -> ());
          Hashtbl.replace copies n.id c;
          template_steps n c
        end;
        true)
  end;
  copy

(* the HTML Standard's cloning steps of a template, in a deep clone: its
   contents' children, cloned into the copy's contents *)
and template_steps (n : Dom.node) (c : Dom.node) =
  match n.content, c.content with
  | Some nc, Some cc ->
    List.iter (fun k -> Dom.append cc (clone ?doc:(Dom.node_document cc) ~deep:true k)) (Dom.children nc)
  | _ -> ()

(* ---- §4.4 equality ---- *)

let attrs_equal (a : Dom.node) (b : Dom.node) =
  let la = Dom.attrs a and lb = Dom.attrs b in
  List.length la = List.length lb
  && List.for_all (fun (x : Dom.attr) ->
      List.exists (fun (y : Dom.attr) ->
          x.ans = y.ans && Dom.attr_local x = Dom.attr_local y && x.value = y.value) lb) la

let single_equal (a : Dom.node) (b : Dom.node) =
  match a.kind, b.kind with
  | Doctype x, Doctype y -> x.name = y.name && x.public_id = y.public_id && x.system_id = y.system_id
  | Element x, Element y -> x.ns = y.ns && x.prefix = y.prefix && x.name = y.name && attrs_equal a b
  | Pi x, Pi y -> x.target = y.target && x.data = y.data
  | Text x, Text y -> x.data = y.data && x.cdata = y.cdata
  | Comment x, Comment y -> x.data = y.data
  | Document _, Document _ | Fragment, Fragment -> true
  | _ -> false

let equals (a : Dom.node) (b : Dom.node) =
  (* the two trees side by side, in tree order *)
  let rec go (x : Dom.node option) (y : Dom.node option) =
    match x, y with
    | None, None -> true
    | Some x, Some y ->
      single_equal x y && go x.first_child y.first_child && go x.next y.next
    | _ -> false in
  single_equal a b && go a.first_child b.first_child

(* ---- §4.4 compareDocumentPosition (nodes; attributes: the script's) ---- *)

let position (node1 : Dom.node) (node2 : Dom.node) =
  (* this is [node1] ("reference"), [other] node2: the bits say where node2 is *)
  if node1 == node2 then 0
  else begin
    let rec ancestors (n : Dom.node) acc = match n.parent with Some p -> ancestors p (p :: acc) | None -> acc in
    let a1 = ancestors node1 [] @ [ node1 ] and a2 = ancestors node2 [] @ [ node2 ] in
    let root1 = List.hd a1 and root2 = List.hd a2 in
    if root1 != root2 then 1 lor 32 lor (if node2.id < node1.id then 2 else 4)
    else if List.exists (fun x -> x == node2) a1 then 8 lor 2      (* node2 contains node1: before it *)
    else if List.exists (fun x -> x == node1) a2 then 16 lor 4     (* node1 contains node2: after it *)
    else begin
      (* below their deepest common ancestor: which branch comes first *)
      let rec split l1 l2 = match l1, l2 with
        | x :: (x' :: _ as r1), y :: (y' :: _ as r2) when x == y -> if x' == y' then split r1 r2 else (x', y')
        | _ -> assert false in
      let b1, b2 = split a1 a2 in
      let rec first (n : Dom.node option) = match n with
        | None -> false | Some n -> n == b2 || (n != b1 && first n.next) in
      (* b2 among b1's following siblings: node2 follows *)
      if first b1.next then 4 else 2
    end
  end

(* ---- §4.4 namespaces ---- *)

let rec locate_namespace (n : Dom.node) (prefix : string option) =
  match n.kind with
  | Element { ns; prefix = p; _ } ->
    if prefix = Some "xml" then Some Dom.xml_ns
    else if prefix = Some "xmlns" then Some Dom.xmlns_ns
    else if Dom.ns_uri ns <> None && (match prefix with None -> p = "" | Some x -> p = x) then Dom.ns_uri ns
    else begin
      let found = List.find_opt (fun (a : Dom.attr) ->
          a.ans = Dom.Xmlns
          && (match prefix with
              | Some x -> Dom.attr_prefix a = Some "xmlns" && Dom.attr_local a = x
              | None -> Dom.attr_prefix a = None && Dom.attr_local a = "xmlns")) (Dom.attrs n) in
      match found with
      | Some a -> if a.value = "" then None else Some a.value
      | None -> (match parent_element n with Some p -> locate_namespace p prefix | None -> None)
    end
  | Document _ -> (match document_element n with Some e -> locate_namespace e prefix | None -> None)
  | Doctype _ | Fragment -> None
  | _ -> (match parent_element n with Some p -> locate_namespace p prefix | None -> None)

let rec locate_prefix_element (e : Dom.node) ns =
  match e.kind with
  | Element { ns = ens; prefix; _ } when Dom.ns_uri ens = Some ns && prefix <> "" -> Some prefix
  | _ ->
    match List.find_opt (fun (a : Dom.attr) -> Dom.attr_prefix a = Some "xmlns" && a.value = ns) (Dom.attrs e) with
    | Some a -> Some (Dom.attr_local a)
    | None -> (match parent_element e with Some p -> locate_prefix_element p ns | None -> None)

let lookup_prefix (n : Dom.node) ns =
  match n.kind with
  | Element _ -> locate_prefix_element n ns
  | Document _ -> (match document_element n with Some e -> locate_prefix_element e ns | None -> None)
  | Doctype _ | Fragment -> None
  | _ -> (match parent_element n with Some p -> locate_prefix_element p ns | None -> None)

(* ---- §4.9 attributes ---- *)

(* getAttribute's name: in lower case on an HTML element in an HTML document *)
let attr_qname (e : Dom.node) q =
  match e.kind with
  | Element { ns = Dom.Html; _ } when in_html_document e -> String.lowercase_ascii q
  | _ -> q

let find_attr (e : Dom.node) q =
  let q = attr_qname e q in
  List.find_opt (fun (a : Dom.attr) -> a.name = q) (Dom.attrs e)

let find_attr_ns (e : Dom.node) ns local =
  let ans = Dom.attr_ns_of_uri ns in
  List.find_opt (fun (a : Dom.attr) -> a.ans = ans && Dom.attr_local a = local) (Dom.attrs e)

let replace_attr (e : Dom.node) (old : Dom.attr) (nw : Dom.attr) =
  Dom.set_attrs e (List.map (fun a -> if a == old then nw else a) (Dom.attrs e))

let append_attr (e : Dom.node) (a : Dom.attr) = Dom.set_attrs e (Dom.attrs e @ [ a ])

let remove_attr_value (e : Dom.node) (a : Dom.attr) =
  Dom.set_attrs e (List.filter (fun x -> x != a) (Dom.attrs e))

(* setAttribute *)
let set_attribute (e : Dom.node) q v =
  if not (valid_attribute_local_name q) then error "InvalidCharacterError" "'%s' is not a valid attribute name" q;
  match find_attr e q with
  | Some a -> replace_attr e a { a with value = v }
  | None -> append_attr e { Dom.name = attr_qname e q; value = v; ans = Dom.No_ns }

(* setAttributeNS *)
let set_attribute_ns (e : Dom.node) ns q v =
  let ns, prefix, local = validate_and_extract ~context:`Attribute ns q in
  match find_attr_ns e ns local with
  | Some a -> replace_attr e a { a with value = v }
  | None ->
    let name = match prefix with Some p -> p ^ ":" ^ local | None -> local in
    append_attr e { Dom.name; value = v; ans = Dom.attr_ns_of_uri ns }

let remove_attribute (e : Dom.node) q = Option.iter (remove_attr_value e) (find_attr e q)
let remove_attribute_ns (e : Dom.node) ns local = Option.iter (remove_attr_value e) (find_attr_ns e ns local)
