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

(* ---- custom elements' state, as the style system needs it: an element's
   is value (a customized built-in's name), the elements that are custom
   (constructed, upgraded): an element with a custom element name or an is
   value that is not one is undefined (CSS's :defined) ---- *)
let is_values : (int, string) Hashtbl.t = Hashtbl.create 8
let ce_custom : (int, unit) Hashtbl.t = Hashtbl.create 8

(* ---- form controls' state (the HTML Standard's): a control's value and
   checkedness, an option's selectedness, once dirty (typed, clicked, set
   by a script; else the attributes say); Forms' rules, kept here for the
   selector engine (:checked) and cloning ---- *)
let dirty_value : (int, string) Hashtbl.t = Hashtbl.create 16
let dirty_checked : (int, bool) Hashtbl.t = Hashtbl.create 16
let dirty_selected : (int, bool) Hashtbl.t = Hashtbl.create 16
(* a text control's selection (the HTML Standard's 4.10.20): its start and
   end (bytes of its value) and direction (0 none, 1 forward, 2 backward).
   The window's editing and painting and the scripts' selectionStart,
   setSelectionRange... read and write this one; none kept: at the start *)
let field_sel : (int, int * int * int) Hashtbl.t = Hashtbl.create 16
(* an input's text as the user typed it, where its value (sanitized) is
   other: a number's "1." on the way to "1.5", a date half typed (the
   HTML Standard's: the user's text kept, the value the sanitized one) *)
let field_text : (int, string) Hashtbl.t = Hashtbl.create 8
(* a file input's selected files (the HTML Standard's): each its path on
   the disk, its name, size and time of change (read when sent or a
   script asks); a count of choices made, the scripts' FileList kept
   until the next *)
type chosen = { path : string; cname : string; csize : int; cmtime : float }
let chosen_files : (int, chosen list) Hashtbl.t = Hashtbl.create 4
let chosen_gen = ref 0

let checkedness (n : Dom.node) =
  match Hashtbl.find_opt dirty_checked n.id with Some b -> b | None -> Dom.attr n "checked" <> None
let selectedness (n : Dom.node) =
  match Hashtbl.find_opt dirty_selected n.id with Some b -> b | None -> Dom.attr n "selected" <> None

(* ---- focus (the HTML Standard's): each document's focused element, as
   its scripts' focus steps left it (the window's clicks run them too) ---- *)
let focused : (int, Dom.node) Hashtbl.t = Hashtbl.create 4

