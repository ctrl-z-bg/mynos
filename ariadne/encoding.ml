(* The Encoding Standard: its encodings, by their labels (Encoding_data:
   the Standard's encodings.json and indexes.json), and their decoders;
   and a page's bytes to UTF-8 (the HTML Standard, "determining the
   character encoding"): the byte order mark, the HTTP header's charset, a
   <meta> in the first 1024 bytes, else UTF-8 when the bytes are valid
   UTF-8 and windows-1252 when not. *)

type t =
  | Utf8 | Windows_1252 | Utf16le | Utf16be
  | Single of string          (* another single-byte encoding: its name *)
  | Gbk | Gb18030 | Big5 | Euc_jp | Iso_2022_jp | Shift_jis | Euc_kr
  | Replacement | X_user_defined

let name = function
  | Utf8 -> "UTF-8" | Windows_1252 -> "windows-1252"
  | Utf16le -> "UTF-16LE" | Utf16be -> "UTF-16BE"
  | Single n -> n
  | Gbk -> "GBK" | Gb18030 -> "gb18030" | Big5 -> "Big5" | Euc_jp -> "EUC-JP" | Iso_2022_jp -> "ISO-2022-JP"
  | Shift_jis -> "Shift_JIS" | Euc_kr -> "EUC-KR" | Replacement -> "replacement" | X_user_defined -> "x-user-defined"

let of_name = function
  | "UTF-8" -> Some Utf8 | "windows-1252" -> Some Windows_1252
  | "UTF-16LE" -> Some Utf16le | "UTF-16BE" -> Some Utf16be
  | "GBK" -> Some Gbk | "gb18030" -> Some Gb18030 | "Big5" -> Some Big5 | "EUC-JP" -> Some Euc_jp
  | "ISO-2022-JP" -> Some Iso_2022_jp | "Shift_JIS" -> Some Shift_jis | "EUC-KR" -> Some Euc_kr
  | "replacement" -> Some Replacement | "x-user-defined" -> Some X_user_defined
  | n -> Some (Single n)

let label_table = lazy (
  let h = Hashtbl.create 256 in
  List.iter (fun (l, n) -> Hashtbl.replace h l n) Encoding_data.labels;
  h)

(* the Standard's "get an encoding": a label, its leading and trailing
   whitespace trimmed, any case *)
let of_label label =
  let l = String.lowercase_ascii (String.trim label) in
  Option.bind (Hashtbl.find_opt (Lazy.force label_table) l) of_name

(* "text/html; charset=ISO-8859-1" -> Some "ISO-8859-1" *)
let charset_of_content_type ct =
  let lower = String.lowercase_ascii ct in
  let n = String.length lower in
  let rec find i =
    if i + 7 > n then None
    else if String.sub lower i 7 = "charset" then begin
      let j = ref (i + 7) in
      while !j < n && (lower.[!j] = ' ' || lower.[!j] = '\t') do incr j done;
      if !j < n && lower.[!j] = '=' then begin
        incr j;
        while !j < n && (lower.[!j] = ' ' || lower.[!j] = '\t') do incr j done;
        let quote = if !j < n && (lower.[!j] = '"' || lower.[!j] = '\'') then Some lower.[!j] else None in
        if quote <> None then incr j;
        let s = !j in
        while !j < n && (match quote with
            | Some q -> lower.[!j] <> q
            | None -> lower.[!j] <> ';' && lower.[!j] <> ' ' && lower.[!j] <> '\t') do incr j done;
        if !j > s then Some (String.sub ct s (!j - s)) else None
      end else find (i + 7)
    end else find (i + 1) in
  find 0

(* ---- the prescan of a byte stream, for <meta charset> ---- *)

let is_space c = c = '\t' || c = '\n' || c = '\012' || c = '\r' || c = ' '
let is_alpha c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')

let prescan s =
  let n = min (String.length s) 1024 in
  let pos = ref 0 in
  let at str = let m = String.length str in
    !pos + m <= n && String.lowercase_ascii (String.sub s !pos m) = str in
  (* "get an attribute": (name, value), or None at the tag's end *)
  let get_attribute () =
    while !pos < n && (is_space s.[!pos] || s.[!pos] = '/') do incr pos done;
    if !pos >= n || s.[!pos] = '>' then None
    else begin
      let name = Buffer.create 16 and value = Buffer.create 16 in
      let fin = ref false in
      (* the name *)
      let first = ref true in
      while not !fin && !pos < n do
        let c = s.[!pos] in
        if c = '=' && not !first then fin := true
        else if is_space c then fin := true
        else if c = '/' || c = '>' then fin := true
        else (Buffer.add_char name (Char.lowercase_ascii c); incr pos);
        first := false
      done;
      while !pos < n && is_space s.[!pos] do incr pos done;
      if !pos < n && s.[!pos] = '=' then begin
        incr pos;
        while !pos < n && is_space s.[!pos] do incr pos done;
        if !pos < n && (s.[!pos] = '"' || s.[!pos] = '\'') then begin
          let q = s.[!pos] in
          incr pos;
          while !pos < n && s.[!pos] <> q do Buffer.add_char value (Char.lowercase_ascii s.[!pos]); incr pos done;
          incr pos
        end else
          while !pos < n && not (is_space s.[!pos] || s.[!pos] = '>') do
            Buffer.add_char value (Char.lowercase_ascii s.[!pos]); incr pos done
      end;
      Some (Buffer.contents name, Buffer.contents value)
    end in
  let result = ref None in
  while !result = None && !pos < n do
    if at "<!--" then begin
      pos := !pos + 4;
      while !pos < n && not (at "-->") do incr pos done;
      pos := !pos + 3
    end else if at "<meta" && !pos + 5 < n && (is_space s.[!pos + 5] || s.[!pos + 5] = '/') then begin
      pos := !pos + 6;
      let seen = Hashtbl.create 8 in
      let got_pragma = ref false and need_pragma = ref None and charset = ref None in
      let rec attrs () =
        match get_attribute () with
        | None -> ()
        | Some (nm, v) ->
          if not (Hashtbl.mem seen nm) then begin
            Hashtbl.add seen nm ();
            (match nm with
             | "http-equiv" -> if v = "content-type" then got_pragma := true
             | "content" ->
               if !charset = None then
                 (match charset_of_content_type v with
                  | Some c -> charset := Some c; need_pragma := Some true
                  | None -> ())
             | "charset" -> charset := Some v; need_pragma := Some false
             | _ -> ())
          end;
          attrs () in
      attrs ();
      (match !need_pragma, !charset with
       | Some np, Some c when (not np) || !got_pragma ->
         (match of_label c with
          | Some (Utf16le | Utf16be) -> result := Some Utf8
          | Some X_user_defined -> result := Some Windows_1252
          | Some e -> result := Some e
          | None -> ())
       | _ -> ())
    end else if !pos + 1 < n && s.[!pos] = '<'
              && (is_alpha s.[!pos + 1] || (s.[!pos + 1] = '/' && !pos + 2 < n && is_alpha s.[!pos + 2])) then begin
      (* another tag: skipped, with its attributes *)
      pos := !pos + 2;
      while !pos < n && not (is_space s.[!pos] || s.[!pos] = '>') do incr pos done;
      let rec skip () = match get_attribute () with Some _ -> skip () | None -> () in
      skip ()
    end else if at "<!" || at "</" || at "<?" then begin
      while !pos < n && s.[!pos] <> '>' do incr pos done;
      incr pos
    end else incr pos
  done;
  !result

(* ---- the decoders ---- *)

let add_utf8 b c =
  let add x = Buffer.add_char b (Char.unsafe_chr x) in
  if c < 0x80 then add c
  else if c < 0x800 then (add (0xC0 lor (c lsr 6)); add (0x80 lor (c land 0x3F)))
  else if c < 0x10000 then
    (add (0xE0 lor (c lsr 12)); add (0x80 lor ((c lsr 6) land 0x3F)); add (0x80 lor (c land 0x3F)))
  else
    (add (0xF0 lor (c lsr 18)); add (0x80 lor ((c lsr 12) land 0x3F));
     add (0x80 lor ((c lsr 6) land 0x3F)); add (0x80 lor (c land 0x3F)))

(* the Encoding Standard's UTF-8 decoder: an invalid sequence becomes
   U+FFFD, and decoding goes on at the byte that made it invalid *)
let decode_utf8 ?(from = 0) s =
  let n = String.length s in
  let b = Buffer.create n in
  let need = ref 0 and seen = ref 0 and cp = ref 0 and lower = ref 0x80 and upper = ref 0xBF in
  let i = ref from in
  while !i < n do
    let byte = Char.code s.[!i] in
    if !need = 0 then begin
      (if byte < 0x80 then Buffer.add_char b s.[!i]
       else if byte >= 0xC2 && byte <= 0xDF then (need := 1; cp := byte land 0x1F)
       else if byte >= 0xE0 && byte <= 0xEF then begin
         if byte = 0xE0 then lower := 0xA0;
         if byte = 0xED then upper := 0x9F;
         need := 2; cp := byte land 0xF
       end else if byte >= 0xF0 && byte <= 0xF4 then begin
         if byte = 0xF0 then lower := 0x90;
         if byte = 0xF4 then upper := 0x8F;
         need := 3; cp := byte land 0x7
       end else add_utf8 b 0xFFFD);
      incr i
    end else if byte < !lower || byte > !upper then begin
      (* not a continuation: U+FFFD, and this byte again *)
      need := 0; seen := 0; cp := 0; lower := 0x80; upper := 0xBF;
      add_utf8 b 0xFFFD
    end else begin
      lower := 0x80; upper := 0xBF;
      cp := (!cp lsl 6) lor (byte land 0x3F);
      incr seen;
      if !seen = !need then begin
        add_utf8 b !cp; need := 0; seen := 0; cp := 0
      end;
      incr i
    end
  done;
  if !need > 0 then add_utf8 b 0xFFFD;
  Buffer.contents b

let cp1252 = [| 0x20AC; 0x81; 0x201A; 0x0192; 0x201E; 0x2026; 0x2020; 0x2021;
                0x02C6; 0x2030; 0x0160; 0x2039; 0x0152; 0x8D; 0x017D; 0x8F;
                0x90; 0x2018; 0x2019; 0x201C; 0x201D; 0x2022; 0x2013; 0x2014;
                0x02DC; 0x2122; 0x0161; 0x203A; 0x0153; 0x9D; 0x017E; 0x0178 |]

let decode_1252 s =
  let b = Buffer.create (String.length s + String.length s / 8) in
  String.iter (fun ch ->
      let c = Char.code ch in
      if c < 0x80 then Buffer.add_char b ch
      else add_utf8 b (if c < 0xA0 then cp1252.(c - 0x80) else c)) s;
  Buffer.contents b

let decode_utf16 ~big ?(from = 0) s =
  let n = String.length s in
  let b = Buffer.create n in
  let unit i = if big then (Char.code s.[i] lsl 8) lor Char.code s.[i + 1]
    else (Char.code s.[i + 1] lsl 8) lor Char.code s.[i] in
  let i = ref from in
  while !i + 1 < n do
    let u = unit !i in
    i := !i + 2;
    if u >= 0xD800 && u <= 0xDBFF then begin
      if !i + 1 < n && (let l = unit !i in l >= 0xDC00 && l <= 0xDFFF) then begin
        let l = unit !i in
        i := !i + 2;
        add_utf8 b (0x10000 + ((u - 0xD800) lsl 10) + (l - 0xDC00))
      end else add_utf8 b 0xFFFD
    end else if u >= 0xDC00 && u <= 0xDFFF then add_utf8 b 0xFFFD
    else add_utf8 b u
  done;
  if !i < n then add_utf8 b 0xFFFD;
  Buffer.contents b

(* valid UTF-8 from [from] on: checked without building a copy (most pages
   are, and then decoding is just this check) *)
let valid_utf8 ?(from = 0) s =
  let n = String.length s in
  let rec go i =
    if i >= n then true
    else
      let b = Char.code (String.unsafe_get s i) in
      if b < 0x80 then go (i + 1)
      else
        let cont k lo hi =
          i + k < n
          && (let c = Char.code s.[i + 1] in c >= lo && c <= hi)
          && (k < 2 || (let c = Char.code s.[i + 2] in c >= 0x80 && c <= 0xBF))
          && (k < 3 || (let c = Char.code s.[i + 3] in c >= 0x80 && c <= 0xBF)) in
        if b >= 0xC2 && b <= 0xDF then cont 1 0x80 0xBF && go (i + 2)
        else if b = 0xE0 then cont 2 0xA0 0xBF && go (i + 3)
        else if b = 0xED then cont 2 0x80 0x9F && go (i + 3)
        else if b >= 0xE1 && b <= 0xEF then cont 2 0x80 0xBF && go (i + 3)
        else if b = 0xF0 then cont 3 0x90 0xBF && go (i + 4)
        else if b = 0xF4 then cont 3 0x80 0x8F && go (i + 4)
        else if b >= 0xF1 && b <= 0xF3 then cont 3 0x80 0xBF && go (i + 4)
        else false in
  go from

(* the encoding, and where the content starts (after a byte order mark) *)
let sniff ?transport s =
  let n = String.length s in
  if n >= 3 && String.sub s 0 3 = "\xEF\xBB\xBF" then (Utf8, 3)
  else if n >= 2 && String.sub s 0 2 = "\xFE\xFF" then (Utf16be, 2)
  else if n >= 2 && String.sub s 0 2 = "\xFF\xFE" then (Utf16le, 2)
  else match Option.bind transport of_label with
    | Some e -> (e, 0)
    | None ->
      match prescan s with
      | Some e -> (e, 0)
      | None -> ((if valid_utf8 s then Utf8 else Windows_1252), 0)

(* ---- the Encoding Standard's decoders: a byte at a time (-1: the end of
   the queue), their state kept between chunks (streaming), bytes given
   back to the queue where the Standard restores them ---- *)

exception Fatal

let indexes = lazy (
  let h = Hashtbl.create 64 in
  List.iter (fun (n, packed) -> Hashtbl.replace h n packed) Encoding_data.indexes;
  h)

(* index [name]'s code point for [pointer], if any *)
let index_cp name pointer =
  match Hashtbl.find_opt (Lazy.force indexes) name with
  | Some t when pointer >= 0 && 3 * pointer + 2 < String.length t ->
    let c = (Char.code t.[3 * pointer] lsl 16) lor (Char.code t.[3 * pointer + 1] lsl 8) lor Char.code t.[3 * pointer + 2] in
    if c = 0xFFFFFF then None else Some c
  | _ -> None

(* gb18030's ranges: the code point for a four-byte pointer *)
let ranges_cp pointer =
  if (pointer > 39419 && pointer < 189000) || pointer > 1237575 then None
  else if pointer = 7457 then Some 0xE7C7
  else begin
    let r = Encoding_data.gb18030_ranges in
    let k = ref 0 in
    Array.iteri (fun i (p, _) -> if p <= pointer then k := i) r;
    let off, cp = r.(!k) in
    Some (cp + pointer - off)
  end

type decoder = {
  enc : t;
  fatal : bool;
  mutable lead : int; mutable second : int; mutable third : int;      (* the multi-byte decoders' *)
  mutable need : int; mutable seen : int; mutable cp : int; mutable lower : int; mutable upper : int;   (* UTF-8's *)
  mutable lead_surrogate : int; mutable lead_byte : int;                (* UTF-16's (-1: none) *)
  mutable jis0212 : bool;                                               (* EUC-JP's *)
  mutable state : int; mutable out_state : int; mutable out_flag : bool;   (* ISO-2022-JP's *)
  mutable replaced : bool;                                              (* the replacement decoder's error given *)
}

let decoder ?(fatal = false) enc =
  { enc; fatal; lead = 0; second = 0; third = 0; need = 0; seen = 0; cp = 0; lower = 0x80; upper = 0xBF;
    lead_surrogate = -1; lead_byte = -1; jis0212 = false; state = 0; out_state = 0; out_flag = false; replaced = false }

type step = Cp of int | Two of int * int | Continue | Error | Finished

let ascii b = b >= 0 && b < 0x80
let between b lo hi = b >= lo && b <= hi

(* the ISO-2022-JP decoder's states *)
let st_ascii = 0 and st_roman = 1 and st_kata = 2 and st_lead = 3 and st_trail = 4 and st_esc_start = 5 and st_esc = 6

(* one step: [push] gives bytes back to the front of the queue *)
let step d ~push b =
  let eoq = b < 0 in
  match d.enc with
  | Utf8 ->
    if eoq then (if d.need <> 0 then (d.need <- 0; Error) else Finished)
    else if d.need = 0 then begin
      if b < 0x80 then Cp b
      else if between b 0xC2 0xDF then (d.need <- 1; d.cp <- b land 0x1F; Continue)
      else if between b 0xE0 0xEF then begin
        if b = 0xE0 then d.lower <- 0xA0;
        if b = 0xED then d.upper <- 0x9F;
        d.need <- 2; d.cp <- b land 0xF; Continue
      end else if between b 0xF0 0xF4 then begin
        if b = 0xF0 then d.lower <- 0x90;
        if b = 0xF4 then d.upper <- 0x8F;
        d.need <- 3; d.cp <- b land 7; Continue
      end else Error
    end else if b < d.lower || b > d.upper then begin
      d.cp <- 0; d.need <- 0; d.seen <- 0; d.lower <- 0x80; d.upper <- 0xBF;
      push [ b ]; Error
    end else begin
      d.lower <- 0x80; d.upper <- 0xBF;
      d.cp <- (d.cp lsl 6) lor (b land 0x3F);
      d.seen <- d.seen + 1;
      if d.seen = d.need then (let c = d.cp in d.cp <- 0; d.need <- 0; d.seen <- 0; Cp c) else Continue
    end
  | Windows_1252 | Single _ ->
    if eoq then Finished
    else if b < 0x80 then Cp b
    else (match index_cp (String.lowercase_ascii (name d.enc)) (b - 0x80) with Some c -> Cp c | None -> Error)
  | X_user_defined -> if eoq then Finished else if b < 0x80 then Cp b else Cp (0xF780 + b - 0x80)
  | Replacement -> if eoq then Finished else if d.replaced then Finished else (d.replaced <- true; Error)
  | Utf16le | Utf16be ->
    if eoq then (if d.lead_byte >= 0 || d.lead_surrogate >= 0 then (d.lead_byte <- -1; d.lead_surrogate <- -1; Error) else Finished)
    else if d.lead_byte < 0 then (d.lead_byte <- b; Continue)
    else begin
      let u = if d.enc = Utf16be then (d.lead_byte lsl 8) + b else (b lsl 8) + d.lead_byte in
      d.lead_byte <- -1;
      if d.lead_surrogate >= 0 then begin
        let l = d.lead_surrogate in
        d.lead_surrogate <- -1;
        if between u 0xDC00 0xDFFF then Cp (0x10000 + ((l - 0xD800) lsl 10) + (u - 0xDC00))
        else begin
          (* the unit given back as its two bytes *)
          push (if d.enc = Utf16be then [ u lsr 8; u land 255 ] else [ u land 255; u lsr 8 ]); Error
        end
      end
      else if between u 0xD800 0xDBFF then (d.lead_surrogate <- u; Continue)
      else if between u 0xDC00 0xDFFF then Error
      else Cp u
    end
  | Gbk | Gb18030 ->
    if eoq then (if d.lead = 0 && d.second = 0 && d.third = 0 then Finished else (d.lead <- 0; d.second <- 0; d.third <- 0; Error))
    else if d.third <> 0 then begin
      if not (between b 0x30 0x39) then begin
        push [ d.second; d.third; b ]; d.lead <- 0; d.second <- 0; d.third <- 0; Error
      end else begin
        let p = (((d.lead - 0x81) * 10 + d.second - 0x30) * 126 + d.third - 0x81) * 10 + b - 0x30 in
        d.lead <- 0; d.second <- 0; d.third <- 0;
        match ranges_cp p with Some c -> Cp c | None -> Error
      end
    end
    else if d.second <> 0 then begin
      if between b 0x81 0xFE then (d.third <- b; Continue)
      else (push [ d.second; b ]; d.lead <- 0; d.second <- 0; Error)
    end
    else if d.lead <> 0 then begin
      if between b 0x30 0x39 then (d.second <- b; Continue)
      else begin
        let l = d.lead in
        d.lead <- 0;
        let off = if b < 0x7F then 0x40 else 0x41 in
        let c = if between b 0x40 0x7E || between b 0x80 0xFE then index_cp "gb18030" ((l - 0x81) * 190 + (b - off)) else None in
        match c with Some c -> Cp c | None -> (if ascii b then push [ b ]); Error
      end
    end
    else if ascii b then Cp b
    else if b = 0x80 then Cp 0x20AC
    else if between b 0x81 0xFE then (d.lead <- b; Continue)
    else Error
  | Big5 ->
    if eoq then (if d.lead <> 0 then (d.lead <- 0; Error) else Finished)
    else if d.lead <> 0 then begin
      let l = d.lead in
      d.lead <- 0;
      let off = if b < 0x7F then 0x40 else 0x62 in
      let p = if between b 0x40 0x7E || between b 0xA1 0xFE then (l - 0x81) * 157 + (b - off) else -1 in
      match p with
      | 1133 -> Two (0x00CA, 0x0304) | 1135 -> Two (0x00CA, 0x030C)
      | 1164 -> Two (0x00EA, 0x0304) | 1166 -> Two (0x00EA, 0x030C)
      | _ ->
        match (if p >= 0 then index_cp "big5" p else None) with
        | Some c -> Cp c
        | None -> (if ascii b then push [ b ]); Error
    end
    else if ascii b then Cp b
    else if between b 0x81 0xFE then (d.lead <- b; Continue)
    else Error
  | Euc_jp ->
    if eoq then (if d.lead <> 0 then (d.lead <- 0; Error) else Finished)
    else if d.lead = 0x8E && between b 0xA1 0xDF then (d.lead <- 0; Cp (0xFF61 - 0xA1 + b))
    else if d.lead = 0x8F && between b 0xA1 0xFE then (d.jis0212 <- true; d.lead <- b; Continue)
    else if d.lead <> 0 then begin
      let l = d.lead in
      d.lead <- 0;
      let c = if between l 0xA1 0xFE && between b 0xA1 0xFE
        then index_cp (if d.jis0212 then "jis0212" else "jis0208") ((l - 0xA1) * 94 + b - 0xA1) else None in
      d.jis0212 <- false;
      match c with Some c -> Cp c | None -> (if ascii b then push [ b ]); Error
    end
    else if ascii b then Cp b
    else if b = 0x8E || b = 0x8F || between b 0xA1 0xFE then (d.lead <- b; Continue)
    else Error
  | Shift_jis ->
    if eoq then (if d.lead <> 0 then (d.lead <- 0; Error) else Finished)
    else if d.lead <> 0 then begin
      let l = d.lead in
      d.lead <- 0;
      let off = if b < 0x7F then 0x40 else 0x41 and lead_off = if l < 0xA0 then 0x81 else 0xC1 in
      let p = if between b 0x40 0x7E || between b 0x80 0xFC then (l - lead_off) * 188 + b - off else -1 in
      if between p 8836 10715 then Cp (0xE000 - 8836 + p)
      else match (if p >= 0 then index_cp "jis0208" p else None) with
        | Some c -> Cp c
        | None -> (if ascii b then push [ b ]); Error
    end
    else if ascii b || b = 0x80 then Cp b
    else if between b 0xA1 0xDF then Cp (0xFF61 - 0xA1 + b)
    else if between b 0x81 0x9F || between b 0xE0 0xFC then (d.lead <- b; Continue)
    else Error
  | Euc_kr ->
    if eoq then (if d.lead <> 0 then (d.lead <- 0; Error) else Finished)
    else if d.lead <> 0 then begin
      let l = d.lead in
      d.lead <- 0;
      match (if between b 0x41 0xFE then index_cp "euc-kr" ((l - 0x81) * 190 + (b - 0x41)) else None) with
      | Some c -> Cp c
      | None -> (if ascii b then push [ b ]); Error
    end
    else if ascii b then Cp b
    else if between b 0x81 0xFE then (d.lead <- b; Continue)
    else Error
  | Iso_2022_jp ->
    let st = d.state in
    if st = st_ascii || st = st_roman || st = st_kata then begin
      if eoq then Finished
      else if b = 0x1B then (d.state <- st_esc_start; Continue)
      else begin
        d.out_flag <- false;
        if st = st_ascii then (if between b 0 0x7F && b <> 0x0E && b <> 0x0F then Cp b else Error)
        else if st = st_roman then
          (if b = 0x5C then Cp 0xA5 else if b = 0x7E then Cp 0x203E
           else if between b 0 0x7F && b <> 0x0E && b <> 0x0F then Cp b else Error)
        else (if between b 0x21 0x5F then Cp (0xFF61 - 0x21 + b) else Error)
      end
    end
    else if st = st_lead then begin
      if eoq then Finished
      else if b = 0x1B then (d.state <- st_esc_start; Continue)
      else if between b 0x21 0x7E then (d.out_flag <- false; d.lead <- b; d.state <- st_trail; Continue)
      else (d.out_flag <- false; Error)
    end
    else if st = st_trail then begin
      if eoq then (d.state <- st_lead; Error)
      else if b = 0x1B then (d.state <- st_esc_start; Error)
      else begin
        d.state <- st_lead;
        if between b 0x21 0x7E then
          (match index_cp "jis0208" ((d.lead - 0x21) * 94 + b - 0x21) with Some c -> Cp c | None -> Error)
        else Error
      end
    end
    else if st = st_esc_start then begin
      if b = 0x24 || b = 0x28 then (d.lead <- b; d.state <- st_esc; Continue)
      else begin
        if not eoq then push [ b ];
        d.out_flag <- false; d.state <- d.out_state; Error
      end
    end
    else begin
      (* the escape *)
      let l = d.lead in
      d.lead <- 0;
      let next =
        if l = 0x28 && b = 0x42 then Some st_ascii
        else if l = 0x28 && b = 0x4A then Some st_roman
        else if l = 0x28 && b = 0x49 then Some st_kata
        else if l = 0x24 && (b = 0x40 || b = 0x42) then Some st_lead
        else None in
      match next with
      | Some n ->
        d.state <- n; d.out_state <- n;
        let out = d.out_flag in
        d.out_flag <- true;
        if out then Error else Continue
      | None ->
        push (if eoq then [ l ] else [ l; b ]);
        d.out_flag <- false; d.state <- d.out_state; Error
    end

(* the bytes of [s] from [from] decoded into [buf], [flush]: the queue's
   end at the end (else the decoder keeps what it waits for); fatal: an
   error raises Fatal *)
let run d ?(from = 0) ~flush buf s =
  let n = String.length s in
  let pushed = ref [] and i = ref from in
  let push l = pushed := l @ !pushed in
  let emit = function
    | Cp c -> add_utf8 buf c
    | Two (a, b) -> add_utf8 buf a; add_utf8 buf b
    | Error -> if d.fatal then raise Fatal else add_utf8 buf 0xFFFD
    | Continue | Finished -> () in
  let next () = match !pushed with b :: r -> pushed := r; Some b | [] -> if !i < n then (incr i; Some (Char.code s.[!i - 1])) else None in
  let rec go () = match next () with
    | Some b -> emit (step d ~push b); go ()
    | None -> () in
  go ();
  if flush then begin
    (* the end of the queue, until the decoder is finished *)
    let rec fin k = if k > 0 then match step d ~push (-1) with
        | Finished -> ()
        | r -> emit r; go (); fin (k - 1) in
    fin 8
  end

let decode e ?(from = 0) s =
  match e with
  | Utf8 when valid_utf8 ~from s -> if from = 0 then s else String.sub s from (String.length s - from)
  | Windows_1252 -> decode_1252 (if from = 0 then s else String.sub s from (String.length s - from))
  | _ ->
    let b = Buffer.create (String.length s) in
    run (decoder e) ~from ~flush:true b s;
    Buffer.contents b

let to_utf8 ?transport s =
  let e, from = sniff ?transport s in
  (e, decode e ~from s)
