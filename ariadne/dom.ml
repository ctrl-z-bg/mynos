(* The document's tree: see dom.mli. *)

type ns = Html | Svg | Mathml | Other_ns of string | Null_ns
type attr_ns = No_ns | Xlink | Xml | Xmlns | Attr_ns of string
type attr = { name : string; value : string; ans : attr_ns }
type quirks = No_quirks | Quirks | Limited_quirks

type kind =
  | Document of { mutable quirks : quirks; mutable ctype : string }
  | Fragment
  | Doctype of { name : string; public_id : string; system_id : string }
  | Element of { name : string; ns : ns; prefix : string; mutable attrs : attr list }
  | Text of { mutable data : string; cdata : bool }   (* cdata: a CDATA section (an XML document's) *)
  | Comment of { mutable data : string }
  | Pi of { target : string; mutable data : string }   (* a processing instruction *)

type node = {
  id : int;
  kind : kind;
  mutable parent : node option;
  mutable first_child : node option;
  mutable last_child : node option;
  mutable prev : node option;
  mutable next : node option;
  mutable content : node option;
  mutable cls : string list option;   (* the class attribute, split: a cache *)
  mutable owner : node option;        (* its node document (a document's: None) *)
  mutable host : node option;         (* a template's contents: the template; a shadow root: its host *)
  mutable shadow : node option;       (* a shadow host: its shadow root *)
  mutable handed : bool;              (* given to a page's scripts (jsd's copy: its changes told with its state) *)
}

let next_id = ref 0
(* the tree's changes, by anyone (scripts, the parser): a count that moves
   at each insertion, removal, text replaced or appended, shadow root
   attached, slot assignment changed. The layout's cache looks at the
   nodes' shapes only when it moved (an animation's frames: it did not;
   mynos-3a9g.83) *)
let mutations = Atomic.make 0
let mutated () = Atomic.incr mutations

(* jsd's copy of the tree (Scripts: ARIADNE_DOM_COPY; Dom_api.copy_*:
   jsd keeps the state of the nodes given to the pages' scripts, their
   links, attributes, node document, and answers the operations that read
   one node from it): the nodes whose parent, siblings, children,
   attributes, shadow root or node document changed since jsd last asked,
   by anyone (scripts, the parser). Kept only once jsd asked for them;
   past [journal_max] nodes, all (jsd forgets its whole copy) *)
let journal_on = Atomic.make false
let journal_lock = Mutex.create ()
let journal : (int, node) Hashtbl.t = Hashtbl.create 64
let journal_all = ref false
let journal_max = 16384
let touch n =
  if Atomic.get journal_on then
    Mutex.protect journal_lock (fun () ->
        if not !journal_all then
          if Hashtbl.length journal >= journal_max then (journal_all := true; Hashtbl.reset journal)
          else Hashtbl.replace journal n.id n)
let touch_opt = function Some n -> touch n | None -> ()
(* the nodes changed since the last time, or None: all *)
let journal_take () =
  Mutex.protect journal_lock (fun () ->
      if not !journal_all && Hashtbl.length journal = 0 then Some []
      else begin
        let r = if !journal_all then None else Some (Hashtbl.fold (fun _ n l -> n :: l) journal []) in
        journal_all := false; Hashtbl.reset journal; r
      end)
let set_handed n = n.handed <- true
(* an id attribute's changes (getElementById's index) *)
let id_changes = Atomic.make 0

let make kind =
  incr next_id;
  { id = !next_id; kind; parent = None; first_child = None; last_child = None;
    prev = None; next = None; content = None; cls = None; owner = None; host = None; shadow = None; handed = false }

let document ?(ctype = "text/html") () = make (Document { quirks = No_quirks; ctype })
let fragment () = make Fragment
let element_with ?(prefix = "") ns name attrs = make (Element { name; ns; prefix; attrs })
let element ?(ns = Html) ?(attrs = []) name =
  element_with ns name (List.map (fun (name, value) -> { name; value; ans = No_ns }) attrs)
let text data = make (Text { data; cdata = false })
let cdata data = make (Text { data; cdata = true })
let comment data = make (Comment { data })
let pi target data = make (Pi { target; data })
let generated_box e which data =
  let k = if which = "before" then 0 else 1 in
  let node id kind parent = { id; kind; parent; first_child = None; last_child = None; prev = None; next = None;
                              content = None; cls = None; owner = e.owner; host = None; shadow = None;
                              handed = false } in
  let b = node (-(4 * e.id + k)) (Element { name = "::" ^ which; ns = Html; prefix = ""; attrs = [] }) (Some e) in
  let t = node (-(4 * e.id + 2 + k)) (Text { data; cdata = false }) (Some b) in
  b.first_child <- Some t; b.last_child <- Some t; b
let rec originating n = if n.id >= 0 then n else match n.parent with Some p -> originating p | None -> n
let doctype ?(public_id = "") ?(system_id = "") name =
  make (Doctype { name; public_id; system_id })
let set_content t f = t.content <- Some f; f.host <- Some t
let set_shadow e r = touch e; touch r; e.shadow <- Some r; r.host <- Some e; mutated ()
let set_content_target t f = t.content <- Some f

let html_ns = "http://www.w3.org/1999/xhtml"
let svg_ns = "http://www.w3.org/2000/svg"
let mathml_ns = "http://www.w3.org/1998/Math/MathML"
let xlink_ns = "http://www.w3.org/1999/xlink"
let xml_ns = "http://www.w3.org/XML/1998/namespace"
let xmlns_ns = "http://www.w3.org/2000/xmlns/"

let ns_uri = function
  | Html -> Some html_ns | Svg -> Some svg_ns | Mathml -> Some mathml_ns
  | Other_ns u -> Some u | Null_ns -> None
let ns_of_uri = function
  | None | Some "" -> Null_ns
  | Some u when u = html_ns -> Html | Some u when u = svg_ns -> Svg | Some u when u = mathml_ns -> Mathml
  | Some u -> Other_ns u
let attr_ns_uri = function
  | No_ns -> None | Xlink -> Some xlink_ns | Xml -> Some xml_ns | Xmlns -> Some xmlns_ns | Attr_ns u -> Some u
let attr_ns_of_uri = function
  | None | Some "" -> No_ns
  | Some u when u = xlink_ns -> Xlink | Some u when u = xml_ns -> Xml | Some u when u = xmlns_ns -> Xmlns
  | Some u -> Attr_ns u

(* an attribute's local name and prefix: its qualified name split at its
   first colon, when it is in a namespace (the HTML parser's attributes,
   in none, keep a colon in their local name) *)
let attr_local (a : attr) =
  match a.ans, String.index_opt a.name ':' with
  | No_ns, _ | _, None -> a.name
  | _, Some i -> String.sub a.name (i + 1) (String.length a.name - i - 1)
let attr_prefix (a : attr) =
  match a.ans, String.index_opt a.name ':' with
  | No_ns, _ | _, None -> None
  | _, Some i -> Some (String.sub a.name 0 i)

(* a node's node document: a document's is itself *)
let node_document n = match n.kind with Document _ -> Some n | _ -> n.owner

(* the DOM Standard's adopt, its last step: [n] and its descendants'
   node document [d] *)
let set_owner n d = match n.kind with
  | Document _ -> ()
  | _ ->
    (match n.owner, d with Some a, Some b when a == b -> () | None, None -> () | _ -> touch n);
    n.owner <- d

(* the DOM Standard's adopt, its last step: [root] and its descendants'
   node document [d] (tail calls only, as walk below) *)
let set_owner_tree root d =
  let rec down n = set_owner n d; match n.first_child with Some c -> down c | None -> up n
  and up n =
    if n != root then
      match n.next with Some s -> down s | None -> (match n.parent with Some p -> up p | None -> ()) in
  down root

(* told of a node taken out of its parent (its subtree with it): the HTML
   Standard's removing steps that the layout's state needs (Nodes) *)
let on_remove : (node -> unit) ref = ref (fun _ -> ())

let remove n =
  (match n.parent with
   | None -> ()
   | Some p ->
     !on_remove n;
     touch n; touch p; touch_opt n.prev; touch_opt n.next;
     (match n.prev with Some s -> s.next <- n.next | None -> p.first_child <- n.next);
     (match n.next with Some s -> s.prev <- n.prev | None -> p.last_child <- n.prev);
     mutated ());
  n.parent <- None; n.prev <- None; n.next <- None

(* told of a node inserted (its subtree with it): the HTML Standard's
   insertion steps that the page's state needs (Nodes: autofocus) *)
let on_insert : (node -> unit) ref = ref (fun _ -> ())

let insert_before parent child reference =
  remove child;
  touch child; touch parent;
  (match reference with None -> touch_opt parent.last_child | Some r -> touch r; touch_opt r.prev);
  child.parent <- Some parent;
  (* into the parent's document (the DOM's insert adopts it) *)
  (let d = node_document parent in
   let same = match child.owner, d with Some a, Some b -> a == b | None, None -> true | _ -> false in
   if not same && Option.is_some d then set_owner_tree child d);
  (match reference with
  | None ->
    child.prev <- parent.last_child;
    (match parent.last_child with Some l -> l.next <- Some child | None -> parent.first_child <- Some child);
    parent.last_child <- Some child
  | Some r ->
    child.next <- Some r;
    child.prev <- r.prev;
    (match r.prev with Some p -> p.next <- Some child | None -> parent.first_child <- Some child);
    r.prev <- Some child);
  mutated ();
  !on_insert child

let append parent child = insert_before parent child None

(* one more at each change of an element's attributes (a query's result
   kept while neither these nor the tree's mutations change: Dom_api) *)
let attr_changes = Atomic.make 0
let set_attrs n a = match n.kind with
  | Element e ->
    (* (slot, a slot's name: which slot an element is assigned to; a
       <link>'s or <style>'s: which style sheets the document has) *)
    let v l k = List.find_map (fun (x : attr) -> if x.name = k then Some x.value else None) l in
    if v e.attrs "slot" <> v a "slot" || v e.attrs "name" <> v a "name"
       || ((e.name = "link" || e.name = "style") && e.attrs != a) then mutated ();
    if v e.attrs "id" <> v a "id" then Atomic.incr id_changes;
    if e.attrs != a then (Atomic.incr attr_changes; touch n);
    e.attrs <- a; n.cls <- None
  | _ -> ()
let scripted : (int, unit) Hashtbl.t = Hashtbl.create 4
let set_quirks n q = match n.kind with Document d -> d.quirks <- q | _ -> ()
let content_type n = match n.kind with Document d -> d.ctype | _ -> ""
(* an HTML document (not an XML one) *)
let is_html_document n = content_type n = "text/html"

let name n = match n.kind with Element e -> e.name | _ -> ""
let ns n = match n.kind with Element e -> Some e.ns | _ -> None
let is_html n nm = match n.kind with Element e -> e.ns = Html && e.name = nm | _ -> false

let attrs n = match n.kind with Element e -> e.attrs | _ -> []

let attr n a =
  match n.kind with
  | Element e -> (match List.find_opt (fun (x : attr) -> x.name = a) e.attrs with
      | Some x -> Some x.value | None -> None)
  | _ -> None

(* the class attribute's names, split once and kept *)
let classes n =
  match n.cls with
  | Some c -> c
  | None ->
    let c = match attr n "class" with
      | Some v ->
        List.filter (fun x -> x <> "")
          (String.split_on_char ' ' (String.map (fun ch ->
               if ch = '\t' || ch = '\n' || ch = '\r' || ch = '\012' then ' ' else ch) v))
      | None -> [] in
    n.cls <- Some c;
    c

let children n =
  let rec go acc = function None -> List.rev acc | Some c -> go (c :: acc) c.next in
  go [] n.first_child

(* down to the first child, else across to the next sibling, else up and
   across: tail calls only, so the stack stays flat however deep the tree *)
let walk ~enter ~leave root =
  let rec down n =
    match (if enter n then n.first_child else None) with
    | Some c -> down c
    | None -> up n
  and up n =
    leave n;
    if n != root then
      match n.next with
      | Some s -> down s
      | None -> (match n.parent with Some p -> up p | None -> ())
  in
  down root

let iter f root = walk ~enter:(fun n -> f n; true) ~leave:ignore root

exception Found of node

let find p root =
  match iter (fun n -> if p n then raise (Found n)) root with
  | () -> None
  | exception Found n -> Some n

let text_content root =
  let b = Buffer.create 256 in
  iter (fun n -> match n.kind with Text t -> Buffer.add_string b t.data | _ -> ()) root;
  Buffer.contents b

let count root =
  let k = ref 0 in
  iter (fun _ -> incr k) root;
  !k
