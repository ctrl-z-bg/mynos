(* An XML parser (XML 1.0, Namespaces in XML 1.0; the HTML Standard's
   §13.4, parsing XHTML documents): text, already decoded (UTF-8), into
   Dom's tree, a document of an XML content type. A well-formedness error
   is [Error (line, message)]: DOMParser makes it a parsererror document,
   a page shows it. No external entities or DTDs are fetched; the internal
   subset's general entities are kept (their text), and an XHTML document
   (its doctype's public identifier one of XHTML's) has HTML's named
   character references, as browsers give it. *)

exception Error of int * string

type t = {
  s : string;
  mutable i : int;
  mutable line : int;
  doc : Dom.node;
  entities : (string, string) Hashtbl.t;    (* the internal subset's *)
  mutable xhtml_entities : bool;
}

let fail p fmt = Printf.ksprintf (fun m -> raise (Error (p.line, m))) fmt

let eof p = p.i >= String.length p.s
let peek p = if eof p then '\000' else p.s.[p.i]
let advance p n =
  for k = p.i to min (String.length p.s) (p.i + n) - 1 do if p.s.[k] = '\n' then p.line <- p.line + 1 done;
  p.i <- p.i + n
let looking p lit =
  let n = String.length lit in
  p.i + n <= String.length p.s && String.sub p.s p.i n = lit
let expect p lit = if looking p lit then advance p (String.length lit) else fail p "expected %s" lit

let is_space c = c = ' ' || c = '\t' || c = '\n' || c = '\r'
let skip_space p = while not (eof p) && is_space (peek p) do advance p 1 done
let need_space p = if not (is_space (peek p)) then fail p "expected a space"; skip_space p

(* a Name: bytes from 0x80 up (non-ASCII code points) are name characters *)
let name_start c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_' || c = ':' || Char.code c >= 0x80
let name_char c = name_start c || (c >= '0' && c <= '9') || c = '-' || c = '.'

let name p =
  let start = p.i in
  if eof p || not (name_start (peek p)) then fail p "expected a name";
  while not (eof p) && name_char (peek p) do advance p 1 done;
  String.sub p.s start (p.i - start)

let utf8 b cp =
  if cp < 0x80 then Buffer.add_char b (Char.chr cp)
  else if cp < 0x800 then (Buffer.add_char b (Char.chr (0xC0 lor (cp lsr 6))); Buffer.add_char b (Char.chr (0x80 lor (cp land 63))))
  else if cp < 0x10000 then begin
    Buffer.add_char b (Char.chr (0xE0 lor (cp lsr 12)));
    Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 6) land 63)));
    Buffer.add_char b (Char.chr (0x80 lor (cp land 63)))
  end else begin
    Buffer.add_char b (Char.chr (0xF0 lor (cp lsr 18)));
    Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 12) land 63)));
    Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 6) land 63)));
    Buffer.add_char b (Char.chr (0x80 lor (cp land 63)))
  end

let html_entities = lazy (
  let h = Hashtbl.create 2500 in
  List.iter (fun (k, v) ->
      let n = String.length k in
      if n > 1 && k.[n - 1] = ';' then Hashtbl.replace h (String.sub k 0 (n - 1)) v) Entities_data.all;
  h)

