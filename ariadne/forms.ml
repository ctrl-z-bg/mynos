(* Forms without JavaScript (the HTML Standard, 4.10): what a control is,
   its state, what it shows, and a form's submission. The state lives in
   the DOM (a text field's value attribute, checked, an option's
   selected), so that the layout and the painters read it as they read the
   rest; the window changes it. No input or output here. *)

type kind =
  | Field of { password : bool }      (* a line of text: text, search, email, url... *)
  | Area                              (* textarea *)
  | Check                             (* checkbox *)
  | Radio
  | Button of { submit : bool; reset : bool }
  | Select
  | Chooser                           (* a file input: its button, its files' names *)
  | Not_control

let attr n k = Dom.attr n k

(* the characters of a UTF-8 string *)
let utf8_length s =
  let n = ref 0 in
  String.iter (fun c -> if Char.code c land 0xC0 <> 0x80 then incr n) s;
  !n

let input_type n = String.lowercase_ascii (String.trim (Option.value (attr n "type") ~default:"text"))

let kind (n : Dom.node) =
  if Dom.is_html n "input" then
    match input_type n with
    | "image" -> Button { submit = true; reset = false }
    | "file" -> Chooser
    | "hidden" | "range" | "color" -> Not_control
    | "checkbox" -> Check
    | "radio" -> Radio
    | "submit" -> Button { submit = true; reset = false }
    | "reset" -> Button { submit = false; reset = true }
    | "button" -> Button { submit = false; reset = false }
    | "password" -> Field { password = true }
    | _ -> Field { password = false }
  else if Dom.is_html n "textarea" then Area
  else if Dom.is_html n "select" then Select
  else if Dom.is_html n "button" then
    match String.lowercase_ascii (Option.value (attr n "type") ~default:"submit") with
    | "reset" -> Button { submit = false; reset = true }
    | "button" -> Button { submit = false; reset = false }
    | _ -> Button { submit = true; reset = false }
  else Not_control

let disabled n = attr n "disabled" <> None

(* ---- the state, in the DOM ---- *)

let set_attr (n : Dom.node) k v =
  let others = List.filter (fun (a : Dom.attr) -> a.name <> k) (Dom.attrs n) in
  Dom.set_attrs n (match v with
      | Some v -> others @ [ { Dom.name = k; value = v; ans = Dom.No_ns } ]
      | None -> others)

(* the HTML Standard's value modes, by input type *)
type mode = Mode_value | Mode_default | Mode_default_on | Mode_filename

let known_types = [ "hidden"; "text"; "search"; "tel"; "url"; "email"; "password"; "date"; "month"; "week"; "time";
                    "datetime-local"; "number"; "range"; "color"; "checkbox"; "radio"; "file"; "submit"; "image";
                    "reset"; "button" ]

(* an input's type, as its IDL type says (an unknown one: text) *)
let type_of n = let t = input_type n in if List.mem t known_types then t else "text"

let value_mode n = match type_of n with
  | "hidden" | "submit" | "image" | "reset" | "button" -> Mode_default
  | "checkbox" | "radio" -> Mode_default_on
  | "file" -> Mode_filename
  | _ -> Mode_value

let strip_newlines v = String.concat "" (String.split_on_char '\n' (String.concat "" (String.split_on_char '\r' v)))
let is_digits s = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s
let valid_float s =
  (* the HTML Standard's valid floating-point number *)
  let n = String.length s in
  n > 0 && (let i = ref 0 in
            if s.[0] = '-' then incr i;
            let st = !i in
            while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do incr i done;
            let int_digits = !i - st in
            let frac_ok =
              if !i < n && s.[!i] = '.' then (incr i; let f = !i in while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do incr i done; !i > f)
              else true in
            let exp_ok =
              if !i < n && (s.[!i] = 'e' || s.[!i] = 'E') then begin
                incr i; if !i < n && (s.[!i] = '+' || s.[!i] = '-') then incr i;
                let e = !i in while !i < n && s.[!i] >= '0' && s.[!i] <= '9' do incr i done; !i > e
              end else true in
            (int_digits > 0 || (st < n && s.[st] = '.')) && frac_ok && exp_ok && !i = n)

(* the HTML Standard's dates and times (2.3.5): valid strings *)
let leap y = (y mod 4 = 0 && y mod 100 <> 0) || y mod 400 = 0
let days_in y m = match m with 2 -> if leap y then 29 else 28 | 4 | 6 | 9 | 11 -> 30 | _ -> 31
let year_ok y = String.length y >= 4 && is_digits y && int_of_string_opt y <> None && int_of_string y > 0
let two_digits x lo hi = String.length x = 2 && is_digits x && int_of_string x >= lo && int_of_string x <= hi
let valid_date v = match String.split_on_char '-' v with
  | [ y; m; d ] -> year_ok y && two_digits m 1 12 && two_digits d 1 (days_in (int_of_string y) (int_of_string m))
  | _ -> false
let valid_month v = match String.split_on_char '-' v with
  | [ y; m ] -> year_ok y && two_digits m 1 12
  | _ -> false
(* the day of the week (0: Sunday) of a date (Zeller's congruence, Gregorian) *)
let weekday y m d =
  let y, m = if m < 3 then (y - 1, m + 12) else (y, m) in
  let k = y mod 100 and j = y / 100 in
  let h = (d + (13 * (m + 1)) / 5 + k + k / 4 + j / 4 + 5 * j) mod 7 in
  (h + 6) mod 7
let weeks_in y = let jan1 = weekday y 1 1 in if jan1 = 4 || (leap y && jan1 = 3) then 53 else 52
let valid_week v = match String.split_on_char '-' v with
  | [ y; w ] when year_ok y && String.length w = 3 && w.[0] = 'W' ->
    let w = String.sub w 1 2 in two_digits w 1 (weeks_in (int_of_string y))
  | _ -> false
(* a valid time string: Some (h, m, s, frac digits) *)
let parse_time v = match String.split_on_char ':' v with
  | [ h; m ] when two_digits h 0 23 && two_digits m 0 59 -> Some (h, m, "00", "")
  | [ h; m; sec ] when two_digits h 0 23 && two_digits m 0 59 ->
    (match String.split_on_char '.' sec with
     | [ s2 ] when two_digits s2 0 59 -> Some (h, m, s2, "")
     | [ s2; f ] when two_digits s2 0 59 && is_digits f && String.length f <= 3 -> Some (h, m, s2, f)
     | _ -> None)
  | _ -> None
(* its shortest form (seconds, a fraction, only if not zero) *)
let shortest_time (h, m, sec, f) =
  let f = let r = ref (String.length f) in while !r > 0 && f.[!r - 1] = '0' do decr r done; String.sub f 0 !r in
  if f <> "" then Printf.sprintf "%s:%s:%s.%s" h m sec f
  else if sec <> "00" then Printf.sprintf "%s:%s:%s" h m sec
  else Printf.sprintf "%s:%s" h m

(* the value sanitization algorithms *)
let sanitize n v =
  let trim s = String.trim s in
  match type_of n with
  | "text" | "search" | "tel" | "password" -> strip_newlines v
  | "url" -> trim (strip_newlines v)
  | "email" ->
    let v = strip_newlines v in
    if attr n "multiple" <> None then String.concat "," (List.map trim (String.split_on_char ',' v)) else trim v
  | "number" -> if valid_float v then v else ""
  | "range" ->
    let num s d = match float_of_string_opt s with Some f -> f | None -> d in
    let mn = num (Option.value (attr n "min") ~default:"0") 0. and mx = num (Option.value (attr n "max") ~default:"100") 100. in
    let mx = if mx < mn then mn else mx in
    let f = if valid_float v then float_of_string v else mn +. (mx -. mn) /. 2. in
    let f = Float.max mn (Float.min mx f) in
    if Float.is_integer f then Printf.sprintf "%.0f" f else Printf.sprintf "%g" f
  | "color" ->
    if String.length v = 7 && v.[0] = '#'
       && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) (String.sub v 1 6)
    then String.lowercase_ascii v else "#000000"
  | "date" -> if valid_date v then v else ""
  | "month" -> if valid_month v then v else ""
  | "week" -> if valid_week v then v else ""
  | "time" -> if parse_time v <> None then v else ""
  | "datetime-local" ->
    (* a valid local date and time: its normalized form (T, the shortest time) *)
    let cut = match String.index_opt v 'T', String.index_opt v ' ' with
      | Some i, _ | None, Some i -> Some i
      | None, None -> None in
    (match cut with
     | Some i ->
       let d = String.sub v 0 i and t = String.sub v (i + 1) (String.length v - i - 1) in
       (match valid_date d, parse_time t with
        | true, Some tm -> d ^ "T" ^ shortest_time tm
        | _ -> "")
     | None -> "")
  | _ -> v

(* a textarea's rows as shown: its hard lines, each wrapped at [width]
   when [wrap] (CSS Text's pre-wrap, a textarea's: a row breaks after a
   space or tab, the spaces at its end hanging; a word wider than a row
   broken where it reaches the edge, as overflow-wrap: break-word breaks
   it, the HTML Standard's soft wrapping); each row its byte offset in
   [text] and its text (mynos-3a9g.47); a row breaks after a hyphen too *)
let area_rows (font : Fonts.font) ~wrap ~width text =
  let rows = ref [] in
  let row_end s pos =
    let len = String.length s in
    let rec go i w last =
      if i >= len then len
      else begin
        let j = ref (i + 1) in
        while !j < len && Char.code s.[!j] land 0xC0 = 0x80 do incr j done;
        let c = String.sub s i (!j - i) in
        if c = " " || c = "\t" then go !j (w + Fonts.width font c) (Some !j)
        else
          let w' = w + Fonts.width font c in
          if w' > width && i > pos then (match last with Some b -> b | None -> i)
          (* (after a hyphen, not before a digit: a break, UAX #14's) *)
          else if c = "-" && !j < len && not (s.[!j] >= '0' && s.[!j] <= '9') && w' <= width then go !j w' (Some !j)
          else go !j w' last
      end in
    go pos 0 None in
  let start = ref 0 in
  List.iter (fun line ->
      let len = String.length line in
      if not wrap || width <= 0 || len = 0 then rows := (!start, line) :: !rows
      else begin
        let pos = ref 0 in
        while !pos < len do
          let e = row_end line !pos in
          rows := (!start + !pos, String.sub line !pos (e - !pos)) :: !rows;
          pos := e
        done
      end;
      start := !start + len + 1) (String.split_on_char '\n' text);
  List.rev !rows

(* a textarea's API value: its newlines LF *)
let lf v =
  let b = Buffer.create (String.length v) in
  let n = String.length v in
  let i = ref 0 in
  while !i < n do
    (if v.[!i] = '\r' then (Buffer.add_char b '\n'; if !i + 1 < n && v.[!i + 1] = '\n' then incr i) else Buffer.add_char b v.[!i]);
    incr i
  done;
  Buffer.contents b

(* a control's value (the IDL's): a textarea's raw value (its text until
   dirty), an input's by its value mode, a select's chosen option's *)
let rec value (n : Dom.node) =
  if Dom.is_html n "textarea" then
    (match Hashtbl.find_opt Nodes.dirty_value n.id with Some v -> v | None -> lf (Dom.text_content n))
  else if Dom.is_html n "select" then (match selected n with Some o -> option_value o | None -> "")
  else if Dom.is_html n "input" then
    match value_mode n with
    | Mode_value -> (match Hashtbl.find_opt Nodes.dirty_value n.id with Some v -> v | None -> sanitize n (Option.value (attr n "value") ~default:""))
    | Mode_default -> Option.value (attr n "value") ~default:""
    | Mode_default_on -> Option.value (attr n "value") ~default:"on"
    (* (a file input's: its first file's name, as the HTML Standard has
       it, under C:\fakepath\) *)
    | Mode_filename -> (match Hashtbl.find_opt Nodes.chosen_files n.id with
        | Some (c :: _) -> "C:\\fakepath\\" ^ c.Nodes.cname
        | _ -> "")
  else Option.value (attr n "value") ~default:""

(* setting it: the value (dirty, sanitized); default modes set the attribute *)
and set_value (n : Dom.node) v =
  Hashtbl.remove Nodes.field_text n.id;
  if Dom.is_html n "textarea" then Hashtbl.replace Nodes.dirty_value n.id (lf v)
  else if Dom.is_html n "select" then begin
    (* the first option of that value chosen; none: none *)
    let found = ref false in
    List.iter (fun o ->
        let pick = not !found && option_value o = v in
        if pick then found := true;
        Hashtbl.replace Nodes.dirty_selected o.Dom.id pick) (options n)
  end
  else if Dom.is_html n "input" then
    match value_mode n with
    | Mode_value -> Hashtbl.replace Nodes.dirty_value n.id (sanitize n v)
    | Mode_default | Mode_default_on -> set_attr n "value" (Some v)
    (* (a file input's: only emptied, its files gone) *)
    | Mode_filename -> if v = "" then (Hashtbl.remove Nodes.chosen_files n.id; incr Nodes.chosen_gen)
  else set_attr n "value" (Some v)

(* a text control's text, as the user edits it: an input's typed text
   (Nodes.field_text) where its value is other, else its value *)
and text (n : Dom.node) =
  match Hashtbl.find_opt Nodes.field_text n.id with Some t -> t | None -> value n

(* the user's edit: the text, and its value sanitized from it *)
and set_text (n : Dom.node) t =
  if Dom.is_html n "input" && value_mode n = Mode_value then begin
    let t = strip_newlines t in
    let v = sanitize n t in
    Hashtbl.replace Nodes.dirty_value n.id v;
    if v <> t then Hashtbl.replace Nodes.field_text n.id t else Hashtbl.remove Nodes.field_text n.id
  end else set_value n t

and checked n = Nodes.checkedness n
and set_checked (n : Dom.node) b = Hashtbl.replace Nodes.dirty_checked n.id b

(* a select's options (in its optgroups too), in order *)
and options (sel : Dom.node) =
  let out = ref [] in
  Dom.walk ~leave:ignore sel ~enter:(fun o ->
      if Dom.is_html o "option" then (out := o :: !out; false) else true);
  List.rev !out

and option_label o = String.trim (Text.collapse (Dom.text_content o))
and option_value o = match attr o "value" with Some v -> v | None -> option_label o

(* the chosen option (a single select's): the last one selected, else the
   first one not disabled *)
and selected sel =
  let opts = options sel in
  match List.rev (List.filter Nodes.selectedness opts) with
  | o :: _ -> Some o
  | [] -> List.find_opt (fun o -> attr o "disabled" = None) opts

(* an option chosen (a single select's: the others not) *)
(* ---- a text control's selection (Nodes.field_sel): within its value,
   at characters' starts; as the window edits it, a caret (where keys go,
   the selection's focus) and an anchor (where it started) ---- *)
let rec char_start v b =
  if b <= 0 then 0 else if b >= String.length v then String.length v
  else if Char.code v.[b] land 0xC0 = 0x80 then char_start v (b - 1) else b
let selection (n : Dom.node) =
  let v = text n in
  let s, e, d = Option.value (Hashtbl.find_opt Nodes.field_sel n.id) ~default:(0, 0, 0) in
  let e = char_start v e in
  (char_start v (min s e), e, d)
let set_selection (n : Dom.node) s e d = Hashtbl.replace Nodes.field_sel n.id (s, e, d)
let caret n = let s, e, d = selection n in if d = 2 then s else e
let anchor n = let s, e, d = selection n in if d = 2 then e else s
let select_range n ~anchor ~caret =
  if caret < anchor then set_selection n caret anchor 2
  else set_selection n anchor caret (if caret = anchor then 0 else 1)
let collapse n c = set_selection n c c 0

let select sel (o : Dom.node) =
  if attr sel "multiple" <> None then Hashtbl.replace Nodes.dirty_selected o.id true
  else List.iter (fun (p : Dom.node) -> Hashtbl.replace Nodes.dirty_selected p.id (p == o)) (options sel)

let set_selected (o : Dom.node) b =
  let rec up (x : Dom.node) = match x.parent with Some p when Dom.is_html p "select" -> Some p | Some p -> up p | None -> None in
  match up o with
  | Some sel when b -> select sel o
  | _ -> Hashtbl.replace Nodes.dirty_selected o.id b

(* the HTML Standard's type change steps: the value carried from the old
   value mode to the new one, then sanitized for the new type *)
let type_changed (n : Dom.node) ~old_mode ~old_value =
  Hashtbl.remove Nodes.field_text n.id;
  let dirty = Hashtbl.mem Nodes.dirty_value n.id in
  match old_mode, value_mode n with
  | Mode_value, (Mode_default | Mode_default_on) ->
    Hashtbl.remove Nodes.dirty_value n.id;
    if old_value <> "" then set_attr n "value" (Some old_value)
  | Mode_value, Mode_value -> if dirty then Hashtbl.replace Nodes.dirty_value n.id (sanitize n old_value)
  | _, (Mode_value | Mode_filename) -> Hashtbl.remove Nodes.dirty_value n.id
  | _ -> ()

(* the reset algorithm: a control's dirty state dropped *)
let reset_control (n : Dom.node) =
  Hashtbl.remove Nodes.dirty_value n.id;
  Hashtbl.remove Nodes.field_text n.id;
  if Hashtbl.mem Nodes.chosen_files n.id then (Hashtbl.remove Nodes.chosen_files n.id; incr Nodes.chosen_gen);
  (* (the selection kept, within the value's text: past a shorter one,
     at its end) *)
  Hashtbl.remove Nodes.dirty_checked n.id;
  if Dom.is_html n "select" then List.iter (fun (o : Dom.node) -> Hashtbl.remove Nodes.dirty_selected o.id) (options n)

(* ---- the form ---- *)

(* its form: the form attribute's (an id), else the nearest form ancestor *)
(* the HTML Standard's form-associated elements: listed ones (the form's
   elements), and img *)
let listed (n : Dom.node) =
  List.exists (fun k -> Dom.is_html n k) [ "button"; "fieldset"; "input"; "object"; "output"; "select"; "textarea" ]
  || Hashtbl.mem Nodes.face n.id



(* an element's form owner: its form attribute's form (the first element
   of that id in its tree, if a form; none else), its parser's form (the
   form element pointer's, while in the same tree), its nearest form *)
let form_of (n : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let nearest () =
    let rec up (x : Dom.node) = match x.parent with
      | Some p when Dom.is_html p "form" -> Some p
      | Some p -> up p
      | None -> None in
    up n in
  match (if listed n then attr n "form" else None) with
  | Some id ->
    let r = root n in
    let connected = match r.kind with Dom.Document _ -> true | _ -> r.host <> None in
    if connected then
      match Dom.find (fun x -> (match x.kind with Dom.Element _ -> true | _ -> false) && attr x "id" = Some id) r with
      | Some f when Dom.is_html f "form" -> Some f
      | _ -> None
    else nearest ()
  | None ->
    match Hashtbl.find_opt Nodes.parser_form n.id with
    | Some f when root f == root n -> Some f
    | _ -> nearest ()

(* the form's listed elements (form.elements: not image buttons), and its
   names (its listed elements' ids and names, then its imgs'), in tree
   order *)
let listed_elements (form : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let out = ref [] in
  Dom.walk ~leave:ignore (root form) ~enter:(fun n ->
      if listed n && not (Dom.is_html n "input" && input_type n = "image")
         && (match form_of n with Some f -> f == form | None -> false) then out := n :: !out;
      true);
  List.rev !out

(* the submittable ones, image buttons too (the entry list's) *)
let submittable_elements (form : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let out = ref [] in
  Dom.walk ~leave:ignore (root form) ~enter:(fun n ->
      if listed n && not (Dom.is_html n "fieldset" || Dom.is_html n "output" || Dom.is_html n "object")
         && (match form_of n with Some f -> f == form | None -> false) then out := n :: !out;
      true);
  List.rev !out

let form_imgs (form : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let out = ref [] in
  Dom.walk ~leave:ignore (root form) ~enter:(fun n ->
      if Dom.is_html n "img" && (match form_of n with Some f -> f == form | None -> false) then out := n :: !out;
      true);
  List.rev !out

(* the form's controls, in document order (those outside it with
   form="its id" too) *)
let controls (form : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let out = ref [] in
  Dom.walk ~leave:ignore (root form) ~enter:(fun n ->
      if kind n <> Not_control && (match form_of n with Some f -> f == form | None -> false) then
        out := n :: !out;
      true);
  List.rev !out

(* a radio's group: the same name, in the same form (or none) *)
let group (n : Dom.node) =
  match attr n "name" with
  | None | Some "" -> [ n ]
  | Some name ->
    let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
    let f = form_of n in
    let out = ref [] in
    Dom.walk ~leave:ignore (root n) ~enter:(fun x ->
        if kind x = Radio && attr x "name" = Some name
           && (match form_of x, f with Some a, Some b -> a == b | None, None -> true | _ -> false) then
          out := x :: !out;
        true);
    List.rev !out

(* a click on a check box or a radio button *)
let toggle n =
  match kind n with
  | Check -> set_checked n (not (checked n))
  | Radio -> List.iter (fun r -> set_checked r (r == n)) (group n)
  | _ -> ()

(* ---- what a control shows ---- *)

type shown = {
  text : string;            (* its text: a value, a placeholder, a button's label *)
  placeholder : bool;       (* the text is the placeholder (greyed) *)
  centred : bool;           (* a button's *)
  mark : [ `None | `Check | `Dot ];
}

let shown (n : Dom.node) =
  let plain text = { text; placeholder = false; centred = false; mark = `None } in
  match kind n with
  | Field { password } ->
    let v = text n in
    (* (a date's or time's empty field, without a placeholder: the form
       to type, as a hint) *)
    let hint () = match attr n "placeholder" with
      | Some p -> p
      | None -> (match type_of n with
          | "date" -> "yyyy-mm-dd" | "month" -> "yyyy-mm" | "week" -> "yyyy-Www" | "time" -> "hh:mm"
          | "datetime-local" -> "yyyy-mm-ddThh:mm" | _ -> "") in
    if v = "" then { (plain (hint ())) with placeholder = true }
    else if password then plain (String.concat "" (List.init (utf8_length v) (fun _ -> "\xe2\x80\xa2")))
    else plain v
  | Area ->
    let v = value n in
    if v = "" then { (plain (Option.value (attr n "placeholder") ~default:"")) with placeholder = true }
    else plain v
  | Check -> { (plain "") with mark = (if checked n then `Check else `None) }
  | Radio -> { (plain "") with mark = (if checked n then `Dot else `None) }
  | Button _ ->
    let label =
      if Dom.is_html n "button" then String.trim (Text.collapse (Dom.text_content n))
      else match attr n "value" with
        | Some v -> v
        | None -> (match kind n with
            | Button { reset = true; _ } -> "Reset"
            | Button { submit = true; _ } -> if input_type n = "image" then Option.value (attr n "alt") ~default:"Submit" else "Submit"
            | _ -> "") in
    { (plain label) with centred = true }
  | Select -> plain (match selected n with Some o -> option_label o | None -> "")   (* the painter adds an arrow *)
  (* (a file input: its button's label; the painter adds its files' names,
     chosen_label) *)
  | Chooser -> plain (if attr n "multiple" <> None then "Choose files" else "Choose file")
  | Not_control -> plain ""

(* ---- submitting ---- *)

(* application/x-www-form-urlencoded *)
let urlencode s =
  let b = Buffer.create (String.length s) in
  String.iter (fun c -> match c with
      | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '*' | '-' | '.' | '_' -> Buffer.add_char b c
      | ' ' -> Buffer.add_char b '+'
      | c -> Printf.bprintf b "%%%02X" (Char.code c)) s;
  Buffer.contents b

let encode pairs = String.concat "&" (List.map (fun (k, v) -> urlencode k ^ "=" ^ urlencode v) pairs)

(* a textarea's value as submitted (the HTML Standard's textarea
   wrapping transformation): its newlines CRLF; with wrap="hard" (ASCII
   case-insensitive), CRLF pairs inserted so that no line is longer than
   its cols characters (where is the UA's: after the last space that
   fits, else at cols characters) *)
let area_submitted n =
  let v = value n in
  let b = Buffer.create (String.length v) in
  String.iteri (fun i c -> match c with
      | '\r' -> Buffer.add_char b '\n'
      | '\n' when i > 0 && v.[i - 1] = '\r' -> ()
      | c -> Buffer.add_char b c) v;
  let lines = String.split_on_char '\n' (Buffer.contents b) in
  let hard = match attr n "wrap" with Some w -> String.lowercase_ascii w = "hard" | None -> false in
  let cols = match Option.bind (attr n "cols") int_of_string_opt with Some c when c > 0 -> c | _ -> 20 in
  let wrap line =
    (* (its characters, UTF-8's) *)
    let cs = ref [] and i = ref 0 and len = String.length line in
    while !i < len do
      let j = ref (!i + 1) in
      while !j < len && Char.code line.[!j] land 0xC0 = 0x80 do incr j done;
      cs := String.sub line !i (!j - !i) :: !cs; i := !j
    done;
    let cs = Array.of_list (List.rev !cs) in
    let out = ref [] and pos = ref 0 in
    while Array.length cs - !pos > cols do
      let brk = ref 0 in
      for k = !pos to !pos + cols - 1 do if cs.(k) = " " || cs.(k) = "\t" then brk := k + 1 - !pos done;
      let n = if !brk > 0 then !brk else cols in
      out := String.concat "" (Array.to_list (Array.sub cs !pos n)) :: !out;
      pos := !pos + n
    done;
    String.concat "\r\n" (List.rev (String.concat "" (Array.to_list (Array.sub cs !pos (Array.length cs - !pos))) :: !out)) in
  String.concat "\r\n" (if hard then List.map wrap lines else lines)

(* the form data set (4.10.21.4): the controls with a name, not disabled;
   check boxes and radio buttons when checked; the submitter alone of the
   buttons; hidden inputs; a file input's files (`File: none chosen, an
   empty one) *)
type entry = Text of string | File of Nodes.chosen option
let entries ?submitter (form : Dom.node) =
  let rec root (x : Dom.node) = match x.parent with Some p -> root p | None -> x in
  let out = ref [] in
  Dom.walk ~leave:ignore (root form) ~enter:(fun n ->
      (if (Dom.is_html n "input" || Dom.is_html n "textarea" || Dom.is_html n "select" || Dom.is_html n "button")
          && (match form_of n with Some f -> f == form | None -> false) && not (disabled n) then
         match attr n "name" with
         | None | Some "" -> ()
         | Some name ->
           let add v = out := (name, Text v) :: !out in
           if Dom.is_html n "input" && input_type n = "hidden" then add (value n)
           else match kind n with
             | Field _ -> add (value n)
             | Area -> add (area_submitted n)
             | Check | Radio -> if checked n then add (Option.value (attr n "value") ~default:"on")
             | Select -> Option.iter (fun o -> add (option_value o)) (selected n)
             | Button _ -> (match submitter with
                 | Some s when s == n -> add (Option.value (attr n "value") ~default:"")
                 | _ -> ())
             | Chooser -> (match Hashtbl.find_opt Nodes.chosen_files n.id with
                 | Some (_ :: _ as fs) -> List.iter (fun f -> out := (name, File (Some f)) :: !out) fs
                 | _ -> out := (name, File None) :: !out)
             | Not_control -> ());
      true);
  List.rev !out

(* ... as strings (a file: its name, as urlencoded and text/plain send it) *)
let data ?submitter form =
  List.map (fun (k, e) -> (k, match e with Text v -> v | File (Some f) -> f.Nodes.cname | File None -> ""))
    (entries ?submitter form)

(* a file's type, by its name's extension (none known: none) *)
let mime_of_name name =
  match String.lowercase_ascii (Filename.extension name) with
  | ".txt" | ".text" -> "text/plain" | ".html" | ".htm" -> "text/html" | ".css" -> "text/css"
  | ".csv" -> "text/csv" | ".js" | ".mjs" -> "text/javascript" | ".json" -> "application/json" | ".xml" -> "application/xml"
  | ".png" -> "image/png" | ".jpg" | ".jpeg" -> "image/jpeg" | ".gif" -> "image/gif" | ".webp" -> "image/webp"
  | ".bmp" -> "image/bmp" | ".svg" -> "image/svg+xml" | ".ico" -> "image/x-icon" | ".avif" -> "image/avif"
  | ".pdf" -> "application/pdf" | ".zip" -> "application/zip" | ".gz" -> "application/gzip" | ".tar" -> "application/x-tar"
  | ".mp3" -> "audio/mpeg" | ".ogg" | ".oga" -> "audio/ogg" | ".wav" -> "audio/wav" | ".flac" -> "audio/flac" | ".opus" -> "audio/opus"
  | ".mp4" | ".m4v" -> "video/mp4" | ".webm" -> "video/webm" | ".m4a" -> "audio/mp4"
  | ".md" -> "text/markdown" | ".ml" | ".mli" | ".c" | ".h" | ".sh" | ".py" -> "text/plain"
  | ".doc" -> "application/msword" | ".docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
  | ".odt" -> "application/vnd.oasis.opendocument.text" | ".epub" -> "application/epub+zip"
  | _ -> ""

(* the accept attribute's filter for the picker: a file name matching one
   of its tokens (an extension, a type, or a kind of types as "image/" and
   a star); no accept, or none understood: all *)
let accepts (n : Dom.node) =
  let tokens = List.filter (( <> ) "") (List.map (fun t -> String.lowercase_ascii (String.trim t))
                                             (String.split_on_char ',' (Option.value (attr n "accept") ~default:""))) in
  let ok t = (String.length t > 1 && t.[0] = '.') || String.contains t '/' in
  let tokens = List.filter ok tokens in
  if tokens = [] then fun _ -> true
  else fun name ->
    let ext = String.lowercase_ascii (Filename.extension name) and m = mime_of_name name in
    List.exists (fun t ->
        if t.[0] = '.' then ext = t
        else if String.ends_with ~suffix:"/*" t then
          m <> "" && String.starts_with ~prefix:(String.sub t 0 (String.length t - 1)) m
        else m = t) tokens

(* a file input's files, as its button shows them after it *)
let chosen_label (n : Dom.node) =
  match Hashtbl.find_opt Nodes.chosen_files n.id with
  | Some [ f ] -> f.Nodes.cname
  | Some (_ :: _ as fs) -> Printf.sprintf "%d files" (List.length fs)
  | _ -> if attr n "multiple" <> None then "No files chosen" else "No file chosen"

(* the HTML Standard's multipart/form-data (as the prelude's multipart):
   strings' newlines CRLF, names' quotes and newlines escaped; files'
   bytes as [read] gives them. Its content type, its body *)
let multipart ~read ~boundary pairs =
  let b = Buffer.create 1024 in
  let esc s = String.concat "%0A" (String.split_on_char '\n' (String.concat "%0D" (String.split_on_char '\r'
                (String.concat "%22" (String.split_on_char '"' s))))) in
  (* (CR LF, a lone CR, a lone LF: each CR LF) *)
  let crlf s =
    let o = Buffer.create (String.length s) and n = String.length s in
    String.iteri (fun i c -> match c with
        | '\r' -> Buffer.add_string o "\r\n"
        | '\n' -> if i = 0 || s.[i - 1] <> '\r' then Buffer.add_string o "\r\n"
        | c -> Buffer.add_char o c) s;
    ignore n; Buffer.contents o in
  List.iter (fun (name, e) ->
      Buffer.add_string b ("--" ^ boundary ^ "\r\nContent-Disposition: form-data; name=\"" ^ esc (crlf name) ^ "\"");
      match e with
      | Text v -> Buffer.add_string b ("\r\n\r\n" ^ crlf v ^ "\r\n")
      | File f ->
        let fname, m, bytes = match f with
          | Some f -> (f.Nodes.cname, mime_of_name f.cname, read f.path)
          | None -> ("", "", "") in
        Buffer.add_string b ("; filename=\"" ^ esc fname ^ "\"\r\nContent-Type: "
                             ^ (if m = "" then "application/octet-stream" else m) ^ "\r\n\r\n");
        Buffer.add_string b bytes; Buffer.add_string b "\r\n") pairs;
  Buffer.add_string b ("--" ^ boundary ^ "--\r\n");
  ("multipart/form-data; boundary=" ^ boundary, Buffer.contents b)

(* a number input's value a step up or down (the HTML Standard's
   stepUp/stepDown, as its arrows do; a page with scripts: the prelude's):
   from its value (none: 0), to the step's grid from min, within min and
   max. None: step any *)
let stepped (n : Dom.node) ~up =
  let num k = Option.bind (attr n k) (fun s -> if valid_float (String.trim s) then float_of_string_opt (String.trim s) else None) in
  let step = match attr n "step" with
    | Some s when String.lowercase_ascii (String.trim s) = "any" -> None
    | _ -> Some (match num "step" with Some s when s > 0. -> s | _ -> 1.) in
  match step with
  | None -> None
  | Some step ->
    let base = match num "min" with Some m -> m | None -> (match num "value" with Some v -> v | None -> 0.) in
    let x = match float_of_string_opt (value n) with Some x when value n <> "" -> x | _ -> 0. in
    let q = (x -. base) /. step in
    let on_grid = Float.abs (q -. Float.round q) < 1e-9 in
    let q' = if on_grid then Float.round q +. (if up then 1. else -1.) else if up then Float.ceil q else Float.floor q in
    let y = base +. q' *. step in
    let y = match num "min" with Some m when y < m -> m | _ -> y in
    let y = match num "max" with Some m when y > m -> base +. Float.floor ((m -. base) /. step) *. step | _ -> y in
    (* (the step's precision: no float noise) *)
    let y = Float.round (y *. 1e9) /. 1e9 in
    Some (if Float.is_integer y then Printf.sprintf "%.0f" y else Printf.sprintf "%.9g" y)

(* ---- constraint validation, a page without scripts' (the HTML
   Standard's 4.10.21; the prelude's validityOf for pages with them):
   missing, bad input, an email's or URL's mismatch, a number's or date's
   range. Not here: pattern (a JavaScript regular expression), lengths
   (only after the user's own edits) ---- *)
let email_ok e =
  let label l = l <> "" && String.length l <= 63 && l.[0] <> '-' && l.[String.length l - 1] <> '-'
                && String.for_all (fun c -> (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '-') l in
  match String.split_on_char '@' e with
  | [ local; domain ] ->
    local <> "" && String.for_all (fun c -> (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
                                             || String.contains ".!#$%&'*+/=?^_`{|}~-" c) local
    && List.for_all label (String.split_on_char '.' domain)
  | _ -> false

(* a control's problem, its message (Chrome's words, as the prelude's) *)
let problem (n : Dom.node) =
  let required = attr n "required" <> None in
  let barred = disabled n || attr n "readonly" <> None
               || (let rec up (x : Dom.node) = Dom.is_html x "datalist" || (match x.parent with Some p -> up p | None -> false) in up n) in
  if barred then None
  else if Dom.is_html n "input" then begin
    let t = type_of n and v = value n in
    let numeric = List.mem t [ "number"; "date"; "month"; "week"; "time"; "datetime-local" ] in
    let bad = numeric && v = "" && text n <> "" in
    let num s = if t = "number" then float_of_string_opt s else None in
    if bad then Some (if t = "number" then "Please enter a number." else "Please enter a valid value.")
    else if required && (match t with
        | "checkbox" -> not (checked n)
        | "radio" -> not (List.exists checked (match attr n "name" with Some _ -> group n | None -> [ n ]))
        | "hidden" | "range" | "color" | "submit" | "image" | "reset" | "button" -> false
        | "file" -> (match Hashtbl.find_opt Nodes.chosen_files n.id with Some (_ :: _) -> false | _ -> true)
        | _ -> v = "") then Some (if t = "file" then "Please select a file." else "Please fill in this field.")
    else if v <> "" && t = "email"
            && not (List.for_all email_ok (if attr n "multiple" <> None then String.split_on_char ',' v else [ v ])) then
      Some "Please enter an email address."
    else if v <> "" && t = "url" && not (String.contains v ':') then Some "Please enter a URL."
    else match num v, Option.bind (attr n "min") num, Option.bind (attr n "max") num with
      | Some x, Some lo, _ when x < lo -> Some ("Value must be greater than or equal to " ^ Option.get (attr n "min") ^ ".")
      | Some x, _, Some hi when x > hi -> Some ("Value must be less than or equal to " ^ Option.get (attr n "max") ^ ".")
      | _ -> None
  end
  else if Dom.is_html n "textarea" then (if required && value n = "" then Some "Please fill in this field." else None)
  else if Dom.is_html n "select" then
    (* (required: an option chosen whose value is not empty, the
       placeholder label option aside) *)
    (if required && (match selected n with Some o -> option_value o = "" | None -> true) then Some "Please select an item in the list." else None)
  else None

type request = Get of string | Post of string * (string * string)    (* the URL; the content type, the body *)

(* a form submitted (by [submitter], or by Enter in a field): where to go.
   [base]: the document's URL. The submitter's formaction and formmethod
   come before the form's *)
let submit ~base ?submitter ?(read = fun _ -> "") ?(boundary = "----AriadneFormBoundary") (form : Dom.node) =
  let from_submitter k = Option.bind submitter (fun s -> attr s k) in
  let action = match from_submitter "formaction" with
    | Some a -> a | None -> Option.value (attr form "action") ~default:"" in
  let url = if String.trim action = "" then base else Url.resolve base (String.trim action) in
  let meth = String.lowercase_ascii (match from_submitter "formmethod" with
      | Some m -> m | None -> Option.value (attr form "method") ~default:"get") in
  let enctype = String.lowercase_ascii (match from_submitter "formenctype" with
      | Some e -> e | None -> Option.value (attr form "enctype") ~default:"") in
  let body = encode (data ?submitter form) in
  if meth = "post" && enctype = "multipart/form-data" then Post (url, multipart ~read ~boundary (entries ?submitter form))
  else if meth = "post" && enctype = "text/plain" then
    Post (url, ("text/plain", String.concat "" (List.map (fun (k, v) -> k ^ "=" ^ v ^ "\r\n") (data ?submitter form))))
  else if meth = "post" then Post (url, ("application/x-www-form-urlencoded", body))
  else
    let url, _ = Url.strip_fragment url in
    let url = match String.index_opt url '?' with Some i -> String.sub url 0 i | None -> url in
    Get (url ^ "?" ^ body)

(* the button Enter submits with: the form's first submit button *)
let default_button form =
  List.find_opt (fun n -> match kind n with Button { submit = true; _ } -> not (disabled n) | _ -> false)
    (controls form)

(* a radio button's look, d x d, as grey masks (0: ink, 255: paper): its
   ring, and the dot of a checked one *)
let circle_mask d ~ring =
  let r = float d /. 2. in
  String.init (d * d) (fun i ->
      let x = float (i mod d) +. 0.5 -. r and y = float (i / d) +. 0.5 -. r in
      let dist = Float.sqrt (x *. x +. y *. y) in
      let ink =
        if ring then Float.max 0. (1. -. Float.abs (dist -. (r -. 1.)) /. 0.9)
        else Float.max 0. (Float.min 1. (r -. 3. -. dist +. 0.5)) in
      Char.chr (255 - int_of_float (ink *. 255.)))
