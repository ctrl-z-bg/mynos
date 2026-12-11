(** The document's tree (doc/decisions/browser.md).

    Nodes are linked to their parent and their siblings, as in the DOM of
    the specifications: inserting and removing are O(1), and every walk
    over the tree is a loop, never a recursion as deep as the tree
    (the plan's rule 3). Each node has an [id], unique in the program:
    the handle by which JavaScript will name it (rule 2). *)

type ns = Html | Svg | Mathml | Other_ns of string | Null_ns
(** An element's namespace: HTML's, SVG's, MathML's, another (a URI), none *)

type attr_ns = No_ns | Xlink | Xml | Xmlns | Attr_ns of string
(** An attribute's namespace: the attributes of SVG and MathML elements
    the parser adjusts ([xlink:href], [xml:lang], [xmlns]...), those
    setAttributeNS gives one (another: a URI) *)

type attr = { name : string; value : string; ans : attr_ns }
(** [name]: the qualified name, as [getAttribute] knows it ([xlink:href]);
    in lower case on HTML elements. In a namespace, its prefix the part
    before its first colon: {!attr_local}, {!attr_prefix} *)

type quirks = No_quirks | Quirks | Limited_quirks

type kind =
  | Document of { mutable quirks : quirks; mutable ctype : string }
      (** [ctype]: its content type ("text/html": an HTML document, else an XML one) *)
  | Fragment                (** a document fragment: a template's contents, a parsed fragment *)
  | Doctype of { name : string; public_id : string; system_id : string }
  | Element of { name : string; ns : ns; prefix : string; mutable attrs : attr list }
      (** [name]: the local name, in lower case for HTML elements, with
          SVG's camel case where the specification adjusts it; [prefix]:
          its namespace prefix, or "" *)
  | Text of { mutable data : string; cdata : bool }
      (** [cdata]: a CDATA section (the DOM's: a kind of text; an XML document's) *)
  | Comment of { mutable data : string }
  | Pi of { target : string; mutable data : string }   (* a processing instruction *)

type node = private {
  id : int;
  kind : kind;
  mutable parent : node option;
  mutable first_child : node option;
  mutable last_child : node option;
  mutable prev : node option;
  mutable next : node option;
  mutable content : node option;   (** a template's contents (a [Fragment]) *)
  mutable cls : string list option;   (** the class attribute, split: see {!classes} *)
  mutable owner : node option;
  (** its node document (the DOM's), which inserting it sets; a document's: None *)
  mutable host : node option;      (** a template's contents: the template; a shadow root: its host *)
  mutable shadow : node option;    (** a shadow host: its shadow root (a fragment whose host it is) *)
}

(** {1 Making nodes} *)

val document : ?ctype:string -> unit -> node
(** a document, of a content type ("text/html", the default: an HTML document) *)
val fragment : unit -> node
val element : ?ns:ns -> ?attrs:(string * string) list -> string -> node
val element_with : ?prefix:string -> ns -> string -> attr list -> node
val text : string -> node
val cdata : string -> node
val comment : string -> node
val pi : string -> string -> node

val generated_id : node -> string -> int
  (** the id of [generated_box]'s node (negative: no element's) *)
val generated_box : node -> string -> string -> node
(** [generated_box e which text]: the box of [e]'s ::before or ::after
    ([which]: "before", "after") whose content is [text], for laying it out
    as any box (CSS Pseudo-Elements 4: they are boxes, of their own
    display type, as if [e]'s first or last child): an element named
    "::before" or "::after" whose parent is [e] (not among [e]'s children)
    with one text child; its id and its text's are negative, made from
    [e]'s, never a node's of the document *)

val originating : node -> node
(** a node, or for a {!generated_box} (or its text) the element it
    belongs to (what a click on it is on) *)
(** [pi target data]: a processing instruction *)
val doctype : ?public_id:string -> ?system_id:string -> string -> node
val set_content : node -> node -> unit
(** [set_content template fragment] *)

val set_shadow : node -> node -> unit

(** The tree's changes, by anyone (scripts, the parser): a count that
    moves at each insertion, removal, text replaced or appended, shadow
    root attached, slot assignment changed (a [slot] or [name] attribute,
    assign()), a <link>'s or <style>'s attributes, a sheet a script
    changed (CSSOM) or adopted. [mutated] moves it, for the changes made outside this
    module. *)
val mutations : int Atomic.t
val mutated : unit -> unit
(* the changes that may change a document's style sheets: a <style> or
   <link> inserted or removed (or a subtree holding one), a <style>'s text,
   their attributes, a script's CSSOM edits (Style.sources) *)
val sheet_changes : int Atomic.t
val sheets_changed : unit -> unit
(* whether a node is inside a <style> (its text a part of a sheet's) *)
val in_style : node -> bool
(* the parents that lost a child (a removal, a move) since their
   document's layout last took them: those [take_lost] keeps, taken; its
   table forgotten when it grew too large, [lost_gen] moved on then *)
val lost_gen : int Atomic.t
val take_lost : node -> (node -> bool) -> node list
(* a document closed: its parents that lost a child forgotten *)
val forget_lost : node -> unit

(** An id attribute's changes (set, changed, removed): a count. *)
val id_changes : int Atomic.t
(** The subtrees inserted and the elements whose id changed since the
    [n]th (the count now, {!ids_logged}), and the count now; [None]: some
    of them no longer told (too many since). For an index of ids kept up
    to date (Dom_api.by_id). *)
val ids_logged : unit -> int
val ids_since : int -> (node list * int) option
val attr_changes : int Atomic.t
(** One more at each change of an element's attributes ([set_attrs]) *)
(** [set_shadow host root]: a shadow root (a fragment) attached *)

val set_content_target : node -> node -> unit
(** [set_content_target template root]: what a template's children go in
    (a declarative shadow root: its host stays its host) *)

(** {1 Namespaces, documents} *)

val html_ns : string
val svg_ns : string
val mathml_ns : string
val xlink_ns : string
val xml_ns : string
val xmlns_ns : string
val ns_uri : ns -> string option
val ns_of_uri : string option -> ns
val attr_ns_uri : attr_ns -> string option
val attr_ns_of_uri : string option -> attr_ns
val attr_local : attr -> string
val attr_prefix : attr -> string option

val node_document : node -> node option
(** A node's document: a document's is itself; a node's never inserted
    nor given one, None *)

val set_owner : node -> node option -> unit
val set_owner_tree : node -> node option -> unit
(** The node and its descendants', a document's excepted (adopting) *)

val content_type : node -> string
val is_html_document : node -> bool

(** {1 Changing the tree} *)

val append : node -> node -> unit
(** [append parent child]: [child] (taken from where it was) as the last
    child of [parent], its document (and its descendants') the parent's. *)

val insert_before : node -> node -> node option -> unit
(** [insert_before parent child reference]: before [reference], a child of
    [parent]; at the end when [None]. *)

(** told of a node taken out of its parent, before it is (the removing
    steps the layout's state needs: Nodes) *)
val on_remove : (node -> unit) ref

(** told of a node inserted (with its subtree), after it is *)
val on_insert : (node -> unit) ref

val remove : node -> unit
(** Out of its parent; its own children stay with it. *)

val set_attrs : node -> attr list -> unit
val set_data : node -> string -> unit
(** A text's, a comment's or a processing instruction's data replaced
    (every change of it goes through here: {!touch}). *)

(** {1 Copies of the tree (jsd's: doc/decisions/libdom.md)} *)

val watched : int Atomic.t
(** How many copies are kept: none, {!on_touch} is not called. *)

val on_touch : (node -> bool -> unit) ref
(** Told of each node whose own state changed (false): its kind's data,
    its attributes, its links (owner, host, content, shadow); or whose
    children changed (true). *)

val touch : node -> unit
val touch_kids : node -> unit

val replica : int -> kind -> node
(* the nodes' id counter (jsd's copies count from 2^40: libdom); [with_ids
   ids f]: [f]'s nodes made under [ids], in order (those jsd's copy made);
   [recording_ids f]: [f]'s answer and the ids of the nodes it made *)
val next_id : int Atomic.t
val with_ids : int list -> (unit -> 'a) -> 'a
val recording_ids : (unit -> 'a) -> 'a * int list
(** A copy's node: the id of the node it copies, no links yet. *)

val set_links : node -> owner:node option -> host:node option -> content:node option -> shadow:node option -> unit
(* the documents parsed with scripting enabled (the HTML Standard's
   scripting flag: their noscript elements raw text, not rendered) *)
val scripted : (int, unit) Hashtbl.t
val set_quirks : node -> quirks -> unit

(** {1 Reading it} *)

val name : node -> string
(** An element's local name; [""] for the other nodes. *)

val ns : node -> ns option
(** An element's namespace; [None] for the other nodes. *)

val is_html : node -> string -> bool
(** [is_html n "p"]: [n] is an HTML element named [p]. *)

val attr : node -> string -> string option
val attrs : node -> attr list
val classes : node -> string list
(** The names of the class attribute, split at white space (kept). *)

val children : node -> node list

val walk : enter:(node -> bool) -> leave:(node -> unit) -> node -> unit
(** The subtree in document order: [enter n] before [n]'s children (which
    are skipped if it returns [false]), [leave n] after them. A loop, in
    constant stack. A template's contents are not part of the walk. *)

val iter : (node -> unit) -> node -> unit
(** Every node of the subtree, in document order. *)

val find : (node -> bool) -> node -> node option
(** The first node of the subtree, in document order, that satisfies it. *)

val text_content : node -> string
(** The text of the subtree's text nodes, joined. *)

val count : node -> int
(** How many nodes the subtree has. *)
