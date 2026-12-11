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
}

(* the nodes' ids, from one counter (atomic: nodes are made in several
   domains, a jsd's pages' too); jsd's copies of the trees (libdom) count
   from 2^40, a range Ariadne's never reaches, the nodes they make sent to
   Ariadne under the same ids ([with_id]) *)
let next_id = Atomic.make 0
(* (the ids given to the next nodes made in this domain, in order:
   [with_ids]; and, while [recording_ids], those made, the last first) *)
let given_ids : int list ref Domain.DLS.key = Domain.DLS.new_key (fun () -> ref [])
let made_ids : int list option ref Domain.DLS.key = Domain.DLS.new_key (fun () -> ref None)
(* the tree's changes, by anyone (scripts, the parser): a count that moves
   at each insertion, removal, text replaced or appended, shadow root
   attached, slot assignment changed. The layout's cache looks at the
   nodes' shapes only when it moved (an animation's frames: it did not;
   mynos-3a9g.83) *)
let mutations = Atomic.make 0
let mutated () = Atomic.incr mutations
(* the changes that may change a document's style sheets (Style.sources):
   a <style> or <link> inserted or removed (or a subtree holding one), a
   <style>'s text, their attributes, a script's CSSOM edits. The sheets
   were looked for again at each of the tree's changes: a whole walk of
   the page and every <style>'s text at each key typed in Gmail, 18 ms of
   a forced layout's 69 on a Pi (mynos-3a9g.89.10) *)
let sheet_changes = Atomic.make 0
let sheets_changed () = Atomic.incr sheet_changes
(* an id attribute's changes (getElementById's index) *)
let id_changes = Atomic.make 0
(* the subtrees inserted and the elements whose id changed, in turn: an
   index of ids (Dom_api.by_id) brought up to date with them alone, not
   made anew at each change of the tree (YouTube's forced layouts each
   walked the whole page again for their <use>s' targets, 0.6 ms of 1.5 on
   a PC: mynos-3a9g.89.8). Weak: a closed page's nodes not kept by it; the
   last [id_log_size] *)
let id_log_size = 4096
let id_log : node Weak.t = Weak.create id_log_size
let id_logged = ref 0
let id_lock = Mutex.create ()
let note_id n = Mutex.protect id_lock (fun () -> Weak.set id_log (!id_logged mod id_log_size) (Some n); incr id_logged)
let ids_logged () = Mutex.protect id_lock (fun () -> !id_logged)
let ids_since from =
  Mutex.protect id_lock (fun () ->
      let now = !id_logged in
      if now - from > id_log_size || from > now then None
      else Some (List.filter_map (fun i -> Weak.get id_log (i mod id_log_size)) (List.init (now - from) (fun i -> from + i)), now))

(* the tree's changes, told to whoever keeps a copy of it (Dom_api's
   copies for jsd: doc/decisions/libdom.md): a node whose own state
   (its kind's data, attributes, links, children) changed. [watched]: how
   many copies there are; none, nothing is told *)
let watched = Atomic.make 0
let on_touch : (node -> bool -> unit) ref = ref (fun _ _ -> ())
let touch n = if Atomic.get watched > 0 then !on_touch n false
(* its children changed (a child in, a child out) *)
let touch_kids n = if Atomic.get watched > 0 then !on_touch n true

let make kind =
  let g = Domain.DLS.get given_ids in
  let id = match !g with i :: rest -> g := rest; i | [] -> Atomic.fetch_and_add next_id 1 + 1 in
  (match Domain.DLS.get made_ids with { contents = Some l } as r -> r := Some (id :: l) | _ -> ());
  { id; kind; parent = None; first_child = None; last_child = None;
    prev = None; next = None; content = None; cls = None; owner = None; host = None; shadow = None }

