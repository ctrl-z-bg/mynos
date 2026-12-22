(* Layout: CSS's visual formatting model, as far as M5 goes.

   - Block boxes: widths (auto, lengths, shrink-to-fit), auto margins,
     borders, padding, heights; margins collapsing between siblings and
     through a parent's top and bottom.
   - Inline formatting: lines broken at spaces, white-space, text-align,
     text-indent, line-height, vertical-align (sub, super, middle),
     inline-blocks as boxes in the line.
   - Floats (left, right) in their block formatting context: lines and
     new formatting contexts are shortened beside them; clear.
   - Positioning: relative offsets; absolute and fixed boxes, placed in
     their containing block once it is laid out.
   - overflow: hidden clips; flexbox; grid (template areas, tracks in px,
     fr, minmax, repeat, auto; line numbers; auto-placement); tables
     (automatic layout, colspan, rowspan).

   The result is a display list in page coordinates, and the links'
   rectangles. Boxes are measured by laying them out "dry" (nothing
   emitted), the results cached by element and width, so that flexbox,
   grid and tables can size their children before placing them. Until M2
   text is measured in the window's font, Terminus, 8 x 16 pixels
   (Metrics); until M4 an image is its alt text or a frame.

   Block boxes nest at most [max_depth] deep; deeper ones flow inline, so
   the recursion of layout is bounded however deep the page (the plan's
   rule 3). *)

open Style

(* (ARIADNE_DEBUG) time spent in some of the layout's parts, told with a
   slow layout's profile: calls, and inclusive CPU seconds *)
let prof_on = Sys.getenv_opt "ARIADNE_DEBUG" <> None || Sys.getenv_opt "ARIADNE_STATS" <> None
let prof_acc : (string, int ref * float ref) Hashtbl.t = Hashtbl.create 8
(* (the same over the layouts since take_window_profile: ARIADNE_DEBUG's
   every 10 s) *)
let prof_win : (string, int ref * float ref) Hashtbl.t = Hashtbl.create 8
let take_window_profile () =
  let l = Hashtbl.fold (fun k (c, t) acc -> (k, !c, !t) :: acc) prof_win [] in
  Hashtbl.reset prof_win;
  List.sort (fun (_, _, a) (_, _, b) -> compare b a) l
  |> List.map (fun (k, c, t) -> Printf.sprintf "%s %d (%.0f ms)" k c (t *. 1000.)) |> String.concat ", "
(* (self time: the timed parts within a part not counted in it) *)
let prof_inner = ref 0.
let timed name f =
  if not prof_on || not (Domain.is_main_domain ()) then f ()
  else begin
    let outer = !prof_inner in
    prof_inner := 0.;
    let t0 = Sys.time () in
    let finish () =
      let dt = Sys.time () -. t0 in
      let self = dt -. !prof_inner in
      prof_inner := outer +. dt;
      (match Hashtbl.find_opt prof_win name with
       | Some (c, t) -> incr c; t := !t +. self
       | None -> Hashtbl.replace prof_win name (ref 1, ref self));
      match Hashtbl.find_opt prof_acc name with
      | Some (c, t) -> incr c; t := !t +. self
      | None -> Hashtbl.replace prof_acc name (ref 1, ref self) in
    match f () with
    | r -> finish (); r
    | exception e -> finish (); raise e
  end

(* ---- text metrics: the fonts (M2) ---- *)

module Metrics = struct
  (* the font a style's text is in *)
  let font (st : Style.t) = timed "font_for" (fun () -> Fonts.font_for st)
  let width st s = let f = font st in timed "width" (fun () -> Fonts.width f s)
  let line_height (st : Style.t) =
    max 1 (match st.line_height with
        | Lh_normal -> (font st).line
        | Lh_px p -> int_of_float (Float.round p)
        | Lh_factor f -> int_of_float (Float.round (f *. st.font_size)))
end

(* ---- the display list ---- *)

(* a group's layer tag when it is none (the elements' ids, a pseudo-element's negative, are tags) *)
let no_layer = min_int

type item =
  | Fill of { x : int; y : int; w : int; h : int; color : Argb.t }
  | Text of { x : int; y : int; s : string; color : Argb.t; font : Fonts.font }
      (** [y]: the baseline *)
  | Image of { x : int; y : int; w : int; h : int; src : string; clip : (int * int * int * int) option; op : int }
      (** a picture (its src attribute as written) drawn w x h; [clip]: x0,
          y0, x1, y1, outside which it is not drawn *)
  | Bg of { x : int; y : int; w : int; h : int; layer : Style.layer; tint : int option;
            clip : (int * int * int * int) option; op : int }
  | Control of { x : int; y : int; w : int; h : int; node : Dom.node; font : Fonts.font; color : int;
                 paint : bool;
                 pt : int; pb : int;   (* its padding above and below its content box: its text's room *)
                 wrap : bool }   (* its text wrapped at its width (a textarea's, white-space) *)
  | Gradient of { x : int; y : int; w : int; h : int; g : Style.gradient; clip : (int * int * int * int) option; op : int }
  | Frame of { x : int; y : int; w : int; h : int; node : Dom.node; clip : (int * int * int * int) option }
      (** an iframe's content box: the window draws the document it holds
          there (a page of its own) *)
  | Group of { m : float array; items : item array; gx : int; gy : int; gw : int; gh : int;
               clip : (int * int * int * int) option; round : rrect option; sticky : sticky option;
               mask : item array option; alpha : int; layer : int }
      (** a transformed element's items (CSS Transforms), in their painting
          order, as laid out (within gx, gy, gw x gh), drawn through [m]
          (a, b, c, d, e, f: x' = a x + c y + e, y' = b x + d y + f, in the
          page); [clip]: its ancestors' (x0, y0, x1, y1), after the
          transform; [round]: a rounded box (border-radius) its items are
          cut to, before the transform; [sticky]: a sticky box's items,
          moved as the scroll makes it stick ({!scrolled}); [mask]: its
          items seen only where these are drawn (background-clip: text:
          a box's background, its text drawn white, in the same place) *)
  | Round of { x : int; y : int; w : int; h : int; r : float array; hole : rrect option; color : Argb.t;
               sides : Argb.t array option; clip : (int * int * int * int) option }
      (** a rounded box filled (border-radius: a background's colour), or
          the ring between it and [hole] (a border); [r]: the corners'
          radii, top left (x, y), top right, bottom right, bottom left;
          [sides]: a ring's colours, top, right, bottom, left (-1: none),
          instead of [color] *)

(* a sticky box (CSS Positioned Layout 3 §3.4): its element; its border
   box as laid out (in flow, as a relative one at 0); its insets (top,
   right, bottom, left); its containing block, its parent's content box
   (its element, the widths of its border and padding: top, right, bottom,
   left; the box itself, known once the page is laid out); its scroll
   container's element (None: the viewport) *)
and sticky = { kid : int; kx : int; ky : int; kw : int; kh : int; kins : Style.length array;
               kcb : int; kpad : int array; kcbr : (int * int * int * int) option; kport : int option }

(* a rounded rectangle: x, y, w, h and its radii (as Round's) *)
and rrect = { rx : int; ry : int; rw : int; rh : int; rr : float array }
      (** a gradient filling the box: the painter draws it in bands ({!bands}) *)
      (** a form control's box (its frame is Fills): the painter draws what
          it shows ({!Forms.shown}) unless [paint] is false (a button
          element, whose content is laid out); the window's clicks find it *)
      (** a box's background picture (or mask: its alpha in [tint]),
          painted in the box x, y, w, h: its tiles from {!tiles} *)

type link = { lx : int; ly : int; lw : int; lh : int; href : string; anode : Dom.node;   (* its <a> *)
              lstick : int }   (* inside a sticky box: its element, else 0 *)

(* a word's (or a space's) text, where a caret can be: its text node, the
   bytes of its data it shows (start, end), what it shows, its font *)
type tsrc = { tnode : Dom.node; tstart : int; tend : int; tshown : string; tfont : Fonts.font }

(* an element's box: what is under the pointer (a script's click target) *)
type hit = { hx : int; hy : int; hw : int; hh : int; hnode : Dom.node;
             hpe : bool;                 (* found by hit testing (pointer-events not none, visible) *)
             hz : (int * int) list;      (* its place in the painting order (the items' zkey) *)
             ho : int list;              (* ... at the same level: tree order (the items' order key) *)
             htext : tsrc option;        (* a word's or space's: its text (carets) *)
             hstick : int;               (* inside a sticky box: its element (its innermost), else 0 *)
             hclip : (int * int * int * int) option;
             (* the overflow clip it is cut by (x0, y0, x1, y1), as its
                items are: hit testing misses it outside (CSS Overflow 3:
                clipped content is not hit); its scrollable overflow,
                the whole box *)
             hu : (int * int * int * int) option }
             (* under a transform (its own or an ancestor's): its box as
                laid out, before any (x, y, w, h); hx... are then the
                transformed box's bounds. CSSOM View's offset and client
                sizes are the laid out box's, getBoundingClientRect the
                transformed one's *)

type page = {
  items : item array;
  links : link array;
  height : int;
  background : int;                  (* the canvas *)
  canvas : int option;               (* ... if the document sets it (a frame's is transparent if not) *)
  anchors : (string * int) list;     (* ids, and where they are *)
  hits : hit array;                  (* the block-level boxes, in the order laid out (inner after outer) *)
  frags : hit array;                 (* the inline boxes: words, pictures, inline-blocks, and their elements *)
  unsized : string list;             (* pictures whose size was asked for and not known *)
  grids : (int * (string * string)) list;   (* grid containers' tracks as getComputedStyle resolves them *)
  scrollers : (int * scroller) list;  (* the scroll containers (overflow auto, scroll), by element *)
  pins : pins;                       (* the boxes fixed to the viewport *)
  sticks : pins;                     (* the items holding sticky boxes, the hits, frags, links in them *)
  view : int * int;                  (* the viewport's size it was laid out for *)
  base : page option;                (* {!scrolled}: the page as laid out *)
  mutable shifted : (int * int * page) option;   (* the last {!scrolled} *)
  mutable zoomed : (float * page) option;        (* the last {!zoom} of it *)
  zoom_of : (float * page) option;   (* {!zoom}: the factor, and the page as laid out *)
}

(* the boxes fixed to the viewport (position: fixed: CSS 2 §9.6.1, their
   containing block the viewport, CSS 2 §10.1; they do not move as the
   page scrolls): their entries, as indices in items, hits, frags and
   links, and their scroll containers' elements *)
and pins = { pitems : int array; phits : int array; pfrags : int array; plinks : int array; pscrollers : int list }

(* a scroll container (CSS Overflow 3): its element, its padding box (page
   coordinates, as laid out, not scrolled), its scrollable overflow's
   size (scrollWidth, scrollHeight), the axes it scrolls on, and the
   offsets it was laid out at *)
and scroller = { snode : Dom.node; spx : int; spy : int; spw : int; sph : int; sext_w : int; sext_h : int;
                 sxs : bool; sys : bool; sleft : int; stop : int;
                 (* (sxs, sys: the axes it scrolls in, a script's scroll
                    too: overflow auto, scroll or hidden; uxs, uys: the
                    user's, the wheel's and the keys': not hidden) *)
                 uxs : bool; uys : bool;
                 sbar : bool (* its scrollbar shown: not scrollbar-width: none *) }

(* a float's margin box, in page coordinates *)
type flt = { left : bool; fx : int; fy : int; fw : int; fh : int }

(* a block formatting context: its floats *)
type bfc = { mutable floats : flt list }

(* an absolutely positioned box waiting for its containing block, with its
   static position *)
(* a flex container's positioned child: where its static position goes
   (CSS Flexbox §4.1: as the container's sole flex item), the container's
   axis and alignment, its content box's size *)
type flex_static = { fcolumn : bool; freverse : bool; fwrap_rev : bool; fjustify : string; falign : string;
                     fw : int; fh : int }

type pending = { pn : Dom.node; pst : Style.t; sx : int; sy : int;
                 parea : (int option * int option * int option * int option) option;
                 pflex : flex_static option;
                 pkeep : bool;    (* a grid container's descendant (not child): its own static position kept *)
                 pkey : int list;     (* its place in tree order: the order key of what was emitted before it *)
                 pnum : int;          (* ... and among the positioned boxes there, with nothing emitted between them *)
                 pmarked : bool }     (* a fixed box in a stacking context: its mark emitted (fixed_mark) *)
                 (* a grid container's child: its grid area's left, right, top, bottom (None: the padding edge) *)

(* what [block] gives back *)
type result = {
  h : int;            (* the border box's height *)
  w : int;            (* the border box's width *)
  mt : int;           (* the top margin, with what collapsed in through it *)
  mb : int;
  fbl : int;          (* its first and last in-flow line boxes' baselines, from the y it was *)
  lbl : int;          (* given (its margin's top); -1: none (an inline-block's baseline) *)
}

(* a box laid out before (incremental layout): where and how, and what it
   gave: its items, links, boxes, anchors, its result *)
(* The layout's output buffers: a growable array whose slices, appends
   and final arrays are single copies (Array.sub, Array.blit, in C);
   Dynarray's are loops of a call an element, in bytecode: a replayed
   block's items, a block's record of its own, copied an item at a time,
   were half of a script's forced layout (mynos-3a9g.89). Never of floats
   (its spare slots hold 0) *)
module Buf : sig
  type 'a t
  val create : unit -> 'a t
  val length : 'a t -> int
  val get : 'a t -> int -> 'a
  val set : 'a t -> int -> 'a -> unit
  val add_last : 'a t -> 'a -> unit
  val truncate : 'a t -> int -> unit
  val to_array : 'a t -> 'a array
  val sub : 'a t -> int -> int -> 'a array
  val append_array : 'a t -> 'a array -> unit
  val iter : ('a -> unit) -> 'a t -> unit
  val fold_left : ('b -> 'a -> 'b) -> 'b -> 'a t -> 'b
end = struct
  type 'a t = { mutable arr : 'a array; mutable len : int }
  let spare () : 'a = Obj.magic 0
  let create () = { arr = [||]; len = 0 }
  let length b = b.len
  let get b i = if i < 0 || i >= b.len then invalid_arg "Buf.get" else Array.unsafe_get b.arr i
  let set b i x = if i < 0 || i >= b.len then invalid_arg "Buf.set" else Array.unsafe_set b.arr i x
  let grow b need =
    let a = Array.make (max need (max 64 (2 * Array.length b.arr))) (spare ()) in
    Array.blit b.arr 0 a 0 b.len; b.arr <- a
  let add_last b x =
    if b.len >= Array.length b.arr then grow b (b.len + 1);
    Array.unsafe_set b.arr b.len x; b.len <- b.len + 1
  let truncate b n = if n >= 0 && n < b.len then (Array.fill b.arr n (b.len - n) (spare ()); b.len <- n)
  let to_array b = Array.sub b.arr 0 b.len
  let sub b from n = if from < 0 || n < 0 || from + n > b.len then invalid_arg "Buf.sub" else Array.sub b.arr from n
  let append_array b a =
    let n = Array.length a in
    if b.len + n > Array.length b.arr then grow b (b.len + n);
    Array.blit a 0 b.arr b.len n; b.len <- b.len + n
  let iter f b = for i = 0 to b.len - 1 do f (Array.unsafe_get b.arr i) done
  let fold_left f acc b = let r = ref acc in for i = 0 to b.len - 1 do r := f !r (Array.unsafe_get b.arr i) done; !r
end

(* an inline svg's picture (Svg.data_url), at its size; clean: nothing in
   it changed since *)
type svg_kept = { mutable sw : int; mutable sh : int; s_url : string; mutable s_clean : bool }

type recorded = {
  r_x : int; r_y : int; r_cw : int; r_fw : int option; r_fh : int option; r_valign : int; r_cbh : int option;
  r_legacy : Style.align option; r_clip : (int * int * int * int) option; r_own : bool;
  r_zctx : (int * int) list;   (* the stacking context it was laid out in: a replay only in the same *)
  r_items : item array; r_zkeys : (int * int) list array; r_okeys : int list array; r_links : link array; r_hits : hit array; r_frags : hit array;
  r_anchors : (string * int) list; r_unsized : string list; r_grids : (int * (string * string)) list;
  r_scrollers : (int * scroller) list;
  r_result : result;
  (* r_okeys as they were made: under the order key prefix r_oprefix, from
     its number r_oseq; replayed under another, made relative to them, as
     they are under the same (an unmoved block's, a forced layout's most);
     r_otop: the largest number they used past r_oseq (-2: not yet known) *)
  r_oprefix : int list; r_oseq : int; mutable r_otop : int;
  (* its stacking contexts' ranges (seal), from its first item, box, fragment *)
  r_seals : range list * range list * range list;
  r_nsticky : int;   (* the sticky boxes it emitted (or more), for out.nsticky *)
}

(* a stacking context's entries in an output buffer, [ra, rb[: all of one
   layer key, their order keys between those of the entries at [rmin] and
   [rmax] *)
and range = { ra : int; rb : int; rmin : int; rmax : int }

(* a line-clamp box (CSS Overflow 4, 5: line-clamp, max-lines with
   block-ellipsis and continue: discard): its lines at most [cmax]; those
   laid out in it so far; the [cmax]th's bottom (-1: not reached); its
   style (the ellipsis') *)
type clamp = { cmax : int; mutable ccount : int; mutable cbottom : int; cst : Style.t }


(* a picture's natural dimensions (CSS Images 3 5.1): its natural width,
   height (-1: none, an SVG's without them), its natural ratio (height /
   width; 0.: none); a raster's both, and their ratio *)
type natural = { natw : int; nath : int; natr : float }
let natural_of_size (w, h) = { natw = w; nath = h; natr = (if w > 0 && h > 0 then float h /. float w else 0.) }
(* over a srcset candidate's density: its natural dimensions only (an
   SVG's default object size not) *)
let natural_corrected d n =
  if d = 1. || d <= 0. || Float.is_nan d then n
  else { n with natw = (if n.natw >= 0 then int_of_float (float n.natw /. d) else -1);
                nath = (if n.nath >= 0 then int_of_float (float n.nath /. d) else -1) }
(* its concrete size with none specified (CSS Images 3 5.3's default
   sizing, against the default object size, 300 x 150): its natural
   dimensions, the other from its ratio, else the default's; a ratio
   alone, the largest that fits the default *)
let natural_concrete n =
  let i x = int_of_float (Float.round x) in
  match n.natw >= 0, n.nath >= 0 with
  | true, true -> (n.natw, n.nath)
  | true, false -> (n.natw, if n.natr > 0. then i (float n.natw *. n.natr) else 150)
  | false, true -> ((if n.natr > 0. then i (float n.nath /. n.natr) else 300), n.nath)
  | false, false ->
    if n.natr <= 0. then (300, 150)
    else if 300. *. n.natr <= 150. then (300, i (300. *. n.natr))
    else (i (150. /. n.natr), 150)

(* the measures kept: by element, each its sizes measured at (width, cbh)
   and what was found; by element so that a layout's dirty elements' are
   dropped alone, not the table walked (two of 7,500 entries walked at
   each of Gmail's forced layouts, 5.6 ms of 19 on a Pi 400) *)
type measure = int * int * int * int * bool
type measures = (int, ((int * int) * measure) list) Hashtbl.t
let measure_find (t : measures) (id, w, h) = match Hashtbl.find_opt t id with
  | Some l -> List.assoc_opt (w, h) l
  | None -> None
let measure_set (t : measures) (id, w, h) v =
  let l = Option.value (Hashtbl.find_opt t id) ~default:[] in
  Hashtbl.replace t id (((w, h), v) :: List.remove_assoc (w, h) l)

type out = {
  items_ : item Buf.t;
  links_ : link Buf.t;
  hits_ : hit Buf.t;
  frags_ : hit Buf.t;                            (* inline boxes: a word, a picture... and its element *)
  mutable anchors_ : (string * int) list;
  styles : Style.styles;
  vw : int;
  vh : int;
  mutable dry : int;                                  (* > 0: measuring, nothing emitted *)
  mutable clamp : clamp option;                       (* the line-clamp box being laid out (CSS Overflow 4): its lines counted *)
  mutable firstbl : int;                              (* the first and last in-flow line boxes' baselines (y) in the box *)
  mutable lastbl : int;                               (* being laid out; -1: none yet (block's result: fbl, lbl) *)
  mutable item_bl : bool;                             (* measuring: flex and grid items' baselines too (an inline flex's...) *)
  mutable clip : (int * int * int * int) option;      (* x0, y0, x1, y1 *)
  mutable cbh : int option;                           (* the containing block's height, when definite: a percentage height's *)
  mutable op : int;                                   (* the opacity what is emitted now is painted with, 0-255 *)
  (* stacking (CSS 2.1 Appendix E): what is emitted now, its place in the
     painting order (a level and a z-index for each stacking context or
     positioned box it is in); each item's, beside it *)
  mutable zkey : (int * int) list;
  mutable zctx : (int * int) list;                   (* the nearest stacking context's key (a z-index auto box forms none) *)
  zkeys_ : (int * int) list Buf.t;
  (* ... and, at the same level, tree order (CSS 2.1 Appendix E: positioned
     boxes with z-index auto or 0, and the flow, in tree order): each item's
     key (compared as lists, a shorter one first), the next one's prefix and
     number; an absolutely positioned box, laid out at its containing block's
     end, takes the place it has in the tree (pkey) *)
  mutable oprefix : int list;
  mutable oseq : int;
  mutable absn : int;                                (* the positioned boxes registered, numbered (pnum) *)
  mutable nsticky : int;                             (* the sticky boxes emitted or replayed so far (or more: none, no sticky pass) *)
  okeys_ : int list Buf.t;
  item_keys : (int, int list) Hashtbl.t;              (* a flex or grid item's order key when it was laid out *)
  scroll_of : int -> int * int;                       (* a scroll container's offsets (left, top), by element *)
  mutable scrollers_ : (int * scroller) list;
  measures : measures;
    (* element, width, cbh (-1: none) -> border box w, h; its first and last line boxes' baselines from its border box's top (-1: none);
       whether its flex and grid items' were looked at (item_bl) *)
  intrinsics : (int, int * int) Hashtbl.t;             (* element -> min-, max-content widths *)
  mutable abs : pending list ref list;                (* per containing block, innermost first *)
  image : string -> (int * int) option;               (* a picture's own size, by its src (natural_concrete's) *)
  natural : string -> natural option;                 (* its natural dimensions *)
  mutable unsized_ : string list;
  mutable grids_ : (int * (string * string)) list;    (* grid containers' tracks, resolved (columns, rows) *)
  mutable grid_names : string list list * int * string list list * int;   (* the last grid's explicit lines' names, offsets *)
  replay : (int, recorded) Hashtbl.t;                 (* the last layout's boxes, for those whose subtree is clean *)
  dirty : (int, unit) Hashtbl.t option;               (* ... the elements whose subtree changed (None: all) *)
  recorded_ : (int, recorded) Hashtbl.t;              (* this layout's, for the next *)
  svgs : (int, svg_kept) Hashtbl.t;                   (* the inline svgs' pictures, by element, kept while clean *)
  svg_was : (string, string) Hashtbl.t;               (* a picture's element's one before it *)
  (* the outermost stacking contexts ended so far, the last first: in
     items_, hits_, frags_ *)
  mutable sealed_i : range list; mutable sealed_h : range list; mutable sealed_f : range list;
  caller : out option;                                (* a worker's copy (ahead): the measures and intrinsics read through to its caller's *)
}

let rgb = Argb.rgb
(* a background's colour for a Fill: opaque, its RGB (as every Fill has
   it); translucent (rgba(0,0,0,.05)), its alpha kept (0xAARRGGBB), which
   the painter blends *)
let bg_color c = if Argb.alpha c >= 255 then Argb.of_rgb (Argb.rgb c) else c
let visible_color c = Argb.alpha c <> 0

(* a text's colour as its Text item has it: its fill (-webkit-text-fill-
   color) or its color, with the alpha (a byte of 0: opaque, as a Fill's;
   1: transparent, not drawn, but there for a background-clip: text's mask) *)
(* the colours painted: a visited link's (Style.vis), their alpha the
   unvisited ones' *)
let shown_rgb (st : Style.t) = match st.vis with Some v -> v.v_color | None -> st.color
let shown_bg (st : Style.t) = match st.vis with Some v -> Argb.make (Argb.alpha st.background) v.v_bg | None -> st.background
let shown_border (st : Style.t) i =
  match st.vis with
  | Some v when not (Argb.is_none st.border_color.(i)) && v.v_border.(i) >= 0 -> Argb.make (Argb.alpha st.border_color.(i)) v.v_border.(i)
  | _ -> st.border_color.(i)

let text_color (st : Style.t) =
  let c, a = if not (Argb.is_none st.text_fill) then (Argb.rgb st.text_fill, Argb.alpha st.text_fill) else (shown_rgb st, st.color_a) in
  if a >= 255 then Argb.of_rgb c else Argb.make (max 1 a) c

let px (l : length) ~of_ = match l with
  | Auto -> 0
  | Len (p, pct) -> int_of_float (Float.round (p +. pct *. float of_ /. 100.))

let is_auto = function Auto -> true | _ -> false

(* percentage heights (CSS 2.1 10.5, 10.7): of the containing block's
   height when it is definite (o.cbh), else auto (min-height: 0,
   max-height: none); the style with them as lengths *)
let resolve_heights o (st : Style.t) =
  let pct = function Len (_, q) -> q <> 0. || Float.sign_bit q | Auto -> false in
  if not (pct st.height || pct st.min_height || pct st.max_height) then st
  else
    let r l = if not (pct l) then l else match l, o.cbh with
      | Len (p, q), Some c -> Len (Float.round (p +. q *. float c /. 100.), 0.)
      | _ -> Auto in
    { st with height = r st.height; min_height = r st.min_height; max_height = r st.max_height }
let zero_margins = [| Len (0., 0.); Len (0., 0.); Len (0., 0.); Len (0., 0.) |]

(* relative positioning's offsets (CSS Positioned Layout 3, the inset
   properties): left and right, percentages of the containing block's
   width; top and bottom, of its height (o.cbh: the containing block's,
   while its content is laid out), auto when that is not definite; left
   wins over right, top over bottom (overconstrained, left to right) *)
let rel_offsets o (st : Style.t) ~cw =
  let ins i ~of_ = match st.inset.(i), of_ with
    | Auto, _ -> None
    | Len (_, q), None when q <> 0. || Float.sign_bit q -> None
    | l, Some c -> Some (px l ~of_:c)
    | l, None -> Some (px l ~of_:0) in
  let dx = match ins 3 ~of_:(Some cw), ins 1 ~of_:(Some cw) with Some l, _ -> l | None, Some r -> - r | _ -> 0 in
  let dy = match ins 0 ~of_:o.cbh, ins 2 ~of_:o.cbh with Some t, _ -> t | None, Some bo -> - bo | _ -> 0 in
  (dx, dy)

let max_depth = 150

(* CSS Color's opacity, as an item's: a Fill's or a Text's colour carries
   it in its top byte (0: opaque, as every colour without it), the
   others in [op]; an element's is its own times its ancestors' (Style),
   so a translucent box's descendants are each drawn translucent (not as
   one group, which browsers composite first) *)
let op_of (st : Style.t) = max 0 (min 255 (int_of_float (Float.round (st.opacity *. 255.))))
(* a layer's element's own opacity, its group's alpha (its descendants'
   paint without it: Style) *)
let own_op (st : Style.t) = max 0 (min 255 (int_of_float (Float.round (st.own_opacity *. 255.))))
let with_op o it =
  if o.op >= 255 then it
  else
    let mul c =
      let a0 = Argb.alpha c in
      let a = (if a0 = 0 then 255 else a0) * o.op / 255 in
      if a >= 255 then Argb.of_rgb (Argb.rgb c) else Argb.make (max 1 a) (Argb.rgb c) in
    match it with
    | Fill f -> Fill { f with color = mul f.color }
    | Text t -> Text { t with color = mul t.color }
    | Image i -> Image { i with op = i.op * o.op / 255 }
    | Bg b -> Bg { b with op = b.op * o.op / 255 }
    | Gradient g -> Gradient { g with op = g.op * o.op / 255 }
    | Round r -> Round { r with color = mul r.color; sides = Option.map (Array.map (fun c -> if Argb.is_none c then c else mul c)) r.sides }
    | Control _ | Frame _ | Group _ -> it

(* an item's opacity taken back out of a group's [a] (with_op's inverse,
   its rounding aside): how it is drawn inside a translucent element
   painted as one group, which is then blended by [a] (CSS Color 4: an
   opacity below 1 composites the element as a group, its own background
   and its content together). A group with its own opacity scales by it
   alone; a transform's or a clip's has its items scaled *)
let rec unop a it =
  if a >= 255 || a <= 0 then it
  else
    let dv x = min 255 (x * 255 / a) in
    let div c =
      let a0 = Argb.alpha c in
      let v = dv (if a0 = 0 then 255 else a0) in
      if v >= 255 then Argb.of_rgb (Argb.rgb c) else Argb.make (max 1 v) (Argb.rgb c) in
    match it with
    | Fill f -> Fill { f with color = div f.color }
    | Text t -> Text { t with color = div t.color }
    | Image i -> Image { i with op = dv i.op }
    | Bg b -> Bg { b with op = dv b.op }
    | Gradient g -> Gradient { g with op = dv g.op }
    | Round r -> Round { r with color = div r.color; sides = Option.map (Array.map (fun c -> if Argb.is_none c then c else div c)) r.sides }
    (* (a layer's group: its alpha its element's own opacity, its items
       painted as its ancestors' say: theirs scaled) *)
    | Group g when g.layer <> no_layer -> Group { g with items = Array.map (unop a) g.items; mask = Option.map (Array.map (unop a)) g.mask }
    | Group g when g.alpha < 255 -> Group { g with alpha = dv g.alpha }
    | Group g -> Group { g with items = Array.map (unop a) g.items; mask = Option.map (Array.map (unop a)) g.mask }
    | Control _ | Frame _ -> it

(* an item within the clip (overflow's): cut to it, or None outside *)
let clipped o it =
    match o.clip with
    | None -> Some it
    | Some (x0, y0, x1, y1) ->
      (match it with
       | Fill f ->
         let x = max f.x x0 and y = max f.y y0 and x2 = min (f.x + f.w) x1 and y2 = min (f.y + f.h) y1 in
         if x2 > x && y2 > y then Some (Fill { f with x; y; w = x2 - x; h = y2 - y }) else None
       | Image i ->
         (* (its own clip too: object-fit's) *)
         let x0, y0, x1, y1 = match i.clip with
           | Some (a, b, c, d) -> (max a x0, max b y0, min c x1, min d y1)
           | None -> (x0, y0, x1, y1) in
         if i.x < x1 && i.x + i.w > x0 && i.y < y1 && i.y + i.h > y0 && x1 > x0 && y1 > y0 then
           Some (Image { i with clip = Some (x0, y0, x1, y1) }) else None
       | Bg b ->
         if b.x < x1 && b.x + b.w > x0 && b.y < y1 && b.y + b.h > y0 then
           let clip = match b.clip with
             | Some (a, b, c, d) -> (max a x0, max b y0, min c x1, min d y1)
             | None -> (x0, y0, x1, y1) in
           Some (Bg { b with clip = Some clip }) else None
       | Control c ->
         if c.x < x1 && c.x + c.w > x0 && c.y < y1 && c.y + c.h > y0 then Some it else None
       | Frame f ->
         if f.x < x1 && f.x + f.w > x0 && f.y < y1 && f.y + f.h > y0 then
           let clip = match f.clip with
             | Some (a, b, c, d) -> (max a x0, max b y0, min c x1, min d y1)
             | None -> (x0, y0, x1, y1) in
           Some (Frame { f with clip = Some clip }) else None
       | Gradient gr ->
         if gr.x < x1 && gr.x + gr.w > x0 && gr.y < y1 && gr.y + gr.h > y0 then
           let clip = match gr.clip with
             | Some (a, b, c, d) -> (max a x0, max b y0, min c x1, min d y1)
             | None -> (x0, y0, x1, y1) in
           Some (Gradient { gr with clip = Some clip }) else None
       | Text t ->
         let w = Fonts.width t.font t.s in
         let top = t.y - t.font.ascent and bot = t.y + t.font.descent in
         if bot > y0 && top < y1 && t.x < x1 && t.x + w > x0 then
           if top >= y0 && bot <= y1 && t.x >= x0 && t.x + w <= x1 then Some it
           (* (across an edge: cut there, CSS Overflow 3, not drawn whole
              over the border and past it; in a group of its own, not
              transformed, which the window draws straight within the
              clip) *)
           else Some (Group { m = [| 1.; 0.; 0.; 1.; 0.; 0. |]; items = [| it |]; gx = t.x; gy = top; gw = w; gh = bot - top;
                              clip = Some (x0, y0, x1, y1); round = None; sticky = None; mask = None; alpha = 255; layer = no_layer })
         else None
       | Group _ -> Some it
       | Round r ->
         if r.x < x1 && r.x + r.w > x0 && r.y < y1 && r.y + r.h > y0 then
           let clip = match r.clip with
             | Some (a, b, c, d) -> (max a x0, max b y0, min c x1, min d y1)
             | None -> (x0, y0, x1, y1) in
           Some (Round { r with clip = Some clip }) else None)

let shift d r = { ra = r.ra + d; rb = r.rb + d; rmin = r.rmin + d; rmax = r.rmax + d }

(* the next item's order key; where the tree is now (an absolutely
   positioned box's: after what was emitted before it, before what follows) *)
let next_okey o = let k = o.oprefix @ [ o.oseq ] in o.oseq <- o.oseq + 1; k
(* a positioned box (CSS 2.1 Appendix E: a unit of step 8, z-index auto
   or 0, or a stacking context at its own level): its content's order keys
   under its place in the tree, unit_base past the number there, so that
   the flow's own content comes before the positioned boxes in it, and
   those in tree order: one in the flow (then 0), or an absolutely
   positioned or fixed one at its place, pkey (then 1: after what was
   emitted before it, and its number among those there, pnum). All of them
   alike, whatever their level: a level's boxes are compared by these keys
   alone (Gmail's toolbar, sticky in a positioned box, over the message's
   window, later and of its z-index: mynos-3a9g.122), and two neighbours
   with nothing between them keep apart (A, B, A's content, B's) *)
let unit_base = 1 lsl 29
(* (a debugging aid, ARIADNE_DUMP's: the last layout's items' painting
   order keys, z then tree order, as sorted) *)
let keep_keys = ref false
let last_keys : ((int * int) list * int list) array ref = ref [||]
let abs_unit_prefix p = match List.rev p.pkey with
  | last :: rinit -> List.rev rinit @ [ unit_base + last; 1; p.pnum ]
  | [] -> [ unit_base; 1; p.pnum ]
let here_key o = o.oprefix @ [ o.oseq - 1 ]
let next_pnum o = o.absn <- o.absn + 1; o.absn
(* a positioned box's level in its stacking context (CSS 2.1 Appendix E) *)
let z_level (st : Style.t) = match st.z_index with
  | Some z when z < 0 -> (-1, z)
  | Some z when z > 0 -> (2, z)
  | _ -> (1, 0)

(* tree order's keys compared: a shorter first where one is the other's start *)
(* (ints: compared as such, not by the generic compare) *)
let rec compare_okeys (a : int list) (b : int list) = match a, b with
  | [], [] -> 0 | [], _ -> -1 | _, [] -> 1
  | x :: xs, y :: ys -> if x <> y then Int.compare x y else compare_okeys xs ys

(* a fixed box's mark: where it is painted, in the stacking context it is
   in. It is laid out once the page is (its containing block, the
   viewport), its contexts ended and sealed by then: an empty item in its
   place gets the keys it would have had, through each of them (Gmail's
   Send, fixed in the message's window, was under it: mynos-3a9g.122).
   Moves leave an empty fill as it is *)
let mark_y = min_int / 4
let fixed_mark (n : Dom.node) = Fill { x = n.id; y = mark_y; w = 0; h = 0; color = Argb.transparent }
let is_mark = function Fill { w = 0; h = 0; y; _ } -> y = mark_y | _ -> false
(* what was emitted since [from] made one group, or several, by [f]: the
   fixed boxes' marks in it kept out (no clip nor group holds those
   boxes), each with its own keys, or ([at]: a stacking context's group)
   after the group *)
let keeping_marks ?at o from f =
  let n = Buf.length o.items_ in
  let found = ref [] in
  for i = n - 1 downto from do
    if is_mark (Buf.get o.items_ i) then found := (Buf.get o.items_ i, Buf.get o.zkeys_ i, Buf.get o.okeys_ i) :: !found
  done;
  if !found = [] then f () else begin
    let rest b = Array.of_list (List.filteri (fun i _ -> not (is_mark (Buf.get o.items_ (from + i)))) (Array.to_list (Buf.sub b from (n - from)))) in
    let its = rest o.items_ and zs = rest o.zkeys_ and oks = rest o.okeys_ in
    Buf.truncate o.items_ from; Buf.truncate o.zkeys_ from; Buf.truncate o.okeys_ from;
    o.sealed_i <- List.filter (fun r -> r.rb <= from) o.sealed_i;
    Buf.append_array o.items_ its; Buf.append_array o.zkeys_ zs; Buf.append_array o.okeys_ oks;
    f ();
    let last = Buf.length o.okeys_ - 1 in
    List.iter (fun (it, zk, ok) ->
        let zk, ok = match at with
          | Some key when last >= from -> (key, Buf.get o.okeys_ last @ ok)
          | Some key -> (key, ok)
          | None -> (zk, ok) in
        Buf.add_last o.items_ it; Buf.add_last o.zkeys_ zk; Buf.add_last o.okeys_ ok) !found
  end

let add_item o it zk =
  Buf.add_last o.items_ it; Buf.add_last o.zkeys_ zk; Buf.add_last o.okeys_ (next_okey o)

(* (past a line-clamp box's last line: its content discarded) *)
let clamp_passed o = match o.clamp with Some c -> c.ccount > c.cmax | None -> false

let emit o it =
  let it = with_op o it in
  if o.dry = 0 && not (clamp_passed o) then Option.iter (fun it -> add_item o it o.zkey) (clipped o it)

(* (a slot kept for a box's background, set once its height is known: cut
   by the clip as emitted items are) *)
let set_slot o i it =
  Buf.set o.items_ i (match clipped o (with_op o it) with
      | Some it -> it
      | None -> Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent })


let add_link o l =
  if o.dry = 0 then
    match o.clip with
    | Some (x0, y0, x1, y1) when l.lx >= x1 || l.lx + l.lw <= x0 || l.ly >= y1 || l.ly + l.lh <= y0 -> ()
    | _ -> Buf.add_last o.links_ l

let add_anchor o id y = if o.dry = 0 then o.anchors_ <- (id, y) :: o.anchors_

(* what was emitted since a mark, moved by (dx, dy) *)
type mark = { mi : int; ml : int; ma : int; mh : int; mf : int; ms : int }
let mark o = { mi = Buf.length o.items_; ml = Buf.length o.links_; ma = List.length o.anchors_;
               mh = Buf.length o.hits_; mf = Buf.length o.frags_; ms = List.length o.scrollers_ }

(* a hit's laid out box (hu) moved with it *)
let move_hu dx dy = Option.map (fun (x, y, w, h) -> (x + dx, y + dy, w, h))

(* an item moved by (dx, dy) *)
let move_item dx dy = function
  (* (an empty fill, a slot's that nothing filled: left at 0,0) *)
  | Fill f when f.w = 0 && f.h = 0 -> Fill f
  | Fill f -> Fill { f with x = f.x + dx; y = f.y + dy }
  | Text t -> Text { t with x = t.x + dx; y = t.y + dy }
  | Image i -> Image { i with x = i.x + dx; y = i.y + dy;
                              clip = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) i.clip }
  | Bg b -> Bg { b with x = b.x + dx; y = b.y + dy;
                        clip = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) b.clip }
  | Control c -> Control { c with x = c.x + dx; y = c.y + dy }
  | Frame f -> Frame { f with x = f.x + dx; y = f.y + dy;
                              clip = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) f.clip }
  | Gradient gr -> Gradient { gr with x = gr.x + dx; y = gr.y + dy;
                                      clip = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) gr.clip }
  (* (moved in the page: after its transform) *)
  | Round r ->
    let mv (a, b, c, d) = (a + dx, b + dy, c + dx, d + dy) in
    Round { r with x = r.x + dx; y = r.y + dy; clip = Option.map mv r.clip;
                   hole = Option.map (fun h -> { h with rx = h.rx + dx; ry = h.ry + dy }) r.hole }
  | Group gr ->
    let m = Array.copy gr.m in
    m.(4) <- m.(4) +. float dx; m.(5) <- m.(5) +. float dy;
    Group { gr with m; clip = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) gr.clip;
                    sticky = Option.map (fun k -> { k with kx = k.kx + dx; ky = k.ky + dy;
                                                           kcbr = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c, d)) k.kcbr }) gr.sticky }

(* an item moved by (dx, dy) as the layout moves a box: as if laid out
   there. A group's items moved within it (and its rounded box), its
   matrix the same transform about the moved origin, T(d) m T(-d): what
   laying the box out there gives (a replayed box's groups as the whole
   layout's, mynos-3a9g.71); [move_item] moves a group's matrix only, the
   same drawing, for the scrolls and sticky boxes at each frame *)
let rec place_item dx dy = function
  | Group gr ->
    let m = gr.m in
    let fx = float dx and fy = float dy in
    let m' = [| m.(0); m.(1); m.(2); m.(3);
                m.(4) +. fx -. (m.(0) *. fx +. m.(2) *. fy); m.(5) +. fy -. (m.(1) *. fx +. m.(3) *. fy) |] in
    Group { gr with m = m'; items = Array.map (place_item dx dy) gr.items; gx = gr.gx + dx; gy = gr.gy + dy;
                    mask = Option.map (Array.map (place_item dx dy)) gr.mask;
                    clip = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) gr.clip;
                    round = Option.map (fun r -> { r with rx = r.rx + dx; ry = r.ry + dy }) gr.round;
                    sticky = Option.map (fun k -> { k with kx = k.kx + dx; ky = k.ky + dy;
                                                           kcbr = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c, d)) k.kcbr }) gr.sticky }
  | it -> move_item dx dy it

let translate ?(items = true) o m dx dy =
  (* (a hit's clip moved with it, as an item's is) *)
  let move_clip = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) in
  if (dx <> 0 || dy <> 0) && o.dry = 0 then begin
    (* (not the items of a layer's element: its group's matrix moves them) *)
    if items then
      for i = m.mi to Buf.length o.items_ - 1 do
        Buf.set o.items_ i (place_item dx dy (Buf.get o.items_ i))
      done;
    for i = m.mh to Buf.length o.hits_ - 1 do
      let h = Buf.get o.hits_ i in
      Buf.set o.hits_ i { h with hx = h.hx + dx; hy = h.hy + dy; hclip = move_clip h.hclip; hu = move_hu dx dy h.hu }
    done;
    for i = m.mf to Buf.length o.frags_ - 1 do
      let h = Buf.get o.frags_ i in
      Buf.set o.frags_ i { h with hx = h.hx + dx; hy = h.hy + dy; hclip = move_clip h.hclip; hu = move_hu dx dy h.hu }
    done;
    for i = m.ml to Buf.length o.links_ - 1 do
      let l = Buf.get o.links_ i in
      Buf.set o.links_ i { l with lx = l.lx + dx; ly = l.ly + dy }
    done;
    (* (the entries added since the mark: the list's first ones, the
       rest kept as it is) *)
    let rec map_first k f l = if k <= 0 then l else match l with x :: r -> f x :: map_first (k - 1) f r | [] -> [] in
    if dy <> 0 then
      o.anchors_ <- map_first (List.length o.anchors_ - m.ma) (fun (id, y) -> (id, y + dy)) o.anchors_;
    o.scrollers_ <- map_first (List.length o.scrollers_ - m.ms)
        (fun (id, (sc : scroller)) -> (id, { sc with spx = sc.spx + dx; spy = sc.spy + dy })) o.scrollers_
  end

(* a text wrapped at its box's width (CSS Text's white-space) *)
let wraps (st : Style.t) = match st.white_space with Pre | Nowrap -> false | Normal | Pre_wrap | Pre_line -> true

(* ---- transforms (CSS Transforms 1, 2D) ---- *)

(* matrices as a, b, c, d, e, f: x' = a x + c y + e, y' = b x + d y + f *)
let mat_mul m n =
  [| m.(0) *. n.(0) +. m.(2) *. n.(1); m.(1) *. n.(0) +. m.(3) *. n.(1);
     m.(0) *. n.(2) +. m.(2) *. n.(3); m.(1) *. n.(2) +. m.(3) *. n.(3);
     m.(0) *. n.(4) +. m.(2) *. n.(5) +. m.(4); m.(1) *. n.(4) +. m.(3) *. n.(5) +. m.(5) |]
let mat_translate x y = [| 1.; 0.; 0.; 1.; x; y |]
let mat_apply m x y = (m.(0) *. x +. m.(2) *. y +. m.(4), m.(1) *. x +. m.(3) *. y +. m.(5))
let mat_invert m =
  let det = m.(0) *. m.(3) -. m.(1) *. m.(2) in
  if Float.abs det < 1e-12 then None
  else
    let a = m.(3) /. det and b = -. m.(1) /. det and c = -. m.(2) /. det and d = m.(0) /. det in
    Some [| a; b; c; d; -. (a *. m.(4) +. c *. m.(5)); -. (b *. m.(4) +. d *. m.(5)) |]

(* an element's transform functions, in the order CSS Transforms 2 has
   them: translate, rotate, scale, then transform's *)
let transforms (st : Style.t) =
  List.filter_map Fun.id [ st.tf_translate; st.tf_rotate; st.tf_scale ] @ st.tfm
let only_translations st = List.for_all (function Style.Tf_translate _ -> true | _ -> false) (transforms st)

(* the functions' matrix, for a box bw x bh (a translation's percentage:
   of the box) *)
let tf_matrix fs ~bw ~bh =
  List.fold_left (fun acc f ->
      mat_mul acc (match f with
          | Style.Tf_translate (x, y) -> mat_translate (float (px x ~of_:bw)) (float (px y ~of_:bh))
          | Tf_scale (x, y) -> [| x; 0.; 0.; y; 0.; 0. |]
          | Tf_rotate r -> [| Float.cos r; Float.sin r; -. Float.sin r; Float.cos r; 0.; 0. |]
          | Tf_skew (x, y) -> [| 1.; Float.tan y; Float.tan x; 1.; 0.; 0. |]
          | Tf_matrix (a, b, c, d, e, f) -> [| a; b; c; d; e; f |]))
    [| 1.; 0.; 0.; 1.; 0.; 0. |] fs

(* a rectangle's corners through m: their bounding box *)
let map_rect m x y w h =
  let pts = [ mat_apply m (float x) (float y); mat_apply m (float (x + w)) (float y);
              mat_apply m (float x) (float (y + h)); mat_apply m (float (x + w)) (float (y + h)) ] in
  let xs = List.map fst pts and ys = List.map snd pts in
  let fmin = List.fold_left Float.min Float.infinity and fmax = List.fold_left Float.max Float.neg_infinity in
  let x0 = int_of_float (Float.floor (fmin xs)) and y0 = int_of_float (Float.floor (fmin ys)) in
  (x0, y0, int_of_float (Float.ceil (fmax xs)) - x0, int_of_float (Float.ceil (fmax ys)) - y0)

(* a sticky box's offset (CSS Positioned Layout 3 §3.4), its scroll
   container's scrollport at (px, py, pw, ph) in the page: moved to stay
   inside the scrollport less its insets (top over bottom, left over
   right), as far as its containing block lets it *)
let sticky_offset (k : sticky) ~port:(px0, py0, pw, ph) =
  let ins i ~of_ = match k.kins.(i) with Style.Auto -> None | l -> Some (px l ~of_) in
  let cx0, cy0, cw, ch = match k.kcbr with Some r -> r | None -> (min_int / 2, min_int / 2, max_int, max_int) in
  let axis ~pos ~size ~p0 ~psize ~c0 ~csize ~near ~far =
    match near, far with
    | Some t, _ when pos < p0 + t -> min (p0 + t - pos) (max 0 (c0 + csize - (pos + size)))
    | _, Some bo when pos + size > p0 + psize - bo -> - (min (pos + size - (p0 + psize - bo)) (max 0 (pos - c0)))
    | _ -> 0 in
  let dx = axis ~pos:k.kx ~size:k.kw ~p0:px0 ~psize:pw ~c0:cx0 ~csize:cw ~near:(ins 3 ~of_:pw) ~far:(ins 1 ~of_:pw) in
  let dy = axis ~pos:k.ky ~size:k.kh ~p0:py0 ~psize:ph ~c0:cy0 ~csize:ch ~near:(ins 0 ~of_:ph) ~far:(ins 2 ~of_:ph) in
  (dx, dy)

let rec has_sticky = function
  | Group { sticky = Some _; _ } -> true
  | Group { items; _ } -> Array.exists has_sticky items
  | _ -> false

(* (the fonts zoomed lately: a page has a few, its words alternate them) *)
let zfont_seen : (Fonts.font * float * Fonts.font) array ref = ref [||]

(* the page as the viewport shows it scrolled to (sx, sy): its boxes fixed
   to the viewport moved with it (CSS 2 §9.6.1: they stay where they are
   in the viewport), its sticky boxes where they stick, the rest as laid
   out; the same page again for the same scroll *)
let rec scrolled page ~sx ~sy =
  let b = Option.value page.base ~default:page in
  match b.zoom_of with
  | Some (z, ub) -> zoom_scrolled z ub b ~sx ~sy
  | None ->
  let p = b.pins and k = b.sticks in
  if p.pitems = [||] && p.phits = [||] && p.pfrags = [||] && p.plinks = [||] && p.pscrollers = [] && k.pitems = [||] then b
  else match b.shifted with
    | Some (x, y, q) when x = sx && y = sy -> q
    | _ ->
      let move_clip dx dy = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) in
      let move_hit dx dy h = { h with hx = h.hx + dx; hy = h.hy + dy; hclip = move_clip dx dy h.hclip; hu = move_hu dx dy h.hu } in
      let move_link dx dy l = { l with lx = l.lx + dx; ly = l.ly + dy } in
      let moved a idx f = if idx = [||] then a else (let a = Array.copy a in Array.iter (fun i -> a.(i) <- f a.(i)) idx; a) in
      (* the fixed boxes, by the scroll *)
      let items = moved b.items p.pitems (move_item sx sy) in
      let hits = moved b.hits p.phits (move_hit sx sy) and frags = moved b.frags p.pfrags (move_hit sx sy) in
      let links = moved b.links p.plinks (move_link sx sy) in
      let scrollers = List.map (fun (id, (sc : scroller)) ->
          if List.mem id p.pscrollers then (id, { sc with spx = sc.spx + sx; spy = sc.spy + sy }) else (id, sc))
          b.scrollers in
      (* the sticky ones, outer before inner (an inner one sticks where
         the outer has gone); each one's total offset, for its boxes *)
      let offsets = Hashtbl.create 8 in
      let vw, vh = b.view in
      let port (kk : sticky) = match kk.kport with
        | None -> Some (sx, sy, vw, vh)
        | Some id -> Option.map (fun (sc : scroller) -> (sc.spx, sc.spy, sc.spw, sc.sph)) (List.assoc_opt id scrollers) in
      (* ([outer]: the boxes it is in, each one's port and offset: a moved
         group's items keep their coordinates, so the port is seen moved
         back by those that stick in the same one) *)
      let rec stick ?(outer = []) (ax, ay) it = match it with
        | Group { sticky = Some kk; _ } ->
          let bx, by = List.fold_left (fun (x, y) (p, dx, dy) -> if p = kk.kport then (x + dx, y + dy) else (x, y)) (0, 0) outer in
          let dx, dy = match port kk with Some (x, y, w, h) -> sticky_offset kk ~port:(x - bx, y - by, w, h) | None -> (0, 0) in
          let ax = ax + dx and ay = ay + dy and outer = (kk.kport, dx, dy) :: outer in
          Hashtbl.replace offsets kk.kid (ax, ay);
          (match move_item dx dy it with
           | Group gr -> Group { gr with items = Array.map (stick ~outer (ax, ay)) gr.items }
           | it -> it)
        | Group gr when has_sticky it -> Group { gr with items = Array.map (stick ~outer (ax, ay)) gr.items }
        | it -> it in
      let items = if k.pitems = [||] then items else (let a = if items == b.items then Array.copy items else items in
                                                      Array.iter (fun i -> a.(i) <- stick (0, 0) a.(i)) k.pitems; a) in
      let by id f x = match Hashtbl.find_opt offsets id with Some (dx, dy) when dx <> 0 || dy <> 0 -> f dx dy x | _ -> x in
      let restick a idx get f = if idx = [||] then a else (let a = if a == get b then Array.copy a else a in
                                                           Array.iter (fun i -> a.(i) <- f a.(i)) idx; a) in
      let hits = restick hits k.phits (fun b -> b.hits) (fun h -> by h.hstick move_hit h) in
      let frags = restick frags k.pfrags (fun b -> b.frags) (fun h -> by h.hstick move_hit h) in
      let links = restick links k.plinks (fun b -> b.links) (fun l -> by l.lstick move_link l) in
      let q = { b with items; hits; frags; links; scrollers; base = Some b; shifted = None; zoomed = None } in
      b.shifted <- Some (sx, sy, q);
      q

(* ---- page zoom: the CSS pixel z of the screen's (browsers' zoom, CSS
   Values 4 §6.2: the reference pixel's size is the user agent's). The page
   is laid out in CSS pixels, for a viewport z times smaller; the window
   draws and hit-tests a copy with every coordinate and size z times its
   own, its text in fonts z times the size (drawn sharp, not a picture
   scaled). Made once a layout; while it scrolls, only its fixed and sticky
   boxes again ---- *)
and zoom_scrolled z ub zb ~sx ~sy =
  let p = ub.pins and k = ub.sticks in
  if p.pitems = [||] && p.phits = [||] && p.pfrags = [||] && p.plinks = [||] && p.pscrollers = [] && k.pitems = [||] then zb
  else match zb.shifted with
    | Some (x, y, q) when x = sx && y = sy -> q
    | _ ->
      (* the fixed ones: moved by the scroll, the screen's pixels (as the
         page under them); the sticky ones: where they stick at the scroll
         in CSS pixels, zoomed *)
      let move_clip dx dy = Option.map (fun (a, b, c, d) -> (a + dx, b + dy, c + dx, d + dy)) in
      let move_hit dx dy h = { h with hx = h.hx + dx; hy = h.hy + dy; hclip = move_clip dx dy h.hclip; hu = move_hu dx dy h.hu } in
      let move_link dx dy l = { l with lx = l.lx + dx; ly = l.ly + dy } in
      let uq = if k.pitems = [||] then ub
        else scrolled ub ~sx:(int_of_float (Float.round (float sx /. z))) ~sy:(int_of_float (Float.round (float sy /. z))) in
      let redo a fixed sticky f g =
        if fixed = [||] && sticky = [||] then a
        else (let a = Array.copy a in Array.iter (fun i -> a.(i) <- f a.(i)) fixed; Array.iter (fun i -> a.(i) <- g i) sticky; a) in
      let items = redo zb.items p.pitems k.pitems (move_item sx sy) (fun i -> zoom_item z uq.items.(i)) in
      let hits = redo zb.hits p.phits k.phits (move_hit sx sy) (fun i -> zoom_hit z uq.hits.(i)) in
      let frags = redo zb.frags p.pfrags k.pfrags (move_hit sx sy) (fun i -> zoom_hit z uq.frags.(i)) in
      let links = redo zb.links p.plinks k.plinks (move_link sx sy) (fun i -> zoom_link z uq.links.(i)) in
      let scrollers = List.map (fun (id, (sc : scroller)) ->
          if List.mem id p.pscrollers then (id, { sc with spx = sc.spx + sx; spy = sc.spy + sy }) else (id, sc)) zb.scrollers in
      let q = { zb with items; hits; frags; links; scrollers; base = Some zb; shifted = None; zoomed = None } in
      zb.shifted <- Some (sx, sy, q);
      q

and zl z v = int_of_float (Float.round (float v *. z))
(* (a font zoomed: one of those zoomed lately, most often; else
   Fonts.zoomed, by its key) *)
and zfont z (f : Fonts.font) =
  let seen = !zfont_seen in
  let n = Array.length seen in
  let rec find i = if i >= n then None else let f', z', g = seen.(i) in if f' == f && z' = z then Some g else find (i + 1) in
  match find 0 with
  | Some g -> g
  | None ->
    let g = Fonts.zoomed f z in
    zfont_seen := Array.append [| (f, z, g) |] (if n >= 32 then Array.sub seen 0 31 else seen);
    g
(* a box: its edges zoomed (two boxes side by side stay so) *)
and zbox z x w = let x0 = zl z x in (x0, zl z (x + w) - x0)
and zclip z = Option.map (fun (a, b, c, d) -> (zl z a, zl z b, zl z c, zl z d))
and zrrect z (r : rrect) =
  let rx, rw = zbox z r.rx r.rw and ry, rh = zbox z r.ry r.rh in
  { rx; ry; rw; rh; rr = Array.map (fun v -> v *. z) r.rr }
and zoom_item z it = match it with
  | Fill f ->
    if f.w = 0 && f.h = 0 then it
    else let x, w = zbox z f.x f.w and y, h = zbox z f.y f.h in Fill { f with x; y; w; h }
  | Text t -> Text { t with x = zl z t.x; y = zl z t.y; font = zfont z t.font }
  | Image i -> let x, w = zbox z i.x i.w and y, h = zbox z i.y i.h in Image { i with x; y; w; h; clip = zclip z i.clip }
  | Bg b -> let x, w = zbox z b.x b.w and y, h = zbox z b.y b.h in Bg { b with x; y; w; h; clip = zclip z b.clip }
  | Control c ->
    let x, w = zbox z c.x c.w and y, h = zbox z c.y c.h in
    Control { c with x; y; w; h; font = zfont z c.font; pt = zl z c.pt; pb = zl z c.pb }
  | Gradient g -> let x, w = zbox z g.x g.w and y, h = zbox z g.y g.h in Gradient { g with x; y; w; h; clip = zclip z g.clip }
  | Frame f -> let x, w = zbox z f.x f.w and y, h = zbox z f.y f.h in Frame { f with x; y; w; h; clip = zclip z f.clip }
  | Round r ->
    let x, w = zbox z r.x r.w and y, h = zbox z r.y r.h in
    Round { r with x; y; w; h; r = Array.map (fun v -> v *. z) r.r; hole = Option.map (zrrect z) r.hole; clip = zclip z r.clip }
  | Group g ->
    (* (x' = a x + c y + e: the items' coordinates and e, f zoomed) *)
    let m = Array.copy g.m in
    m.(4) <- m.(4) *. z; m.(5) <- m.(5) *. z;
    let gx, gw = zbox z g.gx g.gw and gy, gh = zbox z g.gy g.gh in
    Group { g with m; items = Array.map (zoom_item z) g.items; gx; gy; gw; gh; clip = zclip z g.clip;
                   round = Option.map (zrrect z) g.round; mask = Option.map (Array.map (zoom_item z)) g.mask }
and zoom_hit z h =
  let hx, hw = zbox z h.hx h.hw and hy, hh = zbox z h.hy h.hh in
  { h with hx; hy; hw; hh; hclip = zclip z h.hclip;
           hu = Option.map (fun (x, y, w, hh) -> let x, w = zbox z x w and y, hh = zbox z y hh in (x, y, w, hh)) h.hu;
           (* (its text's font as laid out: its widths zoomed by those
              who measure, {!text_width}; a copy less a word) *)
           htext = h.htext }
and zoom_link z l = let lx, lw = zbox z l.lx l.lw and ly, lh = zbox z l.ly l.lh in { l with lx; ly; lw; lh }
and zoom_scroller z (sc : scroller) =
  let spx, spw = zbox z sc.spx sc.spw and spy, sph = zbox z sc.spy sc.sph in
  { sc with spx; spy; spw; sph; sext_w = zl z sc.sext_w; sext_h = zl z sc.sext_h; sleft = zl z sc.sleft; stop = zl z sc.stop }

(* the page zoomed (z 1: the page itself); kept with it for the next ask *)
let zoom z page =
  if z = 1. then page
  else
    let b = Option.value page.base ~default:page in
    if b.zoom_of <> None then page
    else match b.zoomed with
      | Some (z', q) when z' = z -> q
      | _ ->
        let vw, vh = b.view in
        let items = Array.map (zoom_item z) b.items and links = Array.map (zoom_link z) b.links
        and hits = Array.map (zoom_hit z) b.hits and frags = Array.map (zoom_hit z) b.frags in
        let q = { b with items; links;
                         height = zl z b.height; anchors = List.map (fun (n, y) -> (n, zl z y)) b.anchors;
                         hits; frags;
                         scrollers = List.map (fun (id, sc) -> (id, zoom_scroller z sc)) b.scrollers;
                         view = (zl z vw, zl z vh); base = None; shifted = None; zoomed = None; zoom_of = Some (z, b) } in
        b.zoomed <- Some (z, q);
        q

(* an item's box (x, y, w, h): a text's from its font; a group's after
   its transform *)
let item_box = function
  | Fill { x; y; w; h; _ } | Image { x; y; w; h; _ } | Bg { x; y; w; h; _ } | Control { x; y; w; h; _ }
  | Gradient { x; y; w; h; _ } | Frame { x; y; w; h; _ } | Round { x; y; w; h; _ } -> (x, y, w, h)
  | Text { x; y; s; font; _ } -> (x, y - font.ascent, Fonts.width font s, font.ascent + font.descent)
  | Group { m; gx; gy; gw; gh; _ } -> map_rect m gx gy gw gh

(* two items the same painting: the same item, or the same values (an
   ancestor laid out anew emits its backgrounds and text anew); the
   fonts, layers, gradients compared as the same objects *)
let item_same a b = a == b || match a, b with
  | Fill x, Fill y -> x.x = y.x && x.y = y.y && x.w = y.w && x.h = y.h && x.color = y.color
  | Text x, Text y -> x.x = y.x && x.y = y.y && x.color = y.color && x.font == y.font && String.equal x.s y.s
  | Image x, Image y ->
    x.x = y.x && x.y = y.y && x.w = y.w && x.h = y.h && String.equal x.src y.src && x.clip = y.clip && x.op = y.op
  | Bg x, Bg y ->
    x.x = y.x && x.y = y.y && x.w = y.w && x.h = y.h && x.layer == y.layer && x.tint = y.tint && x.clip = y.clip && x.op = y.op
  | Gradient x, Gradient y ->
    x.x = y.x && x.y = y.y && x.w = y.w && x.h = y.h && x.g == y.g && x.clip = y.clip && x.op = y.op
  (* (an iframe's box; what it shows is compared apart, by the window) *)
  | Frame x, Frame y -> x.x = y.x && x.y = y.y && x.w = y.w && x.h = y.h && x.node == y.node && x.clip = y.clip
  | Round x, Round y ->
    x.x = y.x && x.y = y.y && x.w = y.w && x.h = y.h && x.color = y.color && x.clip = y.clip
    && (x.r == y.r || x.r = y.r) && x.hole = y.hole && x.sides = y.sides
  | _ -> false

(* where two pages' paintings differ, item by item in painting order:
   the box (in the page) covering the items of either that the other has
   not at that place, a little wider (a glyph's overhang); [] if none.
   None: not comparable so (other numbers of items, another height or
   background), or an iframe's, a form control's or a transformed group's
   item among them (their painting is more than their items): painted
   whole. A frame of a running animation repaints only that (radio24's
   carousel bar: 13 ms a frame painted whole, mynos-3a9g.83) *)
let rec has_frame (items : item array) =
  Array.exists (function Frame _ -> true | Group g -> has_frame g.items | _ -> false) items
(* an iframe's content box in a page, as it is drawn: its frame's viewport *)
let frame_size (page : page) (n : Dom.node) =
  let rec go items = Array.fold_left (fun acc it -> match acc, it with
      | Some _, _ -> acc
      | None, Frame f when f.node == n -> Some (f.w, f.h)
      | None, Group g -> go g.items
      | None, _ -> None) None items in
  go page.items
let damage (a : page) (b : page) =
  if Array.length a.items <> Array.length b.items || a.height <> b.height || a.background <> b.background
     || a.canvas <> b.canvas then None
  else begin
    let x0 = ref max_int and y0 = ref max_int and x1 = ref min_int and y1 = ref min_int in
    (* [m]: a group's matrix, where its items' boxes go in the page *)
    let add m it =
      let x, y, w, h = item_box it in
      let x, y, w, h = match m with Some m -> map_rect m x y w h | None -> (x, y, w, h) in
      if w > 0 && h > 0 then begin
        x0 := min !x0 x; y0 := min !y0 y; x1 := max !x1 (x + w); y1 := max !y1 (y + h)
      end in
    let whole = ref false in
    (* (a transformed group the same but for some of its items, the same
       number: those compared, their boxes through its matrix; radio24's
       content is in such groups) *)
    let rec cmp m (xa : item array) (xb : item array) =
      let i = ref 0 and n = Array.length xa in
      while not !whole && !i < n do
        let ia = xa.(!i) and ib = xb.(!i) in
        if not (item_same ia ib) then
          (match ia, ib with
           | Group ga, Group gb when m = None && Array.length ga.items = Array.length gb.items
                                    && (ga.m == gb.m || ga.m = gb.m) && ga.gx = gb.gx && ga.gy = gb.gy && ga.gw = gb.gw
                                    && ga.gh = gb.gh && ga.clip = gb.clip && ga.round = gb.round && ga.sticky == gb.sticky && ga.alpha = gb.alpha && ga.layer = gb.layer
                                    && ga.mask = None && gb.mask = None ->
             cmp (Some ga.m) ga.items gb.items
           (* (another group with a frame in it: painted whole, the frames'
              places are the window's; else, as any item that differs,
              what either painted: its box, a clip only cuts it) *)
           | Group g, _ | _, Group g when has_frame g.items -> whole := true
           | _ -> add m ia; add m ib);
        incr i
      done in
    cmp None a.items b.items;
    if !whole then None
    else if !x1 <= !x0 || !y1 <= !y0 then Some []
    else Some [ (!x0 - 2, !y0 - 2, !x1 - !x0 + 4, !y1 - !y0 + 4) ]
  end

let rec zcompare a b = match a, b with
  | [], [] -> 0
  | x :: xs, [] -> let c = compare x (0, 0) in if c <> 0 then c else zcompare xs []
  | [], y :: ys -> let c = compare (0, 0) y in if c <> 0 then c else zcompare [] ys
  | x :: xs, y :: ys -> let c = compare x y in if c <> 0 then c else zcompare xs ys

(* a translucent element (opacity below 1): what it emitted since [m], one
   Group carrying its opacity [a] (its items' own taken out, unop), if any
   two of those overlap (its background under its text, a child over
   another: there the group's look differs from each item translucent on
   its own, which is what was drawn before, and stays where nothing
   overlaps: the same pixels, cheaper) *)
(* the layers' elements as last laid out: their border box (relative
   positioning in), whether a clip was around them, whether transformed
   (their group a transform's): patch_layers' *)
let layer_boxes : (int, int * int * int * int * bool * bool) Hashtbl.t = Hashtbl.create 16
let layer_boxes_lock = Mutex.create ()

let opacity_group ?(layer = no_layer) ?(tx = 0) ?(ty = 0) o m a =
  let n = Buf.length o.items_ in
  if o.dry = 0 && (a < 255 || layer <> no_layer) && n - m.mi >= (if layer <> no_layer then 1 else 2) then begin
    let boxes = Array.init (n - m.mi) (fun i -> item_box (Buf.get o.items_ (m.mi + i))) in
    let k = Array.length boxes in
    let overlap =
      layer <> no_layer || k > 300 ||
      (let found = ref false in
       for i = 0 to k - 1 do
         let (x, y, w, h) = boxes.(i) in
         if not !found && w > 0 && h > 0 then
           for j = i + 1 to k - 1 do
             let (x', y', w', h') = boxes.(j) in
             if w' > 0 && h' > 0 && x < x' + w' && x' < x + w && y < y' + h' && y' < y + h then found := true
           done
       done;
       !found) in
    if overlap then begin
      let subs = Array.init (n - m.mi) (fun i -> (Buf.get o.zkeys_ (m.mi + i), Buf.get o.okeys_ (m.mi + i), Buf.get o.items_ (m.mi + i))) in
      let okey0 = Array.fold_left (fun k (_, ok, _) -> if compare_okeys ok k < 0 then ok else k) (Buf.get o.okeys_ m.mi) subs in
      Array.stable_sort (fun (a, oa, _) (b, ob, _) -> let c = zcompare a b in if c <> 0 then c else compare_okeys oa ob) subs;
      let items = Array.map (fun (_, _, it) -> if layer <> no_layer then it else unop a it) subs in
      let x0, y0, x1, y1 = Array.fold_left (fun (a, b, c, d) it ->
          let x, y, w, h = item_box it in
          if w <= 0 || h <= 0 then (a, b, c, d) else (min a x, min b y, max c (x + w), max d (y + h)))
          (max_int, max_int, min_int, min_int) items in
      Buf.truncate o.items_ m.mi; o.sealed_i <- List.filter (fun r -> r.rb <= m.mi) o.sealed_i;
      Buf.truncate o.zkeys_ m.mi;
      Buf.truncate o.okeys_ m.mi;
      if x1 > x0 && y1 > y0 then begin
        Buf.add_last o.items_ (Group { m = [| 1.; 0.; 0.; 1.; float tx; float ty |]; items; gx = x0; gy = y0; gw = x1 - x0; gh = y1 - y0;
                                       clip = None; round = None; sticky = None; mask = None; alpha = a; layer });
        Buf.add_last o.okeys_ okey0; Buf.add_last o.zkeys_ o.zkey
      end
    end
  end

(* a transformed element: what it emitted since [m], one Group (its
   items in their painting order); its boxes for the pointer, its links
   and words, where the transform puts them (their bounding boxes) *)
let group o m (st : Style.t) ~bx ~by ~bw ~bh ~clip =
  let n = Buf.length o.items_ in
  let mat = tf_matrix (transforms st) ~bw ~bh in
  let ox = float (bx + px (fst st.torigin) ~of_:bw) and oy = float (by + px (snd st.torigin) ~of_:bh) in
  let full = mat_mul (mat_mul (mat_translate ox oy) mat) (mat_translate (-. ox) (-. oy)) in
  if o.dry = 0 && m.mi < n then begin
    let subs = Array.init (n - m.mi) (fun i -> (Buf.get o.zkeys_ (m.mi + i), Buf.get o.okeys_ (m.mi + i), Buf.get o.items_ (m.mi + i))) in
    let okey0 = Array.fold_left (fun k (_, ok, _) -> if compare_okeys ok k < 0 then ok else k) (Buf.get o.okeys_ m.mi) subs in
    Array.stable_sort (fun (a, oa, _) (b, ob, _) -> let c = zcompare a b in if c <> 0 then c else compare_okeys oa ob) subs;
    let items = Array.map (fun (_, _, it) -> it) subs in
    let x0, y0, x1, y1 = Array.fold_left (fun (a, b, c, d) it ->
        let x, y, w, h = item_box it in
        if w <= 0 || h <= 0 then (a, b, c, d) else (min a x, min b y, max c (x + w), max d (y + h)))
        (max_int, max_int, min_int, min_int) items in
    Buf.truncate o.items_ m.mi; o.sealed_i <- List.filter (fun r -> r.rb <= m.mi) o.sealed_i;
    Buf.truncate o.zkeys_ m.mi;
    Buf.truncate o.okeys_ m.mi;
    if x1 > x0 && y1 > y0 then begin
      Buf.add_last o.items_ (Group { m = full; items; gx = x0; gy = y0; gw = x1 - x0; gh = y1 - y0; clip; round = None; sticky = None; mask = None; alpha = 255; layer = no_layer });
      Buf.add_last o.okeys_ okey0; Buf.add_last o.zkeys_ o.zkey
    end
  end;
  (* (its boxes mapped even with nothing painted: an empty transformed
     box's, a picture to come's, for scripts) *)
  if o.dry = 0 then begin
    let remap get set len from =
      for i = from to len - 1 do set i (get i) done in
    (* (its boxes' own clips, transformed, within the ancestors' [clip],
       which the group has: a transformed slider's track in an overflow:
       hidden box, clicks past its edges and the page's sideways scroll
       took it whole, bsk.edu) *)
    let map_clip c =
      let own = Option.map (fun (a, b, c, d) ->
          let x, y, w, h = map_rect full a b (c - a) (d - b) in (x, y, x + w, y + h)) c in
      match own, clip with
      | None, c | c, None -> c
      | Some (a0, b0, a1, b1), Some (c0, d0, c1, d1) -> Some (max a0 c0, max b0 d0, min a1 c1, min b1 d1) in
    (* (the laid out box kept, the first transform's: an inner one's under
       an outer one keeps its own) *)
    let laid h = match h.hu with Some _ -> h.hu | None -> Some (h.hx, h.hy, h.hw, h.hh) in
    remap (fun i -> let h = Buf.get o.hits_ i in
            let hx, hy, hw, hh = map_rect full h.hx h.hy h.hw h.hh in { h with hx; hy; hw; hh; hclip = map_clip h.hclip; hu = laid h })
      (Buf.set o.hits_) (Buf.length o.hits_) m.mh;
    remap (fun i -> let h = Buf.get o.frags_ i in
            let hx, hy, hw, hh = map_rect full h.hx h.hy h.hw h.hh in { h with hx; hy; hw; hh; hclip = map_clip h.hclip; hu = laid h })
      (Buf.set o.frags_) (Buf.length o.frags_) m.mf;
    remap (fun i -> let l = Buf.get o.links_ i in
            let lx, ly, lw, lh = map_rect full l.lx l.ly l.lw l.lh in { l with lx; ly; lw; lh })
      (Buf.set o.links_) (Buf.length o.links_) m.ml
  end

(* ---- border-radius (CSS Backgrounds 3) ---- *)

(* a box's radii, resolved (a percentage: of its width, its height) and
   scaled down together where adjacent ones would overlap; None: square *)
(* ---- an animation's step that changes only opacity and transform: the
   layers' groups patched in the last layout, nothing laid out again
   (Wikipedia's pulsating dot, its ::before scaled and faded forever, cost
   a layout of the whole article, 0.9 s on a Pi 400, each time) ---- *)

(* a layer's element's matrix for its style, at its place as laid out:
   whether its group is a transform's, and the matrix *)
let layer_matrix (st : Style.t) (bx, by, bw, bh, clipped) =
  let tf = transforms st in
  if tf <> [] && (not (only_translations st) || clipped) then begin
    let mat = tf_matrix tf ~bw ~bh in
    let ox = float (bx + px (fst st.torigin) ~of_:bw) and oy = float (by + px (snd st.torigin) ~of_:bh) in
    (true, mat_mul (mat_mul (mat_translate ox oy) mat) (mat_translate (-. ox) (-. oy)))
  end else begin
    let dx, dy = List.fold_left (fun (dx, dy) f -> match f with
        | Style.Tf_translate (tx, ty) -> (dx + px tx ~of_:bw, dy + px ty ~of_:bh)
        | _ -> (dx, dy)) (0, 0) tf in
    (false, [| 1.; 0.; 0.; 1.; float dx; float dy |])
  end

(* the page with the groups of these layers' elements (id, new style) as
   their styles say: alpha their own opacity, the matrix their transform;
   None where a layout is needed (one not found as a layer in the page, its
   transform now of another kind) *)
let patch_why = ref ""
let patch_layers (p : page) (styles : (int * Style.t) list) =
  let exception No in
  let no why = patch_why := why; raise No in
  let wanted = Mutex.protect layer_boxes_lock (fun () ->
      List.map (fun (id, st) -> (id, (st, Hashtbl.find_opt layer_boxes id))) styles) in
  let found = Hashtbl.create 4 in
  let rec patch (it : item) : item = match it with
    | Group g when g.layer <> no_layer && List.mem_assoc g.layer wanted ->
      (match List.assoc g.layer wanted with
       | st, Some (bx, by, bw, bh, clipped, was) ->
         Hashtbl.replace found g.layer ();
         let transformed, m = layer_matrix st (bx, by, bw, bh, clipped) in
         if transformed <> was then no "the transform's kind";
         let alpha = own_op st in
         if transformed then
           (match g.items with
            | [| Group inner |] when inner.layer = no_layer ->
              (* (its bounds the transformed box's, as opacity_group found them) *)
              let it' = Group { inner with m } in
              let gx, gy, gw, gh = item_box it' in
              Group { g with alpha; items = [| it' |]; gx; gy; gw; gh }
            | _ -> no "not one transform group")
         else Group { g with alpha; m }
       | _, None -> no "no box")
    | Group g ->
      let items = Array.map patch g.items in
      if Array.for_all2 ( == ) items g.items then it else Group { g with items }
    | it -> it in
  match Array.map patch p.items with
  | items ->
    if List.for_all (fun (id, _) -> Hashtbl.mem found id) styles
    then Some { p with items; shifted = None; zoomed = None }
    else (patch_why := Printf.sprintf "not found: %s" (String.concat "," (List.filter_map (fun (id, _) -> if Hashtbl.mem found id then None else Some (string_of_int id)) styles)); None)
  | exception No -> None

let radii_of (st : Style.t) ~w ~h =
  match st.radii with
  | None -> None
  | Some r when w <= 0 || h <= 0 -> ignore r; None
  | Some r ->
    let f l ~of_ = float (px l ~of_) in
    let a = Array.make 8 0. in
    Array.iteri (fun i (x, y) -> a.(2 * i) <- Float.max 0. (f x ~of_:w); a.(2 * i + 1) <- Float.max 0. (f y ~of_:h)) r;
    (* (a corner with a zero radius either way is square) *)
    for i = 0 to 3 do if a.(2 * i) = 0. || a.(2 * i + 1) = 0. then (a.(2 * i) <- 0.; a.(2 * i + 1) <- 0.) done;
    let fw = float w and fh = float h in
    let scale = List.fold_left Float.min 1.
        [ (if a.(0) +. a.(2) > fw then fw /. (a.(0) +. a.(2)) else 1.);
          (if a.(6) +. a.(4) > fw then fw /. (a.(6) +. a.(4)) else 1.);
          (if a.(1) +. a.(7) > fh then fh /. (a.(1) +. a.(7)) else 1.);
          (if a.(3) +. a.(5) > fh then fh /. (a.(3) +. a.(5)) else 1.) ] in
    if scale < 1. then Array.iteri (fun i v -> a.(i) <- v *. scale) a;
    if Array.for_all (fun v -> v = 0.) a then None else Some a

(* the radii of the box inside, [t r b l] in from it: each less by those *)
let inner_radii a ~t ~r ~b ~l =
  let d = [| float l; float t; float r; float t; float r; float b; float l; float b |] in
  let x = Array.mapi (fun i v -> Float.max 0. (v -. d.(i))) a in
  for i = 0 to 3 do if x.(2 * i) = 0. || x.(2 * i + 1) = 0. then (x.(2 * i) <- 0.; x.(2 * i + 1) <- 0.) done;
  x

(* how much of the point (px, py) (a pixel's centre) a rounded box
   covers, 0 to 1: square inside its corners; in a corner, by the
   ellipse's signed distance (its edge smoothed over a pixel) *)
let rr_cover rr px py =
  let x0 = float rr.rx and y0 = float rr.ry in
  let x1 = x0 +. float rr.rw and y1 = y0 +. float rr.rh in
  if px < x0 || px > x1 || py < y0 || py > y1 then 0.
  else
    let a = rr.rr in
    let corner cx cy ex ey =
      let dx = px -. cx and dy = py -. cy in
      let g = (dx *. dx) /. (ex *. ex) +. (dy *. dy) /. (ey *. ey) -. 1. in
      let gx = dx /. (ex *. ex) and gy = dy /. (ey *. ey) in
      let n = 2. *. Float.sqrt (gx *. gx +. gy *. gy) in
      let d = if n > 0. then g /. n else -1. in
      Float.min 1. (Float.max 0. (0.5 -. d)) in
    if a.(0) > 0. && px < x0 +. a.(0) && py < y0 +. a.(1) then corner (x0 +. a.(0)) (y0 +. a.(1)) a.(0) a.(1)
    else if a.(2) > 0. && px > x1 -. a.(2) && py < y0 +. a.(3) then corner (x1 -. a.(2)) (y0 +. a.(3)) a.(2) a.(3)
    else if a.(4) > 0. && px > x1 -. a.(4) && py > y1 -. a.(5) then corner (x1 -. a.(4)) (y1 -. a.(5)) a.(4) a.(5)
    else if a.(6) > 0. && px < x0 +. a.(6) && py > y1 -. a.(7) then corner (x0 +. a.(6)) (y1 -. a.(7)) a.(6) a.(7)
    else 1.

(* an item cut to a rounded box: a group of it, untransformed *)
let rounded it rr =
  let gx, gy, gw, gh = item_box it in
  Group { m = [| 1.; 0.; 0.; 1.; 0.; 0. |]; items = [| it |]; gx; gy; gw; gh; clip = None; round = Some rr; sticky = None; mask = None; alpha = 255; layer = no_layer }

(* a stacking context's end (CSS 2.1 Appendix E: it is atomic): what it
   emitted since [m], in its own painting order (zkeys, then tree order),
   all given its key and order keys of its place in the tree, [pos], with
   their rank; its boxes for the pointer and its words the same. Nothing
   of it sorts outside it then: its background was under its level's
   other boxes, its z-index 9 over its later siblings, compared as keys
   whole before the tree order (Gmail's checkboxes under their panel,
   mynos-3a9g.115). Keys only: the buffers keep their order (boxes' hit
   slots are indices) *)
(* Mostly its order keys alone say its painting order already (its
   background first, then its flow's, then its positioned boxes', past
   unit_base): they are kept, and only its layer key set. Seen from the
   contexts ended in it, each one entry, its lowest and highest keys, and
   what is in none: not from all they hold again at each level (React
   Native's pages have every box a context, twenty deep: sorting and
   numbering all of it at each, 40 ms for a change in Bluesky, 500 in a
   list of 200 posts; mynos-3a9g.89.9). Else sorted and numbered *)
let seal_whole = ref (Sys.getenv_opt "ARIADNE_SEAL_WHOLE" <> None)
let seal o m ~key ~pos =
  if o.dry = 0 then begin
    let rank n from zk ok set =
      let idx = Array.init (n - from) (fun i -> from + i) in
      Array.stable_sort (fun a b -> let c = zcompare (zk a) (zk b) in if c <> 0 then c else compare_okeys (ok a) (ok b)) idx;
      Array.iteri (fun r i -> set i (pos @ [ r ])) idx;
      { ra = from; rb = n; rmin = idx.(0); rmax = idx.(n - from - 1) } in
    (* its entries' range, if their order keys alone put them in the order
       both keys do: those in none of its contexts and its contexts, each
       one entry, by their order keys; their layers then in order too *)
    let ordered n from zk ok ranges =
      if !seal_whole then None else begin
        let rec entries i acc = function
          | r :: rest when r.ra = i -> entries r.rb ((r.rmin, r.rmax) :: acc) rest
          | rest -> if i >= n then List.rev acc else entries (i + 1) ((i, i) :: acc) rest in
        let a = Array.of_list (entries from [] (List.rev ranges)) in
        let k = Array.length a in
        let sorted = ref true in
        for i = 1 to k - 1 do if !sorted && compare_okeys (ok (fst a.(i - 1))) (ok (fst a.(i))) > 0 then sorted := false done;
        if not !sorted then Array.stable_sort (fun (x, _) (y, _) -> compare_okeys (ok x) (ok y)) a;
        let good = ref true in
        for i = 1 to k - 1 do
          let x = snd a.(i - 1) and y = fst a.(i) in
          if !good && not ((zk x == zk y || zcompare (zk x) (zk y) <= 0) && compare_okeys (ok x) (ok y) <= 0) then good := false
        done;
        if !good then Some { ra = from; rb = n; rmin = fst a.(0); rmax = snd a.(k - 1) } else None
      end in
    (* (the ranges in it: this one's from now) *)
    let inside from l = let rec take acc = function r :: rest when r.ra >= from -> take (r :: acc) rest | rest -> (List.rev acc, rest) in take [] l in
    let n = Buf.length o.items_ in
    if m.mi < n then begin
      let zk = Buf.get o.zkeys_ and ok = Buf.get o.okeys_ in
      let mine, others = inside m.mi o.sealed_i in
      let r = match ordered n m.mi zk ok mine with
        | Some r -> for i = m.mi to n - 1 do if zk i != key then Buf.set o.zkeys_ i key done; r
        | None -> rank n m.mi zk ok (fun i k -> Buf.set o.zkeys_ i key; Buf.set o.okeys_ i k) in
      o.sealed_i <- r :: others
    end;
    (* (the boxes and the fragments one way or the other together: their
       keys are compared with each other's, element_at) *)
    let nh = Buf.length o.hits_ and nf = Buf.length o.frags_ in
    let mine_h, others_h = inside m.mh o.sealed_h and mine_f, others_f = inside m.mf o.sealed_f in
    let zk b i = (Buf.get b i).hz and ok b i = (Buf.get b i).ho in
    let fast b n from mine = if from >= n then Some None else Option.map Option.some (ordered n from (zk b) (ok b) mine) in
    let rh, rf = match fast o.hits_ nh m.mh mine_h, fast o.frags_ nf m.mf mine_f with
      | Some rh, Some rf ->
        let keyed b n from = for i = from to n - 1 do let h = Buf.get b i in if h.hz != key then Buf.set b i { h with hz = key } done in
        keyed o.hits_ nh m.mh; keyed o.frags_ nf m.mf;
        (rh, rf)
      | _ ->
        let whole b n from = if from >= n then None
          else Some (rank n from (zk b) (ok b) (fun i k -> Buf.set b i { (Buf.get b i) with hz = key; ho = k })) in
        (whole o.hits_ nh m.mh, whole o.frags_ nf m.mf) in
    o.sealed_h <- Option.to_list rh @ others_h;
    o.sealed_f <- Option.to_list rf @ others_f
  end

(* what was emitted since [m] cut to a rectangle (x0, y0, x1, y1), its
   boxes for the pointer too; what is inside it already, as it is *)
let cut_since o m ((x0, y0, x1, y1) as rect) =
  let clip0 = o.clip in
  let within = function
    | None -> rect
    | Some (a, b, c, d) -> (max a x0, max b y0, min c x1, min d y1) in
  o.clip <- Some (within clip0);
  for i = m.mi to Buf.length o.items_ - 1 do
    let it = Buf.get o.items_ i in
    let x, y, w, h = item_box it in
    if not (is_mark it) && (x < x0 || y < y0 || x + w > x1 || y + h > y1) && (w > 0 || h > 0) then
      Buf.set o.items_ i (match it with
          | Group gr -> Group { gr with clip = Some (within gr.clip) }
          | _ -> match clipped o it with
            | Some it -> it
            | None -> Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent })
  done;
  o.clip <- clip0;
  let hits b from = for i = from to Buf.length b - 1 do
      let h = Buf.get b i in
      if h.hx < x0 || h.hy < y0 || h.hx + h.hw > x1 || h.hy + h.hh > y1 then Buf.set b i { h with hclip = Some (within h.hclip) }
    done in
  hits o.hits_ m.mh; hits o.frags_ m.mf

(* what a box emitted since [m], cut to its rounded box (overflow). A
   stacking context's: one group at its place in the painting order,
   [key]: what it holds is painted with it, its own background under its
   flow included. Another box's: a group for each level of the nearest
   stacking context it has items in, at that level (CSS 2.1 Appendix E: a
   positioned descendant takes its level there, the box or not between
   them; overflow only cuts it). As one, at its lowest item's level, a
   z-index -1 in Gmail's list took the whole list, in a rounded panel,
   under the page's background (mynos-3a9g.100) *)
let round_group ?key o m rr =
  let n = Buf.length o.items_ in
  if o.dry = 0 && m.mi < n then begin
    let subs = Array.init (n - m.mi) (fun i -> (Buf.get o.zkeys_ (m.mi + i), Buf.get o.okeys_ (m.mi + i), Buf.get o.items_ (m.mi + i))) in
    Array.stable_sort (fun (a, oa, _) (b, ob, _) -> let c = zcompare a b in if c <> 0 then c else compare_okeys oa ob) subs;
    Buf.truncate o.items_ m.mi; o.sealed_i <- List.filter (fun r -> r.rb <= m.mi) o.sealed_i;
    Buf.truncate o.zkeys_ m.mi;
    Buf.truncate o.okeys_ m.mi;
    (* subs.(a) .. subs.(b - 1), one group at [key] *)
    let emit key a b =
      let part = Array.sub subs a (b - a) in
      let _, ok0, _ = part.(0) in
      let okey0 = Array.fold_left (fun k (_, ok, _) -> if compare_okeys ok k < 0 then ok else k) ok0 part in
      let items = Array.map (fun (_, _, it) -> it) part in
      let x0, y0, x1, y1 = Array.fold_left (fun (a, b, c, d) it ->
          let x, y, w, h = item_box it in
          if w <= 0 || h <= 0 then (a, b, c, d) else (min a x, min b y, max c (x + w), max d (y + h)))
          (max_int, max_int, min_int, min_int) items in
      if x1 > x0 && y1 > y0 then begin
        Buf.add_last o.items_ (Group { m = [| 1.; 0.; 0.; 1.; 0.; 0. |]; items; gx = x0; gy = y0; gw = x1 - x0; gh = y1 - y0;
                                            clip = None; round = Some rr; sticky = None; mask = None; alpha = 255; layer = no_layer });
        Buf.add_last o.okeys_ okey0; Buf.add_last o.zkeys_ key
      end in
    let count = Array.length subs in
    match key with
    | Some key -> emit key 0 count
    | None ->
      (* (at the level itself, not at its lowest item's: a context's
         background there is below it) *)
      let depth = List.length o.zctx in
      let level i = let k, _, _ = subs.(i) in Option.value (List.nth_opt k depth) ~default:(0, 0) in
      let a = ref 0 in
      for i = 1 to count do
        if i = count || level i <> level !a then (emit (o.zctx @ [ level !a ]) !a i; a := i)
      done
  end

(* a sticky box: what it emitted since [m], one Group (its items in
   their painting order, at its place in its parent's), moved as the
   scroll makes it stick; its boxes for the pointer and its links marked
   as its (an inner sticky box's: kept) *)
let sticky_group o m (k : sticky) =
  let n = Buf.length o.items_ in
  if o.dry = 0 then begin
    o.nsticky <- o.nsticky + 1;
    (* (nothing painted, an empty box: a group of nothing, for where the
       box sticks: what a script reads of it, an observer's sentinel) *)
    let empty okey items =
      Buf.add_last o.items_ (Group { m = [| 1.; 0.; 0.; 1.; 0.; 0. |]; items; gx = k.kx; gy = k.ky; gw = 0; gh = 0;
                                     clip = None; round = None; sticky = Some k; mask = None; alpha = 255; layer = no_layer });
      Buf.add_last o.okeys_ okey; Buf.add_last o.zkeys_ o.zkey in
    if m.mi >= n then empty (o.oprefix @ [ o.oseq ]) [||]
    else begin
      let subs = Array.init (n - m.mi) (fun i -> (Buf.get o.zkeys_ (m.mi + i), Buf.get o.okeys_ (m.mi + i), Buf.get o.items_ (m.mi + i))) in
    let okey0 = Array.fold_left (fun k (_, ok, _) -> if compare_okeys ok k < 0 then ok else k) (Buf.get o.okeys_ m.mi) subs in
      Array.stable_sort (fun (a, oa, _) (b, ob, _) -> let c = zcompare a b in if c <> 0 then c else compare_okeys oa ob) subs;
      let items = Array.map (fun (_, _, it) -> it) subs in
      let x0, y0, x1, y1 = Array.fold_left (fun (a, b, c, d) it ->
          let x, y, w, h = item_box it in
          if w <= 0 || h <= 0 then (a, b, c, d) else (min a x, min b y, max c (x + w), max d (y + h)))
          (max_int, max_int, min_int, min_int) items in
      Buf.truncate o.items_ m.mi; o.sealed_i <- List.filter (fun r -> r.rb <= m.mi) o.sealed_i;
      Buf.truncate o.zkeys_ m.mi;
    Buf.truncate o.okeys_ m.mi;
      if x1 > x0 && y1 > y0 then begin
        Buf.add_last o.items_ (Group { m = [| 1.; 0.; 0.; 1.; 0.; 0. |]; items; gx = x0; gy = y0; gw = x1 - x0; gh = y1 - y0;
                                            clip = None; round = None; sticky = Some k; mask = None; alpha = 255; layer = no_layer });
        Buf.add_last o.okeys_ okey0; Buf.add_last o.zkeys_ o.zkey
      end else empty okey0 items
    end;
    for i = m.mh to Buf.length o.hits_ - 1 do
      let h = Buf.get o.hits_ i in if h.hstick = 0 then Buf.set o.hits_ i { h with hstick = k.kid }
    done;
    for i = m.mf to Buf.length o.frags_ - 1 do
      let h = Buf.get o.frags_ i in if h.hstick = 0 then Buf.set o.frags_ i { h with hstick = k.kid }
    done;
    for i = m.ml to Buf.length o.links_ - 1 do
      let l = Buf.get o.links_ i in if l.lstick = 0 then Buf.set o.links_ i { l with lstick = k.kid }
    done
  end

(* a sticky box's scroll container (CSS Overflow 3): its nearest ancestor
   whose overflow is not visible, the root's and (the root's visible) the
   body's the viewport's (CSS Overflow 3 §3.3: they propagate) *)
let sticky_port o (n : Dom.node) =
  let visible (x : Dom.node) = match Style.get o.styles x with Some st -> not st.Style.overflow_clip | None -> true in
  let rec up (x : Dom.node) = match Nodes.parent_element x with
    | None -> None
    | Some p when Dom.is_html p "html" -> None
    | Some p when Dom.is_html p "body" && (match Nodes.parent_element p with Some r -> visible r | None -> true) -> up p
    | Some p -> (match Style.get o.styles p with
        | Some pst when pst.Style.overflow_clip || pst.scroll_x || pst.scroll_y -> Some p.Dom.id
        | _ -> up p) in
  up n

(* whether n's overflow is the viewport's, not its own (CSS Overflow 3
   §3.3): the root's, or the body's if the root's is visible. The box then
   neither clips nor scrolls: the page does, or (hidden) is not scrolled
   by hand, its content whole where it is (Ariadne's page_still) *)
let viewports_overflow o (n : Dom.node) (st : Style.t) =
  st.overflow_clip
  && (match Nodes.parent_element n with
      | None -> Dom.is_html n "html"
      | Some root ->
        Dom.is_html n "body" && Dom.is_html root "html" && Nodes.parent_element root = None
        && (match Style.get o.styles root with Some r -> not r.Style.overflow_clip | None -> true))

(* ---- floats ---- *)

let overlaps f y h = f.fy < y + h && f.fy + f.fh > y

let left_edge bfc y h x0 =
  List.fold_left (fun e f -> if f.left && overlaps f y h then max e (f.fx + f.fw) else e) x0 bfc.floats

let right_edge bfc y h x1 =
  List.fold_left (fun e f -> if (not f.left) && overlaps f y h then min e f.fx else e) x1 bfc.floats

let clear_y bfc which y =
  List.fold_left (fun m f ->
      if which = "both" || ((which = "left" || which = "inline-start") && f.left)
         || ((which = "right" || which = "inline-end") && not f.left)
      then max m (f.fy + f.fh) else m) y bfc.floats

(* the nearest float bottom below y: where to try again *)
let next_bottom bfc y =
  List.fold_left (fun m f ->
      if f.fy + f.fh > y then Some (match m with None -> f.fy + f.fh | Some b -> min b (f.fy + f.fh)) else m)
    None bfc.floats

(* where a float of outer size w x h goes, from y down *)
let place_float bfc ~left ~w ~h ~x0 ~x1 ~y =
  let rec go y n =
    let l = left_edge bfc y h x0 and r = right_edge bfc y h x1 in
    if r - l >= w || n > 50 then ((if left then l else r - w), y)
    else match next_bottom bfc y with
      | Some b -> go b (n + 1)
      | None -> ((if left then l else r - w), y) in
  go y 0

(* ---- the pieces of a block container's content ---- *)

type atom_kind =
  | Word of string
  | Space
  | Break
  | Box of { w : int; h : int; label : string; frame : bool; img : string option; ctl : Dom.node option;
             nested : (Dom.node * int) option;   (* an iframe, and its border's width *)
             ins : int array }   (* its border and padding, top, right, bottom, left: w and h are its border box *)
  | Ibox of { node : Dom.node; bw : int; bh : int; ml : int; mr : int; bl : int }
      (* an inline-block: [bl] its baseline from its border box's top (-1: its bottom) *)
  | Float of Dom.node                                                    (* a float met in a line *)
  | Abs of Dom.node                                                      (* where its static position is *)

(* an inline box with something of its own to paint (a background, a
   border): painted line by line, a piece in each line its atoms are in
   (CSS 2.1 10.8, Backgrounds 3's box-decoration-break: slice); [did]
   who it is, [ddy] its baseline's shift, [dfont] its font (its content
   area's height) *)
type deco = { did : int; dst : Style.t; ddy : int; dfont : Fonts.font }

(* an atom's: the boxes it is in (innermost first), those it is the last
   of (not a space: one at a line's end is dropped) *)
type decos = { inside : deco list; ends : deco list }

let no_decos = { inside = []; ends = [] }

(* a deco's piece in a line: where it begins and ends, whether its last *)
type deco_piece = { pd : deco; px0 : int; mutable px1 : int; mutable plast : bool }
let next_deco = Atomic.make 0

type atom = { kind : atom_kind; st : Style.t; font : Fonts.font; link : (string * Dom.node) option; deco : decos;
              dy : int;   (* raised (negative) or lowered by vertical-align: an atomic box's, its parent's baseline's *)
              pfont : Fonts.font;   (* its parent inline box's font (an atomic box's vertical-align: text-top, middle...) *)
              owner : Dom.node option;   (* the element it is of: a text's parent, an atomic element *)
              src : (Dom.node * int * int) option }   (* a word's or space's text node, and its bytes there *)

let in_deco a = match a.deco.inside with [] -> false | _ :: _ -> true

let no_ins = [| 0; 0; 0; 0 |]

(* an inline box's margin, border and padding in the line: room only, a
   Box with these insets (told by them, physically), nothing of it painted
   (its deco paints the box: its border was drawn again round each such
   room, a stray pixel or two) *)
let gap_ins = [| 0; 0; 0; 0 |]
let is_gap = function Box { ins; _ } -> ins == gap_ins | _ -> false

(* how far a box reaches above the baseline: a form control's text sits on
   the line's baseline (the box reaching below it), any other box sits on
   it *)
let box_above (a : atom) =
  match a.kind with
  | Box { h; ctl = Some n; _ } ->
    (match Forms.kind n with
     | Forms.Field _ | Button _ | Select | Chooser -> (h + a.font.ascent - a.font.descent) / 2
     | _ -> h)
  | Box { h; _ } -> h
  | _ -> 0

type piece =
  | P_block of Dom.node * Style.t
  | P_float of Dom.node * Style.t
  | P_abs of Dom.node * Style.t
  | P_atom of atom
  | P_text of string * Style.t * (string * Dom.node) option * deco list * int * Dom.node option * Dom.node option
      (* (its text node, last: None for generated content) *)
  | P_space of int * Style.t * deco list

let block_level = function
  | Block | List_item | Table | Table_row | Table_group | Table_caption | Flex | Grid | Table_cell -> true
  | _ -> false

let inline_box = function Inline_block | Inline_flex | Inline_grid -> true | _ -> false
let positioned (st : Style.t) = st.position = Absolute || st.position = Fixed

let transform st w =
  match st.Style.transform with
  | No_transform -> w
  | Upper -> String.uppercase_ascii w
  | Lower -> String.lowercase_ascii w
  | Capitalize -> String.capitalize_ascii w

let is_atomic n = List.mem (Dom.name n) [ "img"; "input"; "button"; "select"; "textarea"; "iframe"; "video";
                                          "canvas"; "embed"; "object"; "audio"; "svg" ]

(* ---- an img's source ---- *)

(* the candidates of a srcset: (url, density or width) *)
let srcset_candidates v =
  (* the HTML Standard's "parse a srcset attribute": a URL, up to white
     space (commas ending it dropped), then its descriptors (a tokenizer:
     parentheses keep commas), each candidate kept only if they are valid
     (one width "Nw" or one density "Nx", a height "Nh" with a width);
     ASCII white space is tab, LF, FF, CR, space *)
  let n = String.length v in
  let ws c = c = ' ' || c = '\t' || c = '\n' || c = '\012' || c = '\r' in
  let pos = ref 0 and out = ref [] in
  let digits s = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s in
  (* a valid floating-point number: -? (D+ (. D+)? | . D+) ([eE] [+-]? D+)? *)
  let float_valid s =
    let m = String.length s and i = ref 0 in
    let run () = let j = !i in while !i < m && s.[!i] >= '0' && s.[!i] <= '9' do incr i done; !i > j in
    if !i < m && s.[!i] = '-' then incr i;
    let int_part = run () in
    let ok = if !i < m && s.[!i] = '.' then (incr i; run ()) else int_part in
    let ok = ok && (if !i < m && (s.[!i] = 'e' || s.[!i] = 'E') then begin
        incr i; if !i < m && (s.[!i] = '+' || s.[!i] = '-') then incr i; run () end else true) in
    ok && !i = m in
  let parse_descriptors url descs =
    let width = ref None and density = ref None and height = ref None and error = ref false in
    List.iter (fun d ->
        let m = String.length d in
        let last = if m > 0 then d.[m - 1] else ' ' and rest = if m > 0 then String.sub d 0 (m - 1) else "" in
        if last = 'w' && digits rest then
          (if !width <> None || !density <> None then error := true
           else match int_of_string_opt rest with Some 0 | None -> error := true | Some w -> width := Some w)
        else if last = 'x' && float_valid rest then
          (if !width <> None || !density <> None || !height <> None then error := true
           else match float_of_string_opt rest with Some x when x >= 0. -> density := Some x | _ -> error := true)
        else if last = 'h' && digits rest then
          (if !height <> None || !density <> None then error := true
           else match int_of_string_opt rest with Some 0 | None -> error := true | Some h -> height := Some h)
        else error := true) descs;
    if !height <> None && !width = None then error := true;
    if not !error then
      out := (url, match !width, !density with
        | Some w, _ -> `W (float w) | None, Some x -> `X x | None, None -> `X 1.) :: !out in
  let rec split () =
    while !pos < n && (ws v.[!pos] || v.[!pos] = ',') do incr pos done;
    if !pos < n then begin
      let start = !pos in
      while !pos < n && not (ws v.[!pos]) do incr pos done;
      let url = String.sub v start (!pos - start) in
      if String.ends_with ~suffix:"," url then begin
        let k = ref (String.length url) in
        while !k > 0 && url.[!k - 1] = ',' do decr k done;
        parse_descriptors (String.sub url 0 !k) [];
        split ()
      end else begin
        (* the descriptors' tokenizer *)
        while !pos < n && ws v.[!pos] do incr pos done;
        let cur = Buffer.create 8 and descs = ref [] in
        let push () = if Buffer.length cur > 0 then (descs := Buffer.contents cur :: !descs; Buffer.clear cur) in
        let state = ref `In and fin = ref false in
        while not !fin do
          if !pos >= n then (push (); fin := true)
          else begin
            let c = v.[!pos] in
            (match !state with
             | `In ->
               if ws c then (push (); state := `After)
               else if c = ',' then (push (); fin := true)
               else (Buffer.add_char cur c; if c = '(' then state := `Parens)
             | `Parens -> Buffer.add_char cur c; if c = ')' then state := `In
             | `After -> if not (ws c) then (state := `In; decr pos));
            incr pos
          end
        done;
        parse_descriptors url (List.rev !descs);
        split ()
      end
    end in
  split ();
  List.rev !out

(* the HTML Standard's "parse a sizes attribute": the first size whose
   media condition holds (or that has none), a length (not a percentage,
   not negative); else 100vw. In CSS pixels *)
let source_size ?auto ~vw ~vh v =
  let ctx = { Style.vw = float vw; vh = float vh; root_fs = 16.; fs = 16.; parent_fs = 16. } in
  let parts = Style.split_commas (Css.parse_values v) in
  let is_auto part = match List.filter (fun c -> c <> Css.Tok Css.Whitespace) part with
    | [ Css.Tok (Css.Ident a) ] -> String.lowercase_ascii a = "auto" | _ -> false in
  (* (auto first, for a lazy img: its own width) *)
  match auto, parts with
  | Some w, first :: _ when is_auto first -> Lazy.force w
  | _ ->
  let pick part =
    match List.rev (List.filter (fun c -> c <> Css.Tok Css.Whitespace) part) with
    | [] -> None
    | last :: rcond ->
      let cond = List.rev rcond in
      let size = match last with
        | Css.Tok (Css.Percentage _) -> None
        | x -> (match Style.length ctx [ x ] with
            | Some (Len (p, q)) when q = 0. && not (Float.sign_bit q) && p >= 0. -> Some p
            | _ -> None) in
      (match size with
       | Some sz when cond = [] || Style.media_ok ~width:vw ~height:vh cond -> Some sz
       | _ -> None) in
  match List.find_map pick parts with
  | Some sz -> sz
  | None -> float vw

(* a source set: its candidates (URL, density), widths made densities by
   the source size; the img's src a 1x one when no candidate is 1x and
   none has a width; of candidates of one density, the first (the
   Standard's "remove the later duplicates") *)
let source_set ?auto ~vw ~vh ?src ?sizes srcset =
  let cands = srcset_candidates srcset in
  let size = lazy (source_size ?auto ~vw ~vh (Option.value sizes ~default:"")) in
  let set = List.map (fun (u, d) -> match d with
      | `X x -> (u, x)
      | `W w -> (u, w /. Lazy.force size)) cands in
  let has_w = List.exists (function (_, `W _) -> true | _ -> false) cands in
  let set = match src with
    | Some s when s <> "" && not has_w && not (List.exists (fun (_, d) -> d = 1.) set) -> set @ [ (s, 1.) ]
    | _ -> set in
  List.fold_left (fun acc (u, d) -> if List.exists (fun (_, d') -> d' = d) acc then acc else (u, d) :: acc) [] set
  |> List.rev

(* the one for a screen of one pixel a CSS pixel: the density nearest
   from 1 up (else the highest) *)
let pick_candidate set =
  let l = List.stable_sort (fun (_, a) (_, b) -> compare a b) set in
  match List.find_opt (fun (_, d) -> d >= 1.) l with
  | Some c -> Some c
  | None -> (match List.rev l with c :: _ -> Some c | [] -> None)

(* pictures imaged decodes (by their type): not AVIF, JPEG XL *)
let decodable_type t =
  match String.lowercase_ascii (String.trim t) with
  | "" | "image/png" | "image/jpeg" | "image/jpg" | "image/gif" | "image/svg+xml" | "image/bmp" | "image/apng"
  | "image/webp" -> true
  | _ -> false

(* an img's source and its density (the HTML Standard's "select an image
   source", for a screen of one pixel a CSS pixel, a viewport [vw] x
   [vh]): of its <picture>, the first <source> before it whose media
   holds, of a type imaged decodes, with a srcset; else its own srcset
   (with its src) or src *)
let img_url_choice ?(vw = 1024) ?(vh = 768) ?width (n : Dom.node) =
  let attr (x : Dom.node) k = match Dom.attr x k with Some v when String.trim v <> "" -> Some (String.trim v) | _ -> None in
  (* sizes=auto (the img's own sizes, a <source>'s too): a loading=lazy
     img's width ([width]: as laid out; else its width attribute, else
     300) *)
  let auto =
    match Dom.attr n "loading" with
    | Some l when String.lowercase_ascii (String.trim l) = "lazy" ->
      Some (lazy (match width with
          | Some f -> float (f ())
          | None -> (match Option.bind (Dom.attr n "width") (fun v -> float_of_string_opt (String.trim v)) with
              | Some w when w >= 0. -> w | _ -> 300.)))
    | _ -> None in
  let img_sizes = Dom.attr n "sizes" in
  let sizes_of (x : Dom.node) =
    (* (auto on the img stands for its sources' sizes too) *)
    match auto, img_sizes with
    | Some _, Some s when (match Style.split_commas (Css.parse_values s) with
        | first :: _ -> (match List.filter (fun c -> c <> Css.Tok Css.Whitespace) first with
            | [ Css.Tok (Css.Ident a) ] -> String.lowercase_ascii a = "auto" | _ -> false)
        | [] -> false) -> Some s
    | _ -> Dom.attr x "sizes" in
  let from_picture () =
    match n.parent with
    | Some p when Dom.is_html p "picture" ->
      let rec go = function
        | [] -> None
        | (c : Dom.node) :: _ when c == n -> None
        | (c : Dom.node) :: rest when Dom.is_html c "source" ->
          let media_ok = match Dom.attr c "media" with
            | None -> true
            | Some m -> String.trim m = "" || Style.media_ok ~width:vw ~height:vh (Css.parse_values m) in
          (match attr c "srcset" with
           | Some ss when media_ok && decodable_type (Option.value (Dom.attr c "type") ~default:"") ->
             (match pick_candidate (source_set ?auto ~vw ~vh ?sizes:(sizes_of c) ss) with
              | Some c -> Some c
              | None -> go rest)
           | _ -> go rest)
        | _ :: rest -> go rest in
      go (Dom.children p)
    | _ -> None in
  match from_picture () with
  | Some c -> Some c
  | None ->
    match attr n "srcset" with
    | Some ss ->
      (match pick_candidate (source_set ?auto ~vw ~vh ?src:(attr n "src") ?sizes:img_sizes ss) with
       | Some c -> Some c
       | None -> Option.map (fun u -> (u, 1.)) (attr n "src"))
    | None -> Option.map (fun u -> (u, 1.)) (attr n "src")

(* an img's picture, as it is asked for and kept (the HTML Standard's
   list of available images: by URL and CORS mode): its URL, after its
   CORS settings attribute's state (2.5.4) when it has one, "\001a"
   Anonymous (any value but use-credentials, the empty one too), "\001u"
   Use Credentials; no attribute, No CORS, the URL alone (that of a
   background, of a poster) *)
let pic_key (n : Dom.node) url =
  match Dom.attr n "crossorigin" with
  | None -> url
  | Some v when String.lowercase_ascii v = "use-credentials" -> "\001u" ^ url
  | Some _ -> "\001a" ^ url
(* a picture's key taken apart: its CORS mode (None: no-cors; Some true:
   with credentials), its URL *)
let pic_request key =
  if String.length key >= 2 && key.[0] = '\001' then
    (Some (key.[1] = 'u'), String.sub key 2 (String.length key - 2))
  else (None, key)

let img_choice ?vw ?vh ?width n =
  Option.map (fun (u, d) -> (pic_key n u, d)) (img_url_choice ?vw ?vh ?width n)

let img_source ?vw ?vh ?width n = Option.map fst (img_choice ?vw ?vh ?width n)

(* a picture's own size, as the img shows it: its pixels over its density *)
let density_corrected d (w, h) =
  if d = 1. || d <= 0. || Float.is_nan d then (w, h)
  else (int_of_float (float w /. d), int_of_float (float h /. d))

(* a replaced or form element, as a box in the line *)
(* a box's border, as CSS Backgrounds 3 draws it: each side its colour
   (currentcolor, -1; transparent ones not drawn), a ring where the corners
   are rounded *)
let paint_border ?(skip_l = false) ?(skip_r = false) o (st : Style.t) ~bx ~y ~bw ~h ~radii =
  (* ([skip_l], [skip_r]: an inline box's piece, not its first or last) *)
  let b i = if (i = 3 && skip_l) || (i = 1 && skip_r) then 0 else int_of_float (border st i) in
  if st.visible && not st.transparent && o.dry = 0 then begin
    (* a border's colour: currentcolor (-1), or 0xAARRGGBB; transparent ones are not drawn *)
    (* (translucent as given: rgba(0,0,0,.1) a faint line, not black) *)
    let c i = if Argb.is_none st.border_color.(i) then Argb.of_rgb (shown_rgb st) else bg_color (shown_border st i) in
    let shown i = b i > 0 && (Argb.is_none st.border_color.(i) || visible_color st.border_color.(i)) in
    (* (rounded: a ring, each side its colour) *)
    let ring = match radii with
      | Some r when List.exists shown [ 0; 1; 2; 3 ] ->
        let bt = if shown 0 then b 0 else 0 and br = if shown 1 then b 1 else 0
        and bb = if shown 2 then b 2 else 0 and bl = if shown 3 then b 3 else 0 in
        let hole = { rx = bx + bl; ry = y + bt; rw = max 0 (bw - bl - br); rh = max 0 (h - bt - bb);
                     rr = inner_radii r ~t:bt ~r:br ~b:bb ~l:bl } in
        let first = c (List.find shown [ 0; 1; 2; 3 ]) in
        let sides = Array.init 4 (fun i -> if shown i then c i else Argb.none) in
        let one = Array.for_all (fun x -> Argb.is_none x || Argb.equal x first) sides in
        emit o (Round { x = bx; y; w = bw; h; r; hole = Some hole; color = first;
                        sides = (if one then None else Some sides); clip = None });
        true
      | _ -> false in
    if not ring then begin
    if shown 0 then emit o (Fill { x = bx; y; w = bw; h = b 0; color = c 0 });
    if shown 2 then emit o (Fill { x = bx; y = y + h - b 2; w = bw; h = b 2; color = c 2 });
    if shown 3 then emit o (Fill { x = bx; y; w = b 3; h; color = c 3 });
    if shown 1 then emit o (Fill { x = bx + bw - b 1; y; w = b 1; h; color = c 1 })
    end
  end

let atomic o (n : Dom.node) (st : Style.t) ~cw : atom_kind option =
  let st = resolve_heights o st in
  let a = Dom.attr n in
  let size default_w default_h =
    let w = match st.width with Auto -> default_w | l -> px l ~of_:cw in
    let h = match st.height with Auto -> default_h | l -> px l ~of_:cw in
    (w, h) in
  match Dom.name n with
  | "img" ->
    let alt = Option.value (a "alt") ~default:"" in
    (* (sizes=auto: its width as CSS gives it, else its attribute's, else 300) *)
    let css_width () = match st.width with
      | Auto -> (match Option.bind (a "width") (fun v -> float_of_string_opt (String.trim v)) with
          | Some w when w >= 0. -> int_of_float w
          | _ -> 300)
      | l -> px l ~of_:cw in
    let choice = img_choice ~vw:o.vw ~vh:o.vh ~width:css_width n in
    let src = Option.map fst choice and density = match choice with Some (_, d) -> d | None -> 1. in
    let num k = Option.bind (a k) (fun v -> float_of_string_opt (String.trim v)) in
    let sized = (match num "width", num "height" with Some w, Some h -> w > 0. && h > 0. | _ -> false)
                || (not (is_auto st.width) && not (is_auto st.height)) in
    (* its own size, once fetched; noted when the layout depends on it *)
    let natural = match src with
      | Some u -> (match o.natural u with
          | Some nat -> Some (natural_corrected density nat)
          | None -> if not sized && not (List.mem u o.unsized_) then o.unsized_ <- u :: o.unsized_; None)
      | None -> None in
    (* the width and height attributes give the ratio (HTML's mapping to
       aspect-ratio), then the picture's own; one size given in CSS, the
       other follows *)
    let ratio = match num "width", num "height", natural with
      | _ when st.aspect > 0. && not st.aspect_auto -> Some (1. /. st.aspect)
      | Some w, Some h, _ when w > 0. && h > 0. -> Some (h /. w)
      | _, _, Some n when n.natr > 0. -> Some n.natr
      | _ when st.aspect > 0. -> Some (1. /. st.aspect)
      | _ -> None in
    (* max-width: a length always; a percentage only once the container's
       width is known (not while measuring natural widths, at 0) *)
    let clamp_w w = match st.max_width with
      | Len (p, 0.) -> min w (int_of_float p)
      | Len (_, _) as l when cw > 0 -> min w (px l ~of_:cw)
      | _ -> w in
    (* min-width, min-height, max-height (max-height a percentage only of a
       definite containing block's height: resolve_heights) *)
    let lim_w l = match l with Len (p, 0.) -> Some (int_of_float p) | Len _ when cw > 0 -> Some (px l ~of_:cw) | _ -> None in
    let lim_h l = match l with Len (p, 0.) -> Some (int_of_float p) | _ -> None in
    let minw = Option.value (lim_w st.min_width) ~default:0 and minh = Option.value (lim_h st.min_height) ~default:0 in
    let maxw = Option.map (max minw) (lim_w st.max_width) and maxh = Option.map (max minh) (lim_h st.max_height) in
    let clamp_h h = max minh (match maxh with Some m -> min h m | None -> h) in
    (* CSS 2.1 10.4's table: a replaced element with a ratio, its width
       and height both auto, within the four (the ratio kept where it can) *)
    let constrain w h =
      let inf = max_int and f = float_of_int and i x = int_of_float (Float.round x) in
      let mw = Option.value maxw ~default:inf and mh = Option.value maxh ~default:inf in
      if w <= 0 || h <= 0 then (max minw (min w mw), clamp_h h)
      else
        let ow = w > mw and uw = w < minw and oh = h > mh and uh = h < minh in
        let sc a b c = f a *. f b /. f c in
        if ow && oh then
          (if f mw /. f w <= f mh /. f h then (mw, max minh (i (sc mw h w))) else (max minw (i (sc mh w h)), mh))
        else if uw && uh then
          (if f minw /. f w <= f minh /. f h then (min mw (i (sc minh w h)), minh) else (minw, min mh (i (sc minw h w))))
        else if uw && oh then (minw, mh)
        else if ow && uh then (mw, minh)
        else if ow then (mw, max minh (i (sc mw h w)))
        else if uw then (minw, min mh (i (sc minw h w)))
        else if oh then (max minw (i (sc mh w h)), mh)
        else if uh then (min mw (i (sc minh w h)), minh)
        else (w, h) in
    (* drawn (once its pixels arrive) when its size is known, given or its
       own; else, for now, a frame with the alt text *)
    let box w h =
      if src <> None && (natural <> None || sized) then Box { ins = no_ins; w; h; label = ""; frame = false; img = src; ctl = None; nested = None }
      else Box { ins = no_ins; w; h; label = alt; frame = true; img = None; ctl = None; nested = None } in
    (match st.width, st.height, ratio with
     (* (no size known: its alt text; else, a picture to come (a src),
        an empty replaced box where it is, 0 x 0, which scripts and lazy
        loading find (getBoundingClientRect, scrollIntoView); else none) *)
     (* (natural dimensions without a ratio: the default sizing's) *)
     | Auto, Auto, None when natural <> None ->
       let w, h = natural_concrete (Option.get natural) in
       Some (box (max minw (clamp_w w)) (clamp_h h))
     | Auto, Auto, None ->
       if alt <> "" then Some (Word ("[" ^ alt ^ "]"))
       else if src <> None then Some (Box { ins = no_ins; w = 0; h = 0; label = ""; frame = false; img = None; ctl = None; nested = None })
       else None
     | w, Auto, Some r when not (is_auto w) ->
       let w = max minw (clamp_w (px w ~of_:cw)) in
       Some (box w (clamp_h (int_of_float (float w *. r))))
     | Auto, h, Some r when not (is_auto h) ->
       let h = clamp_h (px h ~of_:cw) in
       Some (box (max minw (clamp_w (int_of_float (float h /. r)))) h)
     | Auto, Auto, Some r ->
       let w0 = match num "width", natural with
         | Some w, _ when num "height" <> None -> int_of_float w
         | _, Some n when n.natw >= 0 -> n.natw
         | _, Some n when n.nath >= 0 -> int_of_float (Float.round (float n.nath /. r))
         (* (a ratio alone, an SVG's viewBox's: the containing block's width,
            CSS 2.1 10.3.2's; nothing while measuring, as an inline svg) *)
         | _, Some _ -> clamp_w cw
         | _ -> 0 in
       let w, h = constrain w0 (int_of_float (Float.round (float w0 *. r))) in
       Some (box w h)
     (* (no ratio: an img representing nothing (empty alt, no picture
        size) has a natural size of zero, as an empty inline (the HTML
        Standard's rendering, images); one with alt text, a line's; its
        width and height both given: each within its own min and max,
        CSS 2.1 10.4 and 10.7, the ratio not kept) *)
     | _ ->
       let w, h = match natural with
         | Some n -> let dw, dh = natural_concrete n in size dw dh
         | None -> size 0 (if a "alt" = Some "" && natural = None then 0 else Metrics.line_height st) in
       Some (box (max minw (clamp_w w)) (clamp_h h)))
  | "input" | "button" | "select" | "textarea" ->
    (* a form control: its box, the painter shows its state (Forms.shown) *)
    (* (its native frame, unless the page styled its border) *)
    let ctl w h = Some (Box { ins = no_ins; w; h; label = ""; frame = not st.border_declared; img = None; ctl = Some n; nested = None }) in
    let shown = (Forms.shown n).text in
    (match Forms.kind n with
     | Forms.Not_control -> None
     | Check -> ctl 13 13
     | Radio -> Some (Box { ins = no_ins; w = 13; h = 13; label = ""; frame = false; img = None; ctl = Some n; nested = None })
     | Button _ ->
       let w, h = size (Metrics.width st shown + 16) (Metrics.line_height st + 4) in ctl w h
     (* a file input: its button, then its files' names (a width of its
        own, as browsers: a name too long cut) *)
     | Chooser ->
       let names = max (Metrics.width st "No file chosen") (20 * Metrics.width st "n") in
       let w, h = size (Metrics.width st shown + 16 + 8 + names) (Metrics.line_height st + 4) in
       Some (Box { ins = no_ins; w; h; label = ""; frame = false; img = None; ctl = Some n; nested = None })
     | Select ->
       (* the chosen option, and its arrow *)
       let w, h = size (Metrics.width st shown + 28) (Metrics.line_height st + 4) in ctl w h
     | Area ->
       let cols = Option.value (Option.bind (a "cols") int_of_string_opt) ~default:20 in
       let rows = Option.value (Option.bind (a "rows") int_of_string_opt) ~default:2 in
       let w, h = size (cols * Metrics.width st "n" + 8) (rows * Metrics.line_height st + 4) in ctl w h
     | Field _ ->
       let chars = Option.value (Option.bind (a "size") int_of_string_opt) ~default:20 in
       let w, h = size (max 40 (int_of_float (float chars *. st.font_size *. 0.62) + 10)) (Metrics.line_height st + 6) in
       ctl w h)
  | "iframe" ->
    (* the document it holds is drawn by the window (a Frame item), inside
       its border (2px inset in browsers: a frame here) *)
    let b = int_of_float (Float.max (border st 3) (border st 0)) in
    let w, h = size 300 150 in
    let w, h = if st.border_box then (w, h) else (w + 2 * b, h + 2 * b) in
    Some (Box { ins = no_ins; w; h; label = ""; frame = b > 0; img = None; ctl = None; nested = Some (n, b) })
  | "canvas" ->
    (* its pixels are its scripts' (their bitmap, by its node: the
       window's); transparent until they draw *)
    let w, h = size 300 150 in
    Some (Box { ins = no_ins; w; h; label = ""; frame = false; img = Some ("canvas:" ^ string_of_int n.Dom.id); ctl = None; nested = None })
  (* an audio's native controls (the HTML Standard's rendering, 15.4.17:
     the user agent's): the window draws them *)
  | "audio" when a "controls" <> None ->
    let w, h = size 300 32 in
    Some (Box { ins = no_ins; w; h; label = ""; frame = true; img = None; ctl = Some n; nested = None })
  (* a video (V1): its natural size its video's once its resource says
     it, else its poster's once fetched; without one, the default object
     size (300 x 150, each side its own: the HTML Standard's rendering,
     15.4.17); one side given, the other in the natural ratio. Its
     pictures the window's (src "video:", its node's id, and its poster
     after a newline: the ring mediad shows them in, the poster before) *)
  | "video" ->
    let poster = match a "poster" with Some p when String.trim p <> "" -> Some (String.trim p) | _ -> None in
    let natural = match Dom_api.video_size n.Dom.id with
      | Some _ as s -> s
      | None ->
        (* (a loading=lazy one's poster: fetched once drawn, near the view) *)
        let lazy_ = match a "loading" with Some v -> String.lowercase_ascii (String.trim v) = "lazy" | None -> false in
        (match poster with
         | Some p when not lazy_ -> (match o.image p with
             | Some _ as s -> s
             | None -> if not (List.mem p o.unsized_) then o.unsized_ <- p :: o.unsized_; None)
         | _ -> None) in
    let w, h = match natural, st.width, st.height with
      | None, _, _ -> size 300 150
      | Some (nw, nh), Auto, Auto -> (nw, nh)
      | Some (nw, nh), wl, Auto -> let w = px wl ~of_:cw in (w, int_of_float (Float.round (float w *. float nh /. float (max 1 nw))))
      | Some (nw, nh), Auto, hl -> let h = px hl ~of_:cw in (int_of_float (Float.round (float h *. float nw /. float (max 1 nh))), h)
      | Some _, wl, hl -> (px wl ~of_:cw, px hl ~of_:cw) in
    let src = "video:" ^ string_of_int n.Dom.id ^ (match poster with Some p -> "\n" ^ p | None -> "") in
    (* (its controls, if asked for: the window's, over its picture) *)
    let ctl = if a "controls" <> None then Some n else None in
    Some (Box { ins = no_ins; w; h; label = ""; frame = false; img = Some src; ctl; nested = None })
  | "embed" | "object" | "audio" ->
    let w, h = size 300 150 in
    Some (Box { ins = no_ins; w; h; label = Dom.name n; frame = true; img = None; ctl = None; nested = None })
  | "svg" ->
    (* drawn by imaged, as a data: URL (Svg): its size from CSS, else its
       attributes, the other side from the viewBox's ratio; with a ratio
       alone, the containing block's width (CSS 2.1 10.3.2: nothing while
       measuring, so 0 in a shrink-to-fit box, as in browsers); with
       nothing, 300 x 150 *)
    let num k = Option.bind (a k) (fun v ->
        let v = String.trim v in
        let v = if String.ends_with ~suffix:"px" v then String.sub v 0 (String.length v - 2) else v in
        Option.map int_of_float (float_of_string_opt v)) in
    let w = match st.width with Auto -> num "width" | l -> Some (px l ~of_:cw) in
    let h = match st.height with Auto -> num "height" | l -> Some (px l ~of_:cw) in
    let ratio = Svg.ratio n in
    let clamp_cw w = match st.max_width with Auto -> w | l -> min w (px l ~of_:cw) in
    let w, h = match w, h, ratio with
      | Some w, Some h, _ -> (w, h)
      | Some w, None, Some r -> (w, int_of_float (Float.round (float w *. r)))
      | Some w, None, None -> (w, 150)
      | None, Some h, Some r when r > 0. -> (int_of_float (Float.round (float h /. r)), h)
      | None, Some h, _ -> (300, h)
      | None, None, Some r -> (clamp_cw cw, int_of_float (Float.round (float (clamp_cw cw) *. r)))
      | None, None, None -> (300, 150) in
    if w <= 0 || h <= 0 || not st.visible then None
    else Some (Box { ins = no_ins; w; h; label = ""; frame = false; ctl = None; nested = None;
                     img = (if o.dry > 0 then Some "" else
                              (* (the one it was, if nothing in it changed: a chart's is some
                                 megabytes, made anew at each layout of its page) *)
                              match Hashtbl.find_opt o.svgs n.id with
                              | Some k when k.s_clean && k.sw = w && k.sh = h -> Some k.s_url
                              | was ->
                                let u = Svg.data_url o.styles ~w ~h n in
                                (match was with
                                 | Some k when k.s_url = u -> k.s_clean <- true; k.sw <- w; k.sh <- h; Some k.s_url
                                 | _ ->
                                   Option.iter (fun k -> Hashtbl.replace o.svg_was u k.s_url) was;
                                   Hashtbl.replace o.svgs n.id { sw = w; sh = h; s_url = u; s_clean = true };
                                   Some u)) })
  | _ -> None

(* a picture laid out as a block (a flex or grid item, display: block):
   its content size, and its src once its size is known *)
(* object-fit and object-position (CSS Images 3, 5.5 and 5.6): where a
   picture of natural size nw x nh goes in a box w x h, as (dx, dy, pw,
   ph) from the box's corner; fill (the initial value) the box itself *)
let object_place (st : Style.t) ~w ~h (nw, nh) =
  let words v = List.filter (fun c -> c <> Css.Tok Css.Whitespace) v in
  let idents v = List.filter_map (function Css.Tok (Css.Ident k) -> Some (String.lowercase_ascii k) | _ -> None) (words v) in
  let fit = match List.assoc_opt "object-fit" st.extra with Some v -> idents v | None -> [] in
  if fit = [] || fit = [ "fill" ] || nw <= 0 || nh <= 0 || w <= 0 || h <= 0 then (0, 0, w, h)
  else begin
    let fw = float w /. float nw and fh = float h /. float nh in
    let scale = match fit with
      | [ "contain" ] -> Float.min fw fh
      | [ "cover" ] -> Float.max fw fh
      | [ "none" ] -> 1.
      | l when List.mem "scale-down" l ->
        Float.min 1. (if List.mem "cover" l then Float.max fw fh else Float.min fw fh)
      | _ -> Float.min fw fh in
    let pw = max 1 (int_of_float (Float.round (float nw *. scale)))
    and ph = max 1 (int_of_float (Float.round (float nh *. scale))) in
    (* (the position: keywords, percentages of the room left, pixels;
       one value, the other centred) *)
    let place room = function
      | Css.Tok (Css.Ident k) ->
        (match String.lowercase_ascii k with
         | "left" | "top" -> Some 0 | "right" | "bottom" -> Some room | "center" -> Some (room / 2) | _ -> None)
      | Css.Tok (Css.Percentage p) -> Some (int_of_float (Float.round (float room *. p /. 100.)))
      | Css.Tok (Css.Dimension (px, "px")) -> Some (int_of_float px)
      | Css.Tok (Css.Number (0., _)) -> Some 0
      | _ -> None in
    let vertical = function Css.Tok (Css.Ident k) -> (match String.lowercase_ascii k with "top" | "bottom" -> true | _ -> false) | _ -> false in
    let rx = w - pw and ry = h - ph in
    let dx, dy = match Option.map words (List.assoc_opt "object-position" st.extra) with
      | Some [ a ] when vertical a -> (rx / 2, Option.value (place ry a) ~default:(ry / 2))
      | Some [ a ] -> (Option.value (place rx a) ~default:(rx / 2), ry / 2)
      | Some [ a; b ] when vertical a ->
        (Option.value (place rx b) ~default:(rx / 2), Option.value (place ry a) ~default:(ry / 2))
      | Some [ a; b ] -> (Option.value (place rx a) ~default:(rx / 2), Option.value (place ry b) ~default:(ry / 2))
      | _ -> (rx / 2, ry / 2) in
    (dx, dy, pw, ph)
  end

(* a replaced box's picture (an image's, a video's: its natural size its
   video's, else its poster's) in the box x, y, w x h, by object-fit: cut
   to the box when larger *)
let replaced_image o (st : Style.t) ~x ~y ~w ~h src =
  let natural =
    if String.starts_with ~prefix:"video:" src then
      let rest = String.sub src 6 (String.length src - 6) in
      let id, poster = match String.index_opt rest '\n' with
        | Some i -> (String.sub rest 0 i, Some (String.sub rest (i + 1) (String.length rest - i - 1)))
        | None -> (rest, None) in
      match Option.bind (int_of_string_opt id) Dom_api.video_size with
      | Some _ as s -> s
      | None -> Option.bind poster o.image
    else if String.starts_with ~prefix:"canvas:" src then None
    else o.image src in
  match natural with
  | None -> Image { x; y; w; h; src; clip = None; op = 255 }
  | Some nat ->
    let dx, dy, pw, ph = object_place st ~w ~h nat in
    let clip = if dx < 0 || dy < 0 || dx + pw > w || dy + ph > h then Some (x, y, x + w, y + h) else None in
    Image { x = x + dx; y = y + dy; w = pw; h = ph; src; clip; op = 255 }


(* a replaced element in a line: its border box (CSS 2 10.3.2, 10.6.2):
   its content's size and its border and padding, or, box-sizing:
   border-box and a size given, that size; its border drawn round it (an
   iframe's own, kept apart) *)
let with_insets (st : Style.t) ~cw = function
  | Box ({ nested = None; _ } as b) as k ->
    let bdr i = int_of_float (border st i) and pad i = px st.padding.(i) ~of_:cw in
    let ins = Array.init 4 (fun i -> bdr i + max 0 (pad i)) in
    if Array.for_all (( = ) 0) ins then k
    else
      let w = if st.border_box && not (is_auto st.width) then max b.w (ins.(1) + ins.(3)) else b.w + ins.(1) + ins.(3)
      and h = if st.border_box && not (is_auto st.height) then max b.h (ins.(0) + ins.(2)) else b.h + ins.(0) + ins.(2) in
      Box { b with w; h; ins }
  | k -> k
let replaced o (n : Dom.node) (st : Style.t) ~cw =
  (* (a canvas, a video... too: positioned or a flex item, its bitmap as
     an inline one's; Excalidraw's canvases are absolute) *)
  if Dom.is_html n "img" || Dom.is_html n "iframe" || Dom.name n = "svg"
     || List.exists (Dom.is_html n) [ "canvas"; "video"; "embed"; "object"; "audio" ]
     || (Forms.kind n <> Forms.Not_control && not (Dom.is_html n "button")) then
    match atomic o n st ~cw with
    | Some (Box { w; h; nested = Some (_, b); _ }) when not st.border_box -> Some (w - 2 * b, h - 2 * b, None)
    | Some (Box { w; h; img; _ }) ->
      (* (its content box, the block's to frame: box-sizing: border-box
         and a size given, that size its border box, as with_insets
         takes it; its padding and border within it, CSS Sizing 3, 4.4) *)
      let bdr i = int_of_float (border st i) and pad i = max 0 (px st.padding.(i) ~of_:cw) in
      let w = if st.border_box && not (is_auto st.width) then max 0 (w - bdr 1 - bdr 3 - pad 1 - pad 3) else w
      and h = if st.border_box && not (is_auto st.height) then max 0 (h - bdr 0 - bdr 2 - pad 0 - pad 2) else h in
      Some (w, h, img)
    | _ -> None
  else None

(* an element's ::before's or ::after's box, its style where its node's is
   looked for (the cascade put it there) *)
let generated_node o (n : Dom.node) which ps text =
  let b = Dom.generated_box n which text in
  (match Hashtbl.find_opt o.styles.Style.table b.id with
   | Some s when s == ps -> ()
   | _ -> Hashtbl.replace o.styles.Style.table b.id ps);
  b

(* a list item's marker: its symbol or its number's text *)
let list_marker (n : Dom.node) (st : Style.t) =
  let ordinal () =
    let start = match n.parent with
      | Some p when Dom.is_html p "ol" -> Option.value (Option.bind (Dom.attr p "start") int_of_string_opt) ~default:1
      | _ -> 1 in
    let rec count (m : Dom.node option) k = match m with
      | Some s when Dom.is_html s "li" -> count s.prev (k + 1)
      | Some s -> count s.prev k
      | None -> k in
    match Option.bind (Dom.attr n "value") int_of_string_opt with
    | Some v -> v
    | None -> start + count n.prev 0 in
  let roman k =
    let table = [ 1000, "m"; 900, "cm"; 500, "d"; 400, "cd"; 100, "c"; 90, "xc"; 50, "l"; 40, "xl";
                  10, "x"; 9, "ix"; 5, "v"; 4, "iv"; 1, "i" ] in
    let b = Buffer.create 8 in
    let k = ref k in
    List.iter (fun (v, s) -> while !k >= v do Buffer.add_string b s; k := !k - v done) table;
    Buffer.contents b in
  match st.list_style with
  | "none" -> None
  | "disc" -> Some "\xe2\x80\xa2"
  | "circle" -> Some "\xe2\x97\xa6"
  | "square" -> Some "\xe2\x96\xaa"
  | "disclosure-open" -> Some "\xe2\x96\xbe"
  | "disclosure-closed" -> Some "\xe2\x96\xb8"
  | "decimal" | "decimal-leading-zero" -> Some (string_of_int (ordinal ()) ^ ".")
  | "lower-alpha" | "lower-latin" -> Some (String.make 1 (Char.chr (96 + max 1 (min 26 (ordinal ())))) ^ ".")
  | "upper-alpha" | "upper-latin" -> Some (String.make 1 (Char.chr (64 + max 1 (min 26 (ordinal ())))) ^ ".")
  | "lower-roman" -> Some (roman (ordinal ()) ^ ".")
  | "upper-roman" -> Some (String.uppercase_ascii (roman (ordinal ())) ^ ".")
  | _ -> Some "\xe2\x80\xa2"

(* the pieces of a container's content: its inline descendants flattened
   (a loop: Dom.walk), its block-level, floating and positioned ones as
   boxes to lay out *)
let rec pieces o container ~cw ~depth = timed "pieces" (fun () -> pieces_ o container ~cw ~depth)
and pieces_ o (container : Dom.node) ~cw ~depth =
  let out = ref [] in
  let links = ref [] and decs = ref [] and shifts = ref [ 0 ] in
  let pfonts = ref [ (match Style.get o.styles container with Some st -> Metrics.font st | None -> Metrics.font (Style.initial ())) ] in
  let add p = out := p :: !out in
  let dy () = List.hd !shifts in
  let pfont () = List.hd !pfonts in
  let top_link () = match !links with l :: _ -> l | [] -> None in
  let cur () = match !decs with d :: _ -> d | [] -> [] in
  let inside () = match cur () with [] -> no_decos | d -> { inside = d; ends = [] } in
  (* (an inline box with a background or a border: a deco; its margin a
     space outside it, its border and padding a space in it) *)
  let deco_of (st : Style.t) ddy =
    if visible_color st.background || border st 0 > 0. || border st 1 > 0. || border st 2 > 0. || border st 3 > 0.
    then { did = Atomic.fetch_and_add next_deco 1; dst = st; ddy; dfont = Metrics.font st } :: cur ()
    else cur () in
  let edge (st : Style.t) i ~outer ds =
    let m = px st.margin.(i) ~of_:cw and bp = int_of_float (border st i) + px st.padding.(i) ~of_:cw in
    (* (the margin outside the box: before it on the left, after it on the right) *)
    if i = 3 && m > 0 then add (P_space (m, st, outer));
    if bp > 0 then add (P_space (bp, st, ds));
    if i = 1 && m > 0 then add (P_space (m, st, outer)) in
  let flows_inline (n : Dom.node) (st : Style.t) =
    not (st.display = None_ || st.clipped || positioned st || st.float_ <> "none"
         || Dom.is_html n "br" || (block_level st.display && depth < max_depth)
         || is_atomic n || (inline_box st.display && depth < max_depth) || st.display = Table_column) in
  (* an element's ::before or ::after (CSS Pseudo-Elements 4: a box of
     its own display type, as if its first or last child): an inline one
     as text in the line; a block, a float, a positioned or an atomic
     inline one as that box (Dom.generated_box), laid out as any *)
  let generated (n : Dom.node) which =
    match Style.pseudo o.styles n which with
    | Some (ps, text) ->
      let boxed = positioned ps || ps.float_ <> "none"
                  || ((block_level ps.display || inline_box ps.display) && depth < max_depth) in
      if not boxed then begin
        (* (an inline box as an inline element's: its background, borders,
           padding and margins; CSS 2.1 12.1, Backgrounds 3) *)
        let outer = cur () in
        let ds = deco_of ps (dy ()) in
        edge ps 3 ~outer ds;
        add (P_text (text, ps, top_link (), ds, dy (), Some n, None));
        edge ps 1 ~outer ds
      end
      else begin
        let b = generated_node o n which ps text in
        if positioned ps then add (P_abs (b, ps))
        else if ps.float_ <> "none" then add (P_float (b, ps))
        else if block_level ps.display then add (P_block (b, ps))
        else add (P_atom { kind = Ibox { node = b; bw = 0; bh = 0; ml = 0; mr = 0; bl = -1 }; st = ps; font = Metrics.font ps;
                           link = top_link (); deco = inside (); dy = dy (); pfont = pfont (); owner = Some n; src = None })
      end
    | None -> () in
  let enter (n : Dom.node) =
    if n == container then begin
      (* (an inside marker: the first thing in its first line, before its
         ::before, the symbol and a space; CSS Lists 3) *)
      (match Style.get o.styles n with
       | Some st when st.display = List_item && st.list_inside ->
         Option.iter (fun mk -> add (P_text (mk ^ " ", st, top_link (), [], dy (), Some n, None))) (list_marker n st)
       | _ -> ());
      generated n "before"; true
    end
    else match n.kind with
      | Text { data } ->
        (match Option.bind n.parent (fun p -> Style.get o.styles p) with
         | Some st when st.display <> None_ && not (Style.in_closed_details n) ->
           add (P_text (data, st, top_link (), cur (), dy (), n.parent, Some n))
         | _ -> ());
        false
      | Element _ ->
        (match Style.get o.styles n with
         | None -> false
         | Some st ->
           if st.display = None_ || st.clipped || st.display = Table_column then false
           else if positioned st then (add (P_abs (n, st)); false)
           else if st.float_ <> "none" then (add (P_float (n, st)); false)
           else if Dom.is_html n "br" then (add (P_atom { kind = Break; st; font = Metrics.font st; link = None; deco = no_decos; dy = 0; pfont = Metrics.font st; owner = None; src = None }); false)
           else if block_level st.display && depth < max_depth then (add (P_block (n, st)); false)
           (* a button: its content laid out as any (an inline-block's;
              HTML's rendering), not a control's label *)
           else if Dom.is_html n "button" && inline_box st.display && depth < max_depth then begin
             add (P_atom { kind = Ibox { node = n; bw = 0; bh = 0; ml = 0; mr = 0; bl = -1 }; st; font = Metrics.font st;
                           link = top_link (); deco = inside (); dy = dy (); pfont = pfont (); owner = Some n; src = None });
             false
           end
           else if is_atomic n then begin
             (match atomic o n st ~cw with
              | Some kind -> add (P_atom { kind = with_insets st ~cw kind; st; font = Metrics.font st; link = top_link (); deco = inside (); dy = dy ();
                                           pfont = pfont (); owner = Some n; src = None })
              | None -> ());
             false
           end else if inline_box st.display && depth < max_depth then begin
             add (P_atom { kind = Ibox { node = n; bw = 0; bh = 0; ml = 0; mr = 0; bl = -1 }; st; font = Metrics.font st;
                           link = top_link (); deco = inside (); dy = dy (); pfont = pfont (); owner = Some n; src = None });
             false
           end else begin
             let href = if Dom.is_html n "a" then Dom.attr n "href" else None in
             links := (match href with Some h -> Some (h, n) | None -> top_link ()) :: !links;
             (* (CSS 2.1 10.8.1: its baseline moved from its parent's; one
                aligned with the line box's top or bottom: as baseline) *)
             let f = Metrics.font st and pf = pfont () in
             shifts := (dy () + (match st.vertical_align with
                 | "super" -> - int_of_float (st.font_size *. 0.45)
                 | "sub" -> int_of_float (st.font_size *. 0.25)
                 | "length" -> - px st.va_len ~of_:(Metrics.line_height st)
                 | "text-top" -> f.ascent - pf.ascent
                 | "text-bottom" -> pf.descent - f.descent
                 | "middle" -> (f.ascent - f.descent) / 2 - pf.size / 4
                 | _ -> 0)) :: !shifts;
             pfonts := f :: !pfonts;
             (* (display: contents: no box, nothing of its own painted) *)
             let outer = cur () in
             let ds = if st.display <> Contents then deco_of st (dy ()) else outer in
             decs := ds :: !decs;
             if st.display <> Contents then edge st 3 ~outer ds;
             generated n "before";
             true
           end)
      | _ -> false in
  let leave (n : Dom.node) =
    if n == container then generated n "after"
    else
      match n.kind, Style.get o.styles n with
      | Element _, Some st when flows_inline n st ->
        generated n "after";
        let ds = cur () in
        links := (match !links with _ :: r -> r | [] -> []);
        decs := (match !decs with _ :: r -> r | [] -> []);
        shifts := (match !shifts with _ :: (_ :: _ as r) -> r | l -> l);
        pfonts := (match !pfonts with _ :: (_ :: _ as r) -> r | l -> l);
        if st.display <> Contents then edge st 1 ~outer:(cur ()) ds
      | _ -> () in
  Nodes.flat_walk ~enter ~leave container;
  List.rev !out

let is_ws c = c = ' ' || c = '\t' || c = '\n' || c = '\r' || c = '\012'

(* text pieces to words and spaces, white-space applied *)
let atoms_of pieces =
  let out = ref [] in
  let prev_space = ref true in
  let add a = out := a :: !out in
  List.iter (function
      | P_atom a -> add a; prev_space := (a.kind = Break)
      | P_space (w, st, ds) -> add { kind = Box { ins = gap_ins; w; h = 0; label = ""; frame = false; img = None; ctl = None; nested = None }; st; font = Metrics.font st; link = None;
                                     deco = (match ds with [] -> no_decos | _ -> { inside = ds; ends = [] }); dy = 0; pfont = Metrics.font st; owner = None; src = None }
      | P_float (n, st) -> add { kind = Float n; st; font = Metrics.font st; link = None; deco = no_decos; dy = 0; pfont = Metrics.font st; owner = None; src = None }
      | P_abs (n, st) -> add { kind = Abs n; st; font = Metrics.font st; link = None; deco = no_decos; dy = 0; pfont = Metrics.font st; owner = None; src = None }
      | P_block _ -> ()
      | P_text (data, st, link, ds, dy, owner, tnode) ->
        let font = Metrics.font st in
        let deco = match ds with [] -> no_decos | _ -> { inside = ds; ends = [] } in
        (* (an atom's bytes in its text node's data: where a caret goes) *)
        let mk ?(at = (0, 0)) kind =
          let src = Option.map (fun t -> (t, fst at, snd at)) tnode in
          { kind; st; font; link; deco; dy; pfont = font; owner; src } in
        (match st.white_space with
         | Pre | Pre_wrap ->
           let lines = String.split_on_char '\n' data in
           let base = ref 0 in
           List.iteri (fun i line ->
               if i > 0 then add (mk ~at:(!base - 1, !base) Break);
               let b = Buffer.create 16 and bstart = ref 0 in
               let flush k = if Buffer.length b > 0 then (add (mk ~at:(!base + !bstart, !base + k) (Word (Buffer.contents b))); Buffer.clear b) in
               String.iteri (fun k c ->
                   if Buffer.length b = 0 then bstart := k;
                   if c = '\t' then Buffer.add_string b "        "
                   (* (pre-wrap's spaces: kept, each a place the line
                      may break; at a line's end they hang) *)
                   else if c = ' ' && st.white_space = Pre_wrap then (flush k; add (mk ~at:(!base + k, !base + k + 1) Space))
                   else Buffer.add_char b c) line;
               flush (String.length line);
               base := !base + String.length line + 1) lines;
           prev_space := false
         | Normal | Nowrap | Pre_line ->
           let n = String.length data in
           let i = ref 0 in
           while !i < n do
             if is_ws data.[!i] then begin
               if st.white_space = Pre_line && data.[!i] = '\n' then (add (mk ~at:(!i, !i + 1) Break); prev_space := true)
               else if not !prev_space then (add (mk ~at:(!i, !i + 1) Space); prev_space := true);
               incr i
             end else begin
               let j = ref !i in
               while !j < n && not (is_ws data.[!j]) do incr j done;
               add (mk ~at:(!i, !j) (Word (transform st (String.sub data !i (!j - !i)))));
               prev_space := false;
               i := !j
             end
           done)) pieces;
  (* (each deco's last atom, from the end: not a space, nor a break or a
     box out of the flow) *)
  if List.exists in_deco !out then begin
    let ended = Hashtbl.create 8 in
    let rec back acc = function
      | [] -> acc
      | a :: r ->
        let a = match a.kind, a.deco.inside with
          | (Space | Break | Float _ | Abs _), _ | _, [] -> a
          | _, ins ->
            let e = List.filter (fun d -> not (Hashtbl.mem ended d.did)) ins in
            if e = [] then a
            else (List.iter (fun d -> Hashtbl.replace ended d.did ()) e; { a with deco = { a.deco with ends = e } }) in
        back (a :: acc) r in
    back [] !out
  end else
  List.rev !out

let atom_width a =
  match a.kind with
  | Word w -> Fonts.width a.font w
  | Space -> Fonts.width a.font " "
  | Break | Float _ | Abs _ -> 0
  | Box { w; _ } -> w
  | Ibox { bw; ml; mr; _ } -> ml + bw + mr

(* CSS Text 3 5.2, 5.5: a word too long for its line may be broken
   (overflow-wrap: break-word, anywhere; word-break: break-all,
   break-word); otherwise it overflows *)
let may_cut (st : Style.t) = st.overflow_wrap <> Ow_normal || st.word_break = Wb_break_all || st.word_break = Wb_break_word

(* (those breaks count for min-content too: not break-word's) *)
let cuts_min (st : Style.t) = st.overflow_wrap = Ow_anywhere || st.word_break = Wb_break_all || st.word_break = Wb_break_word

(* a word's longest prefix that fits in avail, and the rest (force: its
   first character if none fits) *)
let cut_word a avail ~force =
  match a.kind with
  | Word w when atom_width a > avail ->
    let pw = Fonts.prefix_widths a.font w in
    let pre = match List.rev (List.filter (fun (p, wd) -> wd <= avail && String.length p < String.length w) pw) with
      | (p, _) :: _ -> Some p
      | [] -> if force && List.length pw > 1 then Some (fst (List.hd pw)) else None in
    Option.map (fun p -> ({ a with kind = Word p; deco = (if a.deco.ends = [] then a.deco else { a.deco with ends = [] }) },
                          { a with kind = Word (String.sub w (String.length p) (String.length w - String.length p)) })) pre
  | _ -> None

(* a word's widest character: its min-content where it may break anywhere *)
let widest_char a =
  match a.kind with
  | Word w -> fst (List.fold_left (fun (m, prev) (_, wd) -> (max m (wd - prev), wd)) (0, 0) (Fonts.prefix_widths a.font w))
  | _ -> atom_width a

(* two margins collapsed *)
let collapse a b =
  if a >= 0 && b >= 0 then max a b else if a < 0 && b < 0 then min a b else a + b

(* the horizontal frame: (margins), borders, padding, in px *)
let hframe (st : Style.t) ~cw ~margins =
  (if margins then px st.margin.(3) ~of_:cw + px st.margin.(1) ~of_:cw else 0)
  + int_of_float (border st 1 +. border st 3) + px st.padding.(1) ~of_:cw + px st.padding.(3) ~of_:cw

(* aspect-ratio: an auto width's border box from a definite height *)
let ratio_width (st : Style.t) ~cw =
  match st.width, st.height with
  | Auto, Len (hp, 0.) when st.aspect > 0. ->
    if st.border_box then Some (int_of_float (hp *. st.aspect))
    else Some (int_of_float (Float.max 0. hp *. st.aspect) + hframe st ~cw ~margins:false)
  | _ -> None

(* a border box's width within min-width and max-width (CSS 2.1 10.4; min
   wins) *)
let clamp_width (st : Style.t) ~cw bw =
  let to_border l = let v = px l ~of_:cw in if st.border_box then v else v + hframe st ~cw ~margins:false in
  let bw = match st.max_width with Auto -> bw | l -> min bw (to_border l) in
  let bw = match st.min_width with Auto -> bw | l -> max bw (to_border l) in
  (* (never narrower than its padding and borders: a border-box width
     less than them makes the content's 0, CSS Sizing 3; an absolute box
     placed by its right inset as 30 px wide and drawn 60, its padding,
     bsk.edu's slider arrow, a page scrolling sideways) *)
  if st.border_box then max bw (hframe st ~cw ~margins:false) else bw



let establishes_bfc (st : Style.t) =
  st.overflow_bfc || st.float_ <> "none" || positioned st
  || (match st.display with Inline_block | Inline_flex | Inline_grid | Flex | Grid | Table | Table_cell
                          | Table_caption -> true | _ -> false)

(* a flex or grid item (its parent, through display: contents, a flex or
   grid container): a new formatting context for its contents too (CSS
   Flexbox 1 4, CSS Grid 1 6: "establishes an independent formatting
   context"), its height holding its floats *)
let rec container_display styles (n : Dom.node) =
  match n.parent with
  | Some p -> (match Style.get styles p with
      | Some ps when ps.Style.display = Contents -> container_display styles p
      | Some ps -> Some ps.display
      | None -> None)
  | None -> None
let is_item styles n =
  match container_display styles n with
  | Some (Flex | Inline_flex | Grid | Inline_grid) -> true
  | _ -> false

let ctx_of o (st : Style.t) = { vw = float o.vw; vh = float o.vh; root_fs = 16.; fs = st.font_size;
                                 parent_fs = st.font_size }

(* the last layout's work (the trace's): blocks laid out for real, dry
   (measuring), measurements not in the cache *)
let stats_real = ref 0 and stats_dry = ref 0 and stats_measures = ref 0
(* incremental layout: boxes whose subtree is clean replayed from the last
   layout (ARIADNE_NO_REPLAY: never); ARIADNE_LAYOUT_CHECK: each layout
   made whole too and compared, a difference told by [on_check_fail] *)
let stats_replayed = ref 0
let stats_dry_replayed = ref 0   (* measurements' boxes given their last size *)
(* (why not: not self-contained, its subtree changed, not laid out before, laid out otherwise) *)
let why_not = Array.make 4 0
let replaying = Sys.getenv_opt "ARIADNE_NO_REPLAY" = None
let checking = Sys.getenv_opt "ARIADNE_LAYOUT_CHECK" <> None
(* (the boxes' records kept from layout to layout: prepare_cache;
   ARIADNE_KEEP_BOXES=0, the last layout's alone, for a comparison) *)
let keep_boxes = Sys.getenv_opt "ARIADNE_KEEP_BOXES" <> Some "0"
let on_check_fail : (string -> unit) ref = ref prerr_endline
(* ARIADNE_BOUND (a measurement, mynos-x90v): what layout boundaries could
   save at most. Each dirty box laid out timed (inclusive, and its dirty
   boxes' within), its result compared with its last; a node dirty of its
   own needs its box and those above it laid out, up to the first whose
   result is the same: the other dirty boxes' own time is the ceiling *)
let bound_on = Sys.getenv_opt "ARIADNE_BOUND" <> None
let bound_clock : (unit -> float) ref = ref Sys.time
let bound_nolbl = Sys.getenv_opt "ARIADNE_BOUND" = Some "nolbl"   (* the last baseline not compared *)
let bound_was : (int, recorded) Hashtbl.t = Hashtbl.create 64
let bound_own : (int, unit) Hashtbl.t = Hashtbl.create 64
let bound_boxes : (int, float * float * bool) Hashtbl.t = Hashtbl.create 64
let bound_stack : float ref list ref = ref []
let bound_layouts = ref 0 and bound_total = ref 0. and bound_saved = ref 0. and bound_boxes_n = ref 0
and bound_skippable = ref 0 and bound_chains = ref 0 and bound_rooted = ref 0 and bound_first = ref 0.
let bound_take () =
  let s = Printf.sprintf "%d incremental layouts %.0f ms (first box %.0f ms): dirty boxes %d, of them result the same above a change %d; ceiling %.0f ms; chains %d, to the root %d"
      !bound_layouts (!bound_total *. 1000.) (!bound_first *. 1000.) !bound_boxes_n !bound_skippable (!bound_saved *. 1000.) !bound_chains !bound_rooted in
  bound_layouts := 0; bound_total := 0.; bound_saved := 0.; bound_boxes_n := 0; bound_skippable := 0;
  bound_chains := 0; bound_rooted := 0; bound_first := 0.;
  s

let take_stats () =
  let r = (!stats_real, !stats_dry, !stats_measures) in
  stats_real := 0; stats_dry := 0; stats_measures := 0; r

(* (ARIADNE_DEBUG) a slow layout's elements: laid out how often (for
   real and dry), and the time in their measurements (nested ones
   counted in each) *)
let profiling = Sys.getenv_opt "ARIADNE_DEBUG" <> None
let prof_calls : (string, int ref) Hashtbl.t = Hashtbl.create 64
let prof_time : (string, float ref) Hashtbl.t = Hashtbl.create 64
let prof_key (n : Dom.node) =
  let cls = match Dom.attr n "class" with
    | Some c -> (match String.split_on_char ' ' (String.trim c) with c :: _ when c <> "" -> "." ^ c | _ -> "")
    | None -> "" in
  Dom.name n ^ cls
let prof_count n =
  if Domain.is_main_domain () then
  let k = prof_key n in
  match Hashtbl.find_opt prof_calls k with Some r -> incr r | None -> Hashtbl.replace prof_calls k (ref 1)
let prof_add n dt =
  if Domain.is_main_domain () then
  let k = prof_key n in
  match Hashtbl.find_opt prof_time k with Some r -> r := !r +. dt | None -> Hashtbl.replace prof_time k (ref dt)
let take_profile () =
  let top tbl get fmt =
    Hashtbl.fold (fun k v acc -> (k, get v) :: acc) tbl []
    |> List.sort (fun (_, a) (_, b) -> compare b a)
    |> List.filteri (fun i _ -> i < 10)
    |> List.map (fun (k, v) -> Printf.sprintf fmt k v) |> String.concat ", " in
  let parts = Hashtbl.fold (fun k (c, t) acc -> Printf.sprintf "%s %d (%.0f ms)" k !c (!t *. 1000.) :: acc) prof_acc [] in
  let r = Printf.sprintf "laid out most: %s; measuring: %s; parts: %s"
      (top prof_calls (fun r -> float !r) "%s %.0f") (top prof_time (fun r -> !r *. 1000.) "%s %.0f ms")
      (String.concat ", " parts) in
  Hashtbl.reset prof_calls; Hashtbl.reset prof_time; Hashtbl.reset prof_acc; r

(* a flex or grid item: an element, or a run of text *)
type fitem = Item of Dom.node * Style.t | Txt of string * Style.t

(* a flex item in the flex layout algorithm (sizes of its border box, in
   the main and cross axes; margins: None, auto) *)
type flexed = {
  fit : fitem;
  mms : float option; mme : float option; mcs : float option; mce : float option;
  mmain : float; mcross : float;          (* its margins, auto ones 0 *)
  frame_m : float;                        (* its borders and padding, main axis *)
  base : float; minm : float; maxm : float; hyp : float;
  grow : float; shrink : float;
  falign : string;                        (* its align-self, resolved *)
  cross_w : float;                        (* a column's item: its width, as measured *)
  cclamp : float -> float;                (* a cross size (border box) within its min and max *)
  mutable target : float; mutable frozen : bool;
  mutable hcross : float; mutable cross : float; mutable stretched : bool;
  mutable pmain : float; mutable pcross : float;
}

(* ---- CSS Grid Layout: track sizing functions and track lists (§7.2) ---- *)

(* a track's breadth: a length (px, %), fr, min-content, max-content, auto,
   fit-content(length) *)
type gbreadth = G_len of float * float | G_fr of float | G_min | G_max | G_auto | G_fit of float * float
type gtrack = { gmin : gbreadth; gmax : gbreadth }
(* tracks, and the names of the lines around them (one more than tracks) *)
type gseg = { gtracks : gtrack list; gnames : string list list }
(* a track list: before an auto repetition, the repetition (auto-fit?), after *)
type glist = { gpre : gseg; grep : (bool * gseg) option; gpost : gseg }

let gseg_empty = { gtracks = []; gnames = [ [] ] }
let gseg_cat a b =
  let rec split_last = function [ x ] -> ([], x) | x :: r -> let l, y = split_last r in (x :: l, y) | [] -> ([], []) in
  let init, last = split_last a.gnames in
  match b.gnames with
  | first :: rest -> { gtracks = a.gtracks @ b.gtracks; gnames = init @ [ last @ first ] @ rest }
  | [] -> a
let rec gseg_times s k = if k <= 0 then gseg_empty else gseg_cat s (gseg_times s (k - 1))

let grid_breadth ctx (v : Css.cv) =
  match v with
  | Css.Tok (Css.Dimension (f, u)) when String.lowercase_ascii u = "fr" -> if f >= 0. then Some (G_fr f) else None
  | Css.Tok (Css.Ident i) ->
    (match String.lowercase_ascii i with
     | "auto" -> Some G_auto | "min-content" -> Some G_min | "max-content" -> Some G_max | _ -> None)
  | v -> (match Style.length ctx [ v ] with Some (Len (p, pct)) when p >= 0. && pct >= 0. -> Some (G_len (p, pct)) | _ -> None)

let grid_track ctx (v : Css.cv) =
  let one a = match List.filter (fun t -> t <> Css.Tok Css.Whitespace) a with [ t ] -> grid_breadth ctx t | _ -> None in
  match v with
  | Css.Func (f, args) when String.lowercase_ascii f = "minmax" ->
    (match Style.split_commas args with
     | [ a; b ] ->
       (match one a, one b with
        | Some (G_fr _), _ | None, _ | _, None -> None
        | Some lo, Some hi -> Some { gmin = lo; gmax = hi })
     | _ -> None)
  | Css.Func (f, args) when String.lowercase_ascii f = "fit-content" ->
    (match Style.length ctx (Css.trim args) with
     | Some (Len (p, pct)) -> Some { gmin = G_auto; gmax = G_fit (p, pct) }
     | _ -> None)
  | v ->
    (match grid_breadth ctx v with
     | Some (G_fr f) -> Some { gmin = G_auto; gmax = G_fr f }
     | Some b -> Some { gmin = b; gmax = b }
     | None -> None)

(* grid-template-rows/columns, grid-auto-rows/columns: names in brackets,
   tracks, repeat(n | auto-fill | auto-fit, ...) *)
let grid_track_list ctx (vs : Css.cv list) =
  let names inner = List.filter_map (function Css.Tok (Css.Ident i) -> Some i | _ -> None) inner in
  let rec seg acc = function
    | [] -> acc
    | Css.Tok Css.Whitespace :: r -> seg acc r
    | Css.Block ('[', inner) :: r -> seg (gseg_cat acc { gtracks = []; gnames = [ names inner ] }) r
    | Css.Func (f, args) :: r when String.lowercase_ascii f = "repeat" ->
      (match Style.split_commas args with
       | count :: rest ->
         let inner = seg gseg_empty (List.concat (List.mapi (fun i x -> if i > 0 then Css.Tok Css.Comma :: x else x) rest)) in
         (match List.filter (fun t -> t <> Css.Tok Css.Whitespace) count with
          | [ Css.Tok (Css.Number (k, _)) ] when k >= 1. -> seg (gseg_cat acc (gseg_times inner (min 10000 (int_of_float k)))) r
          | _ -> seg acc r)
       | [] -> seg acc r)
    | v :: r ->
      (match grid_track ctx v with
       | Some t -> seg (gseg_cat acc { gtracks = [ t ]; gnames = [ []; [] ] }) r
       | None -> seg acc r) in
  (* an auto repetition splits the list: before it, it, after it *)
  let rec find_auto before = function
    | [] -> None
    | (Css.Func (f, args) as x) :: r when String.lowercase_ascii f = "repeat" ->
      (match Style.split_commas args with
       | count :: rest ->
         (match List.filter (fun t -> t <> Css.Tok Css.Whitespace) count with
          | [ Css.Tok (Css.Ident k) ] when List.mem (String.lowercase_ascii k) [ "auto-fill"; "auto-fit" ] ->
            let inner = List.concat (List.mapi (fun i x -> if i > 0 then Css.Tok Css.Comma :: x else x) rest) in
            Some (List.rev before, String.lowercase_ascii k = "auto-fit", inner, r)
          | _ -> find_auto (x :: before) r)
       | [] -> find_auto (x :: before) r)
    | x :: r -> find_auto (x :: before) r in
  match vs with
  | [ Css.Tok (Css.Ident i) ] when List.mem (String.lowercase_ascii i) [ "none"; "subgrid"; "masonry" ] ->
    { gpre = gseg_empty; grep = None; gpost = gseg_empty }
  | _ ->
    match find_auto [] vs with
    | Some (before, fit, inner, after) ->
      { gpre = seg gseg_empty before; grep = Some (fit, seg gseg_empty inner); gpost = seg gseg_empty after }
    | None -> { gpre = seg gseg_empty vs; grep = None; gpost = gseg_empty }

(* a grid line's value: auto, <integer> <name>?, span <integer>? <name>?, <name> *)
type gline = L_auto | L_int of int * string option | L_span of int * string option | L_name of string
let grid_line (v : Css.cv list) =
  let toks = List.filter (fun t -> t <> Css.Tok Css.Whitespace) v in
  let ints = List.filter_map (function Css.Tok (Css.Number (k, _)) -> Some (int_of_float k) | _ -> None) toks in
  let ids = List.filter_map (function Css.Tok (Css.Ident i) -> Some i | _ -> None) toks in
  let span = List.exists (fun i -> String.lowercase_ascii i = "span") ids in
  let names = List.filter (fun i -> not (List.mem (String.lowercase_ascii i) [ "span"; "auto" ])) ids in
  let name = match names with n :: _ -> Some n | [] -> None in
  match toks with
  | [] -> L_auto
  | [ Css.Tok (Css.Ident i) ] when String.lowercase_ascii i = "auto" -> L_auto
  | _ when span ->
    (match ints with
     | k :: _ when k <= 0 -> L_auto
     | k :: _ -> L_span (k, name)
     | [] -> L_span (1, name))
  | _ ->
    (match ints, name with
     | 0 :: _, _ -> L_auto
     | k :: _, n -> L_int (k, n)
     | [], Some n -> L_name n
     | [], None -> L_auto)

(* ---- measuring ahead, in the worker domains (Par) ---- *)

(* a measure, an element's intrinsic widths: this layout's, or (a worker's
   copy) its caller's *)
let rec find_measure o k = match measure_find o.measures k with
  | Some _ as r -> r
  | None -> (match o.caller with Some b -> find_measure b k | None -> None)
let rec find_intrinsic o k = match Hashtbl.find_opt o.intrinsics k with
  | Some _ as r -> r
  | None -> (match o.caller with Some b -> find_intrinsic b k | None -> None)

(* a worker's copy: measuring only (dry: nothing emitted, no positioned
   box registered), its caches its own, its caller's read *)
let fork_out o =
  { o with caller = Some o; measures = Hashtbl.create 64; intrinsics = Hashtbl.create 16; dry = o.dry + 1;
           items_ = Buf.create (); links_ = Buf.create (); hits_ = Buf.create ();
           frags_ = Buf.create (); zkeys_ = Buf.create (); zctx = []; oprefix = []; oseq = 0; absn = 0; nsticky = 0; okeys_ = Buf.create (); item_keys = Hashtbl.create 16; recorded_ = Hashtbl.create 1; sealed_i = []; sealed_h = []; sealed_f = [] }

(* what a copy found, its caller's: its measures, the pictures it waits for *)
let join_out o c =
  Hashtbl.iter (fun id l -> List.iter (fun ((w, h), v) -> measure_set o.measures (id, w, h) v) (List.rev l)) c.measures;
  Hashtbl.iter (Hashtbl.replace o.intrinsics) c.intrinsics;
  List.iter (fun u -> if not (List.mem u o.unsized_) then o.unsized_ <- u :: o.unsized_) (List.rev c.unsized_)

(* an element with [k] elements in its subtree at least (counted to k) *)
let at_least k (n : Dom.node) =
  let c = ref 0 in
  (try Dom.iter (fun d -> match d.kind with
       | Dom.Element _ -> incr c; if !c >= k then raise Exit
       | _ -> ()) n
   with Exit -> ());
  !c >= k

(* a flex or grid container's children, its ::before's box first, its
   ::after's last (CSS Pseudo-Elements 4: as if its children; CSS Flexbox
   4: items as any) *)
let box_children o (n : Dom.node) =
  let generated which = match Style.pseudo o.styles n which with
    | Some (ps, text) -> [ generated_node o n which ps text ]
    | None -> [] in
  match generated "before", generated "after" with
  | [], [] -> Nodes.flat_children n
  | b, a -> b @ Nodes.flat_children n @ a

(* measurements a container is about to make, made before in the worker
   domains: in a few copies, each a share of them, their caches the
   caller's after. A measurement is a function of its element, width and
   containing block's height (what the caches are kept by): the layout
   that follows finds them made, as it would have made them. A failure is
   left to that layout, which meets it again *)
let ahead o (jobs : (out -> unit) list) =
  let n = List.length jobs and w = Par.workers () in
  if w > 0 && n >= 2 then begin
    let k = min n (2 * (w + 1)) in
    let shares = Array.make k [] in
    List.iteri (fun i j -> shares.(i mod k) <- j :: shares.(i mod k)) jobs;
    let copies = Par.run (Array.map (fun js () ->
        let c = fork_out o in
        List.iter (fun j -> try j c with _ -> ()) (List.rev js); c) shares) in
    Array.iter (join_out o) copies
  end

(* ---- the layout itself ---- *)

(* a box's border-box size, laid out dry [bw] wide (forced); [natural]:
   its content's, its own heights not applied (kept apart) *)
let rec measure_forced ?(natural = false) ?(fresh = false) o (node : Dom.node) (st : Style.t) ~bw =
  let st = if natural then { st with height = Auto; min_height = Auto; max_height = Auto } else st in
  let mkey = (node.id, (if natural then - bw - 1 else bw), Option.value o.cbh ~default:(-1)) in
  match if fresh then None else find_measure o mkey with
  | Some (w, h, _, _, _) -> (w, h)
  | None ->
    incr stats_measures;
    o.dry <- o.dry + 1;
    (* (its line boxes not the box's being laid out where it is measured) *)
    let fb0 = o.firstbl and lb0 = o.lastbl in
    let t0 = if profiling then Sys.time () else 0. in
    let r = block o ~force_w:bw ~bfc:{ floats = [] } node st ~x:0 ~y:0 ~cw:bw ~depth:0 in
    if profiling then prof_add node (Sys.time () -. t0);
    o.dry <- o.dry - 1;
    o.firstbl <- fb0; o.lastbl <- lb0;
    let from_top b = if b < 0 then -1 else b - r.mt in
    measure_set o.measures mkey (r.w, r.h, from_top r.fbl, from_top r.lbl, o.item_bl);
    (r.w, r.h)

(* a box's first and last line boxes' baselines from its border box's
   top, as measured (-1: none); [items]: its flex and grid items' too (an
   inline flex's, grid's, table's: measured again for them if it was not;
   looked for only there, they cost measures of their own) *)
and measured_baselines ?(items = false) o (node : Dom.node) (st : Style.t) ~bw =
  let key = (node.id, bw, Option.value o.cbh ~default:(-1)) in
  let fresh = items && (match find_measure o key with Some (_, _, _, _, with_items) -> not with_items | None -> false) in
  let item_bl = o.item_bl in
  if items then o.item_bl <- true;
  Fun.protect ~finally:(fun () -> o.item_bl <- item_bl) (fun () ->
      ignore (measure_forced ~fresh o node st ~bw);
      match find_measure o key with Some (_, _, f, l, _) -> (f, l) | None -> (-1, -1))

(* a cell of a table whose table-layout is fixed: its width is its own,
   whatever it holds (CSS 2.1 17.5.2.1); in another table its content is
   its least width (17.5.2.2), table_columns' to widen to the one given *)
and in_fixed_table o (n : Dom.node) =
  let rec up (x : Dom.node) = match Nodes.flat_parent x with
    | None -> false
    | Some p -> (match Style.get o.styles p with
        | Some pst when pst.display = Table -> fixed_table pst
        | _ -> up p) in
  up n

(* a table whose columns are fixed (CSS 2.1 17.5.2.1): table-layout
   fixed and a width given (an auto one: the automatic layout, as in
   Chrome and Firefox) *)
and fixed_table (st : Style.t) =
  st.width <> Auto
  && (match List.assoc_opt "table-layout" st.extra with
      | Some v -> String.trim (Css.to_string v) = "fixed" | None -> false)

(* a fixed table's columns' widths (CSS 2.1 17.5.2.1): those its first
   row's cells give (a spanning cell's shared evenly), the others an even
   share of what is left of [avail] (none: 0); what the cells hold counts
   for nothing (Gmail's Compose: its formatting bar's 600 px widened the
   418 px window's table, its bin pushed past the window's edge) *)
and fixed_columns (cells, _, ncols, _) ~avail =
  let n = max 1 ncols in
  let ws = Array.make n (-1) in
  let first = List.fold_left (fun m (_, _, r, _, _, _) -> min m r) max_int cells in
  List.iter (fun (_, (cst : Style.t), r, col, cs, _) ->
      if r = first then begin
        let given = match cst.width, avail with
          | Len (p, 0.), _ -> Some (int_of_float p + (if cst.border_box then 0 else hframe cst ~cw:0 ~margins:false))
          | Len (0., pct), Some a -> Some (int_of_float (pct *. float a /. 100.))
          | _ -> None in
        match given with
        | Some g ->
          let span = List.filter (fun k -> k < n) (List.init cs (fun k -> col + k)) in
          let k = max 1 (List.length span) in
          List.iter (fun j -> if ws.(j) < 0 then ws.(j) <- max 0 g / k) span
        | None -> ()
      end) cells;
  let set = Array.fold_left (fun s w -> if w >= 0 then s + w else s) 0 ws in
  let unset = Array.fold_left (fun c w -> if w < 0 then c + 1 else c) 0 ws in
  let a = Option.value avail ~default:0 in
  if unset > 0 then begin
    let each = max 0 (a - set) / unset in
    Array.iteri (fun i w -> if w < 0 then ws.(i) <- each) ws
  end else if a > set && set > 0 then begin
    (* (wider than its columns: the rest to them, as wide as they are) *)
    let extra = a - set in
    Array.iteri (fun i w -> ws.(i) <- w + extra * w / set) ws
  end;
  ws

(* min-content and max-content widths of the border box *)
and intrinsic o n st = timed "intrinsic" (fun () -> intrinsic_ o n st)
and intrinsic_ o (n : Dom.node) (st : Style.t) =
  match find_intrinsic o n.id with
  | Some r -> r
  | None ->
    let frame = hframe st ~cw:0 ~margins:false in
    let r =
      match replaced o n st ~cw:0, st.width with
      | Some (w, _, _), _ -> (w + frame, w + frame)
      | None, Len (p, 0.) when st.display <> Table_cell || in_fixed_table o n ->
        let w = int_of_float p in
        let w = if st.border_box then w else w + frame in
        (w, w)
      | None, _ ->
        let mn, mx =
          match st.display with
          | Flex | Inline_flex ->
            let sizes = List.map (item_intrinsic o) (flex_items o n) in
            let gap = px st.column_gap ~of_:0 in
            if st.flex_direction = "column" || st.flex_direction = "column-reverse" then
              (List.fold_left (fun m (a, _) -> max m a) 0 sizes, List.fold_left (fun m (_, b) -> max m b) 0 sizes)
            else
              let total_gap = gap * max 0 (List.length sizes - 1) in
              ((if st.flex_wrap then List.fold_left (fun m (a, _) -> max m a) 0 sizes
                else List.fold_left (fun s (a, _) -> s + a) 0 sizes + total_gap),
               List.fold_left (fun s (_, b) -> s + b) 0 sizes + total_gap)
          | Grid | Inline_grid -> grid_intrinsic o n st
          | Table ->
            let t = table_grid o n in
            let mins, maxs, _ =
              if fixed_table st then (let ws = fixed_columns t ~avail:None in (ws, ws, [||]))
              else table_columns o t ~avail:None in
            let sp = table_spacing st * (Array.length mins + 1) in
            (Array.fold_left ( + ) 0 mins + sp, Array.fold_left ( + ) 0 maxs + sp)
          | _ ->
            let ps = pieces o n ~cw:0 ~depth:0 in
            let blocks = List.filter_map (function
                | P_block (c, cst) | P_float (c, cst) ->
                  let a, b = intrinsic o c cst in
                  let m = hframe cst ~cw:0 ~margins:true - hframe cst ~cw:0 ~margins:false in
                  Some (a + m, b + m)
                | _ -> None) ps in
            (* floats side by side (CSS 2.1 10.3.5's preferred width: no
               line breaks but where they must be): a run of floats, until
               a block or a float that clears, is as wide as its floats
               together; a toolbar of floated buttons in a floated group,
               CKEditor's, stood one button wide *)
            let float_run =
              let best = ref 0 and run = ref 0 in
              List.iter (function
                  | P_float (c, cst) ->
                    if cst.Style.clear <> "none" then (best := max !best !run; run := 0);
                    let _, b = intrinsic o c cst in
                    let m = hframe cst ~cw:0 ~margins:true - hframe cst ~cw:0 ~margins:false in
                    run := !run + b + m
                  | P_block _ -> best := max !best !run; run := 0
                  | _ -> ()) ps;
              max !best !run in
            let atoms = List.map (fun a -> resolve_atom o a ~cw:0) (atoms_of ps) in
            (* the longest unbreakable run, the longest line *)
            let mn = ref 0 and mx = ref 0 and run = ref 0 and line = ref 0 in
            List.iter (fun a ->
                match a.kind with
                | Break -> mx := max !mx !line; line := 0; mn := max !mn !run; run := 0
                | Space when a.st.white_space <> Nowrap ->
                  line := !line + atom_width a; mn := max !mn !run; run := 0
                | Ibox { node; ml; mr; _ } ->
                  (* (its min- and max-content contributions: a percentage
                     width or max-width, cyclic here, as their initial
                     values, CSS Sizing 3 5.2.1; not laid out at the width
                     0 measured in, which made max-width: 100% 0: GitHub's
                     file names) *)
                  let bmin, bmax = intrinsic o node a.st in
                  line := !line + ml + bmax + mr; run := !run + ml + bmin + mr;
                  (* (a line may break after it, unless it does not wrap) *)
                  if wraps st then (mn := max !mn !run; run := 0)
                | Word _ when cuts_min a.st && wraps a.st ->
                  let w = atom_width a in
                  line := !line + w; mn := max !mn (max !run (widest_char a)); run := 0
                | _ -> let w = atom_width a in line := !line + w; run := !run + w) atoms;
            mx := max !mx !line; mn := max !mn !run;
            (* (the floats' run beside the longest line: what floats share
               a line with) *)
            let mx = if float_run > 0 then !mx + float_run else !mx in
            List.fold_left (fun (a, b) (c, d) -> (max a c, max b d)) (!mn, mx) blocks in
        (mn + frame, mx + frame) in
    let r = match st.max_width with
      | Len (p, 0.) -> let m = int_of_float p + (if st.border_box then 0 else frame) in (min (fst r) m, min (snd r) m)
      | _ -> r in
    (* (min-width a length: wins over max-width, CSS 2.1 10.4) *)
    let r = match st.min_width with
      | Len (p, 0.) when p > 0. -> let m = int_of_float p + (if st.border_box then 0 else frame) in (max (fst r) m, max (snd r) m)
      | _ -> r in
    Hashtbl.replace o.intrinsics n.id r;
    r

and shrink_to_fit o n st ~avail =
  let mn, mx = intrinsic o n st in
  min (max mn avail) mx

(* an inline-block's size, once the line's width is known *)
and resolve_atom o a ~cw =
  match a.kind with
  | Ibox { node; _ } ->
    let st = a.st in
    let ml = px st.margin.(3) ~of_:cw and mr = px st.margin.(1) ~of_:cw in
    let bw = match st.width, ratio_width st ~cw with
      | Auto, Some w -> w
      | Auto, None -> shrink_to_fit o node st ~avail:(max 0 (cw - ml - mr))
      | l, _ -> let v = px l ~of_:cw in if st.border_box then v else v + hframe st ~cw ~margins:false in
    let bw = clamp_width st ~cw bw in
    let _, bh = measure_forced o node st ~bw in
    (* its baseline (CSS 2.1 10.8.1): an inline-block's, its last in-flow
       line box's, none if its overflow is not visible; an inline flex,
       grid or table's, its first (CSS Flexbox 1 8.5, CSS Grid 1 11.6,
       CSS 2.1 17.5.3); none: its bottom *)
    let bl = match st.display with
      | Inline_block when not st.overflow_bfc -> snd (measured_baselines o node st ~bw)
      | Inline_flex | Inline_grid | Table -> fst (measured_baselines ~items:true o node st ~bw)
      | _ -> -1 in
    { a with kind = Ibox { node; bw; bh; ml; mr; bl } }
  | _ -> a

(* an absolutely positioned box, to lay out with its containing block *)
and register_abs ?pflex ?pkey o (n : Dom.node) (st : Style.t) ~x ~y =
  if o.dry = 0 then begin
    let p = { pn = n; pst = st; sx = x; sy = y; parea = None; pflex; pkeep = false;
              pkey = (match pkey with Some k -> k | None -> here_key o); pnum = next_pnum o;
              pmarked = st.position = Fixed && o.zctx <> [] } in
    match st.position, o.abs with
    | Fixed, l ->
      if p.pmarked then begin
        Buf.add_last o.items_ (fixed_mark n); Buf.add_last o.okeys_ (abs_unit_prefix p);
        Buf.add_last o.zkeys_ (o.zctx @ [ z_level st ]);
        (* (and one among the boxes for the pointer, their keys numbered
           apart from the items': clicks on Send) *)
        Buf.add_last o.hits_ { hx = 0; hy = 0; hw = 0; hh = 0; hnode = n; hpe = false; hz = o.zctx @ [ z_level st ];
                               ho = abs_unit_prefix p; htext = None; hstick = 0; hclip = None; hu = None }
      end;
      (match List.rev l with root :: _ -> root := p :: !root | [] -> ())
    | _, l :: _ -> l := p :: !l
    | _, [] -> ()
  end

and layout_abs o cb p ~depth = timed "abs" (fun () ->
    let prefix = o.oprefix and seq = o.oseq and fb0 = o.firstbl and lb0 = o.lastbl in
    (* (a fixed one too: in its layer in tree order among the positioned
       boxes, not under them all: Bluesky's bar at the window's bottom) *)
    o.oprefix <- abs_unit_prefix p; o.oseq <- 0;
    Fun.protect ~finally:(fun () -> o.oprefix <- prefix; o.oseq <- seq; o.firstbl <- fb0; o.lastbl <- lb0)
      (fun () -> layout_abs_ o cb p ~depth))
and layout_abs_ o (cbx, cby, cbw, cbh) (p : pending) ~depth =
  (* in a grid container: its grid area is its containing block *)
  let cbx, cby, cbw, cbh = match p.parea with
    | None -> (cbx, cby, cbw, cbh)
    | Some (l, r, t, b) ->
      let x0 = Option.value l ~default:cbx and x1 = Option.value r ~default:(cbx + cbw) in
      let y0 = Option.value t ~default:cby and y1 = Option.value b ~default:(cby + cbh) in
      (x0, y0, max 0 (x1 - x0), max 0 (y1 - y0)) in
  let st = p.pst in
  let ins i = match st.inset.(i) with Auto -> None | l -> Some (px l ~of_:(if i = 0 || i = 2 then cbh else cbw)) in
  let ml = px st.margin.(3) ~of_:cbw and mr = px st.margin.(1) ~of_:cbw in
  let mt = px st.margin.(0) ~of_:cbw in
  (* (an intrinsic size keyword, CSS Sizing 3: fit-content shrinks to fit
     the room between the insets; min-content, max-content) *)
  let room = cbw - Option.value (ins 3) ~default:0 - Option.value (ins 1) ~default:0 - ml - mr in
  let bw = match st.width, ins 3, ins 1 with
    | Auto, _, _ when st.width_kw = "fit" -> shrink_to_fit o p.pn st ~avail:(max 0 room)
    | Auto, _, _ when st.width_kw = "min" -> shrink_to_fit o p.pn st ~avail:0
    | Auto, _, _ when st.width_kw = "max" -> shrink_to_fit o p.pn st ~avail:max_int
    | Auto, Some l, Some r -> max 0 (cbw - l - r - ml - mr)
    | Auto, _, _ when ratio_width st ~cw:cbw <> None -> Option.get (ratio_width st ~cw:cbw)
    | Auto, _, _ -> shrink_to_fit o p.pn st ~avail:(max 0 (cbw - ml - mr))
    | w, _, _ -> let v = px w ~of_:cbw in if st.border_box then v else v + hframe st ~cw:cbw ~margins:false in
  let bw = clamp_width st ~cw:cbw bw in
  let mb = px st.margin.(2) ~of_:cbw in
  (* the height (CSS Position §4): a length or a percentage of the
     containing block's, or stretched between top and bottom, or the
     content's *)
  let vframe = int_of_float (border st 0 +. border st 2) + px st.padding.(0) ~of_:cbw + px st.padding.(2) ~of_:cbw in
  let force_h = match st.height, ins 0, ins 2 with
    | Len (hp, pct), _, _ ->
      let v = int_of_float (hp +. pct *. float cbh /. 100.) in
      Some (if st.border_box then max v vframe else max 0 v + vframe)
    | Auto, Some t, Some b when st.height_kw = "" -> Some (max vframe (cbh - t - b - mt - mb))
    | Auto, _, _ -> None in
  let bh0 = match force_h with Some h -> h | None -> snd (measure_forced o p.pn st ~bw) in
  (* max-height, then min-height (CSS 2 10.7; a percentage: of the
     containing block's height) *)
  let to_border_h l =
    let v = int_of_float (match l with Len (hp, pct) -> hp +. pct *. float cbh /. 100. | Auto -> 0.) in
    if st.border_box then max v vframe else max 0 v + vframe in
  let bh = match st.max_height with Auto -> bh0 | l -> min bh0 (to_border_h l) in
  let bh = match st.min_height with Auto -> bh | l -> max bh (to_border_h l) in
  let force_h0 = force_h in
  let force_h = if bh <> bh0 then Some bh else force_h in
  (* auto margins (CSS 2 10.3.7, 10.6.4): both insets and the size given,
     the room left shared by the auto ones (both: equal halves, the left
     one not negative); else they are 0 *)
  let auto i = st.margin.(i) = Auto in
  let ml, mr = match ins 3, ins 1 with
    | Some l, Some r when not (st.width = Auto && st.width_kw = "") ->
      let free = cbw - l - r - bw in
      (match auto 3, auto 1 with
       | true, true -> let h = max 0 (free / 2) in (h, free - h)
       | true, false -> (free - mr, mr)
       | false, true -> (ml, free - ml)
       | false, false -> (ml, mr))
    | _ -> (ml, mr) in
  let mt, mb = match ins 0, ins 2 with
    | Some t, Some b when not (st.height = Auto && st.height_kw = "" ) || force_h0 = None || bh <> bh0 ->
      let free = cbh - t - b - bh in
      (* (both auto: equal halves, the top one not negative: CSS Positioned
         Layout 3 4.2, as the left one) *)
      (match auto 0, auto 2 with
       | true, true -> let h = max 0 (free / 2) in (h, free - h)
       | true, false -> (free - mb, mb)
       | false, true -> (mt, free - mt)
       | false, false -> (mt, mb))
    | _ -> (mt, mb) in

  (* auto insets: the static position (in a grid area: its start; in a
     flex container: where it would go as its sole item, along its main
     axis by justify-content, across by align-self, wrap-reverse and the
     reverse directions flipping flex-start and flex-end) *)
  let sx, sy = if p.parea <> None && not p.pkeep then (cbx, cby) else (p.sx, p.sy) in
  let sx, sy = match p.pflex with
    | None -> (sx, sy)
    | Some f ->
      let ow = bw + ml + mr and oh = bh + mt + mb in
      let free_main = if f.fcolumn then f.fh - oh else f.fw - ow
      and free_cross = if f.fcolumn then f.fw - ow else f.fh - oh in
      let main = match f.fjustify with
        | "flex-end" -> if f.freverse then 0 else free_main
        | "flex-start" | "space-between" | "normal" | "stretch" -> if f.freverse then free_main else 0
        | "end" | "right" -> free_main
        | "center" | "space-around" | "space-evenly" -> free_main / 2
        | _ -> 0 in
      let cross = match f.falign with
        | "flex-end" -> if f.fwrap_rev then 0 else free_cross
        | "flex-start" | "baseline" | "first baseline" | "normal" | "stretch" -> if f.fwrap_rev then free_cross else 0
        | "end" | "self-end" | "last baseline" -> free_cross
        | "center" -> free_cross / 2
        | _ -> 0 in
      if f.fcolumn then (sx + cross, sy + main) else (sx + main, sy + cross) in
  let x = match ins 3, ins 1 with
    | Some l, _ -> cbx + l + ml
    | None, Some r -> cbx + cbw - r - mr - bw
    | None, None -> sx + ml in
  let y = match ins 0, ins 2 with
    | Some t, _ -> cby + t + mt
    | None, Some b -> cby + cbh - b - mb - bh
    | None, None -> sy + mt in
  (* laid out where it goes, as a positioned (relative, not moved) box;
     still a new block formatting context (its children's margins stay
     inside it) *)
  ignore (block o ~force_w:bw ?force_h ~bfc:{ floats = [] } p.pn
            { st with position = Relative; inset = Array.make 4 Auto; margin = zero_margins; overflow_bfc = true }
            ~x ~y ~cw:bw ~depth)

(* a block box at (x, y) in a containing block [cw] wide *)
(* incremental layout: a box whose subtree did not change since the last
   layout (Style's and the scripts' changes, pictures' sizes: prepare_cache's
   dirty set), laid out where it was (the same x, width, given sizes,
   alignment, clip), its items, links and boxes replayed from then (moved
   down or up), not laid out again. Only a self-contained one: its own
   block formatting context, or no floats around it nor escaping from it,
   and no positioned descendant placed by a box outside it; not a list
   item (its marker counts its siblings). Each box laid out (or replayed)
   recorded, as it is at its end, before its ancestors move it, which a
   replay is subject to as well *)
and block o ?force_w ?force_h ?valign ?legacy ~bfc n st ~x ~y ~cw ~depth =
  timed "block" (fun () -> block_ o ?force_w ?force_h ?valign ?legacy ~bfc n st ~x ~y ~cw ~depth)
and block_ o ?force_w ?force_h ?(valign = 0) ?legacy ~bfc (n : Dom.node) (st : Style.t) ~x ~y ~cw ~depth =
  (* a button laid out as a block (in a line, a flex or grid item, a
     block) whose height is definite: its content centred in it (HTML's
     rendering, the anonymous button content box; Google's AI Mode
     button, a flex item, its label at its top) *)
  let valign =
    if valign <> 0 || not (Dom.is_html n "button") then valign
    else match st.display with
      | Flex | Inline_flex | Grid | Inline_grid -> valign
      | _ ->
        let st' = resolve_heights o st in
        let vf = int_of_float (border st 0 +. border st 2) + px st.padding.(0) ~of_:cw + px st.padding.(2) ~of_:cw in
        let target = match force_h, st'.height with
          | Some h, _ -> Some h
          | None, Len (h, 0.) -> let h = int_of_float h in Some (if st.border_box then max h vf else h + vf)
          | _ -> None in
        (match target with
         | Some th ->
           let bw = match force_w with Some w -> w | None -> cw in
           let _, hn = measure_forced ~natural:true o n st ~bw in
           max 0 ((th - hn) / 2)
         | None -> 0) in
  let own = establishes_bfc st in
  (* (not a replaced element: one box, nothing to gain, and its picture may
     change with nothing in its subtree) *)
  let candidate = o.dry = 0 && (own || bfc.floats = []) && st.display <> List_item && st.display <> None_
                  && not (is_atomic n) in
  let clean = match o.dirty with Some d -> not (Hashtbl.mem d n.id) | None -> false in
  let found =
    if not candidate then (if o.dry = 0 then why_not.(0) <- why_not.(0) + 1; None)
    else if not clean then (why_not.(1) <- why_not.(1) + 1; None)
    else match Hashtbl.find_opt o.replay n.id with
      | Some r when r.r_x = x && r.r_cw = cw && r.r_fw = force_w && r.r_fh = force_h && r.r_valign = valign && r.r_cbh = o.cbh
                    && r.r_legacy = legacy && r.r_own = own && r.r_zctx = o.zctx
                    && o.clip = Option.map (fun (a, b, c, d) -> (a, b + y - r.r_y, c, d + y - r.r_y)) r.r_clip -> Some r
      | Some _ -> why_not.(3) <- why_not.(3) + 1; None
      | None -> why_not.(2) <- why_not.(2) + 1; None in
  (* a measurement (dry): a clean box laid out last time with the same
     constraints has the size it had (where it was does not matter; the
     box was recorded only if nothing of it escaped) *)
  let dry_hit =
    if o.dry = 0 then None
    else if not ((own || bfc.floats = []) && st.display <> List_item && st.display <> None_ && not (is_atomic n))
    then None
    else if not clean then None
    else match Hashtbl.find_opt o.replay n.id with
      | Some r when r.r_cw = cw && r.r_fw = force_w && r.r_fh = force_h && r.r_valign = valign && r.r_cbh = o.cbh
                    && r.r_legacy = legacy && r.r_own = own -> Some r.r_result
      | _ -> None in
  (* (a box's line boxes' baselines, those of the box its in, if its
     first or last: CSS 2.1's inline-block baseline) *)
  let merge_bl (res : result) =
    if res.fbl >= 0 && o.firstbl < 0 then o.firstbl <- y + res.fbl;
    if res.lbl >= 0 then o.lastbl <- y + res.lbl in
  match dry_hit with
  | Some res -> incr stats_dry_replayed; merge_bl res; res
  | None ->
  let m = mark o and nu = List.length o.unsized_ and ng = List.length o.grids_ and cbh_in = o.cbh in
  (* (its items' order keys, kept relative to where it began: the prefix
     then, and the number, both of the next item's) *)
  let oprefix0 = o.oprefix and oseq0 = o.oseq and nsticky0 = o.nsticky in
  let rec record res = timed "record" (fun () -> record_ res)
  and record_ res =
    let slice d from = Buf.sub d from (Buf.length d - from) in
    (* (the entries added since: at the list's head; its length taken
       once, the first ones copied, not the whole list walked for each) *)
    let fresh l n0 =
      let rec take k l = if k <= 0 then [] else match l with x :: r -> x :: take (k - 1) r | [] -> [] in
      take (List.length l - n0) l in
    Hashtbl.replace o.recorded_ n.id
      { r_x = x; r_y = y; r_cw = cw; r_fw = force_w; r_fh = force_h; r_valign = valign; r_cbh = cbh_in; r_legacy = legacy;
        r_clip = o.clip; r_own = own; r_zctx = o.zctx; r_items = slice o.items_ m.mi; r_zkeys = slice o.zkeys_ m.mi;
        r_okeys = slice o.okeys_ m.mi; r_links = slice o.links_ m.ml;
        r_hits = slice o.hits_ m.mh; r_frags = slice o.frags_ m.mf; r_anchors = fresh o.anchors_ m.ma;
        r_unsized = fresh o.unsized_ nu; r_grids = fresh o.grids_ ng; r_scrollers = fresh o.scrollers_ m.ms;
        r_result = res; r_oprefix = oprefix0; r_oseq = oseq0; r_otop = -2; r_nsticky = o.nsticky - nsticky0;
        r_seals = (let from k l = let rec go = function r :: rest when r.ra >= k -> shift (- k) r :: go rest | _ -> [] in go l in
                   (from m.mi o.sealed_i, from m.mh o.sealed_h, from m.mf o.sealed_f)) } in
  match found with
  | Some r ->
    incr stats_replayed;
    (let i, h, f = r.r_seals in
     o.sealed_i <- List.map (shift m.mi) i @ o.sealed_i;
     o.sealed_h <- List.map (shift m.mh) h @ o.sealed_h;
     o.sealed_f <- List.map (shift m.mf) f @ o.sealed_f);
    Buf.append_array o.items_ r.r_items;
    o.nsticky <- o.nsticky + r.r_nsticky;
    Buf.append_array o.zkeys_ r.r_zkeys;
    (* (each key: prefix0 @ [ seq ] @ rest, made o.oprefix @ [ o.oseq +
       seq - seq0 ] @ rest; the same if they are those it was made under) *)
    (let n0 = List.length r.r_oprefix in
     let rec drop i l = if i = 0 then l else match l with _ :: r -> drop (i - 1) r | [] -> [] in
     let rel k = match drop n0 k with s :: rest -> (s - r.r_oseq, rest) | [] -> (0, []) in
     (* (a unit's prefix, past unit_base: the number it was at) *)
     if r.r_otop = -2 then
       r.r_otop <- Array.fold_left (fun m k -> let d = fst (rel k) in max m (if d >= unit_base / 2 then d - unit_base else d))
           (-1) r.r_okeys;
     if o.oseq = r.r_oseq && o.oprefix = r.r_oprefix then Buf.append_array o.okeys_ r.r_okeys
     else Array.iter (fun k -> let d, rest = rel k in Buf.add_last o.okeys_ (o.oprefix @ (o.oseq + d) :: rest)) r.r_okeys;
     o.oseq <- o.oseq + r.r_otop + 1);
    Buf.append_array o.links_ r.r_links;
    Buf.append_array o.hits_ r.r_hits;
    Buf.append_array o.frags_ r.r_frags;
    o.anchors_ <- r.r_anchors @ o.anchors_;
    o.unsized_ <- r.r_unsized @ o.unsized_;
    o.grids_ <- r.r_grids @ o.grids_;
    o.scrollers_ <- r.r_scrollers @ o.scrollers_;
    translate o m 0 (y - r.r_y);
    merge_bl r.r_result;
    (* (its record kept, wherever it is now: recorded anew, its items would
       be copied and their keys made once more, and a replay moves them
       from where the record has them anyway; the rows below a row
       inserted in a long list, each recorded anew at each forced layout,
       mynos-3a9g.89.8. An animation's frames replay most of a page,
       mynos-3a9g.83) *)
    Hashtbl.replace o.recorded_ n.id r;
    r.r_result
  | None ->
    let bt = if bound_on && o.dry = 0 && not clean && o.dirty <> None then begin
        bound_stack := ref 0. :: !bound_stack; !bound_clock () end else -1. in
    let abs0 = List.map (fun l -> List.length !l) o.abs in
    let fb0 = o.firstbl and lb0 = o.lastbl in
    o.firstbl <- -1; o.lastbl <- -1;
    let res = block_whole o ?force_w ?force_h ~valign ?legacy ~bfc n st ~x ~y ~cw ~depth in
    let rel b = if b < 0 then -1 else b - y in
    let res = { res with fbl = rel o.firstbl; lbl = rel o.lastbl } in
    if bt >= 0. then begin
      let incl = !bound_clock () -. bt in
      let inner = match !bound_stack with a :: rest -> bound_stack := rest; !a | [] -> 0. in
      (match !bound_stack with p :: _ -> p := !p +. incl | [] -> ());
      let same = match Hashtbl.find_opt bound_was n.id with
        | Some r -> r.r_x = x && r.r_cw = cw && r.r_fw = force_w && r.r_fh = force_h && r.r_valign = valign
                    && r.r_cbh = cbh_in && r.r_legacy = legacy && r.r_own = own
                    && (if bound_nolbl then { r.r_result with lbl = 0 } = { res with lbl = 0 } else r.r_result = res)
        | None -> false in
      Hashtbl.replace bound_boxes n.id (incl, inner, same)
    end;
    o.firstbl <- fb0; o.lastbl <- lb0;
    merge_bl res;
    (* (nothing escaped: no positioned descendant for a box outside, no float) *)
    if candidate && List.map (fun l -> List.length !l) o.abs = abs0 && (own || bfc.floats = []) then record res;
    res

(* a flex or grid item: an in-flow child of a flex or grid container (its
   parent box: the nearest ancestor that is not display: contents) *)
(* a unit of step 8 (CSS 2.1 Appendix E): a positioned box (a flex or
   grid item with a z-index too) of z-index auto or 0, not fixed nor
   sticky (each a context of its own, as before) *)
and step8_unit o (n : Dom.node) (st : Style.t) =
  (match st.z_index with None | Some 0 -> true | Some _ -> false)
  && st.position <> Fixed && st.position <> Sticky
  && (st.position <> Static || (st.z_index <> None && flex_or_grid_item o n st))

and flex_or_grid_item o (n : Dom.node) (st : Style.t) =
  st.position <> Absolute && st.position <> Fixed
  && (let rec up (p : Dom.node option) = match p with
      | None -> false
      | Some p -> (match Style.get o.styles p with
          | Some ps when ps.Style.display = Contents -> up p.parent
          | Some ps -> (match ps.Style.display with Flex | Inline_flex | Grid | Inline_grid -> true | _ -> false)
          | None -> false) in
      up n.parent)

and block_whole o ?force_w ?force_h ?(valign = 0) ?legacy ~bfc (n : Dom.node) (st : Style.t) ~x ~y ~cw ~depth =
  let st = resolve_heights o st in
  (* its opacity for what is emitted within it, the enclosing box's again after *)
  let op0 = o.op in
  o.op <- op_of st;
  (* its place in the painting order (CSS 2.1 Appendix E): a positioned
     box above the flow (z-index auto or 0: in tree order; a negative one
     below it, a positive above, by its value); a stacking context (a
     z-index, fixed or sticky, an opacity below 1) groups its descendants,
     its own background under its negative ones *)
  let z0 = o.zkey and ctx0 = o.zctx in
  (* (a flex or grid item: its z-index applies even if it is not
     positioned, CSS Flexbox 4.3, CSS Grid 9.5) *)
  let positioned_box = st.position <> Static || (st.z_index <> None && flex_or_grid_item o n st) in
  let context = (positioned_box && st.z_index <> None) || st.position = Fixed || st.position = Sticky
                || st.own_opacity < 1. || transforms st <> [] || st.clip_inset <> None in
  let level = match st.z_index with
    | _ when positioned_box -> Some (z_level st)
    | _ when context -> Some (0, 0)
    | _ -> None in
  (* (a positioned box takes its level in the nearest stacking context:
     its positioned ancestors with z-index auto form none, CSS 2.1 9.9.1
     and Appendix E. Those of z-index auto or 0, step 8's, are one layer
     there, in tree order (each a unit: its own content, then the
     positioned boxes in it, after it in the tree): their content's order
     keys under a prefix of their place in the tree, past the flow's
     numbers there (unit_key). Nested in each other's levels, as they
     were, a box of z-index 0 raised to the context's went under those of
     auto in positioned ones, later in the tree or earlier: a YouTube
     Short's thumbnail over its video, mynos-9d95) *)
  let base = if positioned_box then ctx0 else z0 in
  (match level with Some l when o.dry = 0 -> o.zkey <- base @ [ l ] | _ -> ());
  if context && o.dry = 0 then o.zctx <- o.zkey;
  let oprefix_in = o.oprefix and oseq_in = o.oseq in
  let flow_unit = o.dry = 0 && step8_unit o n st && st.position <> Absolute in
  if flow_unit then (o.oprefix <- oprefix_in @ [ unit_base + oseq_in; 0 ]; o.oseq <- 0);
  (* (a stacking context: its place in the tree, what it emits sealed there
     at its end; its order keys under it, as a unit's under its own) *)
  let ctx_pos =
    if not (context && o.dry = 0) then []
    else if positioned_box && not flow_unit && st.position <> Absolute && st.position <> Fixed then o.oprefix @ [ unit_base + o.oseq; 0 ]
    else o.oprefix @ [ o.oseq ] in
  let ctx_prefix = context && o.dry = 0 && not flow_unit in
  if ctx_prefix then (o.oprefix <- ctx_pos; o.oseq <- 0);
  let bg_key = if context && o.dry = 0 then o.zkey @ [ (-2, 0) ] else o.zkey in
  let slot it = add_item o it bg_key in
  (if o.dry > 0 then incr stats_dry else incr stats_real);
  if profiling then prof_count n;
  (* a picture: a box of its size, drawn in its content box *)
  let repl = replaced o n st ~cw in
  let st = match repl with
    | Some (w, h, _) -> { st with width = Len (float w, 0.); height = Len (float h, 0.); border_box = false }
    | None -> st in
  let m i = match st.margin.(i) with Auto -> None | l -> Some (px l ~of_:cw) in
  let b i = int_of_float (border st i) in
  let p i = px st.padding.(i) ~of_:cw in
  let frame_w = b 1 + b 3 + p 1 + p 3 in
  let shrink = st.float_ <> "none" || inline_box st.display || st.display = Table || positioned st in
  (* the border box's width, and the horizontal margins *)
  let bw, ml =
    match force_w with
    | Some w -> (w, Option.value (m 3) ~default:0)
    | None ->
      let given = match st.width, st.height with
        | Auto, Len (hp, 0.) when st.aspect > 0. && repl = None ->
          (* (aspect-ratio: an auto width from a definite height, CSS
             Sizing 4, the ratio of the box box-sizing names) *)
          if st.border_box then Some (int_of_float (hp *. st.aspect))
          else Some (int_of_float (Float.max 0. hp *. st.aspect) + frame_w)
        | Auto, _ -> None
        | l, _ -> Some (let v = px l ~of_:cw in if st.border_box then v else v + frame_w) in
      let clamp w =
        let w = match st.max_width with Auto -> w | l ->
          let v = px l ~of_:cw in min w (if st.border_box then v else v + frame_w) in
        let lo = px st.min_width ~of_:cw in
        max w (if st.border_box then lo else lo + frame_w) in
      let ml0 = Option.value (m 3) ~default:0 and mr0 = Option.value (m 1) ~default:0 in
      let w = match given with
        | Some w -> clamp w
        | None ->
          if shrink then clamp (shrink_to_fit o n st ~avail:(max 0 (cw - ml0 - mr0)))
          else clamp (max 0 (cw - ml0 - mr0)) in
      let free = cw - w - ml0 - mr0 in
      (* auto margins take the free space (CSS 2.1 10.3.3: block-level boxes
         in the flow, tables too); else the container's legacy alignment *)
      let in_flow = st.float_ = "none" && not (inline_box st.display) in
      (match m 3, m 1 with
       | None, None when free > 0 && in_flow -> (w, free / 2)
       | None, Some _ when free > 0 && in_flow -> (w, free)
       | Some _, Some _ when free > 0 && in_flow ->
         (match legacy with
          | Some Style.Center -> (w, ml0 + free / 2)
          | Some Style.Right -> (w, ml0 + free)
          | _ -> (w, ml0))
       | _ -> (w, ml0)) in
  let bw = max bw frame_w in
  let content_w = bw - frame_w in
  let bx = x + ml in
  let cx = bx + b 3 + p 3 and cy = y + b 0 + p 0 + valign in
  (match Dom.attr n "id" with Some id -> add_anchor o id y | None -> ());
  let start = mark o in
  (* (a transformed element: laid out unclipped, its ancestors' clip
     applied after its transform; translations alone are moves of what it
     emitted, unless an ancestor clips: the clip does not move with it,
     Leaflet's map pane in its container) *)
  let transformed = o.dry = 0 && transforms st <> [] && (not (only_translations st) || o.clip <> None) in
  let clip_out = o.clip in
  (* (relatively positioned: its offset known now; laid out with its
     ancestors' clip moved back by as much, so that its move puts the clip
     back where it is: a carousel's slides in their frame) *)
  let rel_pre = if st.position = Relative && o.dry = 0 then rel_offsets o st ~cw else (0, 0) in
  if transformed then o.clip <- None
  else if rel_pre <> (0, 0) then begin
    let dx, dy = rel_pre in
    o.clip <- Option.map (fun (a, b, c, d) -> (a - dx, b - dy, c - dx, d - dy)) o.clip
  end;
  let hit_slot = Buf.length o.hits_ in
  if o.dry = 0 then Buf.add_last o.hits_ { hx = 0; hy = 0; hw = 0; hh = 0; hnode = n; hpe = st.pointer_events && st.visible; hz = o.zkey; ho = o.oprefix @ [ o.oseq ]; htext = None; hclip = None; hstick = 0; hu = None };
  (* the background first: its height is known after the content *)
  let has_bg = visible_color st.background && st.visible && not st.masked && not st.transparent && o.dry = 0 in
  let paints = st.visible && not st.transparent && o.dry = 0 in
  (* ::backdrop under a fullscreen element (the Fullscreen Standard's UA
     style: black, the viewport's, which the element covers itself; not
     the root's) *)
  let backdrop_slot = Buf.length o.items_ in
  let has_backdrop = o.dry = 0 && Nodes.is_fullscreen n
                     && (match n.parent with Some p -> (match p.kind with Dom.Document _ -> false | _ -> true) | None -> false) in
  if has_backdrop then slot (Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent });
  (* border-image's gradient (a band, widened by its outset), under all *)
  let band_slot = Buf.length o.items_ in
  let has_band = paints && st.border_image <> None in
  if has_band then slot (Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent });
  let bg_slot = Buf.length o.items_ in
  if has_bg then slot (Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent });
  (* a gradient background *)
  let grad_slot = Buf.length o.items_ in
  let has_grad = paints && not st.masked && st.bg.gradient <> None && st.bg.image = None in
  if has_grad then slot (Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent });
  (* its background picture, or its mask (the background's colour through
     the picture's alpha): after the colour, before the content *)
  let picture = match st.masked, st.mask.image, st.bg.image with
    | true, Some _, _ when visible_color st.background -> Some (Style.copy_layer st.mask, Some (rgb (shown_bg st)))
    | false, _, Some _ -> Some (Style.copy_layer st.bg, None)
    | _ -> None in
  let picture = if st.visible && not st.transparent && o.dry = 0 then picture else None in
  let pic_slot = Buf.length o.items_ in
  if picture <> None then slot (Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent });
  let first_item = Buf.length o.items_ in
  (* (the root element's box too: an independent formatting context, CSS
     Display 3 §2.1 (CSS 2 §8.3.1: its margins do not collapse), the
     body's margin inside it, not through it: <html> at the canvas's top,
     as browsers have it) *)
  let own_bfc = establishes_bfc st || is_item o.styles n
                || (match n.parent with Some d -> Option.is_none d.Dom.parent && Dom.is_html n "html" | None -> false) in
  let bfc' = if own_bfc then { floats = [] } else bfc in
  (* a positioned box is the containing block of its absolute descendants *)
  let is_cb = st.position <> Static && o.dry = 0 in
  if is_cb then o.abs <- ref [] :: o.abs;
  let definite_h = match force_h, st.height with
    | Some h, _ -> Some (max 0 (h - b 0 - b 2 - p 0 - p 2 - valign))
    | None, Len (hp, 0.) ->
      let h = int_of_float hp in Some (if st.border_box then max 0 (h - b 0 - b 2 - p 0 - p 2) else h)
    | _ -> None in
  (* aspect-ratio: an auto height from the width (its content may make a
     box whose overflow is visible taller: its automatic minimum size) *)
  let from_ratio = definite_h = None && st.aspect > 0. && repl = None in
  let definite_h =
    if from_ratio then
      Some (if st.border_box then max 0 (int_of_float (float bw /. st.aspect) - b 0 - b 2 - p 0 - p 2)
            else int_of_float (float content_w /. st.aspect))
    else definite_h in
  (* (its own height or aspect-ratio's, within min-height and max-height,
     min-height the stronger: CSS 2.1 10.7; a flex or grid container's
     items stretched to that, not to its height alone: YouTube's player,
     its full-bleed container's 56.25vw capped at 100vh - 169px) *)
  let definite_h = match force_h, definite_h with
    | None, Some h ->
      let content (l : length) = match l with
        | Len (v, 0.) -> let v = int_of_float v in Some (if st.border_box then max 0 (v - b 0 - b 2 - p 0 - p 2) else v)
        | Len (v, pct) when o.cbh <> None ->
          let v = int_of_float (v +. pct *. float (Option.get o.cbh) /. 100.) in
          Some (if st.border_box then max 0 (v - b 0 - b 2 - p 0 - p 2) else v)
        | _ -> None in
      let h = match content st.max_height with Some m -> min h m | None -> h in
      let h = match content st.min_height with Some m -> max h m | None -> h in
      Some h
    | _ -> definite_h in
  (* overflow: hidden, auto, scroll: what is drawn outside the padding box
     is cut (its height: a definite one, else at most max-height's) *)
  let saved_clip = o.clip in
  let clips = st.overflow_clip && not (viewports_overflow o n st) in
  (* (overflow: hidden is a scroll container too, CSS Overflow 3: a
     script's to scroll, not the user's; one only once a script scrolled
     it, as most such boxes never are: no scrollable overflow measured for
     them) *)
  let hidden_x = st.overflow_xy land 3 = 1 and hidden_y = (st.overflow_xy lsr 2) land 3 = 1 in
  let axis_x = st.scroll_x || hidden_x and axis_y = st.scroll_y || hidden_y in
  let scroller = (st.scroll_x || st.scroll_y || ((hidden_x || hidden_y) && o.scroll_of n.id <> (0, 0)))
                 && clips && repl = None in
  (* a scroll container's content: laid out moved by its offsets *)
  let sleft, stop = if scroller then o.scroll_of n.id else (0, 0) in
  let sleft = if axis_x then sleft else 0 and stop = if axis_y then stop else 0 in
  if clips && o.dry = 0 then begin
    let x0 = bx + b 3 and x1 = bx + bw - b 1 in
    let y0, y1 = match definite_h, st.max_height with
      | Some h, _ -> (y + b 0, y + b 0 + p 0 + valign + h + p 2)
      | None, Len (hp, 0.) ->
        let mh = int_of_float hp - (if st.border_box then b 0 + b 2 + p 0 + p 2 else 0) in
        (y + b 0, y + b 0 + p 0 + valign + max 0 mh + p 2)
      | None, _ -> (min_int / 2, max_int / 2) in
    o.clip <- Some (match saved_clip with
        | Some (a, bb, c, d) -> (max a x0, max bb y0, min c x1, min d y1)
        | None -> (x0, y0, x1, y1))
  end;
  let own_clip = o.clip in
  let hits_before = Buf.length o.hits_ and frags_before = Buf.length o.frags_ in
  let cx = cx - sleft and cy = cy - stop in
  let collapse_top = not own_bfc && b 0 = 0 && p 0 = 0 && valign = 0 && force_h = None in
  let collapse_bottom = not own_bfc && b 2 = 0 && p 2 = 0 && definite_h = None in
  (* its children's containing block: this box's content box (its
     height, if definite, what their percentage heights are of; a table's
     rows and cells: not that; a grid's items: their grid areas, which the
     grid resolves them against) *)
  let cbh0 = o.cbh in
  o.cbh <- (match st.display with Table | Grid | Inline_grid -> None | _ -> definite_h);
  (* a line-clamp box (CSS Overflow 4: line-clamp on a block container;
     -webkit-line-clamp on a vertical -webkit-box, the Compatibility
     Standard's): its lines counted as its content is laid out *)
  let clamp0 = o.clamp in
  let is_clamp = st.line_clamp > 0
                 && ((st.legacy_box && st.box_vertical)
                     || (st.clamp_std && (match st.display with Block | List_item | Inline_block | Table_cell | Table_caption -> true | _ -> false))) in
  let my_clamp = if is_clamp && o.dry = 0 then Some { cmax = st.line_clamp; ccount = 0; cbottom = -1; cst = st } else None in
  if my_clamp <> None then o.clamp <- my_clamp;
  let content_h, esc_top, esc_bottom =
    Fun.protect ~finally:(fun () -> o.cbh <- cbh0; o.clamp <- clamp0) (fun () ->
    (* a picture or a form control: no content laid out (a select's options) *)
    if repl <> None then (0, 0, 0) else
    match st.display with
    | Flex | Inline_flex -> (flex o n st ~x:cx ~y:cy ~cw:content_w ~ch:definite_h ~depth, 0, 0)
    | Grid | Inline_grid -> (grid o n st ~x:cx ~y:cy ~cw:content_w ~ch:definite_h ~depth, 0, 0)
    | Table -> (table o n st ~x:cx ~y:cy ~cw:content_w ~depth, 0, 0)
    | _ -> flow o ~bfc:bfc' n st ~x:cx ~y:cy ~cw:content_w ~depth ~collapse_top ~collapse_bottom) in
  (* a formatting context's height holds its floats *)
  let content_h =
    if own_bfc then List.fold_left (fun h f -> max h (f.fy + f.fh - cy)) content_h bfc'.floats
    else content_h in
  let vframe = b 0 + b 2 + p 0 + p 2 in
  let natural_h = content_h in
  (* (back where the box's own content box is: drawn there) *)
  let cx = cx + sleft and cy = cy + stop in
  let content_h = match definite_h with
    | Some h when from_ratio && not st.overflow_clip -> max h content_h
    | Some h -> h
    | None -> content_h in
  (* -webkit-line-clamp on a vertical -webkit-box (CSS Overflow 4's
     legacy line-clamp): an auto height, its first lines' only (their
     line height each); the rest cut where it hides its overflow
     (radio24.it's cards, a third line of title over the summary) *)
  let content_h = match definite_h, my_clamp with
    | None, Some { cbottom; _ } when cbottom >= 0 -> min content_h (cbottom - cy)
    | None, _ when is_clamp ->
      min content_h (st.line_clamp * Metrics.line_height st)
    | _ -> content_h in
  (* (max-height, then min-height: the stronger, CSS 2.1 10.7) *)
  let content_h = match st.max_height, force_h with
    | Len (hp, 0.), None -> min content_h (int_of_float hp - (if st.border_box then vframe else 0))
    | _ -> content_h in
  let content_h = max content_h (match st.min_height with
      | Len (hp, 0.) -> int_of_float hp - (if st.border_box then vframe else 0) | _ -> 0) in
  let h = vframe + valign + content_h in
  (* a scroll container: its padding box, its scrollable overflow (its
     descendants' boxes, as they would be unscrolled, and its padding) *)
  (* (recorded once its positioned descendants are laid out too: the
     in-flow content's end with the padding, its descendants' border boxes
     as they are; CSS Overflow 3's scrollable overflow) *)
  let record_scroller () =
    if scroller && o.dry = 0 then begin
      let px0 = bx + b 3 and py0 = y + b 0 in
      let pw = max 0 (bw - b 1 - b 3) and ph = max 0 (h - b 0 - b 2) in
      let right = ref (p 3 + content_w + p 1) and bottom = ref (p 0 + natural_h + p 2) in
      let see (hb : hit) =
        right := max !right (hb.hx + hb.hw + sleft - px0);
        bottom := max !bottom (hb.hy + hb.hh + stop - py0) in
      for i = hits_before to Buf.length o.hits_ - 1 do see (Buf.get o.hits_ i) done;
      for i = frags_before to Buf.length o.frags_ - 1 do see (Buf.get o.frags_ i) done;
      o.scrollers_ <- (n.id, { snode = n; spx = px0; spy = py0; spw = pw; sph = ph; sext_w = max pw !right;
                              sext_h = max ph !bottom; sxs = axis_x; sys = axis_y; uxs = st.scroll_x; uys = st.scroll_y; sleft; stop;
                              sbar = (match List.assoc_opt "scrollbar-width" st.extra with
                                  | Some v -> not (List.exists (function Css.Tok (Css.Ident k) -> String.lowercase_ascii k = "none" | _ -> false) v)
                                  | None -> true) })
                      :: o.scrollers_
    end in
  (* what follows is the box's own (its children's are emitted): its opacity *)
  o.op <- op_of st;
  (match repl with
   | Some (_, _, Some src) when st.visible && not st.transparent && content_w > 0 && content_h > 0 ->
     let before = Buf.length o.items_ in
     emit o (replaced_image o st ~x:cx ~y:cy ~w:content_w ~h:content_h src);
     (* (rounded: the picture cut to its content box's curve) *)
     (match radii_of st ~w:bw ~h with
      | Some r when Buf.length o.items_ > before ->
        let ir = inner_radii r ~t:(cy - y) ~r:(bx + bw - cx - content_w) ~b:(y + h - cy - content_h) ~l:(cx - bx) in
        Buf.set o.items_ before
          (rounded (Buf.get o.items_ before) { rx = cx; ry = cy; rw = content_w; rh = content_h; rr = ir })
      | _ -> ())
   | Some _ when Dom.is_html n "iframe" && st.visible && content_w > 0 && content_h > 0 ->
     emit o (Frame { x = cx; y = cy; w = content_w; h = content_h; node = n; clip = None })
   | _ -> ());
  (* a media element's native controls, laid out as a block: an audio's
     its box, a video's over its picture *)
  (match repl with
   | Some _ when (Dom.is_html n "video" || Dom.is_html n "audio") && Dom.attr n "controls" <> None
                 && st.visible && not st.transparent && content_w > 0 && content_h > 0 ->
     emit o (Control { x = cx; y = cy; w = content_w; h = content_h; node = n; font = Metrics.font st; color = st.color;
                       paint = true; pt = p 0; pb = p 2; wrap = false })
   | _ -> ());
  (* a form control laid out as a block: its box for the painter and the
     clicks (a button element's content is laid out as any) *)
  if Forms.kind n <> Forms.Not_control && st.visible && not st.transparent then begin
    let button = Dom.is_html n "button" in
    let bx0, by0, bw0, bh0 = if button then (bx, y, bw, h) else (cx, cy, content_w, content_h) in
    if bw0 > 0 && bh0 > 0 then
      emit o (Control { x = bx0; y = by0; w = bw0; h = bh0; node = n; font = Metrics.font st; color = st.color;
                        paint = not button; pt = (if button then 0 else p 0); pb = (if button then 0 else p 2);
                        wrap = wraps st });
    (* its own frame, as a control in a line has (the native look), unless
       it has borders of its own *)
    let bordered = border st 0 +. border st 1 +. border st 2 +. border st 3 > 0. || st.border_declared in
    if not button && not bordered && Forms.kind n <> Forms.Radio && bw > 0 && h > 0 then begin
      let c = Argb.of_rgb 0x767676 in
      emit o (Fill { x = bx; y; w = bw; h = 1; color = c });
      emit o (Fill { x = bx; y = y + h - 1; w = bw; h = 1; color = c });
      emit o (Fill { x = bx; y; w = 1; h; color = c });
      emit o (Fill { x = bx + bw - 1; y; w = 1; h; color = c })
    end
  end;
  o.clip <- saved_clip;
  if o.dry = 0 then Buf.set o.hits_ hit_slot { hx = bx; hy = y; hw = bw; hh = h; hnode = n; hpe = st.pointer_events && st.visible; hz = o.zkey; ho = (Buf.get o.hits_ hit_slot).ho; htext = None; hclip = o.clip; hstick = 0; hu = None };
  (* border-radius: the box's rounded corners (CSS Backgrounds 3) *)
  let radii = if o.dry = 0 then radii_of st ~w:bw ~h else None in
  let outer = Option.map (fun rr -> { rx = bx; ry = y; rw = bw; rh = h; rr }) radii in
  if has_backdrop then set_slot o backdrop_slot (Fill { x = bx; y; w = bw; h; color = Argb.of_rgb 0x000000 });
  if has_bg then set_slot o bg_slot (match radii with
      | Some r -> Round { x = bx; y; w = bw; h; r; hole = None; color = bg_color (shown_bg st); sides = None; clip = None }
      | None -> Fill { x = bx; y; w = bw; h; color = bg_color (shown_bg st) });
  (* (a background's picture or gradient: cut to the rounded box) *)
  let round_slot i = match outer with
    | Some rr when o.dry = 0 && i < Buf.length o.items_ ->
      (match Buf.get o.items_ i with
       | Fill { w = 0; h = 0; _ } -> ()
       | it -> Buf.set o.items_ i (rounded it rr))
    | _ -> () in
  (match st.bg.gradient with
   | Some g when has_grad ->
     set_slot o grad_slot
       (Gradient { x = bx + b 3; y = y + b 0; w = max 0 (bw - b 1 - b 3); h = max 0 (h - b 0 - b 2); g; clip = o.clip; op = 255 });
     round_slot grad_slot
   | _ -> ());
  (match st.border_image with
   | Some g when has_band ->
     let out i = px st.border_outset.(i) ~of_:o.vw in
     let x0 = max 0 (bx - out 3) and x1 = min o.vw (bx + bw + out 1) in
     let y0 = y - out 0 and y1 = y + h + out 2 in
     let w = max 0 (x1 - x0) and hh = max 0 (y1 - y0) in
     if st.border_fill then
       (* the whole of it: a band, often the page's width (outset 100vw) *)
       set_slot o band_slot (Gradient { x = x0; y = y0; w; h = hh; g; clip = o.clip; op = 255 })
     else if b 0 + b 1 + b 2 + b 3 > 0 then begin
       (* the border's strips only, the gradient across the whole area *)
       let strip sx sy sw sh =
         if sw > 0 && sh > 0 then
           emit o (Gradient { x = x0; y = y0; w; h = hh; g; clip = Some (sx, sy, sx + sw, sy + sh); op = 255 }) in
       strip x0 y0 w (b 0); strip x0 (y1 - b 2) w (b 2);
       strip x0 y0 (b 3) hh; strip (x1 - b 1) y0 (b 1) hh
     end
   | _ -> ());
  (match picture with
   | Some (layer, tint) ->
     (* the padding box *)
     set_slot o pic_slot
       (Bg { x = bx + b 3; y = y + b 0; w = max 0 (bw - b 1 - b 3); h = max 0 (h - b 0 - b 2); layer; tint;
             clip = o.clip; op = 255 });
     round_slot pic_slot
   | None -> ());
  (* background-clip: text (CSS Backgrounds 4): the background (its
     colour, gradient, picture) seen only through the box's text: a group
     of them, its mask the Text items drawn inside the box, white (a moved
     group's moved with it; a transformed one's left out) *)
  if st.bg_clip_text && o.dry = 0 then begin
    let slots = List.filter_map (fun (on, i) -> if on then Some i else None)
        [ (has_bg, bg_slot); (has_grad, grad_slot); (picture <> None, pic_slot) ] in
    let bgs = List.filter_map (fun i -> match Buf.get o.items_ i with
        | Fill { w = 0; h = 0; _ } -> None | it -> Some it) slots in
    if bgs <> [] then begin
      let texts = Buf.create () in
      let rec gather dx dy (it : item) = match it with
        | Text t -> Buf.add_last texts (Text { t with x = t.x + dx; y = t.y + dy; color = Argb.of_rgb 0xFFFFFF })
        | Group { m; items; mask = None; _ }
          when m.(0) = 1. && m.(1) = 0. && m.(2) = 0. && m.(3) = 1. && Float.is_integer m.(4) && Float.is_integer m.(5) ->
          Array.iter (gather (dx + int_of_float m.(4)) (dy + int_of_float m.(5))) items
        | _ -> () in
      for i = first_item to Buf.length o.items_ - 1 do gather 0 0 (Buf.get o.items_ i) done;
      List.iter (fun i -> set_slot o i (Fill { x = 0; y = 0; w = 0; h = 0; color = Argb.transparent })) slots;
      set_slot o (List.hd slots)
        (Group { m = [| 1.; 0.; 0.; 1.; 0.; 0. |]; items = Array.of_list bgs; gx = bx; gy = y; gw = bw; gh = h;
                 clip = o.clip; round = None; sticky = None; mask = Some (Buf.to_array texts); alpha = 255; layer = no_layer })
    end
  end;
  (* a border-image draws the border instead *)
  if st.border_image = None then paint_border o st ~bx ~y ~bw ~h ~radii;
  if st.display = List_item && not st.list_inside && st.visible && not st.transparent && o.dry = 0 then begin
    match list_marker n st with
    | Some mk ->
      let lh = Metrics.line_height st and f = Metrics.font st in
      let first_text_y =
        let rec find i = if i >= Buf.length o.items_ then None
          else match Buf.get o.items_ i with
            | Text t | Group { items = [| Text t |]; _ } -> Some t.y | _ -> find (i + 1) in
        find first_item in
      let ty = Option.value first_text_y ~default:(cy + (lh - f.ascent - f.descent) / 2 + f.ascent) in
      emit o (Text { x = cx - Metrics.width st mk - Metrics.width st " "; y = ty; s = mk; color = text_color st; font = f })
    | None -> ()
  end;
  (* the absolutely positioned descendants, now that this box's size is known *)
  (* (in a scroll container that is their containing block: moved by its
     offsets, cut by its padding box, as its content) *)
  if is_cb then begin
    let pend = match o.abs with l :: rest -> o.abs <- rest; List.rev !l | [] -> [] in
    let c0 = o.clip in
    if clips then o.clip <- own_clip;
    List.iter (layout_abs o (bx + b 3 - sleft, y + b 0 - stop, bw - b 3 - b 1, h - b 0 - b 2) ~depth:(depth + 1)) pend;
    o.clip <- c0
  end;
  record_scroller ();
  (* relative positioning: moved, without moving anything else *)
  let rdx, rdy =
    if st.position = Relative then begin
      let dx, dy = if o.dry = 0 then rel_pre else rel_offsets o st ~cw in
      if not transformed then o.clip <- clip_out;
      translate o start dx dy; (dx, dy)
    end else (0, 0) in
  (* its transform: translations only: moved as drawn (a percentage: of
     its own box); else its items one group, drawn through the transform *)
  (* rounded and clipping its content (overflow): all of it cut to the
     rounded box *)
  (match outer with
   | Some rr when clips ->
     (* (a stacking context's group at its own place: at its lowest item's,
        its background, it went under the positioned
        boxes before it in the tree, a YouTube Short's video under its
        thumbnail, mynos-9d95) *)
     let key = if context then Some o.zkey else None in
     keeping_marks ?at:key o start.mi (fun () -> round_group ?key o start { rr with rx = rr.rx + rdx; ry = rr.ry + rdy })
   | _ -> ());
  (* clip-path: inset() (CSS Masking 1: the box and all in it cut to the
     rectangle): what reaches out of it, once its height is known (Gmail's
     message window: its icons with no room, on a second line it hides) *)
  (match st.clip_inset with
   | Some ins when o.dry = 0 ->
     let i k = px ins.(k) ~of_:(if k = 0 || k = 2 then h else bw) in
     cut_since o start (bx + rdx + i 3, y + rdy + i 0, bx + rdx + bw - i 1, y + rdy + h - i 2)
   | _ -> ());
  (* (an element of a layer of its own, mynos-b9xa.4: will-change, or its
     animations changing only opacity and transform) *)
  let layered = (st.will_layer || st.anim_layer) && o.dry = 0 in
  let ltx = ref 0 and lty = ref 0 in
  if transformed then begin
    o.clip <- clip_out;
    keeping_marks ~at:o.zkey o start.mi (fun () -> group o start st ~bx:(bx + rdx) ~by:(y + rdy) ~bw ~bh:h ~clip:clip_out)
  end else if transforms st <> [] then begin
    let dx, dy = List.fold_left (fun (dx, dy) f -> match f with
        | Style.Tf_translate (tx, ty) -> (dx + px tx ~of_:bw, dy + px ty ~of_:h)
        | _ -> (dx, dy)) (0, 0) (transforms st) in
    (* (a layer's translation on its group: its items where they are laid
       out, the same as it moves, the layer moved and not painted again) *)
    if layered then (translate ~items:false o start dx dy; ltx := dx; lty := dy)
    else translate o start dx dy
  end;
  (* (its border box: the percentages of the display's plan of its
     animation; its place, for its group patched, patch_layers) *)
  if st.anim_layer && o.dry = 0 then Style.note_box n.id (float bw) (float h);
  if layered then
    Mutex.protect layer_boxes_lock (fun () ->
        Hashtbl.replace layer_boxes n.id (bx + rdx, y + rdy, bw, h, clip_out <> None, transformed));
  (* translucent: its content one group, blended at once, where it overlaps *)
  (* (a layer's element: its items one group too, tagged with its id; its
     opacity and translation the group's, the layer's) *)
  if (st.own_opacity < 1. || layered) && o.dry = 0 then
    keeping_marks ~at:o.zkey o start.mi (fun () ->
        opacity_group ~layer:(if layered then n.id else no_layer) ~tx:!ltx ~ty:!lty o start (if layered then own_op st else op_of st));
  (* sticky: grouped, to stick as the page scrolls *)
  if st.position = Sticky && o.dry = 0 then begin
    let parent = Nodes.parent_element n in
    let kpad = match Option.bind parent (Style.get o.styles) with
      | Some pst -> Array.init 4 (fun k -> int_of_float (Style.border pst k) + px pst.Style.padding.(k) ~of_:cw)
      | None -> Array.make 4 0 in
    keeping_marks ~at:o.zkey o start.mi @@ fun () ->
    sticky_group o start { kid = n.id; kx = bx; ky = y; kw = bw; kh = h; kins = st.inset;
                           kcb = (match parent with Some p -> p.id | None -> -1); kpad; kcbr = None;
                           kport = sticky_port o n }
  end;
  let mt = Option.value (m 0) ~default:0 and mb = Option.value (m 2) ~default:0 in
  o.op <- op0;
  if context && o.dry = 0 then seal o start ~key:o.zkey ~pos:ctx_pos;
  o.zkey <- z0; o.zctx <- ctx0;
  if flow_unit || ctx_prefix then (o.oprefix <- oprefix_in; o.oseq <- oseq_in + 1);
  { h; w = bw;
    mt = (if collapse_top && esc_top <> 0 then collapse mt esc_top else mt);
    mb = (if collapse_bottom && esc_bottom <> 0 then collapse mb esc_bottom else mb); fbl = -1; lbl = -1 }

(* a block container's content: blocks, floats, and the inline runs
   between them; its height, and the margins that collapsed out through
   its top and its bottom *)
and flow o ~bfc n st ~x ~y ~cw ~depth ~collapse_top ~collapse_bottom =
  timed "flow" (fun () -> flow_ o ~bfc n st ~x ~y ~cw ~depth ~collapse_top ~collapse_bottom)
and flow_ o ~bfc (n : Dom.node) (st : Style.t) ~x ~y ~cw ~depth ~collapse_top ~collapse_bottom =
  let ps = pieces o n ~cw ~depth in
  let cur_y = ref y in
  let prev_margin = ref 0 in
  let started = ref false in
  let esc_top = ref 0 in
  let last_block = ref false and last_cleared = ref false in
  let pending = ref [] in
  (* is a line begun: inline content pending? *)
  let in_line () = List.exists (function
      | P_atom _ | P_space _ -> true
      | P_text (data, _, _, _, _, _, _) -> String.exists (fun c -> not (is_ws c)) data
      | _ -> false) !pending in
  let flush_inline () =
    if !pending <> [] then begin
      let atoms = atoms_of (List.rev !pending) in
      pending := [];
      let content = List.exists (fun a -> match a.kind with
          | Word _ | Box _ | Break | Ibox _ -> true | _ -> false) atoms in
      let others = List.exists (fun a -> match a.kind with Float _ | Abs _ -> true | _ -> false) atoms in
      if content then begin
        cur_y := !cur_y + !prev_margin; prev_margin := 0; started := true; last_block := false
      end;
      if content || others then cur_y := inline_layout o ~bfc st atoms ~x ~y:!cur_y ~w:cw ~depth
    end in
  List.iter (function
      | P_block (child, cst) ->
        flush_inline ();
        let own = establishes_bfc cst in
        let mt = match cst.margin.(0) with Auto -> 0 | l -> px l ~of_:cw in
        let first = not !started && collapse_top in
        let collapsed = if first then 0 else collapse mt !prev_margin in
        let top0 = !cur_y + collapsed in
        (* clearance (CSS 2 9.5.2): its border edge below the floats it
           clears, when they reach lower than its place without *)
        let cleared = cst.clear <> "none" && clear_y bfc cst.clear !cur_y > top0 in
        let top0 = if cleared then clear_y bfc cst.clear !cur_y else top0 in
        (* a new formatting context goes beside the floats *)
        let cx, ccw =
          if own && bfc.floats <> [] then
            let l = left_edge bfc top0 1 x and r = right_edge bfc top0 1 (x + cw) in
            (l, max 0 (r - l))
          else (x, cw) in
        let m0 = mark o in
        let r = block o ?legacy:st.legacy_align ~bfc child cst ~x:cx ~y:top0 ~cw:ccw ~depth:(depth + 1) in
        (* a margin that collapsed in through the child's top moves it down *)
        let top =
          if r.mt <> mt && not first then begin
            let d = collapse r.mt !prev_margin - collapsed in
            translate o m0 0 d; top0 + d
          end else top0 in
        (* (the first ones' top margins, and an empty one's bottom margin,
           adjoin the parent's top margin: all of them collapse out
           through it, 8.3.1) *)
        if first && not cleared then esc_top := collapse !esc_top r.mt;
        (* an empty box's margins collapse through it (8.3.1), unless it
           has clearance: then it is where clearance put it, and its
           parent's height reaches it (10.6.3: its bottom margin does not
           collapse with its parent's) *)
        if r.h = 0 && not own && not cleared then
          (if first then esc_top := collapse !esc_top r.mb
           else prev_margin := collapse (collapse r.mt !prev_margin) r.mb)
        else begin cur_y := top + r.h; prev_margin := r.mb; started := true end;
        last_block := true;
        last_cleared := cleared
      (* a float or an absolutely positioned box in a line: the line's
         (inline_layout's atoms: the float placed from the line's top,
         CSS 2 9.5.1; the other out of the flow, its static position
         there, 10.3.7), the line going on *)
      | (P_float _ | P_abs _) as p when in_line () -> pending := p :: !pending
      | P_float (child, cst) ->
        flush_inline ();
        place_one_float o ~bfc child cst ~x ~y:(!cur_y + !prev_margin) ~cw ~depth
      | P_abs (child, cst) ->
        flush_inline ();
        register_abs o child cst ~x ~y:(!cur_y + !prev_margin)
      | p -> pending := p :: !pending) ps;
  flush_inline ();
  if collapse_bottom && !last_block && not !last_cleared then (!cur_y - y, !esc_top, !prev_margin)
  else (!cur_y + !prev_margin - y, !esc_top, 0)

and place_one_float o ~bfc child cst ~x ~y ~cw ~depth =
  (* (out of the flow: its line boxes not the container's) *)
  let fb0 = o.firstbl and lb0 = o.lastbl in
  Fun.protect ~finally:(fun () -> o.firstbl <- fb0; o.lastbl <- lb0) (fun () ->
      place_one_float_ o ~bfc child cst ~x ~y ~cw ~depth)
and place_one_float_ o ~bfc child cst ~x ~y ~cw ~depth =
  let left = cst.float_ = "left" || cst.float_ = "inline-start" in
  let ml = px cst.margin.(3) ~of_:cw and mr = px cst.margin.(1) ~of_:cw in
  let mt = px cst.margin.(0) ~of_:cw and mb = px cst.margin.(2) ~of_:cw in
  let to_border l = let v = px l ~of_:cw in if cst.border_box then v else v + hframe cst ~cw ~margins:false in
  let bw = match cst.width, ratio_width cst ~cw with
    | Auto, Some w -> w
    | Auto, None -> shrink_to_fit o child cst ~avail:(max 0 (cw - ml - mr))
    | l, _ -> to_border l in
  let bw = clamp_width cst ~cw bw in
  let _, bh = measure_forced o child cst ~bw in
  let ow = ml + bw + mr and oh = mt + bh + mb in
  let y = if cst.clear <> "none" then clear_y bfc cst.clear y else y in
  (* (CSS 2.1 9.5.1's rule 6: not higher than an earlier float's outer
     top, those of its formatting context placed before it: a toolbar's
     last group after a wrap, CKEditor's, stays on the second row) *)
  let y = List.fold_left (fun m f -> max m f.fy) y bfc.floats in
  let fx, fy = place_float bfc ~left ~w:ow ~h:oh ~x0:x ~x1:(x + cw) ~y in
  (* (measuring: its size is all that counts, measured above) *)
  if o.dry = 0 then
    ignore (block o ~force_w:bw ~bfc:{ floats = [] } child { cst with margin = zero_margins }
              ~x:(fx + ml) ~y:(fy + mt) ~cw:bw ~depth:(depth + 1));
  bfc.floats <- { left; fx; fy; fw = ow; fh = oh } :: bfc.floats

(* lines from [y], in [x, x + w) less the floats; the y after them *)
and inline_layout o ~bfc (container : Style.t) atoms ~x ~y ~w ~depth =
  let atoms = List.map (fun a -> resolve_atom o a ~cw:w) atoms in
  let strut = Metrics.line_height container in
  let y = ref y in
  let first_line = ref true in
  (* (the inline boxes painted so far: their next pieces not their first) *)
  let deco_seen = lazy (Hashtbl.create 8) in
  let edges () = (left_edge bfc !y strut x, right_edge bfc !y strut (x + w)) in
  (* [wrapped]: a line the next word did not fit on (not the last, nor one
     a forced break ends): the one text-align: justify stretches *)
  let emit_line ?(wrapped = false) (line : atom list) =
    let rec drop_trailing = function
      | a :: r when a.kind = Space -> drop_trailing r
      | l -> l in
    let line = List.rev (drop_trailing (List.rev line)) in
    let l, r = edges () in
    let lw = r - l in
    let width = List.fold_left (fun acc a -> acc + atom_width a) 0 line in
    let indent = if !first_line then px container.text_indent ~of_:w else 0 in
    (* a line cut to end with [mk] in [mst]'s font and colour (beside it,
       the characters and atomic boxes that fit; a word cut at its longest
       prefix that fits) *)
    let ellipsized line mk (mst : Style.t) =
      match line with
      | [] -> (line, width)
      | first :: _ ->
        let mf = Metrics.font mst in
        let room = lw - indent - Fonts.width mf mk in
        let rec keep acc used = function
          | [] -> (List.rev acc, used)
          | a :: rest ->
            let aw = atom_width a in
            if used + aw <= room then keep (a :: acc) (used + aw) rest
            else match a.kind with
              | Word s when room - used > 0 ->
                (match List.rev (List.filter (fun (_, pw) -> pw <= room - used) (Fonts.prefix_widths a.font s)) with
                 | (p, pw) :: _ when p <> "" -> (List.rev ({ a with kind = Word p } :: acc), used + pw)
                 | _ -> (List.rev acc, used))
              | _ -> (List.rev acc, used) in
        let kept, used = keep [] 0 line in
        let mark = { first with kind = Word mk; st = mst; font = mf; pfont = mf; dy = 0; owner = None; src = None;
                                link = None; deco = no_decos } in
        (kept @ [ mark ], used + Fonts.width mf mk) in
    (* a line-clamp box's lines counted (laid out, not measured): its last
       one ending with an ellipsis if more follows it (block-ellipsis:
       auto), those after it discarded (continue: discard) *)
    let clamp_state = match o.clamp with
      | Some c when o.dry = 0 ->
        c.ccount <- c.ccount + 1;
        if c.ccount > c.cmax then `Discard else if c.ccount = c.cmax && wrapped then `Last c else `Keep
      | _ -> `Keep in
    (* text-overflow (CSS Overflow 3, 3.2): a line past the end edge of a
       block container whose overflow is not visible: cut, its marker at
       the end in the container's font and colour *)
    let line, width = match clamp_state, container.text_overflow with
      | `Last c, _ -> ellipsized line "\u{2026}" c.cst
      | _, Some mk when container.overflow_clip && indent + width > lw -> ellipsized line mk container
      | _ -> (line, width) in
    (* above and below the baseline: each text's ascent and descent with its
       half of the leading; boxes sit on the baseline; the strut is the
       container's own *)
    let parts (f : Fonts.font) lh = let half = (lh - f.ascent - f.descent) / 2 in (f.ascent + half, lh - f.ascent - half) in
    let sa, sb = parts (Metrics.font container) strut in
    (* a button with text: its content centred in it, its baseline its
       first line's (HTML's rendering: the anonymous button content box);
       another inline-block: its bottom on the baseline *)
    let button_valign at = match at.kind with
      | Ibox { node; bw; bh; _ } when Dom.is_html node "button" && Dom.text_content node |> String.exists (fun c -> not (is_ws c)) ->
        let _, hn = measure_forced ~natural:true o node at.st ~bw in
        let v = max 0 ((bh - hn) / 2) in
        Some (v, int_of_float (border at.st 0) + px at.st.padding.(0) ~of_:w + v + fst (parts at.font (Metrics.line_height at.st)))
      | _ -> None in
    (* an atomic box's place (CSS 2.1 10.8.1): how far it reaches above
       the line's baseline (the rest below), or at the line box's top or
       bottom. [up0]: above its own baseline (an inline-block's: its
       bottom, a button's its text's; a replaced box's: box_above); its
       parent's baseline [dy] from the line's; the parent's x-height 0.5em
       (CSS Values 4, a font's x-height unknown) *)
    let place at ~bh ~up0 =
      let pf = at.pfont in
      match at.st.vertical_align with
      | "top" -> `Top
      | "bottom" -> `Bottom
      | "middle" -> `Up (bh / 2 + pf.size / 4 - at.dy)
      | "text-top" -> `Up (pf.ascent - at.dy)
      | "text-bottom" -> `Up (bh - pf.descent - at.dy)
      | "super" -> `Up (up0 - at.dy + pf.size * 45 / 100)
      | "sub" -> `Up (up0 - at.dy - pf.size / 4)
      | "length" -> `Up (up0 - at.dy + px at.st.va_len ~of_:(Metrics.line_height at.st))
      | _ -> `Up (up0 - at.dy) in
    let ibox_up0 at bh = match button_valign at, at.kind with
      | Some (_, up), _ -> up
      | None, Ibox { bl; _ } when bl >= 0 && bl <= bh -> bl
      | _ -> bh in
    let boxed (a, b, t, bo) h = function
      | `Up up -> (max a up, max b (h - up), t, bo)
      | `Top -> (a, b, max t h, bo)
      | `Bottom -> (a, b, t, max bo h) in
    (* an atomic box in the line by its margin box (CSS 2.1 10.8.1, 10.6.2:
       its vertical margins count, an inline box's not): that box's height,
       how far it reaches above its baseline (one with no baseline of its
       own: its margin box's bottom), its margin's top *)
    let margin_box at = match at.kind with
      | Box { h; ins; _ } when ins != gap_ins ->
        let mt = px at.st.margin.(0) ~of_:w and mb = px at.st.margin.(2) ~of_:w in
        let up = box_above at in
        (mt + h + mb, (if up >= h then mt + h + mb else mt + up), mt)
      | Box { h; _ } -> (h, box_above at, 0)
      | Ibox { bh; _ } ->
        let mt = px at.st.margin.(0) ~of_:w and mb = px at.st.margin.(2) ~of_:w in
        let up = ibox_up0 at bh in
        (mt + bh + mb, (if up >= bh then mt + bh + mb else mt + up), mt)
      | _ -> (0, 0, 0) in
    let above, below, tops, bottoms = List.fold_left (fun ((a, b, t, bo) as acc) at ->
        match at.kind with
        (* (text raised or lowered: the line around it, its half-leading's too) *)
        | Word _ | Space -> let x, y = parts at.font (Metrics.line_height at.st) in (max a (x - at.dy), max b (y + at.dy), t, bo)
        | Box _ | Ibox _ -> let mh, up0, _ = margin_box at in boxed acc mh (place at ~bh:mh ~up0)
        | _ -> acc) (sa, sb, 0, 0) line in
    (* (boxes at the line's top or bottom: the line as tall as they are;
       a bottom one taller than the rest: the rest at its bottom) *)
    let lh = max (above + below) (max tops bottoms) in
    let above = if bottoms > above + below && bottoms >= tops then lh - below else above in
    let shift = match container.text_align with
      | Center -> max 0 ((lw - indent - width) / 2)
      | Right -> max 0 (lw - indent - width)
      | Left | Justify -> 0 in
    (* justified (CSS Text 3: text-align-last auto, start for the others):
       the room left shared by the line's spaces, the first ones a pixel
       more; each atom's share asked once, in order *)
    let share =
      let spaces = List.length (List.filter (fun a -> a.kind = Space) line) and room = lw - indent - width in
      if wrapped && container.text_align = Justify && spaces > 0 && room > 0 then begin
        let k = ref 0 in
        fun a -> if a.kind = Space then (let i = !k in incr k; room / spaces + (if i < room mod spaces then 1 else 0)) else 0
      end else fun _ -> 0 in
    let shares = Array.of_list (List.rev (List.rev_map share line)) in
    let cx = ref (l + indent + shift) in
    let line_y = !y in
    let baseline = line_y + above in
    let fb_line = o.firstbl in
    (* the inline boxes' pieces in this line, outermost first: each one's
       background over its content area and padding, its borders (the
       left one on its first piece, the right one on its last, the
       corners rounded there: box-decoration-break: slice), under the
       line's content (CSS 2.1 10.8, Backgrounds 3 7.1) *)
    if clamp_state <> `Discard && o.dry = 0 && List.exists in_deco line then begin
      let pieces = ref [] and x = ref !cx in
      List.iteri (fun i a ->
          let aw = atom_width a + shares.(i) in
          List.iter (fun d ->
              let last = List.exists (fun e -> e.did = d.did) a.deco.ends in
              match List.find_opt (fun p -> p.pd.did = d.did) !pieces with
              | Some p -> p.px1 <- !x + aw; if last then p.plast <- true
              | None -> pieces := { pd = d; px0 = !x; px1 = !x + aw; plast = last } :: !pieces) (List.rev a.deco.inside);
          x := !x + aw) line;
      let seen = Lazy.force deco_seen in
      List.iter (fun p ->
          let d = p.pd and st = p.pd.dst in
          let first = not (Hashtbl.mem seen d.did) in
          Hashtbl.replace seen d.did ();
          if st.visible && not st.transparent then begin
            let f = d.dfont and ty = baseline + d.ddy in
            let top = ty - f.ascent - 1 - px st.padding.(0) ~of_:w - int_of_float (border st 0) in
            let h = ty + f.descent + 1 + px st.padding.(2) ~of_:w + int_of_float (border st 2) - top in
            let bw = p.px1 - p.px0 in
            if bw > 0 && h > 0 then begin
              o.op <- op_of st;
              let radii = match radii_of st ~w:bw ~h with
                | Some r when not first || not p.plast ->
                  let r = Array.copy r in
                  if not first then List.iter (fun i -> r.(i) <- 0.) [ 0; 1; 6; 7 ];
                  if not p.plast then List.iter (fun i -> r.(i) <- 0.) [ 2; 3; 4; 5 ];
                  if Array.for_all (fun v -> v = 0.) r then None else Some r
                | r -> r in
              if visible_color st.background then
                emit o (match radii with
                    | Some r -> Round { x = p.px0; y = top; w = bw; h; r; hole = None; color = bg_color (shown_bg st); sides = None; clip = None }
                    | None -> Fill { x = p.px0; y = top; w = bw; h; color = bg_color (shown_bg st) });
              paint_border ~skip_l:(not first) ~skip_r:(not p.plast) o st ~bx:p.px0 ~y:top ~bw ~h ~radii
            end
          end) (List.rev !pieces)
    end;
    let top_of at ~bh ~up0 = match place at ~bh ~up0 with
      | `Up up -> baseline - up
      | `Top -> line_y
      | `Bottom -> line_y + lh - bh in
    (* (an atomic box's border box's top: its margin box's, and its margin) *)
    let box_top at = let mh, up0, mt = margin_box at in top_of at ~bh:mh ~up0 + mt in
    if clamp_state <> `Discard then
    List.iteri (fun i a ->
        let aw = atom_width a + shares.(i) in
        let st = a.st in
        let f = a.font in
        let ty = baseline + a.dy in
        (* a replaced box relatively positioned: moved, the line as it was
           (its containing block: this block container; o.cbh, its height) *)
        let rdx, rdy = match a.kind with
          | Box _ when st.position = Relative -> rel_offsets o st ~cw:w
          | _ -> (0, 0) in
        (* a transformed replaced box (CSS Transforms 1: an atomic
           inline-level box is transformable): its items one group, its
           boxes where the transform puts them, laid out unclipped (the
           ancestors' clip the group's), as a transformed block's; an
           inline-block's own block does that (mynos-3a9g.76) *)
        let tf = match a.kind with
          | Box _ when o.dry = 0 && transforms st <> [] && not (is_gap a.kind) -> let c = o.clip in o.clip <- None; Some (mark o, c)
          | _ -> None in
        (* its box, for scripts and clicks: the font's height, or the box's
           (a replaced one's even empty, 0 x 0: where it is still counts,
           a picture to come's, for scripts and lazy loading) *)
        (match a.owner with
         | Some owner when o.dry = 0 && (aw > 0 || (match a.kind with Box _ -> true | _ -> false)) ->
           let fy, fh = match a.kind with
             | Box { h = bh; _ } -> (box_top a + rdy, bh)
             | _ -> (ty - f.ascent, f.ascent + f.descent) in
           let htext = match a.src, a.kind with
             | Some (tnode, tstart, tend), Word w -> Some { tnode; tstart; tend; tshown = w; tfont = f }
             | Some (tnode, tstart, tend), Space -> Some { tnode; tstart; tend; tshown = " "; tfont = f }
             | _ -> None in
           Buf.add_last o.frags_ { hx = !cx + rdx; hy = fy; hw = aw; hh = fh; hnode = owner; hpe = a.st.pointer_events && a.st.visible; hz = o.zkey; ho = o.oprefix @ [ o.oseq ]; htext; hclip = o.clip; hstick = 0; hu = None }
         | _ -> ());
        (* (an inline-block not painted, hidden or transparent: laid out
           all the same, its contents' boxes there for scripts and a
           visible descendant painted, as CSS 2's visibility says) *)
        let paints = st.visible && not st.transparent in
        if paints || (match a.kind with Ibox _ -> true | _ -> false) then begin
          o.op <- op_of st;
          (match a.kind with
           | Word s -> emit o (Text { x = !cx; y = ty; s; color = text_color st; font = f })
           | Box { w = bw; h = bh; label; frame; img; ctl; nested; ins } ->
             (* its border box (its background: a control's, below), its
                border, then its content in its content box *)
             let ox = !cx + rdx and oy = box_top a + rdy in
             (* (a control's background, an iframe's own (under its
                document's): its border box's, under its border, as CSS
                paints a background; it was its content box's, a field
                with padding drawn as a strip around its text:
                hn.algolia.com's search box) *)
             (match ctl with
              | Some c when visible_color st.background && bw > 2 && bh > 2 && Forms.kind c <> Forms.Radio ->
                emit o (Fill { x = ox; y = oy; w = bw; h = bh; color = bg_color st.background })
              | None when nested <> None && visible_color st.background && bw > 0 && bh > 0 ->
                emit o (Fill { x = ox; y = oy; w = bw; h = bh; color = bg_color st.background })
              | _ -> ());
             if nested = None && ins != gap_ins then paint_border o st ~bx:ox ~y:oy ~bw ~h:bh ~radii:(radii_of st ~w:bw ~h:bh);
             let cx = ref (ox + ins.(3)) in
             let by = oy + ins.(0) in
             let bw = max 0 (bw - ins.(1) - ins.(3)) and bh = max 0 (bh - ins.(0) - ins.(2)) in
             let control () = match ctl with
               | Some node ->
                 let pad i = max 0 (ins.(i) - int_of_float (border st i)) in
                 emit o (Control { x = !cx; y = by; w = bw; h = bh; node; font = f; color = st.color; paint = true; pt = pad 0; pb = pad 2;
                                   wrap = wraps st })
               | None -> () in
             (* (a video's controls over its picture, after it) *)
             let over = match ctl with Some c -> Dom.is_html c "video" | None -> false in
             if not over then control ();
             (match img with
              | Some src when bw > 0 && bh > 0 ->
                let before = Buf.length o.items_ in
                emit o (replaced_image o st ~x:!cx ~y:by ~w:bw ~h:bh src);
                (match radii_of st ~w:bw ~h:bh with
                 | Some r when o.dry = 0 && Buf.length o.items_ > before ->
                   Buf.set o.items_ before (rounded (Buf.get o.items_ before) { rx = !cx; ry = by; rw = bw; rh = bh; rr = r })
                 | _ -> ())
              | _ -> ());
             if over then control ();
             (match nested with
              | Some (node, b) when bw > 2 * b && bh > 2 * b ->
                emit o (Frame { x = !cx + b; y = by + b; w = bw - 2 * b; h = bh - 2 * b; node; clip = None })
              | _ -> ());
             if frame && bw > 0 && bh > 0 then begin
               let c = Argb.of_rgb (if ctl <> None then 0x767676 else 0xA0A8B0) in
               emit o (Fill { x = !cx; y = by; w = bw; h = 1; color = c });
               emit o (Fill { x = !cx; y = by + bh - 1; w = bw; h = 1; color = c });
               emit o (Fill { x = !cx; y = by; w = 1; h = bh; color = c });
               emit o (Fill { x = !cx + bw - 1; y = by; w = 1; h = bh; color = c })
             end;
             if label <> "" && bw > 16 then begin
               (* the label's first characters that fit *)
               let shown = match List.rev (List.filter (fun (_, w) -> w <= bw - 8) (Fonts.prefix_widths f label)) with
                 | (p, _) :: _ -> p | [] -> "" in
               emit o (Text { x = !cx + 4; y = by + (bh + f.ascent - f.descent) / 2; s = shown;
                              color = Argb.of_rgb 0x50585F; font = f })
             end
           | Ibox { node; bw; bh; ml; _ } ->
             let bv = button_valign a in
             let by = box_top a in
             (* (measuring: its size is all that counts, measured) *)
             if o.dry = 0 then
             (match bv with
              | Some (v, _) when v > 0 ->
                ignore (block o ~force_w:bw ~force_h:bh ~valign:v ~bfc:{ floats = [] } node { st with margin = zero_margins }
                          ~x:(!cx + ml) ~y:by ~cw:bw ~depth:(depth + 1))
              | _ ->
                ignore (block o ~force_w:bw ~bfc:{ floats = [] } node { st with margin = zero_margins }
                          ~x:(!cx + ml) ~y:by ~cw:bw ~depth:(depth + 1)))
           | Abs node -> register_abs o node st ~x:!cx ~y:line_y
           | Float _ | Space | Break -> ());
          (match a.kind with
           | Word _ | Space when aw > 0 ->
             let t = max 1 (f.size / 14) in
             if st.underline then emit o (Fill { x = !cx; y = ty + max 1 (f.descent / 3); w = aw; h = t; color = Argb.of_rgb (shown_rgb st) });
             if st.line_through then emit o (Fill { x = !cx; y = ty - f.ascent * 3 / 10; w = aw; h = t; color = Argb.of_rgb (shown_rgb st) });
             if st.overline then emit o (Fill { x = !cx; y = ty - f.ascent; w = aw; h = t; color = Argb.of_rgb (shown_rgb st) })
           | _ -> ())
        end;
        (match tf, a.kind with
         | Some (m0, clip), Box { w = bw; h = bh; _ } ->
           group o m0 st ~bx:(!cx + rdx) ~by:(box_top a + rdy) ~bw ~bh ~clip;
           o.clip <- clip
         | _ -> ());
        (match a.link with
         | Some (href, anode) when aw > 0 -> add_link o { lx = !cx; ly = line_y; lw = aw; lh = lh; href; anode; lstick = 0 }
         | _ -> ());
        cx := !cx + aw) line;
    (* (a line box with content: the box's first and last baselines; one
       an inline-block in it laid out may have set, the line's after) *)
    if clamp_state <> `Discard && List.exists (fun a -> match a.kind with Word _ | Box _ | Ibox _ -> true | _ -> false) line then begin
      if fb_line < 0 then o.firstbl <- baseline else o.firstbl <- fb_line;
      o.lastbl <- baseline
    end;
    y := !y + lh;
    (match o.clamp with Some c when o.dry = 0 && c.ccount = c.cmax -> c.cbottom <- !y | _ -> ());
    first_line := false in
  let line = ref [] and lx = ref 0 in
  let avail () = let l, r = edges () in r - l - (if !first_line then px container.text_indent ~of_:w else 0) in
  let breakable a = a.kind = Space && a.st.white_space <> Nowrap in
  (* (where one element's text ends and another's begins, the line may
     break by overflow-wrap and word-break, if their nearest common
     ancestor's text wraps, CSS Text 3 5.1: not after a space) *)
  let boundary (p : atom) (e : atom) =
    (match e.kind with Word _ -> may_cut e.st | _ -> false) && p.kind <> Space
    && (match p.owner, e.owner with
        | Some pn, Some en when pn != en ->
          let rec up acc (n : Dom.node) = match n.parent with Some q -> up (q :: acc) q | None -> acc in
          let pa = pn :: up [] pn in
          let rec common (n : Dom.node) =
            if List.memq n pa then Some n else Option.bind n.parent common in
          (match Option.bind (common en) (Style.get o.styles) with
           | Some st -> wraps st
           | None -> wraps container)
        | _ -> false) in
  (* the last such place in a line (newest first), with the atom after it *)
  let split_bound a line =
    (* (out-of-flow boxes' places passed over: the text before them) *)
    let rec prev = function
      | { kind = Abs _ | Float _; _ } :: r -> prev r
      | p :: _ -> Some p
      | [] -> None in
    let rec go acc = function
      | e :: r when r <> [] && (match prev r with Some p -> boundary p e | None -> false) -> Some (List.rev r, e :: acc)
      | e :: r -> go (e :: acc) r
      | [] -> None in
    go [] (a :: line) in
  let flush ?wrapped () = if !line <> [] then emit_line ?wrapped (List.rev !line); line := []; lx := 0 in
  let rec place_all atoms =
    match atoms with
    | [] -> flush ()
    | a :: rest ->
      (match a.kind with
       | Break -> if !line = [] then emit_line [] else flush (); place_all rest
       | Space when !line = [] && a.st.white_space <> Pre_wrap -> place_all rest
       | Float node ->
         (* at this line's top: the lines after it go beside it *)
         place_one_float o ~bfc node a.st ~x ~y:!y ~cw:w ~depth;
         place_all rest
       | Abs _ -> line := a :: !line; place_all rest
       | _ ->
         let aw = atom_width a in
         let av = avail () in
         if !line = [] && aw > av && max 0 av < w && bfc.floats <> []
            && (match a.kind with Word _ -> wraps a.st | _ -> wraps container) then begin
           (* too narrow beside the floats: below the nearest one (if there
              is more room there, and the text wraps: one that does not
              stays beside them, past the edge, as in Chrome: Gmail's
              snippets and their floated dash, its rows twice as high) *)
           (match next_bottom bfc !y with Some b -> y := b; place_all atoms
                                        | None -> line := [ a ]; lx := aw; place_all rest)
         end else if !line <> [] && !lx + aw > av && a.kind <> Space
                     && a.st.word_break = Wb_break_all && wraps a.st
                     && (match cut_word a (av - !lx) ~force:false with Some _ -> true | None -> false) then begin
           (* (break-all: a break between any two letters, the line filled) *)
           match cut_word a (av - !lx) ~force:false with
           | Some (first, more) -> line := first :: !line; flush ~wrapped:true (); place_all (more :: rest)
           | None -> ()
         end else if !line <> [] && !lx + aw > av && a.kind <> Space then begin
           (* back to the last place the line may break *)
           let rec split_at acc = function
             | [] -> None
             | x :: r when breakable x -> Some (List.rev r, acc)
             | e :: r -> split_at (e :: acc) r in
           (match split_at [] !line with
            | Some (before, after) when before <> [] ->
              line := List.rev before; flush ~wrapped:true ();
              place_all (after @ (a :: rest))
            | _ ->
              (match !line with
               (* (after an atomic box, where the container's text wraps:
                  CSS Text 3 5.1, by the parent's white-space) *)
               | last :: _ when wraps container && (match last.kind with Box _ | Ibox _ -> true | _ -> false) ->
                 flush ~wrapped:true (); place_all (a :: rest)
               (* (no other place to break: the last boundary between
                  elements that may break, as Chrome does) *)
               | _ when (match split_bound a !line with Some (b, _) -> b <> [] | None -> false) ->
                 (match split_bound a !line with
                  | Some (before, after) -> line := List.rev before; flush ~wrapped:true (); place_all (after @ rest)
                  | None -> ())
               | _ -> line := a :: !line; lx := !lx + aw; place_all rest))
         end else if !line = [] && aw > av && wraps a.st && may_cut a.st && (match a.kind with Word _ -> true | _ -> false) then begin
           (* (cut where the text wraps and the word may break, its rest
              placed again; nowrap, pre: past the edge, Gmail's subjects in
              a narrow list had their ellipsis on a second line) *)
           match cut_word a av ~force:true with
           | Some (first, more) -> line := [ first ]; lx := atom_width first; flush ~wrapped:true (); place_all (more :: rest)
           | None -> line := [ a ]; lx := aw; place_all rest
         end else begin
           line := a :: !line; lx := !lx + aw; place_all rest
         end) in
  place_all atoms;
  !y

(* ---- flexbox ---- *)

(* the items of a flex or grid container, by order (stably) *)
and flex_items o (n : Dom.node) =
  let items = ref [] in
  let rec add (c : Dom.node) =
    match c.kind with
    | Element _ ->
      (match Style.get o.styles c with
       | Some cst when cst.display <> None_ && not cst.clipped && not (positioned cst) ->
         if cst.display = Contents then List.iter add (box_children o c)
         else items := Item (c, cst) :: !items
       | _ -> ())
    | Text { data } when String.exists (fun ch -> not (is_ws ch)) data && not (Style.in_closed_details c) ->
      (match Option.bind c.parent (Style.get o.styles) with
       | Some st -> items := Txt (data, st) :: !items
       | None -> ())
    | _ -> () in
  List.iter add (box_children o n);
  let items = List.rev !items in
  let keyed = List.mapi (fun i it -> ((match it with Item (_, s) -> s.order | Txt _ -> 0), i, it)) items in
  List.map (fun (_, _, it) -> it) (List.stable_sort (fun (a, i, _) (b, j, _) -> compare (a, i) (b, j)) keyed)

and item_intrinsic o it =
  match it with
  | Item (c, cst) ->
    let a, b = intrinsic o c cst in
    let m = hframe cst ~cw:0 ~margins:true - hframe cst ~cw:0 ~margins:false in
    (a + m, b + m)
  | Txt (data, st) ->
    let atoms = atoms_of [ P_text (data, st, None, [], 0, None, None) ] in
    (List.fold_left (fun m a -> max m (if cuts_min a.st && wraps a.st then widest_char a else atom_width a)) 0 atoms,
     List.fold_left (fun s a -> s + atom_width a) 0 atoms)

and abs_children o (n : Dom.node) ~x ~y =
  List.iter (fun (c : Dom.node) -> match Style.get o.styles c with
      | Some cst when positioned cst && cst.display <> None_ && not cst.clipped -> register_abs o c cst ~x ~y
      | _ -> ()) (Nodes.flat_children n)

(* an item laid out at (ix, iy), its border box bw wide (and bh high);
   [cbw]: its containing block's width, what its percentages are of (a
   flex item's: its container's content box, CSS Flexbox 4.2; a picture
   item's size so not taken twice); else its own width *)
and lay_item o it ~ix ~iy ~bw ?bh ?cbw ~depth () =
  (* (measuring, its container: the item's size is all that counts, and
     its container has it; laid out again here, each level of nested
     measuring would double the work: Amazon's results, 46000 dry boxes
     for 7000) *)
  if o.dry = 0 then begin
  (match it with Item (nd, _) -> Hashtbl.replace o.item_keys nd.Dom.id (here_key o) | Txt _ -> ());
  match it with
  | Item (c, cst) ->
    ignore (block o ~force_w:bw ?force_h:bh ~bfc:{ floats = [] } c { cst with margin = zero_margins }
              ~x:ix ~y:iy ~cw:(Option.value cbw ~default:bw) ~depth:(depth + 1))
  | Txt (data, tst) ->
    ignore (inline_layout o ~bfc:{ floats = [] } tst (atoms_of [ P_text (data, tst, None, [], 0, None, None) ]) ~x:ix ~y:iy ~w:bw ~depth)
  end else if o.item_bl then begin
    (* (measuring an inline flex, grid or table: the item's line boxes'
       baselines, as measured, where it is: its container's first) *)
    match it with
    | Item (c, cst) ->
      let f, l = measured_baselines ~items:true o c { cst with margin = zero_margins } ~bw in
      if f >= 0 && o.firstbl < 0 then o.firstbl <- iy + f;
      if l >= 0 then o.lastbl <- iy + l
    | Txt (data, tst) ->
      ignore (inline_layout o ~bfc:{ floats = [] } tst (atoms_of [ P_text (data, tst, None, [], 0, None, None) ]) ~x:ix ~y:iy ~w:bw ~depth)
  end

and item_height ?natural o it ~bw ~depth =
  match it with
  | Item (c, cst) -> snd (measure_forced ?natural o c { cst with margin = zero_margins } ~bw)
  | Txt (data, tst) ->
    o.dry <- o.dry + 1;
    let fb0 = o.firstbl and lb0 = o.lastbl in
    let y' = inline_layout o ~bfc:{ floats = [] } tst (atoms_of [ P_text (data, tst, None, [], 0, None, None) ]) ~x:0 ~y:0 ~w:bw ~depth in
    o.dry <- o.dry - 1;
    o.firstbl <- fb0; o.lastbl <- lb0;
    y'

and flex o n st ~x ~y ~cw ~ch ~depth = timed "flex" (fun () -> flex_ o n st ~x ~y ~cw ~ch ~depth)
and flex_ o (n : Dom.node) (st : Style.t) ~x ~y ~cw ~ch ~depth =
  (* CSS Flexible Box Layout's §9, the flex layout algorithm (its
     positioned children registered at the end, its size known) *)
  let items = flex_items o n in
  let column = st.flex_direction = "column" || st.flex_direction = "column-reverse" in
  let reverse = st.flex_direction = "row-reverse" || st.flex_direction = "column-reverse" in
  let fl = float_of_int in
  let near a b = Float.abs (a -. b) < 1e-6 in
  (* the container's inner main size (definite, or not: None) and cross size *)
  let main_avail = if column then Option.map fl ch else Some (fl cw) in
  let cross_def = if column then Some (fl cw) else Option.map fl ch in
  let gap_main = fl (px (if column then st.row_gap else st.column_gap) ~of_:(if column then Option.value ch ~default:0 else cw)) in
  let gap_cross = fl (px (if column then st.column_gap else st.row_gap) ~of_:(if column then cw else Option.value ch ~default:0)) in
  let style_of = function Item (_, s) -> s | Txt (_, s) -> s in
  let align_of it = match it with
    | Item (_, s) when s.align_self <> "auto" -> if s.align_self = "normal" then "stretch" else s.align_self
    | _ -> if st.align_items = "normal" then "stretch" else st.align_items in
  let marg it i = match it with
    | Item (_, s) -> (match s.margin.(i) with Auto -> None | l -> Some (fl (px l ~of_:cw)))
    | Txt _ -> Some 0. in
  (* margins' sides: main start and end, cross start and end *)
  let ms, me, cs, ce = if column then (0, 2, 3, 1) else (3, 1, 0, 2) in
  let vframe (s : Style.t) = int_of_float (border s 0 +. border s 2) + px s.padding.(0) ~of_:cw + px s.padding.(2) ~of_:cw in
  (* a length as a border-box size (None: auto, or a percentage of what
     is not definite) *)
  let to_border it (l : length) ~of_ ~frame =
    match l, it with
    | Auto, _ -> None
    | Len (_, pct), _ when (pct <> 0. || Float.sign_bit pct) && of_ = None -> None
    | Len (p, pct), Item (_, s) ->
      let v = p +. pct *. Option.value of_ ~default:0. /. 100. in
      Some (if s.border_box then Float.max v frame else Float.max 0. v +. frame)
    | Len (p, _), Txt _ -> Some p in
  let margins_w (s : Style.t) = hframe s ~cw:0 ~margins:true - hframe s ~cw:0 ~margins:false in
  let mk_in o it =
    let s = style_of it in
    let is_item = match it with Item _ -> true | Txt _ -> false in
    let mms = marg it ms and mme = marg it me and mcs = marg it cs and mce = marg it ce in
    let v o = Option.value o ~default:0. in
    let mmain = v mms +. v mme and mcross = v mcs +. v mce in
    let frame_m = if not is_item then 0. else fl (if column then vframe s else hframe s ~cw ~margins:false) in
    let falign = align_of it in
    (* its cross size's limits: min-width and max-width across a column,
       min-height and max-height across a row (CSS Flexbox 9.4: a
       stretched size, a column's item's width, within them) *)
    let cclamp = match it with
      | Item (_, s) ->
        let frame = fl (if column then hframe s ~cw ~margins:false else vframe s) in
        let of_ = if column then Some (fl cw) else Option.map fl ch in
        let lo = Option.value (to_border it (if column then s.min_width else s.min_height) ~of_ ~frame) ~default:0. in
        let hi = to_border it (if column then s.max_width else s.max_height) ~of_ ~frame in
        (fun c -> Float.max lo (match hi with Some h -> Float.min c h | None -> c))
      | Txt _ -> Fun.id in
    (* a column's item: its width (stretched, its own, or fit-content),
       within its min-width and max-width *)
    let cross_w =
      if not column then 0.
      else match it with
        | Item (c, s) ->
          let frame = fl (hframe s ~cw ~margins:false) in
          cclamp (match to_border it s.width ~of_:(Some (fl cw)) ~frame with
           | Some w -> w
           | None ->
             if falign = "stretch" && mcs <> None && mce <> None then Float.max frame (fl cw -. mcross)
             else fl (shrink_to_fit o c s ~avail:(max 0 (cw - int_of_float mcross))))
        | Txt _ -> fl cw in
    let main_prop = if not is_item then Auto else if column then s.height else s.width in
    (* its content's main size: max-content (a row), its height at its
       width (a column); and its min-content *)
    (* (a column's: its content's height, not its own height's: CSS
       Flexbox 4.5's content size suggestion, the content-based base) *)
    let content = lazy (
      if column then fl (item_height ~natural:true o it ~bw:(int_of_float (Float.round cross_w)) ~depth)
      else let _, mx = item_intrinsic o it in fl (mx - (if is_item then margins_w s else 0))) in
    let content_min = lazy (
      if column then Lazy.force content
      else let mn, _ = item_intrinsic o it in fl (mn - (if is_item then margins_w s else 0))) in
    let basis_content = is_item && s.basis_content in
    (* the flex base size: flex-basis, else the main size property, else
       the content's *)
    let base =
      let from_basis = if basis_content || not is_item then None else to_border it s.flex_basis ~of_:main_avail ~frame:frame_m in
      match from_basis with
      | Some b -> b
      | None ->
        let prop = if basis_content || (is_item && s.flex_basis <> Auto) then None
          else to_border it main_prop ~of_:main_avail ~frame:frame_m in
        (* (CSS Flexbox 9.2 3B: a row's item with an aspect ratio and a
           definite height, its own or stretched in a single line whose
           height is definite (9.8): that height times the ratio; its
           content may have no width at all, bsky.app's video embeds 0
           wide) *)
        let from_ratio = match it with
          | Item (_, s) when not column && s.aspect > 0. && not basis_content ->
            let vf = fl (vframe s) in
            let h = match to_border it s.height ~of_:(Option.map fl ch) ~frame:vf with
              | Some h -> Some h
              | None when s.height = Auto && falign = "stretch" && mcs <> None && mce <> None
                          && not st.flex_wrap && ch <> None ->
                Some (cclamp (Float.max 0. (fl (Option.get ch) -. mcross)))
              | None -> None in
            Option.map (fun h ->
                if s.border_box then Float.max frame_m (h *. s.aspect)
                else Float.max 0. (h -. vf) *. s.aspect +. frame_m) h
          | _ -> None in
        let prop = match prop with None -> from_ratio | p -> p in
        (match prop with
         | Some b -> b
         | None ->
           (* (flex-basis: min-content, fit-content: the min-content
              size; max-content's, at most the space, at least that) *)
           let c = match (if is_item then s.basis_kw else "") with
             | "min" when not column -> Lazy.force content_min
             | "fit" when not column ->
               Float.max (Lazy.force content_min) (Float.min (Lazy.force content) (Option.value main_avail ~default:infinity))
             | _ -> Lazy.force content in
           Float.max frame_m c) in
    let max_prop = if not is_item then Auto else if column then s.max_height else s.max_width in
    let min_prop = if not is_item then Auto else if column then s.min_height else s.min_width in
    let maxm = match to_border it max_prop ~of_:main_avail ~frame:frame_m with Some m -> m | None -> infinity in
    (* the automatic minimum size: the content's (or the specified size, if
       smaller), unless the item scrolls *)
    let minm = match min_prop with
      | Auto ->
        if is_item && s.overflow_bfc then frame_m
        else begin
          let sugg = Lazy.force content_min in
          let sugg = match to_border it main_prop ~of_:main_avail ~frame:frame_m with
            | Some spec -> Float.min spec sugg
            | None -> sugg in
          Float.min sugg maxm
        end
      | l -> Option.value (to_border it l ~of_:main_avail ~frame:frame_m) ~default:frame_m in
    let minm = Float.max minm frame_m in
    let hyp = Float.max minm (Float.min maxm base) in
    { fit = it; mms; mme; mcs; mce; mmain; mcross; frame_m; base; minm; maxm; hyp;
      grow = (if is_item then s.flex_grow else 0.); shrink = (if is_item then s.flex_shrink else 1.);
      falign; cross_w; cclamp; target = hyp; frozen = false; hcross = 0.; cross = 0.; stretched = false; pmain = 0.; pcross = 0. } in
  (* (ahead, in the worker domains: each large item's flex base size and
     what it measures for it; a row's, if its intrinsic widths are not
     known yet) *)
  ahead o (List.filter_map (function
      | Item (c, _) as it when (column || find_intrinsic o c.id = None) && at_least 32 c ->
        Some (fun o' -> ignore (mk_in o' it))
      | _ -> None) items);
  let mk = mk_in o in
  let fitems = List.map mk items in
  (* (§9.2.4: a column whose height is not definite: its main size its
     items' hypothetical sizes, within its min-height and max-height,
     those the items then flex into: a dialog's max-height, its scrolling
     part shrunk to fit, YouTube's consent dialog) *)
  let main_avail = match main_avail with
    | None when column && not st.flex_wrap && fitems <> [] ->
      let inner (l : length) = match l with
        | Auto -> None
        | Len (_, pct) when (pct <> 0. || Float.sign_bit pct) && o.cbh = None -> None
        | l -> let v = px l ~of_:(Option.value o.cbh ~default:0) in
          Some (fl (if st.border_box then max 0 (v - vframe st) else v)) in
      let k = List.length fitems in
      let sum = List.fold_left (fun s i -> s +. i.hyp +. i.mmain) 0. fitems +. gap_main *. fl (max 0 (k - 1)) in
      (match inner st.max_height, inner st.min_height with
       | Some mx, _ when sum > mx -> Some mx
       | _, Some mn when sum < mn -> Some mn
       | _ -> None)
    | m -> m in
  let avail = match main_avail with Some a -> a | None -> infinity in
  (* §9.3.5: the lines *)
  let lines =
    if not st.flex_wrap || avail = infinity then [ fitems ]
    else begin
      let out = ref [] and cur = ref [] and used = ref 0. in
      List.iter (fun i ->
          let w = i.hyp +. i.mmain in
          if !cur <> [] && !used +. gap_main +. w > avail +. 1e-6 then (out := List.rev !cur :: !out; cur := [ i ]; used := w)
          else (used := !used +. (if !cur = [] then 0. else gap_main) +. w; cur := i :: !cur)) fitems;
      if !cur <> [] then out := List.rev !cur :: !out;
      List.rev !out
    end in
  let lines = List.filter (fun l -> l <> []) lines in
  (* §9.7: resolving flexible lengths, a line at a time *)
  let resolve line =
    let k = List.length line in
    let gaps = gap_main *. fl (max 0 (k - 1)) in
    if avail = infinity then List.iter (fun i -> i.target <- i.hyp; i.frozen <- true) line
    else begin
      let sum_hyp = List.fold_left (fun s i -> s +. i.hyp +. i.mmain) 0. line in
      let growing = sum_hyp +. gaps < avail in
      List.iter (fun i ->
          let f = if growing then i.grow else i.shrink in
          i.frozen <- f = 0. || (growing && i.base > i.hyp) || ((not growing) && i.base < i.hyp);
          i.target <- (if i.frozen then i.hyp else i.base)) line;
      let space () = avail -. gaps -. List.fold_left (fun s i -> s +. i.mmain +. (if i.frozen then i.target else i.base)) 0. line in
      let initial = space () in
      let rec loop round =
        let open_ = List.filter (fun i -> not i.frozen) line in
        if open_ <> [] && round < 64 then begin
          let free = space () in
          let factors = List.fold_left (fun s i -> s +. (if growing then i.grow else i.shrink)) 0. open_ in
          let free = if factors < 1. && Float.abs (initial *. factors) < Float.abs free then initial *. factors else free in
          if not (near free 0.) then begin
            if growing then List.iter (fun i -> i.target <- i.base +. free *. i.grow /. factors) open_
            else begin
              let scaled = List.fold_left (fun s i -> s +. (i.base -. i.frame_m) *. i.shrink) 0. open_ in
              List.iter (fun i ->
                  i.target <- (if scaled > 0. then i.base +. free *. ((i.base -. i.frame_m) *. i.shrink /. scaled) else i.base)) open_
            end
          end else List.iter (fun i -> i.target <- i.base) open_;
          (* min and max violations: frozen, the total's way *)
          let total = ref 0. in
          let clamped = List.map (fun i ->
              let c = Float.max i.minm (Float.min i.maxm i.target) in
              total := !total +. (c -. i.target); (i, c, c -. i.target)) open_ in
          List.iter (fun (i, c, v) ->
              i.target <- c;
              if near !total 0. || (!total > 0. && v > 1e-9) || (!total < 0. && v < -1e-9) then i.frozen <- true) clamped;
          loop (round + 1)
        end in
      loop 0
    end in
  List.iter resolve lines;
  (* §9.4: cross sizes. Hypothetical: the item laid out at its main size
     (ahead, in the worker domains, those not known yet) *)
  if not column then
    ahead o (List.filter_map (fun i -> match i.fit with
        | Item (c, _) when at_least 32 c ->
          let bw = int_of_float (Float.round i.target) in
          if find_measure o (c.id, bw, Option.value o.cbh ~default:(-1)) = None
          then Some (fun o' -> ignore (item_height o' i.fit ~bw ~depth)) else None
        | _ -> None) fitems);
  List.iter (fun i ->
      i.hcross <- (if column then i.cross_w
                   else fl (item_height o i.fit ~bw:(int_of_float (Float.round i.target)) ~depth))) fitems;
  let single = not st.flex_wrap in
  (* a single line: within the container's min and max cross sizes
     (§9.4 step 8: min-height: 100vh centres a row's items) *)
  let clamp_single c =
    if column || not single then c
    else begin
      let inner (l : length) = match l with
        | Len (p, 0.) -> Some (if st.border_box then p -. fl (vframe st) else p)
        | _ -> None in
      let c = match inner st.max_height with Some m -> Float.min c m | None -> c in
      match inner st.min_height with Some m -> Float.max c m | None -> c
    end in
  let line_cross = List.map (fun line ->
      match cross_def with
      | Some c when single -> c
      | _ -> clamp_single (List.fold_left (fun m i -> Float.max m (i.hcross +. i.mcross)) 0. line)) lines in
  let nl = List.length lines in
  let gaps_c = gap_cross *. fl (max 0 (nl - 1)) in
  let total_c = List.fold_left ( +. ) 0. line_cross +. gaps_c in
  (* align-content: the lines in the container's cross size *)
  let line_cross, c_start, c_between =
    match cross_def with
    | Some c when not single ->
      let free = c -. total_c in
      (match st.align_content with
       | ("normal" | "stretch") when free > 0. -> (List.map (fun l -> l +. free /. fl nl) line_cross, 0., 0.)
       | "flex-end" | "end" -> (line_cross, free, 0.)
       | "center" -> (line_cross, free /. 2., 0.)
       | "space-between" when free > 0. && nl > 1 -> (line_cross, 0., free /. fl (nl - 1))
       | "space-around" when free > 0. -> (line_cross, free /. fl (2 * nl), free /. fl nl)
       | "space-around" -> (line_cross, free /. 2., 0.)
       | "space-evenly" when free > 0. -> (line_cross, free /. fl (nl + 1), free /. fl (nl + 1))
       | "space-evenly" -> (line_cross, free /. 2., 0.)
       | _ -> (line_cross, 0., 0.))
    | _ -> (line_cross, 0., 0.) in
  let container_cross = match cross_def with Some c -> c | None -> total_c in
  (* the container's main size *)
  let container_main = match main_avail with
    | Some a -> a
    | None -> List.fold_left (fun m line ->
        Float.max m (List.fold_left (fun s i -> s +. i.target +. i.mmain) 0. line +. gap_main *. fl (max 0 (List.length line - 1)))) 0. lines in
  let justify = match st.justify, reverse with
    | ("start" | "left"), true -> "flex-end" | ("end" | "right"), true -> "flex-start"
    | ("start" | "left"), false -> "flex-start" | ("end" | "right"), false -> "flex-end"
    | j, _ -> j in
  (* §9.5, §9.6: each line's items, along it and across it *)
  let off = ref c_start in
  List.iter2 (fun line lc ->
      let k = List.length line in
      let used = List.fold_left (fun s i -> s +. i.target +. i.mmain) 0. line +. gap_main *. fl (max 0 (k - 1)) in
      let free = container_main -. used in
      let autos = List.fold_left (fun a i -> a + (if i.mms = None then 1 else 0) + (if i.mme = None then 1 else 0)) 0 line in
      let share = if free > 0. && autos > 0 then free /. fl autos else 0. in
      let start, between =
        if autos > 0 && free > 0. then (0., 0.)
        else match justify with
          | "flex-end" -> (free, 0.)
          | "center" -> (free /. 2., 0.)
          | "space-between" -> if free > 0. && k > 1 then (0., free /. fl (k - 1)) else (0., 0.)
          | "space-around" -> if free > 0. then (free /. fl (2 * k), free /. fl k) else (free /. 2., 0.)
          | "space-evenly" -> if free > 0. then (free /. fl (k + 1), free /. fl (k + 1)) else (free /. 2., 0.)
          | _ -> (0., 0.) in
      let pos = ref start in
      List.iter (fun i ->
          let m_s = match i.mms with Some m -> m | None -> share and m_e = match i.mme with Some m -> m | None -> share in
          i.pmain <- !pos +. m_s;
          pos := !pos +. m_s +. i.target +. m_e +. gap_main +. between;
          (* across: stretched, or aligned *)
          let s = style_of i.fit in
          let cross_prop = match i.fit with Item _ -> if column then s.width else s.height | Txt _ -> Auto in
          if i.falign = "stretch" && cross_prop = Auto && i.mcs <> None && i.mce <> None then begin
            i.cross <- i.cclamp (Float.max 0. (lc -. i.mcross));
            i.stretched <- true
          end else i.cross <- i.hcross;
          let room = lc -. i.cross -. i.mcross in
          let c_autos = (if i.mcs = None then 1 else 0) + (if i.mce = None then 1 else 0) in
          let c_off =
            if c_autos > 0 && room > 0. then (if i.mcs = None then room /. fl c_autos else 0.)
            else match i.falign with
              | "flex-end" | "end" | "self-end" | "last baseline" -> room
              | "center" -> room /. 2.
              | _ -> 0. in
          i.pcross <- !off +. (match i.mcs with Some m -> m | None -> 0.) +. c_off) line;
      off := !off +. lc +. gap_cross +. c_between) lines line_cross;
  (* placed: reversed along the main axis, or across (wrap-reverse) *)
  let r = Float.round in
  List.iter (fun i ->
      let m = if reverse then container_main -. i.pmain -. i.target else i.pmain in
      let c = if st.wrap_reverse then container_cross -. i.pcross -. i.cross else i.pcross in
      let m0 = r m and m1 = r (m +. i.target) and c0 = r c and c1 = r (c +. i.cross) in
      if column then
        lay_item o i.fit ~ix:(x + int_of_float c0) ~iy:(y + int_of_float m0) ~bw:(int_of_float (c1 -. c0))
          ~bh:(int_of_float (m1 -. m0)) ~cbw:cw ~depth ()
      else
        lay_item o i.fit ~ix:(x + int_of_float m0) ~iy:(y + int_of_float c0) ~bw:(int_of_float (m1 -. m0))
          ?bh:(if i.stretched then Some (int_of_float (c1 -. c0)) else None) ~cbw:cw ~depth ()) fitems;
  let height = int_of_float (r (if column then container_main else container_cross)) in
  List.iter (fun (c : Dom.node) -> match Style.get o.styles c with
      | Some cst when positioned cst && cst.display <> None_ && not cst.clipped ->
        let a = match cst.align_self with "auto" -> st.align_items | a -> a in
        register_abs o c cst ~x ~y ?pkey:(abs_child_key o n c)
          ~pflex:{ fcolumn = column; freverse = reverse; fwrap_rev = st.wrap_reverse; fjustify = st.justify;
                   falign = a; fw = cw; fh = height }
      | _ -> ()) (box_children o n);
  height

(* a flex or grid container's absolutely positioned child, registered once
   its items are laid out: its place in tree order, before the next of its
   siblings laid out as an item (Google's sign-in: a white overlay, first,
   painted over the card that follows it) *)
and abs_child_key o (n : Dom.node) (c : Dom.node) =
  let rec after = function
    | [] -> None
    | (x : Dom.node) :: rest when x.id = c.id ->
      let rec first = function
        | [] -> None
        | (y : Dom.node) :: r -> (match Hashtbl.find_opt o.item_keys y.Dom.id with Some k -> Some k | None -> first r) in
      first rest
    | _ :: rest -> after rest in
  after (box_children o n)

(* ---- grid: CSS Grid Layout's algorithm. The explicit grid (§7: track
   lists with their line names, auto repetitions, areas), placement (§8:
   lines resolved, the auto-placement algorithm, sparse or dense, rows or
   columns), the track sizing algorithm (§11-12: intrinsic sizes, items
   spanning several tracks, maximizing, flexible tracks, stretching),
   alignment (§10: the items in their areas, the tracks in the container) ---- *)

(* the grid's set-up: items placed, the tracks of both axes. [cw]: the
   container's inner width (None: sizing it under a content constraint) *)
and grid_setup o (n : Dom.node) (st : Style.t) ~cw ~ch =
  let ctx = ctx_of o st in
  let items = flex_items o n in
  let col_gap = float (px st.column_gap ~of_:(Option.value cw ~default:0)) in
  let row_gap = float (px st.row_gap ~of_:(Option.value ch ~default:0)) in
  let cols_l = grid_track_list ctx st.grid_columns and rows_l = grid_track_list ctx st.grid_rows in
  (* an auto repetition: as many as fit the definite size (else one) *)
  let expand (l : glist) avail gap =
    match l.grep with
    | None -> (gseg_cat l.gpre l.gpost, None)
    | Some (fit, r) ->
      let k = match avail with
        | None -> 1
        | Some a ->
          let size (t : gtrack) =
            let b = match t.gmax with G_len _ -> t.gmax | _ -> t.gmin in
            match b with G_len (p, pct) -> p +. pct *. a /. 100. | _ -> 0. in
          let fixed = List.fold_left (fun s t -> s +. size t) 0. (l.gpre.gtracks @ l.gpost.gtracks) in
          let rep = List.fold_left (fun s t -> s +. size t) 0. r.gtracks in
          let nfixed = List.length l.gpre.gtracks + List.length l.gpost.gtracks and nrep = List.length r.gtracks in
          let fits k = fixed +. float k *. rep +. gap *. float (max 0 (nfixed + k * nrep - 1)) <= a in
          if rep <= 0. then 1
          else begin
            let k = ref 1 in
            while !k < 10000 && fits (!k + 1) do incr k done;
            !k
          end in
      let start = List.length l.gpre.gtracks in
      (gseg_cat (gseg_cat l.gpre (gseg_times r k)) l.gpost,
       if fit then Some (start, start + k * List.length r.gtracks) else None) in
  let cols_s, cols_fit = expand cols_l (Option.map float cw) col_gap in
  let rows_s, rows_fit = expand rows_l (Option.map float ch) row_gap in
  (* the areas: rectangles of names (lines [name]-start, [name]-end) *)
  let areas = Hashtbl.create 8 in
  List.iteri (fun ri row -> List.iteri (fun ci a ->
      if a <> "." && not (String.length a > 0 && String.for_all (fun c -> c = '.') a) then
        match Hashtbl.find_opt areas a with
        | None -> Hashtbl.replace areas a (ri, ci, ri + 1, ci + 1)
        | Some (r0, c0, r1, c1) -> Hashtbl.replace areas a (min r0 ri, min c0 ci, max r1 (ri + 1), max c1 (ci + 1))) row)
    st.grid_areas;
  let area_rows = List.length st.grid_areas
  and area_cols = List.fold_left (fun m r -> max m (List.length r)) 0 st.grid_areas in
  let ncols = max (List.length cols_s.gtracks) area_cols and nrows = max (List.length rows_s.gtracks) area_rows in
  (* each axis's explicit lines' names *)
  let line_names (s : gseg) count ~rows =
    let a = Array.make (count + 1) [] in
    List.iteri (fun i ns -> if i <= count then a.(i) <- ns) s.gnames;
    Hashtbl.iter (fun name (r0, c0, r1, c1) ->
        let s0, s1 = if rows then (r0, r1) else (c0, c1) in
        a.(s0) <- (name ^ "-start") :: a.(s0); a.(s1) <- (name ^ "-end") :: a.(s1)) areas;
    a in
  let col_names = line_names cols_s ncols ~rows:false and row_names = line_names rows_s nrows ~rows:true in
  (* a line (0-based; may be outside the explicit grid: implicit lines,
     every one of them having any name) *)
  let nth_named names count name k =
    let found = ref [] in
    Array.iteri (fun i ns -> if List.mem name ns then found := i :: !found) names;
    let found = List.rev !found in
    let nf = List.length found in
    if k > 0 then (if k <= nf then List.nth found (k - 1) else count + (k - nf))
    else (let k = -k in if k <= nf then List.nth (List.rev found) (k - 1) else - (k - nf)) in
  let resolve names count side = function
    | L_int (k, None) -> Some (if k > 0 then k - 1 else count + 1 + k)
    | L_int (k, Some name) -> Some (nth_named names count name k)
    | L_name name ->
      let suffixed = name ^ (if side = `Start then "-start" else "-end") in
      if Array.exists (List.mem suffixed) names then Some (nth_named names count suffixed 1)
      else Some (nth_named names count name 1)
    | L_auto | L_span _ -> None in
  (* a span by name: the k-th line of that name from [from], forward or back *)
  let span_named names count name k from ~forward =
    let found = ref [] in
    Array.iteri (fun i ns -> if List.mem name ns && (if forward then i > from else i < from) then found := i :: !found) names;
    let found = if forward then List.rev !found else !found in
    let nf = List.length found in
    if k <= nf then List.nth found (k - 1)
    else if forward then max (from + 1) count + (k - nf) else min (from - 1) 0 - (k - nf) in
  (* an axis's placement: Some (start, end), or None and a span (auto) *)
  let place names count (s : gline) (e : gline) =
    match resolve names count `Start s, resolve names count `End e with
    | Some a, Some b -> `Fixed (if a = b then (a, a + 1) else (min a b, max a b))
    | Some a, None ->
      (match e with
       | L_span (k, None) -> `Fixed (a, a + k)
       | L_span (k, Some name) -> `Fixed (a, span_named names count name k a ~forward:true)
       | _ -> `Fixed (a, a + 1))
    | None, Some b ->
      (match s with
       | L_span (k, None) -> `Fixed (b - k, b)
       | L_span (k, Some name) -> `Fixed (span_named names count name k b ~forward:false, b)
       | _ -> `Fixed (b - 1, b))
    | None, None ->
      (match s, e with
       | L_span (k, None), _ -> `Auto k
       | _, L_span (k, None) -> `Auto k
       | _ -> `Auto 1) in
  let style_of = function Item (_, s) -> s | Txt (_, s) -> s in
  let placed = List.map (fun it ->
      let s = style_of it in
      let is_item = match it with Item _ -> true | Txt _ -> false in
      let line v = if is_item then grid_line v else L_auto in
      (it, place row_names nrows (line s.grid_row_start) (line s.grid_row_end),
       place col_names ncols (line s.grid_col_start) (line s.grid_col_end))) items in
  (* auto-placement (§8.5), in the flow's axes: x across (columns for
     row flow), y along *)
  let flow_col = st.grid_flow_column and dense = st.grid_dense in
  let xy (r, c) = if flow_col then (r, c) else (c, r) in
  let items_xy = List.map (fun (it, r, c) -> let x, y = xy (r, c) in (it, x, y)) placed in
  let xcount = if flow_col then nrows else ncols in
  (* the x axis's extent: the explicit grid, items' definite positions,
     the widest auto span *)
  let xmin = ref 0 and xmax = ref xcount in
  List.iter (fun (_, x, _) -> match x with
      | `Fixed (a, b) -> xmin := min !xmin a; xmax := max !xmax b
      | `Auto k -> xmax := max !xmax (!xmin + k)) items_xy;
  let ymin = ref 0 in
  List.iter (fun (_, _, y) -> match y with `Fixed (a, _) -> ymin := min !ymin a | `Auto _ -> ()) items_xy;
  let xoff = - !xmin and yoff = - !ymin in
  let xn = ref (!xmax + xoff) in
  let taken = Hashtbl.create 64 in
  let free x0 x1 y0 y1 =
    let ok = ref true in
    for x = x0 to x1 - 1 do for y = y0 to y1 - 1 do if Hashtbl.mem taken (x, y) then ok := false done done;
    !ok in
  let take x0 x1 y0 y1 = for x = x0 to x1 - 1 do for y = y0 to y1 - 1 do Hashtbl.replace taken (x, y) () done done in
  let result = Hashtbl.create 64 in    (* item index -> (x0, x1, y0, y1) *)
  let indexed = List.mapi (fun i (it, x, y) -> (i, it, x, y)) items_xy in
  (* those with both positions definite first *)
  List.iter (fun (i, _, x, y) -> match x, y with
      | `Fixed (x0, x1), `Fixed (y0, y1) ->
        let p = (x0 + xoff, x1 + xoff, y0 + yoff, y1 + yoff) in
        let a, b, c, d = p in take a b c d; Hashtbl.replace result i p
      | _ -> ()) indexed;
  (* 1. those locked to a y (a row, in row flow) *)
  let row_cursor = Hashtbl.create 8 in
  List.iter (fun (i, _, x, y) -> match x, y with
      | `Auto k, `Fixed (y0, y1) ->
        let y0 = y0 + yoff and y1 = y1 + yoff in
        let start = if dense then 0 else Option.value (Hashtbl.find_opt row_cursor y0) ~default:0 in
        let x = ref start in
        while not (free !x (!x + k) y0 y1) do incr x done;
        xn := max !xn (!x + k);
        take !x (!x + k) y0 y1;
        Hashtbl.replace row_cursor y0 (!x + k);
        Hashtbl.replace result i (!x, !x + k, y0, y1)
      | _ -> ()) indexed;
  (* 3. the others, by the cursor *)
  let cx = ref 0 and cy = ref 0 in
  List.iter (fun (i, _, x, y) ->
      if not (Hashtbl.mem result i) then begin
        let ys = match y with `Auto k -> k | `Fixed (a, b) -> b - a in
        match x with
        | `Fixed (x0, x1) ->
          let x0 = x0 + xoff and x1 = x1 + xoff in
          if dense then cy := 0 else if x0 < !cx then incr cy;
          cx := x0;
          while not (free x0 x1 !cy (!cy + ys)) do incr cy done;
          take x0 x1 !cy (!cy + ys);
          Hashtbl.replace result i (x0, x1, !cy, !cy + ys)
        | `Auto k ->
          if dense then (cx := 0; cy := 0);
          let k = min k !xn in
          let rec search () =
            if !cx + k > !xn then (cx := 0; incr cy; search ())
            else if free !cx (!cx + k) !cy (!cy + ys) then ()
            else (incr cx; search ()) in
          search ();
          take !cx (!cx + k) !cy (!cy + ys);
          Hashtbl.replace result i (!cx, !cx + k, !cy, !cy + ys)
      end) indexed;
  let ycount = if flow_col then ncols else nrows in
  let yn = Hashtbl.fold (fun _ (_, _, _, y1) m -> max m y1) result (ycount + yoff) in
  (* back to rows and columns *)
  let area i = let x0, x1, y0, y1 = Hashtbl.find result i in if flow_col then (x0, x1, y0, y1) else (y0, y1, x0, x1) in
  let roff, coff = if flow_col then (xoff, yoff) else (yoff, xoff) in
  let nr, nc = if flow_col then (!xn, yn) else (yn, !xn) in
  let placed = List.mapi (fun i (it, _, _) -> (it, area i)) placed in
  (* the tracks: implicit ones before (the auto list's last first) and
     after the explicit grid; auto-fit's empty repetitions collapsed *)
  let tracks (s : gseg) explicit off total auto fit occupied =
    let auto = match (grid_track_list ctx auto).gpre.gtracks with [] -> [ { gmin = G_auto; gmax = G_auto } ] | l -> l in
    let na = List.length auto in
    let tl = Array.of_list s.gtracks in
    let tr = Array.init total (fun i ->
        let e = i - off in
        if e >= 0 && e < Array.length tl then tl.(e)
        else if e >= 0 then List.nth auto ((e - Array.length tl) mod na)
        else List.nth auto (((e mod na) + na) mod na)) in
    ignore explicit;
    let collapsed = Array.init total (fun i ->
        match fit with
        | Some (a, b) -> i - off >= a && i - off < b && not (occupied i)
        | None -> false) in
    (tr, collapsed) in
  let occ_row i = List.exists (fun (_, (r0, r1, _, _)) -> r0 <= i && i < r1) placed
  and occ_col i = List.exists (fun (_, (_, _, c0, c1)) -> c0 <= i && i < c1) placed in
  let rtracks, rcoll = tracks rows_s nrows roff nr st.grid_auto_rows rows_fit occ_row in
  let ctracks, ccoll = tracks cols_s ncols coff nc st.grid_auto_columns cols_fit occ_col in
  o.grid_names <- (cols_s.gnames, coff, rows_s.gnames, roff);
  (* a positioned child's lines (§9.1): each definite one, else None (auto:
     the padding edge); one past the grid's: auto too *)
  let abs_lines (s : Style.t) =
    let axis names count off total sv ev =
      let a = resolve names count `Start (grid_line sv) and b = resolve names count `End (grid_line ev) in
      let a, b = match a, b, grid_line sv, grid_line ev with
        | Some a, None, _, L_span (k, _) -> (Some a, Some (a + k))
        | None, Some b, L_span (k, _), _ -> (Some (b - k), Some b)
        | Some a, Some b, _, _ when a > b -> (Some b, Some a)
        | a, b, _, _ -> (a, b) in
      let inside v = match v with Some v when v + off >= 0 && v + off <= total -> Some (v + off) | _ -> None in
      (inside a, inside b) in
    (axis col_names ncols coff nc s.grid_col_start s.grid_col_end,
     axis row_names nrows roff nr s.grid_row_start s.grid_row_end) in
  (placed, ctracks, ccoll, rtracks, rcoll, col_gap, row_gap, abs_lines)

(* the track sizing algorithm (§12) for one axis: [items] (first track,
   past the last, its contribution: `Min (min-content), `Max
   (max-content), `Minimum (the minimum contribution)); [mode]: sized
   under a min-content or max-content constraint, or normally in [avail] *)
and grid_tracks (tracks : gtrack array) (collapsed : bool array) ~avail ~gap ~mode ~stretch items =
  let n = Array.length tracks in
  let resolve = function
    | G_len (p, pct) -> (match avail with Some a -> Some (p +. pct *. a /. 100.) | None -> if pct = 0. then Some p else None)
    | _ -> None in
  (* percentages of an indefinite size: auto *)
  let fn b = match b with
    | G_len _ when resolve b = None -> G_auto
    | G_fit (p, pct) when pct <> 0. && avail = None -> ignore p; G_max
    | b -> b in
  let tmin = Array.init n (fun i -> if collapsed.(i) then G_len (0., 0.) else fn tracks.(i).gmin)
  and tmax = Array.init n (fun i -> if collapsed.(i) then G_len (0., 0.) else fn tracks.(i).gmax) in
  let intrinsic_min i = match tmin.(i) with G_min | G_max | G_auto -> true | _ -> false in
  let intrinsic_max i = match tmax.(i) with G_min | G_max | G_auto | G_fit _ -> true | _ -> false in
  let flexible i = match tmax.(i) with G_fr _ -> true | _ -> false in
  let fr i = match tmax.(i) with G_fr f -> f | _ -> 0. in
  let base = Array.init n (fun i -> match resolve tmin.(i) with Some v -> v | None -> 0.) in
  let limit = Array.init n (fun i ->
      match tmax.(i) with
      | G_len _ -> (match resolve tmax.(i) with Some v -> Float.max v base.(i) | None -> infinity)
      | _ -> infinity) in
  let fit_cap i = match tmax.(i) with G_fit _ -> (match resolve (match tmax.(i) with G_fit (p, pct) -> G_len (p, pct) | b -> b) with Some v -> v | None -> infinity) | _ -> infinity in
  let gaps_in a b = gap *. float (max 0 (b - a - 1)) in
  let crosses_flex (a, b, _) = let r = ref false in for i = a to b - 1 do if flexible i then r := true done; !r in
  (* contributions under the constraint: auto minimums limited (§12.4) *)
  let minimum c = match mode with `Min -> c `Min | `Max -> c `Max | `Normal -> c `Minimum in
  (* 2. items in one track *)
  for i = 0 to n - 1 do
    if not collapsed.(i) && (intrinsic_min i || intrinsic_max i) then begin
      let here = List.filter (fun ((a, b, _) as it) -> a = i && b = i + 1 && not (crosses_flex it)) items in
      if here <> [] then begin
        let mx f = List.fold_left (fun m (_, _, c) -> Float.max m (f c)) 0. here in
        (match tmin.(i) with
         | G_min -> base.(i) <- Float.max base.(i) (mx (fun c -> c `Min))
         | G_max -> base.(i) <- Float.max base.(i) (mx (fun c -> c `Max))
         | G_auto -> base.(i) <- Float.max base.(i) (mx minimum)
         | _ -> ());
        let set v = limit.(i) <- (if limit.(i) = infinity then v else Float.max limit.(i) v) in
        (match tmax.(i) with
         | G_min -> set (mx (fun c -> c `Min))
         | G_max | G_auto -> set (mx (fun c -> c `Max))
         | G_fit _ -> set (Float.min (fit_cap i) (mx (fun c -> c `Max)))
         | _ -> ());
        if limit.(i) < base.(i) then limit.(i) <- base.(i)
      end
    end
  done;
  (* 3. items spanning several tracks, by span (§12.5's distribution) *)
  let distribute group pred field contrib =
    let planned = Array.make n 0. in
    List.iter (fun (a, b, c) ->
        let size i = match field with `Base -> base.(i) | `Limit -> if limit.(i) = infinity then base.(i) else limit.(i) in
        let have = ref (gaps_in a b) in
        for i = a to b - 1 do have := !have +. size i done;
        let extra = ref (contrib c -. !have) in
        let aff = List.filter (fun i -> not collapsed.(i) && pred i) (List.init (b - a) (fun k -> a + k)) in
        if !extra > 0. && aff <> [] then begin
          let inc = Hashtbl.create 4 in
          let get i = Option.value (Hashtbl.find_opt inc i) ~default:0. in
          let cap i = match field with
            | `Base -> if limit.(i) = infinity then infinity else limit.(i) -. base.(i)
            | `Limit -> let c = fit_cap i in if c = infinity then infinity else c -. size i in
          (* equally, each up to its limit *)
          let rec share () =
            let open_ = List.filter (fun i -> get i < cap i) aff in
            if !extra > 1e-6 && open_ <> [] then begin
              let each = !extra /. float (List.length open_) in
              List.iter (fun i -> let d = Float.min each (cap i -. get i) in Hashtbl.replace inc i (get i +. d); extra := !extra -. d) open_;
              share ()
            end in
          share ();
          (* past their limits: the tracks whose maximum is intrinsic (else all) *)
          if !extra > 1e-6 then begin
            let beyond = match field with
              | `Base -> (match List.filter intrinsic_max aff with [] -> aff | l -> l)
              | `Limit -> aff in
            let beyond = List.filter (fun i -> fit_cap i = infinity) beyond in
            if beyond <> [] then begin
              let each = !extra /. float (List.length beyond) in
              List.iter (fun i -> Hashtbl.replace inc i (get i +. each)) beyond
            end
          end;
          Hashtbl.iter (fun i v -> planned.(i) <- Float.max planned.(i) v) inc
        end) group;
    Array.iteri (fun i p ->
        if p > 0. then match field with
          | `Base -> base.(i) <- base.(i) +. p
          | `Limit -> limit.(i) <- (if limit.(i) = infinity then base.(i) +. p else limit.(i) +. p)) planned in
  let spans = List.filter (fun ((a, b, _) as it) -> b - a > 1 && not (crosses_flex it)) items in
  let max_span = List.fold_left (fun m (a, b, _) -> max m (b - a)) 1 spans in
  for s = 2 to max_span do
    let group = List.filter (fun (a, b, _) -> b - a = s) spans in
    if group <> [] then begin
      distribute group intrinsic_min `Base minimum;
      distribute group (fun i -> match tmin.(i) with G_min | G_max -> true | _ -> false) `Base (fun c -> c `Min);
      distribute group (fun i -> match tmin.(i) with G_max -> true | G_auto -> mode = `Max | _ -> false) `Base (fun c -> c `Max);
      Array.iteri (fun i l -> if l < base.(i) then limit.(i) <- base.(i)) limit;
      distribute group intrinsic_max `Limit (fun c -> c `Min);
      distribute group (fun i -> match tmax.(i) with G_max | G_auto | G_fit _ -> true | _ -> false) `Limit (fun c -> c `Max);
      Array.iteri (fun i l -> if l < base.(i) then limit.(i) <- base.(i)) limit
    end
  done;
  (* 4. items crossing flexible tracks: their flexible tracks' base sizes,
     by their flex factors *)
  let flex_items = List.filter crosses_flex items in
  let planned = Array.make n 0. in
  List.iter (fun (a, b, c) ->
      let have = ref (gaps_in a b) in
      for i = a to b - 1 do have := !have +. base.(i) done;
      let extra = minimum c -. !have in
      let aff = List.filter (fun i -> flexible i && intrinsic_min i && not collapsed.(i)) (List.init (b - a) (fun k -> a + k)) in
      let total = List.fold_left (fun s i -> s +. fr i) 0. aff in
      if extra > 0. && aff <> [] then
        List.iter (fun i ->
            let share = if total > 0. then extra *. fr i /. total else extra /. float (List.length aff) in
            planned.(i) <- Float.max planned.(i) share) aff) flex_items;
  Array.iteri (fun i p -> base.(i) <- base.(i) +. p) planned;
  (* 5. the growth limits left infinite *)
  Array.iteri (fun i l -> if l = infinity then limit.(i) <- base.(i) else if l < base.(i) then limit.(i) <- base.(i)) limit;
  let used () =
    let s = ref 0. and k = ref 0 in
    Array.iteri (fun i b -> if not collapsed.(i) then (s := !s +. b; incr k)) base;
    !s +. gap *. float (max 0 (!k - 1)) in
  (* maximize (§12.6): the free space to the tracks, up to their limits *)
  (match mode, avail with
   | `Min, _ -> ()
   | `Max, _ | _, None -> Array.iteri (fun i l -> if not (flexible i) then base.(i) <- Float.max base.(i) l) limit
   | `Normal, Some a ->
     let free = ref (a -. used ()) in
     let rec grow () =
       let open_ = List.filter (fun i -> not collapsed.(i) && base.(i) < limit.(i) -. 1e-6) (List.init n Fun.id) in
       if !free > 1e-6 && open_ <> [] then begin
         let each = !free /. float (List.length open_) in
         List.iter (fun i -> let d = Float.min each (limit.(i) -. base.(i)) in base.(i) <- base.(i) +. d; free := !free -. d) open_;
         grow ()
       end in
     grow ());
  (* flexible tracks (§12.7): the size of an fr *)
  let flex_all = List.filter (fun i -> flexible i && not collapsed.(i)) (List.init n Fun.id) in
  if flex_all <> [] && mode <> `Min then begin
    let find_fr range space =
      let rec go inflexible =
        let flex = List.filter (fun i -> flexible i && not (List.mem i inflexible)) range in
        let fixed = List.fold_left (fun s i -> if flexible i && not (List.mem i inflexible) then s else s +. base.(i)) 0. range in
        let sum = Float.max 1. (List.fold_left (fun s i -> s +. fr i) 0. flex) in
        let hyp = (space -. fixed) /. sum in
        match List.filter (fun i -> base.(i) > hyp *. fr i) flex with
        | [] -> Float.max 0. hyp
        | more -> go (more @ inflexible) in
      go [] in
    let all = List.filter (fun i -> not collapsed.(i)) (List.init n Fun.id) in
    let size = match avail, mode with
      | Some a, `Normal ->
        let k = List.length all in
        find_fr all (a -. gap *. float (max 0 (k - 1)))
      | _ ->
        let from_tracks = List.fold_left (fun m i -> Float.max m (if fr i > 1. then base.(i) /. fr i else base.(i))) 0. flex_all in
        List.fold_left (fun m ((a, b, c) as it) ->
            if crosses_flex it then
              Float.max m (find_fr (List.filter (fun i -> not collapsed.(i)) (List.init (b - a) (fun k -> a + k))) (c `Max -. gaps_in a b))
            else m) from_tracks items in
    List.iter (fun i -> base.(i) <- Float.max base.(i) (size *. fr i)) flex_all
  end;
  (* stretch the auto tracks (§12.8) *)
  (match avail with
   | Some a when stretch && mode = `Normal ->
     let autos = List.filter (fun i -> not collapsed.(i) && tmax.(i) = G_auto) (List.init n Fun.id) in
     let free = a -. used () in
     if free > 0. && autos <> [] then List.iter (fun i -> base.(i) <- base.(i) +. free /. float (List.length autos)) autos
   | _ -> ());
  base

(* an item's contributions in each axis (§6.6, §12): the content's sizes
   (or the specified size), margins included; the minimum contribution
   (min-width/min-height, or the automatic minimum: the content's
   minimum, unless the item scrolls) *)
and grid_contrib_w o it ~cw ~spans_auto_min ~fixed_max =
  let fl = float_of_int in
  match it with
  | Txt _ -> let a, b = item_intrinsic o it in (fun k -> match k with `Min -> fl a | `Max -> fl b | `Minimum -> fl a)
  | Item (c, s) ->
    let frame = fl (hframe s ~cw:(Option.value cw ~default:0) ~margins:false) in
    let margins = fl (hframe s ~cw:(Option.value cw ~default:0) ~margins:true) -. frame in
    (* (a percentage of the grid area, not known yet: auto) *)
    let to_border (l : length) = match l with
      | Auto -> None
      | Len (_, pct) when pct <> 0. -> None
      | Len (p, _) -> Some (if s.border_box then Float.max p frame else Float.max 0. p +. frame) in
    let mn, mx = intrinsic o c s in
    let spec = to_border s.width in
    let maxw = match to_border s.max_width with Some m -> m | None -> infinity in
    let clamp v = Float.min maxw v in
    let cmin = clamp (match spec with Some w -> w | None -> fl mn) and cmax = clamp (match spec with Some w -> w | None -> fl mx) in
    let minimum = match s.min_width with
      | Auto ->
        if s.overflow_bfc || not spans_auto_min then 0.
        else begin
          (* the specified size suggestion, else the content's *)
          let content = match spec with Some w -> w | None -> fl mn in
          let content = match fixed_max with Some m -> Float.min content m | None -> content in
          clamp content
        end
      | l -> Option.value (to_border l) ~default:0. in
    (* the minimum contribution (§12.3): with a definite preferred size,
       the min-content contribution; else the used minimum size *)
    let minimum = if spec <> None then Float.max cmin minimum else minimum in
    (fun k -> margins +. match k with `Min -> Float.max cmin minimum | `Max -> Float.max cmax minimum | `Minimum -> minimum)

(* the width an item takes in its area: stretched, its own, or fit-content *)
and grid_item_width o it ~area ~cw ~(container : Style.t) =
  ignore cw;
  (* the grid area is the item's containing block: its percentages' *)
  let cw = max 0 area in
  match it with
  | Txt _ -> (max 0 area, 0, 0)
  | Item (c, s) ->
    let ml = (match s.margin.(3) with Auto -> None | l -> Some (px l ~of_:cw)) and mr = (match s.margin.(1) with Auto -> None | l -> Some (px l ~of_:cw)) in
    let m = Option.value ml ~default:0 + Option.value mr ~default:0 in
    let frame = hframe s ~cw ~margins:false in
    let just = if s.justify_self = "auto" then container.justify_items else s.justify_self in
    let replaced_ = replaced o c s ~cw:0 <> None in
    let stretch = (just = "stretch" || (just = "normal" && not replaced_)) && ml <> None && mr <> None in
    let w = match s.width with
      | Len (p, pct) ->
        let v = int_of_float (p +. pct *. float cw /. 100.) in
        if s.border_box then max v frame else max 0 v + frame
      | Auto ->
        if stretch then max frame (area - m)
        else shrink_to_fit o c s ~avail:(max 0 (area - m)) in
    let w = match s.max_width with
      | Len (p, pct) -> let v = int_of_float (p +. pct *. float cw /. 100.) in min w (if s.border_box then v else v + frame)
      | Auto -> w in
    let w = match s.min_width with
      | Len (p, pct) -> let v = int_of_float (p +. pct *. float cw /. 100.) in max w (if s.border_box then v else v + frame)
      | Auto -> w in
    (* its place in the area: auto margins first, then justify-self *)
    let free = area - w - m in
    let left = match ml, mr with
      | None, None -> max 0 free / 2
      | None, Some _ -> max 0 free
      | Some _, None -> 0
      | Some _, Some _ ->
        (match just with
         | "center" -> free / 2
         | "end" | "flex-end" | "self-end" | "right" -> free
         | _ -> 0) in
    (w, Option.value ml ~default:0 + left, m)

(* a grid container's min-content and max-content widths: its columns
   sized under those constraints *)
and grid_intrinsic o (n : Dom.node) (st : Style.t) =
  let placed, ctracks, ccoll, _, _, col_gap, _, _ = grid_setup o n st ~cw:None ~ch:None in
  let items = List.map (fun (it, (_, _, c0, c1)) ->
      let spans_auto_min = List.exists (fun i -> match ctracks.(i).gmin with G_auto -> true | _ -> false) (List.init (c1 - c0) (fun k -> c0 + k)) in
      (c0, c1, grid_contrib_w o it ~cw:None ~spans_auto_min ~fixed_max:None)) placed in
  let total mode =
    let sizes = grid_tracks ctracks ccoll ~avail:None ~gap:col_gap ~mode ~stretch:false items in
    let k = ref 0 and s = ref 0. in
    Array.iteri (fun i v -> if not ccoll.(i) then (incr k; s := !s +. v)) sizes;
    int_of_float (Float.ceil (!s +. col_gap *. float (max 0 (!k - 1)))) in
  (total `Min, total `Max)

and grid o n st ~x ~y ~cw ~ch ~depth = timed "grid" (fun () -> grid_ o n st ~x ~y ~cw ~ch ~depth)
and grid_ o (n : Dom.node) (st : Style.t) ~x ~y ~cw ~ch ~depth =
  let placed, ctracks, ccoll, rtracks, rcoll, col_gap, row_gap, abs_lines = grid_setup o n st ~cw:(Some cw) ~ch in
  let gnames = o.grid_names in     (* (the items' own grids set it again) *)
  let stretch_of v = v = "normal" || v = "stretch" in
  (* the columns *)
  let citems = List.map (fun (it, (_, _, c0, c1)) ->
      let range = List.init (c1 - c0) (fun k -> c0 + k) in
      let spans_auto_min = List.exists (fun i -> match ctracks.(i).gmin with G_auto -> true | _ -> false) range in
      let fixed_max =
        if List.for_all (fun i -> match ctracks.(i).gmax with G_len (_, 0.) -> true | _ -> false) range
        then Some (List.fold_left (fun s i -> match ctracks.(i).gmax with G_len (p, _) -> s +. p | _ -> s) (col_gap *. float (max 0 (c1 - c0 - 1))) range)
        else None in
      (c0, c1, grid_contrib_w o it ~cw:(Some cw) ~spans_auto_min ~fixed_max)) placed in
  let cols = grid_tracks ctracks ccoll ~avail:(Some (float cw)) ~gap:col_gap ~mode:`Normal ~stretch:(stretch_of st.justify) citems in
  (* track positions, with the content's alignment (justify-content,
     align-content) *)
  let positions sizes coll gap avail align =
    let k = Array.length sizes in
    let live = List.filter (fun i -> not coll.(i)) (List.init k Fun.id) in
    let nl = List.length live in
    let used = Array.fold_left ( +. ) 0. sizes +. gap *. float (max 0 (nl - 1)) in
    let free = match avail with Some a -> a -. used | None -> 0. in
    let start, between = match align with
      | "end" | "flex-end" -> (free, 0.)
      | "center" -> (free /. 2., 0.)
      | "space-between" when free > 0. && nl > 1 -> (0., free /. float (nl - 1))
      | "space-around" when free > 0. && nl > 0 -> (free /. float nl /. 2., free /. float nl)
      | "space-evenly" when free > 0. -> (free /. float (nl + 1), free /. float (nl + 1))
      | _ -> (0., 0.) in
    (* each track's start and end *)
    let s = Array.make k 0. and e = Array.make k 0. in
    let pos = ref start and seen = ref 0 in
    for i = 0 to k - 1 do
      s.(i) <- !pos; e.(i) <- !pos +. sizes.(i);
      if not coll.(i) then begin
        incr seen;
        pos := e.(i) +. (if !seen < nl then gap +. between else 0.)
      end else pos := e.(i)
    done;
    (s, e, !pos) in
  let cs, ce, _ = positions cols ccoll col_gap (Some (float cw)) st.justify in
  let area_w c0 c1 = if c1 > c0 then int_of_float (Float.round (ce.(c1 - 1) -. cs.(c0))) else 0 in
  (* the rows: the items' heights at their widths *)
  let widths = List.map (fun (it, (_, _, c0, c1)) -> grid_item_width o it ~area:(area_w c0 c1) ~cw ~container:st) placed in
  let heights = List.map2 (fun (it, _) (w, _, _) ->
      match it with
      | Txt _ -> item_height o it ~bw:w ~depth
      | Item (c, s) -> snd (measure_forced o c { s with margin = zero_margins } ~bw:w)) placed widths in
  let vmargins ?(of_ = cw) it = match it with
    | Txt _ -> (Some 0, Some 0)
    | Item (_, s) -> ((match s.margin.(0) with Auto -> None | l -> Some (px l ~of_)), (match s.margin.(2) with Auto -> None | l -> Some (px l ~of_))) in
  let ritems = List.map2 (fun (it, (r0, r1, _, _)) h ->
      let mt, mb = vmargins it in
      let m = float (Option.value mt ~default:0 + Option.value mb ~default:0) in
      (* (its automatic minimum: none if its overflow-y scrolls, CSS Grid
         6.6's scrollable overflow value in that axis; overflow-y: clip
         does not) *)
      let minimum = match it with
        | Item (_, s) when s.scrollable_y -> m
        | _ -> float h +. m in
      (r0, r1, (fun k -> match k with `Min | `Max -> float h +. m | `Minimum -> minimum))) placed heights in
  let rows = grid_tracks rtracks rcoll ~avail:(Option.map float ch) ~gap:row_gap ~mode:`Normal ~stretch:(stretch_of st.align_content) ritems in
  let rs, re, total = positions rows rcoll row_gap (Option.map float ch) st.align_content in
  (* the items, in their areas *)
  List.iter2 (fun ((it, (r0, r1, c0, c1)), h) (w, left, _) ->
      let area_w = area_w c0 c1 in
      let top = rs.(r0) and bottom = re.(r1 - 1) in
      let area_h = int_of_float (Float.round (bottom -. top)) in
      let mt, mb = vmargins it in
      let m = Option.value mt ~default:0 + Option.value mb ~default:0 in
      let s = match it with Item (_, s) -> Some s | Txt _ -> None in
      let align = match s with
        | Some s -> if s.align_self = "auto" then st.align_items else s.align_self
        | None -> st.align_items in
      let replaced_ = match it with Item (c, s) -> replaced o c s ~cw:0 <> None | Txt _ -> false in
      let auto_h = match s with Some s -> is_auto s.height | None -> true in
      let stretch = (align = "stretch" || (align = "normal" && not replaced_)) && auto_h && mt <> None && mb <> None in
      let pct_h = match s with
        | Some s ->
          (match s.height with
           | Len (p, pct) when pct <> 0. ->
             let v = int_of_float (p +. pct *. float area_h /. 100.) in
             let vf = int_of_float (border s 0 +. border s 2) + px s.padding.(0) ~of_:area_w + px s.padding.(2) ~of_:area_w in
             Some (if s.border_box then max v vf else max 0 v + vf)
           | _ -> None)
        | None -> None in
      (* stretched: its area's height, at least its automatic minimum
         (CSS Grid 6.6: its content's, if it spans a row whose minimum is
         auto and its overflow-y is not a scrollable one, else 0; at most its area's when its rows'
         maximums are all fixed); that height then definite, its
         children's percentages of it (Google's doodle, max-height: 100%
         in a minmax(0, 1fr) row) *)
      let auto_min =
        let range = List.init (max 0 (r1 - r0)) (fun k -> r0 + k) in
        let spans_auto_min = List.exists (fun i -> i >= Array.length rtracks || (match rtracks.(i).gmin with G_auto -> true | _ -> false)) range in
        let fixed_max = range <> [] && List.for_all (fun i -> i < Array.length rtracks && (match rtracks.(i).gmax with G_len (_, 0.) -> true | _ -> false)) range in
        match s with
        | Some s when s.scrollable_y || not spans_auto_min -> 0
        | _ -> if fixed_max then min h (area_h - m) else h in
      (* (stretched: within its max-height, then min-height, CSS Box
         Alignment 3 6.1, a percentage of its area's height; an aside's
         max-height: 420px, overflow: auto, in a taller row) *)
      let clamp v = match s with
        | None -> v
        | Some s ->
          let vf = int_of_float (border s 0 +. border s 2) + px s.padding.(0) ~of_:area_w + px s.padding.(2) ~of_:area_w in
          let to_border l = match l with
            | Len (p, pct) ->
              let v = int_of_float (p +. pct *. float area_h /. 100.) in
              Some (if s.border_box then max v vf else max 0 v + vf)
            | _ -> None in
          let v = match to_border s.max_height with Some mx -> min v mx | None -> v in
          (match to_border s.min_height with Some mn -> max v mn | None -> v) in
      let bh = match pct_h with Some v -> Some v | None -> if stretch then Some (clamp (max auto_min (area_h - m))) else None in
      let hh = Option.value bh ~default:h in
      let free = area_h - hh - m in
      let dy = match mt, mb with
        | None, None -> max 0 free / 2
        | None, Some _ -> max 0 free
        | Some _, None -> 0
        | Some _, Some _ ->
          (match align with
           | "center" -> free / 2
           | "end" | "flex-end" | "self-end" -> free
           | _ -> 0) in
      let ix = x + int_of_float (Float.round cs.(c0)) + left in
      let iy = y + int_of_float (Float.round top) + Option.value mt ~default:0 + dy in
      lay_item o it ~ix ~iy ~bw:w ?bh ~depth ()) (List.combine placed heights) widths;
  ignore re;
  (* positioned children: in their grid areas, if this container is their
     containing block; else as any box's. Its positioned descendants too
     (registered as its items were laid out): their grid-placement
     properties give their containing block, a grid area (CSS Grid §9.1),
     their static position their own *)
  let nc = Array.length cols and nr = Array.length rows in
  let line_x i = if i >= nc then ce.(nc - 1) else cs.(i) and line_y i = if i >= nr then re.(nr - 1) else rs.(i) in
  let at f v k = match v with Some i when k > 0 -> Some (f i) | _ -> None in
  let fx v = at (fun i -> x + int_of_float (Float.round (line_x i))) v nc
  and fy v = at (fun i -> y + int_of_float (Float.round (line_y i))) v nr in
  let area cst = let (cl, cr), (rt, rb) = abs_lines cst in (fx cl, fx cr, fy rt, fy rb) in
  (if st.position <> Static && o.dry = 0 then
     match o.abs with
     | l :: _ ->
       l := List.map (fun (p : pending) ->
           if p.parea = None && p.pflex = None && p.pst.position = Absolute then
             (match area p.pst with
              | (None, None, None, None) -> p
              | a -> { p with parea = Some a; pkeep = true })
           else p) !l
     | [] -> ());
  List.iter (fun (c : Dom.node) -> match Style.get o.styles c with
      | Some cst when positioned cst && cst.display <> None_ && not cst.clipped ->
        if st.position <> Static && cst.position = Absolute && o.dry = 0 then begin
          let p = { pn = c; pst = cst; sx = x; sy = y; parea = Some (area cst); pflex = None; pkeep = false;
                    pkey = (match abs_child_key o n c with Some k -> k | None -> here_key o); pnum = next_pnum o; pmarked = false } in
          match o.abs with l :: _ -> l := p :: !l | [] -> ()
        end else register_abs o c cst ~x ~y ?pkey:(abs_child_key o n c)
      | _ -> ()) (box_children o n);
  (if o.dry = 0 then
     let cnames, coff, rnames, roff = gnames in
     let serialize sizes names off =
       let buf = Buffer.create 64 in
       let add_names i = match List.nth_opt names (i - off) with
         | Some (_ :: _ as ns) when i - off >= 0 -> Buffer.add_string buf ("[" ^ String.concat " " ns ^ "] ")
         | _ -> () in
       Array.iteri (fun i v -> add_names i; Buffer.add_string buf (Printf.sprintf "%gpx " (Float.round (v *. 100.) /. 100.))) sizes;
       add_names (Array.length sizes);
       String.trim (Buffer.contents buf) in
     o.grids_ <- (n.Dom.id, (serialize cols cnames coff, serialize rows rnames roff)) :: o.grids_);
  max 0 (int_of_float (Float.ceil total))

(* ---- tables ---- *)

and table_spacing (st : Style.t) = if st.border_collapse then 0 else int_of_float st.border_spacing

(* the table's cells: (cell, style, row, column, colspan, rowspan), its row
   elements (thead's first, tfoot's last), the columns, the captions *)
and table_grid o (n : Dom.node) =
  let captions = ref [] in
  let heads = ref [] and bodies = ref [] and feet = ref [] in
  let span c a = max 1 (min 1000 (Option.value (Option.bind (Dom.attr c a) (fun v -> int_of_string_opt (String.trim v))) ~default:1)) in
  let cells_of (tr : Dom.node) =
    List.filter_map (fun (c : Dom.node) ->
        match c.kind, Style.get o.styles c with
        | Element _, Some cst when cst.display <> None_ && not (positioned cst) ->
          Some (c, cst, span c "colspan", span c "rowspan")
        | _ -> None) (Nodes.flat_children tr) in
  let add_rows target (g : Dom.node) =
    List.iter (fun (r : Dom.node) -> match r.kind, Style.get o.styles r with
        | Element _, Some rst when rst.display <> None_ -> target := (Some (r, rst), cells_of r) :: !target
        | _ -> ()) (Nodes.flat_children g) in
  let loose = ref [] in
  let flush_loose () = if !loose <> [] then (bodies := (None, List.rev !loose) :: !bodies; loose := []) in
  List.iter (fun (c : Dom.node) ->
      match c.kind, Style.get o.styles c with
      | Element _, Some cst when cst.display <> None_ && not (positioned cst) ->
        (match cst.display with
         | Table_caption -> flush_loose (); captions := (c, cst) :: !captions
         | Table_group ->
           flush_loose ();
           if Dom.is_html c "thead" then add_rows heads c
           else if Dom.is_html c "tfoot" then add_rows feet c
           else add_rows bodies c
         | Table_row -> flush_loose (); bodies := (Some (c, cst), cells_of c) :: !bodies
         | Table_column -> ()
         | _ -> loose := (c, cst, span c "colspan", span c "rowspan") :: !loose)
      | _ -> ()) (Nodes.flat_children n);
  flush_loose ();
  let rows = List.rev !heads @ List.rev !bodies @ List.rev !feet in
  let taken = Hashtbl.create 64 in
  let placed = ref [] and ncols = ref 0 in
  List.iteri (fun ri (_, cells) ->
      let col = ref 0 in
      List.iter (fun (c, cst, cs, rs) ->
          while Hashtbl.mem taken (ri, !col) do incr col done;
          for i = ri to ri + rs - 1 do for j = !col to !col + cs - 1 do Hashtbl.replace taken (i, j) () done done;
          placed := (c, cst, ri, !col, cs, rs) :: !placed;
          col := !col + cs;
          ncols := max !ncols !col) cells) rows;
  (List.rev !placed, Array.of_list (List.map fst rows), !ncols, List.rev !captions)

(* the columns' minimum and maximum widths *)
and table_columns o (cells, _, ncols, _) ~avail =
  (* (ahead, in the worker domains: the cells' intrinsic widths not known yet) *)
  ahead o (List.filter_map (fun (c, cst, _, _, _, _) ->
      if find_intrinsic o c.Dom.id = None then Some (fun o' -> ignore (intrinsic o' c cst)) else None) cells);
  let mins = Array.make (max 1 ncols) 0 and maxs = Array.make (max 1 ncols) 0 and kinds = Array.make (max 1 ncols) `Auto in
  let sizes = List.map (fun (c, cst, _, col, cs, _) ->
      let mn, mx = intrinsic o c cst in
      let given = match cst.width, avail with
        | Len (p, 0.), _ -> Some (int_of_float p + (if cst.border_box then 0 else hframe cst ~cw:0 ~margins:false))
        | Len (0., pct), Some a -> Some (int_of_float (pct *. float a /. 100.))
        | _ -> None in
      let mx = match given with Some g -> max mn g | None -> mx in
      (* (a column with a cell of a percentage width, else of a length) *)
      if cs = 1 && col < ncols then
        (match cst.width with
         | Len (_, q) when q <> 0. && avail <> None -> kinds.(col) <- `Percent
         | Len (_, 0.) when kinds.(col) = `Auto -> kinds.(col) <- `Length
         | _ -> ());
      (col, cs, mn, mx)) cells in
  List.iter (fun (col, cs, mn, mx) ->
      if cs = 1 && col < ncols then (mins.(col) <- max mins.(col) mn; maxs.(col) <- max maxs.(col) mx)) sizes;
  List.iter (fun (col, cs, mn, mx) ->
      if cs > 1 then begin
        let span = List.filter (fun k -> k < ncols) (List.init cs (fun k -> col + k)) in
        let have_min = List.fold_left (fun s k -> s + mins.(k)) 0 span in
        let have_max = List.fold_left (fun s k -> s + maxs.(k)) 0 span in
        let k = List.length span in
        (* what the spanning cell needs more: to its columns, in proportion
           to their own widths (evenly if they have none) *)
        let share arr have need =
          if k > 0 && need > have then
            List.iter (fun j ->
                arr.(j) <- arr.(j) + (if have > 0 then (need - have) * arr.(j) / have else (need - have) / k)) span in
        share mins have_min mn;
        share maxs have_max mx
      end) sizes;
  Array.iteri (fun i m -> if maxs.(i) < m then maxs.(i) <- m) mins;
  (mins, maxs, kinds)

and table o n st ~x ~y ~cw ~depth = timed "table" (fun () -> table_ o n st ~x ~y ~cw ~depth)
and table_ o (n : Dom.node) (st : Style.t) ~x ~y ~cw ~depth =
  let ((cells, row_nodes, ncols, captions) as t) = table_grid o n in
  let sp = table_spacing st in
  let cur_y = ref y in
  let lay_captions cs = List.iter (fun (c, cst) ->
      let r = block o ~bfc:{ floats = [] } c cst ~x ~y:!cur_y ~cw ~depth:(depth + 1) in
      cur_y := !cur_y + r.mt + r.h + r.mb) cs in
  let below, above = List.partition (fun (_, (cst : Style.t)) -> cst.caption_bottom) captions in
  lay_captions above;
  if ncols = 0 then (lay_captions below; !cur_y - y)
  else begin
    let fixed = fixed_table st in
    let mins, maxs, kinds =
      if fixed then ([||], [||], [||]) else table_columns o t ~avail:(Some cw) in
    let avail = cw - sp * (ncols + 1) in
    let sum a = Array.fold_left ( + ) 0 a in
    (* CSS Tables 3, 10.5.2 (distributing the width to the columns): the
       room goes first to the columns of a percentage, from their minimum
       width to their given one, then to those of a length, then to the
       others, up to their content's; what is left, to the others alone,
       in proportion to their content (none: to those of a length, else
       of a percentage). Gmail's message window: its title's column, its
       buttons' of 60 px, shared it *)
    let upto l = Array.mapi (fun i mn -> if List.mem kinds.(i) l then maxs.(i) else mn) mins in
    let between a b =
      let f = float (avail - sum a) /. float (max 1 (sum b - sum a)) in
      Array.mapi (fun i v -> v + int_of_float (f *. float (b.(i) - v))) a in
    let g1 = upto [ `Percent ] in
    let g2 = upto [ `Percent; `Length ] in
    let widths =
      if fixed then fixed_columns t ~avail:(Some avail)
      else if sum mins >= avail then mins
      else if sum g1 >= avail then between mins g1
      else if sum g2 >= avail then between g1 g2
      else if sum maxs > avail then between g2 maxs
      else begin
        let extra = avail - sum maxs in
        let share = List.fold_left (fun found k ->
            if found <> None then found
            else
              let t = ref 0 in
              Array.iteri (fun i m -> if kinds.(i) = k then t := !t + m) maxs;
              if !t > 0 then Some (k, !t) else None) None [ `Auto; `Length; `Percent ] in
        match share with
        | Some (k, total) -> Array.mapi (fun i m -> if kinds.(i) = k then m + extra * m / total else m) maxs
        | None -> Array.map (fun m -> m + extra / ncols) maxs
      end in
    let col_x = Array.make (ncols + 1) (x + sp) in
    for i = 1 to ncols do col_x.(i) <- col_x.(i - 1) + widths.(i - 1) + sp done;
    let span_w col cs = col_x.(min ncols (col + cs)) - col_x.(col) - sp in
    let nrows = max 1 (Array.length row_nodes) in
    let heights = Array.make nrows 0 in
    (* (ahead, in the worker domains: the cells' heights not known yet) *)
    ahead o (List.filter_map (fun (c, cst, _, col, cs, _) ->
        let w = span_w col cs in
        if find_measure o (c.Dom.id, w, Option.value o.cbh ~default:(-1)) = None
        then Some (fun o' -> ignore (measure_forced o' c cst ~bw:w)) else None) cells);
    let measured = List.map (fun (c, cst, r, col, cs, rs) ->
        let w = span_w col cs in
        let _, h = measure_forced o c cst ~bw:w in
        if rs = 1 && r < nrows then heights.(r) <- max heights.(r) h;
        (c, cst, r, col, rs, w, h)) cells in
    List.iter (fun (_, _, r, _, rs, _, h) ->
        if rs > 1 && r < nrows then begin
          let last = min (nrows - 1) (r + rs - 1) in
          let have = ref (sp * (last - r)) in
          for i = r to last do have := !have + heights.(i) done;
          if h > !have then heights.(last) <- heights.(last) + h - !have
        end) measured;
    let row_y = Array.make (nrows + 1) (!cur_y + sp) in
    for i = 1 to nrows do row_y.(i) <- row_y.(i - 1) + heights.(i - 1) + sp done;
    (* the row groups' backgrounds (thead, tbody, tfoot: each over its
       rows), then the rows', under the cells (CSS 2.1 17.5.1's layers);
       translucent as given (a stripe of rgba(255,255,255,.03) on a dark
       page was opaque white: sql.js's results) *)
    let group_of i = match row_nodes.(i) with
      | Some ((r : Dom.node), _) ->
        (match r.parent with
         | Some g when g != n ->
           (match Style.get o.styles g with Some gst when gst.display = Table_group -> Some (g, gst) | _ -> None)
         | _ -> None)
      | None -> None in
    let nr = Array.length row_nodes in
    let i = ref 0 in
    while !i < nr do
      match group_of !i with
      | Some (g, (gst : Style.t)) ->
        let j = ref (!i + 1) in
        while !j < nr && (match group_of !j with Some (g', _) -> g' == g | None -> false) do incr j done;
        if visible_color gst.background && gst.visible && not gst.transparent then
          emit o (Fill { x = x + sp; y = row_y.(!i); w = col_x.(ncols) - x - 2 * sp;
                         h = row_y.(!j - 1) + heights.(!j - 1) - row_y.(!i); color = bg_color (shown_bg gst) });
        i := !j
      | None -> incr i
    done;
    Array.iteri (fun i r -> match r with
        | Some (_, (rst : Style.t)) when visible_color rst.background && rst.visible && not rst.transparent ->
          emit o (Fill { x = x + sp; y = row_y.(i); w = col_x.(ncols) - x - 2 * sp; h = heights.(i);
                         color = bg_color (shown_bg rst) })
        | _ -> ()) row_nodes;
    List.iter (fun (c, cst, r, col, rs, w, h) ->
        if r < nrows then begin
          let last = min nrows (r + rs) in
          let rh = row_y.(last) - row_y.(r) - sp in
          let valign = match cst.vertical_align with
            | "middle" -> max 0 ((rh - h) / 2)
            | "bottom" -> max 0 (rh - h)
            | _ -> 0 in
          (* (measuring: the cells' sizes are all that counts) *)
          if o.dry = 0 then
            ignore (block o ~force_w:w ~force_h:rh ~valign ~bfc:{ floats = [] } c cst ~x:col_x.(col) ~y:row_y.(r)
                      ~cw:w ~depth:(depth + 1))
        end) measured;
    cur_y := row_y.(nrows);
    lay_captions below;
    !cur_y - y
  end

(* ---- the page ---- *)

(* a page's measurements, kept from one layout to the next (incremental
   layout): an element's sizes at a width, its intrinsic widths; dropped
   for elements whose subtree changed: a style that is not the one it was
   (the incremental cascade keeps those it did not change), a node the
   scripts changed in it *)
type cache = {
  c_measures : measures;
  c_intrinsics : (int, int * int) Hashtbl.t;
  c_svgs : (int, svg_kept) Hashtbl.t;                 (* its inline svgs' pictures *)
  c_svg_was : (string, string) Hashtbl.t;             (* ... each one's element's before it: shown till it is decoded *)
  mutable c_styles : Style.styles option;
  mutable c_size : int * int;
  c_pics : (string, (int * int) option) Hashtbl.t;    (* the pictures' sizes they were measured with *)
  mutable c_boxes : (int, recorded) Hashtbl.t;         (* the last layout's boxes (incremental layout) *)
  mutable c_dirty : (int, unit) Hashtbl.t option;      (* the elements whose subtree changed since (None: all) *)
  c_shapes : (int, int) Hashtbl.t;   (* each node's shape when laid out: its children's ids (an element), its length (a text) *)
  c_font_keys : (int, string) Hashtbl.t;   (* each element's font when laid out: a web font arrived, those whose font is another changed *)
  mutable c_mutations : int;         (* Dom.mutations then: the shapes are looked at only if it moved *)
  mutable c_font_gen : int;          (* Fonts.web_gen then: the fonts, only for restyled elements if it did not *)
  (* the tree as the last walk of all of it found it (Dom.mutations then,
     in c_nodes_at): its nodes by id, its imgs, whether an SVG <use> is in
     it. The same tree, the same fonts: the nodes that may be dirty looked
     at alone (prepare_cache) *)
  c_nodes : (int, Dom.node) Hashtbl.t;
  mutable c_nodes_at : int;
  mutable c_imgs : Dom.node list;
  mutable c_uses : Dom.node list;   (* its SVG <use>s *)
  mutable c_added : int;            (* nodes the tree's changes added to c_nodes since the last walk of all *)
  mutable c_lost_gen : int;         (* Dom.lost_gen then *)
}

(* a node's shape: what changes when nodes are inserted in it or removed
   from it, or text added to it, by whoever did (the parser's appends are
   in no change list) *)
let shape (n : Dom.node) =
  match n.kind with
  | Dom.Text { data } -> String.length data
  | _ -> Hashtbl.hash (List.map (fun (k : Dom.node) -> k.id) (Nodes.flat_children n))

let new_cache () = { c_measures = Hashtbl.create 1024; c_intrinsics = Hashtbl.create 1024; c_svgs = Hashtbl.create 16; c_svg_was = Hashtbl.create 4; c_styles = None; c_size = (0, 0);
                     c_pics = Hashtbl.create 64; c_boxes = Hashtbl.create 1; c_dirty = None;
                     c_shapes = Hashtbl.create 1024; c_font_keys = Hashtbl.create 1024; c_mutations = -1; c_font_gen = -1;
                     c_nodes = Hashtbl.create 1024; c_nodes_at = -1; c_imgs = []; c_uses = []; c_added = 0; c_lost_gen = -1 }

let reset_cache c =
  Hashtbl.reset c.c_measures; Hashtbl.reset c.c_intrinsics; Hashtbl.iter (fun _ k -> k.s_clean <- false) c.c_svgs; Hashtbl.reset c.c_pics; c.c_styles <- None;
  c.c_boxes <- Hashtbl.create 1; c.c_dirty <- None; Hashtbl.reset c.c_shapes; Hashtbl.reset c.c_font_keys;
  c.c_mutations <- -1; c.c_font_gen <- -1;
  Hashtbl.reset c.c_nodes; c.c_nodes_at <- -1; c.c_imgs <- []; c.c_uses <- []; c.c_added <- 0; c.c_lost_gen <- -1

(* the last layout's kept measurements: [changed], the nodes the scripts
   changed (None: anything may have) *)
(* (ARIADNE_DEBUG) why elements were dirty: a style unequal (by its
   first unequal field's index), the scripts' change, a picture, a shadow
   host's slotting *)
let dirty_why : (string, int ref) Hashtbl.t = Hashtbl.create 16
let dirty_note k = match Hashtbl.find_opt dirty_why k with Some r -> incr r | None -> Hashtbl.replace dirty_why k (ref 1)
let take_dirty_why () =
  let l = Hashtbl.fold (fun k r acc -> (k, !r) :: acc) dirty_why [] |> List.sort (fun (_, a) (_, b) -> compare b a) in
  Hashtbl.reset dirty_why;
  String.concat ", " (List.filteri (fun i _ -> i < 12) l |> List.map (fun (k, n) -> Printf.sprintf "%s %d" k n))
let first_unequal_field (a : Style.t) (b : Style.t) =
  let a = Obj.repr a and b = Obj.repr b in
  let rec go i = if i >= Obj.size a then "?" else
      if (try Obj.field a i = Obj.field b i with Invalid_argument _ -> false) then go (i + 1)
      else "field " ^ string_of_int i in
  go 0

(* the dirty elements' measures and intrinsic widths dropped: by them, when
   they are fewer than the entries; else the tables walked *)
let forget dirty c =
  let drop : 'v. (int, 'v) Hashtbl.t -> unit = fun t ->
    if Hashtbl.length dirty < Hashtbl.length t then Hashtbl.iter (fun id () -> Hashtbl.remove t id) dirty
    else Hashtbl.filter_map_inplace (fun id v -> if Hashtbl.mem dirty id then None else Some v) t in
  drop c.c_measures; drop c.c_intrinsics

let prepare_cache ?(tracked = false) c ~image ~width ~height (styles : Style.styles) (doc : Dom.node) (changed : (int, unit) Hashtbl.t option) =
  (* a picture whose size arrived (or changed) since: its element changed *)
  (* (its source as the layout picks it: a srcset's, a picture's, the src;
     each source looked at once, for all the imgs that show it) *)
  let looked = Hashtbl.create 64 in
  if bound_on then Hashtbl.reset bound_own;
  (* (the tree as it was, no web font since: an animation's frames; the
     nodes' shapes not looked at, nor the fonts of elements whose style is
     the same. Walking them took two thirds of this, on every layout) *)
  let mutations = Atomic.get Dom.mutations and font_gen = Fonts.locked (fun () -> !Fonts.web_gen) in
  (* (the parents in this document that lost a child since: taken now,
     whatever the way the dirty nodes are found below; none if the tree
     did not change, not looked for then) *)
  let lost_gen = Atomic.get Dom.lost_gen in
  let lost = if c.c_mutations = mutations then [] else
    let rec root (n : Dom.node) = match n.parent with Some p -> root p | None -> (match n.host with Some h -> root h | None -> n) in
    Dom.take_lost doc (fun p -> root p == doc) in
  let tree_same = c.c_mutations = mutations and fonts_same = c.c_font_gen = font_gen in
  (* (an img whose box its picture's size does not decide: both its width
     and height attributes, or a width and a height in absolute lengths or
     an aspect-ratio of its own in CSS; its picture's arrival changes what
     is painted, not the layout: the frame that left it out is not kept.
     Repubblica's: each one arriving relaid its 60 ancestors, 140 ms) *)
  let sized (n : Dom.node) =
    let num k = Option.bind (Dom.attr n k) (fun v -> float_of_string_opt (String.trim v)) in
    (match num "width", num "height" with Some w, Some h -> w > 0. && h > 0. | _ -> false)
    || (match Style.get styles n with
        | Some st -> not (is_auto st.width) && ((match st.height with Len (_, 0.) -> true | _ -> false)
                                                || (st.aspect > 0. && not st.aspect_auto))
        | None -> false) in
  let pic_changed (n : Dom.node) = timed "prepare_pics" @@ fun () ->
    Dom.is_html n "img" && (match img_source ~vw:width ~vh:height n with
        | Some src ->
          (match Hashtbl.find_opt looked src with
           | Some changed -> changed && not (sized n)
           | None ->
             let now = image src in
             let was = Hashtbl.find_opt c.c_pics src in
             Hashtbl.replace c.c_pics src now;
             let changed = was <> Some now in
             Hashtbl.replace looked src changed;
             changed && not (sized n))
        | None -> false) in
  (* an element's font, and its ::before's and ::after's (their text is
     in its lines: an icon font's glyph, Divi's menu bar's ETmodules 'a'):
     a web font that arrived since changes one (its text measured anew) *)
  let refont (n : Dom.node) st = timed "prepare_fonts" @@ fun () ->
    let pseudo which = match Style.pseudo styles n which with
      | Some (ps, _) -> " " ^ which ^ ":" ^ (Metrics.font ps).Fonts.key
      | None -> "" in
    let k = (Metrics.font st).Fonts.key ^ pseudo "before" ^ pseudo "after" in
    let was = Hashtbl.find_opt c.c_font_keys n.id in
    Hashtbl.replace c.c_font_keys n.id k;
    was <> None && was <> Some k in
  (* (the tree's nodes, imgs and <use>s, as this walk finds them) *)
  let nodes_seen = ref false in
  let see (n : Dom.node) =
    if not !nodes_seen then (nodes_seen := true; Hashtbl.reset c.c_nodes; c.c_imgs <- []; c.c_uses <- []; c.c_added <- 0);
    Hashtbl.replace c.c_nodes n.id n;
    if Dom.is_html n "img" then c.c_imgs <- n :: c.c_imgs
    else if (match n.kind with Dom.Element _ -> Dom.name n = "use" | _ -> false) then c.c_uses <- n :: c.c_uses in
  (* a node dirty, its ancestors (a shadow root's: its host) with it *)
  let rec up dirty (x : Dom.node) =
    if not (Hashtbl.mem dirty x.id) then begin
      Hashtbl.replace dirty x.id ();
      match (match x.parent with Some p -> Some p | None -> x.host) with Some p -> up dirty p | None -> ()
    end in
  (* SVG <use>s: one draws what it refers to, elsewhere in the document:
     dirty if that or anything in it is (or it refers elsewhere, or to
     nothing); it was dirty always, its ancestors with it: Repubblica's
     icons, a chain of 60 laid out again at each layout. (Uses within
     what another refers to: again, till none changes) *)
  let uses_pass dirty =
    let rec pass k =
      let again = ref false in
      List.iter (fun (u : Dom.node) ->
          if not (Hashtbl.mem dirty u.id) then begin
            let bad = match Svg.target u with
              | None -> true
              | Some t ->
                let found = ref false in
                Nodes.flat_walk t ~enter:(fun x -> if Hashtbl.mem dirty x.id then found := true; not !found) ~leave:ignore;
                !found in
            if bad then (if prof_on then dirty_note "use"; if bound_on then Hashtbl.replace bound_own u.id (); up dirty u; again := true)
          end) c.c_uses;
      if !again && k < 8 then pass (k + 1) in
    pass 0 in
  (* an element's own state: as it was laid out (its style the same, the
     scripts not changed it, its picture, its font) *)
  (* its ::before and ::after as they were too, their styles and their
     text: a pseudo-element's own change (YouTube's drawer's ::after, made
     position: fixed when it opens) leaves its element's style the same, and
     its box's record was replayed without it *)
  let pseudos_same prev (n : Dom.node) =
    let same = List.for_all (fun w -> match Style.pseudo prev n w, Style.pseudo styles n w with
        | None, None -> true
        | Some (a, ta), Some (b, tb) -> ta = tb && Style.equal_but_custom a b
        | _ -> false) [ "before"; "after" ] in
    if not same && prof_on then dirty_note "pseudo-element";
    same in
  (* a dirty element's ::before and ::after, if it has them: their boxes
     are measured under their own ids (an inline-block's transform kept
     with its measure: a spinner's frames stayed the first) *)
  let dirty_pseudos dirty (n : Dom.node) =
    List.iter (fun w -> if Style.pseudo styles n w <> None then Hashtbl.replace dirty (Dom.generated_id n w) ()) [ "before"; "after" ] in
  let own_clean prev (n : Dom.node) =
    match n.kind with
    | Dom.Element _ ->
      let same_style = (match Style.get prev n, Style.get styles n with
        | Some a, Some b ->
          let eq = Style.equal_but_custom a b in
          if not eq && prof_on then dirty_note ("style " ^ first_unequal_field a b);
          eq
        | None, None -> true
        | _ -> if prof_on then dirty_note "style gained or lost"; false) && pseudos_same prev n in
      let ch = match changed with Some c -> Hashtbl.mem c n.id | None -> true in
      if ch && prof_on then dirty_note "changed";
      let pic = same_style && not ch && pic_changed n in
      if pic && prof_on then dirty_note "picture";
      let fnt = not (fonts_same && same_style) && (match Style.get styles n with Some st -> refont n st | None -> false) in
      if fnt && same_style && prof_on then dirty_note "font";
      same_style && not ch && not pic && not fnt
    | _ -> not (match changed with Some c -> Hashtbl.mem c n.id | None -> true) in
  (match c.c_styles, changed with
  (* the same tree and fonts, no shadow tree, no <use>; these styles made
     from the last layout's: the elements restyled, the scripts' changed
     nodes, the imgs looked at alone, a dirty one's ancestors dirty with it
     (what the walk of all finds). The walk of every node took 5 ms of
     each of radio24's layouts, 400 a minute (mynos-3a9g.89) *)
  | Some prev, Some changed_ids when c.c_size = (width, height) && tree_same && fonts_same
                                && c.c_nodes_at = mutations && Hashtbl.length Nodes.shadows = 0
                                && (styles == prev || (match styles.touched with Some (g, _) -> g = prev.gen | None -> false)) ->
    let dirty = Hashtbl.create 64 in
    let look (n : Dom.node) =
      if (if bound_on then (let oc = own_clean prev n in if not oc then Hashtbl.replace bound_own n.id (); not (Hashtbl.mem dirty n.id) && not oc)
          else not (Hashtbl.mem dirty n.id) && not (own_clean prev n)) then begin
        up dirty n;
        (* (its ::before's and ::after's boxes too: measured under their own
           ids, an inline-block's transform kept with its measure) *)
        dirty_pseudos dirty n;
        (* (display: none now, or its styles gone: its subtree's as well) *)
        (match Style.get styles n with
         | Some st when st.display <> None_ -> ()
         | _ -> Nodes.flat_walk n ~enter:(fun x -> Hashtbl.replace dirty x.id (); true) ~leave:ignore)
      end in
    (match styles.touched with Some (_, l) when styles != prev -> List.iter look l | _ -> ());
    Hashtbl.iter (fun id () -> match Hashtbl.find_opt c.c_nodes id with Some n -> look n | None -> ()) changed_ids;
    List.iter look c.c_imgs;
    uses_pass dirty;
    forget dirty c;
    Hashtbl.iter (fun id k -> if Hashtbl.mem dirty id then k.s_clean <- false) c.c_svgs;
    c.c_dirty <- Some dirty
  (* the tree changed, all of it by the scripts ([tracked]: the page
     parsed, its changes in their list, an insertion's parent and a removal's
     among them): the nodes new since found under the changed ones, added to
     the table; the rest as above, the changed nodes and the restyled looked
     at alone. The walk of every node to find what changed took 7-8 ms of
     each forced layout on a page of 9000 elements (mynos-3a9g.89.8). A
     walk of all again once a quarter of the table is new (removed nodes
     stay in it till then) *)
  | Some prev, Some changed_ids when tracked && not tree_same && c.c_size = (width, height) && fonts_same
                                && c.c_nodes_at = c.c_mutations && Hashtbl.length Nodes.shadows = 0
                                && c.c_added <= Hashtbl.length c.c_nodes / 4 && lost_gen = c.c_lost_gen
                                && (styles == prev || (match styles.touched with Some (g, _) -> g = prev.gen | None -> false)) ->
    let dirty = Hashtbl.create 64 in
    let look (n : Dom.node) =
      if (if bound_on then (let oc = own_clean prev n in if not oc then Hashtbl.replace bound_own n.id (); not (Hashtbl.mem dirty n.id) && not oc)
          else not (Hashtbl.mem dirty n.id) && not (own_clean prev n)) then begin
        up dirty n;
        (* (its ::before's and ::after's boxes too: measured under their own
           ids, an inline-block's transform kept with its measure) *)
        dirty_pseudos dirty n;
        (match Style.get styles n with
         | Some st when st.display <> None_ -> ()
         | _ -> Nodes.flat_walk n ~enter:(fun x -> Hashtbl.replace dirty x.id (); true) ~leave:ignore)
      end in
    let fresh = ref [] in
    Hashtbl.iter (fun id () -> match Hashtbl.find_opt c.c_nodes id with
        | Some n ->
          List.iter (fun (k : Dom.node) -> if not (Hashtbl.mem c.c_nodes k.id) then fresh := k :: !fresh) (Dom.children n);
          Hashtbl.replace c.c_shapes id (shape n)
        | None -> ()) changed_ids;
    List.iter (fun (k : Dom.node) ->
        Nodes.flat_walk k ~leave:ignore ~enter:(fun x ->
            Hashtbl.replace c.c_nodes x.id x; c.c_added <- c.c_added + 1;
            if Dom.is_html x "img" then c.c_imgs <- x :: c.c_imgs
            else if (match x.kind with Dom.Element _ -> Dom.name x = "use" | _ -> false) then c.c_uses <- x :: c.c_uses;
            Hashtbl.replace c.c_shapes x.id (shape x);
            true)) !fresh;
    (match styles.touched with Some (_, l) when styles != prev -> List.iter look l | _ -> ());
    Hashtbl.iter (fun id () -> match Hashtbl.find_opt c.c_nodes id with Some n -> look n | None -> ()) changed_ids;
    List.iter look !fresh;
    List.iter (fun (p : Dom.node) -> if bound_on then Hashtbl.replace bound_own p.id (); up dirty p; Hashtbl.replace c.c_shapes p.id (shape p)) lost;
    List.iter look c.c_imgs;
    uses_pass dirty;
    forget dirty c;
    Hashtbl.iter (fun id k -> if Hashtbl.mem dirty id then k.s_clean <- false) c.c_svgs;
    c.c_dirty <- Some dirty;
    c.c_nodes_at <- mutations
  | Some prev, Some changed when c.c_size = (width, height) ->
    let dirty = Hashtbl.create 64 in
    (* a node's subtree is clean if its style is the one it was, the
       scripts did not change it, and its children are clean *)
    (* [force]: within a shadow host whose own children changed (their
       slotting may have: a slot shows other nodes, though none of its own
       changed), dirty *)
    let rec clean ?(force = false) (n : Dom.node) =
      see n;
      let force = force || (n.shadow <> None && (Hashtbl.mem changed n.id
                                                 || List.exists (fun (k : Dom.node) -> Hashtbl.mem changed k.id) (Dom.children n))) in
      let kids = List.fold_left (fun ok k -> clean ~force k && ok) true (Nodes.flat_children n) in
      let own = match n.kind with
        (* (an SVG <use>: by what it refers to, after the walk) *)
        | Dom.Element _ ->
          let same_style = (match Style.get prev n, Style.get styles n with
           (* the same style, or an equal one (a cascade made anew, after a
              sheet a script added: most elements' values are the ones they
              were, and their measures stand) *)
           | Some a, Some b ->
             (* (custom properties apart: the layout reads none, their
                values are in the others, var() substituted; a variable a
                script set on the root changes every element's) *)
             let eq = Style.equal_but_custom a b in
             if not eq && prof_on then dirty_note ("style " ^ first_unequal_field a b);
             eq
           | None, None -> true
           | _ -> if prof_on then dirty_note "style gained or lost"; false) && pseudos_same prev n in
          let ch = Hashtbl.mem changed n.id in
          if ch && prof_on then dirty_note "changed";
          let reshaped = not tree_same && begin
              let sh = shape n in
              let r = Hashtbl.find_opt c.c_shapes n.id <> Some sh in
              Hashtbl.replace c.c_shapes n.id sh; r end in
          if reshaped && not ch && prof_on then dirty_note "reshaped";
          let ch = ch || reshaped in
          let pic = same_style && not ch && pic_changed n in
          if pic && prof_on then dirty_note "picture";
          let fnt = not (fonts_same && same_style) && (match Style.get styles n with Some st -> refont n st | None -> false) in
          if fnt && same_style && prof_on then dirty_note "font";
          same_style && not ch && not pic && not fnt
        | _ ->
          let reshaped = not tree_same && begin
              let sh = shape n in
              let r = Hashtbl.find_opt c.c_shapes n.id <> Some sh in
              Hashtbl.replace c.c_shapes n.id sh; r end in
          not (Hashtbl.mem changed n.id) && not reshaped in
      if force && prof_on then dirty_note "shadow";
      if (not kids) && own && not force && prof_on then dirty_note "a child's";
      let ok = own && kids && not force in
      if bound_on && (not own || force) then Hashtbl.replace bound_own n.id ();
      if not ok then begin
        Hashtbl.replace dirty n.id ();
        (match n.kind with
         | Dom.Element _ -> dirty_pseudos dirty n
         | _ -> ())
      end;
      ok in
    ignore (clean doc);
    uses_pass dirty;
    forget dirty c;
    Hashtbl.iter (fun id k -> if Hashtbl.mem dirty id then k.s_clean <- false) c.c_svgs;
    c.c_dirty <- Some dirty
  | _ ->
    if prof_on then dirty_note (match c.c_styles, changed with
        | None, _ -> "all: first layout" | _, None -> "all: no change list" | _ -> "all: another size");
    reset_cache c;
    let rec walk (n : Dom.node) =
      see n;
      ignore (pic_changed n);
      (match Style.get styles n with Some st -> ignore (refont n st) | None -> ());
      Hashtbl.replace c.c_shapes n.id (shape n);
      List.iter walk (Nodes.flat_children n) in
    walk doc);
  (* the boxes recorded, kept from layout to layout as the measures are:
     a dirty one's record dropped (its subtree changed, or its style, its
     picture, its font), the others standing till their box is laid out
     again. Only the last layout's kept, a box replayed kept its own record
     and lost its descendants': the next change within it had them all
     laid out anew (YouTube's ytd-app, 90 boxes a forced layout, 22 ms on
     AArch64; mynos-x90v). The nodes gone, theirs dropped at a walk of all *)
  if bound_on then begin
    Hashtbl.reset bound_was;
    (match c.c_dirty with
     | Some d -> Hashtbl.iter (fun id () -> match Hashtbl.find_opt c.c_boxes id with
         | Some r -> Hashtbl.replace bound_was id r | None -> ()) d
     | None -> ())
  end;
  (match c.c_dirty with
   | Some d -> Hashtbl.iter (fun id () -> Hashtbl.remove c.c_boxes id) d
   | None -> Hashtbl.reset c.c_boxes);
  if !nodes_seen then Hashtbl.filter_map_inplace (fun id r -> if Hashtbl.mem c.c_nodes id then Some r else None) c.c_boxes;
  (* (read before the walk: a change meanwhile is seen next time) *)
  c.c_mutations <- mutations; c.c_font_gen <- font_gen; c.c_lost_gen <- lost_gen;
  if !nodes_seen then c.c_nodes_at <- mutations

(* an item's opacity in the dump, if it has one *)
let op_note op = if op >= 255 then "" else Printf.sprintf " op %d" op

(* [deep]: a group's items too, indented under it, and the top ones'
   painting order keys if kept (keep_keys: the last layout's) (ARIADNE_DUMP's) *)
let dump ?(deep = false) p =
  let b = Buffer.create 4096 in
  let ind = ref "" in
  let keys = !last_keys in
  let top = ref 0 in
  let rec items arr = Array.iter (fun it ->
      if deep && !ind = "" && Array.length keys = Array.length p.items && !top < Array.length keys then begin
        let z, ok = keys.(!top) in
        Printf.bprintf b "[%s | %s] " (String.concat ";" (List.map (fun (l, z) -> Printf.sprintf "%d,%d" l z) z))
          (String.concat "." (List.map (fun k -> if k >= unit_base / 2 then Printf.sprintf "U%d" (k - unit_base) else string_of_int k) ok))
      end;
      if !ind = "" then incr top;
      Buffer.add_string b !ind; match it with
      | Fill { x; y; w; h; color } ->
        Printf.bprintf b "fill %d,%d %dx%d #%06x%s\n" x y w h (Argb.rgb color)
          (if Argb.alpha color = 0 then "" else Printf.sprintf "/%02x" (Argb.alpha color))
      | Text { x; y; s; color; font } ->
        Printf.bprintf b "text %d,%d %s #%06x%s %s\n" x y font.key (Argb.rgb color)
          (if Argb.alpha color = 0 then "" else Printf.sprintf "/%02x" (Argb.alpha color)) s
      | Image { x; y; w; h; src; op; _ } ->
        (* a data: URL (an inline svg's): its type and length *)
        let src = if String.starts_with ~prefix:"data:" src then
            Printf.sprintf "%s (%d bytes)" (List.hd (String.split_on_char ';' (List.hd (String.split_on_char ',' src))))
              (String.length src - if String.starts_with ~prefix:Svg.inline_prefix src then String.length ";inline" else 0)
          else src in
        Printf.bprintf b "image %d,%d %dx%d %s%s\n" x y w h src (op_note op)
      | Control { x; y; w; h; node; paint; _ } ->
        let sh = Forms.shown node in
        Printf.bprintf b "control %d,%d %dx%d %s%s%s\n" x y w h (Dom.name node)
          (if paint then " " ^ sh.text else "")
          (match sh.mark with `Check -> " [x]" | `Dot -> " (o)" | `None -> "")
      | Gradient { x; y; w; h; g; op; _ } ->
        Printf.bprintf b "gradient %d,%d %dx%d %.0fdeg %s%s\n" x y w h g.angle
          (String.concat " " (List.map (fun (c, p) -> Printf.sprintf "#%s%s" (Argb.to_hex c) (match p with
               | Some (Style.Len (a, q)) -> Printf.sprintf "@%g+%g%%" a q | _ -> "")) g.stops)) (op_note op)
      | Frame { x; y; w; h; node; _ } ->
        Printf.bprintf b "frame %d,%d %dx%d %s\n" x y w h
          (match Dom.attr node "src" with Some u -> u | None -> if Dom.attr node "srcdoc" <> None then "srcdoc" else "about:blank")
      | Bg { x; y; w; h; layer; tint; op; _ } ->
        Printf.bprintf b "%s %d,%d %dx%d %s%s\n" (if tint = None then "bg" else "mask") x y w h
          (Option.value layer.image ~default:"") (op_note op)
      | Group { m; items = items_; gx; gy; gw; gh; round; alpha; layer; _ } ->
        Printf.bprintf b "group %d,%d %dx%d matrix(%s) %d items%s%s%s\n" gx gy gw gh
          (String.concat "," (Array.to_list (Array.map (Printf.sprintf "%.3g") m))) (Array.length items_)
          (match round with Some rr -> Printf.sprintf " round %d,%d %dx%d" rr.rx rr.ry rr.rw rr.rh | None -> "")
          (if alpha < 255 then Printf.sprintf " alpha %d" alpha else "") (if layer <> no_layer then " layer" else "");
        if deep then begin
          let saved = !ind in
          ind := saved ^ "  "; items items_; ind := saved
        end
      | Round { x; y; w; h; r; hole; color; sides; _ } ->
        Printf.bprintf b "round %d,%d %dx%d r(%s)%s #%06x%s%s\n" x y w h
          (String.concat "," (Array.to_list (Array.map (Printf.sprintf "%g") r)))
          (match hole with Some hh -> Printf.sprintf " hole %d,%d %dx%d" hh.rx hh.ry hh.rw hh.rh | None -> "")
          (Argb.rgb color)
          (if Argb.alpha color = 0 || Argb.is_none color then "" else Printf.sprintf "/%02x" (Argb.alpha color))
          (match sides with
           | Some a -> " sides " ^ String.concat "," (Array.to_list (Array.map (fun c -> if Argb.is_none c then "-" else Printf.sprintf "#%06x" (Argb.rgb c)) a))
           | None -> "")) arr in
  items p.items;
  Array.iter (fun l -> Printf.bprintf b "link %d,%d %dx%d %s\n" l.lx l.ly l.lw l.lh l.href) p.links;
  Printf.bprintf b "height %d\n" p.height;
  Buffer.contents b

(* the last layout's phases and their times (ms), in reverse: for
   benches and slow-layout traces; [phase_clock] Unix's time where the
   program has it (the core has no Unix) *)
let phase_clock : (unit -> float) ref = ref Sys.time
let phases : (string * float) list ref = ref []
(* how many layouts so far, of any document (Scripts' run epoch) *)
let layouts = Atomic.make 0
let rec layout ?(image = fun _ -> None) ?natural ?cache ?changed ?tracked ?(scroll_of = fun _ -> (0, 0)) ~width ~height (styles : Style.styles) (doc : Dom.node) =
  Atomic.incr layouts;
  let bound_t0 = if bound_on then (Hashtbl.reset bound_boxes; bound_stack := []; !bound_clock ()) else 0. in
  let ph_t = ref (!phase_clock ()) in phases := [];
  let ph n = let t = !phase_clock () in phases := (n, (t -. !ph_t) *. 1000.) :: !phases; ph_t := t in
  let fonts0 = Fonts.locked (fun () -> !Fonts.web_gen) in
  (* (ARIADNE_LAYOUT_CHECK: the pictures' sizes as this layout saw them,
     for the whole one it is compared with: one arriving between the two
     is no difference) *)
  let image = if checking && cache <> None then begin
      let seen = Hashtbl.create 64 in
      fun u -> match Hashtbl.find_opt seen u with Some v -> v | None -> let v = image u in Hashtbl.replace seen u v; v
    end else image in
  let measures, intrinsics, svgs, svg_was, replay, dirty = match cache with
    | Some c ->
      prepare_cache ?tracked c ~image ~width ~height styles doc changed;
      c.c_styles <- Some styles; c.c_size <- (width, height);
      (c.c_measures, c.c_intrinsics, c.c_svgs, c.c_svg_was, (if replaying then c.c_boxes else Hashtbl.create 1), c.c_dirty)
    | None -> (Hashtbl.create 1024, Hashtbl.create 1024, Hashtbl.create 16, Hashtbl.create 1, Hashtbl.create 1, None) in
  let o = { items_ = Buf.create (); links_ = Buf.create (); hits_ = Buf.create (); frags_ = Buf.create ();
            anchors_ = []; styles;
            vw = width; vh = height; dry = 0; clamp = None; firstbl = -1; lastbl = -1; item_bl = false; clip = None; cbh = Some height; op = 255; measures;
            intrinsics; abs = [ ref [] ]; image;
            natural = (match natural with Some f -> f | None -> fun u -> Option.map natural_of_size (image u)); unsized_ = []; grids_ = []; grid_names = ([], 0, [], 0); caller = None;
            svgs; svg_was; replay; dirty; recorded_ = (match cache with Some _ when replaying && keep_boxes -> replay | _ -> Hashtbl.create (if cache = None then 1 else 256)); sealed_i = []; sealed_h = []; sealed_f = []; scroll_of; scrollers_ = [];
            zkey = []; zctx = []; zkeys_ = Buf.create (); oprefix = []; oseq = 0; absn = 0; nsticky = 0; okeys_ = Buf.create (); item_keys = Hashtbl.create 64 } in
  ph "prepare";
  let root = Dom.find (fun n -> Dom.is_html n "html") doc in
  let total =
    match root with
    | Some html ->
      (match Style.get styles html with
       | Some st when st.display <> None_ ->
         let m0 = mark o in
         let r = block o ~bfc:{ floats = [] } html st ~x:0 ~y:0 ~cw:width ~depth:0 in
         (* the margins that collapsed out through the root: from the canvas's top *)
         translate o m0 0 (max 0 r.mt);
         max 0 r.mt + r.h + max 0 r.mb
       | _ -> 0)
    | None -> 0 in
  (* the initial containing block's absolutely positioned boxes *)
  (* (fixed boxes inside them join the list as they are laid out: laid
     out in turn, till none is left) *)
  (* (a fixed box's: the viewport (CSS 2 §10.1), at the scroll 0; what it
     emitted kept, for {!scrolled}) *)
  ph "flow";
  let fixed = ref [] in
  (match o.abs with
   | l :: _ ->
     let rec drain () = match !l with
       | [] -> ()
       | pend -> l := [];
         List.iter (fun (p : pending) ->
             if p.pst.position = Fixed then begin
               let m0 = mark o in
               layout_abs o (0, 0, width, height) p ~depth:1;
               (* (in a stacking context: painted where its mark is) *)
               let rec find i = if i >= m0.mi then None else match Buf.get o.items_ i with
                   | Fill f as it when f.x = p.pn.Dom.id && is_mark it ->
                     Buf.set o.items_ i (Fill { f with x = 0; y = 0 });
                     Some (Buf.get o.zkeys_ i, Buf.get o.okeys_ i)
                   | _ -> find (i + 1) in
               if p.pmarked then begin
                 Option.iter (fun (zk, ok) ->
                     for i = m0.mi to Buf.length o.items_ - 1 do
                       Buf.set o.zkeys_ i zk; Buf.set o.okeys_ i (ok @ Buf.get o.okeys_ i)
                     done) (find 0);
                 let rec find_hit i = if i >= m0.mh then None else
                     let h = Buf.get o.hits_ i in if h.hnode == p.pn then Some (h.hz, h.ho) else find_hit (i + 1) in
                 Option.iter (fun (zk, ok) ->
                     let hits b from = for i = from to Buf.length b - 1 do
                         let h = Buf.get b i in Buf.set b i { h with hz = zk; ho = ok @ h.ho } done in
                     hits o.hits_ m0.mh; hits o.frags_ m0.mf) (find_hit 0)
               end;
               fixed := (m0, mark o) :: !fixed
             end else layout_abs o (0, 0, width, max height total) p ~depth:1) (List.rev pend);
         drain () in
     drain ()
   | [] -> ());
  ph "abs";
  (* (the fixed boxes' ranges, as arrays: a page whose content is in a
     fixed box has most of its items, boxes and words in them; lists of
     all of them took 5 ms a layout) *)
  let ranges f = Array.concat (List.map (fun (a, b) -> Array.init (max 0 (f b - f a)) (fun i -> f a + i)) !fixed) in
  let pinned_item = Array.make (Buf.length o.items_) false in
  List.iter (fun (a, b) -> Array.fill pinned_item a.mi (max 0 (b.mi - a.mi)) true) !fixed;
  let bg_of n = match Option.bind n (Style.get styles) with
    | Some st when visible_color st.background -> Some (rgb st.background) | _ -> None in
  let canvas = match bg_of root with
    | Some c -> Some c
    | None -> bg_of (Dom.find (fun n -> Dom.is_html n "body") doc) in
  let background = Option.value canvas ~default:0xFFFFFF in
  (* positioned boxes may reach below the flow *)
  (* (the fixed boxes: not the page's, CSS Overflow 3's scrollable overflow) *)
  let bottom = Buf.fold_left (fun (m, i) it -> (if pinned_item.(i) then m else match it with
      | Fill f -> max m (f.y + f.h) | Text t -> max m (t.y + t.font.descent)
      | Image i -> max m (i.y + i.h) | Frame f -> max m (f.y + f.h) | Bg _ | Control _ | Gradient _ | Round _ -> m
      | Group _ as g -> let _, y, _, h = item_box g in max m (y + h)), i + 1) (total, 0) o.items_ |> fst in
  (* (and every box, one that paints nothing too: an empty positioned
     wrapper of a set height, CSS Overflow 3's scrollable overflow; within
     the overflow clip it is in) *)
  let pinned_hit = Array.make (Buf.length o.hits_) false in
  List.iter (fun (a, b) -> Array.fill pinned_hit a.mh (max 0 (b.mh - a.mh)) true) !fixed;
  let bottom = Buf.fold_left (fun (m, i) (hb : hit) ->
      ((if pinned_hit.(i) || hb.htext <> None then m
        else let y1 = hb.hy + hb.hh in max m (match hb.hclip with Some (_, _, _, c1) -> min y1 c1 | None -> y1)), i + 1))
      (bottom, 0) o.hits_ |> fst in
  (* the painting order: the items sorted by their stacking keys (a stable
     sort: tree order within a layer); a shorter key's next level is the
     flow's, (0, 0) *)
  ph "bottom";
  let rec compare_zkeys a b = match a, b with
    | [], [] -> 0
    | x :: xs, [] -> let c = compare x (0, 0) in if c <> 0 then c else compare_zkeys xs []
    | [], y :: ys -> let c = compare (0, 0) y in if c <> 0 then c else compare_zkeys [] ys
    | x :: xs, y :: ys -> let c = compare x y in if c <> 0 then c else compare_zkeys xs ys in
  let items = Buf.to_array o.items_ and zkeys = Buf.to_array o.zkeys_ and okeys = Buf.to_array o.okeys_ in
  let n_items = Array.length items in
  let order = Array.init n_items Fun.id in
  (* (as a stable sort by the two keys, in a few passes: a page has few
     distinct layer keys, and within one layer its items come mostly in
     tree order. Each item's layer ranked (the distinct keys sorted, equal
     ones one rank), the items put in their ranks' runs in turn, a run
     sorted by tree order only if it is not yet. A stable sort of all of
     them, list keys compared, took 19 ms a layout for 15 000 items: a
     running animation's every frame, mynos-3a9g.83) *)
  if Array.length zkeys = n_items && Array.length okeys = n_items && n_items > 1 then begin
    let ranks = Hashtbl.create 16 in
    let seen = ref [] in
    Array.iter (fun k -> if not (List.memq k !seen) then begin
        seen := k :: (match !seen with a :: b :: _ -> [ a; b ] | l -> l);
        if not (Hashtbl.mem ranks k) then Hashtbl.add ranks k 0 end) zkeys;
    let distinct = Array.of_list (List.sort compare_zkeys (Hashtbl.fold (fun k _ acc -> k :: acc) ranks [])) in
    let r = ref 0 in
    Array.iteri (fun j k -> if j > 0 && compare_zkeys distinct.(j - 1) k <> 0 then incr r; Hashtbl.replace ranks k !r) distinct;
    let nranks = !r + 1 in
    let last_k = ref zkeys.(0) and last_r = ref (Hashtbl.find ranks zkeys.(0)) in
    let rank = Array.map (fun k -> if k != !last_k then (last_k := k; last_r := Hashtbl.find ranks k); !last_r) zkeys in
    let starts = Array.make (nranks + 1) 0 in
    Array.iter (fun r -> starts.(r + 1) <- starts.(r + 1) + 1) rank;
    for j = 1 to nranks do starts.(j) <- starts.(j) + starts.(j - 1) done;
    let fill = Array.sub starts 0 nranks in
    Array.iteri (fun i r -> order.(fill.(r)) <- i; fill.(r) <- fill.(r) + 1) rank;
    for j = 0 to nranks - 1 do
      let a = starts.(j) and b = starts.(j + 1) in
      let sorted = ref true and i = ref (a + 1) in
      while !sorted && !i < b do
        if compare_okeys okeys.(order.(!i - 1)) okeys.(order.(!i)) > 0 then sorted := false;
        incr i
      done;
      if not !sorted then begin
        let run = Array.sub order a (b - a) in
        Array.stable_sort (fun x y -> compare_okeys okeys.(x) okeys.(y)) run;
        Array.blit run 0 order a (b - a)
      end
    done
  end;
  let items = Array.map (fun i -> items.(i)) order in
  if !keep_keys then last_keys := Array.map (fun i -> (zkeys.(i), okeys.(i))) order;
  ph "sort";
  (* sticky boxes: their containing blocks' boxes, now that they are laid out *)
  (* (none emitted nor replayed: no walk. Else one walk of the items finds
     the containing blocks wanted and the top items holding sticky boxes,
     the boxes for the pointer looked up for those alone: a walk of all
     the items, a table of all the boxes, and a walk again within each
     group, took 1.5-2 ms of each of Gmail's layouts on a Pi 400, mynos-00p8) *)
  let sticky_top = Array.make (Array.length items) false in
  let items =
    if o.nsticky = 0 then items
    else begin
      let want = Hashtbl.create 8 in
      let rec scan = function
        | Group gr ->
          let own = match gr.sticky with Some k -> Hashtbl.replace want k.kcb None; true | None -> false in
          Array.fold_left (fun acc it -> scan it || acc) own gr.items
        | _ -> false in
      Array.iteri (fun i it -> sticky_top.(i) <- scan it) items;
      if Hashtbl.length want = 0 then items
      else begin
        Buf.iter (fun h -> if Hashtbl.mem want h.hnode.Dom.id then Hashtbl.replace want h.hnode.Dom.id (Some h)) o.hits_;
        let rec fill = function
          | Group ({ sticky = Some k; _ } as gr) ->
            let kcbr = Option.map (fun h -> (h.hx + k.kpad.(3), h.hy + k.kpad.(0),
                                             max 0 (h.hw - k.kpad.(3) - k.kpad.(1)), max 0 (h.hh - k.kpad.(0) - k.kpad.(2))))
                (Option.join (Hashtbl.find_opt want k.kcb)) in
            Group { gr with sticky = Some { k with kcbr }; items = Array.map fill gr.items }
          | Group gr as it when has_sticky it -> Group { gr with items = Array.map fill gr.items }
          | it -> it in
        Array.mapi (fun i it -> if sticky_top.(i) then fill it else it) items
      end
    end in
  ph "sticky";
  (* (the indices where [f] holds, by a loop: few do, and the lists of
     all of them made for each array took 9 ms a layout with radio24's
     sheets) *)
  let indices a f =
    let acc = ref [] in
    for i = Array.length a - 1 downto 0 do if f a.(i) then acc := i :: !acc done;
    Array.of_list !acc in
  let hits_a = Buf.to_array o.hits_ and frags_a = Buf.to_array o.frags_ and links_a = Buf.to_array o.links_ in
  let sticks = { pitems = indices sticky_top Fun.id; phits = indices hits_a (fun h -> h.hstick <> 0);
                 pfrags = indices frags_a (fun h -> h.hstick <> 0); plinks = indices links_a (fun l -> l.lstick <> 0);
                 pscrollers = [] } in
  let pins = { pitems = indices order (fun i -> pinned_item.(i));
               phits = ranges (fun m -> m.mh); pfrags = ranges (fun m -> m.mf);
               plinks = ranges (fun m -> m.ml);
               (* (the scroll containers added: the list's first ones) *)
               pscrollers = List.concat_map (fun (a, b) ->
                   List.filteri (fun i _ -> i < b.ms - a.ms) (List.filteri (fun i _ -> i >= List.length o.scrollers_ - b.ms) o.scrollers_)
                   |> List.map fst) !fixed } in
  let page = { items; links = links_a; height = max total bottom; background; canvas;
    anchors = o.anchors_; unsized = o.unsized_; grids = o.grids_; hits = hits_a;
    frags = frags_a; scrollers = o.scrollers_; pins; sticks; view = (width, height); base = None; shifted = None; zoomed = None; zoom_of = None } in
  ph "arrays";
  (match cache with
   | Some c when bound_on && c.c_dirty <> None ->
     incr bound_layouts;
     bound_total := !bound_total +. (!bound_clock () -. bound_t0);
     (match Option.bind root (fun h -> Hashtbl.find_opt bound_boxes h.Dom.id) with
      | Some (incl, _, _) -> bound_first := !bound_first +. incl | None -> ());
     let need = Hashtbl.create 64 in
     Hashtbl.iter (fun id () -> match Hashtbl.find_opt c.c_nodes id with
         | None -> ()
         | Some n ->
           incr bound_chains;
           let rec go (x : Dom.node) =
             let stop = match Hashtbl.find_opt bound_boxes x.id with
               | Some (_, _, same) -> Hashtbl.replace need x.id (); same
               | None -> false in
             if not stop then match (match x.parent with Some p -> Some p | None -> x.host) with
               | Some p -> go p
               | None -> incr bound_rooted;
                 if Sys.getenv_opt "BOUND_DEBUG" <> None && !bound_layouts <= 2 then begin
                   let rec chain (y : Dom.node) acc =
                     let tag = Printf.sprintf "%s#%s%s" (Dom.name y) (Option.value (Dom.attr y "id") ~default:"")
                         (match Hashtbl.find_opt bound_boxes y.id with
                          | Some (i, _, sm) -> Printf.sprintf "[%s %.1f was=%b]" (if sm then "same" else "differs") (i *. 1000.) (Hashtbl.mem bound_was y.id)
                          | None -> "") in
                     match y.parent with Some p -> chain p (tag :: acc) | None -> tag :: acc in
                   prerr_endline ("rooted: " ^ String.concat " > " (chain n []))
                 end in
           go n) bound_own;
     Hashtbl.iter (fun id (incl, inner, _) ->
         incr bound_boxes_n;
         if not (Hashtbl.mem need id) then begin
           incr bound_skippable; bound_saved := !bound_saved +. (incl -. inner) end) bound_boxes
   | _ -> ());
  (match cache with
   | Some c ->
     c.c_boxes <- o.recorded_;
     (* ARIADNE_LAYOUT_CHECK: the same page laid out whole, compared *)
     if checking && c.c_dirty <> None then begin
       (* (the counts the incremental layout's, not the whole one's) *)
       let saved = (Array.copy why_not, !stats_replayed, !stats_real, !stats_dry, !stats_measures) in
       let whole = layout ~image ~scroll_of ~width ~height styles doc in
       let w, r, re, d, m = saved in
       Array.blit w 0 why_not 0 4; stats_replayed := r; stats_real := re; stats_dry := d; stats_measures := m;
       let a = dump page and b = dump whole in
       (* (a web font that arrived meanwhile: the two rightly differ) *)
       if a <> b && Fonts.locked (fun () -> !Fonts.web_gen) = fonts0 then !on_check_fail (Printf.sprintf "%d replayed boxes; %s" !stats_replayed (first_difference a b))
     end
   | None -> ());
  ph "end";
  page

(* where two dumps first differ: the lines there *)
and first_difference a b =
  let la = String.split_on_char '\n' a and lb = String.split_on_char '\n' b in
  (* (the first three: the first is often the page's height) *)
  let rec go i found acc = function
    | _ when found = 3 -> acc
    | x :: xs, y :: ys ->
      if x = y then go (i + 1) found acc (xs, ys)
      else go (i + 1) (found + 1) (Printf.sprintf "line %d: %S (replayed) vs %S (whole)" i x y :: acc) (xs, ys)
    | [], y :: _ -> Printf.sprintf "line %d: missing %S" i y :: acc
    | x :: _, [] -> Printf.sprintf "line %d: extra %S" i x :: acc
    | [], [] -> acc in
  match List.rev (go 1 0 [] (la, lb)) with [] -> "no difference" | l -> String.concat "; " l

(* ---- the display list as text, for the tests ---- *)


(* ---- background pictures' tiles ---- *)

(* where a background (or mask) picture of its own size [natural] goes in
   the box x, y, w, h: its tiles, x, y, w, h each (the box clips them) *)
let tiles ?(zoom = 1.) ~x ~y ~w ~h (l : Style.layer) ~natural:(nw, nh) =
  (* (zoomed: the picture's natural size, the lengths' pixels) *)
  let nw, nh = if zoom = 1. then (nw, nh) else (zl zoom nw, zl zoom nh) in
  let px (l : length) ~of_ = match l with
    | Len (p, pct) when zoom <> 1. -> px (Len (p *. zoom, pct)) ~of_
    | l -> px l ~of_ in
  if w <= 0 || h <= 0 || nw <= 0 || nh <= 0 then []
  else begin
    let fw = float w and fh = float h and fnw = float nw and fnh = float nh in
    let tw, th = match l.size with
      | Style.Size_auto -> (fnw, fnh)
      | Cover -> let k = Float.max (fw /. fnw) (fh /. fnh) in (fnw *. k, fnh *. k)
      | Contain -> let k = Float.min (fw /. fnw) (fh /. fnh) in (fnw *. k, fnh *. k)
      | Size (Auto, Auto) -> (fnw, fnh)
      | Size (a, Auto) -> let tw = float (px a ~of_:w) in (tw, tw *. fnh /. fnw)
      | Size (Auto, b) -> let th = float (px b ~of_:h) in (th *. fnw /. fnh, th)
      | Size (a, b) -> (float (px a ~of_:w), float (px b ~of_:h)) in
    let tw = max 1 (int_of_float (Float.round tw)) and th = max 1 (int_of_float (Float.round th)) in
    (* a percentage: of the box less the picture (50%: centred) *)
    let off (l : length) avail = match l with
      | Len (p, pct) -> int_of_float (Float.round (p *. zoom +. pct *. float avail /. 100.)) | Auto -> 0 in
    let ox = x + off l.pos_x (w - tw) and oy = y + off l.pos_y (h - th) in
    (* the tiles' starts: from before the box's start, if repeated *)
    let starts o t lo hi rep =
      if not rep then [ o ]
      else begin
        let d = o - lo in
        let first = if d > 0 then o - ((d + t - 1) / t) * t else o + (- d / t) * t in
        let rec go v acc = if v >= hi then List.rev acc else go (v + t) (v :: acc) in
        go first []
      end in
    let xs = starts ox tw x (x + w) l.rep_x and ys = starts oy th y (y + h) l.rep_y in
    if List.length xs * List.length ys > 4000 then []
    else List.concat_map (fun ty -> List.map (fun tx -> (tx, ty, tw, th)) xs) ys
  end

(* ---- gradients ---- *)

(* a gradient's bands, for painters: (x, y, w, h, colour) filling the
   box. Its axis: the one it travels further along across the box; its
   stops placed along it (CSS's rules: missing positions spread between
   their neighbours, none before the one before), each segment between two
   stops a band of one colour if they are the same, else one every 3 px
   (96 at most) *)
let bands ?(zoom = 1.) ~x ~y ~w ~h (g : Style.gradient) =
  let px (l : length) ~of_ = match l with
    | Len (p, pct) when zoom <> 1. -> px (Len (p *. zoom, pct)) ~of_
    | l -> px l ~of_ in
  match g.stops with
  | [] -> []
  | [ (c, _) ] -> [ (x, y, w, h, c) ]
  | stops ->
    let a = g.angle *. Float.pi /. 180. in
    let sx = Float.sin a and sy = -. Float.cos a in
    let horizontal = Float.abs (float w *. sx) >= Float.abs (float h *. sy) in
    let forward = if horizontal then sx >= 0. else sy >= 0. in
    let len = if horizontal then w else h in
    if len <= 0 then []
    else begin
      let n = List.length stops in
      let cols = Array.of_list (List.map fst stops) in
      let pos = Array.of_list (List.map (fun (_, p) -> Option.map (fun l -> float (px l ~of_:len)) p) stops) in
      if pos.(0) = None then pos.(0) <- Some 0.;
      if pos.(n - 1) = None then pos.(n - 1) <- Some (float len);
      (* none before the one before *)
      let mx = ref 0. in
      Array.iteri (fun i p -> match p with
          | Some v -> let v = Float.max v !mx in pos.(i) <- Some v; mx := v
          | None -> ()) pos;
      (* the missing ones spread evenly *)
      let i = ref 0 in
      while !i < n do
        if pos.(!i) = None then begin
          let j = ref !i in
          while pos.(!j) = None do incr j done;
          let a = Option.get pos.(!i - 1) and b = Option.get pos.(!j) in
          for k = !i to !j - 1 do
            pos.(k) <- Some (a +. (b -. a) *. float (k - !i + 1) /. float (!j - !i + 1))
          done;
          i := !j
        end else incr i
      done;
      let p k = Option.get pos.(k) in
      let mix c1 c2 t =
        let lerp a b = (a + int_of_float (Float.round (float (b - a) *. t))) land 255 in
        let r1 = Argb.rgb c1 and r2 = Argb.rgb c2 in
        let ch sh = lerp ((r1 lsr sh) land 255) ((r2 lsr sh) land 255) in
        Argb.make (lerp (Argb.alpha c1) (Argb.alpha c2)) ((ch 16 lsl 16) lor (ch 8 lsl 8) lor ch 0) in
      (* spans along the axis, from its start: (from, to, colour) *)
      let spans = ref [] in
      let add a b c =
        let a = max 0 (int_of_float (Float.round a)) and b = min len (int_of_float (Float.round b)) in
        if b > a then spans := (a, b, c) :: !spans in
      add 0. (p 0) cols.(0);
      for k = 0 to n - 2 do
        let a = p k and b = p (k + 1) in
        if b > a then begin
          if Argb.equal cols.(k) cols.(k + 1) then add a b cols.(k)
          else begin
            let m = max 1 (min 96 (int_of_float ((b -. a) /. 3.))) in
            for q = 0 to m - 1 do
              let t = (float q +. 0.5) /. float m in
              add (a +. (b -. a) *. float q /. float m) (a +. (b -. a) *. float (q + 1) /. float m)
                (mix cols.(k) cols.(k + 1) t)
            done
          end
        end
      done;
      add (p (n - 1)) (float len) cols.(n - 1);
      List.rev_map (fun (a, b, c) ->
          let a, b = if forward then (a, b) else (len - b, len - a) in
          if horizontal then (x + a, y, b - a, h, c) else (x, y + a, w, b - a, c)) !spans
    end

(* ---- elements' boxes (for scripts: getBoundingClientRect, offsetWidth,
   IntersectionObserver; for the window's clicks) ---- *)

(* x, y, w, h on the page *)
type rect = { rx : int; ry : int; rw : int; rh : int }

let union a b =
  let x0 = min a.rx b.rx and y0 = min a.ry b.ry in
  let x1 = max (a.rx + a.rw) (b.rx + b.rw) and y1 = max (a.ry + a.rh) (b.ry + b.rh) in
  { rx = x0; ry = y0; rw = x1 - x0; rh = y1 - y0 }

(* by element: its block box (the last laid out), its fragments' union *)
(* [ublocks], [uinline]: the laid out boxes (before transforms) of those
   a transform maps (hu) *)
(* [clips]: the clip its box is drawn in (its overflow ancestors'), on the
   page, x0 y0 x1 y1 *)
type tables = { blocks : (int, rect) Hashtbl.t; inline : (int, rect) Hashtbl.t;
                ublocks : (int, rect) Hashtbl.t; uinline : (int, rect) Hashtbl.t;
                clips : (int, int * int * int * int) Hashtbl.t }
(* (the tables made once they are worth it: a script that changes a style
   and reads one box, again and again, had them made of all the page's
   boxes for each; 8 ms of 22 on a list of 1500 rows, mynos-3a9g.89.8) *)
(* how far right and down an element's boxes as laid out go ({!extents}):
   its own box ([er], [eb]: {!element_box}'s), what it adds to the box of
   an ancestor with none of its own ([ur], [ub]), the boxes below it in the
   flat tree ([cr], [cb]); min_int: none *)
type extent = { er : int; eb : int; ur : int; ub : int; cr : int; cb : int }
type index = { ipage : page; mutable tables_ : tables option; mutable asked : int;
               extents_ : (int, extent) Hashtbl.t;
               sizes : (int, int list) Hashtbl.t }        (* the scrolling areas told to scripts, by element *)

let index page = { ipage = page; tables_ = None; asked = 0; extents_ = Hashtbl.create 1; sizes = Hashtbl.create 1 }

(* [only]: of those nodes alone *)
let make_tables ?only page =
  let size = if only = None then 1024 else 16 in
  let mine = match only with None -> fun _ -> true | Some t -> fun (h : hit) -> Hashtbl.mem t h.hnode.Dom.id in
  let blocks = Hashtbl.create size and inline = Hashtbl.create size in
  let ublocks = Hashtbl.create 16 and uinline = Hashtbl.create 16 and clips = Hashtbl.create 64 in
  let laid h = match h.hu with Some (x, y, w, hh) -> Some { rx = x; ry = y; rw = w; rh = hh } | None -> None in
  Array.iter (fun h -> if mine h then begin
      Hashtbl.replace blocks h.hnode.Dom.id { rx = h.hx; ry = h.hy; rw = h.hw; rh = h.hh };
      (match h.hclip with Some c -> Hashtbl.replace clips h.hnode.Dom.id c | None -> ());
      match laid h with Some r -> Hashtbl.replace ublocks h.hnode.Dom.id r | None -> Hashtbl.remove ublocks h.hnode.Dom.id end) page.hits;
  Array.iter (fun h -> if mine h then begin
      let r = { rx = h.hx; ry = h.hy; rw = h.hw; rh = h.hh } in
      (match h.hclip with
       | Some c when not (Hashtbl.mem blocks h.hnode.Dom.id) -> Hashtbl.replace clips h.hnode.Dom.id c
       | _ -> ());
      Hashtbl.replace inline h.hnode.Dom.id
        (match Hashtbl.find_opt inline h.hnode.id with Some u -> union u r | None -> r);
      let lr = Option.value (laid h) ~default:r in
      Hashtbl.replace uinline h.hnode.Dom.id
        (match Hashtbl.find_opt uinline h.hnode.id with Some u -> union u lr | None -> lr) end) page.frags;
  { blocks; inline; ublocks; uinline; clips }

let tables idx = match idx.tables_ with
  | Some t -> t
  | None -> let t = make_tables idx.ipage in idx.tables_ <- Some t; t

(* a block's box without them, for the first few asked: its last hit *)
let block_hit idx id =
  let a = idx.ipage.hits in
  let rec go i = if i < 0 then None else if a.(i).hnode.Dom.id = id then Some a.(i) else go (i - 1) in
  go (Array.length a - 1)
let few = 8

(* the clip an element's box is drawn in, if any (its scroll containers',
   overflow's) *)
let element_clip idx (n : Dom.node) = Hashtbl.find_opt (tables idx).clips n.Dom.id

(* a block box as laid out, before transforms *)
let laid_block idx id =
  let of_hit h = match h.hu with Some (x, y, w, h) -> { rx = x; ry = y; rw = w; rh = h } | None -> { rx = h.hx; ry = h.hy; rw = h.hw; rh = h.hh } in
  match idx.tables_ with
  | None when idx.asked < few -> idx.asked <- idx.asked + 1; Option.map of_hit (block_hit idx id)
  | _ -> let t = tables idx in (match Hashtbl.find_opt t.ublocks id with Some r -> Some r | None -> Hashtbl.find_opt t.blocks id)

(* an element's box: its block box, else the union of its own and its
   descendants' inline fragments (None: not laid out, display: none...);
   [laid]: as laid out, before transforms (CSSOM View's offsetWidth...),
   else their bounds after them (getBoundingClientRect) *)
let element_box ?(laid = false) idx (n : Dom.node) =
  match (if idx.tables_ = None && idx.asked < few then (idx.asked <- idx.asked + 1; block_hit idx n.id) else None) with
  | Some { hu = Some (x, y, w, h); _ } when laid -> Some { rx = x; ry = y; rw = w; rh = h }
  | Some h -> Some { rx = h.hx; ry = h.hy; rw = h.hw; rh = h.hh }
  | None ->
  (* (none of its own: an inline element, one not shown; its subtree's) *)
  let idx = match idx.tables_ with
    | None when idx.asked < few ->
      let only = Hashtbl.create 16 in
      Nodes.flat_walk n ~leave:ignore ~enter:(fun x -> Hashtbl.replace only x.id (); Hashtbl.length only <= 500);
      if Hashtbl.length only <= 500 then make_tables ~only idx.ipage else tables idx
    | _ -> tables idx in
  let block id = if laid then (match Hashtbl.find_opt idx.ublocks id with Some r -> Some r | None -> Hashtbl.find_opt idx.blocks id)
    else Hashtbl.find_opt idx.blocks id in
  let inline_of id = Hashtbl.find_opt (if laid then idx.uinline else idx.inline) id in
  match block n.id with
  | Some r -> Some r
  | None ->
    let acc = ref None in
    Nodes.flat_walk n ~leave:ignore ~enter:(fun x ->
        (match inline_of x.id with
         | Some r -> acc := Some (match !acc with Some u -> union u r | None -> r)
         | None -> ());
        (* a block inside: its box counts whole *)
        (match block x.id with
         | Some r when x != n -> acc := Some (match !acc with Some u -> union u r | None -> r); false
         | _ -> true));
    !acc

(* [n]'s extent and, kept with the index, those of all below it, each node
   looked at once a layout: Gmail reads scrollWidth and scrollHeight of
   each ancestor of its recipients' field, up to the page's root, 470 times
   a letter typed; a walk of the subtree at each was a third of a letter's
   time on a Pi 400 (mynos-3a9g.157) *)
let no_extent = { er = min_int; eb = min_int; ur = min_int; ub = min_int; cr = min_int; cb = min_int }
let extents idx (n : Dom.node) =
  let known (x : Dom.node) = Hashtbl.find_opt idx.extents_ x.id in
  match known n with
  | Some e -> e
  | None ->
    let t = tables idx in
    (* (the open elements' children so far: what they add to a box, their
       boxes and those below) *)
    let open_ = Stack.create () and last = ref no_extent in
    let tell (e : extent) =
      last := e;
      match Stack.top_opt open_ with
      | Some a -> a := { !a with ur = max !a.ur e.ur; ub = max !a.ub e.ub;
                                 cr = max !a.cr (max e.er e.cr); cb = max !a.cb (max e.eb e.cb) }
      | None -> () in
    Nodes.flat_walk n
      ~enter:(fun x -> if known x <> None then false else (Stack.push (ref no_extent) open_; true))
      ~leave:(fun x -> match known x with
          | Some e -> tell e
          | None ->
            let a = !(Stack.pop open_) in
            let ir, ib = match Hashtbl.find_opt t.uinline x.id with Some r -> (r.rx + r.rw, r.ry + r.rh) | None -> (min_int, min_int) in
            let e = match (match Hashtbl.find_opt t.ublocks x.id with Some r -> Some r | None -> Hashtbl.find_opt t.blocks x.id) with
              | Some r ->
                let er = r.rx + r.rw and eb = r.ry + r.rh in
                { a with er; eb; ur = max ir er; ub = max ib eb }
              | None -> let er = max ir a.ur and eb = max ib a.ub in { a with er; eb; ur = er; ub = eb } in
            if e <> no_extent then Hashtbl.replace idx.extents_ x.id e;
            tell e);
    !last

(* whether [n]'s subtree is a few nodes: its boxes then found without the
   tables, when those are not made yet *)
let few_below (n : Dom.node) =
  let rec go k (x : Dom.node) = if k <= 0 then 0 else List.fold_left go (k - 1) (Nodes.flat_children x) in
  go (few + 1) n > 0
let tables_made idx = idx.tables_ <> None

(* what is under a point: the innermost element with a box there (an
   inline element's fragment, else a block) *)
let element_at _idx page ~x ~y =
  (* (pointer-events: none, visibility: hidden: not found; the boxes
     under them are) *)
  let inside h = h.hpe && x >= h.hx && x < h.hx + h.hw && y >= h.hy && y < h.hy + h.hh
                 && (match h.hclip with Some (x0, y0, x1, y1) -> x >= x0 && x < x1 && y >= y0 && y < y1 | None -> true) in
  (* the one painted last there (CSS 2.1 Appendix E: by stacking level,
     then in tree order): a later one at the same level over an earlier *)
  let above h b = let c = zcompare h.hz b.hz in if c <> 0 then c > 0 else compare_okeys h.ho b.ho >= 0 in
  let top a = Array.fold_left (fun best h ->
      if not (inside h) then best
      else match best with Some b when not (above h b) -> best | _ -> Some h) None a in
  (* (a ::before's or ::after's box: its element's) *)
  Option.map Dom.originating (match top page.frags, top page.hits with
    | Some f, Some h -> Some (if above f h then f.hnode else h.hnode)
    | Some f, None -> Some f.hnode
    | None, Some h -> Some h.hnode
    | None, None -> None)

(* ---- carets (the selection's ends in text: CSSOM View's
   caretPositionFromPoint, a click in an editing host, the caret drawn) ---- *)

let next_char s i =
  let n = String.length s in
  let j = ref (i + 1) in
  while !j < n && Char.code s.[!j] land 0xC0 = 0x80 do incr j done;
  min !j n

(* the text position nearest a point of the page: a word's (or space's)
   text node and the byte of its data there, the nearer side of the
   character under the point; the fragments on the point's line first *)
(* a piece of a frag's text's width on a page: zoomed as the page is *)
let text_width (page : page) font s =
  match page.zoom_of with
  | Some (z, _) -> zl z (Fonts.width font s)
  | None -> Fonts.width font s

let caret_at (page : page) ~x ~y =
  let best = ref None and bd = ref max_int in
  (* (a fragment its overflow clip hides wholly: not a place to go) *)
  let shown h = match h.hclip with
    | Some (x0, y0, x1, y1) -> h.hx < x1 && h.hx + h.hw > x0 && h.hy < y1 && h.hy + h.hh > y0
    | None -> true in
  Array.iter (fun h -> match h.htext with
      | Some t when shown h ->
        let dy = if y < h.hy then h.hy - y else if y >= h.hy + h.hh then y - (h.hy + h.hh) + 1 else 0 in
        let dx = if x < h.hx then h.hx - x else if x >= h.hx + h.hw then x - (h.hx + h.hw) + 1 else 0 in
        let d = dy * 100_000 + dx in
        if d < !bd then (bd := d; best := Some (h, t))
      | _ -> ()) page.frags;
  match !best with
  | None -> None
  | Some (h, t) ->
    let s = t.tshown in
    let n = String.length s in
    let rel = x - h.hx in
    let rec go i prev_w =
      if i >= n then n
      else
        let j = next_char s i in
        let w = text_width page t.tfont (String.sub s 0 j) in
        if rel < (prev_w + w) / 2 then i else go j w in
    let k = if rel <= 0 then 0 else go 0 0 in
    let len = t.tend - t.tstart in
    (* (a word shown as it is in its text: byte for byte; transformed: in
       proportion) *)
    let off = if n = len then t.tstart + k else t.tstart + (if n = 0 then 0 else k * len / n) in
    Some (t.tnode, max t.tstart (min t.tend off))

(* where a caret at a text position is drawn: x, the top of its line's
   text, its height; a text without fragments (an empty line) or an
   element: at the start of its element's box *)
let caret_rect (page : page) (node : Dom.node) off =
  let inside = ref None and at_end = ref None in
  Array.iter (fun h -> match h.htext with
      | Some t when t.tnode == node && off >= t.tstart && off <= t.tend ->
        if off < t.tend then (if !inside = None then inside := Some (h, t))
        else at_end := Some (h, t)
      | _ -> ()) page.frags;
  match (match !inside with Some _ as v -> v | None -> !at_end) with
  | Some (h, t) ->
    let s = t.tshown and len = t.tend - t.tstart in
    let k = off - t.tstart in
    let k = if String.length s = len then k else if len = 0 then 0 else k * String.length s / len in
    (* (on a character's start) *)
    let k = let k = ref (max 0 (min k (String.length s))) in
      while !k > 0 && !k < String.length s && Char.code s.[!k] land 0xC0 = 0x80 do decr k done; !k in
    Some (h.hx + text_width page t.tfont (String.sub s 0 k), h.hy, h.hh)
  | None ->
    let el = match node.kind with Dom.Element _ -> Some node | _ -> node.parent in
    match el with
    | None -> None
    | Some el ->
      let find el arr = Array.fold_left (fun acc h -> match acc with Some _ -> acc | None -> if h.hnode == el && h.hh > 0 then Some h else None) None arr in
      let box el = match find el page.frags, find el page.hits with
        | Some h, _ | None, Some h -> Some (h.hx, h.hy, min h.hh 20)
        | None, None -> None in
      (* (a line break has no box: where its line is, at its parent's start,
         a line down for each break just before it; an empty message's, the
         <br> alone in its paragraph, where Gmail puts the caret) *)
      match box el with
      | None when Dom.is_html el "br" ->
        let rec breaks k (x : Dom.node) = match x.prev with
          | Some p when Dom.is_html p "br" -> breaks (k + 1) p
          | Some _ -> None
          | None -> Some k in
        (match breaks 0 el, Option.bind el.parent box with
         | Some k, Some (x, y, h) -> Some (x, y + k * h, h)
         | _ -> None)
      | r -> r

(* a text's selected bytes [s, e) as boxes on the page (x, y, w, h): the
   selection's highlight, a box for each of its fragments it covers *)
let text_spans (page : page) (node : Dom.node) s e =
  Array.fold_left (fun acc h -> match h.htext with
      | Some t when t.tnode == node && e > t.tstart && s < t.tend ->
        let sh = t.tshown and len = t.tend - t.tstart in
        let at off =
          let k = off - t.tstart in
          let k = if String.length sh = len then k else if len = 0 then 0 else k * String.length sh / len in
          let k = max 0 (min k (String.length sh)) in
          let k = let k = ref k in while !k > 0 && !k < String.length sh && Char.code sh.[!k] land 0xC0 = 0x80 do decr k done; !k in
          text_width page t.tfont (String.sub sh 0 k) in
        let x0 = h.hx + at (max s t.tstart) and x1 = h.hx + at (min e t.tend) in
        if x1 > x0 then (x0, h.hy, x1 - x0, h.hh) :: acc else acc
      | _ -> acc) [] page.frags

(* ---- scroll anchoring (CSS Scroll Anchoring 1): a scrolling box keeps
   what is seen in place when content above it changes size (pictures,
   ads, content loaded late): after a layout, its scroll position moved
   by as much as its anchor node moved. The viewport's for now; its
   state by document, the window's layouts and the scripts' alike (the
   same layouts: a second of the same tree finds the anchor where the
   first left it, no adjustment twice) ---- *)
(* a scrolling box's anchor: its node, its box's top in the box's content
   (the viewport's: the page's), where its box was in the layout's boxes;
   the scroll position it is for *)
type anchor_box = { mutable anode : Dom.node option; mutable atop : int; mutable aidx : int; mutable aat : int }
type anchoring = {
  mutable apage : page option;           (* the last layout *)
  mutable astyles : Style.styles option; (* ... its styles *)
  aboxes : (int, anchor_box) Hashtbl.t;  (* by scrolling box: its element's id, 0 the viewport *)
}
let anchorings : (int, anchoring) Hashtbl.t = Hashtbl.create 8
let anchor_lock = Mutex.create ()
let anchor_forget (doc : Dom.node) = Mutex.protect anchor_lock (fun () -> Hashtbl.remove anchorings doc.id)

exception Anchor_found of Dom.node * int * int

let overflow_anchor_none (st : Style.t) =
  match List.assoc_opt "overflow-anchor" st.extra with Some v -> Style.idents v = [ "none" ] | None -> false

(* the anchor node selection algorithm (§2.1): the first node, in tree
   order, fully visible in the viewport, inside those partly visible; a
   partly visible one with none such inside it, itself. Not a non-atomic
   inline (its text instead), nor in an excluded subtree (display: none,
   position: fixed or sticky, overflow-anchor: none); a scroll container
   not entered (its own scrolling box's). [top], [bottom], [left], [right]:
   the optimal viewing region, the viewport as scrolled. The node, its
   box's top, and where its box is in the layout (hits, else frags: a
   place to look for it first in the next) *)
let anchor_select page styles (root : Dom.node) ~top ~bottom ~left ~right =
  let blk = Hashtbl.create (max 16 (Array.length page.hits)) in
  Array.iteri (fun i h -> Hashtbl.replace blk h.hnode.Dom.id ({ rx = h.hx; ry = h.hy; rw = h.hw; rh = h.hh }, i)) page.hits;
  (* (the inline boxes in view alone, once asked for: a page's words may
     be tens of thousands, the anchor most often a block) *)
  let inl = lazy (
    let txt = Hashtbl.create 64 and atom = Hashtbl.create 16 in
    let add t id r i = Hashtbl.replace t id (match Hashtbl.find_opt t id with Some (u, j) -> (union u r, j) | None -> (r, i)) in
    Array.iteri (fun i h ->
        if h.hy + h.hh > top && h.hy < bottom then begin
          let r = { rx = h.hx; ry = h.hy; rw = h.hw; rh = h.hh } in
          match h.htext with
          | Some t -> add txt t.tnode.Dom.id r i
          | None -> if not (Hashtbl.mem blk h.hnode.Dom.id) then add atom h.hnode.Dom.id r i
        end) page.frags;
    (txt, atom)) in
  let scrollers = Hashtbl.create 8 in
  List.iter (fun (id, _) -> Hashtbl.replace scrollers id ()) page.scrollers;
  let partly = Hashtbl.create 16 in
  let full r = r.ry >= top && r.ry + r.rh <= bottom && r.rx >= left && r.rx + r.rw <= right in
  let clipped r = r.ry + r.rh <= top || r.ry >= bottom || r.rx + r.rw <= left || r.rx >= right in
  (* (an absolutely positioned box whose containing block is outside the
     scrolling box: excluded, §2.1) *)
  let contained (x : Dom.node) =
    (match root.kind with Dom.Document _ -> true | _ -> false)
    || (let rec up (p : Dom.node option) = match p with
        | None -> false
        | Some p -> (match Style.get styles p with Some st when st.position <> Style.Static -> true | _ -> p != root && up (Nodes.flat_parent p)) in
        up (Nodes.flat_parent x)) in
  let enter (n : Dom.node) =
    if n == root then true else
    match n.kind with
    | Dom.Text _ ->
      (match Hashtbl.find_opt (fst (Lazy.force inl)) n.id with
       | Some (r, i) when not (clipped r) && r.rw > 0 && r.rh > 0 -> raise (Anchor_found (n, r.ry, i))
       | _ -> false)
    | Dom.Element _ ->
      (match Style.get styles n with
       | Some st when st.display = Style.None_ || st.position = Style.Fixed || st.position = Style.Sticky
                      || overflow_anchor_none st || (st.position = Style.Absolute && not (contained n)) -> false
       | _ ->
         match (match Hashtbl.find_opt blk n.id with Some b -> Some b | None -> Hashtbl.find_opt (snd (Lazy.force inl)) n.id) with
         (* (no box of its own: an inline's, display: contents: its
            children's; or an atomic inline out of view. One of no area
            is not seen (as browsers): what overflows it, its children) *)
         | None -> true
         | Some (r, _) when r.rw <= 0 || r.rh <= 0 -> true
         | Some (r, _) when clipped r -> false
         | Some (r, i) when full r || Hashtbl.mem scrollers n.id -> raise (Anchor_found (n, r.ry, i))
         | Some (r, i) -> Hashtbl.replace partly n.id (r.ry, i); true)
    | _ -> true in
  let leave (n : Dom.node) =
    match Hashtbl.find_opt partly n.id with Some (y, i) -> raise (Anchor_found (n, y, i)) | None -> () in
  try Nodes.flat_walk ~enter ~leave root; None with Anchor_found (n, y, i) -> Some (n, y, i)

(* the index of an entry of [a] for which [f] holds, the nearest to
   [hint] first (a layout's boxes are in nearly the same order as the
   last's) *)
let find_near a hint f =
  let n = Array.length a in
  let hint = max 0 (min (n - 1) hint) in
  let rec go d =
    let i = hint + d and j = hint - d in
    if i >= n && j < 0 then None
    else if i < n && f a.(i) then Some i
    else if d > 0 && j >= 0 && f a.(j) then Some j
    else go (d + 1) in
  if n = 0 then None else go 0

(* where a node's box is in a layout: its top (an element's block box,
   else its atomic inline box's; a text node's first line), and its index
   there; [hint]: where to look first *)
let anchor_top page (n : Dom.node) ~hint =
  let run a i same y_of =
    (* (a node's boxes side by side: the topmost, from the first) *)
    let i0 = ref i in
    while !i0 > 0 && same a.(!i0 - 1) do decr i0 done;
    let y = ref max_int and k = ref !i0 in
    while !k < Array.length a && same a.(!k) do y := min !y (y_of a.(!k)); incr k done;
    Some (!y, !i0) in
  match n.kind with
  | Dom.Text _ ->
    let same h = match h.htext with Some t -> t.tnode == n | None -> false in
    (match find_near page.frags hint same with Some i -> run page.frags i same (fun h -> h.hy) | None -> None)
  | _ ->
    match find_near page.hits hint (fun h -> h.hnode == n) with
    | Some i -> Some (page.hits.(i).hy, i)
    | None ->
      let same h = h.hnode == n && h.htext = None in
      match find_near page.frags hint same with Some i -> run page.frags i same (fun h -> h.hy) | None -> None

(* the suppression triggers (§2.2.2): a change of the box properties of an
   element from the anchor up, or anywhere an element made or no longer
   absolutely positioned (the elements restyled alone, if the styles say
   which: Style.styles' touched) *)
let anchor_suppressed (was : Style.styles) (now : Style.styles) (n : Dom.node) =
  was != now && begin
    let box (st : Style.t) = (st.position, st.inset, st.margin, st.padding, st.width, st.height,
                              st.min_width, st.max_width, st.min_height, st.max_height, st.tfm,
                              List.filter (fun (k, _) -> k = "translate" || k = "rotate" || k = "scale") st.extra) in
    let differ a b = a != b && (try box a <> box b with Invalid_argument _ -> false) in
    let rec path (x : Dom.node) =
      (match Style.get was x, Style.get now x with
       | Some a, Some b -> differ a b
       | _ -> false)
      || (match Nodes.flat_parent x with Some p -> path p | None -> false) in
    let out (st : Style.t) = st.position = Style.Absolute || st.position = Style.Fixed in
    let moved id (b : Style.t) = match Hashtbl.find_opt was.table id with
      | Some a -> a != b && out a <> out b
      | None -> false in
    path (match n.kind with Dom.Text _ -> Option.value (Nodes.flat_parent n) ~default:n | _ -> n)
    || (match now.touched with
        | Some (g, nodes) when g = was.gen ->
          List.exists (fun (x : Dom.node) -> match Style.get now x with Some b -> moved x.id b | None -> false) nodes
        | _ ->
          try Hashtbl.iter (fun id b -> if moved id b then raise Exit) now.table; false with Exit -> true)
  end

let rec anchor_connected (doc : Dom.node) (n : Dom.node) =
  n == doc || (match Nodes.flat_parent n with Some p -> anchor_connected doc p
                                            | None -> (match n.parent with Some p -> anchor_connected doc p | None -> false))

(* the priority candidate (§2.1): the focused element, if text editable (a
   text field, a textarea, mutable; an editing host), in the scrolling box,
   seen there and in no excluded subtree; its top and index *)
let anchor_priority page styles (root : Dom.node) ~top ~bottom ~left ~right =
  let doc = match Dom.node_document root with Some d -> d | None -> root in
  match Hashtbl.find_opt Nodes.focused doc.Dom.id with
  | None -> None
  | Some f ->
    let editable = match Forms.kind f with
      | Forms.Field _ | Forms.Area -> not (Forms.disabled f) && Dom.attr f "readonly" = None
      | _ -> (match Dom.attr f "contenteditable" with Some v -> String.lowercase_ascii v <> "false" | None -> false) in
    let excluded (x : Dom.node) = match Style.get styles x with
      | Some st -> st.display = Style.None_ || st.position = Style.Fixed || st.position = Style.Sticky || overflow_anchor_none st
      | None -> false in
    let rec viable (x : Dom.node) = x == root || (not (excluded x) && match Nodes.flat_parent x, x.parent with
        | Some p, _ | None, Some p -> viable p
        | None, None -> false) in
    if f == root || not editable || not (viable f) then None
    else
      let a = page.hits in
      let rec last i = if i < 0 then None else if a.(i).hnode == f then Some i else last (i - 1) in
      match last (Array.length a - 1) with
      | Some i ->
        let h = a.(i) in
        if h.hy + h.hh <= top || h.hy >= bottom || h.hx + h.hw <= left || h.hx >= right then None
        else Some (f, h.hy, i)
      | None -> None

(* one scrolling box's adjustment (§2.2): its anchor (kept, if chosen at
   this scroll position, else chosen in the layout before, §2.1.1), found
   in the new layout; [sy]: its scroll position; [prev_c], [now_c]: what
   turns a box's top in each layout into its place in the scrolling box's
   content (the viewport's: 0, the page's coordinates); [region]: the box
   as it is scrolled now, in the layout before; [most]: its scroll
   position's highest. Its scroll position after *)
let anchor_box b ~root ~prev ~was ~page ~styles ~sy ~prev_c ~now_c ~region:(top, bottom, left, right) ~most =
  let none () = b.anode <- None; sy in
  let chosen = match b.anode with
    | Some n when b.aat = sy && anchor_connected root n -> Some (n, b.atop, b.aidx)
    | _ ->
      let c = match anchor_priority prev was root ~top ~bottom ~left ~right with
        | Some c -> Some c
        | None -> anchor_select prev was root ~top ~bottom ~left ~right in
      Option.map (fun (n, y, i) -> (n, y + prev_c, i)) c in
  (* (one excluded since, its overflow-anchor: none, display: none...: no
     anchor; the next, chosen anew) *)
  let excluded_now (n : Dom.node) =
    let rec up (x : Dom.node) =
      x != root && ((match Style.get styles x with
          | Some st -> st.display = Style.None_ || st.position = Style.Fixed || st.position = Style.Sticky || overflow_anchor_none st
          | None -> false)
        || (match Nodes.flat_parent x with Some p -> up p | None -> false)) in
    up n in
  match chosen with
  | None -> none ()
  | Some (n, _, _) when excluded_now n -> none ()
  | Some (n, y0, hint) ->
    match anchor_top page n ~hint with
    | None -> none ()
    | Some (y, _) when y + now_c <> y0 && anchor_suppressed was styles n -> none ()
    | Some (y, i) ->
      let y1 = y + now_c in
      let sy' = if y1 = y0 then sy else max 0 (min most (sy + y1 - y0)) in
      b.anode <- Some n; b.atop <- y1; b.aat <- sy'; b.aidx <- i; sy'

(* a new layout of [doc] ([page], [styles]) and the viewport's scroll
   position ([sx], [sy], [vw] x [vh]): the viewport's position after its
   anchor's adjustment (§2.2), [sy] if none (not scrolled, no anchor, none
   moved, suppressed, §2.2.2); and the scroll containers scrolled down
   whose anchors moved: each with its new scroll position (left, top) *)
let anchor_adjust ~(doc : Dom.node) page styles ~sx ~sy ~vw ~vh =
  Mutex.protect anchor_lock (fun () ->
      let a = match Hashtbl.find_opt anchorings doc.id with
        | Some a -> a
        | None -> let a = { apage = None; astyles = None; aboxes = Hashtbl.create 4 } in
          Hashtbl.replace anchorings doc.id a; a in
      match a.apage, a.astyles with
      | Some p, _ when p == page -> (sy, [])
      | Some prev, Some was ->
        a.apage <- Some page; a.astyles <- Some styles;
        let box id = match Hashtbl.find_opt a.aboxes id with
          | Some b -> b
          | None -> let b = { anode = None; atop = 0; aidx = 0; aat = 0 } in Hashtbl.replace a.aboxes id b; b in
        let opted_out (n : Dom.node) = match Style.get styles n with Some st -> overflow_anchor_none st | None -> false in
        (* the viewport's (§2.1: not scrolled, none; the root's
           overflow-anchor: none, none) *)
        let vy =
          if sy <= 0 || (match Nodes.document_element doc with Some r -> opted_out r | None -> false)
          then ((box 0).anode <- None; sy)
          else anchor_box (box 0) ~root:doc ~prev ~was ~page ~styles ~sy ~prev_c:0 ~now_c:0
              ~region:(sy, sy + vh, sx, sx + vw) ~most:(max 0 (page.height - vh)) in
        (* each scroll container's, scrolled down in the layout before and
           now (its content laid out moved up by its offset) *)
        let moved = List.filter_map (fun (id, (sc : scroller)) ->
            match List.assoc_opt id prev.scrollers with
            | Some (pc : scroller) when sc.sys && sc.stop > 0 && not (opted_out sc.snode) ->
              let region_top = sc.stop + pc.spy - pc.stop in
              let y' = anchor_box (box id) ~root:sc.snode ~prev ~was ~page ~styles ~sy:sc.stop
                  ~prev_c:(pc.stop - pc.spy) ~now_c:(sc.stop - sc.spy)
                  ~region:(region_top, region_top + pc.sph, pc.spx, pc.spx + pc.spw)
                  ~most:(max 0 (sc.sext_h - sc.sph)) in
              if y' <> sc.stop then Some (sc.snode, sc.sleft, y') else None
            | _ -> (match Hashtbl.find_opt a.aboxes id with Some b -> b.anode <- None | None -> ()); None) page.scrollers in
        (vy, moved)
      | _ -> a.apage <- Some page; a.astyles <- Some styles; (sy, []))
