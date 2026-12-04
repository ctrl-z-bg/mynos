(* WebVTT (W3C, WebVTT: The Web Video Text Tracks Format): a file's
   parsing (6.1: its signature, its blocks: regions, style sheets, cues,
   each cue's timings and settings, 6.3) and a cue's text's (6.4: its
   tokenizer and tree, with HTML's character references). Ariadne's text
   tracks (the prelude's TextTrack, VTTCue, VTTRegion) are made from what
   these give: [file] for a track element's resource, [cue_text] for
   getCueAsHTML() and the cues' display. *)

type region = {
  rid : string;
  width : float;
  lines : int;
  anchor : float * float;          (* the region anchor, its viewport anchor *)
  viewport : float * float;
  scroll_up : bool;
}

type cue = {
  id : string;
  start : float;
  stop : float;
  text : string;
  region : int;                    (* the region's place in [regions] (all
                                      those met: one with an id met again
                                      later is dropped from the file's, not
                                      from its cues'), or -1 *)
  vertical : string;               (* "", "rl", "lr" *)
  snap : bool;                     (* snap-to-lines *)
  line : float option;             (* None: auto *)
  line_align : string;             (* start, center, end *)
  position : float option;         (* None: auto *)
  position_align : string;         (* line-left, center, line-right, auto *)
  size : float;
  align : string;                  (* start, center, end, left, right *)
}

type file = {
  regions : region list;           (* every region block, in order *)
  kept : bool list;                (* each region still the file's *)
  styles : string list;
  cues : cue list;
}

let default_region = { rid = ""; width = 100.; lines = 3; anchor = (0., 100.); viewport = (0., 100.); scroll_up = false }

let is_digit c = c >= '0' && c <= '9'
let is_space c = c = ' ' || c = '\t' || c = '\n' || c = '\012' || c = '\r'

(* the input as the parser takes it: NUL a U+FFFD, CR LF and CR a LF *)
let normalize s =
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let i = ref 0 in
  while !i < n do
    (match s.[!i] with
     | '\000' -> Buffer.add_string b "\xEF\xBF\xBD"
     | '\r' -> Buffer.add_char b '\n'; if !i + 1 < n && s.[!i + 1] = '\n' then incr i
     | c -> Buffer.add_char b c);
    incr i
  done;
  Buffer.contents b

(* ---- timestamps (6.3: collect a WebVTT timestamp) ---- *)

(* from s at !pos: the time in seconds, the position moved past it *)
let timestamp s pos =
  let n = String.length s in
  let digits () =
    let st = !pos in
    while !pos < n && is_digit s.[!pos] do incr pos done;
    String.sub s st (!pos - st) in
  let num d = (* (a long run of digits: as large as it is, not an overflow) *)
    String.fold_left (fun a c -> a *. 10. +. float (Char.code c - 48)) 0. d in
  if !pos >= n || not (is_digit s.[!pos]) then None
  else begin
    let d1 = digits () in
    let v1 = num d1 in
    let hours = String.length d1 <> 2 || v1 > 59. in
    if !pos >= n || s.[!pos] <> ':' then None
    else begin
      incr pos;
      let d2 = digits () in
      if String.length d2 <> 2 then None
      else
        let v2 = num d2 in
        let three =
          if hours || (!pos < n && s.[!pos] = ':') then begin
            if !pos >= n || s.[!pos] <> ':' then None
            else begin
              incr pos;
              let d3 = digits () in
              if String.length d3 <> 2 then None else Some (v1, v2, num d3)
            end
          end else Some (0., v1, v2) in
        match three with
        | None -> None
        | Some (h, m, sec) ->
          if !pos >= n || s.[!pos] <> '.' then None
          else begin
            incr pos;
            let d4 = digits () in
            if String.length d4 <> 3 then None
            else if m > 59. || sec > 59. then None
            else Some (h *. 3600. +. m *. 60. +. sec +. num d4 /. 1000.)
          end
    end
  end

(* a timestamp as WebVTT writes it: hours (two digits at least), minutes,
   seconds, milliseconds *)
let timestamp_string t =
  let ms = Float.to_int (Float.round (t *. 1000.)) in
  Printf.sprintf "%02d:%02d:%02d.%03d" (ms / 3600000) (ms / 60000 mod 60) (ms / 1000 mod 60) (ms mod 1000)

(* ---- settings ---- *)

let split_spaces s =
  List.filter (( <> ) "") (String.split_on_char ' '
    (String.map (fun c -> if is_space c then ' ' else c) s))

(* name:value (the first colon, neither first nor last) *)
let setting s =
  match String.index_opt s ':' with
  | Some i when i > 0 && i < String.length s - 1 -> Some (String.sub s 0 i, String.sub s (i + 1) (String.length s - i - 1))
  | _ -> None

(* a WebVTT percentage: digits, perhaps a dot and digits, "%"; 0 to 100 *)
let percentage s =
  let n = String.length s in
  if n < 2 || s.[n - 1] <> '%' then None
  else
    let body = String.sub s 0 (n - 1) in
    let ok = match String.index_opt body '.' with
      | None -> body <> "" && String.for_all is_digit body
      | Some i ->
        let a = String.sub body 0 i and b = String.sub body (i + 1) (String.length body - i - 1) in
        a <> "" && b <> "" && String.for_all is_digit a && String.for_all is_digit b in
    if not ok then None
    else match float_of_string_opt body with
      | Some v when v >= 0. && v <= 100. -> Some v
      | _ -> None

let split_comma v =
  match String.index_opt v ',' with
  | Some i -> (String.sub v 0 i, Some (String.sub v (i + 1) (String.length v - i - 1)))
  | None -> (v, None)

(* a cue's settings (6.3), over its defaults; [regions]: those so far *)
let cue_settings (regions : region array) c rest =
  List.fold_left (fun c tok ->
      match setting tok with
      | None -> c
      | Some (name, value) ->
        match name with
        | "region" ->
          let r = ref (-1) in
          Array.iteri (fun i (x : region) -> if x.rid = value then r := i) regions;
          { c with region = !r }
        | "vertical" ->
          let c = match value with "rl" | "lr" -> { c with vertical = value } | _ -> c in
          if c.vertical <> "" then { c with region = -1 } else c
        | "line" ->
          let linepos, linealign = split_comma value in
          if not (String.exists is_digit linepos) then c
          else begin
            let number =
              if linepos.[String.length linepos - 1] = '%' then
                Option.map (fun v -> (v, true)) (percentage linepos)
              else if not (String.for_all (fun ch -> is_digit ch || ch = '-' || ch = '.') linepos) then None
              else if String.exists (fun ch -> ch = '-') (String.sub linepos 1 (String.length linepos - 1)) then None
              else
                let dots = String.fold_left (fun a ch -> if ch = '.' then a + 1 else a) 0 linepos in
                if dots > 1 then None
                else
                  let bad_dot = match String.index_opt linepos '.' with
                    | Some i -> i = 0 || i = String.length linepos - 1
                                || not (is_digit linepos.[i - 1]) || not (is_digit linepos.[i + 1])
                    | None -> false in
                  if bad_dot then None
                  (* (-0 as 0) *)
                  else match float_of_string_opt linepos with
                    | Some v when Float.is_finite v -> Some (v +. 0., false)
                    | _ -> None (* (too large: not a number here) *) in
            let align = match linealign with
              | None -> Some None
              | Some ("start" | "center" | "end" as a) -> Some (Some a)
              | Some _ -> None in
            match number, align with
            | Some (v, pct), Some a ->
              { c with line = Some v; snap = not pct; line_align = Option.value a ~default:c.line_align; region = -1 }
            | _ -> c
          end
        | "position" ->
          let colpos, colalign = split_comma value in
          (match percentage colpos with
           | None -> c
           | Some v ->
             match colalign with
             | None -> { c with position = Some v }
             | Some ("line-left" | "center" | "line-right" as a) -> { c with position = Some v; position_align = a }
             | Some _ -> c)
        | "size" ->
          (match percentage value with
           | Some v -> { c with size = v; region = (if v <> 100. then -1 else c.region) }
           | None -> c)
        | "align" ->
          (match value with
           | "start" | "center" | "end" | "left" | "right" -> { c with align = value }
           | _ -> c)
        | _ -> c) c (split_spaces rest)

(* a cue's timings and settings (6.3) from its line *)
let timings regions line =
  let pos = ref 0 and n = String.length line in
  let skip () = while !pos < n && is_space line.[!pos] do incr pos done in
  skip ();
  match timestamp line pos with
  | None -> None
  | Some start ->
    skip ();
    if !pos + 3 > n || String.sub line !pos 3 <> "-->" then None
    else begin
      pos := !pos + 3;
      skip ();
      match timestamp line pos with
      | None -> None
      | Some stop ->
        let c = { id = ""; start; stop; text = ""; region = -1; vertical = ""; snap = true; line = None;
                  line_align = "start"; position = None; position_align = "auto"; size = 100.; align = "center" } in
        Some (cue_settings regions c (String.sub line !pos (n - !pos)))
    end

(* a region's settings (6.2's, from its block's text) *)
let region_settings text =
  List.fold_left (fun r tok ->
      match setting tok with
      | None -> r
      | Some (name, value) ->
        match name with
        | "id" -> { r with rid = value }
        | "width" -> (match percentage value with Some v -> { r with width = v } | None -> r)
        | "lines" ->
          if value <> "" && String.for_all is_digit value then
            { r with lines = (match int_of_string_opt value with Some v -> v | None -> max_int) }
          else r
        | "regionanchor" | "viewportanchor" ->
          (match split_comma value with
           | x, Some y ->
             (match percentage x, percentage y with
              | Some x, Some y -> if name = "regionanchor" then { r with anchor = (x, y) } else { r with viewport = (x, y) }
              | _ -> r)
           | _, None -> r)
        | "scroll" -> if value = "up" then { r with scroll_up = true } else r
        | _ -> r) default_region (split_spaces text)

(* ---- the file (6.1) ---- *)

type block = Cue of cue | Style of string | Region of region | Nothing

let starts_with_blank_rest s prefix =
  String.starts_with ~prefix s
  && String.for_all is_space (String.sub s (String.length prefix) (String.length s - String.length prefix))

let contains s sub =
  let n = String.length s and k = String.length sub in
  let rec go i = i + k <= n && (String.sub s i k = sub || go (i + 1)) in
  go 0

(* the file, or None: not WebVTT (its signature) *)
let file input =
  let s = normalize input in
  let n = String.length s in
  let pos = ref 0 in
  let line () =
    let st = !pos in
    while !pos < n && s.[!pos] <> '\n' do incr pos done;
    String.sub s st (!pos - st) in
  let skip_lfs () = while !pos < n && s.[!pos] = '\n' do incr pos done in
  (* (a byte order mark first: not the signature's) *)
  if n >= 3 && String.sub s 0 3 = "\xEF\xBB\xBF" then pos := 3;
  if n - !pos < 6 || String.sub s !pos 6 <> "WEBVTT"
     || (n - !pos > 6 && not (List.mem s.[!pos + 6] [ ' '; '\t'; '\n' ])) then None
  else begin
    pos := !pos + 6;
    ignore (line ());
    let regions = ref [] in                 (* all, newest first *)
    let kept = Hashtbl.create 4 in          (* index: still the file's *)
    let styles = ref [] and cues = ref [] in
    let seen_cue = ref false in
    let region_array () = Array.of_list (List.rev !regions) in
    (* collect a WebVTT block *)
    let block in_header =
      let count = ref 0 and prev = ref !pos in
      let buffer = Buffer.create 64 in
      let seen_eof = ref false and seen_arrow = ref false in
      let cue = ref None and style = ref false and region = ref false in
      let stop = ref false in
      while not !stop do
        let l = line () in
        incr count;
        if !pos >= n then seen_eof := true else incr pos;
        if contains l "-->" then begin
          if (not in_header) && (!count = 1 || (!count = 2 && not !seen_arrow)) then begin
            seen_arrow := true;
            prev := !pos;
            (match timings (region_array ()) l with
             | Some c -> cue := Some { c with id = Buffer.contents buffer }; seen_cue := true
             | None -> cue := None);
            Buffer.clear buffer
          end else begin pos := !prev; stop := true end
        end
        else if l = "" then stop := true
        else begin
          if (not in_header) && !count = 2 then begin
            let b = Buffer.contents buffer in
            if (not !seen_cue) && starts_with_blank_rest b "STYLE" then (style := true; Buffer.clear buffer)
            else if (not !seen_cue) && starts_with_blank_rest b "REGION" then (region := true; Buffer.clear buffer)
          end;
          if Buffer.length buffer > 0 then Buffer.add_char buffer '\n';
          Buffer.add_string buffer l;
          prev := !pos
        end;
        if !seen_eof then stop := true
      done;
      match !cue with
      | Some c -> Cue { c with text = Buffer.contents buffer }
      | None ->
        if !style then Style (Buffer.contents buffer)
        else if !region then Region (region_settings (Buffer.contents buffer))
        else Nothing in
    if !pos < n then begin
      (* (the signature's line's end; then the header) *)
      if s.[!pos] = '\n' then incr pos;
      ignore (block true);
      skip_lfs ();
      while !pos < n do
        (match block false with
         | Cue c -> cues := c :: !cues
         | Style t -> styles := t :: !styles
         | Region r ->
           (* (one of the same id before it: the file's no more) *)
           List.iteri (fun i (x : region) -> if x.rid = r.rid then Hashtbl.remove kept (List.length !regions - 1 - i)) !regions;
           Hashtbl.replace kept (List.length !regions) ();
           regions := r :: !regions
         | Nothing -> ());
        skip_lfs ()
      done
    end;
    let regions = List.rev !regions in
    Some { regions; kept = List.mapi (fun i _ -> Hashtbl.mem kept i) regions;
           styles = List.rev !styles; cues = List.rev !cues }
  end

(* ---- a cue's text (6.4) ---- *)

type node =
  | Text of string
  | Element of { tag : string; classes : string list; annotation : string; lang : string; children : node list }
  | Timestamp of float

type token =
  | T_string of string
  | T_start of string * string list * string
  | T_end of string
  | T_timestamp of string

(* HTML's named character references (made when first needed) *)
let entities = lazy (
  let h = Hashtbl.create 4096 in
  List.iter (fun (k, v) -> Hashtbl.replace h k v) Entities_data.all;
  h)
let max_entity = lazy (List.fold_left (fun m (k, _) -> max m (String.length k)) 0 Entities_data.all)

(* windows-1252's characters for numeric references 0x80 to 0x9F *)
let c1 = [| 0x20AC; 0x81; 0x201A; 0x0192; 0x201E; 0x2026; 0x2020; 0x2021; 0x02C6; 0x2030; 0x0160; 0x2039; 0x0152;
            0x8D; 0x017D; 0x8F; 0x90; 0x2018; 0x2019; 0x201C; 0x201D; 0x2022; 0x2013; 0x2014; 0x02DC; 0x2122;
            0x0161; 0x203A; 0x0153; 0x9D; 0x017E; 0x0178 |]

let add_code b c =
  if c >= 0 && c <= 0x10FFFF && Uchar.is_valid c then Buffer.add_utf_8_uchar b (Uchar.of_int c)
  else Buffer.add_utf_8_uchar b Uchar.rep

(* an HTML character reference at s.[i] (past its "&"): its characters
   added to b and the position after it, or None (the "&" stays) *)
let char_ref s i b =
  let n = String.length s in
  let is_alnum c = is_digit c || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') in
  if i >= n then None
  else if s.[i] = '#' then begin
    let hex = i + 1 < n && (s.[i + 1] = 'x' || s.[i + 1] = 'X') in
    let st = if hex then i + 2 else i + 1 in
    let is_d c = if hex then is_digit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') else is_digit c in
    let j = ref st and v = ref 0 in
    while !j < n && is_d s.[!j] do
      let d = match s.[!j] with
        | '0' .. '9' as c -> Char.code c - 48
        | 'a' .. 'f' as c -> Char.code c - 87
        | c -> Char.code c - 55 in
      v := min 0x110000 (!v * (if hex then 16 else 10) + d);
      incr j
    done;
    if !j = st then None
    else begin
      let j = if !j < n && s.[!j] = ';' then !j + 1 else !j in
      let c = !v in
      let c = if c = 0 || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF) then 0xFFFD
        else if c >= 0x80 && c <= 0x9F then c1.(c - 0x80) else c in
      add_code b c;
      Some j
    end
  end
  else if not (is_alnum s.[i]) then None
  else begin
    let run = ref i in
    while !run < n && is_alnum s.[!run] do incr run done;
    let longest = !run - i + (if !run < n && s.[!run] = ';' then 1 else 0) in
    let rec find k =
      if k = 0 then None
      else if Hashtbl.mem (Lazy.force entities) (String.sub s i k) then Some k
      else find (k - 1) in
    match find (min longest (Lazy.force max_entity)) with
    | Some k -> Array.iter (add_code b) (Hashtbl.find (Lazy.force entities) (String.sub s i k)); Some (i + k)
    | None -> None
  end

(* the tokenizer: the tokens of s *)
let tokens s =
  let n = String.length s in
  let pos = ref 0 in
  let out = ref [] in
  let ws c = c = '\t' || c = '\n' || c = '\012' || c = ' ' in
  let annotation_of b =
    String.concat " " (List.filter (( <> ) "") (String.split_on_char ' '
      (String.map (fun c -> if ws c || c = '\r' then ' ' else c) (Buffer.contents b)))) in
  while !pos < n do
    let result = Buffer.create 16 in
    if s.[!pos] <> '<' then begin
      (* data: up to a "<" *)
      while !pos < n && s.[!pos] <> '<' do
        if s.[!pos] = '&' then
          (match char_ref s (!pos + 1) result with
           | Some j -> pos := j
           | None -> Buffer.add_char result '&'; incr pos)
        else (Buffer.add_char result s.[!pos]; incr pos)
      done;
      out := T_string (Buffer.contents result) :: !out
    end else begin
      incr pos;
      let classes = ref [] and buffer = Buffer.create 16 in
      let start ann = out := T_start (Buffer.contents result, List.rev !classes, ann) :: !out in
      let annotation () =
        (* start tag annotation *)
        let fin = ref false in
        while not !fin do
          if !pos >= n then (start (annotation_of buffer); fin := true)
          else match s.[!pos] with
            | '&' ->
              (match char_ref s (!pos + 1) buffer with
               | Some j -> pos := j
               | None -> Buffer.add_char buffer '&'; incr pos)
            | '>' -> incr pos; start (annotation_of buffer); fin := true
            | c -> Buffer.add_char buffer c; incr pos
        done in
      let rec class_state () =
        if !pos >= n then (classes := Buffer.contents buffer :: !classes; start "")
        else match s.[!pos] with
          | '\t' | '\012' | ' ' -> classes := Buffer.contents buffer :: !classes; Buffer.clear buffer; incr pos; annotation ()
          | '\n' -> classes := Buffer.contents buffer :: !classes; Buffer.clear buffer; Buffer.add_char buffer '\n'; incr pos; annotation ()
          | '.' -> classes := Buffer.contents buffer :: !classes; Buffer.clear buffer; incr pos; class_state ()
          | '>' -> incr pos; classes := Buffer.contents buffer :: !classes; start ""
          | c -> Buffer.add_char buffer c; incr pos; class_state () in
      let rec start_state () =
        if !pos >= n then start ""
        else match s.[!pos] with
          | '\t' | '\012' | ' ' -> incr pos; annotation ()
          | '\n' -> Buffer.add_char buffer '\n'; incr pos; annotation ()
          | '.' -> incr pos; class_state ()
          | '>' -> incr pos; start ""
          | c -> Buffer.add_char result c; incr pos; start_state () in
      let rec until_gt k =
        if !pos >= n then k (Buffer.contents result)
        else if s.[!pos] = '>' then (incr pos; k (Buffer.contents result))
        else (Buffer.add_char result s.[!pos]; incr pos; until_gt k) in
      (* tag state *)
      if !pos >= n then start ""
      else match s.[!pos] with
        | '\t' | '\012' | ' ' -> incr pos; annotation ()
        | '\n' -> Buffer.add_char buffer '\n'; incr pos; annotation ()
        | '.' -> incr pos; class_state ()
        | '/' -> incr pos; until_gt (fun r -> out := T_end r :: !out)
        | c when is_digit c -> until_gt (fun r -> out := T_timestamp r :: !out)
        | '>' -> incr pos; start ""
        | _ -> start_state ()
    end
  done;
  (* (the tokenizer runs once at least: an empty text, an empty string) *)
  if n = 0 then [ T_string "" ] else List.rev !out

(* the tree (the WebVTT cue text parsing rules); [lang]: the track's
   language, if any (the language stack's first) *)
let cue_text ?(lang = "") s =
  (* (a stack of open elements: tag, classes, annotation, language, the
     children so far, newest first) *)
  let stack = ref [ ("", [], "", lang, ref []) ] in
  let add node = let (_, _, _, _, kids) = List.hd !stack in kids := node :: !kids in
  let close () =
    match !stack with
    | (tag, classes, annotation, l, kids) :: (rest :: _ as tl) ->
      ignore rest;
      stack := tl;
      add (Element { tag; classes; annotation; lang = l; children = List.rev !kids })
    | _ -> () in
  let current () = let (tag, _, _, _, _) = List.hd !stack in tag in
  let parent_tag () = match !stack with _ :: (t, _, _, _, _) :: _ -> t | _ -> "" in
  List.iter (function
      | T_string t -> add (Text t)
      | T_start (name, classes, annotation) ->
        let cur_lang = let (_, _, _, l, _) = List.hd !stack in l in
        (match name with
         | "c" | "i" | "b" | "u" | "ruby" | "v" ->
           stack := (name, classes, annotation, cur_lang, ref []) :: !stack
         | "rt" when current () = "ruby" ->
           stack := (name, classes, annotation, cur_lang, ref []) :: !stack
         | "lang" ->
           stack := (name, classes, annotation, annotation, ref []) :: !stack
         | _ -> ())
      | T_end name ->
        if name <> "" && name = current () then close ()
        else if name = "ruby" && current () = "rt" && parent_tag () = "ruby" then (close (); close ())
      | T_timestamp v ->
        let pos = ref 0 in
        (match timestamp v pos with
         | Some t when !pos = String.length v -> add (Timestamp t)
         | _ -> ())) (tokens s);
  while List.length !stack > 1 do close () done;
  let (_, _, _, _, kids) = List.hd !stack in
  List.rev !kids

(* a cue's text as the prelude builds it: "T" text, "E" tag classes
   annotation language (its children, then "/"), "P" a timestamp *)
let rec flatten acc = function
  | Text t -> "T" :: t :: acc
  | Timestamp t -> "P" :: timestamp_string t :: acc
  | Element { tag; classes; annotation; lang; children } ->
    "E" :: tag :: String.concat " " classes :: annotation :: lang
    :: List.fold_right (fun c acc -> flatten acc c) children ("/" :: acc)

let cue_text_flat ?lang s = List.fold_right (fun c acc -> flatten acc c) (cue_text ?lang s) []

(* a file as the prelude makes it: "R" (each region: kept, id, width,
   lines, its anchors, scroll), "S" (a style sheet), "C" (each cue: id,
   start, end, text, region, vertical, snap, line, line align, position,
   position align, size, align); "X": not WebVTT *)
let file_flat input =
  match file input with
  | None -> [ "X" ]
  | Some f ->
    let num v = Printf.sprintf "%.17g" v in
    let regions = List.concat (List.map2 (fun (r : region) k ->
        [ "R"; (if k then "1" else "0"); r.rid; num r.width; string_of_int r.lines; num (fst r.anchor);
          num (snd r.anchor); num (fst r.viewport); num (snd r.viewport); (if r.scroll_up then "up" else "") ])
        f.regions f.kept) in
    let styles = List.concat_map (fun t -> [ "S"; t ]) f.styles in
    let cues = List.concat_map (fun c ->
        [ "C"; c.id; num c.start; num c.stop; c.text; string_of_int c.region; c.vertical; (if c.snap then "1" else "0");
          (match c.line with Some v -> num v | None -> "auto"); c.line_align;
          (match c.position with Some v -> num v | None -> "auto"); c.position_align; num c.size; c.align ]) f.cues in
    regions @ styles @ cues
