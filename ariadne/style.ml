(* The cascade and computed values (CSS Cascade 4, CSS Values 4, the HTML
   Standard's rendering section for the browser's own style sheet).

   Style sheets are flattened to rules with the media conditions they sit
   in, so a new window width only re-evaluates the conditions. Rules are
   indexed by their rightmost compound's id, class, tag or attribute's name
   (Selector.index_keys, an :is()'s keys):
   an element is matched only against the rules that could apply to it.
   Lengths are resolved to pixels here, except percentages, which layout
   resolves against the containing block. *)

open Css

(* ---- computed values ---- *)

type length = Auto | Len of float * float          (* px + percent of the reference *)

type display =
  | None_ | Contents | Block | Inline | Inline_block | List_item
  | Table | Table_row | Table_cell | Table_group | Table_caption | Table_column
  | Flex | Inline_flex | Grid | Inline_grid

type position = Static | Relative | Absolute | Fixed | Sticky
type align = Left | Right | Center | Justify
type white_space = Normal | Pre | Nowrap | Pre_wrap | Pre_line
(* CSS Text 3 5.2, 5.5: where a word may be broken *)
type overflow_wrap = Ow_normal | Ow_break_word | Ow_anywhere
type word_break = Wb_normal | Wb_break_all | Wb_keep_all | Wb_break_word
(* a visited link's colours (Selectors 4 :visited, as browsers restrict
   it: its color, background and border colours only, their alpha the
   unvisited ones'), 0xRRGGBB (v_border: -1 currentcolor); painted, never
   read by scripts *)
type vis = { v_color : int; v_bg : int; v_border : int array }
type transform = No_transform | Upper | Lower | Capitalize

(* CSS Transforms' functions, in 2D (a 3D one: its plane's part, seen
   without perspective); lengths resolved by layout (a percentage of the
   box); angles in radians *)
type tf =
  | Tf_translate of length * length
  | Tf_scale of float * float
  | Tf_rotate of float
  | Tf_skew of float * float
  | Tf_matrix of float * float * float * float * float * float
type line_height = Lh_normal | Lh_px of float | Lh_factor of float

(* a picture painted in a box: background-image's, or mask-image's (its
   alpha, in the background's colour) *)
(* a gradient: its direction (degrees, as CSS: 180 is to the bottom) and
   its stops: a colour (0xAARRGGBB) and where (along the gradient: a
   length or percentage; None: spread between its neighbours); conic and
   radial ones as one colour, their stops' average *)
type gradient = { angle : float; stops : (Argb.t * length option) list }

(* SVG's paint: fill, stroke *)
type paint = Paint_none | Paint_color of Argb.t | Paint_current

type layer_size = Size_auto | Cover | Contain | Size of length * length   (* Auto: from the ratio *)
type layer = {
  mutable image : string option;    (* its URL (resolved against its sheet's, if it had one) *)
  mutable rep_x : bool;
  mutable rep_y : bool;
  mutable pos_x : length;           (* a percentage: of the box less the picture *)
  mutable pos_y : length;
  mutable size : layer_size;
  mutable gradient : gradient option;   (* a gradient instead of an image *)
}

let new_layer () = { image = None; rep_x = true; rep_y = true; pos_x = Len (0., 0.); pos_y = Len (0., 0.);
                     size = Size_auto; gradient = None }
let copy_layer l = { l with image = l.image }

(* custom properties by name: an element's are its parent's with its own
   declarations' added (a map: inherited shared, each declaration and each
   var() lookup O(log n); a list was O(n), quadratic on pages declaring
   thousands at the root: YouTube, mynos-ea9s) *)
module Smap = Map.Make (String)

type t = {
  mutable display : display;
  mutable position : position;
  mutable float_ : string;
  mutable color : int;                (* 0xRRGGBB *)
  mutable color_a : int;              (* its alpha, 0 to 255 (color: transparent, 0) *)
  mutable text_fill : Argb.t;         (* -webkit-text-fill-color, 0xAARRGGBB (AA 255: opaque); -1: currentcolor *)
  mutable bg_clip_text : bool;        (* background-clip: text (the background seen through the box's text) *)
  mutable legacy_box : bool;          (* display: -webkit-box or -webkit-inline-box (a flex container whose direction is its orient's) *)
  mutable box_vertical : bool;        (* -webkit-box-orient: vertical or block-axis *)
  mutable line_clamp : int;           (* line-clamp, -webkit-line-clamp: its lines at most (0: none) *)
  mutable clamp_std : bool;           (* the unprefixed line-clamp set it (any block container's), not -webkit-'s *)
  mutable background : Argb.t;        (* 0xAARRGGBB; alpha 0: transparent *)
  mutable font_size : float;
  mutable font_weight : int;
  mutable italic : bool;
  mutable font_family : string;
  mutable line_height : line_height;
  mutable text_align : align;
  (* the HTML Standard's alignment of descendants (center, align=...;
     Chrome's text-align: -webkit-center...): block children that do not
     fill the line, their margins not auto, go to that side *)
  mutable legacy_align : align option;
  mutable text_indent : length;
  mutable white_space : white_space;
  mutable overflow_wrap : overflow_wrap;
  mutable word_break : word_break;
  mutable vis : vis option;
  mutable underline : bool;
  mutable line_through : bool;
  mutable overline : bool;
  mutable transform : transform;
  mutable margin : length array;      (* top right bottom left *)
  mutable padding : length array;
  mutable border_width : float array;
  mutable border_style : bool array;  (* a visible style (not none or hidden) *)
  mutable border_declared : bool;     (* the page's sheets or style attribute set its border (a form control: no native frame then) *)
  mutable border_color : Argb.t array;   (* -1 (Argb.none): currentcolor *)
  mutable width : length;
  mutable height : length;
  mutable width_kw : string;          (* width: fit-content ("fit"), min-content ("min"), max-content ("max"), else "" (width Auto then) *)
  mutable height_kw : string;         (* height's, likewise *)
  mutable min_width : length;
  mutable max_width : length;         (* Auto: none *)
  mutable min_height : length;
  mutable max_height : length;
  mutable border_box : bool;
  mutable visible : bool;
  mutable pointer_events : bool;      (* pointer-events: auto (true), none: what hit testing finds *)
  mutable will_layer : bool;          (* will-change names transform, translate, rotate, scale or opacity: a layer of its own (mynos-b9xa.4) *)
  mutable anim_layer : bool;          (* its running animations and transitions change only opacity and transform: a layer of its own (mynos-b9xa.4) *)
  mutable cursor : string;            (* cursor (CSS UI 4): its keyword, after any images (auto) *)
  mutable text_overflow : string option;  (* text-overflow (CSS Overflow 3): the end edge's marker ("…" for ellipsis); None: clip *)
  mutable list_style : string;
  mutable list_inside : bool;         (* list-style-position: inside (its marker the first thing in its first line) *)
  mutable custom : cv list Smap.t;
  (* (how it was made: the parent's map, then the element's own custom
     declarations added, the last first; for [equal]) *)
  mutable custom_from : cv list Smap.t;
  mutable custom_own : (string * cv list) list;
  mutable extra : (string * cv list) list;   (* the properties not modelled here: their values (CSSOM's computed values) *)
  (* M5: floats, positioning, overflow *)
  mutable clear : string;
  mutable inset : length array;       (* top right bottom left; Auto when not given *)
  mutable overflow_clip : bool;       (* hidden or clip: the content is clipped *)
  mutable hides_y : bool;             (* overflow-y hidden or clip *)
  mutable overflow_xy : int;          (* overflow-x's keyword + 4 * overflow-y's: 0 visible, 1 hidden, 2 clip, 3 auto or scroll *)
  mutable overflow_bfc : bool;        (* anything but visible: a new formatting context *)
  mutable scroll_x : bool;            (* overflow-x auto or scroll: a scroll container across *)
  mutable scroll_y : bool;            (* ... down *)
  mutable scrollable_y : bool;        (* overflow-y hidden, auto or scroll: a scrollable overflow value in the block axis *)
  mutable clipped : bool;             (* clip: rect(...), clip-path: inset(50%): not shown *)
  mutable clip_inset : length array option;   (* clip-path: inset(): from the border box's top, right, bottom, left (its round: not applied) *)
  mutable vertical_align : string;     (* a keyword; "length": va_len's *)
  mutable va_len : length;            (* vertical-align's length or percentage (of the line height): raised by it *)
  (* flexbox *)
  mutable flex_direction : string;
  mutable flex_wrap : bool;
  mutable justify : string;           (* justify-content *)
  mutable align_items : string;
  mutable align_self : string;
  mutable flex_grow : float;
  mutable flex_shrink : float;
  mutable flex_basis : length;        (* Auto: from width, else the content *)
  mutable basis_content : bool;       (* flex-basis: content (max-content too) *)
  mutable basis_kw : string;          (* flex-basis: min-content ("min"), fit-content ("fit"), else "" *)
  mutable scope : int;                (* its document's (the node's id): its @font-face fonts *)
  mutable wrap_reverse : bool;        (* flex-wrap: wrap-reverse *)
  mutable align_content : string;
  mutable order : int;
  mutable row_gap : length;
  mutable column_gap : length;
  (* grid *)
  mutable grid_columns : cv list;
  mutable grid_rows : cv list;
  mutable grid_areas : string list list;
  mutable grid_row_start : cv list;    (* each a grid line: [] or auto, <integer> <ident>?, span ..., <ident> *)
  mutable grid_row_end : cv list;
  mutable grid_col_start : cv list;
  mutable grid_col_end : cv list;
  mutable grid_auto_rows : cv list;    (* the implicit grid's track sizes *)
  mutable grid_auto_columns : cv list;
  mutable grid_flow_column : bool;     (* grid-auto-flow: column (else row) *)
  mutable grid_dense : bool;           (* ... dense *)
  mutable justify_items : string;
  mutable justify_self : string;
  (* tables *)
  mutable border_spacing : float;
  mutable border_collapse : bool;
  mutable masked : bool;              (* a mask-image: the background is painted through it (mask) *)
  mutable bg : layer;                 (* background-image and the rest *)
  mutable tfm : tf list;                     (* transform's functions *)
  mutable tf_translate : tf option;          (* the translate, rotate and scale properties *)
  mutable tf_rotate : tf option;
  mutable tf_scale : tf option;
  mutable torigin : length * length;         (* transform-origin (in the border box) *)
  mutable radii : (length * length) array option;
      (* border-radius: the corners' (horizontal, vertical) radii, top
         left, top right, bottom right, bottom left; None: all square.
         (Replaced whole, never changed in place: styles share it) *)
  mutable border_image : gradient option;    (* border-image's source, when a gradient *)
  mutable fill : paint;                      (* SVG: inherited, black at first *)
  mutable stroke : paint;                    (* SVG: inherited, none at first *)
  mutable stroke_width : length;             (* SVG: inherited, 1 at first *)
  mutable svg_set : int;                     (* set on the element itself (not inherited): fill 1,
                                                stroke 2, stroke-width 4, color 8 *)
  mutable border_fill : bool;                (* border-image's fill: its middle painted too *)
  mutable border_outset : length array;      (* border-image-outset: top, right, bottom, left *)
  mutable mask : layer;               (* mask-image and the rest *)
  mutable transparent : bool;         (* opacity: 0 here or on an ancestor: nothing painted *)
  mutable own_opacity : float;        (* its opacity property (not inherited), 0 to 1 *)
  mutable aspect : float;             (* aspect-ratio: width / height; 0: auto *)
  mutable aspect_auto : bool;         (* "auto <ratio>": a picture's own ratio first *)
  (* CSS Animations: the animation-* lists, matched by index (animation-name's
     length; the others repeated as needed) *)
  mutable z_index : int option;       (* z-index: None for auto *)
  mutable a_names : string list;      (* [] : none *)
  mutable a_durs : float list;        (* seconds *)
  mutable a_delays : float list;
  mutable a_iters : float list;       (* infinity: infinite *)
  mutable a_dirs : string list;       (* normal, reverse, alternate, alternate-reverse *)
  mutable a_fills : string list;      (* none, forwards, backwards, both *)
  mutable a_timings : cv list list;   (* each a timing function's value *)
  mutable a_paused : bool list;
  (* CSS Transitions: the transition-* lists, by transition-property's *)
  mutable t_props : string list;      (* "all", or property names; [] none *)
  mutable t_durs : float list;
  mutable t_delays : float list;
  mutable t_timings : cv list list;
  mutable opacity : float;            (* what it is painted with: its own times its ancestors' *)
  mutable content : cv list option;   (* a ::before's or ::after's content *)
  mutable caption_bottom : bool;      (* caption-side: bottom *)
}

let initial () = {
  display = Inline; position = Static; float_ = "none"; color = 0x000000; color_a = 255; text_fill = Argb.none;
  bg_clip_text = false; legacy_box = false; box_vertical = false; line_clamp = 0; clamp_std = false; background = Argb.transparent;
  font_size = 16.; font_weight = 400; italic = false; font_family = "serif";
  line_height = Lh_normal; text_align = Left; legacy_align = None; text_indent = Len (0., 0.); white_space = Normal;
  overflow_wrap = Ow_normal; word_break = Wb_normal; vis = None;
  underline = false; line_through = false; overline = false; transform = No_transform;
  margin = Array.make 4 (Len (0., 0.)); padding = Array.make 4 (Len (0., 0.));
  border_width = Array.make 4 3.; border_style = Array.make 4 false; border_color = Array.make 4 Argb.none; border_declared = false;
  width = Auto; height = Auto; min_width = Auto; max_width = Auto;
  min_height = Auto; max_height = Auto; border_box = false; visible = true; pointer_events = true; will_layer = false; anim_layer = false; cursor = "auto"; text_overflow = None;
  list_style = "disc"; list_inside = false; custom = Smap.empty; custom_from = Smap.empty; custom_own = [];
  clear = "none"; inset = Array.make 4 Auto; overflow_clip = false; hides_y = false; overflow_xy = 0; overflow_bfc = false; scroll_x = false; scroll_y = false; scrollable_y = false;
  clipped = false; clip_inset = None; vertical_align = "baseline"; va_len = Len (0., 0.);
  flex_direction = "row"; flex_wrap = false; justify = "normal"; align_items = "normal";
  align_self = "auto"; flex_grow = 0.; flex_shrink = 1.; flex_basis = Auto; order = 0;
  basis_content = false; basis_kw = ""; width_kw = ""; height_kw = ""; wrap_reverse = false; align_content = "normal"; scope = 0;
  row_gap = Len (0., 0.); column_gap = Len (0., 0.);
  grid_columns = []; grid_rows = []; grid_areas = []; grid_row_start = []; grid_row_end = []; grid_col_start = []; grid_col_end = [];
  grid_auto_rows = []; grid_auto_columns = []; grid_flow_column = false; grid_dense = false;
  justify_items = "normal"; justify_self = "auto";
  border_spacing = 0.; border_collapse = false; masked = false; transparent = false; own_opacity = 1.; opacity = 1.; aspect = 0.; aspect_auto = false;
  z_index = None; a_names = []; a_durs = [ 0. ]; a_delays = [ 0. ]; a_iters = [ 1. ]; a_dirs = [ "normal" ]; a_fills = [ "none" ];
  a_timings = [ [ Tok (Ident "ease") ] ]; a_paused = [ false ];
  t_props = [ "all" ]; t_durs = [ 0. ]; t_delays = [ 0. ]; t_timings = [ [ Tok (Ident "ease") ] ];
  content = None; caption_bottom = false; bg = new_layer (); mask = new_layer (); tfm = [];
  tf_translate = None; tf_rotate = None; tf_scale = None; torigin = (Len (0., 50.), Len (0., 50.)); radii = None;
  fill = Paint_color (Argb.opaque 0); stroke = Paint_none; stroke_width = Len (1., 0.); svg_set = 0;
  border_image = None; border_fill = false; border_outset = Array.make 4 (Len (0., 0.)); extra = [] }

(* each property's initial value and whether it inherits (webref's) *)
let prop_info = lazy (
  let t = Hashtbl.create 1024 in
  (* (a shorthand's: none, "see individual properties") *)
  List.iter (fun (n, _, init, inh, _) ->
      let l = String.lowercase_ascii init in
      let init = if String.starts_with ~prefix:"see " l || String.starts_with ~prefix:"not defined" l
                    || String.starts_with ~prefix:"depends on" l then "" else init in
      Hashtbl.replace t n (init, inh)) Css_data.properties;
  t)
let prop_inherited n = match Hashtbl.find_opt (Lazy.force prop_info) n with Some (_, i) -> i | None -> false

(* a child's start: the inherited properties from its parent, the others initial *)
let inherit_from p =
  let s = initial () in
  if p.extra <> [] then s.extra <- List.filter (fun (n, _) -> prop_inherited n) p.extra;
  s.color <- p.color; s.color_a <- p.color_a; s.text_fill <- p.text_fill; s.font_size <- p.font_size; s.font_weight <- p.font_weight;
  s.italic <- p.italic; s.font_family <- p.font_family; s.line_height <- p.line_height;
  s.text_align <- p.text_align; s.legacy_align <- p.legacy_align; s.text_indent <- p.text_indent; s.white_space <- p.white_space;
  s.overflow_wrap <- p.overflow_wrap; s.word_break <- p.word_break;
  s.transform <- p.transform; s.visible <- p.visible; s.pointer_events <- p.pointer_events; s.cursor <- p.cursor; s.list_style <- p.list_style; s.list_inside <- p.list_inside;
  s.custom <- p.custom; s.custom_from <- p.custom; s.scope <- p.scope;
  s.border_spacing <- p.border_spacing;
  s.border_collapse <- p.border_collapse;
  s.transparent <- p.transparent;
  s.opacity <- p.opacity;
  s.caption_bottom <- p.caption_bottom;
  s.fill <- p.fill; s.stroke <- p.stroke; s.stroke_width <- p.stroke_width;
  (* text decorations are drawn through descendants: inherited here *)
  s.underline <- p.underline; s.line_through <- p.line_through; s.overline <- p.overline;
  s

(* two styles the same but for their custom properties (the layout reads
   none: their values are in the others, var() substituted). By [compare],
   which, unlike [=], passes over a value both share (the inherited
   custom properties, the parent's arrays): YouTube's 1600 custom
   properties compared at each element were a restyle's rechecks' time;
   a copy only when theirs are not the same, those of [b] put in [a]'s *)
let equal_but_custom (a : t) (b : t) =
  a == b
  || (try
        if a.custom == b.custom && a.custom_from == b.custom_from && a.custom_own == b.custom_own then compare a b = 0
        else compare { a with custom = b.custom; custom_from = b.custom_from; custom_own = b.custom_own } b = 0
      with Invalid_argument _ -> false)

(* two styles the same; their custom properties by how they were made
   when they can be: a page declares hundreds, every element inherits
   them (YouTube's root 1600), and an element declaring one more has a map
   of its own, which compared whole was a restyle's rechecks' time (0.4 ms
   each) *)
(* (two maps made apart, compared whole: the pairs found so, equal or
   not, the last 64, not compared whole again. A custom property set in
   an element's style attribute, YouTube's player's: every element below
   it had its map, its parent's, compared whole with the one before, the
   same two maps each time, found different at the last of 1600; its
   ~600 elements' rechecks 1.2-2 ms each on a Pi 4) *)
let custom_lock = Mutex.create ()
let custom_pairs : (cv list Smap.t * cv list Smap.t * bool) list ref = ref []
let custom_equal x y =
  x == y
  || (match Mutex.protect custom_lock (fun () ->
      List.find_map (fun (a, b, r) -> if a == x && b == y then Some r else None) !custom_pairs) with
     | Some r -> r
     | None ->
       let r = try Smap.equal ( = ) x y with Invalid_argument _ -> false in
       Mutex.protect custom_lock (fun () -> custom_pairs := (x, y, r) :: List.filteri (fun i _ -> i < 63) !custom_pairs);
       r)

let equal (a : t) (b : t) =
  a == b
  || (equal_but_custom a b
      && (a.custom == b.custom
          || (a.custom_from == b.custom_from && (try a.custom_own = b.custom_own with Invalid_argument _ -> false))
          || custom_equal a.custom b.custom))

let copy s = { s with margin = Array.copy s.margin; padding = Array.copy s.padding;
                      border_width = Array.copy s.border_width; border_style = Array.copy s.border_style;
                      border_color = Array.copy s.border_color }

(* a copy that shares nothing mutable with [s] (the matched-properties
   cache's: its entry and each element given it changed apart, by an
   animation's values say) *)
let copy_all s = { (copy s) with inset = Array.copy s.inset; border_outset = Array.copy s.border_outset;
                                 clip_inset = Option.map Array.copy s.clip_inset; radii = Option.map Array.copy s.radii;
                                 bg = copy_layer s.bg; mask = copy_layer s.mask }


(* ARIADNE_STYLE_CHECK's: each style the matched-properties cache gave,
   computed again and compared (Ariadne sets it; the counts taken) *)
let mpc_check = ref false
let mpc_checked = Atomic.make 0 and mpc_differ = Atomic.make 0

(* the border's used width: 0 without a visible style *)
let border s i = if s.border_style.(i) then s.border_width.(i) else 0.

(* ---- the context values are resolved in ---- *)

type ctx = {
  vw : float; vh : float;           (* the viewport *)
  root_fs : float;                  (* the root element's font size, for rem *)
  fs : float;                       (* the element's font size, for em *)
  parent_fs : float;
}

(* ---- colours ---- *)

let named_colors = [
  "aliceblue", 0xF0F8FF; "antiquewhite", 0xFAEBD7; "aqua", 0x00FFFF; "aquamarine", 0x7FFFD4;
  "azure", 0xF0FFFF; "beige", 0xF5F5DC; "bisque", 0xFFE4C4; "black", 0x000000;
  "blanchedalmond", 0xFFEBCD; "blue", 0x0000FF; "blueviolet", 0x8A2BE2; "brown", 0xA52A2A;
  "burlywood", 0xDEB887; "cadetblue", 0x5F9EA0; "chartreuse", 0x7FFF00; "chocolate", 0xD2691E;
  "coral", 0xFF7F50; "cornflowerblue", 0x6495ED; "cornsilk", 0xFFF8DC; "crimson", 0xDC143C;
  "cyan", 0x00FFFF; "darkblue", 0x00008B; "darkcyan", 0x008B8B; "darkgoldenrod", 0xB8860B;
  "darkgray", 0xA9A9A9; "darkgreen", 0x006400; "darkgrey", 0xA9A9A9; "darkkhaki", 0xBDB76B;
  "darkmagenta", 0x8B008B; "darkolivegreen", 0x556B2F; "darkorange", 0xFF8C00;
  "darkorchid", 0x9932CC; "darkred", 0x8B0000; "darksalmon", 0xE9967A; "darkseagreen", 0x8FBC8F;
  "darkslateblue", 0x483D8B; "darkslategray", 0x2F4F4F; "darkslategrey", 0x2F4F4F;
  "darkturquoise", 0x00CED1; "darkviolet", 0x9400D3; "deeppink", 0xFF1493; "deepskyblue", 0x00BFFF;
  "dimgray", 0x696969; "dimgrey", 0x696969; "dodgerblue", 0x1E90FF; "firebrick", 0xB22222;
  "floralwhite", 0xFFFAF0; "forestgreen", 0x228B22; "fuchsia", 0xFF00FF; "gainsboro", 0xDCDCDC;
  "ghostwhite", 0xF8F8FF; "gold", 0xFFD700; "goldenrod", 0xDAA520; "gray", 0x808080;
  "green", 0x008000; "greenyellow", 0xADFF2F; "grey", 0x808080; "honeydew", 0xF0FFF0;
  "hotpink", 0xFF69B4; "indianred", 0xCD5C5C; "indigo", 0x4B0082; "ivory", 0xFFFFF0;
  "khaki", 0xF0E68C; "lavender", 0xE6E6FA; "lavenderblush", 0xFFF0F5; "lawngreen", 0x7CFC00;
  "lemonchiffon", 0xFFFACD; "lightblue", 0xADD8E6; "lightcoral", 0xF08080; "lightcyan", 0xE0FFFF;
  "lightgoldenrodyellow", 0xFAFAD2; "lightgray", 0xD3D3D3; "lightgreen", 0x90EE90;
  "lightgrey", 0xD3D3D3; "lightpink", 0xFFB6C1; "lightsalmon", 0xFFA07A; "lightseagreen", 0x20B2AA;
  "lightskyblue", 0x87CEFA; "lightslategray", 0x778899; "lightslategrey", 0x778899;
  "lightsteelblue", 0xB0C4DE; "lightyellow", 0xFFFFE0; "lime", 0x00FF00; "limegreen", 0x32CD32;
  "linen", 0xFAF0E6; "magenta", 0xFF00FF; "maroon", 0x800000; "mediumaquamarine", 0x66CDAA;
  "mediumblue", 0x0000CD; "mediumorchid", 0xBA55D3; "mediumpurple", 0x9370DB;
  "mediumseagreen", 0x3CB371; "mediumslateblue", 0x7B68EE; "mediumspringgreen", 0x00FA9A;
  "mediumturquoise", 0x48D1CC; "mediumvioletred", 0xC71585; "midnightblue", 0x191970;
  "mintcream", 0xF5FFFA; "mistyrose", 0xFFE4E1; "moccasin", 0xFFE4B5; "navajowhite", 0xFFDEAD;
  "navy", 0x000080; "oldlace", 0xFDF5E6; "olive", 0x808000; "olivedrab", 0x6B8E23;
  "orange", 0xFFA500; "orangered", 0xFF4500; "orchid", 0xDA70D6; "palegoldenrod", 0xEEE8AA;
  "palegreen", 0x98FB98; "paleturquoise", 0xAFEEEE; "palevioletred", 0xDB7093;
  "papayawhip", 0xFFEFD5; "peachpuff", 0xFFDAB9; "peru", 0xCD853F; "pink", 0xFFC0CB;
  "plum", 0xDDA0DD; "powderblue", 0xB0E0E6; "purple", 0x800080; "rebeccapurple", 0x663399;
  "red", 0xFF0000; "rosybrown", 0xBC8F8F; "royalblue", 0x4169E1; "saddlebrown", 0x8B4513;
  "salmon", 0xFA8072; "sandybrown", 0xF4A460; "seagreen", 0x2E8B57; "seashell", 0xFFF5EE;
  "sienna", 0xA0522D; "silver", 0xC0C0C0; "skyblue", 0x87CEEB; "slateblue", 0x6A5ACD;
  "slategray", 0x708090; "slategrey", 0x708090; "snow", 0xFFFAFA; "springgreen", 0x00FF7F;
  "steelblue", 0x4682B4; "tan", 0xD2B48C; "teal", 0x008080; "thistle", 0xD8BFD8;
  "tomato", 0xFF6347; "turquoise", 0x40E0D0; "violet", 0xEE82EE; "wheat", 0xF5DEB3;
  "white", 0xFFFFFF; "whitesmoke", 0xF5F5F5; "yellow", 0xFFFF00; "yellowgreen", 0x9ACD32;
  (* system colours, as a light theme draws them *)
  "canvas", 0xFFFFFF; "canvastext", 0x000000; "linktext", 0x0000EE; "visitedtext", 0x551A8B;
  "activetext", 0xFF0000; "buttonface", 0xEFEFEF; "buttontext", 0x000000;
  "buttonborder", 0x767676; "field", 0xFFFFFF; "fieldtext", 0x000000; "graytext", 0x808080;
  "highlight", 0x3399FF; "highlighttext", 0xFFFFFF; "mark", 0xFFFF00; "marktext", 0x000000 ]

let opaque = Argb.opaque
let clamp lo hi v = if v < lo then lo else if v > hi then hi else v

(* the numbers of rgb() and hsl(), with commas or not, and "/ alpha" *)
let numbers args =
  List.filter_map (function
      | Tok (Number (v, _)) -> Some (`N v) | Tok (Percentage v) -> Some (`P v)
      | Tok (Dimension (v, "deg")) -> Some (`N v)
      | Tok (Dimension (v, "turn")) -> Some (`N (v *. 360.))
      | Tok (Ident "none") -> Some (`N 0.)
      | _ -> None) args

let hsl_to_rgb h s l =
  let h = Float.rem (Float.rem h 360. +. 360.) 360. /. 360. and s = s /. 100. and l = l /. 100. in
  let q = if l < 0.5 then l *. (1. +. s) else l +. s -. l *. s in
  let p = 2. *. l -. q in
  let hue t = let t = if t < 0. then t +. 1. else if t > 1. then t -. 1. else t in
    if t < 1. /. 6. then p +. (q -. p) *. 6. *. t
    else if t < 0.5 then q
    else if t < 2. /. 3. then p +. (q -. p) *. (2. /. 3. -. t) *. 6.
    else p in
  let c v = clamp 0 255 (int_of_float (Float.round (v *. 255.))) in
  (c (hue (h +. 1. /. 3.)) lsl 16) lor (c (hue h) lsl 8) lor c (hue (h -. 1. /. 3.))

(* a colour, as 0xAARRGGBB; [current] for currentcolor *)
let rec color ~current (v : cv list) : Argb.t option =
  match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident name) ] ->
    (match String.lowercase_ascii name with
     | "transparent" -> Some Argb.transparent
     | "currentcolor" -> Some (opaque current)
     | n -> Option.map opaque (List.assoc_opt n named_colors))
  | [ Tok (Hash (h, _)) ] ->
    let hex s = int_of_string_opt ("0x" ^ s) in
    let d i = String.make 2 h.[i] in
    (match String.length h with
     | 3 -> Option.map opaque (hex (d 0 ^ d 1 ^ d 2))
     | 4 -> (match hex (d 0 ^ d 1 ^ d 2), hex (d 3) with
         | Some rgb, Some a -> Some (Argb.make a rgb) | _ -> None)
     | 6 -> Option.map opaque (hex h)
     | 8 -> (match hex (String.sub h 0 6), hex (String.sub h 6 2) with
         | Some rgb, Some a -> Some (Argb.make a rgb) | _ -> None)
     | _ -> None)
  | [ Func (("rgb" | "rgba"), args) ] ->
    let ch = function `N v -> clamp 0 255 (int_of_float (Float.round v))
                    | `P p -> clamp 0 255 (int_of_float (Float.round (p *. 2.55))) in
    let alpha = function `N a -> clamp 0 255 (int_of_float (Float.round (a *. 255.)))
                       | `P p -> clamp 0 255 (int_of_float (Float.round (p *. 2.55))) in
    (match numbers args with
     | [ r; g; b ] -> Some (opaque ((ch r lsl 16) lor (ch g lsl 8) lor ch b))
     | [ r; g; b; a ] -> Some (Argb.make (alpha a) ((ch r lsl 16) lor (ch g lsl 8) lor ch b))
     | _ -> None)
  | [ Func (("hsl" | "hsla"), args) ] ->
    let v = function `N v | `P v -> v in
    (match numbers args with
     | [ h; s; l ] -> Some (opaque (hsl_to_rgb (v h) (v s) (v l)))
     | [ h; s; l; a ] ->
       let a = match a with `N a -> a | `P p -> p /. 100. in
       Some (Argb.make (clamp 0 255 (int_of_float (a *. 255.))) (hsl_to_rgb (v h) (v s) (v l)))
     | _ -> None)
  | [ Func ("light-dark", args) ] ->
    (* a light theme: the first *)
    let rec first acc = function
      | Tok Comma :: _ -> List.rev acc | c :: r -> first (c :: acc) r | [] -> List.rev acc in
    color ~current (first [] args)
  | _ -> None

(* ---- lengths, with calc() ---- *)

(* a linear form: px + pct% ; or a plain number *)
type num = Px of float * float | Num of float

let rec length_value ctx (v : cv) : num option =
  match v with
  | Tok (Dimension (x, unit)) ->
    let px = match unit with
      | "px" -> Some x | "em" -> Some (x *. ctx.fs) | "rem" -> Some (x *. ctx.root_fs)
      | "ex" | "ch" | "ic" | "cap" -> Some (x *. ctx.fs *. 0.5) | "lh" -> Some (x *. ctx.fs *. 1.2)
      | "rlh" -> Some (x *. ctx.root_fs *. 1.2)
      | "vw" | "svw" | "lvw" | "dvw" -> Some (x *. ctx.vw /. 100.)
      | "vh" | "svh" | "lvh" | "dvh" -> Some (x *. ctx.vh /. 100.)
      | "vmin" -> Some (x *. Float.min ctx.vw ctx.vh /. 100.)
      | "vmax" -> Some (x *. Float.max ctx.vw ctx.vh /. 100.)
      | "pt" -> Some (x *. 4. /. 3.) | "pc" -> Some (x *. 16.) | "in" -> Some (x *. 96.)
      | "cm" -> Some (x *. 96. /. 2.54) | "mm" -> Some (x *. 96. /. 25.4) | "q" -> Some (x *. 96. /. 101.6)
      | _ -> None in
    Option.map (fun p -> Px (p, 0.)) px
  | Tok (Percentage p) -> Some (Px (0., p))
  | Tok (Number (x, _)) -> Some (Num x)
  | Func ("calc", args) -> calc ctx args
  | Css.Block ('(', args) -> calc ctx args
  | Func (("min" | "max" as f), args) ->
    let parts = split_commas args in
    let vals = List.filter_map (calc ctx) parts in
    if List.length vals <> List.length parts || vals = [] then None
    else if List.for_all (function Px (_, 0.) -> true | Num _ -> true | _ -> false) vals then
      let v = List.map (function Px (p, _) -> p | Num n -> n) vals in
      let pick = if f = "min" then List.fold_left Float.min Float.infinity v
        else List.fold_left Float.max Float.neg_infinity v in
      Some (Px (pick, 0.))
    else Some (List.hd vals)
  | Func ("clamp", args) ->
    (match List.map (calc ctx) (split_commas args) with
     | [ Some (Px (lo, 0.)); Some (Px (v, 0.)); Some (Px (hi, 0.)) ] -> Some (Px (Float.max lo (Float.min v hi), 0.))
     | [ _; Some v; _ ] -> Some v
     | _ -> None)
  | _ -> None

and split_commas args =
  let rec go acc cur = function
    | [] -> List.rev (List.rev cur :: acc)
    | Tok Comma :: r -> go (List.rev cur :: acc) [] r
    | c :: r -> go acc (c :: cur) r in
  go [] [] args

(* + - * / with the usual precedence; the operands lengths or numbers *)
and calc ctx (args : cv list) : num option =
  let toks = List.filter (fun c -> c <> Tok Whitespace) args in
  let mul a b = match a, b with
    | Px (p, q), Num n | Num n, Px (p, q) -> Some (Px (p *. n, q *. n))
    | Num a, Num b -> Some (Num (a *. b)) | _ -> None in
  let div a b = match a, b with
    | Px (p, q), Num n when n <> 0. -> Some (Px (p /. n, q /. n))
    | Num a, Num b when b <> 0. -> Some (Num (a /. b)) | _ -> None in
  let add a b sign = match a, b with
    | Px (p, q), Px (r, s) -> Some (Px (p +. sign *. r, q +. sign *. s))
    | Num a, Num b -> Some (Num (a +. sign *. b))
    | Px (p, q), Num 0. | Num 0., Px (p, q) -> Some (Px (p, q))
    | _ -> None in
  (* a product: operand (op operand)* *)
  let rec product = function
    | x :: rest ->
      (match length_value ctx x with
       | None -> (None, [])
       | Some v ->
         let rec more v = function
           | Tok (Delim "*") :: y :: r -> (match Option.bind (length_value ctx y) (mul v) with
               | Some v -> more v r | None -> (None, []))
           | Tok (Delim "/") :: y :: r -> (match Option.bind (length_value ctx y) (div v) with
               | Some v -> more v r | None -> (None, []))
           | r -> (Some v, r) in
         more v rest)
    | [] -> (None, []) in
  let rec sum acc = function
    | [] -> acc
    | Tok (Delim "+") :: r -> (match product r with
        | Some v, r -> (match Option.bind acc (fun a -> add a v 1.) with Some s -> sum (Some s) r | None -> None)
        | None, _ -> None)
    | Tok (Delim "-") :: r -> (match product r with
        | Some v, r -> (match Option.bind acc (fun a -> add a v (-1.)) with Some s -> sum (Some s) r | None -> None)
        | None, _ -> None)
    | Tok (Number (x, _)) :: r when x < 0. && acc <> None ->
      (* "a -2px" written without a space after the sign: a sum too *)
      sum acc (Tok (Delim "-") :: Tok (Number (-. x, true)) :: r)
    | Tok (Dimension (x, u)) :: r when x < 0. && acc <> None ->
      sum acc (Tok (Delim "-") :: Tok (Dimension (-. x, u)) :: r)
    | _ -> None in
  match product toks with
  | Some v, rest -> sum (Some v) rest
  | None, _ -> None

(* a size's intrinsic keyword (CSS Sizing 3), which length makes Auto:
   "fit", "min", "max", else "" *)
let size_keyword (v : cv list) =
  match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident ("fit-content" | "-moz-fit-content" | "-webkit-fit-content")) ] -> "fit"
  | [ Tok (Ident ("min-content" | "-moz-min-content" | "-webkit-min-content")) ] -> "min"
  | [ Tok (Ident ("max-content" | "-moz-max-content" | "-webkit-max-content")) ] -> "max"
  | _ -> ""

let length ctx (v : cv list) : length option =
  match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident "auto") ] | [ Tok (Ident "none") ] -> Some Auto
  | [ Tok (Ident ("fit-content" | "max-content" | "min-content" | "stretch" | "-webkit-fill-available"
                 | "-moz-fit-content" | "-webkit-fit-content" | "-moz-max-content" | "-webkit-max-content"
                 | "-moz-min-content" | "-webkit-min-content")) ] -> Some Auto
  (* (0%: a percentage still, its zero negative: it equals 0 everywhere,
     but a percentage of an indefinite size is not resolved; Float.sign_bit) *)
  | [ Tok (Percentage z) ] when z = 0. -> Some (Len (0., -0.))
  | [ x ] -> (match length_value ctx x with
      | Some (Px (p, q)) -> Some (Len (p, q))
      | Some (Num 0.) -> Some (Len (0., 0.))
      | _ -> None)
  | _ -> None

(* ---- var() ---- *)

(* var(--name, fallback) replaced by the custom property's value; [None]
   when a reference has no value and no fallback (the declaration is then
   invalid at computed-value time: as if unset). A custom property that
   refers to itself, directly or not (Wikipedia's [--x: var(--x, 1rem)]),
   or whose value cannot be substituted, has no value: the fallback holds
   (CSS Variables, 2.3: dependency cycles) *)
let rec substitute ?(seen = []) custom depth (v : cv list) : cv list option =
  if depth > 16 then None
  else
    let failed = ref false in
    let rec go = function
      | Func ("var", args) ->
        let name, fallback = match Css.trim args with
          | Tok (Ident n) :: rest ->
            let rec after_comma = function
              | Tok Comma :: r -> Some r | Tok Whitespace :: r -> after_comma r | _ -> None in
            (n, after_comma rest)
          | _ -> ("", None) in
        let value =
          if List.mem name seen then None
          else Option.bind (Smap.find_opt name custom)
              (substitute ~seen:(name :: seen) custom (depth + 1)) in
        (match value with
         | Some v -> v
         | None -> (match fallback with
             | Some f -> (match substitute ~seen custom (depth + 1) f with Some v -> v | None -> failed := true; [])
             | None -> failed := true; []))
      | Func (f, args) -> [ Func (f, List.concat_map go args) ]
      | Css.Block (c, inner) -> [ Css.Block (c, List.concat_map go inner) ]
      | t -> [ t ] in
    let out = List.concat_map go v in
    if !failed then None else Some out

let rec has_var = function
  | [] -> false
  | Func ("var", _) :: _ -> true
  | (Func (_, a) | Css.Block (_, a)) :: r -> has_var a || has_var r
  | _ :: r -> has_var r

(* ---- applying a declaration ---- *)

let idents v = List.filter_map (function Tok (Ident i) -> Some (String.lowercase_ascii i) | _ -> None) v
let ident v = match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident i) ] -> Some (String.lowercase_ascii i) | _ -> None

(* the space-separated parts of a value (top level) *)
let parts v =
  let rec go acc cur = function
    | [] -> List.rev (if cur = [] then acc else List.rev cur :: acc)
    | Tok Whitespace :: r -> go (if cur = [] then acc else List.rev cur :: acc) [] r
    | c :: r -> go acc (c :: cur) r in
  go [] [] v

(* ---- grid values ---- *)
let trim v =
  let rec drop = function Tok Whitespace :: r -> drop r | l -> l in
  List.rev (drop (List.rev (drop v)))
(* a value's parts between top-level slashes *)
let slashes v =
  let rec go acc cur = function
    | [] -> List.rev (List.rev cur :: acc)
    | Tok (Delim "/") :: r -> go (List.rev cur :: acc) [] r
    | c :: r -> go acc (c :: cur) r in
  List.map trim (go [] [] v)
(* none: no tracks *)
let none_empty v = match ident v with Some "none" -> [] | _ -> trim v
(* a grid line that is a name alone (grid-row's end then the same name) *)
let line_name p = match List.filter (fun c -> c <> Tok Whitespace) p with
  | [ Tok (Ident i) ] -> not (List.mem (String.lowercase_ascii i) [ "auto"; "span" ])
  | _ -> false
let areas_of v = List.filter_map (function
    | Tok (String row) -> Some (List.filter (fun x -> x <> "") (String.split_on_char ' ' row))
    | _ -> None) v
(* grid-template: none, rows / columns, or areas' strings each with its
   row's size (auto if none) and names, / columns *)
let grid_template s v =
  match ident v with
  | Some "none" -> s.grid_rows <- []; s.grid_columns <- []; s.grid_areas <- []
  | _ ->
    let ps = slashes v in
    let a = Option.value (List.nth_opt ps 0) ~default:[] and b = Option.value (List.nth_opt ps 1) ~default:[] in
    if List.exists (function Tok (String _) -> true | _ -> false) a then begin
      s.grid_areas <- areas_of a;
      (* the rows: each string's size, else auto; the names kept *)
      let rec rows acc = function
        | [] -> List.rev acc
        | Tok (String _) :: r ->
          let rec size = function
            | Tok Whitespace :: r -> size r
            | (Tok (Dimension _ | Percentage _ | Number _ | Ident _) | Func _) as t :: r -> Some (t, r)
            | _ -> None in
          (match size r with
           | Some (t, r') -> rows (t :: Tok Whitespace :: acc) r'
           | None -> rows (Tok (Ident "auto") :: Tok Whitespace :: acc) r)
        | (Css.Block ('[', _) as blk) :: r -> rows (Tok Whitespace :: blk :: acc) r
        | _ :: r -> rows acc r in
      s.grid_rows <- trim (rows [] a);
      s.grid_columns <- none_empty b
    end else begin
      s.grid_areas <- []; s.grid_rows <- none_empty a; s.grid_columns <- none_empty b
    end

(* 1 to 4 values for top, right, bottom, left *)
let four = function
  | [ a ] -> Some [| a; a; a; a |]
  | [ a; b ] -> Some [| a; b; a; b |]
  | [ a; b; c ] -> Some [| a; b; c; b |]
  | [ a; b; c; d ] -> Some [| a; b; c; d |]
  | _ -> None

let display_of = function
  | "none" -> Some None_ | "contents" -> Some Contents | "block" | "flow-root" | "flow" -> Some Block
  | "inline" -> Some Inline | "inline-block" -> Some Inline_block | "list-item" -> Some List_item
  | "table" | "inline-table" -> Some Table | "table-row" -> Some Table_row | "table-cell" -> Some Table_cell
  | "table-row-group" | "table-header-group" | "table-footer-group" -> Some Table_group
  | "table-caption" -> Some Table_caption | "table-column" | "table-column-group" -> Some Table_column
  | "flex" | "-webkit-box" | "-webkit-flex" | "-ms-flexbox" -> Some Flex
  | "inline-flex" | "-webkit-inline-flex" | "-webkit-inline-box" -> Some Inline_flex
  | "grid" | "-ms-grid" -> Some Grid | "inline-grid" -> Some Inline_grid
  | "ruby" | "ruby-base" | "ruby-text" -> Some Inline
  | _ -> None

let font_size_of ctx v =
  match ident v with
  | Some "xx-small" -> Some 9. | Some "x-small" -> Some 10. | Some "small" -> Some 13.
  | Some "medium" -> Some 16. | Some "large" -> Some 18. | Some "x-large" -> Some 24.
  | Some "xx-large" -> Some 32. | Some "xxx-large" -> Some 48.
  | Some "smaller" -> Some (ctx.parent_fs /. 1.2) | Some "larger" -> Some (ctx.parent_fs *. 1.2)
  | _ ->
    (* em and % of the parent's size *)
    let ctx' = { ctx with fs = ctx.parent_fs } in
    match length ctx' v with
    | Some (Len (px, pct)) -> Some (px +. pct *. ctx.parent_fs /. 100.)
    | _ -> None

let weight_of = function
  | "normal" -> Some 400 | "bold" -> Some 700 | "bolder" -> Some 700 | "lighter" -> Some 300
  | _ -> None

let apply_font_shorthand ctx s v =
  (* [style] [variant] [weight] size[/line-height] family *)
  let rec go = function
    | Tok (Ident i) :: r when List.mem (String.lowercase_ascii i) [ "italic"; "oblique" ] -> s.italic <- true; go r
    | Tok (Ident i) :: r when List.mem (String.lowercase_ascii i) [ "normal"; "small-caps" ] -> go r
    | Tok (Ident i) :: r when weight_of (String.lowercase_ascii i) <> None ->
      s.font_weight <- Option.get (weight_of (String.lowercase_ascii i)); go r
    | Tok (Number (w, true)) :: r when w >= 100. && w <= 1000. -> s.font_weight <- int_of_float w; go r
    | Tok Whitespace :: r -> go r
    | r -> r in
  (* the shorthand resets what it does not give *)
  s.italic <- false; s.font_weight <- 400; s.line_height <- Lh_normal;
  let rest = go v in
  let skip_ws = List.filter (fun c -> c <> Tok Whitespace) in
  match rest with
  | size :: r ->
    (match font_size_of ctx [ size ] with
     | Some fs -> s.font_size <- fs;
       let r = match r with Tok Whitespace :: r -> r | r -> r in
       let family =
         match r with
         | Tok (Delim "/") :: r ->
           (match skip_ws (List.filteri (fun i _ -> i < 2) r) |> List.hd |> fun lh -> lh with
            | Tok (Number (f, _)) -> s.line_height <- Lh_factor f
            | Tok (Ident "normal") -> s.line_height <- Lh_normal
            | x -> (match length { ctx with fs } [ x ] with
                | Some (Len (px, pct)) -> s.line_height <- Lh_px (px +. pct *. fs /. 100.)
                | _ -> ())
            | exception _ -> ());
           (* past the line height *)
           let rec drop = function Tok Whitespace :: r -> drop r | _ :: r -> r | [] -> [] in
           drop r
         | r -> r in
       let fam = String.trim (Css.to_string family) in
       if fam <> "" then s.font_family <- fam
     | None -> ())
  | [] -> ()

let set_border_width ctx s i v =
  match ident v with
  | Some "thin" -> s.border_width.(i) <- 1.
  | Some "medium" -> s.border_width.(i) <- 3.
  | Some "thick" -> s.border_width.(i) <- 5.
  | _ -> (match length ctx v with Some (Len (px, _)) -> s.border_width.(i) <- Float.max 0. px | _ -> ())

let set_border_style s i v =
  match ident v with
  | Some st -> s.border_style.(i) <- st <> "none" && st <> "hidden"
  | None -> ()

let set_border_color s i v =
  match color ~current:s.color v with Some c -> s.border_color.(i) <- c | None -> ()

(* a border shorthand: its parts in any order *)
let border_shorthand ctx s sides v =
  List.iter (fun p ->
      match p with
      | [ Tok (Ident st) ] when List.mem (String.lowercase_ascii st)
            [ "none"; "hidden"; "solid"; "dashed"; "dotted"; "double"; "groove"; "ridge"; "inset"; "outset" ] ->
        List.iter (fun i -> set_border_style s i p) sides
      | [ Tok (Ident w) ] when List.mem (String.lowercase_ascii w) [ "thin"; "medium"; "thick" ] ->
        List.iter (fun i -> set_border_width ctx s i p) sides
      | _ ->
        (match length ctx p with
         | Some (Len _) -> List.iter (fun i -> set_border_width ctx s i p) sides
         | _ -> List.iter (fun i -> set_border_color s i p) sides)) (parts v)

let side_index = function "top" -> 0 | "right" -> 1 | "bottom" -> 2 | "left" -> 3 | _ -> -1

(* ---- backgrounds and masks ---- *)

(* the first layer of a value (layers are separated by commas) *)
let first_layer (v : cv list) =
  let rec go acc = function
    | Tok Comma :: _ | [] -> List.rev acc
    | c :: r -> go (c :: acc) r in
  go [] v

let url_of (c : cv) = match c with
  | Tok (Url u) | Func ("url", [ Tok (String u) ]) -> Some u
  | Func ("url", args) -> (match Css.trim args with [ Tok (String u) ] -> Some u | _ -> None)
  | _ -> None

let gradient_of ~current (c : cv) =
  match c with
  | Func (("linear-gradient" | "-webkit-linear-gradient" | "repeating-linear-gradient" | "conic-gradient"
          | "radial-gradient" | "repeating-radial-gradient" | "repeating-conic-gradient" as f), args) ->
    let parts = split_commas args in
    let words p = List.filter_map (function Tok (Ident i) -> Some (String.lowercase_ascii i) | _ -> None) p in
    let direction p =
      match words p, List.filter (fun c -> c <> Tok Whitespace) p with
      | "to" :: ws, _ ->
        let has w = List.mem w ws in
        Some (match has "top", has "bottom", has "left", has "right" with
            | true, _, true, _ -> 315. | true, _, _, true -> 45. | _, true, true, _ -> 225. | _, true, _, true -> 135.
            | true, _, _, _ -> 0. | _, true, _, _ -> 180. | _, _, true, _ -> 270. | _, _, _, true -> 90.
            | _ -> 180.)
      | _, [ Tok (Dimension (a, u)) ] ->
        (match String.lowercase_ascii u with
         | "deg" -> Some a | "turn" -> Some (a *. 360.) | "rad" -> Some (a *. 180. /. Float.pi)
         | "grad" -> Some (a *. 0.9) | _ -> None)
      | _ -> None in
    let angle, stop_parts = match parts with
      | first :: rest when f <> "conic-gradient" && f <> "radial-gradient" ->
        (match direction first with Some a -> (a, rest) | None -> (180., parts))
      | first :: rest when (match words first with ("from" | "at" | "circle" | "ellipse" | "closest-side"
                                                   | "farthest-corner" | "closest-corner" | "farthest-side") :: _ -> true
                                                  | _ -> false) -> (180., rest)
      | _ -> (180., parts) in
    (* each stop: its colour, and its positions (two: a stop twice) *)
    let ctx = { vw = 0.; vh = 0.; root_fs = 16.; fs = 16.; parent_fs = 16. } in
    let stops = List.concat_map (fun p ->
        match List.filter (fun c -> c <> Tok Whitespace) p with
        | c :: pos ->
          (match color ~current [ c ] with
           | Some col ->
             (match List.filter_map (fun x -> match length ctx [ x ] with Some (Len _ as l) -> Some l | _ -> None) pos with
              | [] -> [ (col, None) ]
              | [ a ] -> [ (col, Some a) ]
              | a :: b :: _ -> [ (col, Some a); (col, Some b) ])
           | None -> [])
        | [] -> []) stop_parts in
    (match stops with
     | [] -> None
     | _ when f = "conic-gradient" || f = "radial-gradient" || f = "repeating-radial-gradient"
              || f = "repeating-conic-gradient" ->
       let n = List.length stops in
       let avg f = List.fold_left (fun a (c, _) -> a + f c) 0 stops / n in
       let ch sh c = (Argb.rgb c lsr sh) land 255 in
       Some { angle = 180.; stops = [ (Argb.make (avg Argb.alpha) ((avg (ch 16) lsl 16) lor (avg (ch 8) lsl 8) lor avg (ch 0)), None) ] }
     | _ -> Some { angle; stops })
  | _ -> None

let layer_image ?(current = 0) (l : layer) v =
  l.gradient <- None;
  match List.filter (fun c -> c <> Tok Whitespace) (first_layer v) with
  | [ c ] ->
    (match url_of c with
     | Some u -> l.image <- Some u
     | None -> l.image <- None; l.gradient <- gradient_of ~current c)
  | _ -> l.image <- None

let layer_repeat (l : layer) words =
  match words with
  | [ "repeat-x" ] -> l.rep_x <- true; l.rep_y <- false
  | [ "repeat-y" ] -> l.rep_x <- false; l.rep_y <- true
  | [ w ] -> let r = w <> "no-repeat" in l.rep_x <- r; l.rep_y <- r
  | [ a; b ] -> l.rep_x <- a <> "no-repeat"; l.rep_y <- b <> "no-repeat"
  | _ -> ()

let is_repeat w = List.mem w [ "repeat"; "no-repeat"; "repeat-x"; "repeat-y"; "space"; "round" ]

(* a position's parts (one or two: keywords, lengths, percentages) *)
let layer_position ctx (l : layer) (ps : cv list list) =
  let kw = function
    | [ Tok (Ident i) ] -> Some (String.lowercase_ascii i) | _ -> None in
  let pct p = Len (0., p) in
  let horiz = function "left" -> Some (pct 0.) | "center" -> Some (pct 50.) | "right" -> Some (pct 100.) | _ -> None in
  let vert = function "top" -> Some (pct 0.) | "center" -> Some (pct 50.) | "bottom" -> Some (pct 100.) | _ -> None in
  let len p = match length ctx p with Some (Len _ as l) -> Some l | _ -> None in
  match ps with
  | [ a ] ->
    (match kw a with
     | Some ("top" | "bottom" as k) -> l.pos_x <- pct 50.; Option.iter (fun y -> l.pos_y <- y) (vert k)
     | Some k -> Option.iter (fun x -> l.pos_x <- x) (horiz k); l.pos_y <- pct 50.
     | None -> Option.iter (fun x -> l.pos_x <- x; l.pos_y <- pct 50.) (len a))
  | a :: b :: _ ->
    let a, b = match kw a, kw b with
      | Some ("top" | "bottom"), _ | _, Some ("left" | "right") -> (b, a)
      | _ -> (a, b) in
    (match kw a with Some k -> Option.iter (fun x -> l.pos_x <- x) (horiz k)
                   | None -> Option.iter (fun x -> l.pos_x <- x) (len a));
    (match kw b with Some k -> Option.iter (fun y -> l.pos_y <- y) (vert k)
                   | None -> Option.iter (fun y -> l.pos_y <- y) (len b))
  | [] -> ()

let layer_size ctx (l : layer) (ps : cv list list) =
  match ps with
  | [ [ Tok (Ident i) ] ] when String.lowercase_ascii i = "cover" -> l.size <- Cover
  | [ [ Tok (Ident i) ] ] when String.lowercase_ascii i = "contain" -> l.size <- Contain
  | [ a ] -> (match length ctx a with Some Auto -> l.size <- Size_auto | Some w -> l.size <- Size (w, Auto) | None -> ())
  | [ a; b ] -> (match length ctx a, length ctx b with
      | Some Auto, Some Auto -> l.size <- Size_auto
      | Some w, Some h -> l.size <- Size (w, h) | _ -> ())
  | _ -> ()

(* background's or mask's shorthand: picture, repeat, position [/ size] *)
let layer_shorthand ctx (l : layer) v =
  let v = first_layer v in
  let rec split acc = function
    | Tok (Delim "/") :: r -> (List.rev acc, r)
    | c :: r -> split (c :: acc) r
    | [] -> (List.rev acc, []) in
  let before, after = split [] v in
  let ps = parts before in
  l.image <- List.find_map (function [ c ] -> url_of c | _ -> None) ps;
  l.gradient <- List.find_map (function [ c ] -> gradient_of ~current:0 c | _ -> None) ps;
  let words = List.filter_map (function [ Tok (Ident i) ] -> Some (String.lowercase_ascii i) | _ -> None) ps in
  layer_repeat l (List.filter is_repeat words);
  let position = List.filter (fun p ->
      match p with
      | [ Tok (Ident i) ] -> List.mem (String.lowercase_ascii i) [ "left"; "right"; "top"; "bottom"; "center" ]
      | [ Tok (Percentage _) ] | [ Tok (Dimension _) ] | [ Tok (Number _) ] -> true
      | [ Func ("calc", _) ] -> true
      | _ -> false) ps in
  layer_position ctx l position;
  if after <> [] then layer_size ctx l (parts after)

(* ---- CSS Animations' values ---- *)

(* a <time> in seconds (a unitless 0 is not one) *)
let anim_time (v : cv list) = match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Dimension (x, "s")) ] -> Some x
  | [ Tok (Dimension (x, "ms")) ] -> Some (x /. 1000.)
  | _ -> None

let anim_iter (v : cv list) = match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident k) ] when String.lowercase_ascii k = "infinite" -> Some infinity
  | [ Tok (Number (n, _)) ] when n >= 0. -> Some n
  | _ -> None

let anim_kw kws (v : cv list) = match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident k) ] when List.mem (String.lowercase_ascii k) kws -> Some (String.lowercase_ascii k)
  | _ -> None

(* a comma's list of one kind of value (None: one is not) *)
let anim_list f (v : cv list) =
  let parts = List.map (fun p -> f (List.filter (fun c -> c <> Tok Whitespace) p)) (split_commas v) in
  if parts <> [] && List.for_all Option.is_some parts then Some (List.filter_map Fun.id parts) else None

(* CSS Easing Functions 1: a cubic Bézier's y for an x (x1, x2 within 0
   and 1), its t found by Newton's method, else by halving *)
let cubic_bezier x1 y1 x2 y2 x =
  let bez a b t = 3. *. a *. t *. (1. -. t) *. (1. -. t) +. 3. *. b *. t *. t *. (1. -. t) +. t *. t *. t in
  let dbez a b t = 3. *. a *. (1. -. t) *. (1. -. t) +. 6. *. (b -. a) *. t *. (1. -. t) +. 3. *. (1. -. b) *. t *. t in
  if x <= 0. then (if x1 > 0. then y1 /. x1 *. x else if y1 = 0. && x2 > 0. then y2 /. x2 *. x else 0.)
  else if x >= 1. then
    (if x2 < 1. then 1. +. (y2 -. 1.) /. (x2 -. 1.) *. (x -. 1.) else if y2 = 1. && x1 < 1. then 1. +. (y1 -. 1.) /. (x1 -. 1.) *. (x -. 1.) else 1.)
  else begin
    let t = ref x and found = ref false in
    for _ = 1 to 8 do
      if not !found then begin
        let e = bez x1 x2 !t -. x in
        if Float.abs e < 1e-7 then found := true
        else let d = dbez x1 x2 !t in if Float.abs d < 1e-6 then () else t := !t -. e /. d
      end
    done;
    if not !found || !t < 0. || !t > 1. then begin
      let lo = ref 0. and hi = ref 1. in
      t := x;
      for _ = 1 to 40 do
        let v = bez x1 x2 !t in
        if v < x then lo := !t else hi := !t;
        t := (!lo +. !hi) /. 2.
      done
    end;
    bez y1 y2 !t
  end

(* the step function steps(n, position) *)
let steps n pos x =
  let n' = float n in
  let step = Float.floor (x *. n') in
  let step = if pos = "jump-start" || pos = "start" || pos = "jump-both" then step +. 1. else step in
  let jumps = match pos with "jump-both" -> n' +. 1. | "jump-none" -> n' -. 1. | _ -> n' in
  let step = if x >= 0. && step < 0. then 0. else step in
  let step = if x <= 1. && step > jumps then jumps else step in
  if jumps <= 0. then 0. else step /. jumps

(* a timing function (CSS Easing Functions 1) as its parameters: what a
   display that animates by itself (displayd's keyframes, mynos-b9xa.5) is
   given; [timing_fn] its value as a function *)
type easing = Ease_linear | Ease_bezier of float * float * float * float | Ease_steps of int * string
let easing_of (v : cv list) : easing option =
  match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident k) ] ->
    (match String.lowercase_ascii k with
     | "linear" -> Some Ease_linear
     | "ease" -> Some (Ease_bezier (0.25, 0.1, 0.25, 1.))
     | "ease-in" -> Some (Ease_bezier (0.42, 0., 1., 1.))
     | "ease-out" -> Some (Ease_bezier (0., 0., 0.58, 1.))
     | "ease-in-out" -> Some (Ease_bezier (0.42, 0., 0.58, 1.))
     | "step-start" -> Some (Ease_steps (1, "start"))
     | "step-end" -> Some (Ease_steps (1, "end"))
     | _ -> None)
  | [ Func ("cubic-bezier", args) ] ->
    (match List.map (List.filter (fun c -> c <> Tok Whitespace)) (split_commas args) with
     | [ [ Tok (Number (x1, _)) ]; [ Tok (Number (y1, _)) ]; [ Tok (Number (x2, _)) ]; [ Tok (Number (y2, _)) ] ]
       when x1 >= 0. && x1 <= 1. && x2 >= 0. && x2 <= 1. -> Some (Ease_bezier (x1, y1, x2, y2))
     | _ -> None)
  | [ Func ("steps", args) ] ->
    (match List.map (List.filter (fun c -> c <> Tok Whitespace)) (split_commas args) with
     | [ [ Tok (Number (n, true)) ] ] when n >= 1. -> Some (Ease_steps (int_of_float n, "end"))
     | [ [ Tok (Number (n, true)) ]; [ Tok (Ident p) ] ] ->
       let p = String.lowercase_ascii p in
       if List.mem p [ "start"; "end"; "jump-start"; "jump-end"; "jump-both" ] && n >= 1.
          || (p = "jump-none" && n >= 2.) then Some (Ease_steps (int_of_float n, p)) else None
     | _ -> None)
  | _ -> None
let timing_fn = function
  | Ease_linear -> Fun.id
  | Ease_bezier (x1, y1, x2, y2) -> cubic_bezier x1 y1 x2 y2
  | Ease_steps (n, p) -> steps n p
(* a timing function's value (CSS Easing Functions 1), as a function *)
let timing_of (v : cv list) : (float -> float) option = Option.map timing_fn (easing_of v)

(* a colour's channels, its alpha 0 to 255, as [color] parses it (an
   opaque one's alpha byte 255: 0 is transparent, rgba(255,255,255,0)'s;
   taking a byte of 0 for opaque made a transition from a transparent
   white start opaque, and its alpha 0.55 halfway to 0.1: bsk.edu's tabs) *)
let rgba_of c =
  let a = Argb.alpha c in
  let c = Argb.rgb c in
  (float ((c lsr 16) land 255), float ((c lsr 8) land 255), float (c land 255), float a)

let color_cv (r, g, b, a) =
  let n x = Tok (Number (Float.round x, true)) in
  if a >= 254.5 then Func ("rgb", [ n r; Tok Comma; n g; Tok Comma; n b ])
  else Func ("rgba", [ n r; Tok Comma; n g; Tok Comma; n b; Tok Comma; Tok (Number (a /. 255., false)) ])

(* a property's value in a computed style, written as a declared one: a
   transition's before-change value (CSS Transitions 1 3: the computed
   style before the change, whether or not it was transitioned then), for
   the properties pages transition most (opacity, transform, colours,
   visibility, the box's lengths); None for the others *)
let cv_length = function
  | Auto -> [ Tok (Ident "auto") ]
  | Len (px, 0.) -> [ Tok (Dimension (px, "px")) ]
  | Len (0., pc) -> [ Tok (Percentage pc) ]
  | Len (px, pc) -> [ Func ("calc", [ Tok (Dimension (px, "px")); Tok Whitespace; Tok (Delim "+"); Tok Whitespace; Tok (Percentage pc) ]) ]
let cv_tf =
  let n x = Tok (Number (x, Float.is_integer x)) and c = Tok Comma in
  let rad x = Tok (Dimension (x, "rad")) in
  function
  | Tf_translate (x, y) -> Func ("translate", cv_length x @ (c :: cv_length y))
  | Tf_scale (x, y) -> Func ("scale", [ n x; c; n y ])
  | Tf_rotate a -> Func ("rotate", [ rad a ])
  | Tf_skew (x, y) -> Func ("skew", [ rad x; c; rad y ])
  | Tf_matrix (a, b, cc, d, e, f) -> Func ("matrix", [ n a; c; n b; c; n cc; c; n d; c; n e; c; n f ])
let before_value (st : t) prop : cv list option =
  let side = function "top" -> Some 0 | "right" -> Some 1 | "bottom" -> Some 2 | "left" -> Some 3 | _ -> None in
  let after pre = if String.starts_with ~prefix:pre prop then side (String.sub prop (String.length pre) (String.length prop - String.length pre)) else None in
  match prop with
  | "opacity" -> Some [ Tok (Number (st.own_opacity, Float.is_integer st.own_opacity)) ]
  | "color" -> Some [ color_cv (rgba_of (Argb.make st.color_a st.color)) ]
  | "background-color" -> Some [ color_cv (rgba_of st.background) ]
  | "visibility" -> Some [ Tok (Ident (if st.visible then "visible" else "hidden")) ]
  | "width" -> Some (cv_length st.width)
  | "height" -> Some (cv_length st.height)
  | "min-width" -> Some (cv_length st.min_width)
  | "min-height" -> Some (cv_length st.min_height)
  | "max-width" -> Some (if st.max_width = Auto then [ Tok (Ident "none") ] else cv_length st.max_width)
  | "max-height" -> Some (if st.max_height = Auto then [ Tok (Ident "none") ] else cv_length st.max_height)
  | "transform" ->
    Some (match st.tfm with
        | [] -> [ Tok (Ident "none") ]
        | l -> List.concat (List.mapi (fun i f -> if i = 0 then [ cv_tf f ] else [ Tok Whitespace; cv_tf f ]) l))
  | _ ->
    (* (a border's side: border-top-width, its computed 0 with no style;
       border-top-color, currentcolor the element's colour) *)
    let border what = match String.split_on_char '-' prop with
      | [ "border"; sd; w ] when w = what -> side sd
      | _ -> None in
    match side prop, after "margin-", after "padding-" with
    | Some i, _, _ -> Some (cv_length st.inset.(i))
    | _, Some i, _ -> Some (cv_length st.margin.(i))
    | _, _, Some i -> Some (cv_length st.padding.(i))
    | _ ->
      match border "width", border "color" with
      | Some i, _ -> Some [ Tok (Dimension ((if st.border_style.(i) then st.border_width.(i) else 0.), "px")) ]
      | _, Some i ->
        let c = st.border_color.(i) in
        Some [ color_cv (rgba_of (if c = Argb.none then Argb.make st.color_a st.color else c)) ]
      | _ -> None

(* a shorthand of four sides' longhands: their names, top, right,
   bottom, left (CSS Transitions 1: the longhands transition) *)
let short_sides = function
  | "margin" | "padding" as p -> Some (List.map (fun sd -> p ^ "-" ^ sd) [ "top"; "right"; "bottom"; "left" ])
  | "inset" -> Some [ "top"; "right"; "bottom"; "left" ]
  | "border-width" -> Some (List.map (fun sd -> "border-" ^ sd ^ "-width") [ "top"; "right"; "bottom"; "left" ])
  | "border-color" -> Some (List.map (fun sd -> "border-" ^ sd ^ "-color") [ "top"; "right"; "bottom"; "left" ])
  | _ -> None
(* whether transition-property's [p] names a shorthand of [prop] (border
   and border-top too, for border-top-width) *)
let short_of prop p =
  (match short_sides p with Some l -> List.mem prop l | None -> false)
  || (match String.split_on_char '-' prop with
      | [ "border"; sd; ("width" | "color") ] -> p = "border" || p = "border-" ^ sd
      | _ -> false)

(* two values of a property, [t] of the way from [a] to [b] (CSS Values
   4's interpolation, token by token: numbers, lengths of one unit (a 0
   any), percentages, colours, functions of one name; None: not
   interpolable, a discrete step) *)
let rec interpolate (a : cv list) (b : cv list) t : cv list option =
  let lerp x y = x +. (y -. x) *. t in
  let solid l = List.filter (fun c -> c <> Tok Whitespace) l in
  let as_color l = match solid l with
    | [ Tok (Hash _) ] | [ Func (("rgb" | "rgba" | "hsl" | "hsla"), _) ] | [ Tok (Ident _) ] -> color ~current:0 l
    | _ -> None in
  let mix ca cb =
    let r1, g1, b1, a1 = rgba_of ca and r2, g2, b2, a2 = rgba_of cb in
    (* (premultiplied by their alpha) *)
    let a = lerp a1 a2 in
    let ch x1 x2 = if a <= 0. then 0. else (lerp (x1 *. a1) (x2 *. a2)) /. a in
    color_cv (ch r1 r2, ch g1 g2, ch b1 b2, a) in
  (* (CSS Transforms: none against a list of functions: their identities) *)
  let identity = function
    | Func (f, args) ->
      let f' = String.lowercase_ascii f in
      let one_ = String.starts_with ~prefix:"scale" f' in
      if f' = "matrix" then Func (f, [ Tok (Number (1., false)); Tok Comma; Tok (Number (0., false)); Tok Comma; Tok (Number (0., false));
                                       Tok Comma; Tok (Number (1., false)); Tok Comma; Tok (Number (0., false)); Tok Comma; Tok (Number (0., false)) ])
      else Func (f, List.map (function
          | Tok (Number _ | Percentage _) when one_ -> Tok (Number (1., false))
          | Tok (Number _) -> Tok (Number (0., false))
          | Tok (Dimension (_, u)) -> Tok (Dimension (0., u))
          | Tok (Percentage _) -> Tok (Percentage 0.)
          | c -> c) args)
    | c -> c in
  let is_none l = match solid l with [ Tok (Ident i) ] -> String.lowercase_ascii i = "none" | _ -> false in
  let funcs l = let l = solid l in l <> [] && List.for_all (function Func _ -> true | _ -> false) l in
  let a = if is_none a && funcs b then List.map identity b else a
  and b = if is_none b && funcs a then List.map identity a else b in
  match as_color a, as_color b with
  | Some ca, Some cb -> Some [ mix ca cb ]
  | _ ->
    let sa = solid a and sb = solid b in
    if List.length sa <> List.length sb then None
    else
      let one x y = match x, y with
        | _ when x = y -> Some x
        | Tok (Number (p, _)), Tok (Number (q, _)) -> Some (Tok (Number (lerp p q, false)))
        | Tok (Dimension (p, u)), Tok (Dimension (q, u')) when u = u' -> Some (Tok (Dimension (lerp p q, u)))
        | Tok (Number (0., _)), Tok (Dimension (q, u)) -> Some (Tok (Dimension (lerp 0. q, u)))
        | Tok (Dimension (p, u)), Tok (Number (0., _)) -> Some (Tok (Dimension (lerp p 0., u)))
        | Tok (Percentage p), Tok (Percentage q) -> Some (Tok (Percentage (lerp p q)))
        | Func (f, xa), Func (g, ya) when f = g -> Option.map (fun r -> Func (f, r)) (interpolate xa ya t)
        | _ -> (match as_color [ x ], as_color [ y ] with Some ca, Some cb -> Some (mix ca cb) | _ -> None) in
      let rec go = function
        | [], [] -> Some []
        | x :: xs, y :: ys -> (match one x y with Some z -> Option.map (fun r -> z :: r) (go (xs, ys)) | None -> None)
        | _ -> None in
      (* (the result in [a]'s shape: its white space kept between tokens) *)
      Option.map (fun r ->
          let r = ref r in
          List.map (fun c -> if c = Tok Whitespace then c else match !r with z :: rest -> r := rest; z | [] -> c) a)
        (go (sa, sb))

(* a length that is nothing: 0, 0% *)
let is_zero = function Len (a, b) -> a = 0. && b = 0. | _ -> false

(* a property's initial value (CSS), as declared, for an animation's
   missing keyframe: the properties animations move most; None for the
   others (their last keyframe holds) *)
let initial_value = function
  | "transform" | "-webkit-transform" | "translate" | "rotate" | "scale" | "filter" | "box-shadow" | "clip-path" ->
    Some [ Tok (Ident "none") ]
  | "opacity" | "fill-opacity" | "stroke-opacity" -> Some [ Tok (Number (1., false)) ]
  | "background-color" -> Some [ Tok (Ident "transparent") ]
  | "margin-top" | "margin-right" | "margin-bottom" | "margin-left" | "padding-top" | "padding-right"
  | "padding-bottom" | "padding-left" | "stroke-dashoffset" | "letter-spacing" | "word-spacing" ->
    Some [ Tok (Number (0., false)) ]
  | _ -> None

(* CSS Transforms' values: an angle (radians; a bare 0 too), a number (a
   percentage: its hundredth) *)
let tf_angle = function
  | Tok (Dimension (a, u)) ->
    (match String.lowercase_ascii u with
     | "deg" -> Some (a *. Float.pi /. 180.) | "rad" -> Some a | "grad" -> Some (a *. Float.pi /. 200.)
     | "turn" -> Some (a *. 2. *. Float.pi) | _ -> None)
  | Tok (Number (0., _)) -> Some 0.
  | _ -> None
let tf_number = function
  | Tok (Number (n, _)) -> Some n
  | Tok (Percentage p) -> Some (p /. 100.)
  | _ -> None

(* transform's list: each function to its 2D form; None if one is invalid *)
let transform_list ctx (v : cv list) =
  let solid l = List.filter (fun c -> c <> Tok Whitespace) l in
  let args a = List.map solid (split_commas a) in
  let len a = length ctx a in
  let one = function
    | Func (f, a) ->
      let a = args a in
      let nums = List.map (function [ c ] -> tf_number c | _ -> None) a in
      let angs = List.map (function [ c ] -> tf_angle c | _ -> None) a in
      let all l = if List.for_all Option.is_some l then Some (List.map Option.get l) else None in
      (match String.lowercase_ascii f, a with
       | ("translate" | "translate3d"), x :: rest ->
         (match len x, (match rest with y :: _ -> len y | [] -> Some (Len (0., 0.))) with
          | Some x, Some y -> Some (Tf_translate (x, y)) | _ -> None)
       | "translatex", [ x ] -> Option.map (fun x -> Tf_translate (x, Len (0., 0.))) (len x)
       | "translatey", [ y ] -> Option.map (fun y -> Tf_translate (Len (0., 0.), y)) (len y)
       | "translatez", [ _ ] -> Some (Tf_translate (Len (0., 0.), Len (0., 0.)))
       | "scale", _ -> (match all nums with Some [ x ] -> Some (Tf_scale (x, x)) | Some [ x; y ] -> Some (Tf_scale (x, y)) | _ -> None)
       | "scale3d", _ -> (match all nums with Some [ x; y; _ ] -> Some (Tf_scale (x, y)) | _ -> None)
       | "scalex", _ -> (match all nums with Some [ x ] -> Some (Tf_scale (x, 1.)) | _ -> None)
       | "scaley", _ -> (match all nums with Some [ y ] -> Some (Tf_scale (1., y)) | _ -> None)
       | "scalez", _ -> (match all nums with Some [ _ ] -> Some (Tf_scale (1., 1.)) | _ -> None)
       | ("rotate" | "rotatez"), _ -> (match all angs with Some [ r ] -> Some (Tf_rotate r) | _ -> None)
       (* (about x or y: the plane's shadow, without perspective) *)
       | "rotatex", _ -> (match all angs with Some [ r ] -> Some (Tf_scale (1., Float.cos r)) | _ -> None)
       | "rotatey", _ -> (match all angs with Some [ r ] -> Some (Tf_scale (Float.cos r, 1.)) | _ -> None)
       | "rotate3d", [ [ x ]; [ y ]; [ z ]; [ r ] ] ->
         (match tf_number x, tf_number y, tf_number z, tf_angle r with
          | Some 0., Some 0., Some z, Some r when z <> 0. -> Some (Tf_rotate (if z < 0. then -. r else r))
          | Some x, Some 0., Some 0., Some r when x <> 0. -> Some (Tf_scale (1., Float.cos r))
          | Some 0., Some y, Some 0., Some r when y <> 0. -> Some (Tf_scale (Float.cos r, 1.))
          | Some _, Some _, Some _, Some _ -> Some (Tf_scale (1., 1.))
          | _ -> None)
       | "skew", _ -> (match all angs with Some [ x ] -> Some (Tf_skew (x, 0.)) | Some [ x; y ] -> Some (Tf_skew (x, y)) | _ -> None)
       | "skewx", _ -> (match all angs with Some [ x ] -> Some (Tf_skew (x, 0.)) | _ -> None)
       | "skewy", _ -> (match all angs with Some [ y ] -> Some (Tf_skew (0., y)) | _ -> None)
       | "matrix", _ ->
         (match all (List.map (function [ Tok (Number (n, _)) ] -> Some n | _ -> None) a) with
          | Some [ a; b; c; d; e; f ] -> Some (Tf_matrix (a, b, c, d, e, f)) | _ -> None)
       | "matrix3d", _ ->
         (match all (List.map (function [ Tok (Number (n, _)) ] -> Some n | _ -> None) a) with
          | Some [ a; b; _; _; c; d; _; _; _; _; _; _; e; f; _; _ ] -> Some (Tf_matrix (a, b, c, d, e, f))
          | _ -> None)
       | "perspective", [ _ ] -> Some (Tf_scale (1., 1.))
       | _ -> None)
    | _ -> None in
  let fs = solid v in
  if fs = [] then None
  else
    let l = List.map one fs in
    if List.for_all Option.is_some l then Some (List.map Option.get l) else None

(* transform-origin: x and y (keywords, lengths, percentages; a z ignored) *)
let transform_origin ctx (v : cv list) =
  let kw = function
    | Tok (Ident i) -> (match String.lowercase_ascii i with
        | "left" -> Some (`X, 0.) | "right" -> Some (`X, 100.) | "top" -> Some (`Y, 0.) | "bottom" -> Some (`Y, 100.)
        | "center" -> Some (`C, 50.) | _ -> None)
    | _ -> None in
  let pct p = Len (0., p) in
  match parts v with
  | [] -> None
  | [ [ c ] ] ->
    (match kw c with
     | Some (`Y, p) -> Some (pct 50., pct p)
     | Some (_, p) -> Some (pct p, pct 50.)
     | None -> Option.map (fun l -> (l, pct 50.)) (length ctx [ c ]))
  | a :: b :: _ ->
    let one p = match p with [ c ] -> (match kw c with Some (k, x) -> Some (k, pct x) | None -> Option.map (fun l -> (`L, l)) (length ctx p)) | _ -> None in
    (match one a, one b with
     | Some (ka, la), Some (kb, lb) ->
       (* (a vertical keyword first, or a horizontal one second: swapped) *)
       if ka = `Y || kb = `X then Some (lb, la) else Some (la, lb)
     | _ -> None)
  | _ -> None

let rec apply ctx (s : t) (parent : t) name (v : cv list) =
  (* a CSS-wide keyword (CSS Cascade 4, 7.3), on any property with an
     initial value: the parent's computed value, as its extra keeps it (a
     property declared on it or inherited by it), or the initial value
     (one no ancestor declared); the cascade's, an animation's keyframe's,
     a transition's. One with none Ariadne knows (font-family's, the user
     agent's), the cascade's own reset's, else not applied: never taken
     for a value of the property's *)
  let keyword = match List.filter (fun c -> c <> Tok Whitespace) v with
    | [ Tok (Ident k) ] -> (match String.lowercase_ascii k with
        | ("inherit" | "initial" | "unset" | "revert" | "revert-layer") as k -> Some k | _ -> None)
    | _ -> None in
  let v = match keyword, Hashtbl.find_opt (Lazy.force prop_info) name with
    | Some k, Some (init, inh) when init <> "" ->
      let from_parent = k = "inherit" || (k <> "initial" && inh) in
      (match from_parent, List.assoc_opt name parent.extra with
       | true, Some pv -> Some pv
       | _ -> Some (Css.parse_values init))
    | Some _, _ -> None
    | None, _ -> Some v in
  match v with None -> () | Some v ->
  let len f = match length ctx v with Some l -> f l | None -> () in
  (* (a longhand's value kept as it is, for getComputedStyle: the
     properties not modelled are answered from it) *)
  (match Hashtbl.find_opt (Lazy.force prop_info) name with
   | Some (init, _) when init <> "" ->
     (* (CSS-wide keywords resolved above, a length in pixels: computed
        values) *)
     (match List.filter (fun c -> c <> Tok Whitespace) v with
      | [ Tok (Dimension (_, u)) ] as v1 when String.lowercase_ascii u <> "px" ->
        let v = match length ctx v1 with
          | Some (Len (px, pc)) when pc = 0. -> [ Tok (Dimension (px, "px")) ]
          | _ -> v in
        s.extra <- (name, v) :: List.remove_assoc name s.extra
      | _ -> s.extra <- (name, v) :: List.remove_assoc name s.extra)
   | _ -> ());
  match name with
  | "display" ->
    (* flow-root: a block with a formatting context of its own *)
    if List.mem "flow-root" (idents v) then s.overflow_bfc <- true;
    (match idents v with
     | [ d ] ->
       Option.iter (fun d' -> s.display <- d'; s.legacy_box <- (d = "-webkit-box" || d = "-webkit-inline-box")) (display_of d)
     | [ "block"; "flow-root" ] | [ "block"; "flow" ] -> s.display <- Block
     | [ "inline"; "flow-root" ] -> s.display <- Inline_block
     | [ "block"; "flex" ] -> s.display <- Flex | [ "inline"; "flex" ] -> s.display <- Inline_flex
     | [ "block"; "grid" ] -> s.display <- Grid | [ "inline"; "grid" ] -> s.display <- Inline_grid
     | [ "list-item"; "block" ] | [ "block"; "list-item" ] -> s.display <- List_item
     | _ -> ())
  | "position" ->
    (match ident v with
     | Some "static" -> s.position <- Static | Some "relative" -> s.position <- Relative
     | Some "absolute" -> s.position <- Absolute | Some "fixed" -> s.position <- Fixed
     | Some "sticky" | Some "-webkit-sticky" -> s.position <- Sticky | _ -> ())
  | "float" -> Option.iter (fun f -> s.float_ <- f) (ident v)
  | "color" ->
    (* (its alpha too: a transparent or translucent text's; currentcolor,
       the parent's) *)
    if ident v = Some "currentcolor" then (s.color <- parent.color; s.color_a <- parent.color_a)
    else
      Option.iter (fun c -> s.color <- Argb.rgb c; s.color_a <- Argb.alpha c; s.svg_set <- s.svg_set lor 8)
        (color ~current:parent.color v)
  (* the text's fill (CSS Text: its glyphs' colour, color's unless set):
     inherited *)
  | "-webkit-text-fill-color" ->
    if ident v = Some "currentcolor" then s.text_fill <- Argb.none
    else Option.iter (fun c -> s.text_fill <- c) (color ~current:s.color v)
  (* background-clip (CSS Backgrounds 4): the first layer's; text, the
     background seen only through the box's text (the others: its border box) *)
  | "background-clip" | "-webkit-background-clip" ->
    s.bg_clip_text <- ident (first_layer v) = Some "text"
  | "fill" | "stroke" ->
    let p = match ident v with
      | Some "none" -> Some Paint_none
      | Some "currentcolor" -> Some Paint_current
      | _ -> Option.map (fun c -> Paint_color c) (color ~current:s.color v) in
    (match p, name with
     | Some p, "fill" -> s.fill <- p; s.svg_set <- s.svg_set lor 1
     | Some p, _ -> s.stroke <- p; s.svg_set <- s.svg_set lor 2
     | None, _ -> ())
  | "stroke-width" ->
    (match v with
     | [ Tok (Number (n, _)) ] -> s.stroke_width <- Len (n, 0.); s.svg_set <- s.svg_set lor 4
     | _ -> Option.iter (fun l -> s.stroke_width <- l; s.svg_set <- s.svg_set lor 4) (length ctx v))
  | "background-color" -> Option.iter (fun c -> s.background <- c) (color ~current:s.color v)
  | "background" ->
    s.background <- Argb.transparent;
    s.bg_clip_text <- List.mem "text" (idents (first_layer v));
    List.iter (fun p -> match color ~current:s.color p with Some c -> s.background <- c | None -> ()) (parts v);
    s.bg <- new_layer ();
    layer_shorthand ctx s.bg v
  | "background-image" -> layer_image ~current:s.color s.bg v
  | "border-image" | "-webkit-border-image" | "border-image-source" ->
    (* the gradient (a full-width band's trick); the outset after the second / *)
    let v' = List.filter (fun c -> c <> Tok Whitespace) v in
    s.border_image <- (match v' with c :: _ -> gradient_of ~current:s.color c | [] -> None);
    if name <> "border-image-source" then s.border_fill <- List.mem "fill" (idents v);
    if name <> "border-image-source" then begin
      let rec after_slashes n = function
        | Tok (Delim "/") :: r -> if n = 1 then r else after_slashes (n - 1) r
        | _ :: r -> after_slashes n r
        | [] -> [] in
      let outset = after_slashes 2 v in
      let ls = List.filter_map (fun p -> length ctx p) (parts outset) in
      let a = Array.make 4 (Len (0., 0.)) in
      (match ls with
       | [ x ] -> Array.fill a 0 4 x
       | [ y; x ] -> a.(0) <- y; a.(2) <- y; a.(1) <- x; a.(3) <- x
       | [ t; x; b ] -> a.(0) <- t; a.(1) <- x; a.(3) <- x; a.(2) <- b
       | t :: r :: b :: l :: _ -> a.(0) <- t; a.(1) <- r; a.(2) <- b; a.(3) <- l
       | [] -> ());
      s.border_outset <- a
    end
  | "border-image-slice" -> s.border_fill <- List.mem "fill" (idents v)
  | "border-image-outset" ->
    let ls = List.filter_map (fun p -> length ctx p) (parts v) in
    let a = Array.make 4 (Len (0., 0.)) in
    (match ls with
     | [ x ] -> Array.fill a 0 4 x
     | [ y; x ] -> a.(0) <- y; a.(2) <- y; a.(1) <- x; a.(3) <- x
     | [ t; x; b ] -> a.(0) <- t; a.(1) <- x; a.(3) <- x; a.(2) <- b
     | t :: r :: b :: l :: _ -> a.(0) <- t; a.(1) <- r; a.(2) <- b; a.(3) <- l
     | [] -> ());
    s.border_outset <- a
  | "background-repeat" -> layer_repeat s.bg (idents (first_layer v))
  | "background-position" -> layer_position ctx s.bg (parts (first_layer v))
  | "background-size" -> layer_size ctx s.bg (parts (first_layer v))
  | "mask-repeat" | "-webkit-mask-repeat" -> layer_repeat s.mask (idents (first_layer v))
  | "mask-position" | "-webkit-mask-position" -> layer_position ctx s.mask (parts (first_layer v))
  | "mask-size" | "-webkit-mask-size" -> layer_size ctx s.mask (parts (first_layer v))
  | "font-size" -> Option.iter (fun fs -> s.font_size <- fs) (font_size_of ctx v)
  | "font-weight" ->
    (* (bolder, lighter: from the parent's, CSS Fonts 4's table) *)
    let p = parent.font_weight in
    (match v with
     | [ Tok (Number (w, _)) ] -> s.font_weight <- int_of_float w
     | _ when ident v = Some "bolder" -> s.font_weight <- (if p < 350 then 400 else if p < 550 then 700 else if p < 900 then 900 else p)
     | _ when ident v = Some "lighter" -> s.font_weight <- (if p < 100 then p else if p < 550 then 100 else if p < 750 then 400 else 700)
     | _ -> Option.iter (fun w -> s.font_weight <- w) (Option.bind (ident v) weight_of))
  | "font-style" ->
    (match ident v with
     | Some ("italic" | "oblique") -> s.italic <- true | Some "normal" -> s.italic <- false | _ -> ())
  | "font-family" -> s.font_family <- Css.to_string v
  | "font" -> apply_font_shorthand ctx s v
  | "line-height" ->
    (match List.filter (fun c -> c <> Tok Whitespace) v with
     | [ Tok (Ident "normal") ] -> s.line_height <- Lh_normal
     | [ Tok (Number (f, _)) ] -> s.line_height <- Lh_factor f
     | _ -> (match length ctx v with
         | Some (Len (px, pct)) -> s.line_height <- Lh_px (px +. pct *. s.font_size /. 100.)
         | _ -> ()))
  | "text-align" ->
    (match ident v with
     | Some ("left" | "start") -> s.text_align <- Left; s.legacy_align <- None
     | Some ("right" | "end") -> s.text_align <- Right; s.legacy_align <- None
     | Some "center" -> s.text_align <- Center; s.legacy_align <- None
     | Some "justify" -> s.text_align <- Justify; s.legacy_align <- None
     | Some ("-webkit-left" | "-moz-left") -> s.text_align <- Left; s.legacy_align <- Some Left
     | Some ("-webkit-right" | "-moz-right") -> s.text_align <- Right; s.legacy_align <- Some Right
     | Some ("-webkit-center" | "-moz-center") -> s.text_align <- Center; s.legacy_align <- Some Center
     | _ -> ())
  | "text-indent" -> len (fun l -> s.text_indent <- l)
  | "white-space" | "white-space-collapse" ->
    (match idents v with
     | [ "normal" ] -> s.white_space <- Normal | [ "pre" ] -> s.white_space <- Pre
     | [ "nowrap" ] -> s.white_space <- Nowrap | [ "pre-wrap" ] | [ "break-spaces" ] -> s.white_space <- Pre_wrap
     | [ "pre-line" ] -> s.white_space <- Pre_line
     | [ "preserve" ] -> s.white_space <- Pre_wrap | [ "collapse" ] -> s.white_space <- Normal
     | _ -> ())
  | "overflow-wrap" | "word-wrap" ->
    (match ident v with
     | Some "normal" -> s.overflow_wrap <- Ow_normal | Some "break-word" -> s.overflow_wrap <- Ow_break_word
     | Some "anywhere" -> s.overflow_wrap <- Ow_anywhere | _ -> ())
  | "word-break" ->
    (match ident v with
     | Some ("normal" | "manual" | "auto-phrase") -> s.word_break <- Wb_normal | Some "break-all" -> s.word_break <- Wb_break_all
     | Some "keep-all" -> s.word_break <- Wb_keep_all | Some "break-word" -> s.word_break <- Wb_break_word | _ -> ())
  | "text-wrap" | "text-wrap-mode" ->
    (match ident v with
     | Some "nowrap" -> if s.white_space = Normal then s.white_space <- Nowrap
     | Some "wrap" -> if s.white_space = Nowrap then s.white_space <- Normal
     | _ -> ())
  | "text-decoration" | "text-decoration-line" ->
    let ids = idents v in
    if List.mem "none" ids then (s.underline <- false; s.line_through <- false; s.overline <- false)
    else begin
      if List.mem "underline" ids then s.underline <- true;
      if List.mem "line-through" ids then s.line_through <- true;
      if List.mem "overline" ids then s.overline <- true
    end
  | "text-transform" ->
    (match ident v with
     | Some "uppercase" -> s.transform <- Upper | Some "lowercase" -> s.transform <- Lower
     | Some "capitalize" -> s.transform <- Capitalize | Some "none" -> s.transform <- No_transform
     | _ -> ())
  | "margin" | "padding" ->
    (match four (List.map (fun p -> length ctx p) (parts v)) with
     | Some ls when Array.for_all Option.is_some ls ->
       let ls = Array.map Option.get ls in
       if name = "margin" then s.margin <- ls else s.padding <- Array.map (function Auto -> Len (0., 0.) | l -> l) ls
     | _ -> ())
  | "margin-top" | "margin-right" | "margin-bottom" | "margin-left" ->
    len (fun l -> s.margin.(side_index (String.sub name 7 (String.length name - 7))) <- l)
  | "padding-top" | "padding-right" | "padding-bottom" | "padding-left" ->
    len (fun l -> s.padding.(side_index (String.sub name 8 (String.length name - 8))) <- l)
  | "margin-block" | "margin-inline" | "padding-block" | "padding-inline" ->
    let is_margin = String.starts_with ~prefix:"margin" name in
    let sides = if String.ends_with ~suffix:"block" name then (0, 2) else (3, 1) in
    (match List.map (length ctx) (parts v) with
     | [ Some a ] -> apply_pair s is_margin sides a a
     | [ Some a; Some b ] -> apply_pair s is_margin sides a b
     | _ -> ())
  | "margin-block-start" -> len (fun l -> s.margin.(0) <- l)
  | "margin-block-end" -> len (fun l -> s.margin.(2) <- l)
  | "margin-inline-start" -> len (fun l -> s.margin.(3) <- l)
  | "margin-inline-end" -> len (fun l -> s.margin.(1) <- l)
  | "padding-block-start" -> len (fun l -> s.padding.(0) <- l)
  | "padding-block-end" -> len (fun l -> s.padding.(2) <- l)
  | "padding-inline-start" -> len (fun l -> s.padding.(3) <- l)
  | "padding-inline-end" -> len (fun l -> s.padding.(1) <- l)
  | "-ariadne-border-declared" -> s.border_declared <- true
  | "border" -> border_shorthand ctx s [ 0; 1; 2; 3 ] v
  | "border-top" | "border-right" | "border-bottom" | "border-left" ->
    border_shorthand ctx s [ side_index (String.sub name 7 (String.length name - 7)) ] v
  | "border-block" -> border_shorthand ctx s [ 0; 2 ] v
  | "border-inline" -> border_shorthand ctx s [ 1; 3 ] v
  | "border-block-start" -> border_shorthand ctx s [ 0 ] v
  | "border-block-end" -> border_shorthand ctx s [ 2 ] v
  | "border-inline-start" -> border_shorthand ctx s [ 3 ] v
  | "border-inline-end" -> border_shorthand ctx s [ 1 ] v
  | "border-width" | "border-style" | "border-color" ->
    (match four (parts v) with
     | Some ps ->
       Array.iteri (fun i p ->
           match name with
           | "border-width" -> set_border_width ctx s i p
           | "border-style" -> set_border_style s i p
           | _ -> set_border_color s i p) ps
     | None -> ())
  | "border-top-width" | "border-right-width" | "border-bottom-width" | "border-left-width" ->
    set_border_width ctx s (side_index (List.nth (String.split_on_char '-' name) 1)) v
  | "border-top-style" | "border-right-style" | "border-bottom-style" | "border-left-style" ->
    set_border_style s (side_index (List.nth (String.split_on_char '-' name) 1)) v
  | "border-top-color" | "border-right-color" | "border-bottom-color" | "border-left-color" ->
    set_border_color s (side_index (List.nth (String.split_on_char '-' name) 1)) v
  | "width" -> len (fun l -> s.width <- l; s.width_kw <- size_keyword v)
  | "height" -> len (fun l -> s.height <- l; s.height_kw <- size_keyword v)
  | "min-width" -> len (fun l -> s.min_width <- l)
  | "max-width" -> len (fun l -> s.max_width <- l)
  | "min-height" -> len (fun l -> s.min_height <- l)
  | "max-height" -> len (fun l -> s.max_height <- l)
  | "inline-size" -> apply ctx s parent "width" v
  | "block-size" -> apply ctx s parent "height" v
  | "max-inline-size" -> apply ctx s parent "max-width" v
  | "min-inline-size" -> apply ctx s parent "min-width" v
  | "box-sizing" ->
    (match ident v with Some "border-box" -> s.border_box <- true | Some "content-box" -> s.border_box <- false | _ -> ())
  | "visibility" ->
    (match ident v with
     | Some "visible" -> s.visible <- true | Some ("hidden" | "collapse") -> s.visible <- false | _ -> ())
  (* (CSS UI 4; SVG's values all but none hit as auto does here) *)
  | "pointer-events" ->
    (match ident v with Some "none" -> s.pointer_events <- false | Some _ -> s.pointer_events <- true | None -> ())
  (* will-change (CSS Will Change 1): the properties a page says it will
     change; those a display can animate by itself make a layer *)
  | "will-change" ->
    s.will_layer <- List.exists (fun k -> List.mem (String.lowercase_ascii k) [ "transform"; "translate"; "rotate"; "scale"; "opacity" ]) (idents v)
  (* cursor (CSS UI 4, 8.1): images (none drawn) then a keyword, the one
     shown *)
  | "cursor" ->
    (match List.rev (idents v) with k :: _ -> s.cursor <- String.lowercase_ascii k | [] -> ())
  (* text-overflow (CSS Overflow 3, 3.2): one value, the end edge's; two,
     the line's left then right (the end's, left to right, the second):
     ellipsis, a string, or clip (fade: clipped) *)
  | "text-overflow" ->
    let marker = function
      | Tok (Ident i) when String.lowercase_ascii i = "ellipsis" -> Some "\u{2026}"
      | Tok (String t) -> Some t
      | _ -> None in
    (match List.filter (fun c -> c <> Tok Whitespace) v with
     | [ a ] | [ _; a ] -> s.text_overflow <- marker a
     | _ -> ())
  | "list-style-type" -> Option.iter (fun t -> s.list_style <- t) (ident v)
  | "list-style-position" ->
    (match ident v with Some "inside" -> s.list_inside <- true | Some "outside" -> s.list_inside <- false | _ -> ())
  | "clear" -> Option.iter (fun c -> s.clear <- c) (ident v)
  | "top" | "right" | "bottom" | "left" -> len (fun l -> s.inset.(side_index name) <- l)
  (* CSS Logical Properties' insets, horizontal and left to right (as the
     logical margins and paddings): block start and end the top and
     bottom, inline start and end the left and right (Google's AI Mode
     button placed its icons with inset-inline-start and -end) *)
  (* the legacy box's orientation (the Compatibility Standard; WebKit's
     and Blink's -webkit-box: a vertical one is a column, as -webkit-line-
     clamp's boxes are: radio24.it's cards, title and summary side by side) *)
  (* CSS Overflow 4's line-clamp (and its legacy -webkit-line-clamp, on a
     vertical -webkit-box): the box as tall as its first lines *)
  | "line-clamp" | "-webkit-line-clamp" ->
    (match List.filter (fun c -> c <> Tok Whitespace) v with
     | [ Tok (Number (n, true)) ] when n >= 1. -> s.line_clamp <- int_of_float n; s.clamp_std <- name = "line-clamp"
     | [ Tok (Ident "none") ] -> s.line_clamp <- 0
     | _ -> ())
  | "-webkit-box-orient" ->
    (match ident v with
     | Some ("vertical" | "block-axis") -> s.box_vertical <- true
     | Some ("horizontal" | "inline-axis") -> s.box_vertical <- false
     | _ -> ())
  | "inset-block-start" -> len (fun l -> s.inset.(0) <- l)
  | "inset-block-end" -> len (fun l -> s.inset.(2) <- l)
  | "inset-inline-start" -> len (fun l -> s.inset.(3) <- l)
  | "inset-inline-end" -> len (fun l -> s.inset.(1) <- l)
  | "inset-block" | "inset-inline" ->
    let a, b = if name = "inset-block" then (0, 2) else (3, 1) in
    (match List.map (length ctx) (parts v) with
     | [ Some x ] -> s.inset.(a) <- x; s.inset.(b) <- x
     | [ Some x; Some y ] -> s.inset.(a) <- x; s.inset.(b) <- y
     | _ -> ())
  | "inset" ->
    (match four (List.map (length ctx) (parts v)) with
     | Some ls when Array.for_all Option.is_some ls -> s.inset <- Array.map Option.get ls
     | _ -> ())
  | "overflow" | "overflow-x" | "overflow-y" ->
    (* (CSS Overflow 3: hidden and clip clip; auto and scroll clip and
       scroll, a scroll container; overflow's two values: x, then y) *)
    let ids = idents v in
    let scrolls i = List.mem i [ "auto"; "scroll"; "overlay" ] and clips i = List.mem i [ "hidden"; "clip" ] in
    let xv, yv = match name, ids with
      | "overflow", [ a ] -> (Some a, Some a)
      | "overflow", [ a; b ] -> (Some a, Some b)
      | "overflow-x", [ a ] -> (Some a, None)
      | "overflow-y", [ a ] -> (None, Some a)
      | _ -> (None, None) in
    let code a = if scrolls a then 3 else if a = "clip" then 2 else if a = "hidden" then 1 else 0 in
    Option.iter (fun a -> s.scroll_x <- scrolls a; s.overflow_xy <- (s.overflow_xy land lnot 3) lor code a) xv;
    Option.iter (fun a -> s.scroll_y <- scrolls a; s.scrollable_y <- scrolls a || a = "hidden"; s.hides_y <- clips a;
                  s.overflow_xy <- (s.overflow_xy land 3) lor (4 * code a)) yv;
    if List.exists (fun i -> clips i || scrolls i) ids then (s.overflow_clip <- true; s.overflow_bfc <- true)
    else if ids = [ "visible" ] && name = "overflow" then (s.overflow_clip <- false; s.overflow_bfc <- false)
  | "clip" ->
    (match v with
     | [ Func ("rect", _) ] -> s.clipped <- true
     | _ -> if ident v = Some "auto" then s.clipped <- false)
  | "clip-path" ->
    (match List.filter (fun c -> c <> Tok Whitespace) v with
     | [ Func ("inset", [ Tok (Percentage p) ]) ] when p >= 50. -> s.clipped <- true
     | [ Func ("inset", a) ] ->
       (* (CSS Masking 1, CSS Shapes 1: one to four offsets, then round) *)
       let rec offsets = function p :: r when ident p <> Some "round" -> p :: offsets r | _ -> [] in
       (match four (List.map (length ctx) (offsets (parts a))) with
        | Some ls when Array.for_all (function Some (Len _) -> true | _ -> false) ls ->
          s.clipped <- false; s.clip_inset <- Some (Array.map Option.get ls)
        | _ -> ())
     | _ -> if ident v = Some "none" then (s.clipped <- false; s.clip_inset <- None))
  | "vertical-align" ->
    (match ident v with
     | Some a -> s.vertical_align <- a
     | None -> len (fun l -> s.vertical_align <- "length"; s.va_len <- l))
  | "flex-direction" -> Option.iter (fun d -> s.flex_direction <- d) (ident v)
  | "flex-wrap" -> Option.iter (fun w -> s.flex_wrap <- w <> "nowrap"; s.wrap_reverse <- w = "wrap-reverse") (ident v)
  | "flex-flow" ->
    List.iter (fun i ->
        if List.mem i [ "row"; "row-reverse"; "column"; "column-reverse" ] then s.flex_direction <- i
        else if List.mem i [ "wrap"; "wrap-reverse" ] then (s.flex_wrap <- true; s.wrap_reverse <- i = "wrap-reverse")
        else if i = "nowrap" then (s.flex_wrap <- false; s.wrap_reverse <- false)) (idents v)
  | "justify-content" ->
    (match List.rev (idents v) with i :: _ -> s.justify <- i | [] -> ())
  | "align-items" ->
    (match List.rev (idents v) with i :: _ -> s.align_items <- i | [] -> ())
  | "align-self" ->
    (match List.rev (idents v) with i :: _ -> s.align_self <- i | [] -> ())
  | "place-items" ->
    (match List.map idents (parts v) with
     | [ a ] -> (match List.rev a with i :: _ -> s.align_items <- i; s.justify_items <- i | [] -> ())
     | a :: j :: _ ->
       (match List.rev a with i :: _ -> s.align_items <- i | [] -> ());
       (match List.rev j with i :: _ -> s.justify_items <- i | [] -> ())
     | [] -> ())
  | "place-self" ->
    (match List.map idents (parts v) with
     | [ a ] -> (match List.rev a with i :: _ -> s.align_self <- i; s.justify_self <- i | [] -> ())
     | a :: j :: _ ->
       (match List.rev a with i :: _ -> s.align_self <- i | [] -> ());
       (match List.rev j with i :: _ -> s.justify_self <- i | [] -> ())
     | [] -> ())
  | "justify-items" ->
    (match List.rev (idents v) with i :: _ -> s.justify_items <- (if i = "legacy" then "normal" else i) | [] -> ())
  | "justify-self" ->
    (match List.rev (idents v) with i :: _ -> s.justify_self <- i | [] -> ())
  | "place-content" ->
    (match idents v with
     | [ a ] -> s.justify <- a; s.align_content <- a | [ a; j ] -> s.align_content <- a; s.justify <- j | _ -> ())
  | "align-content" ->
    (match List.rev (idents v) with i :: _ -> s.align_content <- i | [] -> ())
  | "flex-grow" -> (match v with [ Tok (Number (g, _)) ] -> s.flex_grow <- g | _ -> ())
  | "flex-shrink" -> (match v with [ Tok (Number (g, _)) ] -> s.flex_shrink <- g | _ -> ())
  | "flex-basis" ->
    (match ident v with
     | Some "auto" -> s.flex_basis <- Auto; s.basis_content <- false; s.basis_kw <- ""
     | Some ("content" | "max-content") -> s.flex_basis <- Auto; s.basis_content <- true; s.basis_kw <- ""
     | Some "min-content" -> s.flex_basis <- Auto; s.basis_content <- true; s.basis_kw <- "min"
     | Some "fit-content" -> s.flex_basis <- Auto; s.basis_content <- true; s.basis_kw <- "fit"
     | _ -> len (fun l -> s.flex_basis <- l; s.basis_content <- false; s.basis_kw <- ""))
  | "flex" ->
    s.basis_content <- false;
    (match List.filter (fun c -> c <> Tok Whitespace) v with
     | [ Tok (Ident n) ] when String.lowercase_ascii n = "none" ->
       s.flex_grow <- 0.; s.flex_shrink <- 0.; s.flex_basis <- Auto
     | [ Tok (Ident n) ] when String.lowercase_ascii n = "auto" ->
       s.flex_grow <- 1.; s.flex_shrink <- 1.; s.flex_basis <- Auto
     | [ Tok (Ident n) ] when String.lowercase_ascii n = "initial" ->
       s.flex_grow <- 0.; s.flex_shrink <- 1.; s.flex_basis <- Auto
     | parts ->
       let nums = List.filter_map (function Tok (Number (g, _)) -> Some g | _ -> None) parts in
       let basis = List.find_map (fun c -> match c with
           | Tok (Number _) -> None
           | c -> length ctx [ c ]) parts in
       (match nums with
        | g :: rest -> s.flex_grow <- g; s.flex_shrink <- (match rest with sh :: _ -> sh | [] -> 1.);
          s.flex_basis <- (match basis with Some b -> b | None -> Len (0., -0.))   (* 0% *)
        | [] -> (match basis with Some b -> s.flex_grow <- 1.; s.flex_shrink <- 1.; s.flex_basis <- b | None -> ())))
  | "order" -> (match v with [ Tok (Number (o, _)) ] -> s.order <- int_of_float o | _ -> ())
  | "gap" | "grid-gap" ->
    (match List.map (length ctx) (parts v) with
     | [ Some a ] -> s.row_gap <- a; s.column_gap <- a
     | [ Some a; Some b ] -> s.row_gap <- a; s.column_gap <- b
     | _ -> ())
  | "row-gap" | "grid-row-gap" -> len (fun l -> s.row_gap <- l)
  | "column-gap" | "grid-column-gap" -> len (fun l -> s.column_gap <- l)
  | "grid-template-columns" -> s.grid_columns <- none_empty v
  | "grid-template-rows" -> s.grid_rows <- none_empty v
  | "grid-template-areas" -> s.grid_areas <- areas_of v
  | "grid-template" -> grid_template s v
  | "grid" ->
    (* the explicit grid's (grid-template's), or an implicit one's flow *)
    let flowed p = List.exists (function Tok (Ident i) -> String.lowercase_ascii i = "auto-flow" | _ -> false) p in
    let rest p = trim (List.filter (function Tok (Ident i) -> not (List.mem (String.lowercase_ascii i) [ "auto-flow"; "dense" ]) | _ -> true) p) in
    let dense p = List.mem "dense" (idents p) in
    s.grid_auto_rows <- []; s.grid_auto_columns <- []; s.grid_flow_column <- false; s.grid_dense <- false;
    (match slashes v with
     | [ a; b ] when flowed a ->
       s.grid_dense <- dense a; s.grid_auto_rows <- rest a; s.grid_columns <- none_empty b; s.grid_rows <- []; s.grid_areas <- []
     | [ a; b ] when flowed b ->
       s.grid_flow_column <- true; s.grid_dense <- dense b; s.grid_auto_columns <- rest b;
       s.grid_rows <- none_empty a; s.grid_columns <- []; s.grid_areas <- []
     | _ -> grid_template s v)
  | "grid-auto-flow" ->
    let i = idents v in
    s.grid_flow_column <- List.mem "column" i; s.grid_dense <- List.mem "dense" i
  | "grid-auto-rows" -> s.grid_auto_rows <- v
  | "grid-auto-columns" -> s.grid_auto_columns <- v
  | "grid-area" ->
    (* row-start / column-start / row-end / column-end: an omitted one is
       its counterpart's name, if that is a name; else auto *)
    let ps = slashes v in
    let nth i = List.nth_opt ps i in
    let or_name o other = match o with Some p -> p | None -> if line_name other then other else [] in
    let a = Option.value (nth 0) ~default:[] in
    let b = or_name (nth 1) a in
    s.grid_row_start <- a; s.grid_col_start <- b;
    s.grid_row_end <- or_name (nth 2) a; s.grid_col_end <- or_name (nth 3) b
  | "grid-column" | "grid-row" ->
    let ps = slashes v in
    let a = Option.value (List.nth_opt ps 0) ~default:[] in
    let b = match List.nth_opt ps 1 with Some p -> p | None -> if line_name a then a else [] in
    if name = "grid-row" then (s.grid_row_start <- a; s.grid_row_end <- b)
    else (s.grid_col_start <- a; s.grid_col_end <- b)
  | "grid-column-start" -> s.grid_col_start <- trim v
  | "grid-column-end" -> s.grid_col_end <- trim v
  | "grid-row-start" -> s.grid_row_start <- trim v
  | "grid-row-end" -> s.grid_row_end <- trim v
  | "content" -> s.content <- Some v
  | "caption-side" -> Option.iter (fun c -> s.caption_bottom <- c = "bottom") (ident v)
  | "z-index" ->
    (match List.filter (fun c -> c <> Tok Whitespace) v with
     | [ Tok (Ident k) ] when String.lowercase_ascii k = "auto" -> s.z_index <- None
     | [ Tok (Number (z, true)) ] -> s.z_index <- Some (int_of_float z)
     | _ -> ())
  | "aspect-ratio" ->
    (* (CSS Sizing 4: auto || <ratio>, a ratio a number or "a / b"; a
       degenerate one (a zero) as auto) *)
    let toks = List.filter (fun c -> c <> Tok Whitespace) v in
    let auto_kw = List.mem (Tok (Ident "auto")) toks in
    let rest = List.filter (fun c -> c <> Tok (Ident "auto")) toks in
    let ratio = match rest with
      | [ Tok (Number (a, _)) ] -> Some (a, 1.)
      | [ Tok (Number (a, _)); Tok (Delim "/"); Tok (Number (b, _)) ] -> Some (a, b)
      | [] -> None
      | _ -> Some (-1., 1.) in
    (match ratio with
     | Some (a, b) when a > 0. && b > 0. -> s.aspect <- a /. b; s.aspect_auto <- auto_kw
     | Some (a, _) when a < 0. -> ()   (* (invalid: ignored) *)
     | Some _ -> s.aspect <- 0.; s.aspect_auto <- false
     | None -> if auto_kw then (s.aspect <- 0.; s.aspect_auto <- false))
  | "opacity" ->
    (* (CSS Color 4: a number or a percentage, clamped to 0..1) *)
    let set a = s.own_opacity <- Float.min 1. (Float.max 0. a) in
    (match List.filter (fun c -> c <> Tok Whitespace) v with
     | [ Tok (Number (a, _)) ] -> set a
     | [ Tok (Percentage a) ] -> set (a /. 100.)
     | _ -> ())
  | "transform" | "-webkit-transform" | "-ms-transform" ->
    (* CSS Transforms: the functions, in order (an invalid one: the
       declaration ignored) *)
    if ident v = Some "none" then s.tfm <- []
    else Option.iter (fun l -> s.tfm <- l) (transform_list ctx v)
  | "border-radius" | "-webkit-border-radius" | "-moz-border-radius" ->
    (* CSS Backgrounds 3: one to four horizontal radii, then after a /
       one to four vertical ones (else the same), as margin's four *)
    let toks = List.filter (fun c -> c <> Tok Whitespace) v in
    let rec cut acc = function
      | Tok (Delim "/") :: r -> (List.rev acc, Some r)
      | c :: r -> cut (c :: acc) r
      | [] -> (List.rev acc, None) in
    let hs, vs = cut [] toks in
    let four l = match List.map (fun c -> length ctx [ c ]) l with
      | [ Some a ] -> Some [| a; a; a; a |]
      | [ Some a; Some b ] -> Some [| a; b; a; b |]
      | [ Some a; Some b; Some c ] -> Some [| a; b; c; b |]
      | [ Some a; Some b; Some c; Some d ] -> Some [| a; b; c; d |]
      | _ -> None in
    (match four hs, (match vs with Some vs -> four vs | None -> four hs) with
     | Some h, Some vv ->
       let r = Array.init 4 (fun i -> (h.(i), vv.(i))) in
       s.radii <- (if Array.for_all (fun (a, b) -> is_zero a || is_zero b) r then None else Some r)
     | _ -> ())
  | "border-top-left-radius" | "border-top-right-radius" | "border-bottom-right-radius" | "border-bottom-left-radius" ->
    let i = match name with
      | "border-top-left-radius" -> 0 | "border-top-right-radius" -> 1 | "border-bottom-right-radius" -> 2 | _ -> 3 in
    (match List.map (fun c -> length ctx [ c ]) (List.filter (fun c -> c <> Tok Whitespace) v) with
     | [ Some a ] | [ Some a; Some _ ] as l ->
       let b = match l with [ _; Some b ] -> b | _ -> a in
       let r = match s.radii with Some r -> Array.copy r | None -> Array.make 4 (Len (0., 0.), Len (0., 0.)) in
       r.(i) <- (a, b);
       s.radii <- (if Array.for_all (fun (a, b) -> is_zero a || is_zero b) r then None else Some r)
     | _ -> ())
  | "transform-origin" | "-webkit-transform-origin" ->
    Option.iter (fun o -> s.torigin <- o) (transform_origin ctx v)
  | "translate" ->
    if ident v = Some "none" then s.tf_translate <- None
    else (match List.map (fun p -> length ctx p) (parts v) with
        | [ Some x ] -> s.tf_translate <- Some (Tf_translate (x, Len (0., 0.)))
        | Some x :: Some y :: _ -> s.tf_translate <- Some (Tf_translate (x, y))
        | _ -> ())
  | "rotate" ->
    (* an angle, about z; an axis (x, y, z, or a vector) and an angle *)
    if ident v = Some "none" then s.tf_rotate <- None
    else begin
      let ps = parts v in
      let ang = List.find_map (fun p -> match p with [ c ] -> tf_angle c | _ -> None) ps in
      let axis = List.filter_map (fun p -> match p with [ Tok (Ident a) ] -> Some (String.lowercase_ascii a) | _ -> None) ps in
      let nums = List.filter_map (fun p -> match p with [ Tok (Number (n, _)) ] -> Some n | _ -> None) ps in
      match ang with
      | Some a ->
        s.tf_rotate <- Some (match axis, nums with
            | [ "x" ], _ -> Tf_scale (1., Float.cos a)
            | [ "y" ], _ -> Tf_scale (Float.cos a, 1.)
            | [], [ x; y; z ] ->
              if x = 0. && y = 0. then Tf_rotate (if z < 0. then -. a else a)
              else if y = 0. && z = 0. then Tf_scale (1., Float.cos a)
              else if x = 0. && z = 0. then Tf_scale (Float.cos a, 1.)
              else Tf_scale (1., 1.)
            | _ -> Tf_rotate a)
      | None -> ()
    end
  | "scale" ->
    if ident v = Some "none" then s.tf_scale <- None
    else (match List.map (fun p -> match p with [ c ] -> tf_number c | _ -> None) (parts v) with
        | [ Some x ] -> s.tf_scale <- Some (Tf_scale (x, x))
        | Some x :: Some y :: _ -> s.tf_scale <- Some (Tf_scale (x, y))
        | _ -> ())
  | "mask-image" | "-webkit-mask-image" ->
    s.masked <- ident v <> Some "none";
    layer_image s.mask v
  | "mask" | "-webkit-mask" ->
    s.masked <- ident v <> Some "none";
    s.mask <- new_layer ();
    layer_shorthand ctx s.mask v
  | "border-collapse" -> Option.iter (fun c -> s.border_collapse <- c = "collapse") (ident v)
  | "border-spacing" ->
    (match List.map (length ctx) (parts v) with
     | Some (Len (p, _)) :: _ -> s.border_spacing <- p | _ -> ())
  (* (the shorthand: what it leaves out, initial) *)
  | "list-style" ->
    let ids = idents v in
    s.list_inside <- List.mem "inside" ids;
    s.list_style <- (match List.filter (fun i -> i <> "inside" && i <> "outside") ids with t :: _ -> t | [] -> "disc")
  (* CSS Animations 3's properties (and their -webkit- names) *)
  | "animation-name" | "-webkit-animation-name" ->
    s.a_names <- List.filter_map (fun part -> match List.filter (fun c -> c <> Tok Whitespace) part with
        | [ Tok (Ident n) ] when String.lowercase_ascii n = "none" -> Some ""
        | [ Tok (Ident n) ] | [ Tok (String n) ] -> Some n
        | _ -> None) (split_commas v);
    if List.for_all (( = ) "") s.a_names then s.a_names <- []
  | "animation-duration" | "-webkit-animation-duration" ->
    Option.iter (fun l -> s.a_durs <- l) (anim_list anim_time v)
  | "animation-delay" | "-webkit-animation-delay" ->
    Option.iter (fun l -> s.a_delays <- l) (anim_list anim_time v)
  | "animation-iteration-count" | "-webkit-animation-iteration-count" ->
    Option.iter (fun l -> s.a_iters <- l) (anim_list anim_iter v)
  | "animation-direction" | "-webkit-animation-direction" ->
    Option.iter (fun l -> s.a_dirs <- l) (anim_list (anim_kw [ "normal"; "reverse"; "alternate"; "alternate-reverse" ]) v)
  | "animation-fill-mode" | "-webkit-animation-fill-mode" ->
    Option.iter (fun l -> s.a_fills <- l) (anim_list (anim_kw [ "none"; "forwards"; "backwards"; "both" ]) v)
  | "animation-play-state" | "-webkit-animation-play-state" ->
    Option.iter (fun l -> s.a_paused <- List.map (( = ) "paused") l) (anim_list (anim_kw [ "running"; "paused" ]) v)
  | "animation-timing-function" | "-webkit-animation-timing-function" ->
    Option.iter (fun l -> s.a_timings <- l) (anim_list (fun c -> if timing_of c <> None then Some c else None) v)
  (* CSS Transitions 1's properties *)
  | "transition-property" | "-webkit-transition-property" ->
    (match List.map (fun p -> List.filter (fun c -> c <> Tok Whitespace) p) (split_commas v) with
     | [ [ Tok (Ident k) ] ] when String.lowercase_ascii k = "none" -> s.t_props <- []
     | parts ->
       let names = List.filter_map (function [ Tok (Ident k) ] -> Some (String.lowercase_ascii k) | _ -> None) parts in
       if List.length names = List.length parts then s.t_props <- names)
  | "transition-duration" | "-webkit-transition-duration" ->
    Option.iter (fun l -> s.t_durs <- l) (anim_list anim_time v)
  | "transition-delay" | "-webkit-transition-delay" ->
    Option.iter (fun l -> s.t_delays <- l) (anim_list anim_time v)
  | "transition-timing-function" | "-webkit-transition-timing-function" ->
    Option.iter (fun l -> s.t_timings <- l) (anim_list (fun c -> if timing_of c <> None then Some c else None) v)
  | "transition" | "-webkit-transition" ->
    (* each: a property (or all, none), a duration, a timing, a delay *)
    let one toks =
      let prop = ref None and dur = ref None and delay = ref None and timing = ref None and ok = ref true in
      List.iter (fun c ->
          match anim_time [ c ], c with
          | Some t, _ when !dur = None -> dur := Some t
          | Some t, _ when !delay = None -> delay := Some t
          | None, _ when timing_of [ c ] <> None && !timing = None -> timing := Some [ c ]
          | None, Tok (Ident k) when !prop = None -> prop := Some (String.lowercase_ascii k)
          | _ -> ok := false) toks;
      if !ok then Some (Option.value !prop ~default:"all", Option.value !dur ~default:0., Option.value !delay ~default:0.,
                        Option.value !timing ~default:[ Tok (Ident "ease") ]) else None in
    let all = List.map (fun p -> one (List.filter (fun c -> c <> Tok Whitespace) p)) (split_commas v) in
    if all <> [] && List.for_all Option.is_some all then begin
      let all = List.filter_map Fun.id all in
      let props = List.map (fun (p, _, _, _) -> p) all in
      s.t_props <- (if props = [ "none" ] then [] else props);
      s.t_durs <- List.map (fun (_, d, _, _) -> d) all;
      s.t_delays <- List.map (fun (_, _, d, _) -> d) all;
      s.t_timings <- List.map (fun (_, _, _, t) -> t) all
    end
  | "animation" | "-webkit-animation" ->
    (* the shorthand: each animation's parts in any order, its first time
       the duration, its second the delay; what is left, the name *)
    let parts = List.map (fun part -> List.filter (fun c -> c <> Tok Whitespace) part) (split_commas v) in
    let one toks =
      let dur = ref None and delay = ref None and iter = ref None and dir = ref None and fill = ref None
      and timing = ref None and paused = ref None and name = ref None and ok = ref true in
      List.iter (fun c ->
          match anim_time [ c ], c with
          | Some t, _ when !dur = None -> dur := Some t
          | Some t, _ when !delay = None -> delay := Some t
          | Some _, _ -> ok := false
          | None, Tok (Ident k) ->
            let k' = String.lowercase_ascii k in
            if timing_of [ c ] <> None && !timing = None then timing := Some [ c ]
            else if List.mem k' [ "normal"; "reverse"; "alternate"; "alternate-reverse" ] && !dir = None then dir := Some k'
            else if List.mem k' [ "forwards"; "backwards"; "both" ] && !fill = None then fill := Some k'
            else if List.mem k' [ "running"; "paused" ] && !paused = None then paused := Some (k' = "paused")
            else if k' = "infinite" && !iter = None then iter := Some infinity
            else if k' = "none" && !name = None then name := Some ""
            else if !name = None then name := Some k
            else if !fill = None && k' = "none" then fill := Some "none"
            else ok := false
          | None, Tok (String k) when !name = None -> name := Some k
          | None, Tok (Number (n, _)) when !iter = None && n >= 0. -> iter := Some n
          | None, Func ((("cubic-bezier" | "steps") as _f), _) when !timing = None -> timing := Some [ c ]
          | _ -> ok := false) toks;
      if not !ok then None
      else Some (Option.value !name ~default:"", Option.value !dur ~default:0., Option.value !delay ~default:0.,
                 Option.value !iter ~default:1., Option.value !dir ~default:"normal",
                 Option.value !fill ~default:"none", Option.value !timing ~default:[ Tok (Ident "ease") ],
                 Option.value !paused ~default:false) in
    let all = List.map one parts in
    if List.for_all Option.is_some all then begin
      let all = List.filter_map Fun.id all in
      s.a_names <- List.map (fun (n, _, _, _, _, _, _, _) -> n) all;
      if List.for_all (( = ) "") s.a_names then s.a_names <- [];
      s.a_durs <- List.map (fun (_, d, _, _, _, _, _, _) -> d) all;
      s.a_delays <- List.map (fun (_, _, d, _, _, _, _, _) -> d) all;
      s.a_iters <- List.map (fun (_, _, _, i, _, _, _, _) -> i) all;
      s.a_dirs <- List.map (fun (_, _, _, _, d, _, _, _) -> d) all;
      s.a_fills <- List.map (fun (_, _, _, _, _, f, _, _) -> f) all;
      s.a_timings <- List.map (fun (_, _, _, _, _, _, t, _) -> t) all;
      s.a_paused <- List.map (fun (_, _, _, _, _, _, _, p) -> p) all
    end
  | _ -> ()

and apply_pair s is_margin (a_side, b_side) a b =
  let arr = if is_margin then s.margin else s.padding in
  let fix = if is_margin then Fun.id else (function Auto -> Len (0., 0.) | l -> l) in
  arr.(a_side) <- fix a; arr.(b_side) <- fix b

(* the properties Ariadne applies (apply's), for @supports: a declaration
   is supported if the grammar takes it and Ariadne does something with it *)
let applied = [
  "align-content"; "align-items"; "align-self"; "background"; "background-color"; "background-image"; "background-position";
  "background-repeat"; "background-size"; "block-size"; "border"; "border-block"; "border-block-end";
  "border-block-start"; "border-bottom"; "border-bottom-color"; "border-bottom-style"; "border-bottom-width";
  "border-collapse"; "border-color"; "border-image"; "border-image-outset"; "border-image-slice";
  "border-image-source"; "border-inline"; "border-inline-end"; "border-inline-start"; "border-left";
  "border-left-color"; "border-left-style"; "border-left-width"; "border-right"; "border-right-color";
  "border-right-style"; "border-right-width"; "border-spacing"; "border-style"; "border-top"; "border-top-color";
  "border-top-style"; "border-top-width"; "border-width"; "bottom"; "box-sizing"; "caption-side"; "clear"; "clip";
  "clip-path"; "color"; "column-gap"; "content"; "display"; "fill"; "flex"; "flex-basis"; "flex-direction";
  "flex-flow"; "flex-grow"; "flex-shrink"; "flex-wrap"; "float"; "font"; "font-family"; "font-size"; "font-style";
  "font-weight"; "gap"; "height"; "inline-size"; "inset"; "inset-block"; "inset-block-end"; "inset-block-start";
  "inset-inline"; "inset-inline-end"; "inset-inline-start"; "-webkit-box-orient"; "line-clamp"; "-webkit-line-clamp"; "justify-content"; "left"; "line-height"; "list-style";
  "list-style-type"; "margin"; "margin-block"; "margin-block-end"; "margin-block-start"; "margin-bottom";
  "margin-inline"; "margin-inline-end"; "margin-inline-start"; "margin-left"; "margin-right"; "margin-top"; "mask";
  "mask-image"; "mask-position"; "mask-repeat"; "mask-size"; "max-height"; "max-inline-size"; "max-width";
  "min-height"; "min-inline-size"; "min-width"; "opacity"; "aspect-ratio"; "z-index";
  "animation"; "animation-name"; "animation-duration"; "animation-delay"; "animation-iteration-count";
  "animation-direction"; "animation-fill-mode"; "animation-play-state"; "animation-timing-function";
  "transition"; "transition-property"; "transition-duration"; "transition-delay"; "transition-timing-function"; "order"; "overflow"; "overflow-x"; "overflow-y";
  "padding"; "padding-block"; "padding-block-end"; "padding-block-start"; "padding-bottom"; "padding-inline";
  "padding-inline-end"; "padding-inline-start"; "padding-left"; "padding-right"; "padding-top"; "place-content"; "place-self"; "justify-items"; "justify-self"; "grid"; "grid-template"; "grid-template-columns"; "grid-template-rows"; "grid-template-areas"; "grid-auto-flow"; "grid-auto-rows"; "grid-auto-columns"; "grid-area"; "grid-row"; "grid-column"; "grid-row-start"; "grid-row-end"; "grid-column-start"; "grid-column-end"; "grid-gap"; "grid-row-gap"; "grid-column-gap";
  "place-items"; "position"; "right"; "row-gap"; "stroke"; "stroke-width"; "text-align"; "text-decoration";
  "text-decoration-line"; "text-indent"; "text-transform"; "text-wrap"; "text-wrap-mode"; "top"; "transform";
  "translate"; "rotate"; "scale"; "transform-origin"; "border-radius"; "border-top-left-radius";
  "border-top-right-radius"; "border-bottom-right-radius"; "border-bottom-left-radius"; "vertical-align"; "visibility"; "pointer-events"; "cursor"; "text-overflow"; "white-space"; "white-space-collapse"; "width" ]
let known = applied

(* ---- media queries ---- *)

let media_feature ~width ~height (inner : cv list) =
  let ctx = { vw = float width; vh = float height; root_fs = 16.; fs = 16.; parent_fs = 16. } in
  let px v = match length ctx [ v ] with Some (Len (p, _)) -> Some p | _ -> None in
  let toks = List.filter (fun c -> c <> Tok Whitespace) inner in
  let value_of name = match name with
    | "width" -> Some (float width) | "height" -> Some (float height)
    | "aspect-ratio" -> Some (float width /. float (max 1 height))
    | "resolution" -> Some 1. | _ -> None in
  let cmp op a b = match op with
    | "<" -> a < b | "<=" -> a <= b | ">" -> a > b | ">=" -> a >= b | _ -> a = b in
  match toks with
  | [ Tok (Ident f) ] ->
    (match String.lowercase_ascii f with
     | "color" | "hover" | "any-hover" | "pointer" | "any-pointer" | "grid" -> f <> "grid"
     | _ -> false)
  | Tok (Ident f) :: Tok Colon :: v ->
    let f = String.lowercase_ascii f in
    let id = match v with [ Tok (Ident i) ] -> Some (String.lowercase_ascii i) | _ -> None in
    let num () = match v with [ x ] -> px x | _ -> None in
    (match f with
     | "min-width" -> (match num () with Some p -> float width >= p | None -> false)
     | "max-width" -> (match num () with Some p -> float width <= p | None -> false)
     | "width" -> (match num () with Some p -> float width = p | None -> false)
     | "min-height" -> (match num () with Some p -> float height >= p | None -> false)
     | "max-height" -> (match num () with Some p -> float height <= p | None -> false)
     | "orientation" -> id = Some (if width >= height then "landscape" else "portrait")
     | "prefers-color-scheme" -> id = Some "light"
     | "prefers-reduced-motion" | "prefers-reduced-transparency" | "prefers-contrast"
     | "forced-colors" | "inverted-colors" -> id = Some "no-preference" || id = Some "none"
     | "hover" | "any-hover" -> id = Some "hover"
     | "pointer" | "any-pointer" -> id = Some "fine"
     | "scripting" -> id = Some "none"
     | "display-mode" -> id = Some "browser"
     | "min-resolution" | "-webkit-min-device-pixel-ratio" | "min--moz-device-pixel-ratio" ->
       (match v with
        | [ Tok (Dimension (r, ("dppx" | "x"))) ] -> r <= 1.
        | [ Tok (Dimension (r, "dpi")) ] -> r <= 96.
        | [ Tok (Number (r, _)) ] -> r <= 1.
        | _ -> false)
     | "max-resolution" | "-webkit-max-device-pixel-ratio" -> true
     | "update" -> id = Some "fast"
     | "color-gamut" -> id = Some "srgb"
     | _ -> false)
  (* ranges: (width >= 600px), (400px < width <= 800px) *)
  | [ Tok (Ident f); Tok (Delim d1); Tok (Delim "="); x ] ->
    (match value_of (String.lowercase_ascii f), px x with Some a, Some b -> cmp (d1 ^ "=") a b | _ -> false)
  | [ Tok (Ident f); Tok (Delim d1); x ] ->
    (match value_of (String.lowercase_ascii f), px x with Some a, Some b -> cmp d1 a b | _ -> false)
  | [ x; Tok (Delim d1); Tok (Delim "="); Tok (Ident f) ] ->
    (match value_of (String.lowercase_ascii f), px x with Some a, Some b -> cmp (d1 ^ "=") b a | _ -> false)
  | [ x; Tok (Delim d1); Tok (Ident f) ] ->
    (match value_of (String.lowercase_ascii f), px x with Some a, Some b -> cmp d1 b a | _ -> false)
  | x :: Tok (Delim d1) :: rest ->
    (* a < width < b, with or without "=" *)
    let op1, rest = match rest with Tok (Delim "=") :: r -> (d1 ^ "=", r) | r -> (d1, r) in
    (match rest with
     | Tok (Ident f) :: Tok (Delim d2) :: rest2 ->
       let op2, rest2 = match rest2 with Tok (Delim "=") :: r -> (d2 ^ "=", r) | r -> (d2, r) in
       (match rest2, value_of (String.lowercase_ascii f), px x with
        | [ y ], Some a, Some lo -> (match px y with Some hi -> cmp op1 lo a && cmp op2 a hi | None -> false)
        | _ -> false)
     | _ -> false)
  | _ -> false

(* a media query list: true if one of its queries holds *)
let media_ok ~width ~height (cvs : cv list) =
  let queries = split_commas cvs in
  cvs = [] || List.exists (fun q ->
      let toks = List.filter (fun c -> c <> Tok Whitespace) q in
      let negate, toks = match toks with
        | Tok (Ident n) :: r when String.lowercase_ascii n = "not" -> (true, r)
        | Tok (Ident o) :: r when String.lowercase_ascii o = "only" -> (false, r)
        | t -> (false, t) in
      let rec conds = function
        | [] -> true
        | Tok (Ident a) :: r when String.lowercase_ascii a = "and" -> conds r
        | Tok (Ident o) :: _ when String.lowercase_ascii o = "or" -> true
        | Tok (Ident t) :: r ->
          (match String.lowercase_ascii t with
           | "all" | "screen" -> conds r
           | "not" -> (match r with Css.Block ('(', inner) :: r2 -> not (media_feature ~width ~height inner) && conds r2 | _ -> false)
           | _ -> false)
        | Css.Block ('(', inner) :: r ->
          (* a nested condition, or a feature *)
          let nested = List.exists (function Css.Block ('(', _) -> true | _ -> false) inner in
          (if nested then conds (List.filter (fun c -> c <> Tok Whitespace) inner)
           else media_feature ~width ~height inner) && conds r
        | _ -> false in
      let r = conds toks in
      if negate then not r else r) queries

(* @supports: a declaration Ariadne knows, a selector it parses *)
let rec supports (cvs : cv list) =
  match List.filter (fun c -> c <> Tok Whitespace) cvs with
  | Tok (Ident n) :: r when String.lowercase_ascii n = "not" -> not (supports r)
  | [ Css.Block ('(', inner) ] -> supports_one inner
  | Css.Block ('(', inner) :: Tok (Ident op) :: rest ->
    let a = supports_one inner and b = supports rest in
    if String.lowercase_ascii op = "or" then a || b else a && b
  | [ Func ("selector", args) ] -> Selector.parse_list args <> None
  | _ -> false

and supports_one inner =
  match Css.trim inner with
  | Tok (Ident p) :: _ when List.exists (function Tok Colon -> true | _ -> false) inner ->
    let p = String.lowercase_ascii p in
    (match Css.declaration inner with
     | Some d ->
       (* a custom property; a value with var(), valid until it is computed
          (CSS Variables 1), in a property accepted though not drawn: pages
          ask so whether there are variables (ShadyCSS, YouTube's: box-shadow:
          0 0 0 var(--foo)) *)
       let custom = String.length p > 2 && String.sub p 0 2 = "--" in
       (custom || List.mem (Cssgrammar.unaliased p) known || Cssgrammar.has_substitution d.value)
       && Cssgrammar.valid d.name d.value
       && (match p with
           | "display" when not (Cssgrammar.has_substitution d.value) -> List.for_all (fun i -> display_of i <> None) (idents d.value)
           | _ -> true)
     | None -> false)
  | l -> supports l

(* ---- where @import and @namespace may be (CSS Syntax 3, CSS Cascade 5,
   CSS Namespaces 3) ---- *)

(* an @import's prelude: its URL (a url() or a string), then layer or
   layer(name), then supports(a condition or a declaration), then a media
   query list *)
type import_prelude = { i_url : string; i_layer : string option; i_supports : cv list option; i_media : cv list }

let import_prelude (prelude : cv list) =
  let rec ws = function Tok Whitespace :: r -> ws r | l -> l in
  let url = function
    | Tok (Url u) :: r | Tok (String u) :: r -> Some (u, r)
    | Func ("url", args) :: r -> (match Css.trim args with [ Tok (String u) ] -> Some (u, r) | _ -> None)
    | _ -> None in
  (* a layer's name: identifiers joined by dots *)
  let layer_name args =
    let rec go acc = function
      | [ Tok (Ident i) ] -> Some (String.concat "." (List.rev (i :: acc)))
      | Tok (Ident i) :: Tok (Delim ".") :: r -> go (i :: acc) r
      | _ -> None in
    go [] (Css.trim args) in
  match url (ws prelude) with
  | None -> None
  | Some (u, r) ->
    (* (a layer() or supports() the grammar refuses: not one, but the
       start of the media query list, which it makes invalid: not all) *)
    let i_layer, r = match ws r with
      | Tok (Ident l) :: r' when String.lowercase_ascii l = "layer" -> (Some "", r')
      | Func ("layer", args) :: r' -> (match layer_name args with Some n -> (Some n, r') | None -> (None, r))
      | _ -> (None, r) in
    let i_supports, r = match ws r with
      | Func ("supports", args) :: r' when Css.trim args <> [] -> (Some (Css.trim args), r')
      | _ -> (None, r) in
    Some { i_url = u; i_layer; i_supports; i_media = Css.trim r }

(* a media query (Media Queries 4's grammar; a list's that is not one
   reads "not all"): a condition, or a type maybe after not or only, maybe
   followed by and and a condition without or. Any parenthesized group or
   function is one (<general-enclosed>: unknown, not invalid) *)
let media_query_valid (q : cv list) =
  let kw k = function Tok (Ident i) -> String.lowercase_ascii i = k | _ -> false in
  let paren = function Css.Block ('(', _) | Func _ -> true | _ -> false in
  let rec chain op = function
    | [] -> true
    | o :: x :: r when kw op o && paren x -> chain op r
    | _ -> false in
  let condition ~or_ = function
    | [ n; x ] when kw "not" n && paren x -> true
    | x :: r when paren x -> chain "and" r || (or_ && chain "or" r)
    | _ -> false in
  let media_type = function
    | Tok (Ident t) -> not (List.mem (String.lowercase_ascii t) [ "only"; "not"; "and"; "or"; "layer" ])
    | _ -> false in
  let typed = function
    | t :: r when media_type t -> (match r with [] -> true | a :: c when kw "and" a -> condition ~or_:false c | _ -> false)
    | _ -> false in
  match List.filter (fun c -> c <> Tok Whitespace) q with
  | [] -> false
  | toks when condition ~or_:true toks -> true
  | m :: r when kw "not" m || kw "only" m -> typed r
  | toks -> typed toks

(* an @import's supports(): a condition, or a declaration *)
let import_supported i = match i.i_supports with Some c -> supports_one c | None -> true

(* an @namespace's prelude: a prefix maybe, then a URL or a string *)
let namespace_prelude (prelude : cv list) =
  match List.filter (fun c -> c <> Tok Whitespace) prelude with
  | [ Tok (Url u) ] | [ Tok (String u) ] -> Some (None, u)
  | [ Tok (Ident p); (Tok (Url u) | Tok (String u)) ] -> Some (Some p, u)
  | [ Func ("url", a) ] -> (match Css.trim a with [ Tok (String u) ] -> Some (None, u) | _ -> None)
  | [ Tok (Ident p); Func ("url", a) ] -> (match Css.trim a with [ Tok (String u) ] -> Some (Some p, u) | _ -> None)
  | _ -> None

(* a sheet's top-level rules, those that may not be where they are
   dropped: an @import after any rule but @charset, @layer statements and
   other @imports; an @namespace after any rule but those and @namespaces;
   either with a prelude its grammar refuses. (Rules within others: no
   @import, no @namespace at all: [nested_rules]) *)
let known_at = [ "media"; "supports"; "layer"; "scope"; "document"; "-moz-document"; "keyframes"; "-webkit-keyframes";
                 "font-face"; "page"; "property"; "counter-style"; "container"; "starting-style";
                 "font-palette-values"; "font-feature-values"; "view-transition" ]
let top_rules (rules : Css.rule list) =
  (* 0: @imports may come; 1: @namespaces may; 2: neither *)
  let place = ref 0 in
  List.filter (fun (r : Css.rule) -> match r with
      | Css.At { name; prelude; block = None } when String.lowercase_ascii name = "import" ->
        !place = 0 && import_prelude prelude <> None
      | Css.At { name; prelude; block = None } when String.lowercase_ascii name = "namespace" ->
        let ok = !place <= 1 && namespace_prelude prelude <> None in
        if ok then place := 1; ok
      | Css.At { name; block = None; _ } when (let n = String.lowercase_ascii name in n = "layer" || n = "charset") -> true
      | Css.At { name; _ } when not (List.mem (String.lowercase_ascii name) known_at) -> true
      | _ -> place := 2; true) rules
(* whether a sheet's text has @imports (a <style>'s critical subresources,
   the HTML Standard's): they come before all but @charset, @layer
   statements and at-rules not known (top_rules), so its first rules are
   enough to tell, without parsing all of it *)
let has_imports text =
  let n = String.length text in
  let rec ws i =
    if i < n && Css.is_ws text.[i] then ws (i + 1)
    else if i + 1 < n && text.[i] = '/' && text.[i + 1] = '*' then
      (match String.index_from_opt text (i + 2) '*' with
       | Some j when j + 1 < n && text.[j + 1] = '/' -> ws (j + 2)
       | Some j -> ws_star (j + 1)
       | None -> n)
    else i
  and ws_star i = (* within a comment, after a '*' not closing it *)
    match String.index_from_opt text i '*' with
    | Some j when j + 1 < n && text.[j + 1] = '/' -> ws (j + 2)
    | Some j -> ws_star (j + 1)
    | None -> n in
  (* past an at-rule: its ';', or its block's '}' (strings and nesting
     minded) *)
  let rec past i depth =
    if i >= n then n
    else match text.[i] with
      | ';' when depth = 0 -> i + 1
      | '{' -> past (i + 1) (depth + 1)
      | '}' -> if depth <= 1 then i + 1 else past (i + 1) (depth - 1)
      | ('"' | '\'') as q ->
        let rec str j = if j >= n then n else if text.[j] = '\\' then str (j + 2) else if text.[j] = q then j + 1 else str (j + 1) in
        past (str (i + 1)) depth
      | '\\' -> past (i + 2) depth
      | _ -> past (i + 1) depth in
  let rec go i =
    let i = ws i in
    if i < n && text.[i] = '@' then begin
      let j = ref (i + 1) in
      while !j < n && Css.is_name text.[!j] do incr j done;
      let name = String.lowercase_ascii (String.sub text (i + 1) (!j - i - 1)) in
      if name = "import" then true
      else if name = "charset" || not (List.mem name known_at) then go (past !j 0)
      else if name = "layer" then
        (* a statement, not a block *)
        let k = past !j 0 in
        if k > 0 && text.[k - 1] = ';' then go k else false
      else false
    end else false in
  go 0

let nested_rules (rules : Css.rule list) =
  List.filter (function
      | Css.At { name; _ } -> let n = String.lowercase_ascii name in n <> "import" && n <> "namespace"
      | _ -> true) rules

(* ---- style sheets ---- *)

(* the ancestor filter (below) as a counting Bloom filter: a key's two
   slots, from its hash, read as integers; a key there has both slots
   counted, a key not there mostly has one empty (a key taken for there
   costs a selector test, the match is still exact) *)
let filter_size = 8192
let filter_slots keys =
  Array.of_list (List.concat_map (fun k ->
      let h = Hashtbl.hash k in [ h land (filter_size - 1); (h lsr 13) land (filter_size - 1) ]) keys)

type origin = User_agent | Author

type rule = {
  sel : Selector.complex;
  anc : string list;            (* the ancestor filter's keys (Selector.ancestor_keys) *)
  anc_h : int array;            (* their slots in the filter, two a key (filter_slots) *)
  spec : int;
  order : int;                  (* its place in its sheet, from 1 *)
  sheet : int;                  (* its sheet's ([number]): placed by the cascade's list *)
  decls : decl list;
  media : cv list list;         (* the conditions it sits in: all must hold *)
  origin : origin;
  pseudo : string option;       (* "before", "after": a pseudo-element's rule *)
  keys : int;                   (* the keys it is filed by (Selector.index_keys): two or more, an
                                   element may find it twice *)
}

(* an @font-face rule (CSS Fonts): its family, its sources (an absolute
   URL and its format hint), its weights, its style *)
type font_face = { ff_family : string; ff_src : (string * string option) list; ff_wmin : int; ff_wmax : int;
                   ff_italic : bool }

(* an @keyframes rule: its keyframes, each its offsets (0 to 1) and its
   declarations *)
type keyframes = (float list * decl list) list

(* ---- an animation or transition of opacity and translate as the display
   runs it by itself (displayd's keyframes, mynos-b9xa.5): Ariadne's clock
   stays the truth (events, getComputedStyle), the display draws the steps.
   Pixels and opacity 0 to 1; the caller converts (zoom, 0-255) ---- *)
type kf_seg = { kf_ms : float; kf_x : float option; kf_y : float option; kf_opacity : float option; kf_easing : easing }
type kf_plan = {
  kf_delay : float; kf_iterations : float; kf_direction : string; kf_fill : string;
  kf_from_x : float option; kf_from_y : float option; kf_from_opacity : float option; kf_segs : kf_seg list;
}

(* a transform as a translation (x, y) of a box w x h: translate(),
   translateX/Y, a matrix with no scale, rotation nor skew; none: (0, 0);
   anything else None *)
let translate_of ctx ~w ~h (v : cv list) =
  match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident n) ] when String.lowercase_ascii n = "none" -> Some (0., 0.)
  | _ ->
    match transform_list ctx v with
    | None -> None
    | Some l ->
      let px (l : length) r = match l with Len (p, pc) -> Some (p +. pc /. 100. *. r) | Auto -> None in
      List.fold_left (fun acc t -> match acc, t with
          | None, _ -> None
          | Some (x, y), Tf_translate (a, b) ->
            (match px a w, px b h with Some dx, Some dy -> Some (x +. dx, y +. dy) | _ -> None)
          | Some (x, y), Tf_matrix (1., 0., 0., 1., e, f) -> Some (x +. e, y +. f)
          | Some _, _ -> None) (Some (0., 0.)) l

let opacity_of_cv (v : cv list) =
  match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Number (a, _)) ] -> Some (Float.min 1. (Float.max 0. a))
  | [ Tok (Percentage a) ] -> Some (Float.min 1. (Float.max 0. (a /. 100.)))
  | _ -> None

(* an @keyframes animation as segments, if its keyframes set only opacity,
   transform (a translation) and animation-timing-function, and each
   property it animates is set at every keyframe that sets any (a segment
   has one timing function for all it moves); a 0% or 100% not given: the
   element's own values [base] (x, y, opacity). Milliseconds *)
let keyframes_plan ctx ~w ~h ~base:(bx, by, bo) ~(frames : keyframes) ~dur ~delay ~iterations ~direction ~fill
    ~(easing : easing) =
  let exception No in
  try
    (* each offset: its opacity, its translation, its timing (the last
       declaration of an offset given twice winning) *)
    let at : (float, float option ref * (float * float) option ref * easing option ref) Hashtbl.t = Hashtbl.create 4 in
    List.iter (fun (offs, ds) ->
        List.iter (fun o ->
            let (op, tr, tm) = match Hashtbl.find_opt at o with
              | Some c -> c | None -> let c = (ref None, ref None, ref None) in Hashtbl.replace at o c; c in
            List.iter (fun (d : decl) ->
                match String.lowercase_ascii d.name with
                | "opacity" -> (match opacity_of_cv d.value with Some a -> op := Some a | None -> raise No)
                | "transform" -> (match translate_of ctx ~w ~h d.value with Some t -> tr := Some t | None -> raise No)
                | "animation-timing-function" -> (match easing_of d.value with Some e -> tm := Some e | None -> raise No)
                | _ -> raise No) ds) offs) frames;
    let keys = List.sort compare (Hashtbl.fold (fun o _ acc -> o :: acc) at []) in
    let moves_op = Hashtbl.fold (fun _ (op, _, _) acc -> acc || !op <> None) at false
    and moves_tr = Hashtbl.fold (fun _ (_, tr, _) acc -> acc || !tr <> None) at false in
    if not (moves_op || moves_tr) then raise No;
    (* every keyframe giving values gives all of those animated *)
    let frames = List.filter_map (fun o ->
        let op, tr, tm = Hashtbl.find at o in
        match !op, !tr with
        | None, None -> if o = 0. || o = 1. then Some (o, (if moves_op then Some bo else None), (if moves_tr then Some (bx, by) else None), !tm) else None
        | op, tr ->
          if (moves_op && op = None) || (moves_tr && tr = None) then raise No;
          Some (o, op, tr, !tm)) keys in
    let base_frame o = (o, (if moves_op then Some bo else None), (if moves_tr then Some (bx, by) else None), None) in
    let frames = (match frames with (0., _, _, _) :: _ -> frames | _ -> base_frame 0. :: frames) in
    let frames = (match List.rev frames with (1., _, _, _) :: _ -> frames | _ -> frames @ [ base_frame 1. ]) in
    let rec segs = function
      | (o0, _, _, tm) :: ((o1, op, tr, _) :: _ as rest) ->
        { kf_ms = (o1 -. o0) *. dur; kf_x = Option.map fst tr; kf_y = Option.map snd tr; kf_opacity = op;
          kf_easing = Option.value tm ~default:easing } :: segs rest
      | _ -> [] in
    let _, op0, tr0, _ = List.hd frames in
    Some { kf_delay = delay; kf_iterations = iterations; kf_direction = direction; kf_fill = fill;
           kf_from_x = Option.map fst tr0; kf_from_y = Option.map snd tr0; kf_from_opacity = op0; kf_segs = segs frames }
  with No | Not_found -> None

(* a transition of opacity or of transform (a translation) as one segment:
   its start value through its delay, its end kept after (fill both) *)
let transition_plan ctx ~w ~h ~prop ~(from : cv list) ~(to_ : cv list) ~dur ~delay ~(easing : easing) =
  let plan ?fx ?fy ?fo ?x ?y ?o () =
    Some { kf_delay = delay; kf_iterations = 1.; kf_direction = "normal"; kf_fill = "both";
           kf_from_x = fx; kf_from_y = fy; kf_from_opacity = fo;
           kf_segs = [ { kf_ms = dur; kf_x = x; kf_y = y; kf_opacity = o; kf_easing = easing } ] } in
  match String.lowercase_ascii prop with
  | "opacity" ->
    (match opacity_of_cv from, opacity_of_cv to_ with Some a, Some b -> plan ~fo:a ~o:b () | _ -> None)
  | "transform" ->
    (match translate_of ctx ~w ~h from, translate_of ctx ~w ~h to_ with
     | Some (x0, y0), Some (x1, y1) -> plan ~fx:x0 ~fy:y0 ~x:x1 ~y:y1 ()
     | _ -> None)
  | _ -> None

type sheet = { rules : rule list; imports : (string * cv list) list; faces : font_face list;
               keyframes : (string * keyframes) list;
               (* parsed rule by rule (parse_sheet_unnumbered's memo): its
                  rules' parses, each top-level rule's, in order (the same
                  object for the same text); [] if parsed whole *)
               parts : sheet list }

(* a sheet's rules are numbered from 1 by [flatten], and given their
   sheet's number by [number] (a sheet may be parsed in a worker domain,
   Par; numbered by its caller). Rules of equal specificity are ordered by
   their sheets' places in the list the cascade is given (the document's
   order, an imported sheet before its importer: CSS Cascade 4, order of
   appearance), then by their places in their sheet; not by when their
   sheets were parsed (mynos-3a9g.72) *)
let counter = Atomic.make 0

(* url()s made absolute: against the sheet's own URL (a data: URL, or a
   fragment, as they are) *)
let rec resolve_urls base (decls : decl list) =
  let res u = if u = "" || u.[0] = '#' || (String.length u > 5 && String.lowercase_ascii (String.sub u 0 5) = "data:")
    then u else Url.resolve base u in
  let rec go (c : cv) = match c with
    | Tok (Url u) -> Tok (Url (res u))
    | Func ("url", args) -> Func ("url", List.map (function Tok (String u) -> Tok (String (res u)) | a -> a) args)
    | Func (f, args) -> Func (f, List.map go args)
    | Css.Block (ch, inner) -> Css.Block (ch, List.map go inner)
    | t -> t in
  List.map (fun (d : decl) -> if has_url d.value then { d with value = List.map go d.value } else d) decls

and has_url = function
  | [] -> false
  | (Tok (Url _) | Func ("url", _)) :: _ -> true
  | (Func (_, a) | Css.Block (_, a)) :: r -> has_url a || has_url r
  | _ :: r -> has_url r

(* the declarations the grammar takes (CSS Syntax: an invalid one is
   dropped as the sheet is parsed, so that it does not override another) *)
let valid_decls (decls : decl list) = List.filter (fun (d : decl) -> Cssgrammar.valid d.name d.value) decls

(* an @font-face rule's descriptors: font-family, src (url() and
   format(); local() not), font-weight (one or a range), font-style *)
and font_face ?base (decls : decl list) =
  (* a descriptor given twice: the last (the older src first, the newer
     after it, as pages write for older browsers) *)
  let get n = List.fold_left (fun acc (d : decl) -> if d.name = n then Some d.value else acc) None decls in
  let family = match get "font-family" with
    | Some v ->
      (match List.filter (fun c -> c <> Tok Whitespace) v with
       | [ Tok (String s) ] -> Some s
       | parts when parts <> [] && List.for_all (function Tok (Ident _) -> true | _ -> false) parts ->
         Some (String.concat " " (List.filter_map (function Tok (Ident i) -> Some i | _ -> None) parts))
       | _ -> None)
    | None -> None in
  let res u = match base with
    | Some b when not (String.length u > 5 && String.lowercase_ascii (String.sub u 0 5) = "data:") -> Url.resolve b u
    | _ -> u in
  let src = match get "src" with
    | Some v ->
      (* the sources, comma-separated: url(...) format(...)? *)
      let rec split acc cur = function
        | [] -> List.rev (List.rev cur :: acc)
        | Tok Comma :: r -> split (List.rev cur :: acc) [] r
        | c :: r -> split acc (c :: cur) r in
      List.filter_map (fun part ->
          let url = List.find_map (function
              | Tok (Url u) -> Some u
              | Func ("url", args) -> List.find_map (function Tok (String u) -> Some u | _ -> None) args
              | _ -> None) part in
          let format = List.find_map (function
              | Func ("format", args) ->
                List.find_map (function Tok (String f) | Tok (Ident f) -> Some (String.lowercase_ascii f) | _ -> None) args
              | _ -> None) part in
          Option.map (fun u -> (res u, format)) url) (split [] [] v)
    | None -> [] in
  let weight w = match w with
    | Tok (Ident "normal") -> Some 400 | Tok (Ident "bold") -> Some 700
    | Tok (Number (n, _)) -> Some (int_of_float n)
    | _ -> None in
  let wmin, wmax = match get "font-weight" with
    | Some v ->
      (match List.filter_map weight (List.filter (fun c -> c <> Tok Whitespace) v) with
       | [ a ] -> (a, a) | [ a; b ] -> (min a b, max a b) | _ -> (400, 400))
    | None -> (400, 400) in
  let italic = match get "font-style" with
    | Some v -> List.exists (function Tok (Ident ("italic" | "oblique")) -> true | _ -> false) v
    | None -> false in
  match family, src with
  | Some f, _ :: _ -> Some { ff_family = String.lowercase_ascii f; ff_src = src; ff_wmin = wmin; ff_wmax = wmax; ff_italic = italic }
  | _ -> None

(* a rule whose selector list has parts that end in ::-webkit-scrollbar,
   and whose declarations hide that bar (display: none; width or height
   0): those parts without it, and the list's other parts (None: not so) *)
let hides_webkit_bar (prelude : Css.cv list) (decls : Css.decl list) =
  let parts = List.fold_right (fun c acc -> match c, acc with
      | Css.Tok Comma, _ -> [] :: acc
      | c, cur :: more -> (c :: cur) :: more
      | c, [] -> [ [ c ] ]) prelude [ [] ] in
  let rec strip = function
    | Css.Tok Whitespace :: r -> strip r
    | r -> r in
  let bar part = match strip (List.rev part) with
    | Css.Tok (Ident pe) :: Css.Tok Colon :: Css.Tok Colon :: before
      when String.lowercase_ascii pe = "-webkit-scrollbar" && strip before <> [] -> Some (List.rev before)
    | _ -> None in
  let zero v = match List.filter (fun c -> c <> Css.Tok Whitespace) v with
    | [ Css.Tok (Number (0., _)) ] | [ Css.Tok (Dimension (0., _)) ] -> true | _ -> false in
  let hides = List.exists (fun (d : Css.decl) -> match d.name with
      | "display" -> (match List.filter (fun c -> c <> Css.Tok Whitespace) d.value with
          | [ Css.Tok (Ident k) ] -> String.lowercase_ascii k = "none" | _ -> false)
      | "width" | "height" -> zero d.value
      | _ -> false) decls in
  let bars = List.filter_map bar parts and others = List.filter (fun p -> bar p = None) parts in
  if bars = [] || not hides then None
  else
    let join l = List.concat (List.mapi (fun i p -> if i = 0 then p else Css.Tok Comma :: p) l) in
    Some (join bars, if List.for_all (fun p -> strip p = []) others then [] else join others)

let flatten ~origin ?base ?(media = []) rules_in =
  let out = ref [] and imports = ref [] and faces = ref [] and keyframes = ref [] in
  let counter = ref 0 in
  let rec go media = function
    | [] -> ()
    | Css.Style { prelude; decls } :: rest when hides_webkit_bar prelude decls <> None ->
      (* (X::-webkit-scrollbar { display: none }, or its width or height 0:
         the bar of the scroll containers X names hidden, as
         scrollbar-width: none, which Ariadne's bars read (WebKit's and
         Blink's way, most sites': suno.ai's chips' carousel). The rest of
         the list, if any, as the rule says) *)
      (match hides_webkit_bar prelude decls with
       | Some (bars, others) ->
         go media [ Css.Style { prelude = bars; decls = [ { Css.name = "scrollbar-width"; value = [ Tok (Ident "none") ]; important = false } ] } ];
         if others <> [] then go media [ Css.Style { prelude = others; decls } ]
       | None -> ());
      go media rest
    | Css.Style { prelude; decls } :: rest ->
      (* the author's checked; the browser's own sheet may use its own values *)
      let decls = if origin = Author then valid_decls decls else decls in
      let decls = match base with Some b -> resolve_urls b decls | None -> decls in
      (match Selector.parse_list prelude with
       | Some sels ->
         List.iter (fun sel ->
             let pseudo = Selector.pseudo_element sel in
             if pseudo = None || pseudo = Some "before" || pseudo = Some "after" then begin
               incr counter;
               let anc = Selector.ancestor_keys sel in
               out := { sel; anc; anc_h = filter_slots anc; spec = Selector.specificity sel;
                        order = !counter; sheet = 0; decls; media; origin; pseudo;
                        keys = List.length (Selector.index_keys sel) } :: !out
             end) sels
       | None -> ());
      go media rest
    | Css.At { name = "media"; prelude; block = Some b } :: rest ->
      go (prelude :: media) (nested_rules (Css.block_rules b)); go media rest
    | Css.At { name = "supports"; prelude; block = Some b } :: rest ->
      if supports prelude then go media (nested_rules (Css.block_rules b));
      go media rest
    | Css.At { name = ("layer" | "scope" | "document" | "-moz-document"); block = Some b; _ } :: rest ->
      go media (nested_rules (Css.block_rules b)); go media rest
    | Css.At { name = ("keyframes" | "-webkit-keyframes"); prelude; block = Some b } :: rest ->
      (* (CSS Animations 3: its name an identifier or a string; a keyframe
         selector from, to, or percentages, a comma's list; !important
         declarations within one ignored) *)
      let name = match List.filter (fun c -> c <> Tok Whitespace) prelude with
        | [ Tok (Ident n) ] | [ Tok (String n) ] -> Some n | _ -> None in
      Option.iter (fun name ->
          let frames = List.filter_map (function
              | Css.Style { prelude; decls } ->
                let offs = List.filter_map (fun part ->
                    match List.filter (fun c -> c <> Tok Whitespace) part with
                    | [ Tok (Ident k) ] when String.lowercase_ascii k = "from" -> Some 0.
                    | [ Tok (Ident k) ] when String.lowercase_ascii k = "to" -> Some 1.
                    | [ Tok (Percentage p) ] when p >= 0. && p <= 100. -> Some (p /. 100.)
                    | _ -> None) (split_commas prelude) in
                let decls = List.filter (fun (d : decl) -> not d.important) decls in
                let decls = match base with Some b -> resolve_urls b decls | None -> decls in
                if offs = [] then None else Some (offs, decls)
              | _ -> None) (Css.block_rules b) in
          keyframes := (name, frames) :: !keyframes) name;
      go media rest
    | Css.At { name = "font-face"; block = Some b; _ } :: rest ->
      Option.iter (fun f -> faces := f :: !faces) (font_face ?base (Css.declarations b));
      go media rest
    | Css.At { name = "import"; prelude; block = None } :: rest ->
      (* (where it may be: [top_rules]; a supports() Ariadne does not
         meet: not fetched; its layer: as an unlayered sheet's, layers
         not being ordered apart) *)
      (match import_prelude prelude with
       | Some i when import_supported i -> imports := (i.i_url, i.i_media) :: !imports
       | _ -> ());
      go media rest
    | _ :: rest -> go media rest in
  go media (top_rules rules_in);
  { rules = List.rev !out; imports = List.rev !imports; faces = List.rev !faces; keyframes = List.rev !keyframes; parts = [] }

(* a sheet's rules given its number, one no other sheet has *)
let number (sh : sheet) =
  let id = 1 + Atomic.fetch_and_add counter 1 in
  { sh with rules = List.map (fun r -> { r with sheet = id }) sh.rules }

(* a sheet whose rules are not yet numbered ([number]): what a worker
   domain may do, nothing shared touched (after [prepare]) *)
(* A sheet's text cut at its top-level rules' ends (a block's closing
   brace, an at-statement's semicolon), comments, strings and escapes
   apart: None if its brackets do not match. (One pass, a character at a
   time: String.index and contains are loops too, in OCaml) *)
let split_rules text =
  let n = String.length text in
  let chunks = ref [] and start = ref 0 and depth = ref 0 and i = ref 0 and ok = ref true in
  let cut j = (let c = String.trim (String.sub text !start (j - !start)) in if c <> "" then chunks := c :: !chunks); start := j in
  while !ok && !i < n do
    let c = String.unsafe_get text !i in
    if c = '/' && !i + 1 < n && text.[!i + 1] = '*' then begin
      let rec close j = if j + 1 >= n then n else if text.[j] = '*' && text.[j + 1] = '/' then j + 2 else close (j + 1) in
      i := close (!i + 2)
    end else if c = '"' || c = '\'' then begin
      let rec close j = if j >= n then n else if text.[j] = '\\' then close (j + 2)
        else if text.[j] = c || text.[j] = '\n' then j + 1 else close (j + 1) in
      i := close (!i + 1)
    end else if c = '\\' then i := !i + 2
    else begin
      (match c with
       | '{' | '(' | '[' -> incr depth
       | '}' | ')' | ']' -> decr depth; if !depth < 0 then ok := false else if !depth = 0 && c = '}' then cut (!i + 1)
       | ';' when !depth = 0 -> cut (!i + 1)
       | _ -> ());
      incr i
    end
  done;
  if !ok && !depth = 0 then (cut n; Some (List.rev !chunks)) else None

(* Each top-level rule's parse kept, by its text (its base, media and
   origin with it): a sheet a script changes (insertRule...) is sent to
   Ariadne whole, and was parsed whole each time, its rules there before
   too (bsky.app's 456 KB, 200 ms, a hundred times a minute,
   mynos-3a9g.89). Rules parse alone ([flatten]: each its own) but for
   their numbering, made after, and @import's place: a sheet with one
   parsed whole. A sheet of 4 KB or more; a worker domain's too (locked). *)
let rule_memo : (string, sheet) Hashtbl.t = Hashtbl.create 1024
let rule_memo_lock = Mutex.create ()
(* a text a script made (a sheet's it changed: Style.overrides; a
   constructed sheet's), set below; and its top-level rules' texts, if
   they are known (the CSSOM's: override_rules) *)
let scripted_text : (string -> bool) ref = ref (fun _ -> false)
let scripted_rules : (string -> string array option) ref = ref (fun _ -> None)

(* Large sheets' parses kept from page to page, by their text (base,
   media and origin with it): a page loaded again, or another of the same
   site, parses them no more (YouTube's 4 MB, 2 s of each load before its
   first screen on AArch64). The oldest dropped past [sheet_cache_max]
   bytes of text. Not a sheet a script changes (rule_memo's). A parse
   shared by pages: nothing changes a sheet once parsed (number makes new
   rules). ARIADNE_SHEET_CACHE=0: none, for a comparison *)
let sheet_cache_min = 64 * 1024
let sheet_cache_max = if Sys.getenv_opt "ARIADNE_SHEET_CACHE" = Some "0" then 0 else 8 * 1024 * 1024
let sheet_cache : (string, sheet) Hashtbl.t = Hashtbl.create 16
let sheet_cache_keys : string Queue.t = Queue.create ()
let sheet_cache_bytes = ref 0
let sheet_cache_lock = Mutex.create ()

let rec parse_sheet_unnumbered ?(origin = Author) ?base ?media ?memo text =
  if memo <> None || String.length text < sheet_cache_min || sheet_cache_max = 0 || !scripted_text text
  then parse_sheet_unnumbered_ ~origin ?base ?media ?memo text
  else begin
    let key = (match origin with Author -> "a" | _ -> "u") ^ Option.value base ~default:"" ^ "\000"
              ^ Option.value media ~default:"" ^ "\000" ^ text in
    match Mutex.protect sheet_cache_lock (fun () -> Hashtbl.find_opt sheet_cache key) with
    | Some s -> s
    | None ->
      let s = parse_sheet_unnumbered_ ~origin ?base ?media text in
      Mutex.protect sheet_cache_lock (fun () ->
          if not (Hashtbl.mem sheet_cache key) then begin
            Hashtbl.replace sheet_cache key s; Queue.push key sheet_cache_keys;
            sheet_cache_bytes := !sheet_cache_bytes + String.length key;
            while !sheet_cache_bytes > sheet_cache_max && not (Queue.is_empty sheet_cache_keys) do
              let k = Queue.pop sheet_cache_keys in
              Hashtbl.remove sheet_cache k; sheet_cache_bytes := !sheet_cache_bytes - String.length k
            done
          end);
      s
  end

and parse_sheet_unnumbered_ ?(origin = Author) ?base ?media ?memo text =
  let media_s = media in
  let media = match media with
    | Some m when String.trim m <> "" -> [ Css.parse_values m ]
    | _ -> [] in
  let whole () = flatten ~origin ?base ~media (Css.parse_stylesheet text) in
  let memo = match memo with Some m -> m | None -> String.length text >= 4096 && !scripted_text text in
  if not memo then whole ()
  else match (match !scripted_rules text with Some a -> Some (Array.to_list a) | None -> split_rules text) with
    | None -> whole ()
    | Some chunks ->
      let prefix = (match origin with Author -> "a" | _ -> "u") ^ Option.value base ~default:"" ^ "\000"
                   ^ Option.value media_s ~default:"" ^ "\000" in
      let parts = List.map (fun c ->
          let k = prefix ^ c in
          match Mutex.protect rule_memo_lock (fun () -> Hashtbl.find_opt rule_memo k) with
          | Some p -> p
          | None ->
            let p = flatten ~origin ?base ~media (Css.parse_stylesheet c) in
            Mutex.protect rule_memo_lock (fun () ->
                if Hashtbl.length rule_memo > 100_000 then Hashtbl.reset rule_memo;
                Hashtbl.replace rule_memo k p);
            p) chunks in
      (* (an @import: where it stands decides whether it counts, the
         whole parsed) *)
      if List.exists (fun (p : sheet) -> p.imports <> []) parts then whole () else
      let order = ref 0 in
      { rules = List.concat_map (fun (p : sheet) -> List.map (fun r -> incr order; { r with order = !order }) p.rules) parts;
        imports = [];
        faces = List.concat_map (fun (p : sheet) -> p.faces) parts;
        keyframes = List.concat_map (fun (p : sheet) -> p.keyframes) parts; parts }

let parse_sheet ?origin ?base ?media text = number (parse_sheet_unnumbered ?origin ?base ?media text)

(* before sheets are parsed in several domains: the tables they read made
   (a lazy value forced by two domains at once fails) *)
let prepare () = Cssgrammar.ready (); ignore (Lazy.force prop_info)

(* the browser's own style sheet (the HTML Standard's rendering section,
   15.3), for a screen *)
let ua_text = {|
html, address, blockquote, body, center, dialog, div, figure, figcaption, footer, form, header,
hr, legend, listing, main, p, plaintext, pre, search, xmp, details, summary, article, aside,
h1, h2, h3, h4, h5, h6, hgroup, nav, section, dir, dd, dl, dt, menu, ol, ul, fieldset,
optgroup, frameset, frame, address { display: block }
area, base, basefont, datalist, head, link, meta, noembed, noframes, param, rp, script,
style, template, title, [hidden]:not([hidden=until-found i]), input[type=hidden i],
dialog:not([open]), embed[hidden] { display: none }
[popover]:not(:popover-open):not(dialog[open]) { display: none }
audio:not([controls]) { display: none !important }
dialog:popover-open { display: block }
dialog { position: absolute; left: 0; right: 0; width: fit-content; height: fit-content; margin: auto;
  border: solid; padding: 1em; background-color: Canvas; color: CanvasText }
dialog:modal { position: fixed; overflow: auto; top: 0; bottom: 0; max-width: calc(100% - 6px - 2em);
  max-height: calc(100% - 6px - 2em); z-index: 2147483647 }
slot { display: contents }
[popover] { position: fixed; width: fit-content; height: fit-content; margin: auto; border: solid;
  padding: 0.25em; overflow: auto; color: CanvasText; background-color: Canvas }
:popover-open { z-index: 2147483647 }
:not(:root):fullscreen { position: fixed !important; inset: 0 !important; margin: 0 !important;
  box-sizing: border-box !important; min-width: 0 !important; max-width: none !important;
  min-height: 0 !important; max-height: none !important; width: 100% !important; height: 100% !important;
  transform: none !important; object-fit: contain; z-index: 2147483647 }
iframe:fullscreen { border: none !important; padding: 0 !important }
video { object-fit: contain }
li { display: list-item }
table { display: table } caption { display: table-caption }
colgroup, col { display: table-column }
thead, tbody, tfoot { display: table-row-group } tr { display: table-row }
td, th { display: table-cell }
ruby { display: ruby } rt { display: ruby-text }
html { color: canvastext }
body { margin: 8px }
p, blockquote, figure, listing, plaintext, pre, xmp, dl, menu, ol, ul { margin-top: 1em; margin-bottom: 1em }
blockquote, figure { margin-left: 40px; margin-right: 40px }
dd { margin-left: 40px }
dir, dl dl, ol dl, ul dl, menu dl, dl ol, dl ul, dl menu, ol ol, ol ul, ol menu, ul ol, ul ul,
ul menu, menu ol, menu ul, menu menu { margin-top: 0; margin-bottom: 0 }
ol, ul, menu, dir { padding-left: 40px }
ol { list-style-type: decimal }
ul ul, ol ul, menu ul { list-style-type: circle }
ul ul ul, ul ol ul, ol ul ul, ol ol ul { list-style-type: square }
h1 { margin: 0.67em 0; font-size: 2em; font-weight: bold }
h2 { margin: 0.83em 0; font-size: 1.5em; font-weight: bold }
h3 { margin: 1em 0; font-size: 1.17em; font-weight: bold }
h4 { margin: 1.33em 0; font-size: 1em; font-weight: bold }
h5 { margin: 1.67em 0; font-size: 0.83em; font-weight: bold }
h6 { margin: 2.33em 0; font-size: 0.67em; font-weight: bold }
hr { margin: 0.5em auto; border: 1px inset gray; color: gray }
fieldset { margin: 0 2px; padding: 0.35em 0.75em 0.625em; border: 2px groove threedface }
legend { padding: 0 2px }
address, cite, dfn, em, i, var { font-style: italic }
b, strong, th { font-weight: bold }
code, kbd, samp, tt, pre, listing, plaintext, xmp { font-family: monospace }
pre, listing, plaintext, xmp { white-space: pre }
textarea { white-space: pre-wrap }
textarea[wrap=off i] { white-space: pre }
small { font-size: smaller } big { font-size: larger }
sub, sup { font-size: smaller }
u, ins { text-decoration: underline }
s, strike, del { text-decoration: line-through }
mark { background: yellow; color: black }
center { text-align: -webkit-center }
th { text-align: center }
td, th { padding: 1px }
table { border-spacing: 2px; box-sizing: border-box }
thead, tbody, tfoot, tr { vertical-align: middle }
td, th { vertical-align: inherit }
sub { vertical-align: sub } sup { vertical-align: super }
input, button, select, textarea { display: inline-block }
iframe { border: 2px inset #767676 }
input, button, select, textarea { overflow: hidden }
input, button, select, textarea { font: 13.3333px sans-serif; color: fieldtext; letter-spacing: normal }
input, select, textarea { background-color: field }
textarea { font-family: monospace }
button, input[type=submit i], input[type=reset i], input[type=button i], select { background-color: buttonface }
button { border: 2px outset buttonborder; padding: 1px 6px; text-align: center; color: buttontext }
input[disabled], button[disabled], select[disabled], textarea[disabled] { color: graytext }
caption { text-align: center }
a:link { color: linktext; text-decoration: underline }
a:visited { color: visitedtext; text-decoration: underline }
abbr[title], acronym[title] { text-decoration: underline }
nobr { white-space: nowrap }
details > summary:first-of-type { display: list-item; counter-increment: list-item 0; list-style: disclosure-closed inside }
details[open] > summary:first-of-type { list-style-type: disclosure-open }
noscript { display: block }
q::before { content: open-quote }
br { display: inline }
|}

let ua_sheet = lazy (parse_sheet ~origin:User_agent ua_text)

(* quirks mode (no doctype, an old one): tables do not inherit these
   (the rendering section, 15.3.7) *)
(* the HTML Standard's rendering (15.3.1), a document with scripting:
   noscript not rendered *)
let ua_scripting = lazy (parse_sheet ~origin:User_agent {|noscript { display: none !important }|})

let ua_quirks = lazy (parse_sheet ~origin:User_agent {|
table { font-weight: initial; font-style: initial; font-size: initial; line-height: initial;
        white-space: initial; text-align: initial }
|})

(* the HTML attributes that act as CSS (the rendering section's
   "presentational hints"): author origin, specificity 0, before the rest *)
(* the attributes [hints] reads (an element's, a table's for its cells):
   a change of one, the element's subtree styled again, no selector naming
   it (an iframe's height attribute set: its box, its window's viewport) *)
let hint_attributes = [ "fill"; "stroke"; "stroke-width"; "color"; "bgcolor"; "text"; "size"; "align";
                        "width"; "height"; "border"; "cellpadding"; "nowrap" ]

let hints (n : Dom.node) =
  let a = Dom.attr n in
  let d name value = { name; value = Css.parse_values value; important = false } in
  let dim name v =
    let v = String.trim v in
    if v = "" then []
    else if String.ends_with ~suffix:"%" v then [ d name v ]
    else match float_of_string_opt v with
      | Some f -> [ d name (Printf.sprintf "%gpx" f) ]
      | None -> [] in
  let name = Dom.name n in
  List.concat [
    (* SVG's presentation attributes (below every author rule) *)
    (if Dom.ns n = Some Dom.Svg then
       List.filter_map (fun k -> Option.map (fun v -> d k v) (a k)) [ "fill"; "stroke"; "stroke-width"; "color" ]
     else []);
    (match a "bgcolor" with Some c -> [ d "background-color" c ] | None -> []);
    (match name, a "color" with "font", Some c -> [ d "color" c ] | _ -> []);
    (match name, a "text" with "body", Some c -> [ d "color" c ] | _ -> []);
    (match name, a "size" with
     | "font", Some sz ->
       let base = match int_of_string_opt (String.trim sz) with
         | Some k when String.length (String.trim sz) > 0 && (sz.[0] = '+' || sz.[0] = '-') -> 3 + k
         | Some k -> k | None -> 3 in
       let px = [| 10; 13; 16; 18; 24; 32; 48 |].(max 1 (min 7 base) - 1) in
       [ d "font-size" (string_of_int px ^ "px") ]
     | _ -> []);
    (match a "align" with
     | Some al when List.mem name [ "p"; "div"; "h1"; "h2"; "h3"; "h4"; "h5"; "h6"; "td"; "th"; "tr";
                                    "tbody"; "thead"; "tfoot"; "caption" ] ->
       (match String.lowercase_ascii al with
        | "center" | "middle" -> [ d "text-align" "-webkit-center" ]
        | "left" | "right" -> [ d "text-align" ("-webkit-" ^ String.lowercase_ascii al) ]
        | "justify" -> [ d "text-align" "justify" ]
        | _ -> [])
     | Some al when name = "table" && String.lowercase_ascii al = "center" ->
       [ d "margin-left" "auto"; d "margin-right" "auto" ]
     | _ -> []);
    (if List.mem name [ "img"; "table"; "td"; "th"; "col"; "iframe"; "video"; "canvas"; "embed"; "object"; "hr" ]
     then (match a "width" with Some w -> dim "width" w | None -> [])
          @ (match a "height" with Some h when name <> "td" && name <> "th" -> dim "height" h | _ -> [])
     else []);
    (match name, a "border" with
     | "table", Some b ->
       let w = Option.value (int_of_string_opt (String.trim b)) ~default:1 in
       if w > 0 then [ d "border" (Printf.sprintf "%dpx outset gray" w) ] else []
     | _ -> []);
    (match name, a "cellpadding" with
     | "table", Some _ -> []
     | _ -> []);
    (match name, a "nowrap" with ("td" | "th"), Some _ -> [ d "white-space" "nowrap" ] | _ -> []);
  ]

(* ---- the cascade ---- *)

type index = {
  by_id : (string, rule list) Hashtbl.t;
  by_class : (string, rule list) Hashtbl.t;
  by_tag : (string, rule list) Hashtbl.t;
  by_attr : (string, rule list) Hashtbl.t;  (* by an attribute's name, lower case *)
  mutable any : rule list;
  mutable linkish : rule list;             (* the rules :link or :visited sit in (Selector.visited_in) *)
  mutable places : (int, int) Hashtbl.t;   (* a sheet's number: its place in the index's sheets *)
}

let empty_index () = { by_id = Hashtbl.create 256; by_class = Hashtbl.create 1024; by_tag = Hashtbl.create 64;
                       by_attr = Hashtbl.create 64; any = []; linkish = [];
                       places = Hashtbl.create 16 }

(* the sheets' places, in their order (a sheet given twice: its last) *)
let place_sheets ix sheets =
  let t = Hashtbl.create 16 in
  List.iteri (fun i (sh : sheet) -> match sh.rules with
      | r :: _ -> Hashtbl.replace t r.sheet i
      | [] -> ()) sheets;
  ix.places <- t

(* the elements' rules, or (with [~pseudo:true]) the pseudo-elements' *)
(* [into]: an index to add the sheets' rules to (a copy of another's) *)
let build_index ?(pseudo = false) ?into ~width ~height sheets =
  let ix = match into with
    | Some ix -> ix
    | None -> let ix = empty_index () in place_sheets ix sheets; ix in
  let add tbl k r = Hashtbl.replace tbl k (r :: Option.value (Hashtbl.find_opt tbl k) ~default:[]) in
  List.iter (fun sh ->
      List.iter (fun r ->
          if (r.pseudo <> None) = pseudo && List.for_all (media_ok ~width ~height) r.media then begin
            if Selector.visited_in r.sel then ix.linkish <- r :: ix.linkish;
            match Selector.index_keys r.sel with
            | [] -> ix.any <- r :: ix.any
            | ks -> List.iter (function
                | Selector.I_id i -> add ix.by_id i r
                | I_class c -> add ix.by_class c r
                | I_tag t -> add ix.by_tag t r
                | I_attr a -> add ix.by_attr a r) ks end) sh.rules) sheets;
  ix

(* a table of styles shared with the one it was made from: its own
   entries, those it took away (gone), and the rest its base's, a table
   no one changes once shared. A restyle of a few elements made the next
   styles' table a copy of the last one's, all of it: Gmail's Compose,
   its ~4,000 entries copied at each of ~100 restyles, 0.07-0.26 s of its
   0.8-1.0 s of restyling on a Pi 400 (mynos-y66b). The next one takes
   this one's own and gone entries, while few; else all of it, once *)
module Shared = struct
  module H = Hashtbl
  type ('k, 'v) t = { own : ('k, 'v) H.t; base : ('k, 'v) H.t; gone : ('k, unit) H.t; mutable n : int }
  let create n = { own = H.create n; base = H.create 1; gone = H.create 1; n = 0 }
  let find_opt t k = match H.find_opt t.own k with
    | Some _ as r -> r
    | None ->
      if H.length t.base = 0 || (H.length t.gone > 0 && H.mem t.gone k) then None
      else H.find_opt t.base k
  let mem t k =
    H.mem t.own k || (H.length t.base > 0 && not (H.length t.gone > 0 && H.mem t.gone k) && H.mem t.base k)
  let replace t k v = match find_opt t k with
    | Some w when w == v -> ()
    | w ->
      (match w with None -> t.n <- t.n + 1 | Some _ -> ());
      H.replace t.own k v;
      if H.length t.gone > 0 then H.remove t.gone k
  let remove t k =
    if mem t k then begin
      t.n <- t.n - 1;
      H.remove t.own k;
      if H.length t.base > 0 && H.mem t.base k then H.replace t.gone k ()
    end
  let length t = t.n
  let iter f t =
    H.iter f t.own;
    if H.length t.base > 0 then
      H.iter (fun k v -> if not (H.mem t.own k || (H.length t.gone > 0 && H.mem t.gone k)) then f k v) t.base
  (* the next styles' table, at first these entries: this one's own the
     base (no one changes it after its restyle), or its own and gone
     copied over the same base, or all of it in a new base when those
     are an eighth of it (each copy the changes since the base, the whole
     once in a while) *)
  let derive t =
    if H.length t.base = 0 then { own = H.create 64; base = t.own; gone = H.create 8; n = t.n }
    else if H.length t.own + H.length t.gone <= max 256 (H.length t.base / 8) then
      { own = H.copy t.own; base = t.base; gone = H.copy t.gone; n = t.n }
    else begin
      let all = H.create (t.n + 64) in
      iter (H.replace all) t;
      { own = H.create 64; base = all; gone = H.create 8; n = t.n }
    end
end
module ST = Shared
module SP = Shared

type styles = {
  table : (int, t) ST.t;
  pseudos : (int * string, t * string) SP.t;                        (* an element's ::before, ::after: style, text *)
  (* ::before's and ::after's boxes' styles a layout put (Layout.generated_node),
     before the table: these styles' own, the table shared with others *)
  boxes : (int, t) Hashtbl.t;
  root : t;
  stamp : int;                                        (* Dom.mutations when computed *)
  gen : int;                                          (* its own number, one no other styles have *)
  (* made from the styles numbered so (compute's ?prev): the elements
     whose style was computed again, the others' the same objects (a
     layout's look for what changed: theirs alone, Layout.prepare_cache);
     None: not known (made whole, or too many) *)
  touched : (int * Dom.node list) option;
  (* (the same for the styles before those, a few back, newest first: each
     its number and the elements computed since it; a layout two restyles
     behind finds its own (Gmail's Compose: a walk of all its nodes, ~45 ms
     on a Pi 400, three times a Compose)) *)
  touched_back : (int * Dom.node list) list;
  (* (the elements styled by the last walk of the whole tree: the table
     grows past them by the elements removed since, which a walk of the
     changes alone does not see) *)
  full_n : int;
  vgen : int;                                         (* Nodes.visited_gen's when computed *)
}
let styles_gen = Atomic.make 0
(* the elements computed again since the styles numbered [gen] (the
   others the same objects), if known *)
let touched_since (st : styles) gen =
  match st.touched with
  | Some (g, l) when g = gen -> Some l
  | _ -> List.assoc_opt gen st.touched_back

(* (the layout's most frequent call: its steps written out. A generated
   box's id is below 0) *)
let get_id st id =
  if id < 0 && Hashtbl.length st.boxes > 0 && Hashtbl.mem st.boxes id then Hashtbl.find_opt st.boxes id
  else
    let t = st.table in
    match Hashtbl.find_opt t.ST.own id with
    | Some _ as r -> r
    | None ->
      if Hashtbl.length t.ST.base = 0 || (Hashtbl.length t.ST.gone > 0 && Hashtbl.mem t.ST.gone id) then None
      else Hashtbl.find_opt t.ST.base id
let get st (n : Dom.node) =
  let id = n.id in
  if id < 0 && Hashtbl.length st.boxes > 0 && Hashtbl.mem st.boxes id then Hashtbl.find_opt st.boxes id
  else
    let t = st.table in
    match Hashtbl.find_opt t.ST.own id with
    | Some _ as r -> r
    | None ->
      if Hashtbl.length t.ST.base = 0 || (Hashtbl.length t.ST.gone > 0 && Hashtbl.mem t.ST.gone id) then None
      else Hashtbl.find_opt t.ST.base id
(* a generated box's style, for the layout: these styles' alone *)
let set_box st id s = Hashtbl.replace st.boxes id s
(* the elements styled, as many as there are *)
let count st = ST.length st.table
let iter f st = ST.iter f st.table

(* an element's ::before or ::after, if it has one: its style and its text *)
let pseudo st (n : Dom.node) which = SP.find_opt st.pseudos (n.id, which)

let classes = Dom.classes

(* the ancestor filter: how many of the current element's ancestors have
   each tag, class and id (by the keys' slots: filter_slots); a rule whose
   ancestor keys are not all there cannot match, and is not tried. Its
   keys' slots, not the strings: string lookups were most of the
   matching's time, ~180 rules an element walked, most refused here *)
type filter = Bytes.t
let new_filter () = Bytes.make (2 * filter_size) '\000'

let filter_keys n =
  Dom.name n :: (match Dom.attr n "id" with Some i -> [ "#" ^ i ] | None -> [])
  @ List.map (fun c -> "." ^ c) (classes n)

(* (an element's slots, kept for each domain: made of its type, its id
   and its classes, the same while they are (Dom's list of its classes,
   made again when its class attribute changes). Made at each element a
   walk entered and left, a fifth of a restyle's walk on YouTube) *)
let filter_memo : (int, string * string option * string list * int array) Hashtbl.t Domain.DLS.key =
  Domain.DLS.new_key (fun () -> Hashtbl.create 1024)
let element_slots (n : Dom.node) =
  let memo = Domain.DLS.get filter_memo in
  let name = Dom.name n and id = Dom.attr n "id" and cls = classes n in
  match Hashtbl.find_opt memo n.id with
  | Some (nm, i, c, slots) when c == cls && nm == name && i = id -> slots
  | _ ->
    let slots = filter_slots (filter_keys n) in
    if Hashtbl.length memo >= 65_536 then Hashtbl.reset memo;
    Hashtbl.replace memo n.id (name, id, cls, slots);
    slots

(* (16 bits a slot: past 65535 ancestors with keys in one, it stays there) *)
let filter_slots_add (f : filter) slots d =
  Array.iter (fun i ->
      let v = Bytes.get_uint16_le f (2 * i) in
      if v < 0xFFFF then Bytes.set_uint16_le f (2 * i) (v + d)) slots
let filter_add (f : filter) n d = filter_slots_add f (element_slots n) d

let may_match (f : filter) r =
  let h = r.anc_h in
  let rec go i = i >= Array.length h || (Bytes.get_uint16_le f (2 * Array.unsafe_get h i) <> 0 && go (i + 1)) in
  go 0
(* selector tests in the last cascades (the profile's, mynos-ea9s) *)
let p_tests = ref 0
(* the per-element parts timed (matching, values), the tests counted, only when asked *)
let profiling = ref false

(* the declarations that apply to an element, from the lowest priority to
   the highest: the browser's, the hints, the author's, the style
   attribute; then the important ones *)
let rec declarations_for ?(filter = new_filter ()) ?pseudo ix (n : Dom.node) =
  decls_of ?pseudo ix n (matched_rules ~filter ?pseudo ix n)

(* the rules that match an element (in no order) *)
and matched_rules ~filter ?pseudo ix (n : Dom.node) =
  let candidates = ref [] in
  (* (a rule filed by two keys or more, found again by another: once) *)
  let take l = List.iter (fun r ->
      if (pseudo = None || r.pseudo = pseudo) && may_match filter r && (r.keys < 2 || not (List.memq r !candidates))
         && ((if !profiling then incr p_tests); Selector.matches r.sel n) then
        candidates := r :: !candidates) l in
  take ix.any;
  (match Dom.attr n "id" with Some i -> take (Option.value (Hashtbl.find_opt ix.by_id i) ~default:[]) | None -> ());
  List.iter (fun c -> take (Option.value (Hashtbl.find_opt ix.by_class c) ~default:[])) (List.sort_uniq compare (classes n));
  let tag = Dom.name n in
  take (Option.value (Hashtbl.find_opt ix.by_tag tag) ~default:[]);
  (* (a foreign element's name in any case: a type selector matches it as
     Selector's simple_matches does, lower case) *)
  (let lt = String.lowercase_ascii tag in if lt <> tag then take (Option.value (Hashtbl.find_opt ix.by_tag lt) ~default:[]));
  if Hashtbl.length ix.by_attr > 0 then
    List.iter (fun a -> take (Option.value (Hashtbl.find_opt ix.by_attr a) ~default:[]))
      (List.sort_uniq compare (List.map (fun (a : Dom.attr) -> String.lowercase_ascii a.name) (Dom.attrs n)));
  !candidates

(* their declarations, from the lowest priority to the highest *)
and decls_of ?pseudo ix (n : Dom.node) candidates =
  (* one rule matched through two keys counts once *)
  let place r = Option.value (Hashtbl.find_opt ix.places r.sheet) ~default:(-1) in
  let matched = List.map snd (List.sort_uniq (fun (a, _) (b, _) -> compare a b)
      (List.map (fun r -> ((r.origin = Author, r.spec, place r, r.order), r)) candidates)) in
  let ua = List.filter (fun r -> r.origin = User_agent) matched
  and author = List.filter (fun r -> r.origin = Author) matched in
  let inline = match Dom.attr n "style", pseudo with Some s, None -> valid_decls (Css.parse_declarations s) | _ -> [] in
  let normal ds = List.filter (fun d -> not d.important) ds
  and important ds = List.filter (fun d -> d.important) ds in
  let all_of rules = List.concat_map (fun r -> r.decls) rules in
  (* (the page styling the border: a form control's native look is then
     dropped, as browsers do for an author-level border; told by a
     declaration of Ariadne's own, the cascade's origins being merged
     here) *)
  let border_prop (d : Css.decl) =
    String.starts_with ~prefix:"border" d.name && not (String.ends_with ~suffix:"-radius" d.name)
    && not (String.starts_with ~prefix:"border-image" d.name)
    && d.name <> "border-collapse" && d.name <> "border-spacing" in
  let declared = if List.exists border_prop (all_of author) || List.exists border_prop inline
    then [ { Css.name = "-ariadne-border-declared"; value = []; important = false } ] else [] in
  normal (all_of ua) @ (if pseudo = None then hints n else []) @ normal (all_of author) @ normal inline
  @ important (all_of author) @ important inline @ important (all_of ua) @ declared

(* a ::before's or ::after's content, as text: strings, attr(), quotes;
   None for none, normal, or nothing to show *)
let content_text (n : Dom.node) (v : cv list) =
  match List.filter (fun c -> c <> Tok Whitespace) v with
  | [ Tok (Ident ("none" | "normal")) ] -> None
  | parts ->
    (* (after a /: its alternative text, for accessibility, not shown:
       CSS Generated Content 3, 2) *)
    let rec shown = function [] -> [] | Tok (Delim "/") :: _ -> [] | c :: r -> c :: shown r in
    let parts = shown parts in
    let b = Buffer.create 16 in
    List.iter (function
        | Tok (String s) -> Buffer.add_string b s
        | Func ("attr", args) ->
          (match Css.trim args with
           | Tok (Ident a) :: _ -> Buffer.add_string b (Option.value (Dom.attr n (String.lowercase_ascii a)) ~default:"")
           | _ -> ())
        | Tok (Ident "open-quote") -> Buffer.add_string b "\xe2\x80\x9c"
        | Tok (Ident "close-quote") -> Buffer.add_string b "\xe2\x80\x9d"
        | _ -> ()) parts;
    (* (an empty string is content too: an empty box, a clearfix's;
       CSS 2 12.2: only none and normal make no box) *)
    Some (Buffer.contents b)

(* each document's @font-face rules, as its last cascade had them (Fonts
   reads them: a style's scope is its document's) *)
let faces_lock = Mutex.create ()
let faces_by_scope : (int, font_face list) Hashtbl.t = Hashtbl.create 8
(* one more each time a document's faces change (the fonts' choices
   remembered until then) *)
let faces_gen = ref 0
let faces_of scope = Mutex.protect faces_lock (fun () -> Option.value (Hashtbl.find_opt faces_by_scope scope) ~default:[])

(* the last cascade's: styles kept, styles computed (the trace's) *)
let last_counts = ref (0, 0)
(* a restyle's :has()s: the changes looked at, the uses, the anchors
   looked at (ancestors, earlier siblings), the uses tried on them *)
let has_counts = ref (0, 0, 0, 0)
(* the last cascade's costs, by part (ARIADNE_SLOW_CALLS' log: mynos-ea9s) *)
let last_profile = ref ""
(* its clock (the core has no Unix: Scripts gives it the wall clock) *)
let prof_clock : (unit -> float) ref = ref Sys.time

(* the sheets' rule indexes (elements', pseudo-elements'), kept for the
   next cascade with the same sheets at the same size (a script's change
   leaves them as they are) *)
(* a feature's: where the rules read it, and the subjects of those that
   read it before a combinator (None: any element) *)
type feature = { mutable where : int; mutable targets : (string, unit) Hashtbl.t option }

let index_memo : (sheet list * int * int * index * index * (string, feature) Hashtbl.t) list ref = ref []
let index_lock = Mutex.create ()
(* (a copy to add to: the lists are shared, the tables and features not) *)
let copy_index ix = { by_id = Hashtbl.copy ix.by_id; by_class = Hashtbl.copy ix.by_class;
                      by_tag = Hashtbl.copy ix.by_tag; by_attr = Hashtbl.copy ix.by_attr; any = ix.any; linkish = ix.linkish; places = ix.places }
let copy_features feats =
  let c = Hashtbl.create (Hashtbl.length feats) in
  Hashtbl.iter (fun k f -> Hashtbl.replace c k { where = f.where; targets = Option.map Hashtbl.copy f.targets }) feats;
  c
(* the subjects' keys of the rules whose subjects may match by their place
   among their siblings (Selector.sibling_sensitive): an element none of
   them names keeps its style when a sibling is inserted or removed (a row
   inserted in a list of 1500: each of the others' styles made again and
   compared, 9 ms; mynos-3a9g.89.8); a rule whose subject may be any
   element (".menu :first-child"), a key one of its ancestors must have
   (Selector.ancestor_keys: "#id", ".class", a type): YouTube's one such
   rule had every sibling rechecked. None: a rule with neither. Kept for
   the last list of sheets *)
type sibling_keys = { sk_keys : (string, unit) Hashtbl.t; sk_ancs : string list }
let sibling_memo : (sheet list * sibling_keys option) option ref = ref None
let sibling_lock = Mutex.create ()
let sibling_keys sheets =
  match Mutex.protect sibling_lock (fun () -> match !sibling_memo with
      | Some (s, k) when s == sheets -> Some k
      | _ -> None) with
  | Some k -> k
  | None ->
    let keys = Hashtbl.create 16 and ancs = ref [] and all = ref false in
    List.iter (fun (sh : sheet) -> List.iter (fun (r : rule) ->
        if not !all && Selector.sibling_sensitive r.sel then
          match Selector.subject_keys r.sel, r.anc with
          | Some k, _ -> Hashtbl.replace keys k ()
          | None, a :: _ -> if not (List.mem a !ancs) then ancs := a :: !ancs
          | None, [] -> all := true) sh.rules) sheets;
    let k = if !all then None else Some { sk_keys = keys; sk_ancs = !ancs } in
    Mutex.protect sibling_lock (fun () -> sibling_memo := Some (sheets, k));
    k

(* an element one of these rules may name: by its type, id or a class, or
   by an ancestor's. (Partly applied, for one pass over a tree that does not
   change meanwhile: the keys split by kind once, and an ancestor's answer
   kept for its children's siblings, the next one asked mostly a sibling;
   none: nothing named, the rows below a row inserted in a long list asked
   for nothing, mynos-3a9g.89.8) *)
let named_by sk =
  if Hashtbl.length sk.sk_keys = 0 && sk.sk_ancs = [] then (fun _ -> false) else begin
    let tags = Hashtbl.create 8 and ids = Hashtbl.create 8 and classes = Hashtbl.create 8 in
    Hashtbl.iter (fun k () ->
        if String.length k > 2 then
          let v = String.sub k 2 (String.length k - 2) in
          match k.[0] with 't' -> Hashtbl.replace tags v () | 'i' -> Hashtbl.replace ids v () | 'c' -> Hashtbl.replace classes v () | _ -> ())
      sk.sk_keys;
    let ancs = List.filter_map (fun k ->
        if k = "" then None
        else if k.[0] = '#' then Some (`Id (String.sub k 1 (String.length k - 1)))
        else if k.[0] = '.' then Some (`Class (String.sub k 1 (String.length k - 1)))
        else Some (`Tag k)) sk.sk_ancs in
    let has_key (x : Dom.node) k = match x.kind, k with
      | Dom.Element _, `Id i -> Dom.attr x "id" = Some i
      | Dom.Element _, `Class c -> List.mem c (Dom.classes x)
      | Dom.Element { name; _ }, `Tag t -> String.lowercase_ascii name = t
      | _ -> false in
    let rec up (x : Dom.node) = match x.parent with
      | Some p -> List.exists (has_key p) ancs || up p
      | None -> false in
    let last = ref None in
    let under (n : Dom.node) = match n.parent with
      | None -> false
      | Some p -> (match !last with
          | Some (q, r) when q == p -> r
          | _ -> let r = List.exists (has_key p) ancs || up p in last := Some (p, r); r) in
    let nt = Hashtbl.length tags > 0 and ni = Hashtbl.length ids > 0 and nc = Hashtbl.length classes > 0 in
    fun (n : Dom.node) ->
      (match n.kind with
       | Dom.Element { name; _ } ->
         (nt && Hashtbl.mem tags (String.lowercase_ascii name))
         || (ni && (match Dom.attr n "id" with Some i -> Hashtbl.mem ids i | None -> false))
         || (nc && List.exists (fun c -> Hashtbl.mem classes c) (Dom.classes n))
       | _ -> false)
      || (ancs <> [] && under n)
  end

let indexes ~width ~height sheets =
  let same a b = List.length a = List.length b && List.for_all2 ( == ) a b in
  match Mutex.protect index_lock (fun () ->
      List.find_opt (fun (s, w, h, _, _, _) -> w = width && h = height && same s sheets) !index_memo) with
  | Some (_, _, _, ix, pix, feats) -> (ix, pix, feats)
  | None ->
    (* the indexes of fewer sheets, all of them among these (a page that
       added a sheet: YouTube's <style>s, 22,000 rules indexed again at each
       one, 100-200 ms, mynos-ea9s): copied, the other sheets' rules added.
       A rule's place in the cascade is its (origin, specificity, its
       sheet's place in these sheets, its place in its sheet), not its
       place in the index's lists; the places made again for these *)
    let base = Mutex.protect index_lock (fun () ->
        List.fold_left (fun best ((s, w, h, _, _, _) as e) ->
            if w = width && h = height && List.for_all (fun x -> List.memq x sheets) s then
              match best with
              | Some (bs, _, _, _, _, _) when List.length bs >= List.length s -> best
              | _ -> Some e
            else best) None !index_memo) in
    let ix, pix, feats, todo = match base with
      | Some (s, _, _, ix, pix, feats) ->
        (copy_index ix, copy_index pix, copy_features feats, List.filter (fun x -> not (List.memq x s)) sheets)
      | None ->
        (empty_index (), empty_index (), Hashtbl.create 1024, sheets) in
    let ix = build_index ~into:ix ~width ~height todo and pix = build_index ~pseudo:true ~into:pix ~width ~height todo in
    place_sheets ix sheets; pix.places <- ix.places;
    (* the features the rules read, and where (Selector.features) *)
    List.iter (fun (sh : sheet) -> List.iter (fun (r : rule) ->
        (* (the subject's keys: one of them it needs, Selector.compound_keys) *)
        (* (a ::before's or ::after's rule: "!" before them, its element
           made again with them; rechecked, its own style the same, its
           ::before was not made, as sheet_targets' keys) *)
        let bang = match r.pseudo with Some ("before" | "after") -> "!" | _ -> "" in
        let subj = match Selector.index_keys r.sel with [] -> None | ks -> Some (List.map (fun k -> bang ^ Selector.key_name k) ks) in
        Selector.features r.sel (fun k w ->
            (* (16: the element's own, its ::before or ::after made again) *)
            let w = if bang <> "" && w land 1 <> 0 then w lor 16 else w in
            let f = match Hashtbl.find_opt feats k with
              | Some f -> f
              | None -> let f = { where = 0; targets = Some (Hashtbl.create 4) } in Hashtbl.replace feats k f; f in
            f.where <- f.where lor w;
            if w land 6 <> 0 then
              match f.targets, subj with
              | Some t, Some s -> List.iter (fun k -> Hashtbl.replace t k ()) s
              | Some _, None -> f.targets <- None
              | None, _ -> ()))
        sh.rules) todo;
    Mutex.protect index_lock (fun () ->
        index_memo := (sheets, width, height, ix, pix, feats) :: List.filteri (fun i _ -> i < 7) !index_memo);
    (ix, pix, feats)

(* [prev]: the styles of the last cascade, with the same sheets and
   viewport, and the elements whose subtrees changed since (theirs computed
   again; the others' kept) *)
(* ---- CSS Animations: the running ones ---- *)

(* the time animations run by (seconds; the window sets the clock) *)
let clock : (unit -> float) ref = ref (fun () -> 0.)
let anim_lock = Mutex.create ()
(* each element's animations: name, index, start time, paused at *)
let anim_starts : (int, (string * int * float * float option) list) Hashtbl.t = Hashtbl.create 16
(* each animation's last phase (-1 before, its iteration, max_int after) *)
let anim_phases : (int * string * int, int) Hashtbl.t = Hashtbl.create 16
(* the elements whose animations run now, by document: restyled each frame *)
let animating : (int, (int, Dom.node) Hashtbl.t) Hashtbl.t = Hashtbl.create 4
(* events to fire: the element, animationstart / iteration / end, the
   animation's name, its elapsed time *)
let anim_events : (Dom.node * string * string * float * string option) Queue.t = Queue.create ()
(* how many elements have animation or transition state: none, the
   cascade passes every element by without a lock *)
let anim_state_n = ref 0

(* CSS Transitions: each element's cascaded values last seen (of the
   properties it transitions), and its running transitions: property,
   from, to, start, duration, timing *)
let trans_seen : (int, (string * cv list) list) Hashtbl.t = Hashtbl.create 16
let trans_running : (int, (string * cv list * cv list * float * float * (float -> float)) list) Hashtbl.t = Hashtbl.create 16

(* Web Animations: the animations scripts made (element.animate, new
   Animation), each element's in their composite order: keyframes (as
   @keyframes', a keyframe's easing an animation-timing-function), the
   timing (milliseconds), and the time each is at: a start (the epoch's
   milliseconds) and a rate, or a time held (paused, finished, set) *)
type script_anim = {
  sa_frames : keyframes; sa_delay : float; sa_end_delay : float; sa_fill : string; sa_iter_start : float;
  sa_iters : float; sa_dur : float; sa_dir : string; sa_easing : float -> float;
  sa_start : float option; sa_rate : float; sa_hold : float option;
}
let script_anims : (int, script_anim list) Hashtbl.t = Hashtbl.create 8
(* Web Animations on CSS animations (a CSSAnimation's play, pause, cancel):
   by element, name, index; and each element's CSS animations' timing as
   last cascaded (name, index, duration, delay, iterations, direction,
   fill, timing function: seconds), for getAnimations *)
type css_hold = { mutable h_paused : bool option; mutable h_cancelled : bool }
let css_holds : (int * string * int, css_hold) Hashtbl.t = Hashtbl.create 8
(* each CSS animation's serial, by element, name, index: the same one's
   when animation-name's list changes about it (matched by name from the
   list's end, CSS Animations 1 4.2), a script's object for it kept *)
let anim_serials : (int * string * int, int) Hashtbl.t = Hashtbl.create 16
let anim_serial_n = ref 0
let anim_info : (int, (string * int * float * float * float * string * string * string) list) Hashtbl.t = Hashtbl.create 16
(* each document's @keyframes as its last cascade had them (getKeyframes) *)
let doc_keyframes : (int, (string, keyframes) Hashtbl.t) Hashtbl.t = Hashtbl.create 4

(* ---- animations the display runs (mynos-b9xa.5) ---- *)
(* an element's one running animation or transition, of opacity and a
   translation, as displayd's keyframes would run it: which one it is (a
   new one, another key), its time 0 (the clock's, its delay counted
   from it), its plan for a border box w x h (CSS pixels), and that box
   as layout last found it *)
type display_anim = { da_key : string; da_start : float; da_plan : w:float -> h:float -> kf_plan option;
                      mutable da_box : (float * float) option }
let display_anims : (int, display_anim) Hashtbl.t = Hashtbl.create 8
(* those the window has the display run: not restyled each frame, only at
   their turns (a start, an iteration, an end) and when a script reads
   them (stale_animations) *)
let display_run : (int, unit) Hashtbl.t = Hashtbl.create 8
let set_display_run id on =
  Mutex.protect anim_lock (fun () -> if on then Hashtbl.replace display_run id () else Hashtbl.remove display_run id)
let display_anim id = Mutex.protect anim_lock (fun () -> Hashtbl.find_opt display_anims id)
(* two styles of a box the same but for its opacity and transform: an
   animation's step that changes what it paints, not where anything is *)
let paint_only_same (a : t) (b : t) =
  (* (and the values kept for scripts, extra: those two's as the step left them) *)
  let strip x = { x with own_opacity = 0.; opacity = 0.; transform = a.transform; tfm = a.tfm; transparent = false;
                         extra = List.filter (fun (k, _) -> k <> "transform" && k <> "opacity") x.extra } in
  try strip a = strip b with Invalid_argument _ -> false
(* (layout: the element's border box) *)
let note_box id w h =
  Mutex.protect anim_lock (fun () ->
      match Hashtbl.find_opt display_anims id with Some d -> d.da_box <- Some (w, h) | None -> ())

(* the animations' and transitions' state, saved: a function that puts it
   back (ARIADNE_STYLE_CHECK's second cascade, of all, which would else
   advance and end transitions the window's own styles never saw end) *)
let snapshot_anim () =
  Mutex.protect anim_lock (fun () ->
      let copy t = Hashtbl.copy t in
      let starts = copy anim_starts and phases = copy anim_phases and seen = copy trans_seen
      and running = copy trans_running and holds = copy css_holds and info = copy anim_info
      and scripts = copy script_anims and kf = copy doc_keyframes and n = !anim_state_n and serials = copy anim_serials
      and events = Queue.copy anim_events
      and anim = Hashtbl.fold (fun k v acc -> (k, Hashtbl.copy v) :: acc) animating [] in
      fun () ->
        Mutex.protect anim_lock (fun () ->
            let put t c = Hashtbl.reset t; Hashtbl.iter (Hashtbl.replace t) c in
            put anim_starts starts; put anim_phases phases; put trans_seen seen; put trans_running running;
            put css_holds holds; put anim_info info; put script_anims scripts; put doc_keyframes kf; put anim_serials serials;
            anim_state_n := n;
            Queue.clear anim_events; Queue.transfer (Queue.copy events) anim_events;
            Hashtbl.reset animating;
            List.iter (fun (k, v) -> Hashtbl.replace animating k v) anim))
let script_n = ref 0

(* an animation's place in its effect (Web Animations 1, 4.8-4.11): its
   transformed progress at local time [t] (ms), None when not in effect;
   and whether it is still before its end (time will change it) *)
let effect_progress a t =
  let ad = if a.sa_dur = 0. || a.sa_iters = 0. then 0. else a.sa_dur *. a.sa_iters in
  let end_t = Float.max 0. (a.sa_delay +. ad +. a.sa_end_delay) in
  let before_b = Float.max 0. (Float.min a.sa_delay end_t) and after_b = Float.max 0. (Float.min (a.sa_delay +. ad) end_t) in
  let phase = if t < before_b || (a.sa_rate < 0. && t = before_b) then `Before
    else if t > after_b || (a.sa_rate >= 0. && t = after_b) then `After else `Active in
  let fills_b = a.sa_fill = "backwards" || a.sa_fill = "both" and fills_f = a.sa_fill = "forwards" || a.sa_fill = "both" in
  let active = match phase with
    | `Before -> if fills_b then Some (Float.max 0. (t -. a.sa_delay)) else None
    | `Active -> Some (t -. a.sa_delay)
    | `After -> if fills_f then Some (Float.max 0. (Float.min (t -. a.sa_delay) ad)) else None in
  let live = phase <> `After in
  match active with
  | None -> (None, live)
  | Some at ->
    let overall = (if a.sa_dur = 0. then (if phase = `Before then 0. else a.sa_iters) else at /. a.sa_dur) +. a.sa_iter_start in
    let simple = if Float.is_integer overall || overall = infinity then (if overall = infinity then Float.rem a.sa_iter_start 1. else 0.)
      else Float.rem overall 1. in
    let simple = if simple = 0. && phase <> `Before && at = ad && a.sa_iters <> 0. && overall <> 0. then 1. else simple in
    let iter = if phase = `After && a.sa_iters = infinity then infinity
      else if simple = 1. then Float.floor overall -. 1. else Float.floor overall in
    let odd = iter <> infinity && Float.rem iter 2. = 1. in
    let directed = match a.sa_dir with
      | "reverse" -> 1. -. simple
      | "alternate" -> if odd then 1. -. simple else simple
      | "alternate-reverse" -> if odd then simple else 1. -. simple
      | _ -> simple in
    (Some (a.sa_easing directed), live)

(* when each running element's animations were last computed (the clock's
   time) *)
let sampled : (int, float) Hashtbl.t = Hashtbl.create 16
(* those of them whose animations all wait for their delay's end: nothing
   to compute again before it *)
let waiting : (int, unit) Hashtbl.t = Hashtbl.create 8

(* whether one of an element's animations or transitions began, or ended,
   after [since] and by [now]: its style is another, at once. The lock held *)
let turned id ~since ~now =
  let passed t = since < t && t <= now in
  let of_table t = Option.value (Hashtbl.find_opt t id) ~default:[] in
  List.exists (fun (name, i, start, paused) ->
      paused = None
      && List.exists (fun (nm, j, dur, delay, iters, _, _, _) ->
          nm = name && j = i && (passed (start +. delay) || passed (start +. delay +. dur *. iters))) (of_table anim_info))
    (of_table anim_starts)
  || List.exists (fun (_, _, _, start, dur, _) -> passed start || passed (start +. dur)) (of_table trans_running)
  (* (one the display runs: its iterations too, its events at their time) *)
  || (Hashtbl.mem display_run id
      && List.exists (fun (name, i, start, paused) ->
          paused = None
          && List.exists (fun (nm, j, dur, delay, iters, _, _, _) ->
              nm = name && j = i && dur > 0.
              && (let k t = Float.floor ((t -. start -. delay) /. dur) in
                  let a = k since and b = k now in a >= 0. && a <> b && b < iters)) (of_table anim_info))
        (of_table anim_starts))
  || List.exists (fun a -> match a.sa_hold, a.sa_start with
      | None, Some st ->
        let at t = let p, live = effect_progress a ((t *. 1000. -. st) *. a.sa_rate) in (p = None, live) in
        at since <> at now
      | _ -> false) (of_table script_anims)

(* of [n] and its ancestors (whose values it inherits, in whose boxes it
   is), those whose running animations were computed [age] seconds ago or
   more, before this run of the scripts ([run]: its start), or have turned
   since: to compute again before a script reads [n]'s style or box (Web
   Animations 1: an animated value is the timeline's current time's, which
   does not move while a script runs) *)
let stale_animations ~age ~run (doc : Dom.node) (n : Dom.node) =
  Mutex.protect anim_lock (fun () ->
      match Hashtbl.find_opt animating doc.id with
      | Some t when Hashtbl.length t > 0 ->
        let now = !clock () in
        let rec up acc (x : Dom.node) =
          let acc =
            if not (Hashtbl.mem t x.id) then acc
            else match Hashtbl.find_opt sampled x.id with
              | Some since when (now -. since < age || since >= run || Hashtbl.mem waiting x.id) && not (turned x.id ~since ~now) -> acc
              | _ -> Hashtbl.replace sampled x.id now; x :: acc in
          match Nodes.flat_parent x with Some p -> up acc p | None -> acc in
        up [] n
      | _ -> [])

let running_animations (doc : Dom.node) =
  Mutex.protect anim_lock (fun () ->
      match Hashtbl.find_opt animating doc.id with
      | Some t when Hashtbl.length t > 0 ->
        let now = !clock () in
        Hashtbl.fold (fun id n acc ->
            if (Hashtbl.mem waiting id || Hashtbl.mem display_run id)
            && (match Hashtbl.find_opt sampled id with Some since -> not (turned id ~since ~now) | None -> false) then acc
            else n :: acc) t []
      | _ -> [])

(* the next turn (clock time) of the elements the display runs: when the
   window restyles them again, their events fired *)
let next_turn (doc : Dom.node) =
  Mutex.protect anim_lock (fun () ->
      match Hashtbl.find_opt animating doc.id with
      | Some t when Hashtbl.length display_run > 0 ->
        let now = !clock () and best = ref infinity in
        let at x = if x > now && x < !best then best := x in
        Hashtbl.iter (fun id _ ->
            if Hashtbl.mem display_run id then begin
              let info = Option.value (Hashtbl.find_opt anim_info id) ~default:[] in
              List.iter (fun (name, i, start, paused) ->
                  if paused = None then
                    List.iter (fun (nm, j, dur, delay, iters, _, _, _) ->
                        if nm = name && j = i then begin
                          let s0 = start +. delay in
                          at s0; at (s0 +. dur *. iters);
                          if dur > 0. && now >= s0 then at (s0 +. dur *. (Float.floor ((now -. s0) /. dur) +. 1.))
                        end) info) (Option.value (Hashtbl.find_opt anim_starts id) ~default:[]);
              List.iter (fun (_, _, _, start, dur, _) -> at start; at (start +. dur))
                (Option.value (Hashtbl.find_opt trans_running id) ~default:[])
            end) t;
        if !best < infinity then Some !best else None
      | _ -> None)

let take_anim_events () =
  Mutex.protect anim_lock (fun () -> let l = List.of_seq (Queue.to_seq anim_events) in Queue.clear anim_events; l)

(* each transition's start told (transitionstart), by element and
   property: the start of the one it was told for *)
let trans_begun : (int * string, float) Hashtbl.t = Hashtbl.create 16

(* a ::before's or ::after's, from its box's id (Dom.generated_id) *)
let pseudo_of_key k = if k >= 0 then None else Some (if (- k) mod 4 = 0 then "before" else "after")

(* CSS Animations 2: animations of [id] dropped before their end
   (animation-name changed, the element gone or display: none):
   animationcancel each, at its active time; its phase forgotten (an
   animation of that name begins anew). anim_lock held *)
let cancel_animations (n : Dom.node) id l ~now =
  let info = Option.value (Hashtbl.find_opt anim_info id) ~default:[] in
  List.iter (fun (name, i, start, paused_at) ->
      let key = (id, name, i) in
      (match Hashtbl.find_opt anim_phases key with
       | Some ph when ph <> max_int ->
         let dur, delay, iters = match List.find_opt (fun (nm, j, _, _, _, _, _, _) -> nm = name && j = i) info with
           | Some (_, _, d, dl, it, _, _, _) -> (d, dl, it)
           | None -> (0., 0., 1.) in
         let t = (match paused_at with Some a -> a | None -> now) -. start -. delay in
         Queue.push (n, "animationcancel", name, Float.max 0. (Float.min t (dur *. iters)), pseudo_of_key id) anim_events
       | _ -> ());
      Hashtbl.remove anim_phases key; Hashtbl.remove anim_serials key) l

(* CSS Transitions 2: running transitions of [n] dropped before their end
   (replaced, no longer transitioned, the element gone or display: none):
   transitioncancel each, at its active time. anim_lock held *)
let cancel_transitions (n : Dom.node) l ~now =
  List.iter (fun (prop, _, _, start, dur, _) ->
      Queue.push (n, "transitioncancel", prop, Float.max 0. (Float.min (now -. start) dur), None) anim_events;
      Hashtbl.remove trans_begun (n.id, prop)) l

(* the sheets scripts changed through CSSOM: by their element, the text it
   had (a <style>'s; for a <link>, its href) and the sheet's text now; it
   holds while the element's own text is the same (the CSSOM: a new text,
   a new sheet). A disabled sheet's text: "" *)
let overrides : (int, string * string) Hashtbl.t = Hashtbl.create 8
(* a document's or a shadow root's adopted style sheets (constructed ones),
   their texts, in order, by its id *)
let adopted : (int, string list) Hashtbl.t = Hashtbl.create 4
let overrides_lock = Mutex.create ()
(* a sheet's top-level rules' texts, as a script's CSSOM has them (its
   element's override's text: they joined by newlines), by its element *)
let override_rules : (int, string array) Hashtbl.t = Hashtbl.create 8
let () = scripted_rules := (fun text ->
    Mutex.protect overrides_lock (fun () ->
        Hashtbl.fold (fun id (_, now) acc -> match acc with
            | Some _ -> acc
            | None -> if now == text then Hashtbl.find_opt override_rules id else None) overrides None))
let () = scripted_text := (fun text ->
    Mutex.protect overrides_lock (fun () ->
        Hashtbl.fold (fun _ (_, now) acc -> acc || now == text) overrides false
        || Hashtbl.fold (fun _ l acc -> acc || List.exists (fun t -> t == text) l) adopted false))
let shadow_adopted (r : Dom.node) = Mutex.protect overrides_lock (fun () -> Option.value (Hashtbl.find_opt adopted r.id) ~default:[])

(* a change's targets (keys "t:" a type, "i:" an id, "c:" a class, "a:"
   an attribute's name; "!" before one, a ::before's or ::after's rule's:
   its element made again), by kind, without their prefixes: an element
   looked up by its own names, no key made for it (a class changed on
   YouTube's app: its 2000-odd elements entered, eight strings made and
   looked up for each, a third of the walk's time). [ts_other]: a key of
   another form, the element's keys made as they were *)
type tsplit = {
  ts_table : (string, unit) Hashtbl.t;
  ts_keys : (string, unit) Hashtbl.t array;     (* types, ids, classes, attributes *)
  ts_remake : (string, unit) Hashtbl.t array;   (* the same, "!" *)
  ts_other : bool;
}
let tsplit_of (t : (string, unit) Hashtbl.t) =
  let mk () = Array.init 4 (fun _ -> Hashtbl.create 4) in
  let keys = mk () and remake = mk () and other = ref false in
  Hashtbl.iter (fun k () ->
      let r, k = if String.length k > 0 && k.[0] = '!' then (true, String.sub k 1 (String.length k - 1)) else (false, k) in
      let i = if String.length k < 2 || k.[1] <> ':' then -1 else match k.[0] with
          | 't' -> 0 | 'i' -> 1 | 'c' -> 2 | 'a' -> 3 | _ -> -1 in
      if i < 0 then other := true
      else Hashtbl.replace (if r then remake else keys).(i) (String.sub k 2 (String.length k - 2)) ()) t;
  { ts_table = t; ts_keys = keys; ts_remake = remake; ts_other = !other }
(* an element of one of [tb]'s keys (by its own names) *)
(* (a name lower case already, an HTML element's: itself, not a copy) *)
let lower_name s =
  let n = String.length s in
  let rec up i = i < n && (let c = String.unsafe_get s i in (c >= 'A' && c <= 'Z') || up (i + 1)) in
  if up 0 then String.lowercase_ascii s else s
let ts_hit (tb : (string, unit) Hashtbl.t array) (n : Dom.node) =
  (Hashtbl.length tb.(0) > 0 && Hashtbl.mem tb.(0) (lower_name (Dom.name n)))
  || (Hashtbl.length tb.(1) > 0 && (match Dom.attr n "id" with Some i -> Hashtbl.mem tb.(1) i | None -> false))
  || (Hashtbl.length tb.(2) > 0 && List.exists (Hashtbl.mem tb.(2)) (Dom.classes n))
  (* (an attribute's name: a rule's subject [viewbox]) *)
  || (Hashtbl.length tb.(3) > 0 && List.exists (fun (a : Dom.attr) -> Hashtbl.mem tb.(3) (String.lowercase_ascii a.name)) (Dom.attrs n))

(* a part of a cascade's walk, for a worker domain: sibling subtrees and
   the walk's state where they are *)
type part = {
  mutable g_nodes : Dom.node list;   (* the last first *)
  mutable g_size : int;              (* their elements *)
  g_stack : t list;                  (* the parents' styles *)
  g_filter : filter;                 (* the ancestors', a copy *)
  g_marks : (int * bool) list;
  g_depth : int;
  g_hard : int;
  g_active : (bool * tsplit list) list;   (* each: its own targets?, all those of it and above *)
}

(* a tree of fewer elements: walked by its caller alone (ARIADNE_PAR_MIN) *)
let par_min = ref (Option.value (Option.bind (Sys.getenv_opt "ARIADNE_PAR_MIN") int_of_string_opt) ~default:1500)
(* the parts of the last cascade (0: walked whole) *)
let last_parts = ref 0
(* whether the last restyle skipped the clean subtrees, or why not *)
let last_skip = ref ""

(* the last cascade's phases and their times (ms), in reverse (prof_clock) *)
let phases : (string * float) list ref = ref []

(* what a sheet's rules ask of the restyles besides their matching (where
   they have :hover, their :has()s), worked out once per sheet, kept while
   it is in use. The lists of sheets they are asked for change a sheet at
   a time, and a page's documents take turns: kept for the last list
   alone, all the rules of every sheet were walked again at each such
   turn (Gmail's frames: 42 restyles a session, 65-117 ms each on the Pi
   400, the most of their :has() time) *)
type facts = {
  f_rules : rule list;          (* the sheet's (the same list: still its facts) *)
  f_hover : int;                (* Selector.hover_where, all its rules' or'ed *)
  f_hover_has : (Selector.simple list * string list * bool) list; (* Selector.hover_has, each once *)
  f_has_uses : Selector.has_use list; (* Selector.has_uses *)
  f_uses_has : bool;            (* Selector.uses_has, one rule's at least *)
}
let facts_lock = Mutex.create ()
(* (by the sheet's first rule, weakly: a sheet's facts live as long as the
   sheet. Kept by its number, they held every rule of every sheet of the
   last thousand, each page's sheets numbered anew: half of Ariadne's
   live data after 25 minutes of sites in one tab, 245 MB, mynos-mmew) *)
module Facts_tbl = Ephemeron.K1.Make (struct
    type t = rule
    let equal = ( == )
    let hash (r : rule) = Hashtbl.hash r.sheet
  end)
let facts_tbl : facts Facts_tbl.t = Facts_tbl.create 64
let facts_added = ref 0
let no_facts = { f_rules = []; f_hover = 0; f_hover_has = []; f_has_uses = []; f_uses_has = false }
let sheet_facts (s : sheet) =
  match s.rules with
  | [] -> no_facts
  | r :: _ ->
    match Mutex.protect facts_lock (fun () -> Facts_tbl.find_opt facts_tbl r) with
    | Some f when f.f_rules == s.rules -> f
    | _ ->
      let seen = Hashtbl.create 8 in
      let f = {
        f_rules = s.rules;
        f_hover = List.fold_left (fun acc (r : rule) -> acc lor Selector.hover_where r.sel) 0 s.rules;
        f_hover_has = List.concat_map (fun (r : rule) ->
            List.filter (fun x -> if Hashtbl.mem seen x then false else (Hashtbl.replace seen x (); true))
              (Selector.hover_has r.sel)) s.rules;
        (* (a ::before's or ::after's rule: its :has()s' subjects as
           "!" keys, made again; one on its subject, 16: its anchor made
           again, as an attribute's (indexes' features). Its pseudo-
           element was kept as it was, its anchor's style the same) *)
        f_has_uses = List.concat_map (fun (r : rule) ->
            let us = Selector.has_uses r.sel in
            match r.pseudo with
            | Some ("before" | "after") ->
              List.map (fun (u : Selector.has_use) ->
                  { u with h_where = (if u.h_where land 1 <> 0 then u.h_where lor 16 else u.h_where);
                           h_targets = Option.map (fun t ->
                               let b = Hashtbl.create 4 in Hashtbl.iter (fun k () -> Hashtbl.replace b ("!" ^ k) ()) t; b) u.h_targets }) us
            | _ -> us) s.rules;
        f_uses_has = List.exists (fun (r : rule) -> Selector.uses_has r.sel) s.rules } in
      Mutex.protect facts_lock (fun () ->
          (* (the dead sheets' entries taken out now and then) *)
          incr facts_added;
          if !facts_added mod 256 = 0 then Facts_tbl.clean facts_tbl;
          Facts_tbl.replace facts_tbl r f);
      f

(* a value of a list of sheets, from their facts: kept for the last four
   lists (a page's documents, its frames) *)
let same_sheets a b = List.compare_lengths a b = 0 && List.for_all2 ( == ) a b
let by_sheets (memo : (sheet list * 'a) list ref) sheets (make : facts list -> 'a) =
  match Mutex.protect facts_lock (fun () -> List.find_opt (fun (s, _) -> same_sheets s sheets) !memo) with
  | Some (_, v) -> v
  | None ->
    let v = make (List.map sheet_facts sheets) in
    Mutex.protect facts_lock (fun () ->
        memo := (sheets, v) :: List.filteri (fun i (s, _) -> i < 3 && not (same_sheets s sheets)) !memo);
    v

(* where these sheets' rules have :hover: asked as the hovered element changes *)
let hover_memo : (sheet list * int) list ref = ref []
let sheets_hover sheets =
  by_sheets hover_memo sheets (List.fold_left (fun acc f -> acc lor f.f_hover) 0)

(* these sheets' compounds with a :has() that has :hover in it
   (Selector.hover_has), the same ones once *)
let hover_has_memo : (sheet list * (Selector.simple list * string list * bool) list) list ref = ref []
let sheets_hover_has sheets =
  by_sheets hover_has_memo sheets (fun fs ->
      let seen = Hashtbl.create 16 in
      List.concat_map (fun f ->
          List.filter (fun x -> if Hashtbl.mem seen x then false else (Hashtbl.replace seen x (); true)) f.f_hover_has) fs)

(* the pointer moved from [old] to [now] (the elements under it; [set]
   makes [now] the hovered one): the elements to tell as attributes
   changed, (x, ":hover") for those whose :hover flipped (the two chains'
   elements not in both, in the flat tree), (x, ":has-hover") for those
   whose :has() with :hover matches otherwise (sheets_hover_has: of its
   compound's key, among the chains' elements, and their earlier siblings
   where + or ~ may reach; matched before and after); none where no rule
   has :hover *)
let hover_changes sheets ~(old : Dom.node option) ~(now : Dom.node option) set =
  let where = sheets_hover sheets in
  let hh = if where = 0 then [] else sheets_hover_has sheets in
  let chain (x : Dom.node) =
    let rec up acc (x : Dom.node) =
      let acc = match x.kind with Dom.Element _ -> x :: acc | _ -> acc in
      match x.parent, x.host with
      | Some p, _ -> up acc p
      | None, Some h when (match h.shadow with Some s -> s == x | None -> false) -> up acc h
      | _ -> List.rev acc in
    up [] x in
  let ca = Option.fold ~none:[] ~some:chain old and cb = Option.fold ~none:[] ~some:chain now in
  let before = if hh = [] then [] else begin
      let seen = Hashtbl.create 64 and cands = ref [] in
      let add (x : Dom.node) = if not (Hashtbl.mem seen x.id) then (Hashtbl.replace seen x.id (); cands := x :: !cands) in
      List.iter add ca; List.iter add cb;
      if List.exists (fun (_, _, s) -> s) hh then
        List.iter (fun (x : Dom.node) ->
            let rec back (s : Dom.node option) = match s with
              | Some s -> (match s.kind with Dom.Element _ -> add s | _ -> ()); back s.prev
              | None -> () in
            back x.prev) !cands;
      let has_key (x : Dom.node) ks =
        ks = [] || List.exists (fun k ->
            let v = String.sub k 2 (String.length k - 2) in
            match k.[0] with
            | 'c' -> List.mem v (Dom.classes x)
            | 'i' -> Dom.attr x "id" = Some v
            | 'a' -> List.exists (fun (a : Dom.attr) -> String.lowercase_ascii a.name = v) (Dom.attrs x)
            | _ -> String.lowercase_ascii (Dom.name x) = v) ks in
      List.concat_map (fun (x : Dom.node) ->
          List.filter_map (fun (comp, k, _) ->
              if has_key x k then Some (x, comp, Selector.compound_matches x comp) else None) hh) !cands
    end in
  set ();
  let has_flips = List.sort_uniq (fun (a : Dom.node) (b : Dom.node) -> compare a.id b.id)
      (List.filter_map (fun ((x : Dom.node), comp, was) ->
           if Selector.compound_matches x comp <> was then Some x else None) before) in
  let flips = if where = 0 then []
    else List.filter (fun x -> not (List.memq x cb)) ca @ List.filter (fun x -> not (List.memq x ca)) cb in
  List.map (fun x -> (x, ":hover")) flips @ List.map (fun x -> (x, ":has-hover")) has_flips

(* the matched-properties caches, by document: kept from cascade to
   cascade while the viewport's size and the sheets are the same (the
   root's font size in each entry); a lock, the walk's parts being
   computed in worker domains *)
type mpc_entry = { e_parent : t; e_decls : decl list; e_style : t; e_root_fs : float }
type mpc_state = { mutable m_size : int * int; mutable m_sheets : sheet list; m_tbl : (int, mpc_entry list) Hashtbl.t;
                   mutable m_n : int }
let mpc_states : (int, mpc_state) Hashtbl.t = Hashtbl.create 4
let mpc_lock = Mutex.create ()
let mpc_hits = Atomic.make 0 and mpc_misses = Atomic.make 0
(* (at most so many entries, then all dropped; a bucket's at most 8, the
   oldest dropped) *)
let mpc_max = 4096
(* (two parents' custom properties, maps made apart: custom_equal's
   pairs, not compared whole again; Gmail's Material components declare
   dozens each, compared at most of the cache's hits) *)
let mpc_equal (a : t) (b : t) =
  a == b
  || (equal_but_custom a b
      && (a.custom == b.custom
          || (a.custom_from == b.custom_from && (try a.custom_own = b.custom_own with Invalid_argument _ -> false))
          || custom_equal a.custom b.custom))

(* the sheets' :has()s (Selector.has_uses) *)
(* and the tables a restyle looks them up in, made once for these sheets
   (made at each restyle, Gmail's 434 :has()s cost 0.6-0.9 ms on the Pi
   400 of each restyle, most restyling a few elements) *)
type has_index = {
  hu : Selector.has_use array;
  (* their arguments' keys as three tables: types, ids, classes (an
     element looked up in them without a string made) *)
  hu_args : (string, unit) Hashtbl.t * (string, unit) Hashtbl.t * (string, unit) Hashtbl.t;
  hu_n_args : int;
  (* the uses by their anchor's keys, and those on any element *)
  hu_by_anchor : (string, int) Hashtbl.t;
  hu_any_anchor : int list;
  (* the uses by the keys their arguments read, and those that may read
     anything *)
  hu_by_read : (string, int) Hashtbl.t;
  hu_read_any : bool array;
}
let has_index_memo : (sheet list * has_index) list ref = ref []
let sheets_has_index sheets =
  by_sheets has_index_memo sheets (fun fs ->
      let uses = List.sort_uniq compare (List.concat_map (fun f -> f.f_has_uses) fs) in
      let uses_a = Array.of_list uses in
      let tables ks =
        let t = Hashtbl.create 8 and i = Hashtbl.create 8 and c = Hashtbl.create 8 in
        List.iter (fun k ->
            let v = String.sub k 2 (String.length k - 2) in
            match k.[0] with 't' -> Hashtbl.replace t v () | 'i' -> Hashtbl.replace i v () | _ -> Hashtbl.replace c v ()) ks;
        (t, i, c) in
      let all_args = List.sort_uniq compare (List.concat_map (fun (u : Selector.has_use) -> Option.value u.h_arg ~default:[]) uses) in
      let by_anchor : (string, int) Hashtbl.t = Hashtbl.create 64 and any_anchor = ref [] in
      Array.iteri (fun i (u : Selector.has_use) -> match u.h_anchor with
          | None -> any_anchor := i :: !any_anchor
          | Some a -> List.iter (fun k -> Hashtbl.add by_anchor k i) (List.sort_uniq compare a)) uses_a;
      let by_read : (string, int) Hashtbl.t = Hashtbl.create 64 in
      Array.iteri (fun i (u : Selector.has_use) -> match u.h_reads with
          | Some r -> List.iter (fun k -> Hashtbl.add by_read k i) r
          | None -> ()) uses_a;
      { hu = uses_a; hu_args = tables all_args; hu_n_args = List.length all_args;
        hu_by_anchor = by_anchor; hu_any_anchor = List.rev !any_anchor;
        hu_by_read = by_read; hu_read_any = Array.map (fun (u : Selector.has_use) -> u.h_reads = None) uses_a })
let sheets_has_uses sheets = Array.to_list (sheets_has_index sheets).hu

(* whether these sheets have a rule with :has(): asked at each restyle *)
let has_memo : (sheet list * bool) list ref = ref []
let sheets_use_has sheets =
  by_sheets has_memo sheets (List.exists (fun f -> f.f_uses_has))

(* [animated]: of [prev]'s roots, the elements restyled only because their
   animations or transitions run: their values change, nothing a selector
   matches (the tree, attributes, states), so no :has() of their ancestors
   either *)
(* The sheets' changes as the elements they may restyle (mynos-3a9g.89):
   the keys (CSS's own targeted keys: "c:" a class, "i:" an id, "t:" a
   type) of the subjects of the rules one sheet list has and the other has
   not, their order apart; None when a change may restyle elements
   otherwise (a rule whose subject has no key, a pseudo-element's, another
   @font-face or @import, @keyframes an element of [styles] runs, sheets
   added or removed). A script's
   insertRule: its sheet's text sent and parsed again, a sheet each time,
   the cascade then of the whole (bsky.app's styles: 460 ms each) *)
let targets_why = ref ""
let sheet_targets ?(styles : styles option) (was : sheet list) (now : sheet list) =
  let keys = Hashtbl.create 16 in
  let why w = if !targets_why = "" then targets_why := w in
  targets_why := "";
  let describe (r : rule) =
    let c = r.sel.Selector.comps in
    let one = function
      | Selector.Universal -> "*" | Selector.Type t -> t | Selector.Id i -> "#" ^ i | Selector.Class k -> "." ^ k
      | Selector.Attr (a, _, _, _) -> "[" ^ a ^ "]" | Selector.Pseudo_element e -> "::" ^ e | Selector.Host _ -> ":host"
      | Selector.Root -> ":root" | Selector.Not _ -> ":not()" | Selector.Is _ -> ":is()" | Selector.Where _ -> ":where()"
      | Selector.Has _ -> ":has()" | _ -> ":?" in
    (if Array.length c = 0 then "(none)" else String.concat "" (List.map one c.(Array.length c - 1)))
    ^ (match r.pseudo with Some p -> "::" ^ p | None -> "") in
  (* (a ::before's or ::after's rule: its originating element's key, "!"
     before it: that element's style and its pseudo-elements' made again,
     not rechecked, which compares its own alone. YouTube's search: a sheet
     with .iv-drawer-close-button::after restyled the whole page, 0.36-0.43 s
     on an A72, mynos-x90v) *)
  let subject_key (r : rule) =
    let c = r.sel.Selector.comps in
    if Array.length c = 0 then None
    else begin
      let comp = c.(Array.length c - 1) in
      let pseudo = r.pseudo <> None || List.exists (function Selector.Pseudo_element _ -> true | _ -> false) comp in
      if List.exists (function Selector.Host _ -> true | _ -> false) comp
         || (pseudo && not (r.pseudo = Some "before" || r.pseudo = Some "after")) then None
      else
        (* (an id, else a class, else a type: the fewest elements) *)
        let find f = List.find_map f comp in
        let k = match find (function Selector.Id i -> Some ("i:" ^ i) | _ -> None) with
          | Some k -> Some k
          | None ->
            match find (function Selector.Class k -> Some ("c:" ^ k) | _ -> None) with
            | Some k -> Some k
            | None -> find (function Selector.Type t -> Some ("t:" ^ t) | _ -> None) in
        if pseudo then Option.map (fun k -> "!" ^ k) k else k
    end in
  let rkey (r : rule) = (r.sel, r.decls, r.media, r.origin, r.pseudo) in
  (* @keyframes changed (a script inserted one; bsky.app's, with their
     rules): none of their names an element's animation-name; the walk
     then made (a key no element has) for the cascade to take them *)
  let used = lazy (
    let t = Hashtbl.create 16 in
    Option.iter (fun (ps : styles) ->
        ST.iter (fun _ (st : t) -> List.iter (fun n -> Hashtbl.replace t n ()) st.a_names) ps.table;
        SP.iter (fun _ ((st : t), _) -> List.iter (fun n -> Hashtbl.replace t n ()) st.a_names) ps.pseudos) styles;
    t) in
  let keyframes_unused ka kb =
    styles <> None
    && (let last l = let t = Hashtbl.create 8 in List.iter (fun (n, k) -> Hashtbl.replace t n k) l; t in
        let ta = last ka and tb = last kb in
        let changed n = Hashtbl.find_opt ta n <> Hashtbl.find_opt tb n in
        let names = List.sort_uniq compare (List.map fst ka @ List.map fst kb) in
        let ch = List.filter changed names in
        Hashtbl.replace keys "k:" ();
        List.for_all (fun n -> not (Hashtbl.mem (Lazy.force used) n)) ch) in
  (* two sheets parsed rule by rule: their parts compared in order, by
     identity (a rule's text parsed once), a few inserted or deleted found
     by looking a little ahead; the parts one has and the other not, their
     rules' subjects. Their rules all hashed and compared took 60 ms with
     bsky.app's 20 000 *)
  let rec by_parts (a : sheet) (b : sheet) =
    let pa = Array.of_list a.parts and pb = Array.of_list b.parts in
    let na = Array.length pa and nb = Array.length pb in
    let changed = ref [] and n = ref 0 and ok = ref true in
    let ch p = changed := p :: !changed; incr n in
    let i = ref 0 and j = ref 0 in
    while !ok && (!i < na || !j < nb) do
      if !i >= na then (ch pb.(!j); incr j)
      else if !j >= nb then (ch pa.(!i); incr i)
      else if pa.(!i) == pb.(!j) then (incr i; incr j)
      else begin
        let rec look k =
          if k > 64 then None
          else if !j + k < nb && pa.(!i) == pb.(!j + k) then Some (`Inserted k)
          else if !i + k < na && pa.(!i + k) == pb.(!j) then Some (`Deleted k)
          else look (k + 1) in
        match look 1 with
        | Some (`Inserted k) -> for x = !j to !j + k - 1 do ch pb.(x) done; j := !j + k
        | Some (`Deleted k) -> for x = !i to !i + k - 1 do ch pa.(x) done; i := !i + k
        | None -> ch pa.(!i); ch pb.(!j); incr i; incr j
      end;
      if !n > 4000 then (ok := false; why "too many rules changed")
    done;
    !ok && List.for_all whole !changed
  (* a sheet (or a part of one) there in one list alone: its rules' subjects *)
  and whole (p : sheet) =
    if p.imports <> [] || p.faces <> [] then (why "@import or @font-face"; false)
    else if p.keyframes <> [] && not (keyframes_unused [] p.keyframes) then (why "@keyframes an element runs"; false)
    else List.for_all (fun r -> match subject_key r with
        | Some k -> Hashtbl.replace keys k (); true
        | None -> why ("a rule for " ^ describe r); false) p.rules in
  let diff (a : sheet) (b : sheet) =
    if a == b then true
    else if a.parts <> [] && b.parts <> [] then by_parts a b
    else if not (a.imports = b.imports && a.faces = b.faces) then
      (why (if a.imports <> b.imports then "@import" else "@font-face"); false)
    else if a.keyframes <> b.keyframes && not (keyframes_unused a.keyframes b.keyframes) then
      (why "@keyframes an element runs"; false)
    else begin
      let counts = Hashtbl.create (List.length a.rules) in
      List.iter (fun r -> let k = rkey r in
                  Hashtbl.replace counts k (r, 1 + (match Hashtbl.find_opt counts k with Some (_, n) -> n | None -> 0))) a.rules;
      let ok = ref true in
      let add r = match subject_key r with
        | Some k -> Hashtbl.replace keys k ()
        | None -> ok := false; why ("a rule for " ^ describe r) in
      List.iter (fun r -> let k = rkey r in
                  match Hashtbl.find_opt counts k with
                  | Some (_, 1) -> Hashtbl.remove counts k
                  | Some (r0, n) -> Hashtbl.replace counts k (r0, n - 1)
                  | None -> add r) b.rules;
      Hashtbl.iter (fun _ (r, _) -> add r) counts;
      !ok
    end in
  (* the two lists in order, by identity: a sheet one has and the other
     not (a <link>'s arrived, a <style> a script added or took out: the
     whole page restyled at each, Repubblica's eight a minute, 0.6 s
     each), its rules' subjects; two that differ where each list has one
     the other has not, compared (a sheet's text changed) *)
  let rec align was now =
    match was, now with
    | [], [] -> true
    | [], b :: rest -> whole_sheet b && align [] rest
    | a :: rest, [] -> whole_sheet a && align rest []
    | a :: ra, b :: rb when a == b -> align ra rb
    | a :: ra, b :: rb ->
      let a_later = List.memq a rb and b_later = List.memq b ra in
      if a_later && not b_later then whole_sheet b && align was rb
      else if b_later && not a_later then whole_sheet a && align ra now
      else if not a_later && not b_later then diff a b && align ra rb
      else (why "sheets reordered"; false)
  and whole_sheet (p : sheet) =
    if List.compare_length_with p.rules 4000 > 0 then (why "too many rules changed"; false) else whole p in
  try if align was now then Some keys else None
  with Invalid_argument m -> why m; None

let last_recheck_diffs : string list ref = ref []
(* a closed details' content: all but its first summary child, in its
   ::details-content slot, which is not rendered (the HTML Standard's
   rendering of details; whatever display a sheet gives them) *)
let in_closed_details (n : Dom.node) =
  match n.parent with
  | Some d when Dom.is_html d "details" && Dom.attr d "open" = None ->
    not (Dom.is_html n "summary"
         && (match List.find_opt (fun c -> Dom.is_html c "summary") (Dom.children d) with Some s -> s == n | None -> false))
  | _ -> false

(* how many restyles so far, of any document (Scripts' run epoch) *)
let restyles = Atomic.make 0
let compute ?prev ?animated ?own ?targets ?(tracked = false) ~width ~height sheets (doc : Dom.node) =
  Atomic.incr restyles;
  last_recheck_diffs := [];
  let ph_t = ref (!prof_clock ()) in
  phases := [];
  let ph n = let t = !prof_clock () in phases := (n, (t -. !ph_t) *. 1000.) :: !phases; ph_t := t in
  prepare ();
  (let faces = List.concat_map (fun (s : sheet) -> s.faces) sheets in
   Mutex.protect faces_lock (fun () ->
       let before = Option.value (Hashtbl.find_opt faces_by_scope doc.id) ~default:[] in
       if faces <> before then incr faces_gen;
       if faces = [] then Hashtbl.remove faces_by_scope doc.id else Hashtbl.replace faces_by_scope doc.id faces));
  ph "faces";
  let quirks = match doc.kind with Document { quirks = Dom.Quirks; _ } -> true | _ -> false in
  let sheets = Lazy.force ua_sheet :: (if quirks then [ Lazy.force ua_quirks ] else [])
               @ (if Hashtbl.mem Dom.scripted doc.id then [ Lazy.force ua_scripting ] else []) @ sheets in
  let p_t0 = !prof_clock () in
  (* (the tree's changes so far: read first, a change meanwhile is one
     after these styles) *)
  let stamp = Atomic.get Dom.mutations in
  let ix, pix, feats = indexes ~width ~height sheets in
  ph "indexes";
  let p_index = !prof_clock () -. p_t0 in
  let p_scope_n = ref 0 and p_scope_t = ref 0. and p_extras_n = ref 0 and p_extras_t = ref 0. in
  p_tests := 0;
  let p_match = ref 0. and p_cascade = ref 0. and p_decls = ref 0 in
  let p_recheck_w = ref 0. and p_w0 = Gc.minor_words () in
  let p_recheck_n = ref 0 and p_recheck_t = ref 0. and p_pseudo_t = ref 0. in
  let has_pseudo = pix.any <> [] || Hashtbl.length pix.by_id > 0 || Hashtbl.length pix.by_class > 0
                   || Hashtbl.length pix.by_tag > 0 || Hashtbl.length pix.by_attr > 0 in
  let table = ST.create 4096 and pseudos = SP.create 256 in
  (* a restyle of parts: not with :has() (the whole then) *)
  (* with :has(): a change's ancestors (and their earlier siblings) may
     match otherwise: theirs computed again too, their subtrees kept if
     their style is the same *)
  let has = prev <> None && sheets_use_has sheets in
  ph "has";
  let recheck : (int, Dom.node) Hashtbl.t = Hashtbl.create 64 in
  (* (elements whose own key a ::before's or ::after's rule reads changed:
     made again, their pseudo-elements with them; below, as below an own
     root, those of the same style keep their subtrees') *)
  let remake_own : (int, unit) Hashtbl.t = Hashtbl.create 4 in
  (* (rechecked for their own keys (an attribute's change, a :has()'s
     anchor): below one found changed, as below a changed target, those of
     the same style keep their subtrees', the rules reading those keys
     below having their subjects targeted. Not those of the tree's changes
     (a child in or out: li:first-child a has no targets below) nor the
     visited links': their subtrees all made. A test page's .k5:has(.on)
     {border-top}: its anchor high up, 988 elements made at each toggle) *)
  let own_check : (int, unit) Hashtbl.t = Hashtbl.create 16 and hard_check : (int, unit) Hashtbl.t = Hashtbl.create 16 in
  (* subtrees where elements of some keys (class, id, type) are rechecked *)
  let targeted : (int, (string, unit) Hashtbl.t list) Hashtbl.t = Hashtbl.create 16 in
  (* (each table split once, at the first element it targets: the walk's
     domains share them) *)
  let splits = ref [] and splits_lock = Mutex.create () in
  let tsplit_for t = Mutex.protect splits_lock (fun () ->
      match List.find_opt (fun ts -> ts.ts_table == t) !splits with
      | Some ts -> ts
      | None -> let ts = tsplit_of t in splits := ts :: !splits; ts) in
  let targeted_nodes : (int, Dom.node) Hashtbl.t = Hashtbl.create 16 in
  (match prev with
   | Some (_, _, (checks : (int, Dom.node) Hashtbl.t), _) -> Hashtbl.iter (fun id n -> Hashtbl.replace recheck id n; Hashtbl.replace hard_check id ()) checks
   | None -> ());
  (* the history changed since (a page visited the first time): the links
     rechecked, a visited one's colours *)
  let vgen = !Nodes.visited_gen () in
  (match prev with
   | Some ((ps : styles), _, _, _) when ps.vgen <> vgen ->
     let rec links (n : Dom.node) =
       if Selector.is_link n then (Hashtbl.replace recheck n.id n; Hashtbl.replace hard_check n.id ());
       List.iter links (Dom.children n) in
     links doc
   | _ -> ());
  (* sheets' changes (sheet_targets): their rules' subjects, in the whole
     document, rechecked *)
  (match prev, targets with
   | Some _, Some t when Hashtbl.length t > 0 ->
     List.iter (fun (e : Dom.node) -> match e.kind with
         | Dom.Element _ ->
           Hashtbl.replace targeted e.id (t :: Option.value (Hashtbl.find_opt targeted e.id) ~default:[]);
           Hashtbl.replace targeted_nodes e.id e
         | _ -> ()) (Dom.children doc)
   | _ -> ());
  (* attributes changed: as the rules read them (the invalidation sets):
     the element's own style, its subtree, its later siblings', or none *)
  let attr_changes = match prev with Some (_, _, _, ch) -> ch | None -> Hashtbl.create 1 in
  (* [x]'s subtree, where the elements of [targets]' keys are rechecked
     (None: all of it restyled) *)
  (* of [prev]'s roots, those there for their own declarations alone (a
     style attribute's, an animation's): below them, an element whose style
     comes out the same keeps its subtree's; not for the document's element
     (rem). A root this restyle adds for more (a rule that reads the style
     attribute in a subtree, say) is no longer one of them (own_out) *)
  let own_t : (int, Dom.node) Hashtbl.t = Hashtbl.create 16 in
  (match prev with
   | Some _ ->
     let add = Hashtbl.iter (fun id (n : Dom.node) ->
         match n.parent with Some { kind = Document _; _ } -> () | _ -> Hashtbl.replace own_t id n) in
     Option.iter add own; Option.iter add animated
   | _ -> ());
  let own_out (x : Dom.node) = if Hashtbl.length own_t > 0 then Hashtbl.remove own_t x.id in
  let target_in (roots : (int, Dom.node) Hashtbl.t) targets (x : Dom.node) =
    match targets with
    | None -> own_out x; Hashtbl.replace roots x.id x
    | Some t ->
      let cur = Option.value (Hashtbl.find_opt targeted x.id) ~default:[] in
      if not (List.memq t cur) then Hashtbl.replace targeted x.id (t :: cur);
      Hashtbl.replace targeted_nodes x.id x in
  (* the elements whose attributes changed, with the keys that changed
     (a class, an id, "a:" an attribute's name): what a :has() may read *)
  let has_src : (int, Dom.node * string list) Hashtbl.t = Hashtbl.create 8 in
  let prev = match prev with
    | Some (ps, (roots : (int, Dom.node) Hashtbl.t), checks, (changes : (int, Dom.node * (string * string option) list) Hashtbl.t)) ->
      let roots = Hashtbl.copy roots in
      Hashtbl.iter (fun _ ((e : Dom.node), l) ->
          List.iter (fun (name, old) ->
              let now = Dom.attr e name in
              (* (a presentational hint's: its subtree) *)
              if List.mem name hint_attributes && now <> old then (own_out e; Hashtbl.replace roots e.id e);
              (* (:hover in a :has(): the topmost flipped element of
                 its chain restyled with its subtree, as all :hover's were:
                 what such a :has() sets apart may be beside the chain) *)
              if name = ":hover" && Hashtbl.mem feats "a::hover-has"
                 && not (match (match e.parent with Some p -> Some p | None -> e.host) with
                     | Some p -> (match Hashtbl.find_opt changes p.id with
                         | Some (_, l) -> List.mem_assoc ":hover" l | None -> false)
                     | None -> false)
              then (own_out e; Hashtbl.replace roots e.id e);
              let tokens v = List.filter (fun x -> x <> "") (String.split_on_char ' ' (Option.value v ~default:"")) in
              let keys = match name with
                | "class" ->
                  let a = tokens old and b = tokens now in
                  List.map (fun c -> "c:" ^ c) (List.filter (fun c -> not (List.mem c b)) a @ List.filter (fun c -> not (List.mem c a)) b)
                | "id" -> List.filter_map (Option.map (fun i -> "i:" ^ i)) [ old; now ]
                (* (:hover flipped: the rules whose :hover's compound
                   needs none of the keys, or one of the element's) *)
                (* (and its :has() with :hover matching otherwise: the
                   rules with such a :has() in its compound) *)
                | ":hover" | ":has-hover" ->
                  let base = "a:" ^ name ^ "@" in
                  let tn = match e.kind with
                    | Dom.Element { name; _ } -> [ base ^ "t:" ^ String.lowercase_ascii name ] | _ -> [] in
                  base :: tn
                  @ (match Dom.attr e "id" with Some v -> [ base ^ "i:" ^ v ] | None -> [])
                  @ List.map (fun c -> base ^ "c:" ^ c) (Dom.classes e)
                  @ List.map (fun (a : Dom.attr) -> base ^ "a:" ^ String.lowercase_ascii a.name) (Dom.attrs e)
                | n -> [ "a:" ^ n ] in
              (* (and the focus, for a :has() that reads it: the anchors
                 of those that do rechecked below, as for an attribute's
                 change. Its element was a root: a focus moved told
                 :focus-within to each of its ancestors, the document
                 restyled whole, ~2,200 elements a time on Gmail) *)
              if has && name <> "" && (name.[0] <> ':' || ((name = ":focus" || name = ":focus-within") && Hashtbl.mem feats "a::focus-has")) then begin
                let cur = match Hashtbl.find_opt has_src e.id with Some (_, l) -> l | None -> [] in
                Hashtbl.replace has_src e.id (e, keys @ cur)
              end;
              List.iter (fun k ->
                  match Hashtbl.find_opt feats k with
                  | None -> ()
                  | Some f ->
                    if f.where land 1 <> 0 then (Hashtbl.replace recheck e.id e; Hashtbl.replace own_check e.id ());
                    if f.where land 16 <> 0 then (Hashtbl.replace recheck e.id e; Hashtbl.replace remake_own e.id ());
                    (* its subtree, later siblings': those the rules' subjects
                       may be (all, if a subject may be any element) *)
                    let target = target_in roots f.targets in
                    if f.where land 2 <> 0 then target e;
                    if f.where land 4 <> 0 then begin
                      (* (the later siblings the rules reach, any or the
                         k-th next elements (Selector.sibling_where); with
                         their subtrees, or alone: then those the rules'
                         subjects may be rechecked, without a walk below,
                         made again if a ::before's rule may be theirs) *)
                      let any = f.where land 64 <> 0 and sub = f.where land 32 <> 0 in
                      let far = if any then max_int
                        else (let d = ref 0 in for k = 1 to 8 do if f.where land (1 lsl (7 + k)) <> 0 then d := k done; !d) in
                      let ts = lazy (Option.map tsplit_for f.targets) in
                      let self (x : Dom.node) = match Lazy.force ts with
                        | None -> Hashtbl.replace recheck x.id x; Hashtbl.replace remake_own x.id ()
                        | Some ts ->
                          if ts.ts_other then (target x; Hashtbl.replace recheck x.id x)
                          else begin
                            if ts_hit ts.ts_keys x then Hashtbl.replace recheck x.id x;
                            if ts_hit ts.ts_remake x then (Hashtbl.replace recheck x.id x; Hashtbl.replace remake_own x.id ())
                          end in
                      let rec after (x : Dom.node option) d = match x with
                        | Some x when d < far ->
                          (match x.kind with
                           | Dom.Element _ ->
                             let d = d + 1 in
                             if any || f.where land (1 lsl (7 + d)) <> 0 then
                               (if sub then (target x; Hashtbl.replace recheck x.id x) else self x);
                             after x.next d
                           | _ -> after x.next d)
                        | _ -> () in
                      after e.next 0
                    end) keys) l) changes;
      Some (ps, roots, checks)
    | None -> None in
  ph "attrs";
  has_counts := (0, 0, 0, 0);
  (match prev with
   | Some (_, (roots : (int, Dom.node) Hashtbl.t), _) when has ->
     (* (only the :has()s a change may flip: those whose argument's subject
        may be in its subtree, by its keys now or, a class or id changed,
        before; and of its ancestors and their earlier siblings, only those
        such a :has()'s anchor may be (YouTube's 50 :has() rules had 20 of
        them rechecked at each change, a quarter of its forced restyles).
        A :has() whose argument or anchor may be anything: all, as before *)
     let hx = sheets_has_index sheets in
     let uses_a = hx.hu in
     let n_uses = Array.length uses_a in
     let lower n = if String.exists (fun ch -> ch >= 'A' && ch <= 'Z') n then String.lowercase_ascii n else n in
     (* the keys of [x] in these tables, each given to [f] *)
     let named (t, i, c) (x : Dom.node) f = match x.kind with
       | Dom.Element { name; _ } ->
         let name = lower name in
         if Hashtbl.mem t name then f ("t:" ^ name);
         if Hashtbl.length i > 0 then (match Dom.attr x "id" with Some v when Hashtbl.mem i v -> f ("i:" ^ v) | _ -> ());
         if Hashtbl.length c > 0 then List.iter (fun v -> if Hashtbl.mem c v then f ("c:" ^ v)) (Dom.classes x)
       | _ -> () in
     let args = hx.hu_args and n_args = hx.hu_n_args in
     (* the :has()s [n]'s change may flip (all, for a subtree too big to look at) *)
     let flipped_for (n : Dom.node) =
       let found = Hashtbl.create 8 and visited = ref 0 and big = ref false in
       let note k = Hashtbl.replace found k () in
       (* (all of them found: no need to look further, the :has()s that
          any change may flip being flipped anyway; a subtree of more than
          2000 nodes: not looked at, any anchor) *)
       (try Dom.walk n ~leave:ignore ~enter:(fun x ->
            named args x note;
            incr visited;
            if !visited > 2000 then (big := true; raise Exit);
            if Hashtbl.length found >= n_args then raise Exit;
            true)
        with Exit -> ());
       (match Hashtbl.find_opt attr_changes n.id with
        | Some (_, l) ->
          let (_, ai, ac) = args in
          List.iter (fun (name, old) -> match name, old with
              | "class", Some v -> List.iter (fun c -> if Hashtbl.mem ac c then note ("c:" ^ c)) (String.split_on_char ' ' v)
              | "id", Some v -> if Hashtbl.mem ai v then note ("i:" ^ v)
              | _ -> ()) l
        | None -> ());
       if !big then Array.make n_uses true
       else Array.map (fun (u : Selector.has_use) -> match u.h_arg with
           | None -> true
           | Some ks -> List.exists (Hashtbl.mem found) ks) uses_a in
     (* an element's keys, as the uses name them *)
     let keys_memo = Hashtbl.create 64 in
     let keys_of (x : Dom.node) = match Hashtbl.find_opt keys_memo x.id with
       | Some k -> k
       | None ->
         let k = match x.kind with
           | Dom.Element { name; _ } ->
             ("t:" ^ lower name) :: (match Dom.attr x "id" with Some v -> [ "i:" ^ v ] | None -> [])
             @ List.map (fun c -> "c:" ^ c) (Dom.classes x)
           | _ -> [] in
         Hashtbl.replace keys_memo x.id k; k in
     (* the uses by their anchor's keys (an element looks up its own keys:
        only the :has()s that may be on it, not all of them; Gmail's
        hundreds, tried at each ancestor and earlier sibling of each change,
        were the most of its restyles' :has() time), and those on any
        element; each use applied to an element once in a restyle *)
     let by_anchor = hx.hu_by_anchor and any_anchor = hx.hu_any_anchor in
     (* the uses by the keys their arguments read (an attribute's change
        looks up its changed keys alone), and those that may read anything *)
     let by_read = hx.hu_by_read and read_any = hx.hu_read_any in
     let applied : (int * int, unit) Hashtbl.t = Hashtbl.create 64 in
     let n_added = ref 0 and n_tries = ref 0 in
     (* (the anchors a flipped :has() may have: the change's ancestors, and
        their earlier siblings (and its own) for one whose argument begins
        with + or ~ or which is not in its rule's subject; only those with
        its anchor's keys, and with the keys of its anchor's ancestors above
        them. Gmail's :has()s on any element of some context had every
        ancestor and every earlier sibling of every ancestor rechecked at
        each change: 81% of its restyles' rechecks) *)
     (* the anchors of [flipped], the :has()s [n]'s change may flip:
        restyled as each :has() reaches (its rule's subject keys) *)
     let anchors (n : Dom.node) (flipped : bool array) =
       if Array.exists Fun.id flipped then begin
         let sib = ref false in
         Array.iteri (fun i f -> if f && uses_a.(i).Selector.h_sib then sib := true) flipped;
         let sib = !sib in
         (* the change's ancestors, the topmost first *)
         let rec chain (x : Dom.node) acc = match (match x.parent with Some p -> Some p | None -> x.host) with
           | Some p -> chain p (p :: acc)
           | None -> acc in
         let up = Array.of_list (chain n []) in
         (* each ancestor key the uses ask for: where it is first met from
            the top (an element below that index has it above it) *)
         let ctx = Hashtbl.create 8 in
         Array.iteri (fun i f -> if f then List.iter (fun k -> Hashtbl.replace ctx k max_int) uses_a.(i).Selector.h_ctx) flipped;
         if Hashtbl.length ctx > 0 then
           Array.iteri (fun d x -> List.iter (fun k -> match Hashtbl.find_opt ctx k with
               | Some i when d < i -> Hashtbl.replace ctx k d
               | _ -> ()) (keys_of x)) up;
         (* [x], with [d] ancestors on the chain above it: rechecked for a
            :has() in its rule's subject, its subtree or later siblings
            (and their subtrees) targeted for one before a combinator *)
         let try_use ~ancestor (x : Dom.node) d i =
           incr n_tries;
           let u = uses_a.(i) in
           if flipped.(i) && (ancestor || u.h_sib) && not (Hashtbl.mem applied (x.id, i))
              && List.for_all (fun k -> match Hashtbl.find_opt ctx k with Some j -> j < d | None -> false) u.h_ctx
           then begin
             Hashtbl.replace applied (x.id, i) ();
             if u.h_where land 1 <> 0 then (Hashtbl.replace recheck x.id x; Hashtbl.replace own_check x.id ());
             if u.h_where land 16 <> 0 then (Hashtbl.replace recheck x.id x; Hashtbl.replace remake_own x.id ());
             if u.h_where land 2 <> 0 then target_in roots u.h_targets x;
             if u.h_where land 4 <> 0 then begin
               let rec after (y : Dom.node option) = match y with
                 | Some y -> target_in roots u.h_targets y; after y.next
                 | None -> () in
               after x.next
             end;
             if u.h_where land 8 <> 0 then
               (match x.parent with Some p -> target_in roots u.h_targets p | None -> own_out x; Hashtbl.replace roots x.id x)
           end in
         (* (the uses on any element, of them those this change may flip,
            once for all its anchors: Gmail's, tried at each ancestor and
            earlier sibling, were 98% of its tries, 83% of them not
            flipped) *)
         let any_up = List.filter (fun i -> flipped.(i)) any_anchor in
         let any_sib = List.filter (fun i -> uses_a.(i).Selector.h_sib) any_up in
         let add ~ancestor (x : Dom.node) d =
           incr n_added;
           match x.kind with
           | Dom.Element _ ->
             List.iter (fun k -> List.iter (try_use ~ancestor x d) (Hashtbl.find_all by_anchor k)) (keys_of x);
             List.iter (try_use ~ancestor x d) (if ancestor then any_up else any_sib)
           | _ -> () in
         let rec before (x : Dom.node option) d = match x with
           | Some x -> add ~ancestor:false x d; before x.prev d
           | None -> () in
         Array.iteri (fun d p -> add ~ancestor:true p d; if sib then before p.Dom.prev d) up;
         if sib then before n.Dom.prev (Array.length up)
       end in
     let animated_node (n : Dom.node) = match animated with Some a -> Hashtbl.mem a n.id | None -> false in
     let sources = Hashtbl.fold (fun _ n acc -> if animated_node n then acc else (n, flipped_for n) :: acc) roots [] in
     ph "flips";
     (* (an element whose attributes alone changed: the :has()s that read
        one of the keys changed, or that may read anything) *)
     let sources = Hashtbl.fold (fun _ ((n : Dom.node), changed) acc ->
         if Hashtbl.mem roots n.id || animated_node n then acc
         else begin
           let f = Array.copy read_any in
           List.iter (fun k -> List.iter (fun i -> f.(i) <- true) (Hashtbl.find_all by_read k)) changed;
           (n, f) :: acc
         end) has_src sources in
     List.iter (fun (n, flipped) -> anchors n flipped) sources;
     has_counts := (List.length sources, Array.length uses_a, !n_added, !n_tries)
   | _ -> ());
  match prev with
  | Some ((ps : styles), roots, _) when Hashtbl.length roots = 0 && Hashtbl.length recheck = 0 && Hashtbl.length targeted = 0 ->
    (* changes no rule reads (a script's data- attribute...): the styles
       as they were, without a walk of the tree *)
    last_counts := (ST.length ps.table, 0);
    ps
  | _ ->
  (* the tree as it was when [prev] was computed (no node inserted or
     removed since: only styles and attributes changed, an animation's
     frames among them), without shadow trees: the walk enters only the
     elements on the way to a change (the restyled roots, the elements
     rechecked, the targeted subtrees: them and their ancestors); the
     others keep their style without a visit, the table being the last
     one's copy. A walk of every element to copy its style took 12 ms of
     each frame of a running animation on a page of 6500 elements, for
     one restyled (mynos-3a9g.83) *)
  ph "changes";
  (* the clean subtrees skipped, their styles copied: the tree as it was,
     or [tracked], its changes all in the scripts' (Dom_api's dirt, the
     parser's insertions with them): the walk of all of it keeps the same
     styles (it looks at no element the changes do not name, but for new
     ones: those are dirty below), and drops the removed elements', which
     a skipping walk leaves in the copied table: a walk of all of it when
     they are a quarter of it (a page's churn: Repubblica restyled its
     3400 elements 470 times a minute for one changed, 17 ms each) *)
  let skip = match prev with
    | Some ((ps : styles), _, _) ->
      Hashtbl.length Nodes.shadows = 0
      && (ps.stamp = stamp || (tracked && ST.length ps.table <= ps.full_n + ps.full_n / 4 + 256))
    | None -> false in
  last_skip := (match prev with
      | None -> "no last styles"
      | Some ((ps : styles), _, _) ->
        if skip then (if ps.stamp = stamp then "skipped clean subtrees" else Printf.sprintf "skipped clean subtrees; the tree changed (%d changes)" (stamp - ps.stamp))
        else if ps.stamp <> stamp then Printf.sprintf "the tree changed (%d changes)" (stamp - ps.stamp)
        else Printf.sprintf "%d shadow trees" (Hashtbl.length Nodes.shadows));
  let hot : (int, unit) Hashtbl.t = Hashtbl.create 64 in
  if skip then begin
    let rec mark (n : Dom.node) =
      if not (Hashtbl.mem hot n.id) then (Hashtbl.replace hot n.id (); Option.iter mark n.parent) in
    (match prev with Some (_, roots, _) -> Hashtbl.iter (fun _ n -> mark n) roots | None -> ());
    Hashtbl.iter (fun _ n -> mark n) recheck;
    Hashtbl.iter (fun _ n -> mark n) targeted_nodes;
    (* (a targeted subtree's elements of its keys, found first: the walk
       enters them and their ancestors alone, the rest kept as it was. A
       class put on Gmail's or YouTube's app: its thousands of elements
       entered, each looked up, for the few its rules' subjects; a
       Compose's forced restyles 5-8 ms each on a Pi 400, 1-3 elements
       changed) *)
    (* (once, from the topmost targeted elements down, the tables of
       those above in hand: a :has()'s anchors on a change's ancestors,
       nested, their subtrees each looked at again otherwise) *)
    let rec under_targeted (x : Dom.node) = match x.parent with
      | Some p -> Hashtbl.mem targeted p.id || under_targeted p
      | None -> false in
    let scan_tables (e : Dom.node) = match Hashtbl.find_opt targeted e.id with
      | Some tg -> List.filter (fun ts -> not ts.ts_other) (List.map tsplit_for tg)
      | None -> [] in
    (* (not below an element hidden at the last cascade, or not styled
       then: the walk does not go there either, it is made whole when shown.
       YouTube's hidden pages kept in its document: 1 s of scans in a
       search's restyles on an A72, 0.75 s of walk saved) *)
    let shown_before (e : Dom.node) = match prev with
      | Some ((ps : styles), _, _) -> (match ST.find_opt ps.table e.id with Some st -> st.display <> None_ | None -> false)
      | None -> true in
    Hashtbl.iter (fun id (x : Dom.node) ->
        if Hashtbl.mem targeted id && not (under_targeted x) then begin
          let tables = ref [ (-1, []) ] in
          Dom.walk x
            ~enter:(fun (e : Dom.node) -> match e.kind with
                | Element _ ->
                  let above = snd (List.hd !tables) in
                  let here = match scan_tables e with [] -> above | l -> l @ above in
                  if here != above then tables := (e.id, here) :: !tables;
                  if (match here with [] -> false | _ -> true) && not (Hashtbl.mem hot e.id)
                     && List.exists (fun ts -> ts_hit ts.ts_keys e || ts_hit ts.ts_remake e) here then mark e;
                  shown_before e
                | _ -> false)
            ~leave:(fun (e : Dom.node) -> match !tables with
                | (i, _) :: rest when i = e.id -> tables := rest
                | _ -> ())
        end) targeted_nodes
  end;
  ph "scan";
  let table, pseudos = match prev with
    | Some ((ps : styles), _, _) when skip -> (ST.derive ps.table, SP.derive ps.pseudos)
    | _ -> (table, pseudos) in
  ph "copy";
  let same_style = equal in
  let root_style = initial () in
  root_style.scope <- doc.id;
  (* the sheets' @keyframes, by name (a later one wins) *)
  let keyframes = Hashtbl.create 8 in
  List.iter (fun (sh : sheet) -> List.iter (fun (n, k) -> Hashtbl.replace keyframes n k) sh.keyframes) sheets;
  Mutex.protect anim_lock (fun () -> if Hashtbl.length keyframes > 0 || Hashtbl.mem doc_keyframes doc.id then Hashtbl.replace doc_keyframes doc.id keyframes);
  let running = Mutex.protect anim_lock (fun () ->
      match Hashtbl.find_opt animating doc.id with
      | Some t -> t
      | None -> let t = Hashtbl.create 8 in Hashtbl.replace animating doc.id t; t) in
  let root_fs = ref 16. in
  (* the parents' styles, as the walk goes down *)
  (* a style from its parent's and the declarations that apply *)
  (* The matched-properties cache (the document's, kept while its sheets and
     the viewport are the same): an element's values from
     its declarations (the rules it matched, its style attribute's, its
     hints) are those of another element with the same declarations and a
     parent of the same style (the same, or equal): they are copied, not
     computed again (its animations, transitions and the steps after are
     its own still). Gmail's Compose on a Pi 400: 70% of the elements a
     restyle computed had another's declarations and an equal parent; each
     some 14 declarations applied, 3.3 us each *)
  let mpc = Mutex.protect mpc_lock (fun () ->
      let same a b = List.compare_lengths a b = 0 && List.for_all2 ( == ) a b in
      match Hashtbl.find_opt mpc_states doc.id with
      | Some m when m.m_size = (width, height) && same m.m_sheets sheets -> m
      | _ ->
        let m = { m_size = (width, height); m_sheets = sheets; m_tbl = Hashtbl.create 1024; m_n = 0 } in
        Hashtbl.replace mpc_states doc.id m; m) in
  let same_decls a b =
    List.compare_lengths a b = 0
    && List.for_all2 (fun (x : decl) (y : decl) -> x == y || (x.name = y.name && x.important = y.important && (try x.value = y.value with Invalid_argument _ -> false))) a b in
  let rec cascade ?node ?pseudo_of ?base ?(item = node <> None) ~is_root parent decls =
    (* (an element's or a pseudo-element's, not the root's, nor one on
       another style: those apart. A ::before's, an ::after's values are
       the same of the same declarations under a parent of the same style,
       as an element's are; a recheck's too, its style compared with the
       one kept: Gmail's ~1,800 a Compose made each anew, 0.14 ms each, a
       third of its small restyles' time) *)
    let cacheable = base = None && not is_root in
    let key = if cacheable then Hashtbl.hash (List.length decls, List.map (fun (d : decl) -> d.name) decls) else 0 in
    let cached =
      if not cacheable then None
      else begin
        let l = Mutex.protect mpc_lock (fun () -> Option.value (Hashtbl.find_opt mpc.m_tbl key) ~default:[]) in
        let rfs = !root_fs in
        let r = List.find_map (fun e ->
            if e.e_root_fs = rfs && same_decls e.e_decls decls && mpc_equal e.e_parent parent then Some e.e_style else None) l in
        Atomic.incr (if r = None then mpc_misses else mpc_hits);
        r
      end in
    let values () =
        let s = match base with Some b -> b | None -> inherit_from parent in
        let ctx0 = { vw = float width; vh = float height; root_fs = !root_fs; fs = parent.font_size;
                     parent_fs = parent.font_size } in
        (* custom properties first, then font-size, then the rest *)
        List.iter (fun d ->
            if String.length d.name > 2 && String.sub d.name 0 2 = "--" then
              (s.custom <- Smap.add d.name d.value s.custom; s.custom_own <- (d.name, d.value) :: s.custom_own)) decls;
        let value d =
          if has_var d.value then substitute s.custom 0 d.value else Some d.value in
        let keyword v = match List.filter (fun c -> c <> Tok Whitespace) v with
          | [ Tok (Ident k) ] -> (match String.lowercase_ascii k with
              | ("inherit" | "initial" | "unset" | "revert" | "revert-layer") as k -> Some k | _ -> None)
          | _ -> None in
        let reset ?(ctx = ctx0) d k =
          (* inherit: the parent's value; initial, unset: a fresh style's *)
          let src = match k with "inherit" -> parent | _ -> initial () in
          let src = match k with
            | ("unset" | "revert" | "revert-layer") ->
              (* an inherited property takes its parent's value *)
              if List.mem d.name [ "color"; "-webkit-text-fill-color"; "font-size"; "font-weight"; "font-style"; "font-family"; "line-height";
                                   "text-align"; "text-indent"; "white-space"; "overflow-wrap"; "word-wrap"; "word-break"; "visibility"; "pointer-events"; "list-style-type";
                                   "list-style-position"; "list-style"; "text-transform" ] then parent else src
            | _ -> src in
          match d.name with
          | "display" -> s.display <- src.display; s.legacy_box <- src.legacy_box
          | "-webkit-box-orient" -> s.box_vertical <- src.box_vertical
          | "line-clamp" | "-webkit-line-clamp" -> s.line_clamp <- src.line_clamp; s.clamp_std <- src.clamp_std
          | "color" -> s.color <- src.color; s.color_a <- src.color_a
          | "-webkit-text-fill-color" -> s.text_fill <- src.text_fill
          | "background-clip" | "-webkit-background-clip" -> s.bg_clip_text <- src.bg_clip_text
          | "background" -> s.background <- src.background; s.bg <- copy_layer src.bg; s.bg_clip_text <- src.bg_clip_text
          | "background-color" -> s.background <- src.background
          | "background-image" | "background-repeat" | "background-position" | "background-size" ->
            s.bg <- copy_layer src.bg
          | "mask" | "mask-image" | "-webkit-mask" | "-webkit-mask-image" ->
            s.masked <- src.masked; s.mask <- copy_layer src.mask
          | "font-size" -> s.font_size <- src.font_size
          | "font-weight" -> s.font_weight <- src.font_weight
          | "font-family" -> s.font_family <- src.font_family
          | "font-style" -> s.italic <- src.italic
          | "line-height" -> s.line_height <- src.line_height
          | "text-align" -> s.text_align <- src.text_align; s.legacy_align <- src.legacy_align
          | "white-space" -> s.white_space <- src.white_space
          | "overflow-wrap" | "word-wrap" -> s.overflow_wrap <- src.overflow_wrap
          | "word-break" -> s.word_break <- src.word_break
          | "visibility" -> s.visible <- src.visible
          | "list-style-type" -> s.list_style <- src.list_style
          | "list-style-position" -> s.list_inside <- src.list_inside
          | "list-style" -> s.list_style <- src.list_style; s.list_inside <- src.list_inside
          | "pointer-events" -> s.pointer_events <- src.pointer_events
          | "will-change" -> s.will_layer <- src.will_layer
          | "text-decoration" | "text-decoration-line" ->
            s.underline <- src.underline; s.line_through <- src.line_through
          | "margin" -> s.margin <- Array.copy src.margin
          | "padding" -> s.padding <- Array.copy src.padding
          | "width" -> s.width <- src.width; s.width_kw <- src.width_kw
          | "height" -> s.height <- src.height; s.height_kw <- src.height_kw
          | "max-width" -> s.max_width <- src.max_width
          | "position" -> s.position <- src.position
          | "vertical-align" -> s.vertical_align <- src.vertical_align; s.va_len <- src.va_len
          | "float" -> s.float_ <- src.float_
          | "opacity" -> s.own_opacity <- src.own_opacity
          | "aspect-ratio" -> s.aspect <- src.aspect; s.aspect_auto <- src.aspect_auto
          | "z-index" -> s.z_index <- src.z_index
          | "overflow" -> s.overflow_clip <- src.overflow_clip; s.hides_y <- src.hides_y; s.overflow_xy <- src.overflow_xy; s.overflow_bfc <- src.overflow_bfc;
            s.scroll_x <- src.scroll_x; s.scroll_y <- src.scroll_y; s.scrollable_y <- src.scrollable_y
          (* any other property: apply's (the keyword resolved there) *)
          | name -> apply ctx s parent name [ Tok (Ident k) ] in
        List.iter (fun d ->
            if d.name = "font-size" || d.name = "font" then
              match keyword d.value with
              | Some k -> reset d k
              | None -> Option.iter (fun v -> apply ctx0 s parent d.name v) (value d)) decls;
        let ctx = { ctx0 with fs = s.font_size } in
        if is_root then root_fs := s.font_size;
        List.iter (fun d ->
            if d.name <> "font-size" && d.name <> "font" && not (String.length d.name > 2 && String.sub d.name 0 2 = "--") then
              match keyword d.value with
              | Some k -> reset ~ctx d k
              | None -> Option.iter (fun v -> apply ctx s parent d.name v) (value d)) decls;
        (s, ctx) in
    let s, ctx = match cached with
      | Some r ->
        let s = copy_all r in
        (* (its parent's custom properties, the same by its equal style:
           shared, as an element declaring none has them) *)
        if r.custom == r.custom_from then s.custom <- parent.custom;
        s.custom_from <- parent.custom;
        if !mpc_check then begin
          let n, _ = values () in
          Atomic.incr mpc_checked;
          if not (equal n s) then Atomic.incr mpc_differ
        end;
        (s, { vw = float width; vh = float height; root_fs = !root_fs; fs = s.font_size; parent_fs = parent.font_size })
      | None ->
        let s, ctx = values () in
        if cacheable then begin
          (* (the parent as it was: a copy, compared later by its values) *)
          let e = { e_parent = copy_all parent; e_decls = decls; e_style = copy_all s; e_root_fs = !root_fs } in
          Mutex.protect mpc_lock (fun () ->
              if mpc.m_n >= mpc_max then (Hashtbl.reset mpc.m_tbl; mpc.m_n <- 0);
              let l = Option.value (Hashtbl.find_opt mpc.m_tbl key) ~default:[] in
              Hashtbl.replace mpc.m_tbl key (e :: List.filteri (fun i _ -> i < 7) l);
              mpc.m_n <- mpc.m_n + 1)
        end;
        (s, ctx) in
      (* its animations' values, over its declarations (not !important ones) *)
      (match node with
       | Some n ->
         animate n s parent ctx decls; transition n s parent ctx decls; script_animate n s parent ctx decls;
         if !anim_state_n > 0 || !script_n > 0 then note_display n s ctx decls
       | None -> Option.iter (fun (n, w) -> animate ~pseudo:w n s parent ctx decls; pseudo_layer (Dom.generated_id n w) s) pseudo_of);
      (* the opacity it is painted with: its own, within its ancestors'
         (a layer's element: its own the layer's, its group's alpha, not
         in what it and its descendants paint with: an animation of it
         changes their styles in nothing, mynos-b9xa.4) *)
      let layer = s.anim_layer || s.will_layer in
      if not layer then s.opacity <- s.opacity *. s.own_opacity;
      (* nothing of it painted: its opacity (the one that won: a rule's 0
         and a later one's 1, the box shown), or an ancestor's, 0 (a
         layer's element at 0: there, its group at 0) *)
      s.transparent <- parent.transparent || (s.own_opacity <= 0.01 && not layer);
      (* (a legacy box: its direction its orient's, flex-direction not
         applying to it) *)
      if s.legacy_box then s.flex_direction <- (if s.box_vertical then "column" else "row");
      (* CSS Display 3, 2.7: a flex or grid container's children, its
         items, blockified: their display's block-level equivalent (an
         inline span, a flex item: a block, its overflow clipped, its
         lines its own: GitHub's latest commit's message) *)
      (match parent.display with
       | Flex | Inline_flex | Grid | Inline_grid when not is_root && item ->
         s.display <- (match s.display with
             | Inline | Inline_block -> Block
             | Inline_flex -> Flex
             | Inline_grid -> Grid
             | Table_row | Table_cell | Table_group | Table_caption | Table_column -> Block
             | d -> d)
       | _ -> ());
      s
  (* CSS Animations 3: an element's animations at the clock's time *)
  and animate ?pseudo (n : Dom.node) s parent ctx decls =
    (* (a ::before's or ::after's: under its box's id, its element restyled
       for it, its events the element's with its pseudoElement) *)
    let id = match pseudo with Some w -> Dom.generated_id n w | None -> n.id in
    if s.a_names = [] then begin
      if !anim_state_n > 0 then
        Mutex.protect anim_lock (fun () ->
            (match Hashtbl.find_opt anim_starts id with
             | Some l -> cancel_animations n id l ~now:(!clock ()); Hashtbl.remove anim_starts id
             | None -> ());
            Hashtbl.remove anim_info id;
            if Hashtbl.length css_holds > 0 then Hashtbl.filter_map_inplace (fun (k, _, _) h -> if k = id then None else Some h) css_holds;
            Hashtbl.remove running id;
            anim_state_n := Hashtbl.length anim_starts + Hashtbl.length trans_seen + Hashtbl.length trans_running)
    end
    else begin
      let now = !clock () in
      let nth l i default = match l with [] -> default | _ -> List.nth l (i mod List.length l) in
      (* (a name kept at its index keeps its start; a paused one its time.
         Read and written at once: a script's play() or pause() meanwhile,
         in another thread (Dom_api's cssAnimCtl), is not written over with
         what was read before it, mynos-3a9g.135) *)
      let hold i name = Mutex.protect anim_lock (fun () -> Hashtbl.find_opt css_holds (id, name, i)) in
      let starts = Mutex.protect anim_lock (fun () ->
          let prev = Option.value (Hashtbl.find_opt anim_starts id) ~default:[] in
          (* (the list changed: each name's animations matched from its
             end, CSS Animations 1 4.2: animation: a, then b, a keeps a
             running at index 1; their state moved to their new index) *)
          let names = Array.of_list s.a_names in
          let same = List.length prev = Array.length names && List.for_all (fun (nm, j, _, _) -> j < Array.length names && names.(j) = nm) prev in
          let prev = if same then prev else begin
              let used = Hashtbl.create 4 and moved = ref [] in
              for i = Array.length names - 1 downto 0 do
                let last = List.fold_left (fun acc ((nm, j, _, _) as x) ->
                    if nm <> names.(i) || Hashtbl.mem used j then acc
                    else match acc with Some (_, k, _, _) when k > j -> acc | _ -> Some x) None prev in
                Option.iter (fun ((nm, j, st, at) as x) -> Hashtbl.replace used j (); moved := (x, (nm, i, st, at)) :: !moved) last
              done;
              (* (those not matched: cancelled; the moved ones' tables rekeyed) *)
              (match List.filter (fun (_, j, _, _) -> not (Hashtbl.mem used j)) prev with
               | [] -> ()
               | gone -> cancel_animations n id gone ~now);
              let take t = List.map (fun ((nm, j, _, _), _) -> let v = Hashtbl.find_opt t (id, nm, j) in Hashtbl.remove t (id, nm, j); v) !moved in
              let put t vs = List.iter2 (fun (_, (nm, i, _, _)) v -> Option.iter (Hashtbl.replace t (id, nm, i)) v) !moved vs in
              let ph = take anim_phases and ho = take css_holds and se = take anim_serials in
              put anim_phases ph; put css_holds ho; put anim_serials se;
              List.map snd !moved
            end in
          let starts = List.mapi (fun i name ->
              let paused = match Hashtbl.find_opt css_holds (id, name, i) with
                | Some { h_paused = Some p; _ } -> p
                | _ -> nth s.a_paused i false in
              (* (a name with no @keyframes yet starts when its rule comes) *)
              match List.find_opt (fun (nm, j, _, _) -> nm = name && j = i) prev with
              | Some _ when not (Hashtbl.mem keyframes name) -> (name, i, now, if paused then Some now else None)
              | Some (_, _, start, Some at) when not paused -> (name, i, start +. (now -. at), None)
              | Some (_, _, start, None) when paused -> (name, i, start, Some now)
              | Some (_, _, start, at) -> (name, i, start, at)
              | None ->
                incr anim_serial_n; Hashtbl.replace anim_serials (id, name, i) !anim_serial_n;
                (name, i, now, if paused then Some now else None)) s.a_names in
          Hashtbl.replace anim_starts id starts; starts) in
      Mutex.protect anim_lock (fun () ->
          incr anim_state_n;
          Hashtbl.replace anim_info id (List.mapi (fun i name ->
              (name, i, Float.max 0. (nth s.a_durs i 0.), nth s.a_delays i 0., Float.max 0. (nth s.a_iters i 1.),
               nth s.a_dirs i "normal", nth s.a_fills i "none", Css.to_string (nth s.a_timings i [ Tok (Ident "ease") ]))) s.a_names));
      let any_running = ref false and any_waiting = ref false in
      List.iter (fun (name, i, start, paused_at) ->
          match Hashtbl.find_opt keyframes name with
          | None -> ()
          | Some _ when (match hold i name with Some h -> h.h_cancelled | None -> false) -> ()
          | Some frames ->
            let dur = Float.max 0. (nth s.a_durs i 0.) and delay = nth s.a_delays i 0.
            and iters = Float.max 0. (nth s.a_iters i 1.) and dir = nth s.a_dirs i "normal"
            and fill = nth s.a_fills i "none"
            and timing = Option.value (timing_of (nth s.a_timings i [ Tok (Ident "ease") ])) ~default:Fun.id in
            let t_now = match paused_at with Some at -> at | None -> now in
            let elapsed = t_now -. start -. delay in
            let active = dur *. iters in
            (* the phase, the iteration, the progress within it *)
            let phase, idx, local =
              if elapsed < 0. then (-1, 0., 0.)
              else if iters = infinity && dur > 0. || elapsed < active then
                let idx = Float.floor (elapsed /. dur) in (int_of_float idx, idx, (elapsed -. idx *. dur) /. dur)
              else if iters = 0. then (max_int, 0., 0.)
              else
                let f = Float.rem iters 1. in
                if f = 0. then (max_int, iters -. 1., 1.) else (max_int, Float.floor iters, f) in
            let reverse = match dir with
              | "reverse" -> true
              | "alternate" -> Float.rem idx 2. = 1.
              | "alternate-reverse" -> Float.rem idx 2. = 0.
              | _ -> false in
            let p = if reverse then 1. -. local else local in
            (* its events: the phase it was in last *)
            let key = (id, name, i) in
            Mutex.protect anim_lock (fun () ->
                let known = Hashtbl.find_opt anim_phases key in
                let was = Option.value known ~default:(-1) in
                (* (its phase noted from the first: one in its delay is cancelled too) *)
                if known = None then Hashtbl.replace anim_phases key phase;
                if was <> phase then begin
                  Hashtbl.replace anim_phases key phase;
                  let ev typ t = Queue.push (n, typ, name, t, pseudo) anim_events in
                  if was = -1 && phase >= 0 then ev "animationstart" (Float.max 0. (-. delay));
                  if phase >= 0 && phase <> max_int && was >= 0 && phase > was then
                    ev "animationiteration" (float phase *. dur);
                  if phase = max_int then ev "animationend" active
                end);
            let applies = match phase with
              | -1 -> if paused_at = None then any_waiting := true; fill = "backwards" || fill = "both"
              | x when x = max_int -> fill = "forwards" || fill = "both"
              | _ -> any_running := true; true in
            if applies then apply_frames n s parent ctx decls frames p timing) starts;
      Mutex.protect anim_lock (fun () ->
          (* (one in its delay too: it begins at the delay's end, whatever
             else the page does) *)
          if !any_running || !any_waiting then (Hashtbl.replace running id n; Hashtbl.replace sampled id now)
          else (Hashtbl.remove running id; Hashtbl.remove sampled id);
          if !any_waiting && not !any_running then Hashtbl.replace waiting id () else Hashtbl.remove waiting id)
    end
  (* Web Animations: the scripts' animations, over CSS's (their composite
     order), each at its time now; one whose time moves keeps its element
     restyled each frame *)
  and script_animate (n : Dom.node) s parent ctx decls =
    if !script_n > 0 then
      match Mutex.protect anim_lock (fun () -> Hashtbl.find_opt script_anims n.id) with
      | None -> ()
      | Some l ->
        let now = !clock () *. 1000. in
        let moving = ref false in
        List.iter (fun a ->
            let t = match a.sa_hold, a.sa_start with
              | Some h, _ -> Some h
              | None, Some st -> Some ((now -. st) *. a.sa_rate)
              | None, None -> None in
            match t with
            | None -> ()
            | Some t ->
              let p, live = effect_progress a t in
              if a.sa_hold = None && a.sa_rate <> 0. && live then moving := true;
              Option.iter (fun p -> apply_frames n s parent ctx decls a.sa_frames p Fun.id) p) l;
        Mutex.protect anim_lock (fun () ->
            if !moving then (Hashtbl.replace running n.id n; Hashtbl.replace sampled n.id (now /. 1000.); Hashtbl.remove waiting n.id)
            else if not (Hashtbl.mem anim_starts n.id) && not (Hashtbl.mem trans_running n.id) then Hashtbl.remove running n.id)
  (* CSS Transitions 1: a transitioned property whose cascaded value
     changed since the last style starts a transition, from where it was
     (a running one's current value) to the new value; running ones give
     their value at the clock's time; transitionend queued when done *)
  (* an element whose running animations and transitions change only
     opacity and transform: a layer of its own (anim_layer, mynos-b9xa.4);
     if they are one, of opacity and a translation, its plan for the
     display (display_anims, mynos-b9xa.5) *)
  (* a ::before's or ::after's animations changing only opacity and
     transform: a layer's box (anim_layer), as an element's *)
  and pseudo_layer id s =
    let starts = Mutex.protect anim_lock (fun () -> Option.value (Hashtbl.find_opt anim_starts id) ~default:[]) in
    if starts <> [] then
      s.anim_layer <- List.for_all (fun (name, _, _, _) ->
          match Hashtbl.find_opt keyframes name with
          | Some frames -> List.for_all (fun (_, ds) -> List.for_all (fun (d : decl) ->
              List.mem (String.lowercase_ascii d.name) [ "opacity"; "transform"; "animation-timing-function" ]) ds) frames
          | None -> false) starts
  and note_display (n : Dom.node) s ctx decls =
    let id = n.id in
    let layer_prop p = p = "opacity" || p = "transform" in
    let frames_ok frames = List.for_all (fun (_, ds) -> List.for_all (fun (d : decl) ->
        let p = String.lowercase_ascii d.name in layer_prop p || p = "animation-timing-function") ds) frames in
    let nth l i default = match l with [] -> default | _ -> List.nth l (i mod List.length l) in
    let state = Mutex.protect anim_lock (fun () ->
        if not (Hashtbl.mem running id) then (Hashtbl.remove display_anims id; None)
        else
          let get t = Option.value (Hashtbl.find_opt t id) ~default:[] in
          let starts = List.filter (fun (name, i, _, _) ->
              match Hashtbl.find_opt css_holds (id, name, i) with Some h -> not h.h_cancelled | None -> true) (get anim_starts) in
          Some (starts, get anim_info, get trans_running, get script_anims)) in
    match state with
    | None -> ()
    | Some (starts, info, trans, scripts) ->
      let anims = List.filter_map (fun (name, i, start, paused) ->
          match Hashtbl.find_opt keyframes name, List.find_opt (fun (nm, j, _, _, _, _, _, _) -> nm = name && j = i) info with
          | Some frames, Some inf -> Some (start, paused, frames, inf)
          | _ -> None) starts in
      let ok = (anims <> [] || trans <> [] || scripts <> [])
               && List.for_all (fun (_, _, frames, _) -> frames_ok frames) anims
               && List.for_all (fun (p, _, _, _, _, _) -> layer_prop p) trans
               && List.for_all (fun a -> frames_ok a.sa_frames) scripts in
      s.anim_layer <- ok;
      let declared prop = List.fold_left (fun acc (d : decl) -> if String.lowercase_ascii d.name = prop then Some d.value else acc) None decls in
      let plan =
        if not ok || scripts <> [] then None
        else match anims, trans with
          | [ (start, None, frames, (name, i, dur, delay, iters, dir, fill, tstr)) ], [] when dur > 0. ->
            Option.map (fun easing ->
                let base_op = match declared "opacity" with Some v -> opacity_of_cv v | None -> Some 1.
                and base_tr = declared "transform" in
                { da_key = Printf.sprintf "a %s %d %.6f %g %g %g %s %s %s" name i start dur delay iters dir fill tstr;
                  da_start = start; da_box = None;
                  da_plan = (fun ~w ~h ->
                      match (match base_tr with None -> Some (0., 0.) | Some v -> translate_of ctx ~w ~h v), base_op with
                      | Some (bx, by), Some bo ->
                        keyframes_plan ctx ~w ~h ~base:(bx, by, bo) ~frames ~dur:(dur *. 1000.) ~delay:(delay *. 1000.)
                          ~iterations:iters ~direction:dir ~fill ~easing
                      | _ -> None) })
              (easing_of (nth s.a_timings i [ Tok (Ident "ease") ]))
          | [], [ (prop, from, to_, start, dur, _) ] when dur > 0. ->
            let found = ref None in
            List.iteri (fun i p -> if p = prop || p = "all" then found := Some i) s.t_props;
            Option.bind !found (fun i ->
                Option.map (fun easing ->
                    { da_key = Printf.sprintf "t %s %.6f %g %s %s" prop start dur (Css.to_string from) (Css.to_string to_);
                      da_start = start; da_box = None;
                      da_plan = (fun ~w ~h -> transition_plan ctx ~w ~h ~prop ~from ~to_ ~dur:(dur *. 1000.) ~delay:0. ~easing) })
                  (easing_of (nth s.t_timings i [ Tok (Ident "ease") ])))
          | _ -> None in
      Mutex.protect anim_lock (fun () ->
          match plan, Hashtbl.find_opt display_anims id with
          | Some p, Some q when p.da_key = q.da_key -> ()
          | Some p, _ -> Hashtbl.replace display_anims id p
          | None, _ -> Hashtbl.remove display_anims id)
  and transition (n : Dom.node) s parent ctx decls =
    (* (no transition here, and no state anywhere: nothing to do) *)
    let none = s.t_props = [] || (List.for_all (fun d -> d <= 0.) s.t_durs && List.for_all (fun d -> d <= 0.) s.t_delays) in
    if not none then transition_ n s parent ctx decls
    else if !anim_state_n > 0 then
      (* (none now: what it had, dropped) *)
      Mutex.protect anim_lock (fun () ->
          if Hashtbl.mem trans_seen n.id || Hashtbl.mem trans_running n.id then begin
            (* (its running ones: cancelled) *)
            Option.iter (fun l -> cancel_transitions n l ~now:(!clock ())) (Hashtbl.find_opt trans_running n.id);
            Hashtbl.remove trans_seen n.id; Hashtbl.remove trans_running n.id;
            if not (Hashtbl.mem anim_starts n.id) then Hashtbl.remove running n.id;
            anim_state_n := Hashtbl.length anim_starts + Hashtbl.length trans_seen + Hashtbl.length trans_running
          end)
  and transition_ (n : Dom.node) s parent ctx decls =
    let now = !clock () in
    let seen = Mutex.protect anim_lock (fun () -> Option.value (Hashtbl.find_opt trans_seen n.id) ~default:[]) in
    let running0 = Mutex.protect anim_lock (fun () -> Option.value (Hashtbl.find_opt trans_running n.id) ~default:[]) in
    let nth l i default = match l with [] -> default | _ -> List.nth l (i mod List.length l) in
    (* (CSS Transitions 1: a shorthand's longhands transition, each its
       own: padding, margin, inset, border-width and border-color as their
       four sides, in the declarations' place; one with var() kept whole) *)
    let decls = List.concat_map (fun (d : decl) ->
        match short_sides d.name with
        | Some names when not (has_var d.value) ->
          (match four (parts d.value) with
           | Some vs -> List.mapi (fun i name -> { d with name; value = vs.(i) }) names
           | None -> [ d ])
        | _ -> [ d ]) decls in
    let declared prop = List.fold_left (fun acc (d : decl) -> if d.name = prop then Some d.value else acc) None decls in
    (* each transitioned property: its duration, delay, timing (the last
       in transition-property naming it, all counting for any, a
       shorthand for its longhands) *)
    let spec_for prop =
      let found = ref None in
      List.iteri (fun i p -> if p = prop || p = "all" || short_of prop p then found := Some i) s.t_props;
      Option.bind !found (fun i ->
          let dur = nth s.t_durs i 0. and delay = nth s.t_delays i 0. in
          if dur +. Float.max 0. delay <= 0. then None
          else Some (dur, delay, Option.value (timing_of (nth s.t_timings i [ Tok (Ident "ease") ])) ~default:Fun.id)) in
    let anim_like p = String.length p > 9 && (String.sub p 0 9 = "animation" || String.sub p 0 10 = "transition") in
    let props = List.sort_uniq compare
        (List.filter_map (fun (d : decl) -> if anim_like d.name || String.length d.name > 2 && String.sub d.name 0 2 = "--" then None else Some d.name) decls
         @ List.map fst seen) in
    let value_at (_, from, to_, start, dur, timing) =
      let p = if dur <= 0. then 1. else Float.max 0. (Float.min 1. ((now -. start) /. dur)) in
      let e = timing p in
      match interpolate from to_ e with Some v -> v | None -> if e < 0.5 then from else to_ in
    let seen' = ref [] and running' = ref [] in
    List.iter (fun prop ->
        match spec_for prop, declared prop with
        | None, v ->
          (* (not transitioned: remembered only while it is) *)
          ignore v
        | Some (dur, delay, timing), Some v ->
          seen' := (prop, v) :: !seen';
          let current = List.find_opt (fun (p, _, _, _, _, _) -> p = prop) running0 in
          (match List.assoc_opt prop seen with
           | Some old when old <> v ->
             (* a change: from where it shows now; the one running
                cancelled, the new one told (transitionrun) *)
             let from = match current with Some r -> value_at r | None -> old in
             Mutex.protect anim_lock (fun () ->
                 Option.iter (fun r -> cancel_transitions n [ r ] ~now) current;
                 Queue.push (n, "transitionrun", prop, Float.max 0. (-. delay), None) anim_events;
                 (* (no delay, or a negative one: it starts at once, -delay in) *)
                 if delay <= 0. then begin
                   Hashtbl.replace trans_begun (n.id, prop) (now +. delay);
                   Queue.push (n, "transitionstart", prop, Float.min dur (Float.max 0. (-. delay)), None) anim_events
                 end);
             running' := (prop, from, v, now +. delay, dur, timing) :: !running'
           | None when current = None ->
             (* (not remembered: not transitioned until now, set in the
                same change as the value, el.style.transition then
                el.style.opacity: from its computed value before the
                change, if it differs from the new one's, both written
                alike; a new element has none, no transition) *)
             let old_style = match prev with
               | Some ((ps : styles), _, _) ->
                 (* (one not rendered then, display: none, had no style to start from) *)
                 (match ST.find_opt ps.table n.id with Some o when o.display <> None_ && s.display <> None_ -> Some o | _ -> None)
               | None -> None in
             (match Option.bind old_style (fun o -> before_value o prop) with
              | Some from ->
                let now_v = let t = copy s in apply ctx t parent prop v; before_value t prop in
                if now_v <> Some from then begin
                  Mutex.protect anim_lock (fun () ->
                      Queue.push (n, "transitionrun", prop, Float.max 0. (-. delay), None) anim_events;
                      if delay <= 0. then begin
                        Hashtbl.replace trans_begun (n.id, prop) (now +. delay);
                        Queue.push (n, "transitionstart", prop, Float.min dur (Float.max 0. (-. delay)), None) anim_events
                      end);
                  running' := (prop, from, v, now +. delay, dur, timing) :: !running'
                end
              | None -> ())
           | _ -> Option.iter (fun r -> running' := r :: !running') current)
        | Some _, None -> ()) props;
    (* (running ones no longer transitioned, or no longer declared: cancelled) *)
    (match List.filter (fun (p, _, _, _, _, _) -> not (List.exists (fun (q, _, _, _, _, _) -> q = p) !running')) running0 with
     | [] -> ()
     | gone -> Mutex.protect anim_lock (fun () -> cancel_transitions n gone ~now));
    (* (one past its delay: its start told once, transitionstart) *)
    let begin_ (prop, _, _, start, dur, _) =
      if now >= start && Hashtbl.find_opt trans_begun (n.id, prop) <> Some start then begin
        Hashtbl.replace trans_begun (n.id, prop) start;
        (* (after a delay: none of it run yet) *)
        ignore dur;
        Queue.push (n, "transitionstart", prop, 0., None) anim_events
      end in
    (* the running ones: their values now; those done, told *)
    let still = List.filter (fun ((prop, _, to_, start, dur, _) as r) ->
        Mutex.protect anim_lock (fun () -> begin_ r);
        if now >= start +. dur then begin
          Mutex.protect anim_lock (fun () ->
              Queue.push (n, "transitionend", prop, dur, None) anim_events;
              Hashtbl.remove trans_begun (n.id, prop));
          ignore to_; false
        end else begin
          (* (in its delay: the old value) *)
          let v = if now < start then (let (_, f, _, _, _, _) = r in f) else value_at r in
          let v = if has_var v then substitute s.custom 0 v else Some v in
          Option.iter (fun v -> apply ctx s parent prop v) v;
          true
        end) !running' in
    Mutex.protect anim_lock (fun () ->
        if !seen' = [] then Hashtbl.remove trans_seen n.id else Hashtbl.replace trans_seen n.id !seen';
        if still = [] then Hashtbl.remove trans_running n.id else Hashtbl.replace trans_running n.id still;
        anim_state_n := Hashtbl.length anim_starts + Hashtbl.length trans_seen + Hashtbl.length trans_running;
        if still <> [] then (Hashtbl.replace running n.id n; Hashtbl.replace sampled n.id now; Hashtbl.remove waiting n.id)
        else if not (Hashtbl.mem anim_starts n.id) then Hashtbl.remove running n.id)
  (* the keyframes' values at progress [p]: each property between the
     keyframes around it (the element's own value where 0% or 100% has
     none), eased by the earlier keyframe's timing function, else the
     animation's *)
  and apply_frames (_ : Dom.node) s parent ctx decls frames p timing =
    let anim_prop name = String.length name > 9 && String.sub name 0 9 = "animation" in
    let props = List.sort_uniq compare
        (List.concat_map (fun (_, ds) -> List.filter_map (fun (d : decl) ->
             if anim_prop d.name then None else Some d.name) ds) frames) in
    List.iter (fun prop ->
        (* (an !important declaration wins over animations) *)
        if not (List.exists (fun (d : decl) -> d.name = prop && d.important) decls) then begin
          (* (CSS Animations: a missing 0% or 100% keyframe is the
             property's underlying value: the element's own declaration,
             else its initial value, for the properties animated most) *)
          let own = match List.fold_left (fun acc (d : decl) -> if d.name = prop then Some d.value else acc) None decls with
            | Some v -> Some v
            | None -> initial_value prop in
          let points = List.concat_map (fun (offs, ds) ->
              match List.fold_left (fun acc (d : decl) -> if d.name = prop then Some d.value else acc) None ds with
              | Some v ->
                let tf = List.fold_left (fun acc (d : decl) ->
                    if d.name = "animation-timing-function" then timing_of d.value else acc) None ds in
                List.map (fun o -> (o, v, tf)) offs
              | None -> []) frames in
          let points = List.stable_sort (fun (a, _, _) (b, _, _) -> compare a b) points in
          let points = match own with
            | Some v ->
              (if List.exists (fun (o, _, _) -> o = 0.) points then [] else [ (0., v, None) ]) @ points
              @ (if List.exists (fun (o, _, _) -> o = 1.) points then [] else [ (1., v, None) ])
            | None -> points in
          let value = match points with
            | [] -> None
            | [ (_, v, _) ] -> Some v
            | (o0, v0, _) :: _ when p <= o0 -> Some v0
            | _ ->
              let rec seg = function
                | (oa, va, tfa) :: ((ob, vb, _) :: _ as rest) ->
                  if p <= ob || rest = [] then
                    let t = if ob = oa then 1. else (p -. oa) /. (ob -. oa) in
                    let e = (match tfa with Some f -> f | None -> timing) t in
                    Some (match interpolate va vb e with Some v -> v | None -> if e < 0.5 then va else vb)
                  else seg rest
                | [ (_, v, _) ] -> Some v
                | [] -> None in
              seg points in
          Option.iter (fun v ->
              let v = if has_var v then substitute s.custom 0 v else Some v in
              Option.iter (fun v -> apply ctx s parent prop v) v) value
        end) props in
  (* shadow trees (CSS Scoping): an element in one is matched against its
     tree's own sheets (its <style>s, and the browser's), not the document's *)
  let scoped = Nodes.any_shadow () in
  let scope_of = Hashtbl.create 64 and scope_ix = Hashtbl.create 4 in
  let rec tree_root (n : Dom.node) =
    match Hashtbl.find_opt scope_of n.id with
    | Some r -> r
    | None ->
      let r = match n.parent with Some p -> tree_root p | None -> n in
      Hashtbl.replace scope_of n.id r; r in
  (* (the shadow trees' caches: a subtree's walk may be in another domain) *)
  let scope_lock = Mutex.create () in
  let index_for (n : Dom.node) =
    if not scoped then ix
    else Mutex.protect scope_lock @@ fun () ->
      let r = tree_root n in
      if not (Nodes.is_shadow_root r) then ix
      else match Hashtbl.find_opt scope_ix r.id with
        | Some x -> x
        | None ->
          let t0 = !prof_clock () in
          let own = ref [] in
          Dom.iter (fun e -> if Dom.is_html e "style" then own := parse_sheet (Dom.text_content e) :: !own) r;
          (* (its adopted sheets after its own: CSSOM's DocumentOrShadowRoot) *)
          let adopted = List.map parse_sheet (shadow_adopted r) in
          let x = build_index ~width ~height (Lazy.force ua_sheet :: List.rev !own @ adopted) in
          incr p_scope_n; p_scope_t := !p_scope_t +. (!prof_clock () -. t0);
          Hashtbl.replace scope_ix r.id x; x in
  (* CSS Scoping's :host, :host(...) and ::slotted(...): a shadow tree's
     rules for its host and for the elements assigned to its slots (their
     declarations before the outer tree's: for normal ones, the outer wins) *)
  let extras = Hashtbl.create 4 in
  let extras_for (r : Dom.node) =
    Mutex.protect scope_lock @@ fun () ->
    match Hashtbl.find_opt extras r.id with
    | Some x -> x
    | None ->
      let t0 = !prof_clock () in
      let host = ref [] and slotted = ref [] in
      let split cvs =
        let rec go cur acc = function
          | [] -> List.rev (List.rev cur :: acc)
          | Tok Comma :: rest -> go [] (List.rev cur :: acc) rest
          | c :: rest -> go (c :: cur) acc rest in
        List.map Css.trim (go [] [] cvs) in
      let texts = ref [] in
      Dom.iter (fun e -> if Dom.is_html e "style" then texts := Dom.text_content e :: !texts) r;
      List.iter (fun text ->
            List.iter (function
                | Css.Style { prelude; decls } ->
                  let decls = valid_decls decls in
                  List.iter (fun sel ->
                      match List.rev (List.filter (fun c -> c <> Tok Whitespace) sel) with
                      | [ Tok (Ident h); Tok Colon ] when String.lowercase_ascii h = "host" -> host := (None, decls) :: !host
                      | [ Func ("host", args); Tok Colon ] -> host := (Some args, decls) :: !host
                      | Func ("slotted", args) :: Tok Colon :: Tok Colon :: before ->
                        slotted := (List.rev before, args, decls) :: !slotted
                      | _ -> ()) (split prelude)
                | _ -> ()) (Css.parse_stylesheet text)) (List.rev !texts @ shadow_adopted r);
      let x = (List.rev !host, List.rev !slotted) in
      incr p_extras_n; p_extras_t := !p_extras_t +. (!prof_clock () -. t0);
      Hashtbl.replace extras r.id x; x in
  let matches args (n : Dom.node) = match Selector.parse_list args with Some sels -> Selector.any sels n | None -> false in
  let scoped_decls (n : Dom.node) =
    if not scoped then []
    else
      (* its own shadow tree's :host rules *)
      let host_decls = match n.shadow with
        | Some r -> List.concat_map (fun (args, d) -> match args with
            | None -> d | Some a -> if matches a n then d else []) (fst (extras_for r))
        | None -> [] in
      (* its slot's tree's ::slotted rules *)
      let slotted_decls = match n.parent with
        | Some { shadow = Some r; _ } ->
          (match Nodes.find_slot n with
           | Some slot ->
             List.concat_map (fun (before, args, d) ->
                 if matches args n && (before = [] || matches before slot) then d else []) (snd (extras_for r))
           | None -> [])
        | _ -> [] in
      host_decls @ slotted_decls in
  (* a large tree walked in parts (Par): the walk stops at subtrees of a
     slice of it (by their elements), walked then in the worker domains,
     each part with the state the walk had there (its parent's styles, the
     ancestors' filter, the changes' marks); siblings together *)
  ph "setup";
  let sizes = Hashtbl.create 1024 in
  let total =
    if Par.workers () = 0 || !profiling || skip then 0
    else begin
      let seen = ref 0 and starts = ref [] in
      Nodes.flat_walk doc
        ~enter:(fun n -> (match n.kind with Element _ -> starts := !seen :: !starts; incr seen | _ -> ()); true)
        ~leave:(fun n -> match n.kind, !starts with
            | Element _, s :: rest -> starts := rest; Hashtbl.replace sizes n.id (!seen - s)
            | _ -> ());
      !seen
    end in
  let limit = if total >= !par_min then max 32 (total / (4 * (Par.workers () + 1))) else 0 in
  (* a visited link's colours: the cascade again, :visited matching
     instead of :link (its colours only kept, apart); within it, the colour
     its descendants inherit *)
  (* the visited colours worked out, by the rules a link matches (both
     ways) and its parent's colour: links styled alike share them (3000
     links restyled took a third longer without) *)
  let vmemo : ((int * int) list * (int * int) list * int * int, _ Smap.t * vis option) Hashtbl.t = Hashtbl.create 16
  and vmemo_lock = Mutex.create () in
  let visited_colours ~filter ~ix ~sd ~rules (n : Dom.node) (s : t) (parent : t) ~is_root =
    let rgbs a = Array.map (fun c -> if Argb.is_none c then -1 else Argb.rgb c) a in
    if Selector.is_link n && !Nodes.link_visited n then begin
      (* (the rules matched again: only those :link or :visited sit in;
         the declarations kept: the colours) *)
      Domain.DLS.set Nodes.visited_mode true;
      let again = Fun.protect ~finally:(fun () -> Domain.DLS.set Nodes.visited_mode false)
          (fun () -> List.filter (fun r -> r.pseudo = None && may_match filter r && Selector.matches r.sel n) ix.linkish) in
      let ids l = List.sort compare (List.map (fun r -> (r.sheet, r.order)) l) in
      let key = if sd = [] && Dom.attr n "style" = None then Some (ids rules, ids again, parent.color, parent.color_a) else None in
      let known = match key with
        | Some k -> (match Mutex.protect vmemo_lock (fun () -> Hashtbl.find_opt vmemo k) with
            | Some (c, v) when c == s.custom -> Some v
            | _ -> None)
        | None -> None in
      match known with
      | Some v -> s.vis <- v
      | None ->
        let colour (d : Css.decl) =
          d.name = "color" || d.name = "background" || d.name = "background-color"
          || (String.starts_with ~prefix:"border" d.name
              && not (List.exists (fun x -> String.ends_with ~suffix:x d.name) [ "-radius"; "-width"; "-style"; "-collapse"; "-spacing" ])
              && not (String.starts_with ~prefix:"border-image" d.name)) in
        let colours rules = List.filter colour (sd @ decls_of ix n rules) in
        (* (each property's last declaration: the one that wins) *)
        let winners ds =
          let rec go seen acc = function
            | [] -> acc
            | (d : Css.decl) :: r -> if List.mem d.name seen then go seen acc r else go (d.name :: seen) (d :: acc) r in
          go [] [] (List.rev ds) in
        let vds = colours (List.filter (fun r -> not (List.memq r ix.linkish)) rules @ again) in
        let same = try List.for_all2 ( == ) (winners vds) (winners (colours rules)) with Invalid_argument _ -> false in
        let v =
          if same then None
          else begin
            (* (its own style the base, its colours as its parent's: only
               they are cascaded again) *)
            let base = copy s in
            base.color <- parent.color; base.color_a <- parent.color_a; base.background <- Argb.transparent;
            Array.fill base.border_color 0 4 Argb.none;
            let v = cascade ~base ~is_root parent vds in
            Some { v_color = v.color; v_bg = Argb.rgb v.background; v_border = rgbs v.border_color }
          end in
        Option.iter (fun k -> Mutex.protect vmemo_lock (fun () -> Hashtbl.replace vmemo k (s.custom, v))) key;
        s.vis <- v
    end else (match parent.vis with
        | Some pv when s.color = parent.color ->
          s.vis <- Some { v_color = pv.v_color; v_bg = Argb.rgb s.background; v_border = rgbs s.border_color }
        | _ -> ()) in
  let size (n : Dom.node) = Option.value (Hashtbl.find_opt sizes n.id) ~default:max_int in
  (* [marks]: what each element entered added to [dirty_depth] (taken
     away as it is left; a kept subtree below an own root's: its depth
     until then, set to 0 inside), whether it is a root of more than own
     declarations ([hard_depth], those above: below them no element kept) *)
  let walker ~forking ~copied ~stack0 ~filter ~marks0 ~depth0 ~hard0 ~active0 ~table ~pseudos =
  let stack = ref stack0 and marks = ref marks0 and dirty_depth = ref depth0 and hard_depth = ref hard0 and active = ref active0 in
  let kept_n = ref 0 and computed_n = ref 0 and groups = ref [] and forked = ref None and skipped = ref None in
  let touched = ref [] in
  (* (the entered elements' slots in the filter, taken away as they are left) *)
  let slots_in = ref [] in
  let filter_in n = let sl = element_slots n in filter_slots_add filter sl 1; slots_in := sl :: !slots_in in
  (* (a recheck's style, found changed: the element's, not made again) *)
  let fresh_for = ref None in
  let enter (n : Dom.node) =
    match n.kind with
    | Element _ when skip && !dirty_depth = 0 && not (Hashtbl.mem hot n.id)
                     && (match !active with (_, a) :: _ -> List.for_all (fun ts -> not ts.ts_other) a | [] -> true) ->
      (* (its subtree as it was: its styles in the copied table) *)
      skipped := Some n;
      false
    | Element _ when forking && size n <= limit ->
      let sz = size n in
      (match !groups with
       | g :: _ when g.g_stack == !stack && g.g_size + sz <= limit -> g.g_nodes <- n :: g.g_nodes; g.g_size <- g.g_size + sz
       | _ -> groups := { g_nodes = [ n ]; g_size = sz; g_stack = !stack; g_filter = Bytes.copy filter;
                          g_marks = !marks; g_depth = !dirty_depth; g_hard = !hard_depth; g_active = !active } :: !groups);
      forked := Some n;
      false
    | Element _ ->
      (* (an element new since: its subtree's styles all made) *)
      (* (0: none; 1: an own root; 2: a root of more, or new) *)
      let root_kind = match prev with
        | Some ((ps : styles), roots, _) ->
          if not (ST.mem ps.table n.id) then 2
          else if Hashtbl.mem roots n.id then (if Hashtbl.mem own_t n.id then 1 else 2)
          else 0
        | None -> 0 in
      (* (below own roots alone, or one: its style compared, its subtree
         kept if the same; not one animated, its kept style that of a time) *)
      let soft = !hard_depth = 0 && (root_kind = 1 || (root_kind = 0 && !dirty_depth > 0)) in
      let shown = ref false in
      (* (a change's target, its style found changed: below it, as below an
         own root, an element whose style comes out the same keeps its
         subtree's; those the change's rules may match there are targets
         themselves. YouTube's: a class put on an element, each result's
         renderer targeted, a changed one's ~25 elements below all made
         again) *)
      let target_changed = ref false in
      let is_dirty = root_kind = 2 || (root_kind = 1 && not soft) in
      (* a targeted subtree: its elements of the rules' subjects' keys *)
      let above = match !active with (_, a) :: _ -> a | [] -> [] in
      let all_targets = match Hashtbl.find_opt targeted n.id with
        | None | Some [] -> above
        | Some tg -> List.map tsplit_for tg @ above in
      active := (all_targets != above, all_targets) :: !active;
      let is_target, remake = if all_targets = [] then (false, false) else begin
          (* (its names, each looked up in its kind's table) *)
          let has tb = ts_hit tb n in
          let keys = lazy (("t:" ^ String.lowercase_ascii (Dom.name n))
                           :: (match Dom.attr n "id" with Some i -> [ "i:" ^ i ] | None -> [])
                           @ List.map (fun c -> "c:" ^ c) (Dom.classes n)
                           @ List.map (fun (a : Dom.attr) -> "a:" ^ String.lowercase_ascii a.name) (Dom.attrs n)) in
          (List.exists (fun ts -> has ts.ts_keys || (ts.ts_other && List.exists (Hashtbl.mem ts.ts_table) (Lazy.force keys))) all_targets,
           (* (a ::before's or ::after's rule names it: made again) *)
           List.exists (fun ts -> has ts.ts_remake
                                  || (ts.ts_other && List.exists (fun k -> Hashtbl.mem ts.ts_table ("!" ^ k)) (Lazy.force keys))) all_targets)
        end in
      (* an element :has() may restyle (or a change's targets): its own style again, compared *)
      let own_remake = Hashtbl.length remake_own > 0 && Hashtbl.mem remake_own n.id in
      let is_dirty =
        is_dirty || remake || own_remake
        || ((soft || (!dirty_depth = 0 && (is_target || Hashtbl.mem recheck n.id)))
            && (match prev with
                | Some ((ps : styles), _, _) ->
                  (match ST.find_opt ps.table n.id with
                   (* (animated: made again; its ::before's or ::after's
                      animations too, made with it: Wikipedia's pulsating
                      dot, kept with its element, stayed at its first frame) *)
                   | Some old when soft && (old.a_names <> [] || Mutex.protect anim_lock (fun () ->
                       Hashtbl.mem trans_running n.id || (!script_n > 0 && Hashtbl.mem script_anims n.id)
                       || Hashtbl.mem anim_starts (Dom.generated_id n "before")
                       || Hashtbl.mem anim_starts (Dom.generated_id n "after"))) -> true
                   | Some old ->
                     let qr = if !profiling then !prof_clock () else 0. in
                     let w0 = if !profiling then Gc.minor_words () else 0. in
                     let parent = List.hd !stack in
                     let sd = scoped_decls n and nix = index_for n in
                     let rules = matched_rules ~filter nix n in
                     let decls = sd @ decls_of nix n rules in
                     let is_root = match n.parent with Some { kind = Document _; _ } -> true | _ -> false in
                     (* (blockified as the walk's own cascade is: a flex
                        item's style else differed from its kept one at each
                        recheck, its subtree all made again; YouTube's
                        page, 700 elements, at each change :has() rechecks) *)
                     let fresh = cascade ~item:true ~is_root parent decls in
                     if in_closed_details n then fresh.display <- None_;
                     visited_colours ~filter ~ix:nix ~sd ~rules n fresh parent ~is_root;
                     let r = not (same_style old fresh) in
                     (* (changed, and nothing the element's own cascade
                        would add: no animation, no transition, no state of
                        either under its id, no script's: its style that
                        one. YouTube's player, a custom property set in its
                        style attribute: its ~600 elements below each
                        rechecked, changed, then made again) *)
                     if r && fresh.a_names = []
                        && (fresh.t_props = [] || (List.for_all (fun d -> d <= 0.) fresh.t_durs
                                                   && List.for_all (fun d -> d <= 0.) fresh.t_delays))
                        && (!anim_state_n = 0 && !script_n = 0
                            || Mutex.protect anim_lock (fun () ->
                                not (Hashtbl.mem anim_starts n.id || Hashtbl.mem trans_seen n.id
                                     || Hashtbl.mem trans_running n.id || Hashtbl.mem running n.id
                                     || Hashtbl.mem script_anims n.id)))
                     then fresh_for := Some (n, fresh);
                     (* (shown or hidden now: its subtree's animations to
                        start or end, all of it made again) *)
                     if (old.display = None_) <> (fresh.display = None_) then shown := true;
                     if r && not soft && not (Hashtbl.mem hard_check n.id)
                        && ((is_target && not (Hashtbl.mem recheck n.id)) || Hashtbl.mem own_check n.id) then target_changed := true;
                     (* (ARIADNE_DEBUG: those found changed, and where: a few) *)
                     if r && List.length !last_recheck_diffs < 6 then begin
                       let ra = Obj.repr old and rb = Obj.repr fresh in
                       let rec first i = if i >= Obj.size ra then -1
                         else if (try Obj.field ra i = Obj.field rb i with Invalid_argument _ -> true) then first (i + 1) else i in
                       last_recheck_diffs := Printf.sprintf "%s.%s field %d" (Dom.name n)
                           (match Dom.attr n "class" with Some c -> String.sub c 0 (min 30 (String.length c)) | None -> "")
                           (first 0) :: !last_recheck_diffs
                     end;
                     if !profiling then begin
                       incr p_recheck_n; p_recheck_t := !p_recheck_t +. (!prof_clock () -. qr);
                       p_recheck_w := !p_recheck_w +. (Gc.minor_words () -. w0)
                     end;
                     r
                   | None -> true)
                | None -> false)) in
      let mark =
        if soft && not is_dirty && !dirty_depth > 0 then begin
          let d = !dirty_depth in dirty_depth := 0; (-d, false)
        end
        else if is_dirty then begin
          incr dirty_depth;
          let hard = not (soft || ((!target_changed || own_remake) && not remake)) || !shown in if hard then incr hard_depth; (1, hard)
        end
        else (0, false) in
      marks := mark :: !marks;
      let kept = match prev with
        | Some ((ps : styles), _, _) when !dirty_depth = 0 -> ST.find_opt ps.table n.id
        | _ -> None in
      begin match kept with
      | Some s ->
        (* not changed: its style, its pseudo-elements' as they were *)
        incr kept_n;
        (* (the tables the last ones' copies: there already) *)
        if not copied then ST.replace table n.id s;
        (match prev with
         | Some (ps, _, _) when not copied ->
           List.iter (fun w ->
               Option.iter (SP.replace pseudos (n.id, w)) (SP.find_opt ps.pseudos (n.id, w));
               (* (its box's style too: an animation's sweep looks there) *)
               let g = Dom.generated_id n w in
               Option.iter (ST.replace table g) (ST.find_opt ps.table g))
             [ "before"; "after" ]
         | _ -> ());
        (match n.parent with Some { kind = Document _; _ } -> root_fs := s.font_size | _ -> ());
        stack := s :: !stack;
        filter_in n;
        s.display <> None_
      | None ->
      incr computed_n;
      if !computed_n <= 2000 then touched := n :: !touched;
      let parent = List.hd !stack in
      let prof = !profiling in
      let q0 = if prof then !prof_clock () else 0. in
      let s, decls, q1 = match !fresh_for with
        | Some (f, s) when f == n -> fresh_for := None; (s, [], q0)
        | _ ->
          let sd = scoped_decls n and nix = index_for n in
          let rules = matched_rules ~filter nix n in
          let decls = sd @ decls_of nix n rules in
          let q1 = if prof then !prof_clock () else 0. in
          let is_root = match n.parent with Some { kind = Document _; _ } -> true | _ -> false in
          let s = cascade ~node:n ~is_root parent decls in
          if in_closed_details n then s.display <- None_;
          visited_colours ~filter ~ix:nix ~sd ~rules n s parent ~is_root;
          (s, decls, q1) in
      (* (in the top layer, a fullscreen element: blockified, contents a
         block's; CSS Position 4) *)
      if s.display = Contents && Nodes.is_fullscreen n then s.display <- Block;
      if prof then begin
        let q2 = !prof_clock () in
        p_match := !p_match +. (q1 -. q0); p_cascade := !p_cascade +. (q2 -. q1);
        p_decls := !p_decls + List.length decls
      end;
      ST.replace table n.id s;
      (* (the copied table: what a fresh one would not hold, out, its
         pseudo-elements' as they were, a hidden subtree's styles) *)
      if skip then begin
        SP.remove pseudos (n.id, "before"); SP.remove pseudos (n.id, "after");
        if s.display = None_ then
          Nodes.flat_walk n ~enter:(fun x -> if x != n then begin
              ST.remove table x.id; SP.remove pseudos (x.id, "before"); SP.remove pseudos (x.id, "after") end;
              true) ~leave:(fun _ -> ())
      end;
      (* its ::before and ::after *)
      let qp = if prof then !prof_clock () else 0. in
      if has_pseudo && s.display <> None_ then
        List.iter (fun which ->
            match declarations_for ~filter ~pseudo:which pix n with
            | [] -> ()
            | pdecls ->
              (* (a flex or grid container's: its items, blockified) *)
              let ps = cascade ~pseudo_of:(n, which) ~item:true ~is_root:false s pdecls in
              match Option.bind ps.content (content_text n) with
              | Some text when ps.display <> None_ ->
                SP.replace pseudos (n.id, which) (ps, text);
                (* (its box's style, here: the layout's domains only read) *)
                ST.replace table (Dom.generated_id n which) ps
              | _ -> ()) [ "before"; "after" ];
      (* (a pseudo-element gone or not shown: its animations end with the
         sweep below, its style not in the table) *)
      if prof then p_pseudo_t := !p_pseudo_t +. (!prof_clock () -. qp);
      stack := s :: !stack;
      filter_in n;
      s.display <> None_
      end
    | Document _ | Fragment -> true
    | _ -> false in
  let leave (n : Dom.node) =
    match n.kind with
    | Element _ when (match !forked with Some f -> f == n | None -> false) -> forked := None
    | Element _ when (match !skipped with Some f -> f == n | None -> false) -> skipped := None
    | Element _ ->
      stack := List.tl !stack;
      (match !slots_in with sl :: rest -> filter_slots_add filter sl (-1); slots_in := rest | [] -> filter_add filter n (-1));
      (match !active with _ :: rest -> active := rest | [] -> ());
      (match !marks with
       | (d, hard) :: rest -> marks := rest; dirty_depth := !dirty_depth - d; if hard then decr hard_depth
       | [] -> ())
    | _ -> () in
  (enter, leave, kept_n, computed_n, groups, touched) in
  (* the flat tree: a shadow host's shadow tree, a slot's assigned nodes *)
  let enter, leave, kept_n, computed_n, groups, touched =
    walker ~forking:(limit > 0) ~copied:skip ~stack0:[ root_style ] ~filter:(new_filter ()) ~marks0:[] ~depth0:0 ~hard0:0 ~active0:[]
      ~table ~pseudos in
  ph "sizes";
  Selector.with_has_memo (fun () -> Nodes.flat_walk ~enter ~leave doc);
  ph "walk";
  (* the parts left, in the worker domains *)
  let parts = Par.map (fun g ->
      let t = ST.create (g.g_size + 16) and p = SP.create 16 in
      let enter, leave, kept, computed, _, tl =
        walker ~forking:false ~copied:false ~stack0:g.g_stack ~filter:g.g_filter ~marks0:g.g_marks ~depth0:g.g_depth ~hard0:g.g_hard
          ~active0:g.g_active ~table:t ~pseudos:p in
      Selector.with_has_memo (fun () -> List.iter (Nodes.flat_walk ~enter ~leave) (List.rev g.g_nodes));
      (t, p, !kept, !computed, !tl)) (List.rev !groups) in
  List.iter (fun (t, p, k, c, tl) ->
      ST.iter (ST.replace table) t; SP.iter (SP.replace pseudos) p;
      kept_n := !kept_n + k; computed_n := !computed_n + c; touched := List.rev_append tl !touched) parts;
  ph "parts";
  (* animations and transitions of elements not displayed now, cancelled
     (CSS Animations 1 §3: display: none on an element or an ancestor ends
     its animations; shown again, they start anew): the walk does not
     enter a display: none subtree, so nothing else ends them, and the
     window restyled and painted for them some 20 times a second (YouTube's
     hidden loading spinner, four animations). An element with no style
     now (under a display: none, or out of the document): its transitions'
     state too. One display: none itself keeps its display's transition
     alone (display transitioned from none, allow-discrete: CSS
     Transitions 2; its other properties' end, none start).
     Those of scripts (element.animate) are theirs to end; an element of
     theirs out of the document, or under a display: none, is not restyled
     for them meanwhile (it is again once it is back, styled anew:
     script_animate): the page was laid out at each of their steps for as
     long as it was open (mynos-3a9g.89.7; seen on Bluesky, six times a
     second, no animation in its document) *)
  if Hashtbl.length running > 0 then begin
    let rec connected (x : Dom.node) = match x.parent with
      | Some p -> connected p
      | None -> x == doc || (match x.host with Some h -> connected h | None -> false) in
    (* (k: its id, or its ::before's or ::after's, whose style is under it) *)
    let state k (n : Dom.node) =
      if not (connected n) then `Gone
      else match ST.find_opt table k with
        | Some st when st.display <> None_ -> `Shown
        | Some _ -> `None_itself
        | None -> `Gone in
    let ended = Hashtbl.fold (fun k n acc -> match state k n with `Shown -> acc | st -> (k, n, st) :: acc) running [] in
    if ended <> [] then
      Mutex.protect anim_lock (fun () ->
          List.iter (fun (k, (n : Dom.node), st) ->
              (* (its animations, its transitions not done: cancelled, CSS
                 Animations 2 and Transitions 2: their events at it,
                 out of the document as it may be) *)
              let now = !clock () in
              Option.iter (fun l -> cancel_animations n k l ~now) (Hashtbl.find_opt anim_starts k);
              (match Hashtbl.find_opt trans_running k with
               | Some l when k >= 0 ->
                 cancel_transitions n (if st = `Gone then l else List.filter (fun (p, _, _, _, _, _) -> p <> "display") l) ~now
               | _ -> ());
              Hashtbl.remove anim_starts k; Hashtbl.remove anim_info k;
              if Hashtbl.length css_holds > 0 then
                Hashtbl.filter_map_inplace (fun (id, _, _) h -> if id = k then None else Some h) css_holds;
              if Hashtbl.length anim_phases > 0 then
                Hashtbl.filter_map_inplace (fun (id, _, _) v -> if id = k then None else Some v) anim_phases;
              if st = `Gone then (Hashtbl.remove trans_running k; Hashtbl.remove trans_seen k)
              else begin
                (* (display: none itself: display's own transition alone) *)
                let keep l = List.filter (fun x -> fst x = "display") l in
                let keep_r l = List.filter (fun (p, _, _, _, _, _) -> p = "display") l in
                (match Hashtbl.find_opt trans_seen k with
                 | Some l -> (match keep l with [] -> Hashtbl.remove trans_seen k | l -> Hashtbl.replace trans_seen k l)
                 | None -> ());
                (match Hashtbl.find_opt trans_running k with
                 | Some l -> (match keep_r l with [] -> Hashtbl.remove trans_running k | l -> Hashtbl.replace trans_running k l)
                 | None -> ())
              end;
              if (st = `Gone || not (Hashtbl.mem script_anims k)) && not (Hashtbl.mem trans_running k) then
                Hashtbl.remove running k) ended;
          anim_state_n := Hashtbl.length anim_starts + Hashtbl.length trans_seen + Hashtbl.length trans_running)
  end;
  last_counts := (!kept_n, !computed_n);
  last_parts := List.length parts;
  let rules = List.fold_left (fun a (sh : sheet) -> a + List.length sh.rules) 0 sheets in
  last_profile := Printf.sprintf "indexes %.0f ms; shadow trees' indexes %d, %.0f ms; their :host/::slotted %d, %.0f ms; \
                                  %d rules, %d for any element; %d selector tests; matching %.0f ms, \
                                  values %.0f ms (%d declarations); rechecked %d, %.0f ms; pseudo-elements %.0f ms; \
                                  all %.0f ms; words %.0fk (rechecks %.0fk)"
      (p_index *. 1000.) !p_scope_n (!p_scope_t *. 1000.) !p_extras_n (!p_extras_t *. 1000.)
      rules (List.length ix.any) !p_tests (!p_match *. 1000.) (!p_cascade *. 1000.) !p_decls
      !p_recheck_n (!p_recheck_t *. 1000.) (!p_pseudo_t *. 1000.)
      ((!prof_clock () -. p_t0) *. 1000.) ((Gc.minor_words () -. p_w0) /. 1000.) (!p_recheck_w /. 1000.);
  ph "end";
  let touched_back = match prev with
    | Some ((ps : styles), _, _) when !computed_n <= 2000 ->
      (* (each older one's: its list and this restyle's, while short) *)
      let older = (match ps.touched with Some x -> [ x ] | None -> []) @ ps.touched_back in
      List.filteri (fun i _ -> i < 6)
        (List.filter_map (fun (g, l) -> if List.length l + !computed_n <= 2000 then Some (g, List.rev_append !touched l) else None) older)
    | _ -> [] in
  let touched = match prev with
    | Some ((ps : styles), _, _) when !computed_n <= 2000 -> Some (ps.gen, !touched)
    | _ -> None in
  let full_n = match prev with
    | Some ((ps : styles), _, _) when skip -> ps.full_n
    | _ -> ST.length table in
  { table; pseudos; boxes = Hashtbl.create 1; root = root_style; stamp; gen = 1 + Atomic.fetch_and_add styles_gen 1; touched; touched_back; full_n; vgen }

(* ---- the style sheets of a document: <style> and <link rel=stylesheet> ---- *)

type source =
  | Inline_sheet of string * string option   (* a <style>'s text, media *)
  | Linked of string * string option         (* a <link>'s href, media *)
  | Linked_text of string * string option * string
  (* a <link>'s sheet as a script changed it (CSSOM): href, media, its text *)


(* a link's sheet source, if it is a stylesheet link (as [sources] has it) *)
let sources_of_link (n : Dom.node) =
  match Dom.attr n "rel", Dom.attr n "href" with
  | Some rel, Some href ->
    let rels = String.split_on_char ' ' (String.lowercase_ascii rel) in
    if List.mem "stylesheet" rels && not (List.mem "alternate" rels) && Dom.attr n "disabled" = None then
      let over = Mutex.protect overrides_lock (fun () -> Hashtbl.find_opt overrides n.Dom.id) in
      [ (match over with
          | Some (was, now) when was = href -> Linked_text (href, Dom.attr n "media", now)
          | _ -> Linked (href, Dom.attr n "media")) ]
    else []
  | _ -> []

(* a <style>'s sheet: its text (a script's CSSOM edits' if it is the
   one they were made to) *)
let source_of_style (n : Dom.node) =
  let t = Dom.text_content n in
  let over = Mutex.protect overrides_lock (fun () -> Hashtbl.find_opt overrides n.Dom.id) in
  Inline_sheet ((match over with Some (was, now) when was = t -> now | _ -> t), Dom.attr n "media")

(* (by document: the changes that may change its sheets then
   (Dom.sheet_changes), the sources; walking the whole tree for them at
   each restyle took 1.3 ms of radio24's frames) *)
let sources_memo : (int, int * source list) Hashtbl.t = Hashtbl.create 4
let sources_lock = Mutex.create ()
let rec sources (doc : Dom.node) =
  let stamp = Atomic.get Dom.sheet_changes in
  match Mutex.protect sources_lock (fun () -> Hashtbl.find_opt sources_memo doc.id) with
  | Some (st, r) when st = stamp -> r
  | _ ->
    let r = sources_walk doc in
    Mutex.protect sources_lock (fun () ->
        if Hashtbl.length sources_memo > 64 then Hashtbl.reset sources_memo;
        Hashtbl.replace sources_memo doc.id (stamp, r));
    r
and sources_walk (doc : Dom.node) =
  let out = ref [] in
  Dom.iter (fun n ->
      if Dom.is_html n "style" then out := source_of_style n :: !out
      else if Dom.is_html n "link" then out := List.rev_append (sources_of_link n) !out) doc;
  let extra = Mutex.protect overrides_lock (fun () -> Option.value (Hashtbl.find_opt adopted doc.id) ~default:[]) in
  List.rev !out @ List.map (fun t -> Inline_sheet (t, None)) extra

(* a closed page's: its nodes' and documents' entries in the tables above
   gone (Nodes.forget) *)
let () = Nodes.forget_also := (fun mine ->
    let drop t = Hashtbl.filter_map_inplace (fun id v -> if mine id then None else Some v) t
    and drop3 t = Hashtbl.filter_map_inplace (fun (id, _, _) v -> if mine id then None else Some v) t in
    Mutex.protect anim_lock (fun () ->
        drop display_anims; drop display_run;
        drop animating; drop sampled; drop waiting; drop anim_starts; drop anim_info; drop trans_seen; drop trans_running; drop script_anims;
        drop doc_keyframes; drop3 anim_phases; drop3 css_holds; drop3 anim_serials;
        let events = List.filter (fun ((n : Dom.node), _, _, _, _) -> not (mine n.id)) (List.of_seq (Queue.to_seq anim_events)) in
        Queue.clear anim_events; List.iter (fun e -> Queue.push e anim_events) events;
        script_n := Hashtbl.length script_anims;
        anim_state_n := Hashtbl.length anim_starts + Hashtbl.length trans_seen + Hashtbl.length trans_running);
    Mutex.protect overrides_lock (fun () -> drop overrides; drop override_rules; drop adopted);
    Mutex.protect faces_lock (fun () -> drop faces_by_scope);
    Mutex.protect sources_lock (fun () -> drop sources_memo);
    (* (its documents' matched-properties caches: their sheets and up to
       4096 elements' styles each, kept for good: Ariadne's live data from
       ~250 to ~970 MB in an hour of sites in one tab, mynos-mmew) *)
    Mutex.protect mpc_lock (fun () -> drop mpc_states)) :: !Nodes.forget_also