(* [f]'s nodes made under [ids], in order (those jsd's copy made doing the
   same: libdom; a template's element, its contents, their document) *)
let with_ids ids f =
  let g = Domain.DLS.get given_ids in
  g := ids;
  Fun.protect ~finally:(fun () -> g := []) f
(* [f]'s answer, and the ids of the nodes it made, in order *)
let recording_ids f =
  let r = Domain.DLS.get made_ids in
  r := Some [];
  match f () with
  | v -> let l = match !r with Some l -> List.rev l | None -> [] in r := None; (v, l)
  | exception e -> r := None; raise e

let document ?(ctype = "text/html") () = make (Document { quirks = No_quirks; ctype })
let fragment () = make Fragment
let element_with ?(prefix = "") ns name attrs = make (Element { name; ns; prefix; attrs })
let element ?(ns = Html) ?(attrs = []) name =
  element_with ns name (List.map (fun (name, value) -> { name; value; ans = No_ns }) attrs)
let text data = make (Text { data; cdata = false })
let cdata data = make (Text { data; cdata = true })
let comment data = make (Comment { data })
let pi target data = make (Pi { target; data })
let generated_id e which = -(4 * e.id + (if which = "before" then 0 else 1))
let generated_box e which data =
  let k = if which = "before" then 0 else 1 in
  let node id kind parent = { id; kind; parent; first_child = None; last_child = None; prev = None; next = None;
                              content = None; cls = None; owner = e.owner; host = None; shadow = None } in
  let b = node (generated_id e which) (Element { name = "::" ^ which; ns = Html; prefix = ""; attrs = [] }) (Some e) in
  let t = node (-(4 * e.id + 2 + k)) (Text { data; cdata = false }) (Some b) in
  b.first_child <- Some t; b.last_child <- Some t; b
let rec originating n = if n.id >= 0 then n else match n.parent with Some p -> originating p | None -> n
let doctype ?(public_id = "") ?(system_id = "") name =
  make (Doctype { name; public_id; system_id })
let set_content t f = t.content <- Some f; f.host <- Some t; touch t; touch f
let set_shadow e r = e.shadow <- Some r; r.host <- Some e; mutated (); touch e; touch r
let set_content_target t f = t.content <- Some f; touch t

(* a copy's node (jsd's: Dom_api), with the id of the node it copies, and
   its links as that node's *)
let replica id kind = { id; kind; parent = None; first_child = None; last_child = None;
                        prev = None; next = None; content = None; cls = None; owner = None; host = None; shadow = None }
let set_links n ~owner ~host ~content ~shadow = n.owner <- owner; n.host <- host; n.content <- content; n.shadow <- shadow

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
let set_owner n d = match n.kind with Document _ -> () | _ -> if n.owner != d then (n.owner <- d; touch n)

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

(* whether [n] is in a <style> (its text, a part of a sheet's), or is or
   holds a <style> or a <link> *)
let is_sheet_element n = match n.kind with Element e -> e.name = "style" || e.name = "link" | _ -> false
let rec in_style n = match n.parent with
  | Some ({ kind = Element { name = "style"; _ }; _ }) -> true
  | Some p -> in_style p
  | None -> false
(* (tail calls only, as set_owner_tree) *)
let holds_sheet root =
  let rec down n = is_sheet_element n || (match n.first_child with Some c -> down c | None -> up n)
  and up n =
    n != root && (match n.next with Some s -> down s | None -> (match n.parent with Some p -> up p | None -> false)) in
  match root.kind with Element _ -> down root | _ -> false
let sheet_touched n = if in_style n || holds_sheet n then sheets_changed ()

(* the parents that lost a child since the layout of their document last
   looked (a removal, a move: a move's old parent is in no change list;
   Layout.prepare_cache; one in a tree out of any document stays till it
   is in one again, or forgotten), by their node document (forget_lost: a
   page closed, its nodes not kept); more than 1024 for a document: all
   its own forgotten, [lost_gen] moved on *)
let lost_lock = Mutex.create ()
let lost : (int, (int, node) Hashtbl.t) Hashtbl.t = Hashtbl.create 8
let lost_gen = Atomic.make 0
let note_lost p =
  match node_document p with
  | None -> ()
  | Some d ->
    Mutex.protect lost_lock (fun () ->
        let t = match Hashtbl.find_opt lost d.id with
          | Some t -> t
          | None -> let t = Hashtbl.create 16 in Hashtbl.replace lost d.id t; t in
        if Hashtbl.length t >= 1024 then (Hashtbl.reset t; Atomic.incr lost_gen);
        Hashtbl.replace t p.id p)
let take_lost doc keep =
  Mutex.protect lost_lock (fun () ->
      match Hashtbl.find_opt lost doc.id with
      | None -> []
      | Some t ->
        let l = Hashtbl.fold (fun _ p acc -> if keep p then p :: acc else acc) t [] in
        List.iter (fun (p : node) -> Hashtbl.remove t p.id) l;
        l)
let forget_lost doc = Mutex.protect lost_lock (fun () -> Hashtbl.remove lost doc.id)

let remove n =
  (match n.parent with
   | None -> ()
   | Some p ->
     !on_remove n;
     sheet_touched n;
     (match p.kind with Fragment -> () | _ -> note_lost p);
     (match n.prev with Some s -> s.next <- n.next | None -> p.first_child <- n.next);
     (match n.next with Some s -> s.prev <- n.prev | None -> p.last_child <- n.prev);
     mutated ();
     touch_kids p);
  n.parent <- None; n.prev <- None; n.next <- None

(* told of a node inserted (its subtree with it): the HTML Standard's
   insertion steps that the page's state needs (Nodes: autofocus) *)
let on_insert : (node -> unit) ref = ref (fun _ -> ())

let insert_before parent child reference =
  remove child;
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
  touch_kids parent;
  sheet_touched child;
  (match child.kind with Element _ | Fragment -> note_id child | _ -> ());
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
    if (e.name = "link" || e.name = "style") && e.attrs != a then sheets_changed ();
    if v e.attrs "id" <> v a "id" then (Atomic.incr id_changes; note_id n);
    if e.attrs != a then Atomic.incr attr_changes;
    e.attrs <- a; n.cls <- None; touch n
  | _ -> ()
(* a text's, a comment's, a processing instruction's data replaced *)
let set_data n s = match n.kind with
  | Text r -> r.data <- s; touch n
  | Comment r -> r.data <- s; touch n
  | Pi r -> r.data <- s; touch n
  | _ -> ()
let scripted : (int, unit) Hashtbl.t = Hashtbl.create 4
let set_quirks n q = match n.kind with Document d -> d.quirks <- q; touch n | _ -> ()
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