(* a reference after its '&': its text *)
let reference p b =
  if peek p = '#' then begin
    advance p 1;
    let hex = peek p = 'x' in
    if hex then advance p 1;
    let start = p.i in
    while not (eof p) && peek p <> ';' do advance p 1 done;
    let digits = String.sub p.s start (p.i - start) in
    expect p ";";
    let cp = match int_of_string_opt ((if hex then "0x" else "") ^ digits) with
      | Some c when digits <> "" && String.for_all (fun c -> (c >= '0' && c <= '9') || (hex && ((c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')))) digits -> c
      | _ -> fail p "a bad character reference" in
    (* XML's Char: no NUL, no surrogates, no other controls than tab and newlines *)
    if cp = 0 || (cp < 0x20 && cp <> 9 && cp <> 10 && cp <> 13) || (cp >= 0xD800 && cp <= 0xDFFF)
       || cp = 0xFFFE || cp = 0xFFFF || cp > 0x10FFFF then fail p "a reference to a character XML does not allow";
    utf8 b cp
  end else begin
    let n = name p in
    expect p ";";
    match n with
    | "lt" -> Buffer.add_char b '<' | "gt" -> Buffer.add_char b '>' | "amp" -> Buffer.add_char b '&'
    | "apos" -> Buffer.add_char b '\'' | "quot" -> Buffer.add_char b '"'
    | _ ->
      match Hashtbl.find_opt p.entities n with
      | Some v -> Buffer.add_string b v
      | None ->
        match (if p.xhtml_entities then Hashtbl.find_opt (Lazy.force html_entities) n else None) with
        | Some cps -> Array.iter (utf8 b) cps
        | None -> fail p "an undefined entity: &%s;" n
  end

(* a quoted value: an attribute's (its whitespace made spaces, references
   replaced; no '<') *)
let att_value p =
  let q = peek p in
  if q <> '"' && q <> '\'' then fail p "expected a quoted value";
  advance p 1;
  let b = Buffer.create 32 in
  let rec go () =
    if eof p then fail p "an unclosed attribute value"
    else match peek p with
      | c when c = q -> advance p 1
      | '<' -> fail p "'<' in an attribute value"
      | '&' -> advance p 1; reference p b; go ()
      | '\t' | '\n' | '\r' -> Buffer.add_char b ' '; advance p 1; go ()
      | c -> Buffer.add_char b c; advance p 1; go () in
  go ();
  Buffer.contents b

let literal p =
  let q = peek p in
  if q <> '"' && q <> '\'' then fail p "expected a quoted literal";
  advance p 1;
  let start = p.i in
  while not (eof p) && peek p <> q do advance p 1 done;
  if eof p then fail p "an unclosed literal";
  let v = String.sub p.s start (p.i - start) in
  advance p 1; v

let until p lit what =
  let start = p.i in
  let n = String.length lit in
  let rec go () =
    if p.i + n > String.length p.s then fail p "an unclosed %s" what
    else if String.sub p.s p.i n = lit then ()
    else (advance p 1; go ()) in
  go ();
  let v = String.sub p.s start (p.i - start) in
  advance p n; v

let comment p =
  expect p "<!--";
  let v = until p "-->" "comment" in
  if String.length v > 0 && v.[String.length v - 1] = '-' then fail p "a comment ending in ---";
  (let rec dd i = i + 1 < String.length v && ((v.[i] = '-' && v.[i + 1] = '-') || dd (i + 1)) in
   if dd 0 then fail p "-- in a comment");
  Dom.comment v

let pi p =
  expect p "<?";
  let target = name p in
  if String.lowercase_ascii target = "xml" then fail p "a processing instruction named xml";
  let data = if looking p "?>" then (advance p 2; "") else (need_space p; until p "?>" "processing instruction") in
  Dom.pi target data

(* the XHTML public identifiers whose pseudo-DTD browsers give: HTML's
   named character references *)
let xhtml_public_ids = [
  "-//W3C//DTD XHTML 1.0 Transitional//EN"; "-//W3C//DTD XHTML 1.1//EN"; "-//W3C//DTD XHTML 1.0 Strict//EN";
  "-//W3C//DTD XHTML 1.0 Frameset//EN"; "-//W3C//DTD XHTML Basic 1.0//EN"; "-//W3C//DTD XHTML 1.1 plus MathML 2.0//EN";
  "-//W3C//DTD XHTML 1.1 plus MathML 2.0 plus SVG 1.1//EN"; "-//W3C//DTD MathML 2.0//EN"; "-//WAPFORUM//DTD XHTML Mobile 1.0//EN" ]

(* the doctype: its name, identifiers; the internal subset's general
   entities kept (their literal, its references to characters replaced) *)
let doctype p =
  expect p "<!DOCTYPE";
  need_space p;
  let nm = name p in
  skip_space p;
  let public_id, system_id =
    if looking p "PUBLIC" then (advance p 6; need_space p; let pu = literal p in skip_space p;
                                let sy = if peek p = '"' || peek p = '\'' then literal p else "" in (pu, sy))
    else if looking p "SYSTEM" then (advance p 6; need_space p; ("", literal p))
    else ("", "") in
  skip_space p;
  if List.mem public_id xhtml_public_ids then p.xhtml_entities <- true;
  if peek p = '[' then begin
    advance p 1;
    let rec subset () =
      skip_space p;
      if eof p then fail p "an unclosed internal subset"
      else if peek p = ']' then advance p 1
      else if looking p "<!--" then (ignore (comment p); subset ())
      else if looking p "<?" then (ignore (pi p); subset ())
      else if looking p "<!ENTITY" then begin
        advance p 8; need_space p;
        let parameter = peek p = '%' in
        if parameter then (advance p 1; need_space p);
        let en = name p in
        need_space p;
        (if peek p = '"' || peek p = '\'' then begin
            let v = literal p in
            (* character references replaced now (XML's "included in literal") *)
            let b = Buffer.create (String.length v) in
            let q = { p with s = v; i = 0 } in
            while not (eof q) do
              if looking q "&#" then (advance q 1; reference q b)
              else (Buffer.add_char b (peek q); advance q 1)
            done;
            if not parameter && not (Hashtbl.mem p.entities en) then Hashtbl.replace p.entities en (Buffer.contents b)
          end else begin
            (* an external entity (SYSTEM, PUBLIC): not fetched; its declaration passed over *)
            ignore (until p ">" "entity declaration"); p.i <- p.i - 1
          end);
        skip_space p; expect p ">"; subset ()
      end
      else if looking p "<!" then begin
        (* other declarations (ELEMENT, ATTLIST, NOTATION): passed over, quotes respected *)
        advance p 2;
        let rec skip () =
          if eof p then fail p "an unclosed declaration"
          else match peek p with
            | '>' -> advance p 1
            | '"' | '\'' -> ignore (literal p); skip ()
            | _ -> advance p 1; skip () in
        skip (); subset ()
      end
      else if peek p = '%' then (advance p 1; ignore (name p); expect p ";"; subset ())
      else fail p "an unexpected character in the internal subset" in
    subset ();
    skip_space p
  end;
  expect p ">";
  Dom.doctype ~public_id ~system_id nm

(* ---- elements, their namespaces ---- *)

type scope = { prefixes : (string * string) list }   (* prefix ("" the default) -> URI ("" undeclared) *)

let split q = match String.index_opt q ':' with
  | None -> (None, q)
  | Some i -> (Some (String.sub q 0 i), String.sub q (i + 1) (String.length q - i - 1))

let resolve p scope prefix ~element =
  match prefix with
  | Some "xml" -> Some Dom.xml_ns
  | Some "xmlns" -> Some Dom.xmlns_ns
  | Some pr ->
    (match List.assoc_opt pr scope.prefixes with
     | Some "" | None -> fail p "the prefix %s is not declared" pr
     | Some u -> Some u)
  | None when element -> (match List.assoc_opt "" scope.prefixes with Some "" | None -> None | Some u -> Some u)
  | None -> None

let rec element p scope (parent : Dom.node) =
  expect p "<";
  let qname = name p in
  let raw = ref [] in
  let rec attrs () =
    let had_space = is_space (peek p) in
    skip_space p;
    if looking p "/>" || peek p = '>' then ()
    else begin
      if not had_space then fail p "expected a space before an attribute";
      let an = name p in
      skip_space p; expect p "="; skip_space p;
      let v = att_value p in
      if List.mem_assoc an !raw then fail p "the attribute %s twice" an;
      raw := (an, v) :: !raw;
      attrs ()
    end in
  attrs ();
  let raw = List.rev !raw in
  (* the declarations first: they are in scope for the element itself *)
  let prefixes = List.fold_left (fun acc (an, v) ->
      match split an with
      | (None, "xmlns") ->
        if v = Dom.xml_ns || v = Dom.xmlns_ns then fail p "xmlns bound to a reserved namespace";
        ("", v) :: acc
      | (Some "xmlns", pr) ->
        if pr = "xmlns" then fail p "the prefix xmlns declared";
        if pr = "xml" && v <> Dom.xml_ns then fail p "the prefix xml bound to another namespace";
        if v = "" then fail p "the prefix %s undeclared" pr;
        if v = Dom.xml_ns && pr <> "xml" || v = Dom.xmlns_ns then fail p "a reserved namespace bound";
        (pr, v) :: acc
      | _ -> acc) scope.prefixes raw in
  let scope = { prefixes } in
  let prefix, local = split qname in
  if local = "" || String.contains local ':' then fail p "%s is not a qualified name" qname;
  let ns = resolve p scope prefix ~element:true in
  let attrs = List.map (fun (an, v) ->
      let pr, l = split an in
      if l = "" || String.contains l ':' then fail p "%s is not a qualified name" an;
      let uri = match pr, l with
        | None, "xmlns" -> Some Dom.xmlns_ns
        | _ -> resolve p scope pr ~element:false in
      { Dom.name = an; value = v; ans = Dom.attr_ns_of_uri uri }) raw in
  (* the same attribute twice, by namespace and local name *)
  List.iteri (fun i (a : Dom.attr) ->
      List.iteri (fun j (b : Dom.attr) ->
          if i < j && a.ans <> Dom.No_ns && a.ans = b.ans && Dom.attr_local a = Dom.attr_local b then
            fail p "the attribute %s twice" (Dom.attr_local a)) attrs) attrs;
  let e = Dom.element_with ?prefix (Dom.ns_of_uri ns) local attrs in
  if ns = Some Dom.html_ns && local = "template" then begin
    let f = Dom.fragment () in
    Dom.set_owner f (Some (Nodes.template_document p.doc));
    Dom.set_content e f
  end;
  Dom.append parent e;
  if looking p "/>" then advance p 2
  else begin
    expect p ">";
    (* a template's children go in its contents *)
    let into = Option.value e.content ~default:e in
    content p scope into;
    expect p "</";
    let close = name p in
    if close <> qname then fail p "</%s> closes <%s>" close qname;
    skip_space p; expect p ">"
  end

and content p scope (parent : Dom.node) =
  let b = Buffer.create 64 in
  let flush () =
    if Buffer.length b > 0 then (Dom.append parent (Dom.text (Buffer.contents b)); Buffer.clear b) in
  let rec go () =
    if eof p then fail p "an unclosed element"
    else if looking p "</" then flush ()
    else if looking p "<!--" then (flush (); Dom.append parent (comment p); go ())
    else if looking p "<![CDATA[" then (flush (); advance p 9; Dom.append parent (Dom.cdata (until p "]]>" "CDATA section")); go ())
    else if looking p "<?" then (flush (); Dom.append parent (pi p); go ())
    else if looking p "<!" then fail p "a declaration in content"
    else if peek p = '<' then (flush (); element p scope parent; go ())
    else if peek p = '&' then (advance p 1; reference p b; go ())
    else if looking p "]]>" then fail p "]]> in text"
    else (Buffer.add_char b (peek p); advance p 1; go ()) in
  go ()

(* the Misc after the prolog's parts and the root: comments, PIs, space *)
let rec misc p (doc : Dom.node) =
  skip_space p;
  if looking p "<!--" then (Dom.append doc (comment p); misc p doc)
  else if looking p "<?" then (Dom.append doc (pi p); misc p doc)

let parse ?(ctype = "application/xml") text =
  (* line ends: CR LF and CR made LF (XML's 2.11) *)
  let text =
    let b = Buffer.create (String.length text) in
    let n = String.length text in
    let i = ref 0 in
    while !i < n do
      (match text.[!i] with
       | '\r' -> Buffer.add_char b '\n'; if !i + 1 < n && text.[!i + 1] = '\n' then incr i
       | c -> Buffer.add_char b c);
      incr i
    done;
    Buffer.contents b in
  (* a byte order mark *)
  let text = if String.length text >= 3 && String.sub text 0 3 = "\xEF\xBB\xBF" then String.sub text 3 (String.length text - 3) else text in
  let doc = Dom.document ~ctype () in
  let p = { s = text; i = 0; line = 1; doc; entities = Hashtbl.create 4; xhtml_entities = false } in
  (* the XML declaration (not a node) *)
  if looking p "<?xml" && (p.i + 5 < String.length text && is_space text.[p.i + 5]) then begin
    advance p 5;
    ignore (until p "?>" "XML declaration")
  end;
  misc p doc;
  if looking p "<!DOCTYPE" then (Dom.append doc (doctype p); misc p doc);
  if eof p || peek p <> '<' then fail p "no root element";
  element p { prefixes = [ ("xml", Dom.xml_ns) ] } doc;
  misc p doc;
  if not (eof p) then fail p "content after the root element";
  doc

(* DOMParser's document for text that is not well-formed (the DOM Parsing
   Standard's: a parsererror element, Gecko's namespace, the error said) *)
let error_document ?(ctype = "application/xml") (line, message) =
  let doc = Dom.document ~ctype () in
  let e = Dom.element_with (Dom.Other_ns "http://www.mozilla.org/newlayout/xml/parsererror.xml") "parsererror" [] in
  Dom.append doc e;
  Dom.append e (Dom.text (Printf.sprintf "XML parsing error, line %d: %s" line message));
  doc
