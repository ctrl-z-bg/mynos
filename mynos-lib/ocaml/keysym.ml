(* X11's keysyms as consoled's raw mode types them: see keysym.mli *)

(* US layout: a character's key (scan code set 1) *)
let char_scan ch =
  let lower = Char.lowercase_ascii ch in
  let find c =
    List.find_map (fun (s, base) -> match String.index_opt s c with
        | Some i -> Some (base + i) | None -> None)
      [ ("1234567890-=", 0x02); ("qwertyuiop[]", 0x10); ("asdfghjkl;'`", 0x1E);
        ("\\zxcvbnm,./", 0x2B) ] in
  match ch with
  | ' ' -> Some 0x39
  | _ -> (match find lower with
      | Some s -> Some s
      | None -> find (match ch with
          | '!' -> '1' | '@' -> '2' | '#' -> '3' | '$' -> '4' | '%' -> '5' | '^' -> '6'
          | '&' -> '7' | '*' -> '8' | '(' -> '9' | ')' -> '0' | '_' -> '-' | '+' -> '='
          | '{' -> '[' | '}' -> ']' | ':' -> ';' | '"' -> '\'' | '~' -> '`' | '|' -> '\\'
          | '<' -> ',' | '>' -> '.' | '?' -> '/' | c -> c))

let utf8 cp =
  let b = Buffer.create 4 in
  Buffer.add_utf_8_uchar b (Uchar.of_int cp);
  Buffer.contents b

type mods = { mutable shift : bool; mutable ctrl : bool; mutable alt : bool }

(* a keysym pressed: its scan code (0xE000 + byte for the grey keys), the
   text it types, the release of that text *)
let press m ks =
  let seq ?(shifted = false) final n release_final =
    if shifted then Some (Printf.sprintf "\027[1;2%c" final, Printf.sprintf "\027[1;2:3%c" final)
    else if release_final = '~' then Some (Printf.sprintf "\027[%d~" n, Printf.sprintf "\027[%d;1:3~" n)
    else Some (Printf.sprintf "\027[%c" final, Printf.sprintf "\027[1;1:3%c" final) in
  let text cp = Some (utf8 cp, Printf.sprintf "\027[%d;1:3u" cp) in
  let ctl c = Some (String.make 1 (Char.chr c), Printf.sprintf "\027[%d;1:3u" c) in
  let arrow final sc =
    sc, (if m.ctrl && m.alt && String.contains "ABCD" final then   (* Ctrl+Alt (+Shift): 7 (8), displayd's workspaces *)
           let k = if m.shift then 8 else 7 in
           Some (Printf.sprintf "\027[1;%d%c" k final, Printf.sprintf "\027[1;%d:3%c" k final)
         else if m.shift && String.contains "ABCDHF" final then seq ~shifted:true final 1 final
         else if m.ctrl && not m.alt then        (* Ctrl-Left...: as xterm, the modifier 5 *)
           Some (Printf.sprintf "\027[1;5%c" final, Printf.sprintf "\027[1;5:3%c" final)
         else seq final 1 final) in
  match ks with
  | 0xff08 -> Some 0x0E, ctl 0x7F                         (* BackSpace *)
  | 0xff09 when m.alt && not m.ctrl ->            (* Alt+Tab: displayd's (mynos-jiee) *)
    Some 0x0F, Some (if m.shift then "\027[9;4u", "\027[9;4:3u" else "\027[9;3u", "\027[9;3:3u")
  | 0xff09 -> Some 0x0F, ctl 9                            (* Tab *)
  | 0xff0d -> Some 0x1C, ctl 13                           (* Return *)
  | 0xff8d -> Some 0xE01C, ctl 13                         (* KP_Enter *)
  | 0xff1b when m.ctrl && m.alt -> Some 0x01, Some ("\027[27;7u", "")   (* displayd's: a window's keys taken (mynos-ep9e) *)
  | 0xff1b -> Some 0x01, ctl 27                           (* Escape *)
  | 0xffff -> Some 0xE053, seq '~' 3 '~'                  (* Delete *)
  | 0xff63 -> Some 0xE052, seq '~' 2 '~'                  (* Insert *)
  | 0xff55 -> Some 0xE049, seq '~' 5 '~'                  (* Page_Up *)
  | 0xff56 -> Some 0xE051, seq '~' 6 '~'                  (* Page_Down *)
  | 0xff52 -> arrow 'A' (Some 0xE048)
  | 0xff54 -> arrow 'B' (Some 0xE050)
  | 0xff53 -> arrow 'C' (Some 0xE04D)
  | 0xff51 -> arrow 'D' (Some 0xE04B)
  | 0xff50 -> arrow 'H' (Some 0xE047)
  | 0xff57 ->
    if m.ctrl && m.alt then Some 0xE04F, Some ("\027[1;7F", "\027[1;7:3F")   (* the session ends *)
    else arrow 'F' (Some 0xE04F)
  (* (F1-F12: their text too, the console's (consoled: ESC [ 11..24 ~,
     xterm's numbers, 16 and 22 skipped): a window reading the keys as
     text had none of them, Ariadne's F11) *)
  | k when k >= 0xffbe && k <= 0xffc7 ->
    Some (0x3B + k - 0xffbe), seq '~' [| 11; 12; 13; 14; 15; 17; 18; 19; 20; 21 |].(k - 0xffbe) '~'   (* F1-F10 *)
  | 0xffc8 -> Some 0x57, seq '~' 23 '~' | 0xffc9 -> Some 0x58, seq '~' 24 '~'   (* F11, F12 *)
  | 0xffe1 -> Some 0x2A, None | 0xffe2 -> Some 0x36, None                   (* Shift *)
  | 0xffe3 -> Some 0x1D, None | 0xffe4 -> Some 0xE01D, None                 (* Control *)
  | 0xffe9 | 0xffe7 -> Some 0x38, None                                      (* Alt, Meta *)
  | 0xffea | 0xfe03 -> Some 0xE038, None                                    (* AltGr *)
  | 0xffeb -> Some 0xE05B, None                                             (* Super *)
  | 0xffe5 -> Some 0x3A, None                                               (* Caps_Lock *)
  | k when (k >= 0x20 && k <= 0x7E) || (k >= 0xA0 && k <= 0xFF) || (k lsr 24 = 1) ->
    let cp = if k >= 0x01000000 then k land 0xFFFFFF else k in
    let sc = if cp < 0x80 then char_scan (Char.chr cp) else None in
    if m.ctrl && not m.alt && cp < 0x80 && Char.lowercase_ascii (Char.chr cp) >= 'a'
       && Char.lowercase_ascii (Char.chr cp) <= 'z' then
      sc, ctl (Char.code (Char.lowercase_ascii (Char.chr cp)) land 0x1F)
    else if m.alt && not m.ctrl then sc, None
    else sc, text cp
  | _ -> None, None

let scan_seq ?(release = false) sc =
  let v = if sc >= 0xE000 then 0xE000 + ((sc land 0xFF) lor (if release then 0x80 else 0))
    else sc lor (if release then 0x80 else 0) in
  Printf.sprintf "\027[>%dk" v

(* {1 Dead keys} *)

(* by keysym, 0xFE50 on: the accent by itself, then each letter and the
   letter with it *)
let accents = [|
  "`", "aàeèiìoòuùnǹwẁyỳAÀEÈIÌOÒUÙNǸWẀYỲ";
  "´", "aáeéiíoóuúyýcćlĺnńrŕsśzźgǵwẃæǽøǿAÁEÉIÍOÓUÚYÝCĆLĹNŃRŔSŚZŹGǴWẂÆǼØǾ";
  "^", "aâeêiîoôuûcĉgĝhĥjĵsŝwŵyŷzẑAÂEÊIÎOÔUÛCĈGĜHĤJĴSŜWŴYŶZẐ";
  "~", "aãnñoõiĩuũeẽyỹAÃNÑOÕIĨUŨEẼYỸ";
  "¯", "aāeēiīoōuūyȳAĀEĒIĪOŌUŪYȲ";
  "˘", "aăeĕgğiĭoŏuŭAĂEĔGĞIĬOŎUŬ";
  "˙", "cċeėgġzżaȧoȯnṅsṡCĊEĖGĠIİZŻAȦOȮNṄSṠ";
  "¨", "aäeëiïoöuüyÿwẅAÄEËIÏOÖUÜYŸWẄ";
  "°", "aåuůAÅUŮ";
  "˝", "oőuűOŐUŰ";
  "ˇ", "cčdďeělľnňrřsštťzžaǎgǧCČDĎEĚLĽNŇRŘSŠTŤZŽAǍGǦ";
  "¸", "cçgģkķlļnņrŗsştţeȩCÇGĢKĶLĻNŅRŖSŞTŢEȨ";
  "˛", "aąeęiįuųoǫAĄEĘIĮUŲOǪ" |]

let points s =
  let rec go i = if i >= String.length s then [] else
      let d = String.get_utf_8_uchar s i in
      Uchar.to_int (Uchar.utf_decode_uchar d) :: go (i + Uchar.utf_decode_length d) in
  go 0

let of_point cp = if cp < 0x100 then cp else 0x01000000 + cp

let is_dead ks = ks >= 0xFE50 && ks < 0xFE50 + Array.length accents
let alone d = of_point (List.hd (points (fst accents.(d - 0xFE50))))

let compose d ks =
  let cp = if ks >= 0x01000000 then ks land 0xFFFFFF else ks in
  let rec find = function
    | base :: whole :: rest -> if base = cp then Some (of_point whole) else find rest
    | _ -> None in
  find (points (snd accents.(d - 0xFE50)))

let accented held ks =
  let d = !held in
  if is_dead ks then
    if d = 0 then begin held := ks; [] end
    else if d = ks then begin held := 0; [ alone d ] end
    else begin held := ks; [ alone d ] end
  else if d = 0 || ks = 0 || (ks >= 0xFFE1 && ks <= 0xFFEE) || (ks >= 0xFE01 && ks <= 0xFE0F) || ks = 0xFF7E
  then [ ks ]                                      (* (Shift for the letter: not yet) *)
  else begin
    held := 0;
    match ks with
    | 0x20 -> [ alone d ]
    | 0xFF08 | 0xFF1B -> []                        (* BackSpace, Escape: the accent taken back *)
    | k when k > 0xFF00 && k < 0x10000 -> [ k ]
    | k -> match compose d k with Some c -> [ c ] | None -> [ alone d; k ]
  end