(* the focus moved by the keyboard last (Tab), not by a pointer's press:
   :focus-visible matches then whatever is focused (the HTML Standard leaves
   it to the browser: browsers show the ring for the keyboard's focus) *)
let focus_by_key = ref false

let is_focused (n : Dom.node) =
  match Dom.node_document n with
  | Some d -> (match Hashtbl.find_opt focused d.id with Some f -> f == n | None -> false)
  | None -> false

(* popovers showing (the HTML Standard's popover attribute: its showing
   state, which :popover-open matches), by element id; the prelude's
   showPopover and hidePopover set it *)
let popover_open : (int, unit) Hashtbl.t = Hashtbl.create 4
let is_popover_open (n : Dom.node) = Hashtbl.mem popover_open n.id
(* modal dialogs open (the HTML Standard's is modal flag, which :modal
   matches); the prelude's showModal and close set it *)
let dialog_modal : (int, unit) Hashtbl.t = Hashtbl.create 4
let is_modal (n : Dom.node) = Hashtbl.mem dialog_modal n.id
(* elements fullscreen (the Fullscreen Standard's fullscreen flag, which
   :fullscreen matches); the prelude's requestFullscreen and exit set it.
   The window has the whole screen while its page's document has one *)
let fullscreen : (int, Dom.node) Hashtbl.t = Hashtbl.create 4
let is_fullscreen (n : Dom.node) = Hashtbl.mem fullscreen n.id

(* the HTML Standard's autofocus candidates (6.6.3): an element with the
   autofocus attribute inserted into a document is taken out of the
   candidates and appended (they are in the order they were inserted in,
   a re-inserted one last); by document, the newest first *)
let autofocus_candidates : (int, Dom.node list) Hashtbl.t = Hashtbl.create 4
let () = Dom.on_insert := fun child ->
    let rec root (n : Dom.node) = match n.parent with Some p -> root p | None -> n in
    let r = root child in
    match r.kind with
    | Dom.Document _ ->
      let rec go (x : Dom.node) =
        (match x.kind with
         | Dom.Element _ when Dom.attr x "autofocus" <> None ->
           let l = Option.value (Hashtbl.find_opt autofocus_candidates r.id) ~default:[] in
           Hashtbl.replace autofocus_candidates r.id (x :: List.filter (fun y -> y != x) l)
         | _ -> ());
        let rec kids = function Some (c : Dom.node) -> go c; kids c.next | None -> () in
        kids x.first_child in
      go child
    | _ -> ()

(* a dialog's removing steps (HTML 4.11.4): one taken out of its document
   is not modal any more (re-inserted: an ordinary one, open) *)
let () = Dom.on_remove := fun n ->
    if Hashtbl.length dialog_modal > 0 || Hashtbl.length fullscreen > 0 then begin
      (* (one fullscreen taken out: the top layer left at once; the
         prelude's removing steps, its events, when it next looks) *)
      let rec go (x : Dom.node) =
        Hashtbl.remove dialog_modal x.id;
        Hashtbl.remove fullscreen x.id;
        let rec kids = function Some (c : Dom.node) -> go c; kids c.next | None -> () in
        kids x.first_child in
      go n
    end

(* [n] is [x] or one of its ancestors in the flat tree (through shadow
   hosts) *)
let flat_inclusive_ancestor (n : Dom.node) (x : Dom.node) =
  let rec up (x : Dom.node) = x == n || (match x.parent, x.host with
      | Some p, _ -> up p
      | None, Some h when (match h.shadow with Some s -> s == x | None -> false) -> up h
      | _ -> false) in
  up x

(* ---- the element under the pointer (Selectors 4, :hover): each
   document's, as the window found it last (none: the pointer elsewhere);
   it and its ancestors in the flat tree match :hover. An immutable list
   swapped whole: the cascade's worker domains read it ---- *)
let hovered : (int * Dom.node) list Atomic.t = Atomic.make []

(* ---- :visited (Selectors 4, HTML): matched only in the cascade's
   second, colour-only pass for a link (visited_mode, in the domain doing
   it), never by scripts' selectors or the styles they read: a page cannot
   learn the history from them. link_visited: the window's (Places, the
   link resolved against its document's base); visited_gen: one more when
   what it answers changes ---- *)
let visited_mode = Domain.DLS.new_key (fun () -> false)
let link_visited : (Dom.node -> bool) ref = ref (fun _ -> false)
let visited_gen : (unit -> int) ref = ref (fun () -> 0)

let hovered_in (d : Dom.node) = List.assoc_opt d.id (Atomic.get hovered)

let set_hovered (d : Dom.node) (n : Dom.node option) =
  let rest = List.filter (fun (i, _) -> i <> d.id) (Atomic.get hovered) in
  Atomic.set hovered (match n with Some n -> (d.id, n) :: rest | None -> rest)

let is_hovered (n : Dom.node) =
  match Dom.node_document n with
  | Some d -> (match List.assoc_opt d.id (Atomic.get hovered) with Some h -> flat_inclusive_ancestor n h | None -> false)
  | None -> false

(* the focused element is it or in it (the flat tree: through shadow hosts) *)
let focus_within (n : Dom.node) =
  match Dom.node_document n with
  | Some d ->
    (match Hashtbl.find_opt focused d.id with
     | Some f ->
       let rec up (x : Dom.node) = x == n || (match x.parent, x.host with
           | Some p, _ -> up p
           | None, Some h when (match h.shadow with Some s -> s == x | None -> false) -> up h
           | _ -> false) in
       up f
     | None -> false)
  | None -> false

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

(* ---- §4.3 mutation observers: their registrations on nodes, their
   records' queues (the scripts take them: Dom_api's mo ops) ---- *)

type mo_options = {
  child_list : bool; attributes : bool; character_data : bool; subtree : bool;
  attribute_old_value : bool; character_data_old_value : bool; attribute_filter : string list option;
  shadow_including : bool;
  (* (not the Standard's: the custom element reactions' own observer, a
     subtree observer of its shadow-including descendants too, from a
     shadow root on to its host: the HTML Standard's insertion and removal
     steps reach them, which observers do not) *)
}

(* a registered observer; a transient one (on a node removed from under a
   subtree observer) has its source: the node and registration it came from *)
type registration = { observer : int; options : mo_options; source : (Dom.node * mo_options) option }

type record = {
  mtype : string;                       (* childList, attributes, characterData *)
  target : Dom.node;
  added : Dom.node list; removed : Dom.node list;
  prev : Dom.node option; next : Dom.node option;
  aname : string option; ans : string option; old : string option;
}

let registered : (int, registration list) Hashtbl.t = Hashtbl.create 16   (* by node id *)
let watched : (int, Dom.node) Hashtbl.t = Hashtbl.create 16               (* the nodes with registrations *)
let queues : (int, record list) Hashtbl.t = Hashtbl.create 8              (* by observer: its records, the last first *)
(* by observer: the nodes it has registrations on (some perhaps gone since:
   looked at, nothing found). Notifying cleared its transient ones from
   every watched node, for each observer: Repubblica's 186 observers, 338
   nodes, 35 ms a notification *)
let reg_nodes : (int, Dom.node list) Hashtbl.t = Hashtbl.create 8
let note_reg ob (n : Dom.node) =
  Hashtbl.replace reg_nodes ob (n :: Option.value (Hashtbl.find_opt reg_nodes ob) ~default:[])
(* (each node once) *)
let reg_nodes_of ob =
  let seen = Hashtbl.create 16 in
  List.filter (fun (n : Dom.node) -> if Hashtbl.mem seen n.id then false else (Hashtbl.replace seen n.id (); true))
    (Option.value (Hashtbl.find_opt reg_nodes ob) ~default:[])
let mo_lock = Mutex.create ()
(* any observer at all (the parser's insertions queue records then) *)
let observing () = Hashtbl.length registered > 0

let regs (n : Dom.node) = Option.value (Hashtbl.find_opt registered n.id) ~default:[]
let set_regs (n : Dom.node) l =
  if l = [] then (Hashtbl.remove registered n.id; Hashtbl.remove watched n.id)
  else (Hashtbl.replace registered n.id l; Hashtbl.replace watched n.id n)

(* a shadow root's host (else None) *)
let host_of_shadow (n : Dom.node) =
  match n.kind, n.host with
  | Fragment, Some h when (match h.shadow with Some r -> r == n | None -> false) -> Some h
  | _ -> None

(* queue a mutation record: for each observer interested, on the target's
   inclusive ancestors (the Standard's steps) *)
let queue_record ?name ?ns ?old ?(added = []) ?(removed = []) ?prev ?next mtype (target : Dom.node) =
  Mutex.protect mo_lock (fun () ->
      if Hashtbl.length registered > 0 then begin
        let interested = ref [] in                     (* (observer, old value), in order *)
        let rec up ~crossed (n : Dom.node) =
          List.iter (fun r ->
              let o = r.options in
              let skip =
                (n != target && not o.subtree)
                || (crossed && not o.shadow_including)
                || (mtype = "attributes" && not o.attributes)
                || (mtype = "attributes"
                    && (match o.attribute_filter with
                        | Some f -> ns <> None || not (List.mem (Option.value name ~default:"") f)
                        | None -> false))
                || (mtype = "characterData" && not o.character_data)
                || (mtype = "childList" && not o.child_list) in
              if not skip then begin
                if not (List.mem_assoc r.observer !interested) then interested := !interested @ [ (r.observer, None) ];
                if (mtype = "attributes" && o.attribute_old_value) || (mtype = "characterData" && o.character_data_old_value) then
                  interested := List.map (fun (ob, v) -> if ob = r.observer then (ob, old) else (ob, v)) !interested
              end) (regs n);
          match n.parent, host_of_shadow n with
          | Some p, _ -> up ~crossed p
          | None, Some h -> up ~crossed:true h
          | None, None -> () in
        up ~crossed:false target;
        List.iter (fun (ob, oldv) ->
            match Hashtbl.find_opt queues ob with
            | Some q ->
              Hashtbl.replace queues ob
                ({ mtype; target; added; removed; prev; next; aname = name; ans = ns; old = oldv } :: q)
            | None -> ()) !interested
      end)

let tree_record ~added ~removed ~prev ~next target =
  if added <> [] || removed <> [] then queue_record ~added ~removed ?prev ?next "childList" target

(* a node about to leave [parent]: transient registrations for the subtree
   observers of its ancestors (they still see it until their records go) *)
let add_transients (node : Dom.node) (parent : Dom.node) =
  Mutex.protect mo_lock (fun () ->
      if Hashtbl.length registered > 0 then begin
        let rec up ~crossed (n : Dom.node) =
          List.iter (fun r ->
              if r.options.subtree && r.source = None && (r.options.shadow_including || not crossed) then
                (set_regs node (regs node @ [ { observer = r.observer; options = r.options; source = Some (n, r.options) } ]);
                 note_reg r.observer node))
            (regs n);
          match n.parent, host_of_shadow n with
          | Some p, _ -> up ~crossed p
          | None, Some h -> up ~crossed:true h
          | None, None -> () in
        up ~crossed:false parent
      end)

(* the observer's observe(): its options on the node (replacing its own
   registration there, and the transient ones that came from it) *)
let mo_observe ob (target : Dom.node) options =
  Mutex.protect mo_lock (fun () ->
      let l = regs target in
      if List.exists (fun r -> r.observer = ob && r.source = None) l then begin
        List.iter (fun (n : Dom.node) ->
            set_regs n (List.filter (fun r -> not (r.observer = ob && (match r.source with Some (s, _) -> s == target | None -> false))) (regs n)))
          (reg_nodes_of ob);
        set_regs target (List.map (fun r -> if r.observer = ob && r.source = None then { r with options } else r) (regs target))
      end else (set_regs target (l @ [ { observer = ob; options; source = None } ]); note_reg ob target))

let mo_new =
  let next = ref 0 in
  fun () -> Mutex.protect mo_lock (fun () -> incr next; Hashtbl.replace queues !next []; !next)

(* disconnect(): off every node, its records dropped *)
let mo_disconnect ob =
  Mutex.protect mo_lock (fun () ->
      List.iter (fun (n : Dom.node) -> set_regs n (List.filter (fun r -> r.observer <> ob) (regs n))) (reg_nodes_of ob);
      Hashtbl.remove reg_nodes ob;
      if Hashtbl.mem queues ob then Hashtbl.replace queues ob [])

(* takeRecords(): its records, in order, the queue emptied *)
let mo_take ob =
  Mutex.protect mo_lock (fun () ->
      match Hashtbl.find_opt queues ob with
      | Some q -> Hashtbl.replace queues ob []; List.rev q
      | None -> [])

(* notifying: the observer's transient registrations go, then its records *)
let mo_notify ob =
  Mutex.protect mo_lock (fun () ->
      let nodes = reg_nodes_of ob in
      List.iter (fun (n : Dom.node) -> set_regs n (List.filter (fun r -> not (r.observer = ob && r.source <> None)) (regs n))) nodes;
      (* (the nodes it still has registrations on: its targets) *)
      Hashtbl.replace reg_nodes ob (List.filter (fun n -> List.exists (fun r -> r.observer = ob) (regs n)) nodes));
  mo_take ob

(* ---- §5 live ranges: their boundary points, kept here so that the
   mutation algorithms update them as the Standard says ---- *)

type range = { mutable sc : Dom.node; mutable so : int; mutable ec : Dom.node; mutable eo : int }

let ranges : (int, range) Hashtbl.t = Hashtbl.create 8
let ranges_lock = Mutex.create ()
let each_range f = Mutex.protect ranges_lock (fun () -> Hashtbl.iter (fun _ r -> f r) ranges)

(* text's UTF-16 code units (offsets in CharacterData are those): the
   bytes are UTF-8 as QuickJS gives them (WTF-8: a lone surrogate as three
   bytes, one unit; a four-byte character two units) *)
let seq_len c = if c < 0x80 then 1 else if c < 0xE0 then 2 else if c < 0xF0 then 3 else 4
let units s =
  let n = String.length s in
  let rec go i u = if i >= n then u else let l = seq_len (Char.code s.[i]) in go (i + l) (u + if l = 4 then 2 else 1) in
  go 0 0

(* the text cut at a unit: inside a four-byte character, its two
   surrogates, each three bytes *)
let split16 s k =
  let n = String.length s in
  let rec go i u =
    if u >= k || i >= n then (String.sub s 0 (min i n), String.sub s (min i n) (n - min i n))
    else
      let l = seq_len (Char.code s.[i]) in
      if l = 4 && u + 1 = k then begin
        let cp = ((Char.code s.[i] land 7) lsl 18) lor ((Char.code s.[i + 1] land 63) lsl 12)
                 lor ((Char.code s.[i + 2] land 63) lsl 6) lor (Char.code s.[i + 3] land 63) in
        let v = cp - 0x10000 in
        let enc x = String.init 3 (fun j -> Char.chr (match j with
            | 0 -> 0xE0 lor (x lsr 12) | 1 -> 0x80 lor ((x lsr 6) land 63) | _ -> 0x80 lor (x land 63))) in
        (String.sub s 0 i ^ enc (0xD800 + (v lsr 10)), enc (0xDC00 + (v land 0x3FF)) ^ String.sub s (i + 4) (n - i - 4))
      end else go (i + l) (u + if l = 4 then 2 else 1) in
  go 0 0

let sub16 s off count = let _, rest = split16 s off in fst (split16 rest count)

(* a node's length (the Standard's): a doctype's 0, character data's
   units, else its children *)
let length (n : Dom.node) = match n.kind with
  | Doctype _ -> 0
  | Text { data; _ } | Comment { data } | Pi { data; _ } -> units data
  | _ -> List.length (Dom.children n)

let index (n : Dom.node) =
  let rec go i (x : Dom.node option) = match x with Some y when y != n -> go (i + 1) y.next | _ -> i in
  match n.parent with Some p -> go 0 p.first_child | None -> 0

let rec inclusive_ancestor (a : Dom.node) (b : Dom.node) =
  a == b || (match b.parent with Some p -> inclusive_ancestor a p | None -> false)

(* the ranges' boundaries as a node goes in before [child] ([count]
   nodes), and as one goes out *)
let ranges_insert (parent : Dom.node) (child : Dom.node option) count =
  match child with
  | None -> ()
  | Some _ when Hashtbl.length ranges = 0 -> ()
  | Some c ->
    let i = index c in
    each_range (fun r ->
        if r.sc == parent && r.so > i then r.so <- r.so + count;
        if r.ec == parent && r.eo > i then r.eo <- r.eo + count)

let ranges_remove (node : Dom.node) (parent : Dom.node) =
  if Hashtbl.length ranges > 0 then begin
    let i = index node in
    each_range (fun r ->
        if inclusive_ancestor node r.sc then (r.sc <- parent; r.so <- i);
        if inclusive_ancestor node r.ec then (r.ec <- parent; r.eo <- i);
        if r.sc == parent && r.so > i then r.so <- r.so - 1;
        if r.ec == parent && r.eo > i then r.eo <- r.eo - 1)
  end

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

(* remove: out of its parent, with its record (unless suppressed) *)
(* the HTML parser's form associations (an element's form owner the form
   element pointer gave: the HTML Standard's "parser inserted flag"), until
   the element or an ancestor is taken out of its parent *)
let parser_form : (int, Dom.node) Hashtbl.t = Hashtbl.create 16

(* form-associated custom elements (their definitions' formAssociated) *)
let face : (int, unit) Hashtbl.t = Hashtbl.create 4

let remove ?(suppress = false) (node : Dom.node) =
  match node.parent with
  | None -> ()
  | Some parent ->
    if Hashtbl.length parser_form > 0 then
      Dom.walk ~leave:ignore node ~enter:(fun (n : Dom.node) -> Hashtbl.remove parser_form n.id; true);
    let prev = node.prev and next = node.next in
    add_transients node parent;
    ranges_remove node parent;
    Dom.remove node;
    if not suppress then tree_record ~added:[] ~removed:[ node ] ~prev ~next parent

(* insert: a fragment's children (their removal from it recorded), else
   the node (out of its old parent first: adopted); its record for the
   parent, unless suppressed *)
let insert ?(suppress = false) (node : Dom.node) (parent : Dom.node) (child : Dom.node option) =
  let nodes = match node.kind with
    | Fragment ->
      let kids = children node in
      List.iter (fun k -> remove ~suppress:true k) kids;
      tree_record ~added:[] ~removed:kids ~prev:None ~next:None node;
      kids
    | _ -> remove node; [ node ] in
  let prev = match child with Some c -> c.prev | None -> parent.last_child in
  ranges_insert parent child (List.length nodes);
  List.iter (fun n -> Dom.insert_before parent n child) nodes;
  if not suppress then tree_record ~added:nodes ~removed:[] ~prev ~next:child parent;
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
  let prev = child.prev in
  (* adopted: out of its old parent (recorded), unless it is the child *)
  if node != child && node.parent <> None && (match node.kind with Fragment -> false | _ -> true) then remove node;
  let prev = match prev with Some p when p == node -> node.prev | p -> p in
  let removed = if child.parent <> None then (remove ~suppress:true child; [ child ]) else [] in
  let added = insert ~suppress:true node parent reference in
  tree_record ~added ~removed ~prev ~next:reference parent;
  child

let pre_remove (child : Dom.node) (parent : Dom.node) =
  (match child.parent with
   | Some p when p == parent -> ()
   | _ -> error "NotFoundError" "the node is not a child of this node");
  remove child;
  child

(* replace all (textContent, innerHTML): the children out, [node]'s in *)
let replace_all (node : Dom.node option) (parent : Dom.node) =
  (match node with Some n when n.parent <> None && (match n.kind with Fragment -> false | _ -> true) -> remove n | _ -> ());
  let removed = children parent in
  List.iter (fun c -> remove ~suppress:true c) removed;
  let added = match node with Some n -> insert ~suppress:true n parent None | None -> [] in
  tree_record ~added ~removed ~prev:None ~next:None parent

(* adopt: out of its parent, into [doc] *)
let adopt (node : Dom.node) (doc : Dom.node) =
  if node.parent <> None then remove node;
  Dom.set_owner_tree node (Some doc)

(* ---- §4.4 cloning ---- *)

(* a single node, in [doc] (a document's clone: a new document, [doc] of
   its children) *)
let clone_single (n : Dom.node) (doc : Dom.node) =
  let copy = match n.kind with
    | Element { name; ns; prefix; attrs } ->
      let e = create_element doc ~prefix ns name in
      Dom.set_attrs e attrs;
      Option.iter (Hashtbl.replace is_values e.id) (Hashtbl.find_opt is_values n.id);
      (* the HTML Standard's cloning steps: a control's state, its dirty flags *)
      List.iter (fun t -> Option.iter (Hashtbl.replace t e.id) (Hashtbl.find_opt t n.id)) [ dirty_value ];
      List.iter (fun t -> Option.iter (Hashtbl.replace t e.id) (Hashtbl.find_opt t n.id)) [ dirty_checked; dirty_selected ];
      e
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

let attr_record (e : Dom.node) (a : Dom.attr) old =
  queue_record ~name:(Dom.attr_local a) ?ns:(Dom.attr_ns_uri a.ans) ?old "attributes" e

let replace_attr (e : Dom.node) (old : Dom.attr) (nw : Dom.attr) =
  attr_record e old (Some old.value);
  Dom.set_attrs e (List.map (fun a -> if a == old then nw else a) (Dom.attrs e))

let append_attr (e : Dom.node) (a : Dom.attr) =
  attr_record e a None;
  Dom.set_attrs e (Dom.attrs e @ [ a ])

let remove_attr_value (e : Dom.node) (a : Dom.attr) =
  attr_record e a (Some a.value);
  Dom.set_attrs e (List.filter (fun x -> x != a) (Dom.attrs e))

(* the Standard's replace data: [count] units from [offset] replaced by
   [data] (its record; the ranges' boundaries in it moved) *)
let rec replace_data (n : Dom.node) offset count data =
  let old = match n.kind with Text { data; _ } | Comment { data } | Pi { data; _ } -> data | _ -> "" in
  let len = units old in
  if offset > len then error "IndexSizeError" "the offset is past the data";
  let count = if offset + count > len then len - offset else count in
  let before, rest = split16 old offset in
  let _, after = split16 rest count in
  set_data n (before ^ data ^ after);
  let dl = units data in
  each_range (fun r ->
      if r.sc == n && r.so > offset && r.so <= offset + count then r.so <- offset;
      if r.ec == n && r.eo > offset && r.eo <= offset + count then r.eo <- offset;
      if r.sc == n && r.so > offset + count then r.so <- r.so + dl - count;
      if r.ec == n && r.eo > offset + count then r.eo <- r.eo + dl - count)

(* character data replaced: its record *)
and set_data (n : Dom.node) data =
  Dom.mutated ();
  if Dom.in_style n then Dom.sheets_changed ();
  match n.kind with
  | Text r -> queue_record ~old:r.data "characterData" n; r.data <- data
  | Comment r -> queue_record ~old:r.data "characterData" n; r.data <- data
  | Pi r -> queue_record ~old:r.data "characterData" n; r.data <- data
  | _ -> ()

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

(* ---- shadow trees (the DOM Standard's §4.2.2, §4.8) ---- *)

type shadow_info = {
  mode : string;                  (* "open", "closed" *)
  delegates_focus : bool;
  slot_assignment : string;       (* "named", "manual" *)
  clonable : bool;
  serializable : bool;
  mutable declarative : bool;
}

let shadows : (int, shadow_info) Hashtbl.t = Hashtbl.create 8     (* by the shadow root's id *)
(* a slot's manually assigned nodes (slotAssignment "manual") *)
let manual : (int, Dom.node list) Hashtbl.t = Hashtbl.create 4

let is_shadow_root (n : Dom.node) =
  match n.kind, n.host with
  | Fragment, Some h -> (match h.shadow with Some s -> s == n | None -> false)
  | _ -> false

let shadow_info (r : Dom.node) = Hashtbl.find_opt shadows r.id

let rec root (n : Dom.node) = match n.parent with Some p -> root p | None -> n

let rec shadow_including_root (n : Dom.node) =
  let r = root n in
  if is_shadow_root r then match r.host with Some h -> shadow_including_root h | None -> r else r

(* the elements a shadow root may be attached to: HTML's sectioning and
   text containers, and autonomous custom elements *)
let shadow_hosts = [ "article"; "aside"; "blockquote"; "body"; "div"; "footer"; "h1"; "h2"; "h3"; "h4"; "h5"; "h6";
                     "header"; "main"; "nav"; "p"; "section"; "span" ]

let valid_custom_name n =
  n <> "" && n.[0] >= 'a' && n.[0] <= 'z' && String.contains n '-'
  && String.for_all (fun c -> not (c >= 'A' && c <= 'Z') && not (ascii_whitespace c) && c <> '/' && c <> '>') n
  && not (List.mem n [ "annotation-xml"; "color-profile"; "font-face"; "font-face-src"; "font-face-uri";
                       "font-face-format"; "font-face-name"; "missing-glyph" ])

let attach_shadow (e : Dom.node) ~mode ~delegates_focus ~slot_assignment ~clonable ~serializable =
  (match e.kind with
   | Element { ns = Dom.Html; name; _ } when List.mem name shadow_hosts || valid_custom_name name -> ()
   | _ -> error "NotSupportedError" "this element cannot have a shadow root");
  match e.shadow with
  | Some r ->
    (* a declarative one of the same mode: emptied, and given *)
    (match shadow_info r with
     | Some i when i.declarative && i.mode = mode ->
       List.iter Dom.remove (Dom.children r); i.declarative <- false; r
     | _ -> error "NotSupportedError" "this element has a shadow root already")
  | None ->
    let r = Dom.fragment () in
    Dom.set_owner r (Dom.node_document e);
    Dom.set_shadow e r;
    Hashtbl.replace shadows r.id { mode; delegates_focus; slot_assignment; clonable; serializable; declarative = false };
    r

(* ---- slots ---- *)

let is_slot (n : Dom.node) = Dom.is_html n "slot"
let slot_name (n : Dom.node) = Option.value (Dom.attr n "name") ~default:""
let slottable (n : Dom.node) = match n.kind with Element _ | Text _ -> true | _ -> false
let slottable_name (n : Dom.node) = match n.kind with Element _ -> Option.value (Dom.attr n "slot") ~default:"" | _ -> ""

(* find a slot: the slot of the parent's shadow tree a slottable goes in *)
let find_slot ?(open_only = false) (n : Dom.node) =
  match n.parent with
  | None -> None
  | Some p ->
    match p.shadow with
    | None -> None
    | Some r ->
      let info = shadow_info r in
      if open_only && (match info with Some i -> i.mode <> "open" | None -> true) then None
      else if (match info with Some i -> i.slot_assignment = "manual" | None -> false) then
        Dom.find (fun s -> is_slot s && List.exists (fun x -> x == n) (Option.value (Hashtbl.find_opt manual s.id) ~default:[])) r
      else
        let nm = slottable_name n in
        Dom.find (fun s -> is_slot s && slot_name s = nm) r

(* find slottables: a slot's, from its shadow tree's host's children *)
let find_slottables (slot : Dom.node) =
  let r = root slot in
  if not (is_shadow_root r) then []
  else match r.host with
    | None -> []
    | Some host ->
      if (match shadow_info r with Some i -> i.slot_assignment = "manual" | None -> false) then
        List.filter (fun (x : Dom.node) -> match x.parent with Some p -> p == host | None -> false)
          (Option.value (Hashtbl.find_opt manual slot.id) ~default:[])
      else
        List.filter (fun c -> slottable c && match find_slot c with Some s -> s == slot | None -> false) (Dom.children host)

(* flattened: slots inside replaced by their own; a slot with none, its
   children (its fallback) *)
let rec flattened (slot : Dom.node) =
  let out = List.concat_map (fun s -> if is_slot s && is_shadow_root (root s) then flattened s else [ s ]) (find_slottables slot) in
  if out <> [] then out
  else List.concat_map (fun c ->
      if is_slot c && is_shadow_root (root c) then flattened c else if slottable c then [ c ] else []) (Dom.children slot)

(* the flat tree's children (CSS Scoping): a shadow host's are its shadow
   root's; a slot's (in a shadow tree), its assigned nodes, else its own *)
let flat_children (n : Dom.node) =
  match n.shadow with
  | Some r -> Dom.children r
  | None ->
    if is_slot n && is_shadow_root (root n) then
      (match find_slottables n with [] -> Dom.children n | l -> l)
    else Dom.children n

(* an element's parent element in the flat tree: the slot it is assigned
   to, a shadow root's host for its children, else its parent *)
let flat_parent (n : Dom.node) =
  match find_slot n, n.parent with
  | Some slot, _ -> Some slot
  | None, Some p when is_shadow_root p -> p.host
  | None, Some p when is_element p -> Some p
  | None, _ -> None

(* a walk of the flat tree, as Dom.walk is of the node tree: enter (true:
   its children too), leave; an explicit stack (a slot's assigned nodes are
   not its children: no pointers to follow) *)
let rec flat_walk ~enter ~leave (root : Dom.node) =
  (* no shadow trees anywhere: the flat tree is the node tree *)
  if Hashtbl.length shadows = 0 then Dom.walk ~enter ~leave root
  else flat_walk_stack ~enter ~leave root

and flat_walk_stack ~enter ~leave (root : Dom.node) =
  let stack = Stack.create () in
  if enter root then Stack.push (root, ref (flat_children root)) stack else leave root;
  while not (Stack.is_empty stack) do
    let n, kids = Stack.top stack in
    match !kids with
    | [] -> ignore (Stack.pop stack); leave n
    | c :: rest ->
      kids := rest;
      if enter c then Stack.push (c, ref (flat_children c)) stack else leave c
  done

let any_shadow () = Hashtbl.length shadows > 0

(* :defined: not an element awaiting its definition *)
let defined (n : Dom.node) =
  match n.kind with
  | Element { ns = Dom.Html; name; _ } ->
    not ((valid_custom_name name || Hashtbl.mem is_values n.id) && not (Hashtbl.mem ce_custom n.id))
  | _ -> true

(* ---- §4.11 splitting a Text node (its ranges' updates too) ---- *)

let split_text (n : Dom.node) offset =
  let data = match n.kind with Text { data; _ } -> data | _ -> "" in
  let len = units data in
  if offset > len then error "IndexSizeError" "the offset is past the data";
  let count = len - offset in
  let _, rest = split16 data offset in
  let doc = Option.value (Dom.node_document n) ~default:(Dom.document ()) in
  let nw = made doc (match n.kind with Text { cdata = true; _ } -> Dom.cdata rest | _ -> Dom.text rest) in
  (match n.parent with
   | Some parent ->
     ignore (insert nw parent n.next);
     let i = index n in
     each_range (fun r ->
         if r.sc == n && r.so > offset then (r.sc <- nw; r.so <- r.so - offset);
         if r.ec == n && r.eo > offset then (r.ec <- nw; r.eo <- r.eo - offset);
         if r.sc == parent && r.so = i + 1 then r.so <- r.so + 1;
         if r.ec == parent && r.eo = i + 1 then r.eo <- r.eo + 1)
   | None -> ());
  replace_data n offset count "";
  nw

(* ---- §5 ranges' algorithms ---- *)

let range_new (doc : Dom.node) =
  Mutex.protect ranges_lock (fun () ->
      let id = 1 + Hashtbl.fold (fun k _ m -> max k m) ranges 0 in
      Hashtbl.replace ranges id { sc = doc; so = 0; ec = doc; eo = 0 }; id)

let range id = match Mutex.protect ranges_lock (fun () -> Hashtbl.find_opt ranges id) with
  | Some r -> r | None -> error "InvalidStateError" "no such range"

let is_char_data = is_character_data

(* a boundary point's position against another (§5.2): -1 before, 0
   equal, 1 after *)
let rec bp_position (na, oa) (nb, ob) =
  if na == nb then compare oa ob
  else if (position nb na) land 4 <> 0 then - (bp_position (nb, ob) (na, oa))   (* na follows nb *)
  else if inclusive_ancestor na nb then begin
    let rec up (c : Dom.node) = match c.parent with Some p when p != na -> up p | _ -> c in
    let child = up nb in
    if index child < oa then 1 else -1
  end else -1

let collapsed r = r.sc == r.ec && r.so = r.eo

let set_boundary r ~start (node : Dom.node) offset =
  (match node.kind with Doctype _ -> error "InvalidNodeTypeError" "a doctype is not a boundary" | _ -> ());
  if offset > length node then error "IndexSizeError" "the offset is past the node's length";
  if start then begin
    if root r.sc != root node || bp_position (node, offset) (r.ec, r.eo) > 0 then (r.ec <- node; r.eo <- offset);
    r.sc <- node; r.so <- offset
  end else begin
    if root r.sc != root node || bp_position (node, offset) (r.sc, r.so) < 0 then (r.sc <- node; r.so <- offset);
    r.ec <- node; r.eo <- offset
  end

let parent_of (n : Dom.node) = match n.parent with Some p -> p | None -> error "InvalidNodeTypeError" "the node has no parent"

let select_node r (n : Dom.node) =
  let p = parent_of n in
  let i = index n in
  r.sc <- p; r.so <- i; r.ec <- p; r.eo <- i + 1

let select_contents r (n : Dom.node) =
  (match n.kind with Doctype _ -> error "InvalidNodeTypeError" "a doctype" | _ -> ());
  r.sc <- n; r.so <- 0; r.ec <- n; r.eo <- length n

let common_ancestor r =
  let rec up (c : Dom.node) = if inclusive_ancestor c r.ec then c else match c.parent with Some p -> up p | None -> c in
  up r.sc

(* contained: (node, 0) after the start, (node, length) before the end;
   partially: an inclusive ancestor of one boundary's node, not of the other's *)
let contained r (n : Dom.node) =
  root n == root r.sc && bp_position (n, 0) (r.sc, r.so) > 0 && bp_position (n, length n) (r.ec, r.eo) < 0
let partially r (n : Dom.node) = inclusive_ancestor n r.sc <> inclusive_ancestor n r.ec

let clone_part (n : Dom.node) offset count =
  let c = clone ~deep:false n in
  (match n.kind, c.kind with
   | (Text { data; _ } | Comment { data } | Pi { data; _ }), (Text t) -> t.data <- sub16 data offset count
   | (Text { data; _ } | Comment { data } | Pi { data; _ }), (Comment t) -> t.data <- sub16 data offset count
   | (Text { data; _ } | Comment { data } | Pi { data; _ }), (Pi t) -> t.data <- sub16 data offset count
   | _ -> ());
  c

let new_range_like ~sc ~so ~ec ~eo = { sc; so; ec; eo }

(* extract (and clone: [keep]) the contents (§5.5's algorithms) *)
let rec contents ~keep r =
  let doc = Option.value (Dom.node_document r.sc) ~default:(Dom.document ()) in
  let frag = made doc (Dom.fragment ()) in
  if collapsed r then frag
  else begin
    let osn = r.sc and oso = r.so and oen = r.ec and oeo = r.eo in
    if osn == oen && is_char_data osn then begin
      ignore (append (clone_part osn oso (oeo - oso)) frag);
      if not keep then replace_data osn oso (oeo - oso) "";
      frag
    end else begin
      let ca = common_ancestor r in
      let kids = Dom.children ca in
      let first_partial = if inclusive_ancestor osn oen then None else List.find_opt (partially r) kids in
      let last_partial = if inclusive_ancestor oen osn then None else List.find_opt (partially r) (List.rev kids) in
      let contained_children = List.filter (contained r) kids in
      if List.exists is_doctype contained_children then error "HierarchyRequestError" "a doctype in the range";
      if not keep then begin
        let nn, no =
          if inclusive_ancestor osn oen then (osn, oso)
          else
            let rec up (x : Dom.node) = match x.parent with
              | Some p when not (inclusive_ancestor p oen) -> up p | _ -> x in
            let rn = up osn in
            (parent_of rn, index rn + 1) in
        r.sc <- nn; r.so <- no; r.ec <- nn; r.eo <- no
      end;
      (match first_partial with
       | Some c when is_char_data c ->
         ignore (append (clone_part osn oso (length osn - oso)) frag);
         if not keep then replace_data osn oso (length osn - oso) ""
       | Some c ->
         let cl = clone ~deep:false c in
         ignore (append cl frag);
         let sub = new_range_like ~sc:osn ~so:oso ~ec:c ~eo:(length c) in
         ignore (append (contents ~keep sub) cl)
       | None -> ());
      List.iter (fun c -> ignore (append (if keep then clone ~deep:true c else c) frag)) contained_children;
      (match last_partial with
       | Some c when is_char_data c ->
         ignore (append (clone_part oen 0 oeo) frag);
         if not keep then replace_data oen 0 oeo ""
       | Some c ->
         let cl = clone ~deep:false c in
         ignore (append cl frag);
         let sub = new_range_like ~sc:c ~so:0 ~ec:oen ~eo:oeo in
         ignore (append (contents ~keep sub) cl)
       | None -> ());
      frag
    end
  end

let delete_contents r =
  if not (collapsed r) then begin
    let osn = r.sc and oso = r.so and oen = r.ec and oeo = r.eo in
    if osn == oen && is_char_data osn then replace_data osn oso (oeo - oso) ""
    else begin
      (* the contained nodes whose parents are not contained, in tree order *)
      let out = ref [] in
      Dom.walk (common_ancestor r) ~leave:ignore ~enter:(fun n ->
          if contained r n then (out := n :: !out; false) else true);
      let to_remove = List.rev !out in
      let nn, no =
        if inclusive_ancestor osn oen then (osn, oso)
        else
          let rec up (x : Dom.node) = match x.parent with
            | Some p when not (inclusive_ancestor p oen) -> up p | _ -> x in
          let rn = up osn in
          (parent_of rn, index rn + 1) in
      if is_char_data osn then replace_data osn oso (length osn - oso) "";
      List.iter (fun n -> remove n) to_remove;
      if is_char_data oen then replace_data oen 0 oeo "";
      r.sc <- nn; r.so <- no; r.ec <- nn; r.eo <- no
    end
  end

let insert_node r (node : Dom.node) =
  (match r.sc.kind with
   | Pi _ | Comment _ -> error "HierarchyRequestError" "a range in a comment or a processing instruction"
   | Text _ when r.sc.parent = None -> error "HierarchyRequestError" "a range in a text with no parent"
   | _ -> ());
  if r.sc == node then error "HierarchyRequestError" "the node is the range's start";
  let reference = match r.sc.kind with
    | Text _ -> Some r.sc
    | _ -> List.nth_opt (Dom.children r.sc) r.so in
  let parent = match reference with Some x -> parent_of x | None -> r.sc in
  ensure_pre_insert_validity node parent reference [];
  let reference = match r.sc.kind with Text _ -> Some (split_text r.sc r.so) | _ -> reference in
  let reference = match reference with Some x when x == node -> node.next | x -> x in
  if node.parent <> None then remove node;
  let new_offset = (match reference with Some x -> index x | None -> length parent)
                   + (match node.kind with Fragment -> length node | _ -> 1) in
  let was_collapsed = collapsed r in
  ignore (pre_insert node parent reference);
  if was_collapsed then (r.ec <- parent; r.eo <- new_offset)

let surround r (np : Dom.node) =
  let partial_non_text = ref false in
  Dom.walk (common_ancestor r) ~leave:ignore ~enter:(fun n ->
      if partially r n && not (is_text n) && n != common_ancestor r then partial_non_text := true; true);
  if !partial_non_text then error "InvalidStateError" "a node other than text is partly in the range";
  (match np.kind with
   | Document _ | Doctype _ | Fragment -> error "InvalidNodeTypeError" "this node cannot surround"
   | _ -> ());
  let frag = contents ~keep:false r in
  if np.first_child <> None then replace_all None np;
  insert_node r np;
  ignore (append frag np);
  select_node r np

let range_text r =
  let piece (n : Dom.node) a b = match n.kind with Text { data; _ } -> sub16 data a (b - a) | _ -> "" in
  if r.sc == r.ec && is_text r.sc then piece r.sc r.so r.eo
  else begin
    let b = Buffer.create 64 in
    if is_text r.sc then Buffer.add_string b (piece r.sc r.so (length r.sc));
    Dom.walk (common_ancestor r) ~leave:ignore ~enter:(fun n ->
        (if is_text n && contained r n then match n.kind with Text { data; _ } -> Buffer.add_string b data | _ -> ());
        true);
    if is_text r.ec then Buffer.add_string b (piece r.ec 0 r.eo);
    Buffer.contents b
  end

let compare_point r (n : Dom.node) offset =
  if root n != root r.sc then error "WrongDocumentError" "another tree's node";
  (match n.kind with Doctype _ -> error "InvalidNodeTypeError" "a doctype" | _ -> ());
  if offset > length n then error "IndexSizeError" "the offset is past the node's length";
  if bp_position (n, offset) (r.sc, r.so) < 0 then -1
  else if bp_position (n, offset) (r.ec, r.eo) > 0 then 1
  else 0

let intersects r (n : Dom.node) =
  if root n != root r.sc then false
  else match n.parent with
    | None -> true
    | Some p ->
      let i = index n in
      bp_position (p, i) (r.ec, r.eo) < 0 && bp_position (p, i + 1) (r.sc, r.so) > 0

(* ---- a document gone (its page closed): what the tables above keep of
   its nodes forgotten (one node kept keeps its whole tree) ---- *)
(* [forget_also]: the other modules' tables, given whether an id is one
   of its nodes' (a node kept there keeps its whole tree: mynos-mjac) *)
let forget_also : ((int -> bool) -> unit) list ref = ref []
let forget (doc : Dom.node) =
  Dom.forget_lost doc;
  (* (its templates' inert document: not in its tree, so not one of its
     nodes below; kept, it kept its lost parents (Dom.lost), and through
     their templates the whole page: 5.5 MB a load of YouTube, mynos-mmew) *)
  (match Hashtbl.find_opt inert doc.id with
   | Some i -> Dom.forget_lost i; Hashtbl.remove inert i.id; Hashtbl.remove inert doc.id
   | None -> ());
  let ids = Hashtbl.create 1024 in
  let rec walk (n : Dom.node) =
    Hashtbl.replace ids n.id ();
    List.iter walk (Dom.children n);
    Option.iter walk n.content;
    Option.iter walk n.shadow in
  walk doc;
  let drop t = Hashtbl.filter_map_inplace (fun k v -> if Hashtbl.mem ids k then None else Some v) t in
  (* (a node taken out of the page, and kept in a table, points to its
     document: the page's all the same) *)
  let mine (n : Dom.node) = Hashtbl.mem ids n.id || (match Dom.node_document n with Some d -> Hashtbl.mem ids d.id | None -> false) in
  let dropn t = Hashtbl.filter_map_inplace (fun _ n -> if mine n then None else Some n) t
  and dropl t = Hashtbl.filter_map_inplace (fun _ l -> match List.filter (fun n -> not (mine n)) l with [] -> None | l -> Some l) t in
  (* (the element the pointer was over as the page closed) *)
  Atomic.set hovered (List.filter (fun (_, n) -> not (mine n)) (Atomic.get hovered));
  dropn inert; dropn parser_form; dropn fullscreen; dropn focused; dropl manual; dropl autofocus_candidates;
  drop is_values; drop ce_custom; drop dirty_value; drop dirty_checked; drop dirty_selected; drop field_sel; drop field_text; drop chosen_files; drop inert;
  drop parser_form; drop face; drop shadows; drop manual;
  drop popover_open; drop dialog_modal; drop fullscreen; drop autofocus_candidates; drop Dom.scripted;
  List.iter (fun f -> f (Hashtbl.mem ids)) !forget_also;
  Hashtbl.remove focused doc.id;
  Mutex.protect mo_lock (fun () ->
      Hashtbl.iter (fun id n -> if mine n then Hashtbl.remove registered id) watched;
      drop registered; dropn watched; dropl reg_nodes;
      Hashtbl.filter_map_inplace (fun _ q -> Some (List.filter (fun r -> not (mine r.target)) q)) queues);
  Mutex.protect ranges_lock (fun () ->
      Hashtbl.filter_map_inplace (fun _ r -> if mine r.sc || mine r.ec then None else Some r) ranges)
