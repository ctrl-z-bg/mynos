(* Ariadne's core, checked: the test pages' text against the expected
   dumps, URLs, a deep tree. The same program runs on the host (make -C
   ariadne test) and in MyNOS, as init.byte of its own RAM disk
   (tests/ariadne, a boot of tools/run-tests.sh).

     run_tests              every check
     run_tests --print NAME the dump of the test page NAME (to write its
                            expected text: tests/expected/NAME.txt) *)

let dump_of html = Text.to_text (Text.of_dom (Html.parse html))

(* a page laid out 800 pixels wide, with its <style> sheets (no network) *)
let layout_of html =
  let doc = Html.parse html in
  let sheets = List.concat_map (function
      | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
      | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
  Layout.dump (Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc)

let failures = ref 0

let check what ok =
  Printf.printf "ariadne: %-52s %s\n%!" what (if ok then "ok" else "FAIL");
  if not ok then incr failures

(* the first line that differs, to say what went wrong *)
let first_difference a b =
  let la = String.split_on_char '\n' a and lb = String.split_on_char '\n' b in
  let rec go i la lb = match la, lb with
    | x :: ra, y :: rb -> if x = y then go (i + 1) ra rb else Some (i, x, y)
    | x :: _, [] -> Some (i, x, "(nothing)")
    | [], y :: _ -> Some (i, "(nothing)", y)
    | [], [] -> None in
  go 1 la lb

let pages () =
  List.iter (fun (name, html) ->
      match List.assoc_opt name Expected.expected with
      | None -> check ("page " ^ name ^ ": has an expected text") false
      | Some want ->
        let got = dump_of html in
        check ("page " ^ name) (got = want);
        match first_difference got want with
        | Some (i, g, w) when got <> want ->
          Printf.printf "ariadne:   line %d: got      %S\nariadne:   line %d: expected %S\n" i g i w
        | _ -> ()) Pages.pages

let layouts () =
  List.iter (fun (name, html) ->
      match List.assoc_opt name Expected_layout.expected_layout with
      | None -> check ("layout " ^ name ^ ": has an expected display list") false
      | Some want ->
        let got = layout_of html in
        check ("layout " ^ name) (got = want);
        match first_difference got want with
        | Some (i, g, w) when got <> want ->
          Printf.printf "ariadne:   line %d: got      %S\nariadne:   line %d: expected %S\n" i g i w
        | _ -> ()) Pages.pages

let urls () =
  let r = Url.resolve in
  (* the HTTP cache (RFC 9111) *)
  check "http cache: an IMF-fixdate" (Httpcache.http_date "Sun, 06 Nov 1994 08:49:37 GMT" = Some 784111777.);
  check "http cache: an RFC 850 date" (Httpcache.http_date "Sunday, 06-Nov-94 08:49:37 GMT" = Some 784111777.);
  check "http cache: an asctime date" (Httpcache.http_date "Sun Nov  6 08:49:37 1994" = Some 784111777.);
  (let a h = { Httpcache.status = 200; reason = "OK"; headers = h; body = "x" } in
   check "http cache: max-age" (Httpcache.lifetime (a [ "cache-control", "public, max-age=600" ]) = 600.);
   check "http cache: the heuristic, a tenth" (Httpcache.lifetime (a [ "date", "Sun, 06 Nov 1994 08:49:37 GMT";
     "last-modified", "Sun, 06 Nov 1994 06:49:37 GMT" ]) = 720.);
   check "http cache: no-store not kept" (not (Httpcache.storable ~req:[] (a [ "cache-control", "no-store, max-age=60" ])));
   let calls = ref 0 in
   let call extra = incr calls;
     if List.mem_assoc "If-None-Match" extra then { Httpcache.status = 304; reason = "Not Modified"; headers = [ "etag", "\"v1\"" ]; body = "" }
     else a [ "cache-control", "max-age=10"; "etag", "\"v1\"" ] in
   let t = ref 1000. in
   let get () = Httpcache.request ~meth:"GET" ~url:"https://t.example/x.js" ~req:[] ~now:(fun () -> !t) ~call () in
   let r1 = get () in let r2 = get () in
   t := 2000.;
   let r3 = get () in
   check "http cache: fresh from the cache, then revalidated" (r1.body = "x" && r2.body = "x" && r3.body = "x" && r3.status = 200 && !calls = 2);
   let before = !calls in
   ignore (Httpcache.request ~meth:"GET" ~url:"https://t.example/x.js" ~req:[ "if-none-match", "\"v0\"" ] ~now:(fun () -> !t) ~call ());
   check "http cache: a request's own conditional headers go to the network" (!calls = before + 1);
   Httpcache.clear ());
  check "url: a relative link" (r "https://a.org/x/y.html" "z.html" = "https://a.org/x/z.html");
  check "url: dots" (r "https://a.org/x/y/" "../z" = "https://a.org/x/z");
  check "url: an absolute path" (r "https://a.org/x/y" "/z?q=1" = "https://a.org/z?q=1");
  check "url: a fragment" (r "https://a.org/x#old" "#new" = "https://a.org/x#new");
  check "url: no scheme" (r "https://a.org/x" "//b.org/y" = "https://b.org/y");
  check "url: a test page's link" (r "about:test/basic" "lists.html" = "about:test/lists.html");
  check "url: what was typed" (Url.of_typed "example.com" = "https://example.com"
                               && Url.of_typed "/home/user/a.html" = "file:/home/user/a.html")

(* the bytes' encoding, found and decoded *)
let encodings () =
  let enc ?transport s = fst (Encoding.sniff ?transport s) in
  check "encoding: a byte order mark" (enc "\xEF\xBB\xBFx" = Encoding.Utf8 && enc "\xFF\xFEx\000" = Encoding.Utf16le);
  check "encoding: the HTTP header's charset" (enc ~transport:"ISO-8859-1" "caf\xC3\xA9" = Encoding.Windows_1252);
  check "encoding: <meta charset>" (enc "<html><meta charset=\"latin1\">caf\xC3\xA9" = Encoding.Windows_1252);
  check "encoding: <meta http-equiv>"
    (enc "<meta http-equiv=Content-Type content='text/html; charset=windows-1252'>" = Encoding.Windows_1252);
  check "encoding: a <meta> inside a comment is not read"
    (enc "<!-- <meta charset=latin1> -->caf\xC3\xA9" = Encoding.Utf8);
  check "encoding: valid UTF-8 guessed, else windows-1252"
    (enc "caf\xC3\xA9" = Encoding.Utf8 && enc "caf\xE9" = Encoding.Windows_1252);
  check "encoding: windows-1252 decoded" (snd (Encoding.to_utf8 "\x80 caf\xE9") = "\xE2\x82\xAC caf\xC3\xA9");
  check "encoding: bad UTF-8 becomes U+FFFD"
    (Encoding.decode Encoding.Utf8 "a\xC3(\xF0\x9F\x98" = "a\xEF\xBF\xBD(\xEF\xBF\xBD");
  check "encoding: UTF-16 with a surrogate pair"
    (Encoding.decode Encoding.Utf16le "A\000\x3D\xD8\x00\xDE" = "A\xF0\x9F\x98\x80");
  let dec label bytes = Encoding.decode (Option.get (Encoding.of_label label)) bytes in
  check "encoding: the Standard's legacy decoders (Japanese, Korean, Chinese, Cyrillic)"
    (dec "shift_jis" "\x82\xa0" = "\xE3\x81\x82" && dec "euc-jp" "\xA4\xA2" = "\xE3\x81\x82"
     && dec "iso-2022-jp" "\x1B$B\x24\x22\x1B(B" = "\xE3\x81\x82" && dec "euc-kr" "\xB0\xA1" = "\xEA\xB0\x80"
     && dec "gbk" "\xC4\xE3" = "\xE4\xBD\xA0" && dec "gb18030" "\x81\x30\x81\x30" = "\xC2\x80"
     && dec "big5" "\xA4\x40" = "\xE4\xB8\x80" && dec "big5" "\x88\x62" = "\xC3\x8A\xCC\x84"
     && dec "windows-1251" "\xC0" = "\xD0\x90" && Encoding.of_label " Latin1 " = Some Encoding.Windows_1252);
  check "encoding: errors replaced, or fatal"
    (dec "shift_jis" "\x82" = "\xEF\xBF\xBD"
     && (match Encoding.run (Encoding.decoder ~fatal:true Encoding.Euc_kr) ~flush:true (Buffer.create 4) "\xFF" with
         | () -> false | exception Encoding.Fatal -> true))

(* the fonts: values checked against fontTools *)
let fonts () =
  match Fonts.face "LiberationSans-Regular.ttf" with
  | None -> check "fonts: LiberationSans-Regular.ttf found" false
  | Some t ->
    let gi c = Ttf.glyph_index t c in
    check "ttf: cmap (A, e acute, alpha)" (gi 0x41 = 36 && gi 0xE9 = 171 && gi 0x3B1 = 867);
    check "ttf: advances" (Ttf.advance t 36 = 1366 && Ttf.advance t 68 = 1139);
    check "ttf: kerning (A V)" (Ttf.kern t 36 57 = -152);
    check "ttf: a composite glyph has contours" (Ttf.contours t 171 <> []);
    (* GSUB's ligatures (fontd's, by lookup): "fi" one glyph, a longer one
       first in its list taken when its components follow, others left *)
    let lig = Hashtbl.create 4 in
    Hashtbl.replace lig 10 [ ([| 11; 12 |], 90); ([| 11 |], 91) ];
    let lt = Ttf.of_remote ~ligatures:[| lig |] ~upem:1000 ~ascent:800 ~descent:(-200) ~line_gap:0 ~glyphs:100
        ~cmap:(fun _ -> 0) ~kerning:(Hashtbl.create 1) ~advance:(fun _ -> 500) ~raster:(fun _ _ -> Ttf.empty) () in
    check "ttf: ligatures (10 11 12 -> 90, 10 11 -> 91, others kept)"
      (Ttf.ligate lt [| 10; 11; 12; 5; 10; 11; 7; 10 |] = [| 90; 5; 91; 7; 10 |]);
    let b = Ttf.rasterize t 36 ~size:16 in
    let inked = String.fold_left (fun k c -> if Char.code c < 128 then k + 1 else k) 0 b.grey in
    check "ttf: A at 16 px is 11 x 12 (its top: 11.008 px), partly inked" (b.width = 11 && b.height = 12 && inked > 10 && inked < 100);
    let f = Fonts.get ~family:Fonts.Sans ~bold:false ~italic:false ~size:16 in
    check "fonts: AV at 16 px, kerned" (Fonts.width f "AV" = 20);
    check "fonts: families" (Fonts.family_of "Arial, sans-serif" = Fonts.Sans
                             && Fonts.family_of "'Linux Libertine','Georgia',serif" = Fonts.Serif
                             && Fonts.family_of "monospace" = Fonts.Mono)

(* an img's source: <picture>, src, srcset (M4) *)
let sources () =
  let first_img html =
    Option.get (Dom.find (fun n -> Dom.is_html n "img") (Html.parse html)) in
  let src ?vw html = Layout.img_source ?vw (first_img html) in
  check "img: src" (src {|<img src="a.png" srcset="b.png 2x">|} = Some "a.png");
  check "img: srcset by density" (src {|<img srcset="a.png 2x, b.png 1x, c.png 1.5x">|} = Some "b.png");
  check "img: srcset by width" (src ~vw:500 {|<img srcset="s.jpg 320w, m.jpg 640w, l.jpg 1280w">|} = Some "m.jpg"
                                && src ~vw:2000 {|<img srcset="s.jpg 320w, l.jpg 1280w">|} = Some "l.jpg");
  check "img: picture: WebP (imaged decodes it)"
    (src {|<picture><source srcset="a.webp" type="image/webp"><source srcset="a.jpg" type="image/jpeg"><img src="z.png"></picture>|}
     = Some "a.webp");
  check "img: picture: not AVIF"
    (src {|<picture><source srcset="a.avif" type="image/avif"><source srcset="a.jpg" type="image/jpeg"><img src="z.png"></picture>|}
     = Some "a.jpg");
  (* opacity (CSS Color 4): an element's items drawn with it, nested ones
     multiplied; a translucent background's alpha kept *)
  (let d = layout_of {|<style>body{margin:0}#a{opacity:.5;background:#f00;height:20px}#b{opacity:.5}#b p{margin:0;opacity:50%;background:#00f;height:10px}#c{background:rgba(0,0,0,.05);height:5px}</style><div id=a>hi</div><div id=b><p></p></div><div id=c></div>|} in
   let has sub = let n = String.length d and m = String.length sub in
     let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
   check "opacity: a box and its text at half, one group blended once (they overlap)"
     (has "group 0,0 800x20 matrix(1,0,0,1,0,0) 2 items alpha 128");
   check "opacity: nested, multiplied (a quarter)" (has "#0000ff/40");
   check "opacity: rgba()'s alpha kept for the painter" (has "#000000/0d"));
  (* a cascade made anew gives equal styles (the layout keeps the boxes
     whose style is equal: a script's added sheet must not make them all
     new) *)
  (let html = {|<style>:root{--c:#f00}body{font:16px/1.4 Georgia,serif}.f{display:flex;gap:4px;transform:translateX(2px)}
     .g{display:grid;grid-template-columns:1fr 2fr;background:linear-gradient(red,blue)}
     .p{color:var(--c);opacity:.5;aspect-ratio:2;box-shadow:0 0 2px #000;transition:all .2s}
     @font-face{font-family:X;src:url(x.woff2) format("woff2")} .x{font-family:X,sans-serif}
     a:hover{color:red} li::before{content:"*"}</style>
     <div class=f><p class=p>a</p><span class=x>b</span></div><div class=g><ul><li>c</li></ul></div>|} in
   let doc = Html.parse html in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
       | _ -> []) (Style.sources doc) in
   let a = Style.compute ~width:800 ~height:600 sheets doc and b = Style.compute ~width:800 ~height:600 sheets doc in
   let bad = ref [] in
   Dom.iter (fun n -> match Style.get a n, Style.get b n with
       | Some x, Some y -> (match x = y with
           | true -> ()
           | false -> bad := Dom.name n :: !bad
           | exception Invalid_argument m -> bad := (Dom.name n ^ " (" ^ m ^ ")") :: !bad)
       | _ -> ()) doc;
   if !bad <> [] then prerr_endline ("unequal: " ^ String.concat ", " !bad);
   check "style: a cascade made anew, its styles equal" (!bad = []));
  (* the processor's representations (mynos-67if): the same values on a
     32-bit OCaml as on a 64-bit one *)
  (let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s))) in
   check "sha1: FIPS 180-4's examples"
     (hex (Sha1.sha1 "abc") = "a9993e364706816aba3e25717850c26c9cd0d89d"
      && hex (Sha1.sha1 "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq") = "84983e441c3bd26ebaae4aa1f95129e5e54670f1"
      && hex (Sha1.sha1 "") = "da39a3ee5e6b4b0d3255bfef95601890afd80709");
   check "sha1: RFC 6455's Sec-WebSocket-Accept"
     (Svg.base64 (Sha1.sha1 ("dGhlIHNhbXBsZSBub25jZQ==" ^ "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")) = "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
   let c = Argb.make 0x80 0x123456 in
   check "argb: 32 bits and none apart"
     (Argb.alpha c = 0x80 && Argb.rgb c = 0x123456 && Argb.to_hex c = "80123456"
      && Argb.alpha (Argb.opaque 0xFFFFFF) = 255 && Argb.rgb (Argb.opaque 0xFFFFFF) = 0xFFFFFF
      && not (Argb.equal Argb.none (Argb.opaque 0xFFFFFF)) && Argb.is_none Argb.none
      && not (Argb.is_none (Argb.opaque 0xFFFFFF)) && Argb.alpha (Argb.of_rgb 0xABCDEF) = 0
      && compare (Argb.make 0xFF 0) (Argb.make 0x7F 0) <> 0));
  (* two styles compared without their custom properties (the layout's),
     and with them (the cascade's) *)
  (let a = Style.initial () and b = Style.initial () in
   (* (as the cascade makes one: the parent's map, its own declarations added) *)
   b.custom <- Style.Smap.add "--x" [] b.custom; b.custom_own <- [ ("--x", []) ];
   let c = Style.initial () in c.font_size <- 17.;
   let d = Style.initial () in d.margin.(2) <- Style.Len (1., 0.);
   check "style: equal but for custom properties" (Style.equal_but_custom a b && not (Style.equal a b));
   check "style: a field differing, not equal" (not (Style.equal_but_custom a c) && not (Style.equal_but_custom a d)
                                                 && Style.equal a (Style.initial ())));
  (* a sheet's rules inserted or removed (a script's insertRule): the
     elements their subjects may be rechecked, the others' styles kept;
     the same as a cascade of all (Style.sheet_targets, mynos-3a9g.89) *)
  (let doc = Html.parse {|<div class=a id=x><p class=c>x</p><span class=d>y</span></div><div class=e><p>z</p><i>w</i></div>|} in
   let base = ".a{color:red} .b{margin:1px} p{padding:1px}" in
   let all_equal (s1 : Style.styles) (s2 : Style.styles) =
     let ok = ref true in
     Dom.iter (fun n -> match Style.get s1 n, Style.get s2 n with
         | Some x, Some y -> (try if x <> y then ok := false with Invalid_argument _ -> ())
         | None, None -> ()
         | _ -> ok := false;
         (* (and their ::before's and ::after's) *)
         List.iter (fun w -> match Style.pseudo s1 n w, Style.pseudo s2 n w with
             | Some (x, tx), Some (y, ty) -> (try if x <> y || tx <> ty then ok := false with Invalid_argument _ -> ())
             | None, None -> ()
             | _ -> ok := false) [ "before"; "after" ]) doc;
     !ok in
   let restyled ?(memo = false) css =
     let parse x = Style.number (Style.parse_sheet_unnumbered ~memo x) in
     let a = [ parse base ] and b = [ parse css ] in
     let s0 = Style.compute ~width:800 ~height:600 a doc in
     match Style.sheet_targets ~styles:s0 a b with
     | None -> None
     | Some t ->
       let e () = Hashtbl.create 1 in
       let s1 = Style.compute ~prev:(s0, e (), e (), e ()) ~targets:t ~width:800 ~height:600 b doc in
       Some (all_equal s1 (Style.compute ~width:800 ~height:600 b doc)) in
   List.iter (fun (what, css, expect) ->
       check ("style: sheet changed, " ^ what) (restyled css = expect);
       check ("style: sheet changed, by its rules' parts, " ^ what) (restyled ~memo:true css = expect))
     [ "a rule inserted first", ".c{color:blue} " ^ base, Some true;
       "an inherited value", base ^ " .e{color:green}", Some true;
       "a rule removed", ".b{margin:1px} p{padding:1px}", Some true;
       "a rule by id, by type", base ^ " #x{color:blue} i{color:blue}", Some true;
       "a rule matching none", base ^ " .zz{color:blue}", Some true;
       "@keyframes none runs", base ^ " @keyframes spin{from{opacity:0}to{opacity:1}}", Some true;
       (* (its element's style and its pseudo-elements' made again) *)
       "a ::before rule", base ^ " p::before{content:'-'}", Some true;
       "an ::after rule by class", base ^ " .c::after{content:'+';color:blue}", Some true;
       "a ::before rule for any element: all", base ^ " *::before{content:'-'}", None;
       "a rule for any element: all", base ^ " *{color:blue}", None ];
   (* a sheet added or taken out (a <link> arrived, a <style> a script
      added), another kept, one edited at the same time *)
   let lists ?(memo = false) was now =
     let parse x = Style.number (Style.parse_sheet_unnumbered ~memo x) in
     let tbl = Hashtbl.create 4 in
     let get x = match Hashtbl.find_opt tbl x with Some s -> s | None -> let s = parse x in Hashtbl.replace tbl x s; s in
     let a = List.map get was and b = List.map get now in
     let s0 = Style.compute ~width:800 ~height:600 a doc in
     match Style.sheet_targets ~styles:s0 a b with
     | None -> None
     | Some t ->
       let e () = Hashtbl.create 1 in
       let s1 = Style.compute ~prev:(s0, e (), e (), e ()) ~targets:t ~width:800 ~height:600 b doc in
       Some (all_equal s1 (Style.compute ~width:800 ~height:600 b doc)) in
   let other = ".e{color:green} i{margin:2px}" in
   List.iter (fun (what, was, now, expect) ->
       check ("style: sheets changed, " ^ what) (lists was now = expect);
       check ("style: sheets changed, by their rules' parts, " ^ what) (lists ~memo:true was now = expect))
     [ "one added last", [ base ], [ base; other ], Some true;
       "one added first", [ base ], [ other; base ], Some true;
       "one taken out", [ other; base ], [ base ], Some true;
       "one added, another edited", [ base; ".c{color:blue}" ], [ base; ".c{color:red}"; other ], Some true;
       "one with an ::after rule taken out", [ base; ".c::after{content:'+'}" ], [ base ], Some true;
       "one added for any element: all", [ base ], [ base; "*{color:blue}" ], None;
       "reordered: all", [ base; other ], [ other; base ], None ]);
  (* a colour transition from a transparent one: its alpha from 0 (not
     from opaque: rgba(255,255,255,0) to rgba(202,205,207,0.1)) *)
  check "style: interpolating from a transparent colour"
    (match Style.interpolate (Css.parse_values "RGBA(255,255,255,0)") (Css.parse_values "rgba(202,205,207,0.1)") 0.5 with
     | Some v -> (match Style.color ~current:0 v with Some c -> Argb.alpha c <= 14 | None -> false)
     | None -> false);
  (* an animation whose element is no longer displayed (an ancestor's
     display: none): ended, not run for nothing (CSS Animations 1 §3);
     displayed again, it runs anew *)
  (let doc = Html.parse {|<div id=w><i id=s class=spin>x</i></div>|} in
   let css = Style.number (Style.parse_sheet_unnumbered "@keyframes k{from{opacity:0}to{opacity:1}} .spin{animation:k 1s infinite}") in
   let w = ref doc in Dom.iter (fun n -> if Dom.attr n "id" = Some "w" then w := n) doc;
   let set_style v = Dom.set_attrs !w ((if v = "" then [] else [ { Dom.name = "style"; value = v; ans = Dom.attr_ns_of_uri None } ]) @ [ { Dom.name = "id"; value = "w"; ans = Dom.attr_ns_of_uri None } ]) in
   ignore (Style.compute ~width:800 ~height:600 [ css ] doc);
   let running () = List.length (Style.running_animations doc) in
   let r0 = running () in
   set_style "display:none";
   ignore (Style.compute ~width:800 ~height:600 [ css ] doc);
   let r1 = running () in
   set_style "";
   ignore (Style.compute ~width:800 ~height:600 [ css ] doc);
   let r2 = running () in
   check "style: an animation under display: none ended, displayed again it runs" (r0 = 1 && r1 = 0 && r2 = 1));
  (* a flex item rechecked (:has() rechecks a change's ancestors): its
     style as the walk makes it, blockified, so the same as kept: its
     subtree not made again (YouTube's watch page, 700 elements at each
     change of its progress bar) *)
  (let doc = Html.parse {|<div id=f style="display:flex"><x-item id=i><p>a</p><p>b</p><p>c</p><p>d</p><span id=s>s</span></x-item></div>|} in
   let css = Style.number (Style.parse_sheet_unnumbered "div:has(.never){margin:3px} span.on{margin:1px} p{padding:1px}") in
   let t = Dom_api.create doc in
   let call op args = Dom_api.call t op args in
   let d = List.hd (call "document" []) in
   let st = Style.compute ~width:800 ~height:600 [ css ] doc in
   ignore (Dom_api.take_dirt t);
   ignore (call "setAttr" [ List.hd (call "byId" [ d; "s" ]); "class"; "on" ]);
   match Dom_api.take_dirt t with
   | Some (roots, checks, changes) ->
     let s1 = Style.compute ~prev:(st, roots, checks, changes) ~width:800 ~height:600 [ css ] doc in
     let computed = snd !Style.last_counts in
     let full = Style.compute ~width:800 ~height:600 [ css ] doc in
     let same = ref true in
     Dom.iter (fun n -> match Style.get s1 n, Style.get full n with
         | Some a, Some b -> if not (Style.equal a b) then same := false
         | None, None -> () | _ -> same := false) doc;
     check "style: a flex item rechecked, blockified as kept: its subtree not restyled" (!same && computed < 5)
   | None -> check "style: a flex item rechecked: not all" false);
  (* a style attribute changed: below its element, an element whose style
     comes out the same keeps its subtree's (mynos-ilyv: Gmail's ~90 a
     Compose, their 3,000-4,700 descendants made again, 98% the same);
     each as a whole restyle makes it: an inherited value changed, one an
     element inherits by "inherit", a class changed with it, a rule that
     reads the style attribute *)
  (let html = {|<div id=r><p class=k><i class=k>c</i></p><section><p>a<b>b</b></p><p class=k><i class=k>c</i></p></section><ul><li>d</li><li>e</li></ul></div>|} in
   let run ?(html = html) name sheet steps =
     let doc = Html.parse html in
     let css = Style.number (Style.parse_sheet_unnumbered sheet) in
     let t = Dom_api.create doc in
     let call op args = Dom_api.call t op args in
     let d = List.hd (call "document" []) in
     let r = List.hd (call "byId" [ d; "r" ]) in
     let st = ref (Style.compute ~width:800 ~height:600 [ css ] doc) in
     ignore (Dom_api.take_dirt t);
     List.iter (fun (what, most) ->
         List.iter (fun (k, v) -> ignore (call "setAttr" [ r; k; v ])) what;
         match Dom_api.take_dirt t with
         | Some (roots, checks, changes) ->
           let s1 = Style.compute ~prev:(!st, roots, checks, changes) ~own:(Dom_api.taken_own t) ~width:800 ~height:600 [ css ] doc in
           let computed = snd !Style.last_counts in
           let full = Style.compute ~width:800 ~height:600 [ css ] doc in
           let same = ref true in
           Dom.iter (fun n -> match Style.get s1 n, Style.get full n with
               | Some a, Some b -> if not (Style.equal a b) then same := false
               | None, None -> () | _ -> same := false) doc;
           (* (and the pseudo-elements') *)
           let pseudos_in (a : Style.styles) (b : Style.styles) = Style.SP.iter (fun k ((x : Style.t), xt) ->
               match Style.SP.find_opt b.Style.pseudos k with
               | Some (y, yt) when xt = yt && Style.equal x y -> ()
               | _ -> same := false) a.Style.pseudos in
           pseudos_in s1 full; pseudos_in full s1;
           check (Printf.sprintf "style: a style attribute changed, %s: as a whole restyle (%d made, at most %d)"
                    name computed most) (!same && computed <= most);
           st := s1
         | None -> check ("style: a style attribute changed, " ^ name ^ ": not all") false) steps in
   let sheet = "p{padding:1px} .k{margin-left:inherit} li{color:green} .on p{padding:2px}" in
   run "its own values" sheet
     [ ([ ("style", "margin-top:5px") ], 2); ([ ("style", "margin-top:6px;width:50%") ], 2); ([ ("style", "opacity:0.5") ], 20) ];
   run "an inherited value" sheet [ ([ ("style", "color:red") ], 20) ];
   run "one inherited by inherit" sheet [ ([ ("style", "margin-left:9px") ], 20) ];
   run "a class with it" sheet [ ([ ("style", "margin-top:5px"); ("class", "on") ], 20) ];
   run "a rule reads it below" ("div[style*=top] p{padding:3px} " ^ sheet)
     [ ([ ("style", "margin-top:5px") ], 20); ([ ("style", "margin-bottom:5px") ], 20) ];
   run "a rule reads it, any element below" ("[style*=top] > *{padding:3px} " ^ sheet) [ ([ ("style", "margin-top:5px") ], 20) ];
   run "a rule reads it, its own" ("[style*=top]{padding:3px} " ^ sheet) [ ([ ("style", "margin-top:5px") ], 2) ];
   run "a rule reads it, a sibling" ("[style*=top] + *{padding:3px} " ^ sheet) [ ([ ("style", "margin-top:5px") ], 20) ];
   (* (a custom property in it, read below: each element below changed,
      the recheck's style its own, the maps compared once; one with a
      transition made again, mynos-x90v) *)
   run "a custom property read below" ("p{padding:var(--x,1px)} b{margin:var(--zz,2px)} " ^ sheet)
     [ ([ ("style", "--x:3px") ], 20); ([ ("style", "--x:4px") ], 20); ([ ("style", "--x:4px;--zz:5px") ], 20);
       ([ ("style", "--x:4px;--zz:6px") ], 20); ([ ("style", "--x:4px;--zz:6px") ], 20); ([ ("style", "") ], 20) ];
   run "a custom property read below, a transition there" ("i{transition:padding 1s;padding:var(--x)} p{padding:var(--x,1px)} " ^ sheet)
     [ ([ ("style", "--x:3px") ], 20); ([ ("style", "--x:4px") ], 20) ];
   (* (a class, its rules' subjects below changed: below each, an element
      whose style comes out the same keeps its subtree's; an inherited
      value, one taken by "inherit", shown and hidden, a ::before, a
      deeper subject, an id, an attribute; mynos-x90v) *)
   let on what = [ ([ ("class", what) ], 20); ([ ("class", "") ], 20) ] in
   run "a class, its subjects' own values" (".on p{padding:5px} " ^ sheet) [ ([ ("class", "on") ], 3); ([ ("class", "") ], 3) ];
   run "a class, its subjects' inherited value" (".on p{color:red} " ^ sheet) (on "on");
   run "a class, its subjects' value taken by inherit" (".on p{margin-left:7px} " ^ sheet) (on "on");
   run "a class, its subjects hidden" (".on p{display:none} " ^ sheet) (on "on");
   run "a class, its subjects' ::before" (".on p::before{content:'x'} .on p{padding:5px} " ^ sheet) (on "on");
   run "a class, subjects in subjects" (".on p{padding:5px} .on p i{color:blue} .on section{margin:1px} " ^ sheet) (on "on");
   (* (its subjects found first, the walk entering them and their
      ancestors alone: a deep one, one in a later subtree, a ::before's) *)
   run "a class, deep subjects alone" (".deep i{padding:5px} " ^ sheet) [ ([ ("class", "deep") ], 2); ([ ("class", "") ], 2) ];
   run "a class, a deep subject's ::before" (".deep b::before{content:'y'} " ^ sheet) [ ([ ("class", "deep") ], 1); ([ ("class", "") ], 1) ];
   run "a class, its own ::before" (".deep::before{content:'z'} " ^ sheet) [ ([ ("class", "deep") ], 1); ([ ("class", "") ], 1) ];
   run "an attribute, a subject's ::after" ("[data-k] ul::after{content:'w'} " ^ sheet)
     [ ([ ("data-k", "a") ], 20); ([ ("data-k", "") ], 20) ];
   (* (a :has()'s anchor above, rechecked and changed: below it, those of
      the same style kept, its rules' subjects below targeted) *)
   run "a class, a :has() anchor above changed" ("body:has(.on){border-top:1px solid} body:has(.on) i{padding:4px} " ^ sheet)
     [ ([ ("class", "on") ], 7); ([ ("class", "") ], 7) ];
   run "a class, a :has() anchor above, an inherited value" ("body:has(.deep){color:red} " ^ sheet)
     [ ([ ("class", "deep") ], 20); ([ ("class", "") ], 20) ];
   run "an attribute, its own value, one below inherits" ("[data-k]{margin-left:3px} " ^ sheet)
     [ ([ ("data-k", "a") ], 4); ([ ("data-k", "") ], 4) ];
   run "a class shows a hidden subtree, subjects in it" ("section{display:none} .deep section{display:block} .deep section i{padding:3px} " ^ sheet)
     [ ([ ("class", "deep") ], 20); ([ ("class", "") ], 20); ([ ("class", "deep") ], 20) ];
   run "a class, subjects by type and class" (".on li{padding:5px} .on .k{margin-top:2px} " ^ sheet) (on "on");
   (* (an attribute before + or ~: the later siblings the rules reach,
      the k-th next or any; their subtrees, or the siblings alone, those
      the rules' subjects may be; Selector.sibling_where. Gmail's had all
      later siblings and their subtrees rechecked, none changed) *)
   let html = {|<div id=r><p>in</p></div><p class=k>a<b>b</b></p><ul><li>d</li><li>e</li></ul><p>c<b>c</b></p><section><p class=k>q<i class=k>i</i></p><ul><li>f</li></ul></section>|} in
   let k = [ ([ ("data-k", "a") ], 20); ([ ("data-k", "") ], 20) ] in
   let k_most n = [ ([ ("data-k", "a") ], n); ([ ("data-k", "") ], n) ] in
   run ~html "an attribute, the next sibling" ("[data-k] + p{padding:3px} " ^ sheet) (k_most 2);
   run ~html "an attribute, the next sibling's inherited value" ("[data-k] + p{color:red} " ^ sheet) (k_most 4);
   run ~html "an attribute, any later sibling" ("[data-k] ~ p{color:red} " ^ sheet) (k_most 6);
   run ~html "an attribute, the second next sibling" ("[data-k] + p + ul{margin:2px} " ^ sheet) (k_most 3);
   run ~html "an attribute, the second next sibling's subtree" ("[data-k] + * + ul li{color:blue} " ^ sheet) (k_most 4);
   run ~html "an attribute, later siblings' subtrees" ("[data-k] ~ section p{padding:4px} [data-k] ~ section i{color:red} " ^ sheet) k;
   run ~html "an attribute, the next sibling's ::before" ("[data-k] + p::before{content:'x'} " ^ sheet) (k_most 1);
   run ~html "an attribute, any later sibling of any kind" ("[data-k] ~ *{margin-top:1px} " ^ sheet) (k_most 4);
   run ~html "an attribute, the next sibling and later subtrees" ("[data-k] + p{padding:3px} [data-k] ~ section li{color:red} " ^ sheet) k;
   run ~html "an attribute, a sibling within :is()" (":is([data-k] + p) b{padding:1px} " ^ sheet) k;
   run ~html "an attribute, a sibling within :not()" ("section:not([data-k] ~ *) p{padding:1px} " ^ sheet) k;
   run ~html "a class, a sibling after a sibling" (".on ~ ul + p{padding:2px} " ^ sheet) [ ([ ("class", "on") ], 20); ([ ("class", "") ], 20) ];
   (* (in :not(), :is(), :where() of one compound: the same element's,
      as in the compound itself) *)
   run ~html "an attribute in :not(), the subjects below" ("div:not([data-k]) p{padding:3px} " ^ sheet) k;
   run ~html "an attribute in :not(), its own value" ("div:not([data-k]){margin-top:3px} " ^ sheet) (k_most 2);
   run ~html "an attribute in :not(), an inherited value" ("div:not([data-k]){color:red} " ^ sheet) k;
   run ~html "an attribute in :is(), the next sibling" (":is([data-k], .zz) + p{padding:3px} " ^ sheet) (k_most 2);
   run ~html "an attribute in :where(), later subtrees" (":where(div[data-k]) ~ section i{color:red} " ^ sheet) k;
   run ~html "an attribute in :not() within :is()" (":is(div:not([data-k])) > p{padding:2px} " ^ sheet) k;
   run ~html "an attribute in :not() of two compounds" (":not(body [data-k]) + p{padding:2px} " ^ sheet) k;
   (* (in a :has()'s argument: its anchors restyled by the :has()'s own
      sets, not the changed element's subtree and siblings) *)
   run ~html "an attribute in :has(), the anchor above" ("body:has([data-k]){margin-top:2px} " ^ sheet) k;
   run ~html "an attribute in :has(), the anchor's subtree" ("body:has([data-k]) p{padding:3px} " ^ sheet) k;
   run ~html "an attribute in :has(), an inherited value below" ("body:has([data-k]){color:red} " ^ sheet) k;
   run ~html "an attribute in :has(+), the earlier sibling" ("p:has(+ [data-k]){padding:2px} section:has(~ [data-k]){padding:1px} " ^ sheet) k;
   run ~html "an attribute in :has(), the anchor's later siblings" ("body :has(> [data-k]) ~ *{padding:2px} :has(> [data-k]) + p{margin:1px} " ^ sheet) k;
   run ~html "an attribute in :has() of :not()" ("body:has(:not(div[data-k])) section{padding:2px} body:not(:has([data-k])) ul{margin:3px} " ^ sheet) k;
   run ~html "an attribute in :has(), the element itself not the anchor" ("[data-k]:has(p){padding:2px} :has([data-k]) [data-k]{margin:1px} " ^ sheet) k;
   run ~html "a class in :has(), a ::before above" ("body:has(.on)::before{content:'x'} body:has(.on) section::after{content:'y'} " ^ sheet)
     [ ([ ("class", "on") ], 20); ([ ("class", "") ], 20) ];
   run ~html "an id in :has(), siblings' subtrees" ("body:has(#zz) section p{padding:2px} " ^ sheet) [ ([ ("id", "zz") ], 20); ([ ("id", "r") ], 20) ];
   let html = {|<section><p>a<b>b</b></p><div id=r><p>in</p></div><p>c</p><ul><li>d</li></ul></section><p>after<b>e</b></p><ul><li>f</li></ul>|} in
   run ~html "an attribute in :has(+), the earlier sibling, in the middle" ("p:has(+ [data-k]){padding:2px} p:has(~ ul [data-k]){margin:1px} " ^ sheet) k;
   run ~html "an attribute in :has(>), the anchor's later siblings" ("section:has(> [data-k]) ~ p{padding:1px} section:has(> [data-k]) + p b{color:red} " ^ sheet) k;
   run ~html "an attribute in :has(>), below the anchor" ("section:has(> [data-k]) > ul li{color:red} section:has(> [data-k]) p::before{content:'z'} " ^ sheet) k;
   run ~html "an attribute in :has(), its parent's subtree" (":nth-child(2 of :has(> [data-k])) ~ *{padding:1px} " ^ sheet) k;
   run "an id, its subjects" ("#x p{padding:5px;color:red} " ^ sheet) [ ([ ("id", "x") ], 20); ([ ("id", "y") ], 20) ];
   run "an attribute, its subjects" ("[data-k=a] .k{padding:5px} [data-k=b] i{color:red} " ^ sheet)
     [ ([ ("data-k", "a") ], 20); ([ ("data-k", "b") ], 20); ([ ("data-k", "") ], 20) ]);
  (* children appended one by one to a parent whose children are rechecked
     already (from the second on, each itself alone: 10000 appended to one
     parent walked all its children each time, mynos-t0dw), one moved within
     it; then, after the cascade took the dirt, more: restyled from the dirt
     as a whole restyle makes it, sibling selectors among them *)
  (let doc = Html.parse {|<ul id=l><li>a</li><li>b</li><li>c</li></ul>|} in
   let css = Style.number (Style.parse_sheet_unnumbered
       "li:last-child{margin:3px} li:nth-child(odd){padding:1px} li + li:nth-last-child(2){border-left:2px solid} li:first-child{margin-top:7px}") in
   let t = Dom_api.create doc in
   let call op args = Dom_api.call t op args in
   let d = List.hd (call "document" []) in
   let l = List.hd (call "byId" [ d; "l" ]) in
   let append () = ignore (call "insert" [ l; List.hd (call "create" [ d; "li" ]); "" ]) in
   let as_whole st =
     match Dom_api.take_dirt t with
     | Some (roots, checks, changes) ->
       let s1 = Style.compute ~prev:(st, roots, checks, changes) ~width:800 ~height:600 [ css ] doc in
       let full = Style.compute ~width:800 ~height:600 [ css ] doc in
       let same = ref true in
       Dom.iter (fun n -> match Style.get s1 n, Style.get full n with
           | Some a, Some b -> if not (Style.equal a b) then same := false
           | None, None -> () | _ -> same := false) doc;
       (!same, s1)
     | None -> (false, st) in
   let st = Style.compute ~width:800 ~height:600 [ css ] doc in
   ignore (Dom_api.take_dirt t);
   for _ = 1 to 4 do append () done;
   ignore (call "insert" [ l; List.hd (call "children" [ l ]); "" ]);
   let same1, st = as_whole st in
   append (); append ();
   let same2, _ = as_whole st in
   check "style: children appended one by one, one moved: restyled from the dirt as whole" same1;
   check "style: more appended after the cascade took the dirt: restyled as whole" same2);
  (* restyles one after another, each table shared with the one before
     (Style.Shared: its own entries over the last one's, all of it again
     once those are many): each as a whole restyle makes it, its counts
     too, and the styles before as they were, their entries the same
     objects (the layout and the window keep using them). A class on one
     of 300 paragraphs at a time, a section of 150 hidden and shown (more
     entries gone than the copies keep: a new base), ::before and
     ::after (mynos-y66b; fewer since: 60 rounds on 600 took the
     emulated machines past the lane's limit, mynos-asob) *)
  (let html = Buffer.create 40000 in
   Buffer.add_string html "<div id=r>";
   for i = 0 to 299 do Buffer.add_string html (Printf.sprintf "<p id=p%d>a<b>b</b></p>" i) done;
   Buffer.add_string html "<section id=h>";
   for i = 0 to 149 do Buffer.add_string html (Printf.sprintf "<i>%d<b>c</b></i>" i) done;
   Buffer.add_string html "</section></div>";
   let doc = Html.parse (Buffer.contents html) in
   let css = Style.number (Style.parse_sheet_unnumbered
                             ".on{color:red} .on b{padding:1px} .off{display:none} p::before{content:'x'} .on::after{content:'y'} .off2 i{margin:1px}") in
   let t = Dom_api.create doc in
   let call op args = Dom_api.call t op args in
   let d = List.hd (call "document" []) in
   let el id = List.hd (call "byId" [ d; id ]) in
   let st = ref (Style.compute ~width:800 ~height:600 [ css ] doc) in
   ignore (Dom_api.take_dirt t);
   let nodes = ref [] in
   Dom.iter (fun n -> nodes := n :: !nodes) doc;
   let lookups (s : Style.styles) =
     List.map (fun (n : Dom.node) -> (Style.get s n, Style.pseudo s n "before", Style.pseudo s n "after",
                                       Style.get_id s (Dom.generated_id n "before"))) !nodes in
   let kept = ref [ (!st, lookups !st, Style.count !st) ] in
   let same_all = ref true and counts = ref true and steps = ref 0 in
   for i = 1 to 24 do
     let p = el (Printf.sprintf "p%d" (i * 37 mod 300)) in
     ignore (call "setAttr" [ p; "class"; if i mod 4 = 0 then "" else "on" ]);
     if i mod 10 = 5 then ignore (call "setAttr" [ el "h"; "class"; "off" ]);
     if i mod 10 = 8 then ignore (call "setAttr" [ el "h"; "class"; if i mod 20 = 8 then "off2" else "" ]);
     match Dom_api.take_dirt t with
     | Some (roots, checks, changes) ->
       let s1 = Style.compute ~prev:(!st, roots, checks, changes) ~own:(Dom_api.taken_own t) ~width:800 ~height:600 [ css ] doc in
       let full = Style.compute ~width:800 ~height:600 [ css ] doc in
       incr steps;
       let eq a b = match a, b with
         | Some a, Some b -> Style.equal a b | None, None -> true | _ -> false in
       let eqp a b = match a, b with
         | Some (a, x), Some (b, y) -> x = y && Style.equal a b | None, None -> true | _ -> false in
       List.iter (fun (n : Dom.node) ->
           if not (eq (Style.get s1 n) (Style.get full n) && eqp (Style.pseudo s1 n "before") (Style.pseudo full n "before")
                   && eqp (Style.pseudo s1 n "after") (Style.pseudo full n "after")) then same_all := false) !nodes;
       let iterated = ref 0 in
       Style.iter (fun _ _ -> incr iterated) s1;
       if Style.count s1 <> !iterated || Style.count s1 <> Style.count full then counts := false;
       kept := (s1, lookups s1, Style.count s1) :: !kept;
       st := s1
     | None -> ()
   done;
   (* (the same objects: find_opt's option is new at each call) *)
   let phys a b = match a, b with Some x, Some y -> x == y | None, None -> true | _ -> false in
   let as_they_were = List.for_all (fun (s, l, c) ->
       Style.count s = c && List.for_all2 (fun (a, b, c', g) (a', b', c'', g') -> phys a a' && phys b b' && phys c' c'' && phys g g') l (lookups s)) !kept in
   check (Printf.sprintf "style: %d restyles one after another, tables shared: each as a whole restyle" !steps) (!same_all && !steps = 24);
   check "style: restyles one after another, tables shared: their counts" !counts;
   check "style: restyles one after another, tables shared: the styles before as they were" as_they_were);
  (* a sheet parsed rule by rule (its rules' parses kept): as parsed whole *)
  (let unit i = Printf.sprintf {|.r%d { color: red; content: "} {" } /* } { */
     @media (min-width: %dpx) { .m%d { margin: 1px } .n%d::before { content: '{' } }
     @keyframes k%d { from { opacity: 0 } 50%% { opacity: .5 } to { opacity: 1 } }
     @font-face { font-family: F%d; src: url(f%d.woff2) format("woff2") }
     a.b%d > i, p:not(.x%d) { padding: 2px !important; background: url("x;y.png") }
     .s%d{margin:0;padding:calc(1px + 2px)} [dir=rtl] .t%d{left:0} .u%d:hover{color:rgba(0,0,0,.5)}|} i (100 + i) i i i i i i i i i i in
   let text = String.concat "\n" (List.init 40 unit) in
   let whole = Style.flatten ~origin:Style.Author ~base:"https://a.example/" ~media:[] (Css.parse_stylesheet text) in
   let first = Style.parse_sheet_unnumbered ~memo:true ~base:"https://a.example/" text in
   let again = Style.parse_sheet_unnumbered ~memo:true ~base:"https://a.example/" (text ^ "\n.late { color: blue }") in
   let same (x : Style.sheet) (y : Style.sheet) = x.rules = y.rules && x.faces = y.faces && x.keyframes = y.keyframes && x.imports = y.imports in
   check "style: a sheet parsed rule by rule, as whole" (String.length text >= 4096 && same first whole);
   check "style: a sheet's rules kept, one added" (again.rules = whole.rules @ (List.filteri (fun i _ -> i >= List.length whole.rules) again.rules)
                                                    && List.length again.rules = List.length whole.rules + 1));
  (* vertical-align (CSS 2.1 10.8.1): atomic boxes at the parent's
     baseline, raised by a length, middle at the x-height's half, at the
     line box's top and bottom; the line box as tall as they need *)
  (let doc = Html.parse {|<body style="margin:0; font: 16px serif"><div id=l>x<img id=b style="width:10px;height:10px">
     <img id=r style="width:10px;height:10px;vertical-align:5px"><img id=m style="width:20px;height:20px;vertical-align:middle">
     <img id=t style="width:10px;height:10px;vertical-align:top"><img id=o style="width:60px;height:60px;vertical-align:bottom">
     <img id=tt style="width:10px;height:10px;vertical-align:text-top"></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let find id = let r = ref doc in Dom.iter (fun n -> if Dom.attr n "id" = Some id then r := n) doc; !r in
   let y id = match Layout.element_box idx (find id) with Some r -> r.ry | None -> -1 in
   let h id = match Layout.element_box idx (find id) with Some r -> r.rh | None -> -1 in
   let base = y "b" + 10 in
   check "layout: vertical-align: a length, middle, top, bottom, text-top"
     (y "r" + 10 = base - 5 && y "m" + 10 = base - 4 && y "t" = 0 && h "l" = 60 && y "o" = 0
      && base > 40 && y "tt" < base - 10));
  (* the fallback faces: an emoji past U+1F000 from Noto Emoji (a glyph,
     not a missing one's box), U+FE0F after a heart drawn as nothing *)
  (let f = Fonts.get ~family:Fonts.Sans ~bold:false ~italic:false ~size:16 in
   let run, _ = Fonts.glyph_run f "a\xF0\x9F\x93\x8C\xE2\x9D\xA4\xEF\xB8\x8F" in
   let faces = List.map (fun (_, _, k) -> k) run and gl = List.map (fun (g, _, _) -> g) run in
   if faces <> [ 0; 2; 1 ] then Printf.printf "emoji run faces %s glyphs %s\n" (String.concat "," (List.map string_of_int faces)) (String.concat "," (List.map string_of_int gl));
   check "fonts: an emoji from Noto Emoji, a variation selector not drawn" (faces = [ 0; 2; 1 ] && List.for_all (fun g -> g <> 0) gl));
  (* display: -webkit-box with -webkit-box-orient: vertical: a column
     (radio24.it's cards, their title and summary side by side) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="display:-webkit-box;-webkit-box-orient:vertical;width:130px"><div id=t>Storie in Uniforme</div><div id=u>Donne e uomini</div></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let box id = Option.get (Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc))) in
   let t = box "t" and u = box "u" in
   check "layout: -webkit-box-orient: vertical lays a -webkit-box out as a column" (u.ry > t.ry && u.rx = t.rx && t.rw = 130));
  (let doc = Html.parse {|<body style="margin:0"><div id=c style="display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden;width:60px;line-height:20px;font-size:16px">one two three four five six seven eight</div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let c = Option.get (Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some "c") doc))) in
   if c.rh <> 40 then Printf.printf "clamped box %d high\n" c.rh;
   check "layout: -webkit-line-clamp: 2, the box two lines high" (c.rh = 40));
  (* an inline-block not painted, or no longer: opacity 0 and a later
     rule's 1 (the one that wins: painted), visibility: hidden (not
     painted, laid out all the same, CSS 2 11.2): its contents laid out,
     their boxes there (Google's settings dialog: its contents without
     boxes, the dialog an empty strip under a transparent overlay that
     took every click on the page) *)
  (let doc = Html.parse {|<body style="margin:0"><div id=a class="d on" style="display:inline-block"><div id=ac style="width:200px;height:50px"></div></div><div class=h><div id=b style="display:inline-block"><div id=bc style="width:200px;height:50px"></div></div></div>|} in
   let sheet = Style.parse_sheet ".d { opacity: 0 } .d.on { opacity: 1 } .h { visibility: hidden }" in
   let st = Style.compute ~width:800 ~height:600 [ sheet ] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let box id = Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc)) in
   let size id = match box id with Some r -> (r.rw, r.rh) | None -> (-1, -1) in
   List.iter (fun id -> let w, h = size id in if h < 50 then Printf.printf "%s: %dx%d\n" id w h) [ "a"; "ac"; "b"; "bc" ];
   check "layout: inline-blocks at opacity 0 then 1, hidden: contents laid out"
     (size "ac" = (200, 50) && size "bc" = (200, 50) && snd (size "a") >= 50 && snd (size "b") >= 50));
  (* a button that is a flex item, taller than its content: the content
     centred (HTML's anonymous button content box) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="display:flex"><button style="height:36px;padding:0 8px;border:0;display:inline-block"><div id=l style="height:20px">AI Mode</div></button></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let l = Option.get (Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some "l") doc))) in
   if l.ry <> 8 then Printf.printf "button label at %d\n" l.ry;
   check "layout: a flex item button's content centred in its height" (l.ry = 8));
  (* the logical insets: inset-inline-start and -end as left and right
     (Google's AI Mode icons, all at its centre) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="position:relative;width:200px;height:50px"><span id=a style="position:absolute;inset-inline-start:0;width:20px;height:20px"></span><span id=b style="position:absolute;inset-inline-end:0;inset-block-end:5px;width:20px;height:20px"></span></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let box id = Option.get (Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc))) in
   let a = box "a" and b = box "b" in
   check "layout: inset-inline-start, -end and inset-block-end as left, right and bottom" (a.rx = 0 && b.rx = 180 && b.ry = 25));
  (* a row flex item with an aspect ratio and a definite height, empty:
     its flex base size that height times the ratio (CSS Flexbox 9.2 3B;
     bsky.app's video embeds, 0 wide) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="display:flex;width:600px;height:270px"><div id=v style="height:100%;aspect-ratio:16/9;display:flex"></div></div><div style="display:flex;width:600px;height:200px"><div id=w style="aspect-ratio:2"></div></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let box id = Option.get (Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc))) in
   let v = box "v" and w = box "w" in
   if not (v.rw = 480 && v.rh = 270 && w.rw = 400) then Printf.printf "ratio items v %dx%d w %dx%d\n" v.rw v.rh w.rw w.rh;
   check "layout: a row flex item's base size from its definite height and aspect ratio" (v.rw = 480 && v.rh = 270 && w.rw = 400));
  (* table-layout: fixed with a width: the columns from the table's width
     and its first row, whatever the cells hold (CSS 2.1 17.5.2.1; Gmail's
     Compose: its formatting bar widened the window's table, its bin past
     the window's edge); with an auto width, the automatic layout *)
  (let doc = Html.parse {|<body style="margin:0"><div style="width:418px"><table style="table-layout:fixed;width:100%;border-spacing:0"><tr><td id=a style="padding:0"><div style="width:600px;height:10px"></div></td></tr></table>
<table style="table-layout:fixed;width:300px;border-spacing:0"><tr><td id=b style="width:100px;padding:0"></td><td id=c style="padding:0"></td></tr><tr><td style="padding:0"><div style="width:250px;height:10px"></div></td><td style="padding:0"></td></tr></table>
<table style="table-layout:fixed;border-spacing:0"><tr><td id=d style="padding:0"><div style="width:600px;height:10px"></div></td></tr></table></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let box id = Option.get (Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc))) in
   let a = box "a" and b = box "b" and c = box "c" and d = box "d" in
   let ok = a.rw = 418 && b.rw = 100 && c.rw = 200 && c.rx = 100 && d.rw = 600 in
   if not ok then Printf.printf "fixed tables a %d b %d c %d,%d d %d\n" a.rw b.rw c.rx c.rw d.rw;
   check "layout: table-layout: fixed, columns from the table's width and its first row; auto width: automatic" ok);
  (* a column flex container's item, width 100%, max-width 600px, auto
     margins: 600 wide, centred (bsky.app's feed column, 878 wide) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="display:flex;flex-direction:column;width:878px"><div id=c style="display:flex;flex-direction:column;width:100%;max-width:600px;margin-left:auto;margin-right:auto;height:20px"></div><div id=d style="display:flex;width:100%;max-width:600px;height:20px"></div></div>|} in
   let st = Style.compute ~width:878 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:878 ~height:600 st doc) in
   let box id = Option.get (Layout.element_box idx (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc))) in
   let c = box "c" and d = box "d" in
   if not (c.rw = 600 && c.rx = 139 && d.rw = 600 && d.rx = 0) then Printf.printf "column item c %d,%d d %d,%d\n" c.rx c.rw d.rx d.rw;
   check "layout: a column flex item's width 100% within its max-width, centred by auto margins" (c.rw = 600 && c.rx = 139 && d.rw = 600 && d.rx = 0));
  (* background-clip: text (CSS Backgrounds 4) with a transparent text
     fill: the gradient in a group masked by the text, the text itself not
     drawn (bsky.app's headline, a dark box behind black text) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="display:flex"><div style="font-size:30px;color:rgba(0,0,0,0);-webkit-text-fill-color:transparent;background-image:linear-gradient(180deg,#313f54,#667b99);-webkit-background-clip:text;background-clip:text">Real people.</div></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let rec find (items : Layout.item array) = Array.to_list items |> List.concat_map (function
       | Layout.Group { mask = Some m; items; _ } -> [ (items, m) ]
       | Layout.Group { items; _ } -> find items
       | _ -> []) in
   let ok = match find page.items with
     | [ (bg, m) ] ->
       Array.exists (function Layout.Gradient _ -> true | _ -> false) bg
       && Array.exists (function Layout.Text { s = "Real"; color; _ } when Argb.equal color (Argb.of_rgb 0xFFFFFF) -> true | _ -> false) m
     | _ -> false in
   let drawn = Array.exists (function Layout.Text { color; _ } -> Argb.alpha color <> 1 | _ -> false) page.items in
   check "layout: background-clip: text, the background a group masked by the text; transparent text not drawn" (ok && not drawn));
  (* a text field, border: none, border-box, height 42 with 16px padding:
     its background over its border box, its text's room its padding box
     (hn.algolia.com's search box, drawn 10px tall around its text) *)
  (let doc = Html.parse {|<body style="margin:0"><input id=q style="border:none;height:42px;width:300px;padding:16px 10px;box-sizing:border-box;background-color:#fff;font-size:16px;line-height:1.15;display:inline-block">|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let items = Array.to_list page.items in
   let bg = List.exists (function Layout.Fill { x = 0; y = 0; w = 300; h = 42; color } when Argb.equal color (Argb.of_rgb 0xffffff) -> true | _ -> false) items in
   let ctl = List.exists (function Layout.Control { x = 10; y = 16; w = 280; h = 10; pt = 16; pb = 16; _ } -> true | _ -> false) items in
   if not (bg && ctl) then List.iter (function
       | Layout.Fill { x; y; w; h; color } -> Printf.printf "field fill %d,%d %dx%d %s\n" x y w h (Argb.to_hex color)
       | Layout.Control { x; y; w; h; pt; pb; _ } -> Printf.printf "field control %d,%d %dx%d pad %d %d\n" x y w h pt pb
       | _ -> ()) items;
   check "layout: a text field's background over its border box, its text's room its padding box" (bg && ctl));
  (* the CSS-wide keywords on a property of no list of Ariadne's own
     (box-sizing, min-height): inherit, the parent's computed value down a
     chain; initial, the property's initial value (Google's sign-in:
     html border-box, *{box-sizing:inherit}, its card width:100% with 32px
     padding, 64px wider than the window, its columns wrapped) *)
  (let doc = Html.parse {|<style>html{box-sizing:border-box}*,:after,:before{box-sizing:inherit}body{margin:0}#c{width:100%;padding:0 32px;height:10px;background:#f00}#d{box-sizing:content-box}#g{min-height:50px}#g{min-height:initial}#h{font-family:Foo}#i{font-family:Bar}#i{font-family:inherit}</style><div id=c></div><div id=d><p id=e></p></div><div id=g></div><div id=h><p id=i>x</p></div>|} in
   let sheets = List.concat_map (function Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let st = Style.compute ~width:800 ~height:600 sheets doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let el id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
   let bb id = match Style.get st (el id) with Some s -> s.Style.border_box | None -> false in
   let fill = Array.exists (function Layout.Fill { x = 0; w = 800; h = 10; color; _ } when Argb.equal color (Argb.of_rgb 0xff0000) -> true | _ -> false) page.items in
   let mh = match Style.get st (el "g") with Some s -> s.Style.min_height = Style.Auto | None -> false in
   let ff = match Style.get st (el "i") with Some s -> s.Style.font_family = "Foo" | None -> false in
   check "style: the CSS-wide keywords on every property (box-sizing: inherit; min-height: initial)"
     (bb "c" && not (bb "d") && not (bb "e") && fill && mh && ff));
  (* box-sizing: inherit on a text field, its form border-box (by a
     universal rule the field's own rule overrides): border-box; width
     100% of its form (Repubblica's hidden menu: its search box 59px
     wider than the form, out of the menu over the page) *)
  (let doc = Html.parse {|<style>body{margin:0}.nav *{-webkit-box-sizing:border-box;box-sizing:border-box}.nav__search input[type=search]{padding:6px 12px;padding-right:45px;border:1px solid #000;width:100%;display:block;-webkit-box-sizing:inherit;box-sizing:inherit}</style><div class=nav style="width:405px"><form class=nav__search><input id=q type=search></form></div>|} in
   let sheets = List.concat_map (function Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let st = Style.compute ~width:800 ~height:600 sheets doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let q = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some "q") doc) in
   let bb = match Style.get st q with Some s -> s.Style.border_box | None -> false in
   let w = match Layout.element_box (Layout.index page) q with Some r -> r.Layout.rw | None -> -1 in
   if not (bb && w = 405) then Printf.printf "search field: border_box %b width %d\n" bb w;
   check "style: box-sizing: inherit on a field, from its form's universal rule" (bb && w = 405));
  (* a flex item blockified (CSS Display 2.7): an inline span with
     overflow: hidden, text-overflow: ellipsis, nowrap: its lines cut at
     its end edge, "…" there (GitHub's latest commit's message, drawn over
     the commit's hash) *)
  (let doc = Html.parse {|<body style="margin:0;font-size:16px"><div style="display:flex;width:400px"><div style="display:inline-flex;min-width:0;max-width:200px"><span id=m style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:7px"><a href="/a">Merge pull request</a> <a href="/b">#15410</a> <a href="/c">from someone/some-long-branch-name</a></span></div><span id=h>1d0d2bf</span></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let el id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
   let disp = match Style.get st (el "m") with Some s -> s.Style.display = Style.Block | None -> false in
   (* (a text across the clip's edge: in a group, cut to the clip) *)
   let texts = Array.to_list page.items |> List.concat_map (function
       | Layout.Text { x; s; font; _ } -> [ (x, s, x + Fonts.width font s, None) ]
       | Layout.Group { items = [| Layout.Text { x; s; font; _ } |]; clip = Some (_, _, cx1, _); _ } ->
         [ (x, s, x + Fonts.width font s, Some cx1) ]
       | _ -> []) in
   let ell = List.exists (fun (_, s, _, _) -> s = "\u{2026}") texts in
   let hx = match Layout.element_box (Layout.index page) (el "h") with Some r -> r.Layout.rx | None -> -1 in
   let over = List.filter (fun (_, s, r, cut) -> s <> "1d0d2bf" && min r (Option.value cut ~default:r) > 200) texts in
   if not (disp && ell && over = [] && hx >= 200) then
     List.iter (fun (x, s, r, _) -> Printf.printf "ellipsis test: text %d-%d %S\n" x r s) texts;
   check "layout: a flex item blockified; text-overflow: ellipsis at its end edge" (disp && ell && over = [] && hx >= 200));
  (* line-clamp (CSS Overflow 4): a vertical -webkit-box with
     -webkit-line-clamp: 2, a paragraph of five lines: two lines drawn, the
     second ending with "…", the box two lines tall; the unprefixed
     line-clamp on a block the same; -webkit-line-clamp on a plain block:
     nothing clamped (the Compatibility Standard's) *)
  (let doc = Html.parse {|<body style="margin:0;font-size:16px;line-height:20px"><div id=a style="display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden;width:200px">one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen</div><div id=b style="line-clamp:2;width:200px">one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen</div><div id=c style="-webkit-line-clamp:2;width:200px">one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen</div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let el id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
   let box id = Option.get (Layout.element_box (Layout.index page) (el id)) in
   let a = box "a" and b = box "b" and c = box "c" in
   let texts_in (r : Layout.rect) = Array.to_list page.items |> List.filter_map (function
       | Layout.Text { y; s; _ } when y > r.Layout.ry && y <= r.ry + r.rh -> Some (y, s) | _ -> None) in
   let lines r = List.sort_uniq compare (List.map fst (texts_in r)) in
   let ends_ell r = List.exists (fun (_, s) -> s = "\u{2026}") (texts_in r) in
   let ok = a.rh = 40 && List.length (lines a) = 2 && ends_ell a && b.rh = 40 && List.length (lines b) = 2 && ends_ell b && c.rh > 40 in
   if not ok then Printf.printf "line-clamp: a %d (%d lines) b %d (%d lines) c %d\n" a.rh (List.length (lines a)) b.rh (List.length (lines b)) c.rh;
   check "layout: line-clamp: its lines, the last ending with an ellipsis" ok);
  (* :hover (Selectors 4): the element under the pointer and its
     ancestors; rules on it, on its descendants (.card:hover .t) and its
     later siblings (:hover + x) (Google's buttons: cursor: pointer only
     under :hover, the arrow shown over them) *)
  (let doc = Html.parse {|<style>button:hover{cursor:pointer}.card:hover .t{color:#ff0000}.card:hover+p{color:#00ff00}</style><div class=card id=card><button id=b><span id=s>Next</span></button><span class=t id=t>title</span></div><p id=p>after</p>|} in
   let sheets = List.concat_map (function Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let el id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
   let get st id = Option.get (Style.get st (el id)) in
   let st0 = Style.compute ~width:800 ~height:600 sheets doc in
   Nodes.set_hovered doc (Some (el "s"));
   let st1 = Style.compute ~width:800 ~height:600 sheets doc in
   Nodes.set_hovered doc None;
   let ok = (get st0 "b").Style.cursor = "auto" && (get st1 "b").cursor = "pointer" && (get st1 "s").cursor = "pointer"
            && (get st0 "t").color <> 0xff0000 && (get st1 "t").color = 0xff0000 && (get st1 "p").color = 0x00ff00
            && Selector.hover_where (List.hd (List.hd sheets).Style.rules).sel = 1 in
   check "style: :hover, the element under the pointer and its ancestors" ok);
  (* :hover's flips restyled as attributes changed (Selector.features'
     "a::hover@KEY", Style.hover_changes): the elements a rule's :hover may
     reach, as a whole restyle makes them, the rest kept (a big list beside
     the pointer's path not restyled: Gmail's 0.3 s at each move onto a
     button); a :has() with :hover the same, only where it matches
     otherwise *)
  (let items = String.concat "" (List.init 200 (fun i -> Printf.sprintf "<li class=it>item %d</li>" i)) in
   let moves css =
     let doc = Html.parse (Printf.sprintf {|<style>%s</style><main id=m><div class=card id=card><button id=b><span id=s>Next</span></button><span class=t id=t>title</span><i class=z id=z>z</i></div><p id=p>after</p><section class=x id=x data-k=1><b class=y id=y>y</b><svg id=v viewBox="0 0 1 1"></svg></section><ul id=u>%s</ul></main>|} css items) in
     let sheets = List.concat_map (function Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
     let el id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
     let st = ref (Style.compute ~width:800 ~height:600 sheets doc) and hovered = ref None and ok = ref true and counts = ref [] in
     List.iter (fun target ->
         let ch = Style.hover_changes sheets ~old:!hovered ~now:target (fun () -> Nodes.set_hovered doc target) in
         hovered := target;
         let changes = Hashtbl.create 8 in
         List.iter (fun ((x : Dom.node), name) ->
             let l = match Hashtbl.find_opt changes x.id with Some (_, l) -> l | None -> [] in
             Hashtbl.replace changes x.id (x, (name, Some "") :: l)) ch;
         let s1 = Style.compute ~prev:(!st, Hashtbl.create 1, Hashtbl.create 1, changes) ~width:800 ~height:600 sheets doc in
         counts := snd !Style.last_counts :: !counts;
         let full = Style.compute ~width:800 ~height:600 sheets doc in
         Dom.iter (fun n -> match Style.get s1 n, Style.get full n with
             | Some a, Some b -> if not (Style.equal a b) then ok := false
             | None, None -> () | _ -> ok := false) doc;
         st := s1) [ Some (el "s"); Some (el "y"); Some (el "t"); None; Some (Option.get (el "u").first_child) ];
     Nodes.set_hovered doc None;
     (!ok, List.rev !counts) in
   let css = "button:hover{cursor:pointer}.card:hover .t{color:#ff0000}.card:hover+p{color:#00ff00}.x:is(:hover) .y{color:#0000ff}li:hover{color:#ff00ff}.x:not(:hover) .y{padding:1px}[data-k]:hover b{letter-spacing:1px}.card:hover :is(.t,.z){word-spacing:2px}.x:hover [viewbox]{opacity:0.5}:is(.x:hover,.q) .y{margin:2px}" in
   (* (and :has() with :hover: Gmail's .a:has(.b:hover) .c; one with +) *)
   let ok1, c1 = moves css
   and ok2, c2 = moves (css ^ "div:has(> button:hover) .z{color:#123456}.x:has(+ ul li:hover) .y{color:#abcdef}div:has(.t:hover){margin:1px}") in
   let small = List.for_all (fun c -> c < 40) (c1 @ c2) in
   let counts l = String.concat " " (List.map string_of_int l) in
   if not (ok1 && ok2 && small) then Printf.printf ":hover flips: same %b %b, restyled %s; with :has() %s\n" ok1 ok2 (counts c1) (counts c2);
   check "style: :hover's flips restyled as its rules reach, as a whole restyle" (ok1 && ok2 && small));
  (* a :has() flipped by a script's change (a class, an id, an attribute
     set or removed, a child inserted): what its rule reaches restyled,
     its anchor's own style and, for a :has() before a combinator
     (.a:has(.on) .z, .a:has(.on) + .z), the anchor's subtree or later
     siblings, as a whole restyle makes them (mynos-ogsm) *)
  (let case (name, html, css, op) =
     let doc = Html.parse html in
     let css = Style.number (Style.parse_sheet_unnumbered css) in
     let t = Dom_api.create doc in
     let call op args = Dom_api.call t op args in
     let d = List.hd (call "document" []) in
     let s = List.hd (call "byId" [ d; "s" ]) in
     (match op with `Blur -> ignore (call "setFocus" [ d; s ]) | _ -> ());
     let st = Style.compute ~width:800 ~height:600 [ css ] doc in
     ignore (Dom_api.take_dirt t);
     (match op with
      | `Set (a, v) -> ignore (call "setAttr" [ s; a; v ])
      | `Remove a -> ignore (call "removeAttr" [ s; a ])
      | `Html h -> ignore (call "insertHtml" [ s; "beforeend"; h ])
      | `Focus -> ignore (call "setFocus" [ d; s ])
      | `Blur -> ignore (call "setFocus" [ d; "" ]));
     let s1 = match Dom_api.take_dirt t with
       | Some (roots, checks, changes) -> Style.compute ~prev:(st, roots, checks, changes) ~width:800 ~height:600 [ css ] doc
       | None -> Style.compute ~width:800 ~height:600 [ css ] doc in
     let full = Style.compute ~width:800 ~height:600 [ css ] doc in
     let bad = ref 0 in
     Dom.iter (fun n -> match Style.get s1 n, Style.get full n with
         | Some a, Some b -> if not (Style.equal a b) then incr bad
         | None, None -> () | _ -> incr bad) doc;
     if !bad > 0 then Printf.printf ":has() after a change, %s: %d elements differ\n" name !bad;
     !bad = 0 in
   let cases = [
     "subject", {|<div class=a id=a><p id=s>s</p></div>|}, ".a:has(.on){color:#ff0000}", `Set ("class", "on");
     "earlier sibling", {|<div class=a><i class=z>z</i><p id=s>s</p></div>|}, ".a:has(.on) .z{color:#ff0000}", `Set ("class", "on");
     "cousin", {|<div class=a><section><i class=z>z</i></section><article><p id=s>s</p></article></div>|}, ".a:has(.on) .z{color:#ff0000}", `Set ("class", "on");
     "anchor's later sibling", {|<div class=a><p id=s>s</p></div><i class=z>z</i>|}, ".a:has(.on) + .z{color:#ff0000}", `Set ("class", "on");
     "class removed", {|<div class=a><i class=z>z</i><p id=s class=on>s</p></div>|}, ".a:has(.on) .z{color:#ff0000}", `Remove "class";
     "id", {|<div class=a><i class=z>z</i><p id=s>s</p></div>|}, ".a:has(#k) .z{color:#ff0000}", `Set ("id", "k");
     "attribute", {|<div class=a><p id=s>s</p></div><i class=z>z</i><i class=z>z</i>|}, ".a:has([data-x]) ~ .z{color:#ff0000}", `Set ("data-x", "1");
     "child inserted", {|<div class=a><i class=z>z</i><p id=s>s</p></div>|}, ".a:has(.on) .z{color:#ff0000}", `Html "<b class=on>b</b>";
     "in :is()", {|<div class=a><i class=z>z</i><p id=s>s</p></div>|}, ":is(.a:has(.on)) .z{color:#ff0000}", `Set ("class", "on");
     "in :not()", {|<div class=a><i class=z>z</i><p id=s>s</p></div>|}, ".a:not(:has(.on)) .z{color:#ff0000}", `Set ("class", "on");
     "with context", {|<main><div class=a><i class=z>z</i><p id=s>s</p></div></main>|}, "main .a:has(> .on) > .z{color:#ff0000}", `Set ("class", "on");
     "anchor before", {|<div class=a><i class=z>z</i></div><p id=s>s</p>|}, ".a:has(+ .on) .z{color:#ff0000}", `Set ("class", "on");
     "no key", {|<div><i class=z>z</i><p id=s>s</p></div>|}, ":has(> .on) .z{color:#ff0000}", `Set ("class", "on");
     "focus", {|<div class=a><i class=z>z</i><p id=s tabindex=0>s</p></div>|}, ".a:has(:focus) .z{color:#ff0000}", `Focus;
     "focus left", {|<div class=a><i class=z>z</i><p id=s tabindex=0>s</p></div>|}, ".a:has(p:focus) .z{color:#ff0000}", `Blur;
     "focus-within", {|<main><div class=a><i class=z>z</i><section><p id=s tabindex=0>s</p></section></div></main>|}, ".a:has(section:focus-within) + .z, .a:has(section:focus-within) .z{color:#ff0000}", `Focus;
     "focus, anchor before", {|<div class=a><i class=z>z</i></div><p id=s tabindex=0>s</p>|}, ".a:has(+ :focus) .z{color:#ff0000}", `Focus;
   ] in
   let ok = List.for_all Fun.id (List.map case cases) in
   (* (a class no :has() reads, :hover's ones among them: little restyled,
      a list of 200 beside it kept) *)
   let quiet =
     let items = String.concat "" (List.init 200 (fun i -> Printf.sprintf "<li class=it>item %d</li>" i)) in
     let doc = Html.parse (Printf.sprintf {|<main class=a><i class=z>z</i><p id=s>s</p><ul>%s</ul></main>|} items) in
     let css = Style.number (Style.parse_sheet_unnumbered ".a:has(.b:hover) .it{color:#ff0000}.a:has(.on) .z{color:#00ff00}.a:has(> :first-child.q) li{margin:1px}.x{color:#0000ff}") in
     let t = Dom_api.create doc in
     let call op args = Dom_api.call t op args in
     let d = List.hd (call "document" []) in
     let st = Style.compute ~width:800 ~height:600 [ css ] doc in
     ignore (Dom_api.take_dirt t);
     ignore (call "setAttr" [ List.hd (call "byId" [ d; "s" ]); "class"; "x" ]);
     match Dom_api.take_dirt t with
     | Some (roots, checks, changes) ->
       ignore (Style.compute ~prev:(st, roots, checks, changes) ~width:800 ~height:600 [ css ] doc);
       let n = snd !Style.last_counts in
       if n > 5 then Printf.printf ":has() after a class none reads: %d computed\n" n;
       n <= 5
     | None -> false in
   (* (the focus moved into a list of 200, a :has() reading it: its
      anchors rechecked, not the document restyled from its root, which
      :focus-within's ancestors made it) *)
   let quiet_focus =
     let items = String.concat "" (List.init 200 (fun i -> Printf.sprintf "<li class=it%s>item %d</li>" (if i = 150 then " id=s tabindex=0" else "") i)) in
     let doc = Html.parse (Printf.sprintf {|<main class=a><i class=z>z</i><ul>%s</ul></main>|} items) in
     let css = Style.number (Style.parse_sheet_unnumbered ".a:has(:focus) .z{color:#ff0000}.x{color:#0000ff}") in
     let t = Dom_api.create doc in
     let call op args = Dom_api.call t op args in
     let d = List.hd (call "document" []) in
     let st = Style.compute ~width:800 ~height:600 [ css ] doc in
     ignore (Dom_api.take_dirt t);
     ignore (call "setFocus" [ d; List.hd (call "byId" [ d; "s" ]) ]);
     match Dom_api.take_dirt t with
     | Some (roots, checks, changes) ->
       let s1 = Style.compute ~prev:(st, roots, checks, changes) ~width:800 ~height:600 [ css ] doc in
       let n = snd !Style.last_counts in
       let z = Option.get (Dom.find (fun n -> Dom.is_html n "i") doc) in
       let red = match Style.get s1 z with Some a -> Style.equal a (Option.get (Style.get (Style.compute ~width:800 ~height:600 [ css ] doc) z)) | None -> false in
       if n > 10 || not red then Printf.printf ":has(:focus) after a focus moved: %d computed, its rule's subject right %b\n" n red;
       n <= 10 && red
     | None -> false in
   check "style: a :has() flipped by a script's change, what its rule reaches as a whole restyle" (ok && quiet && quiet_focus));
  (* the ancestor filter (a Bloom filter of the ancestors' keys): 300
     ancestors with classes c0, c2, ... c598 and ids i0, i2, ...; of
     600 rules a class (and an id) each, the present ones' apply, the
     others' not (a slot taken for there: tested, not matched) *)
  (let opens = String.concat "" (List.init 300 (fun i -> Printf.sprintf "<div class=\"c%d x\" id=i%d>" (2 * i) (2 * i))) in
   let doc = Html.parse (opens ^ "<b>b</b>" ^ String.concat "" (List.init 300 (fun _ -> "</div>"))) in
   let css = String.concat "" (List.init 600 (fun k ->
       Printf.sprintf ".c%d b{--p%d:1}#i%d .x b{--q%d:1}div.c%d > b{--r%d:1}" k k k k k k)) in
   let st = Style.compute ~width:800 ~height:600 [ Style.parse_sheet css ] doc in
   let b = Option.get (Dom.find (fun n -> Dom.is_html n "b") doc) in
   let s = Option.get (Style.get st b) in
   let bad = List.filter (fun k ->
       let want p = (k mod 2 = 0) && (match p with "r" -> k = 598 | "q" -> k <> 598 | _ -> true) in
       List.exists (fun p -> Style.Smap.mem (Printf.sprintf "--%s%d" p k) s.Style.custom <> want p) [ "p"; "q"; "r" ]) (List.init 600 Fun.id) in
   if bad <> [] then Printf.printf "ancestor filter: wrong for %d rules' keys (the first %d)\n" (List.length bad) (List.hd bad);
   check "style: the ancestor filter: of 600 rules' ancestor keys, the 300 present ones' rules apply" (bad = []));
  (* a <style>'s text: its text node's own string, the same while it is
     unchanged (its sheet's key without a digest of it again); several
     text nodes joined *)
  (let doc = Html.parse "<style>a{color:red}</style><p>x<b>y</b>z</p>" in
   let st = Option.get (Dom.find (fun n -> Dom.is_html n "style") doc) and p = Option.get (Dom.find (fun n -> Dom.is_html n "p") doc) in
   let a = Dom.text_content st and b = Dom.text_content st in
   check "dom: text_content, one text node's own string; several joined" (a == b && a = "a{color:red}" && Dom.text_content p = "xyz"));
  (* the sheets' :has()s, :hover and :has() with :hover, kept by sheet:
     lists taking turns (a page's frames), a sheet numbered again, each
     answered as a walk of its rules answers *)
  (let a = Style.parse_sheet "a:hover { color: red } .x:has(> .y) { color: blue }"
   and b = Style.parse_sheet "p { color: green } .z:has(.w:hover) { color: red }"
   and c = Style.parse_sheet "q { color: red }" in
   let direct sheets =
     let rules = List.concat_map (fun (s : Style.sheet) -> s.rules) sheets in
     (List.sort_uniq compare (List.concat_map (fun (r : Style.rule) -> Selector.has_uses r.sel) rules),
      List.exists (fun (r : Style.rule) -> Selector.uses_has r.sel) rules,
      List.fold_left (fun acc (r : Style.rule) -> acc lor Selector.hover_where r.sel) 0 rules,
      List.length (List.sort_uniq compare (List.concat_map (fun (r : Style.rule) -> Selector.hover_has r.sel) rules))) in
   let kept sheets = (Style.sheets_has_uses sheets, Style.sheets_use_has sheets, Style.sheets_hover sheets,
                      List.length (Style.sheets_hover_has sheets)) in
   let lists = [ [ a; c ]; [ b; c ]; [ a; b; c ]; [ c ]; [ a; c ]; [ b; c ]; [ Style.number a; c ]; [ c; b; a ]; [ a; c ] ] in
   check "style: a sheet's :has() and :hover facts kept by sheet, lists taking turns"
     (List.for_all (fun l -> kept l = direct l) lists
      && (let (u, h, _, _) = kept [ a; c ] in u <> [] && h)
      && (let (u, h, _, _) = kept [ c ] in u = [] && not h)));
  (* cursor (CSS UI 4): inherited; its keyword after any images; a
     descendant's own over it (YouTube's consent buttons: cursor: pointer,
     the arrow shown over them) *)
  (let doc = Html.parse {|<style>button{cursor:url(hand.cur) 4 4,pointer}#d{cursor:default}</style><button id=b><span id=s>Accept</span></button><div id=d><button id=e>x</button></div><p id=p>t</p>|} in
   let sheets = List.concat_map (function Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let st = Style.compute ~width:800 ~height:600 sheets doc in
   let cur id = match Style.get st (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc)) with Some s -> s.Style.cursor | None -> "?" in
   check "style: cursor, inherited, its keyword after its images"
     (cur "b" = "pointer" && cur "s" = "pointer" && cur "d" = "default" && cur "e" = "pointer" && cur "p" = "auto"));
  (* an image's max-height: 100% in an inline (a picture): of its containing
     block's height, the block container's (Google's doodle: 500x200 in a
     150px box, drawn over the search box) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="display:grid;height:150px;grid-template-rows:minmax(0,1fr)"><div style="height:100%;max-height:230px;text-align:center"><div style="height:calc(100% - 200px)"></div><picture><img src="d.gif" width="500" height="200" style="max-height:100%;max-width:100%;width:auto;vertical-align:bottom"></picture></div></div><p id=after>after</p>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let imgs = Array.to_list page.items |> List.filter_map (function Layout.Image { x; y; w; h; _ } -> Some (x, y, w, h) | _ -> None) in
   let ok = match imgs with [ (_, y, w, h) ] -> h = 150 && w = 375 && y = 0 | _ -> false in
   if not ok then List.iter (fun (x, y, w, h) -> Printf.printf "doodle img %d,%d %dx%d\n" x y w h) imgs;
   check "layout: an image's max-height: 100% inside an inline, of its block container's height" ok);
  (* a stretched grid or flex item's height: definite, its children's
     percentages of it (CSS Grid 6.6 and Box Alignment: no automatic
     minimum in a minmax(0, 1fr) row; Flexbox 9.8: a stretched item in a
     container of a definite height; a flexed item, of a definite basis) *)
  List.iter (fun (name, html) ->
      let doc = Html.parse ({|<body style="margin:0">|} ^ html) in
      let st = Style.compute ~width:800 ~height:600 [] doc in
      let page = Layout.layout ~width:800 ~height:600 st doc in
      let imgs = Array.to_list page.items |> List.filter_map (function Layout.Image { x; y; w; h; _ } -> Some (x, y, w, h) | _ -> None) in
      let ok = match imgs with [ (_, _, w, h) ] -> h = 150 && w = 375 | _ -> false in
      if not ok then List.iter (fun (x, y, w, h) -> Printf.printf "%s img %d,%d %dx%d\n" name x y w h) imgs;
      check ("layout: a stretched item's height definite for its children's percentages (" ^ name ^ ")") ok)
    [ ("grid", {|<div style="display:grid;height:150px;grid-template-rows:minmax(0,1fr)"><div><img src="d.gif" width="500" height="200" style="max-height:100%;width:auto"></div></div>|});
      ("grid, fixed row", {|<div style="display:grid;grid-template-rows:150px"><div><img src="d.gif" width="500" height="200" style="max-height:100%;width:auto"></div></div>|});
      ("flex row", {|<div style="display:flex;height:150px"><div><img src="d.gif" width="500" height="200" style="max-height:100%;width:auto"></div></div>|});
      ("grid, auto row in a definite height", {|<div style="display:grid;height:150px;grid-template-rows:1fr"><div style="overflow:hidden"><img src="d.gif" width="500" height="200" style="max-height:100%;width:auto"></div></div>|});
      ("flex column, flexed", {|<div style="display:flex;flex-direction:column;height:150px"><div style="flex:1 1 0;min-height:0"><img src="d.gif" width="500" height="200" style="max-height:100%;width:auto"></div></div>|}) ];
  (* an img's width and height both given (its attributes): max-height
     clamps its height alone, the width kept (CSS 2.1 10.7) *)
  (let doc = Html.parse {|<body style="margin:0"><img src="d.gif" width="500" height="200" style="max-height:150px;min-width:600px">|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let imgs = Array.to_list page.items |> List.filter_map (function Layout.Image { w; h; _ } -> Some (w, h) | _ -> None) in
   if imgs <> [ (600, 150) ] then List.iter (fun (w, h) -> Printf.printf "sized img %dx%d\n" w h) imgs;
   check "layout: an img of a given width and height within its min-width and max-height" (imgs = [ (600, 150) ]));
  (* an inline box's translucent background: its alpha kept (blended),
     not drawn opaque (YouTube's description, a black bar) *)
  (let doc = Html.parse {|<body style="margin:0"><p>a <span style="background: rgba(0, 0, 0, 0.05)">bb</span> c</p>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let fills = Array.to_list page.items |> List.filter_map (function Layout.Fill { color; w; _ } when w > 0 -> Some color | _ -> None) in
   check "layout: an inline box's translucent background keeps its alpha"
     (List.exists (fun c -> Argb.alpha c > 0 && Argb.alpha c < 255 && Argb.rgb c = 0) fills
      && not (List.exists (Argb.equal Argb.transparent) fills)));
  (* a border-box narrower than its padding: as wide as its padding (CSS
     Sizing 3), placed by its right inset with that width (bsk.edu's
     slider arrow, past the page's right edge) *)
  (let doc = Html.parse {|<body style="margin:0"><div style="position:relative;width:200px;height:100px"><div id=a style="position:absolute;right:-35px;top:0;width:30px;height:30px;padding:30px;box-sizing:border-box"></div></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let a = ref None in
   Dom.iter (fun n -> if Dom.attr n "id" = Some "a" then a := Layout.element_box idx n) doc;
   check "layout: a border-box narrower than its padding, placed by its right inset"
     (match !a with Some r -> r.rx = 175 && r.rw = 60 | None -> false));
  (* a transformed box inside an overflow: hidden one: its box for the
     pointer (and the page's sideways scroll) cut by that clip *)
  (let doc = Html.parse {|<body style="margin:0"><div style="overflow:hidden;width:100px;height:50px"><div id=t style="width:500px;height:50px;transform:translateX(-10px)">x</div></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let clipped = Array.exists (fun (h : Layout.hit) ->
       Dom.attr h.hnode "id" = Some "t" && (match h.hclip with Some (_, _, x1, _) -> x1 <= 100 | None -> false)) page.hits in
   check "layout: a transformed box's pointer box within its ancestors' clip" clipped);
  (* a scroll container's bar hidden by scrollbar-width: none, and by
     ::-webkit-scrollbar { display: none } read as it (the list's other
     selectors kept their rule: #q display none, no box) *)
  (let doc = Html.parse {|<style>.c{overflow:auto;width:100px;height:40px}.w::-webkit-scrollbar,#q{display:none}.n{scrollbar-width:none}</style><body style="margin:0"><div id=a class=c><p style="height:200px">x</div><div id=b class="c w"><p style="height:200px">x</div><div id=c class="c n"><p style="height:200px">x</div><div id=q class=c><p style="height:200px">x</div>|} in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
       | _ -> []) (Style.sources doc) in
   let st = Style.compute ~width:800 ~height:600 sheets doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let bar id = List.find_map (fun (_, (sc : Layout.scroller)) -> if Dom.attr sc.snode "id" = Some id then Some sc.sbar else None) page.scrollers in
   check "layout: scrollbar-width: none and ::-webkit-scrollbar's display: none hide a scroll container's bar"
     (bar "a" = Some true && bar "b" = Some false && bar "c" = Some false && bar "q" = None));
  (* overflow: hidden, a scroll container (CSS Overflow 3) once a script
     scrolled it: its content moved, its axes a script's, not the user's
     (no wheel, no bar); overflow-x: hidden with overflow-y: auto, the
     user's in y alone *)
  (let doc = Html.parse {|<body style="margin:0"><div id=h style="overflow:hidden;width:100px;height:50px"><p id=p style="margin:0;width:300px;height:200px">x</div><div id=m style="overflow-x:hidden;overflow-y:auto;width:100px;height:50px"><p style="margin:0;width:300px;height:200px">y</div><div id=u style="overflow:hidden;width:100px;height:50px"><p style="height:200px">z</div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let id_of k = match Dom.find (fun n -> Dom.attr n "id" = Some k) doc with Some n -> n.Dom.id | None -> -1 in
   let scroll_of i = if i = id_of "h" || i = id_of "m" then (20, 30) else (0, 0) in
   let page = Layout.layout ~scroll_of ~width:800 ~height:600 st doc in
   let sc k = List.find_map (fun (_, (sc : Layout.scroller)) -> if Dom.attr sc.snode "id" = Some k then Some sc else None) page.scrollers in
   let p_y = Array.to_list page.hits |> List.find_map (fun (h : Layout.hit) -> if Dom.attr h.hnode "id" = Some "p" then Some h.hy else None) in
   let ok = (match sc "h" with Some s -> s.sxs && s.sys && not s.uxs && not s.uys && s.stop = 30 && s.sleft = 20 | None -> false)
            && (match sc "m" with Some s -> s.sxs && s.sys && not s.uxs && s.uys && s.sleft = 20 | None -> false)
            && sc "u" = None && p_y = Some (-30) in
   check "layout: overflow: hidden, a script's scroll container" ok);
  (* a stretched grid item within its max-height and min-height (CSS Box
     Alignment 3 6.1): an aside of max-height 420px, overflow auto, beside
     a taller main column, a scroll container of 420px, not its row's
     height; min-height raises a short one *)
  (let doc = Html.parse {|<body style="margin:0"><div style="display:grid;grid-template-columns:1fr 260px"><main style="height:1000px">m</main><aside id=a style="max-height:420px;overflow:auto"><p style="height:800px">x</aside></div><div style="display:grid;grid-template-columns:1fr 1fr;grid-template-rows:100px"><i>x</i><b id=b style="min-height:150px;max-height:30%">y</b></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let box id = Array.to_list page.hits |> List.find_map (fun (h : Layout.hit) -> if Dom.attr h.hnode "id" = Some id then Some h.hh else None) in
   let sc = List.exists (fun (_, (sc : Layout.scroller)) -> Dom.attr sc.snode "id" = Some "a") page.scrollers in
   if box "a" <> Some 420 || box "b" <> Some 150 then
     Printf.printf "grid item heights: aside %s, b %s\n" (match box "a" with Some h -> string_of_int h | None -> "-") (match box "b" with Some h -> string_of_int h | None -> "-");
   check "layout: a stretched grid item within its max-height and min-height" (box "a" = Some 420 && box "b" = Some 150 && sc));
  (* the root's overflow, or (the root's visible) the body's, is the
     viewport's (CSS Overflow 3 §3.3): a body as high as the window does
     not cut the page there (Bluesky's lists, blank past the first
     screen), nor one that hides it (its viewer open over them); a body
     whose root has an overflow of its own does *)
  List.iter (fun (what, html, body, cut, scrolls) ->
      let doc = Html.parse (Printf.sprintf {|<!DOCTYPE html><html style="height:100%%;%s"><body style="margin:0;height:100%%;%s"><div style="height:900px"></div><p id=t>below</p>|} html body) in
      let st = Style.compute ~width:800 ~height:600 [] doc in
      let page = Layout.layout ~width:800 ~height:600 st doc in
      let clipped = Array.exists (fun (h : Layout.hit) ->
          Dom.attr h.hnode "id" = Some "t" && (match h.hclip with Some (_, _, _, y1) -> y1 <= 600 | None -> false)) page.hits in
      check ("layout: the viewport's overflow: " ^ what) (clipped = cut && (page.scrollers <> []) = scrolls))
    [ ("the body's overflow-x: hidden", "", "overflow-x:hidden", false, false);
      ("the body's overflow-x: hidden, overflow-y: scroll", "", "overflow-x:hidden;overflow-y:scroll", false, false);
      ("the root's overflow-x: hidden", "overflow-x:hidden", "", false, false);
      ("the root has its own, the body scrolls", "overflow-x:hidden", "overflow-y:auto", true, true);
      ("the body's overflow: hidden (the page still, whole)", "", "overflow:hidden", false, false);
      ("the root's overflow: hidden, the body's auto", "overflow:hidden", "overflow:auto", true, true) ];
  (* a flex row whose height max-height clamps: its items stretched to the
     clamped height, not its height property's (CSS 2.1 10.7, Flexbox 9.4):
     YouTube's player box *)
  (let doc = Html.parse {|<body style="margin:0"><div id=d style="display:flex; height:500px; max-height:300px; min-height:100px">
     <div id=i style="flex:1"></div></div>
     <div id=e style="display:flex; height:50px; min-height:120px; max-height:80px"><div id=j style="flex:1"></div></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let find id = let r = ref doc in Dom.iter (fun n -> if Dom.attr n "id" = Some id then r := n) doc; !r in
   let h id = match Layout.element_box idx (find id) with Some r -> r.rh | None -> -1 in
   if h "d" <> 300 || h "i" <> 300 || h "e" <> 120 || h "j" <> 120 then Printf.printf "flex clamp: d %d i %d e %d j %d\n" (h "d") (h "i") (h "e") (h "j");
   check "layout: a flex row clamped by max-height (min-height the stronger), its items stretched to that"
     (h "d" = 300 && h "i" = 300 && h "e" = 120 && h "j" = 120));
  (* a column flex container whose height max-height clamps: its items
     shrink into it (CSS Flexbox 9.7), a scroll container's automatic
     minimum height 0 (4.5): YouTube's consent dialog *)
  (let doc = Html.parse {|<body style="margin:0"><div id=d style="display:flex; flex-direction:column; max-height:300px; width:400px">
     <div id=t style="height:40px; flex-shrink:0">top</div>
     <div id=c style="overflow-y:auto"><div style="height:1000px">long</div></div></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let find id = let r = ref doc in Dom.iter (fun n -> if Dom.attr n "id" = Some id then r := n) doc; !r in
   let h id = match Layout.element_box idx (find id) with Some r -> r.rh | None -> -1 in
   if h "d" <> 300 || h "c" <> 260 then Printf.printf "flex max-height: d %d c %d\n" (h "d") (h "c");
   check "layout: a column flexbox clamped by max-height, its scrolling item shrunk into it" (h "d" = 300 && h "c" = 260));
  (* an inline box's baseline (CSS 2.1 10.8.1): an inline-block's, its
     last line box's (none with overflow hidden: its bottom); an
     inline-flex's, its first; text in them on the line's baseline *)
  (let doc = Html.parse {|<body style="margin:0; font: 16px serif"><div>out <span id=a style="display:inline-block; border:1px solid; padding:3px">one<br>two</span>
     <span id=h style="display:inline-block; overflow:hidden; height:30px; width:20px">x</span>
     <span id=f style="display:inline-flex; flex-direction:column; padding:2px"><b>p</b><b>q</b></span> end</div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   let idx = Layout.index page in
   let find id = let r = ref doc in Dom.iter (fun n -> if Dom.attr n "id" = Some id then r := n) doc; !r in
   let box id = match Layout.element_box idx (find id) with Some r -> r | None -> { Layout.rx = 0; ry = 0; rw = 0; rh = 0 } in
   let ty w = Array.fold_left (fun acc it -> match it with Layout.Text { y; s; _ } when s = w -> y | _ -> acc) (-1) page.items in
   let base = ty "out" in
   let h = box "h" in
   check "layout: inline-block baselines: its last line's, its bottom when clipped, an inline-flex's first"
     (base > 0 && ty "two" = base && ty "end" = base && ty "one" < base && h.ry + h.rh = base && ty "p" = base && ty "q" > base));
  (* text-align: justify: a wrapped line's words spread to its edges, the
     last line and one a <br> ends at the start *)
  (let doc = Html.parse {|<body style="margin:0; font: 16px serif"><p id=p style="width: 200px; text-align: justify; margin: 0">aa bb cc dd ee ff gg hh ii jj kk ll mm nn<br>oo pp qq rr ss tt uu vv ww xx yy zz aa bb cc dd</p>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let page = Layout.layout ~width:800 ~height:600 st doc in
   (* the words' right ends, by line *)
   let ends = Hashtbl.create 8 in
   Array.iter (function
       | Layout.Text { x; y; s; font; _ } -> let e = x + Fonts.width font s in
         Hashtbl.replace ends y (max e (Option.value (Hashtbl.find_opt ends y) ~default:0))
       | _ -> ()) page.items;
   let lines = List.sort compare (Hashtbl.fold (fun y e acc -> (y, e) :: acc) ends []) in
   let n = List.length lines in
   (* lines: wrapped (justified, at 200), the one the br ends, wrapped, the last *)
   let br_line = List.length (List.filter (fun (_, e) -> e >= 198) lines) in
   check "layout: text-align: justify, the last line and a forced break's not"
     (n >= 4 && snd (List.nth lines (n - 1)) < 190 && br_line = n - 2
      && List.exists (fun (_, e) -> e < 190) (List.filteri (fun i _ -> i < n - 1) lines)));
  (* CSSOM View: a transformed element's box as laid out (offsetWidth,
     clientWidth) and its bounds after the transform (getBoundingClientRect);
     a child's likewise (mynos-3a9g.45) *)
  (let doc = Html.parse {|<body style="margin:0"><div id=t style="transform: scale(0.5); transform-origin: 0 0; width: 200px; height: 100px"><p id=c style="margin:0; width: 80px; height: 20px">x</p></div>
     <div id=u style="width: 30px; height: 10px"></div>|} in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let idx = Layout.index (Layout.layout ~width:800 ~height:600 st doc) in
   let find id = let r = ref doc in Dom.iter (fun n -> if Dom.attr n "id" = Some id then r := n) doc; !r in
   let wh ?laid id = match Layout.element_box ?laid idx (find id) with Some r -> (r.rx, r.ry, r.rw, r.rh) | None -> (-1, -1, -1, -1) in
   check "layout: a transformed box as laid out, and its bounds after the transform"
     (wh ~laid:true "t" = (0, 0, 200, 100) && wh "t" = (0, 0, 100, 50)
      && wh ~laid:true "c" = (0, 0, 80, 20) && wh "c" = (0, 0, 40, 10)
      && wh ~laid:true "u" = wh "u"));
  (* a box replayed lower (the box above it grew): its transformed groups
     as laying it out there gives them, their items moved and the same
     transform about the moved origin (mynos-3a9g.71) *)
  (let doc = Html.parse {|<div id=a style="height:10px"></div>
     <div><p>t</p><div style="transform:rotate(10deg);width:50px">x <span style="display:inline-block;transform:translate(3px,4px) scale(2)">y</span></div>
     <div style="transform:translateY(24px);width:15px;height:11px;border-radius:3px;overflow:hidden">z</div></div>|} in
   let a = ref doc in
   Dom.iter (fun n -> if Dom.attr n "id" = Some "a" then a := n) doc;
   let c = Layout.new_cache () in
   ignore (Layout.layout ~cache:c ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 [] doc) doc);
   Dom.set_attrs !a (List.map (fun (x : Dom.attr) -> if x.name = "style" then { x with value = "height:52px" } else x) (Dom.attrs !a));
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let changed = Hashtbl.create 1 in
   Hashtbl.replace changed !a.id ();
   Layout.stats_replayed := 0;
   let inc = Layout.layout ~cache:c ~changed ~width:800 ~height:600 st doc in
   let replayed = !Layout.stats_replayed in
   let whole = Layout.layout ~width:800 ~height:600 st doc in
   let x = Layout.dump inc and y = Layout.dump whole in
   if x <> y then (match first_difference x y with
       | Some (i, p, q) -> Printf.printf "line %d: %s (replayed) vs %s (whole)\n" i p q | None -> ());
   check "layout: a replayed box's transformed groups as the whole layout's" (replayed > 0 && x = y));
  (* pictures arriving: an img whose size is given (its attributes) keeps
     its ancestors clean; one sized by its picture is laid out again; both
     as a whole layout with the pictures *)
  (let doc = Html.parse {|<div><div><p>a <img src="http://x.example/s.png" width=40 height=30> b</p></div></div>
     <div><div><p>c <img src="http://x.example/u.png"> d</p></div></div>|} in
   let pics = ref false in
   let image u = if !pics then Some ((if String.ends_with ~suffix:"s.png" u then 80 else 50), 60) else None in
   let st = Style.compute ~width:800 ~height:600 [] doc in
   let c = Layout.new_cache () in
   ignore (Layout.layout ~image ~cache:c ~width:800 ~height:600 st doc);
   pics := true;
   let inc = Layout.layout ~image ~cache:c ~changed:(Hashtbl.create 1) ~width:800 ~height:600 st doc in
   let whole = Layout.layout ~image ~width:800 ~height:600 st doc in
   let x = Layout.dump inc and y = Layout.dump whole in
   if x <> y then (match first_difference x y with
       | Some (i, p, q) -> Printf.printf "line %d: %s (incremental) vs %s (whole)\n" i p q | None -> ());
   let dirty = match c.Layout.c_dirty with Some d -> Hashtbl.length d | None -> -1 in
   check "layout: pictures arriving, a sized img's ancestors clean" (x = y && dirty = 7));
  (* a web font arriving after the first layout, used by a ::before alone
     (an icon font's glyph: Divi's menu bar, ETmodules' 'a'): its element
     laid out again, as a whole layout with the font (mynos-b1y9) *)
  (let html = {|<style>@font-face{font-family:Icons;src:url(http://x.example/icons.ttf) format("truetype")}
     body{font:16px sans-serif} .m::before{content:"WWWW";font-family:Icons}</style>
     <div><div><p>x <span class=m>y</span> z</p></div></div><div style="height:5px"></div>|} in
   let doc = Html.parse html in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
       | _ -> []) (Style.sources doc) in
   let st = Style.compute ~width:800 ~height:600 sheets doc in
   let c = Layout.new_cache () in
   let before = Layout.dump (Layout.layout ~cache:c ~width:800 ~height:600 st doc) in
   let mono = List.find_map (fun d ->
       let p = Filename.concat d "LiberationMono-Regular.ttf" in
       if Sys.file_exists p then Some (In_channel.with_open_bin p In_channel.input_all) else None) (Fonts.dirs ()) in
   match mono with
   | None -> check "layout: LiberationMono-Regular.ttf found (a web font arriving)" false
   | Some data ->
     Fonts.fetched "http://x.example/icons.ttf" data;
     let inc = Layout.dump (Layout.layout ~cache:c ~changed:(Hashtbl.create 1) ~width:800 ~height:600 st doc) in
     let whole = Layout.dump (Layout.layout ~width:800 ~height:600 st doc) in
     if inc <> whole then (match first_difference inc whole with
         | Some (i, p, q) -> Printf.printf "line %d: %s (incremental) vs %s (whole)\n" i p q | None -> ());
     check "layout: a web font arriving for a ::before alone, its element laid out again" (before <> whole && inc = whole));
  (* an SVG <use>: clean while what it refers to is; laid out again when
     that changes (its path's colour), as a whole layout *)
  (let doc = Html.parse {|<svg style="display:none"><symbol id=i viewBox="0 0 10 10"><path id=p d="M0 0H10V10z" fill="red"/></symbol></svg>
     <div><div><p>x <svg width=10 height=10><use href="#i"/></svg></p></div></div><div id=o style="height:5px"></div>|} in
   let find id = let r = ref doc in Dom.iter (fun n -> if Dom.attr n "id" = Some id then r := n) doc; !r in
   let set n k v = Dom.set_attrs n (List.map (fun (x : Dom.attr) -> if x.name = k then { x with value = v } else x) (Dom.attrs n)) in
   let c = Layout.new_cache () in
   ignore (Layout.layout ~cache:c ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 [] doc) doc);
   let relayout id =
     let ch = Hashtbl.create 1 in Hashtbl.replace ch (find id).id ();
     let st = Style.compute ~width:800 ~height:600 [] doc in
     let inc = Layout.layout ~cache:c ~changed:ch ~width:800 ~height:600 st doc in
     let whole = Layout.layout ~width:800 ~height:600 st doc in
     let dirty = match c.Layout.c_dirty with Some d -> Hashtbl.length d | None -> -1 in
     (Layout.dump inc = Layout.dump whole, dirty) in
   set (find "o") "style" "height:7px";
   let same1, d1 = relayout "o" in
   set (find "p") "fill" "blue";
   let same2, d2 = relayout "p" in
   check "layout: an SVG <use> clean while what it refers to is" (same1 && same2 && d1 <= 4 && d2 > d1));
  (* @import's grammar (CSS Cascade 5) and its place, @namespace's (CSS
     Syntax 3): out of place, or with a prelude the grammar refuses,
     dropped; supports() not met: not imported *)
  (let imports t = List.map (fun (u, m) -> (u, Css.to_string m)) (Style.parse_sheet t).imports in
   check "style: @import's url, layer, supports() and media"
     (imports {|@import url("a.css") layer(x.y) supports(display: grid) screen and (min-width: 1px);|}
      = [ ("a.css", "screen and (min-width: 1px)") ]
      && imports {|@import "b.css" layer;|} = [ ("b.css", "") ]
      && imports {|@import url(c.css) supports(not (display: grid));|} = []
      && imports {|@import supports(display: flex);|} = [] && imports {|@import ;|} = []
      (* (a layer() the grammar refuses: the media query list's start, never met) *)
      && imports {|@import url(d.css) layer(1x);|} = [ ("d.css", "layer(1x)") ]);
   check "style: a <style>'s text has @imports, told by its first rules"
     (Style.has_imports {| /* a; */ @charset "x;"; @layer a, b; @foo { x: "}" } @IMPORT url(a);|}
      && not (Style.has_imports {|p { } @import url(a);|}) && not (Style.has_imports {|@layer a { } @import "b";|})
      && not (Style.has_imports {|@media all { @import "c"; }|}) && not (Style.has_imports "")
      && not (Style.has_imports {|@importx "d";|}));
   check "style: @import only before the other rules, not within one"
     (imports {|@charset "utf-8"; @layer a; @import "e.css"; @namespace svg url(x); @import "f.css";|} = [ ("e.css", "") ]
      && imports {|p { color: red } @import "g.css";|} = []
      && imports {|@media all { @import "h.css"; } @import "i.css";|} = []
      && imports {|@foo; @import "j.css";|} = [ ("j.css", "") ]));
  (* rules of equal specificity: in their sheets' order in the document
     (an imported sheet before its importer), not in the order the sheets
     were parsed (CSS Cascade 4, order of appearance; mynos-3a9g.72) *)
  (let doc = Html.parse "<p>a</p>" in
   let importer = Style.parse_sheet "p { color: #ff0000 }" in
   let imported = Style.parse_sheet "p { color: #008000 } p { color: #0000ff }" in
   let color sheets =
     let st = Style.compute ~width:800 ~height:600 sheets doc in
     let c = ref (-1) in
     Dom.iter (fun n -> if Dom.name n = "p" then Option.iter (fun (s : Style.t) -> c := s.color) (Style.get st n)) doc;
     !c in
   check "style: an imported sheet's rules before its importer's, parsed after it"
     (color [ importer ] = 0xff0000 && color [ imported; importer ] = 0xff0000);
   check "style: a sheet put before another, its rules before the other's"
     (color [ importer; imported ] = 0x0000ff && color [ imported ] = 0x0000ff && color [ importer; imported; importer ] = 0xff0000));
  (* a request's headers (the Fetch Standard, Referrer Policy, Fetch Metadata) *)
  (let h ~dest ?referrer ?user u = Request.fetch_headers ~dest ?referrer ?user u in
   let get k l = List.assoc_opt k l in
   let nav = h ~dest:Request.Document ~user:true "https://www.example.org/a" in
   check "request: a typed address: Sec-Fetch-Site none, -User, no Referer"
     (get "Sec-Fetch-Site" nav = Some "none" && get "Sec-Fetch-User" nav = Some "?1" && get "Referer" nav = None
      && get "Sec-Fetch-Mode" nav = Some "navigate" && get "Sec-Fetch-Dest" nav = Some "document");
   let img = h ~dest:Request.Image ~referrer:"https://www.example.org/page?q=1#f" "https://www.example.org/i.png" in
   check "request: a picture of the page's origin: the page's URL as Referer, same-origin"
     (get "Referer" img = Some "https://www.example.org/page?q=1" && get "Sec-Fetch-Site" img = Some "same-origin"
      && get "Sec-Fetch-Mode" img = Some "no-cors" && get "Accept" img = Some "image/png,image/svg+xml,image/*;q=0.8,*/*;q=0.5");
   let cdn = h ~dest:Request.Style ~referrer:"https://www.example.org/page" "https://static.example.org/s.css" in
   check "request: another origin of the site: the origin as Referer, same-site"
     (get "Referer" cdn = Some "https://www.example.org/" && get "Sec-Fetch-Site" cdn = Some "same-site");
   let uk = h ~dest:Request.Script ~referrer:"https://news.bbc.co.uk/" "https://static.co.uk/x.js" in
   check "request: co.uk's sites apart: cross-site" (get "Sec-Fetch-Site" uk = Some "cross-site");
   let down = h ~dest:Request.Image ~referrer:"https://a.example/" "http://b.example/i.png" in
   check "request: https to http: no Referer, no Fetch Metadata"
     (get "Referer" down = None && get "Sec-Fetch-Dest" down = None && get "Accept-Language" down = Some "en"));
  (* CSS Animations 3 (the clock set by hand) *)
  (let html = {|<style>@keyframes slide { from { margin-left: 0px; opacity: 0 } to { margin-left: 100px; opacity: 1 } }
     @keyframes col { to { color: blue } }
     #a { animation: slide 2s linear } #c { color: red; animation: col 1s linear }
     #d { animation: slide 1s linear 1s both } #e { animation: slide 1s linear infinite alternate }
     #f { animation-name: slide; animation-duration: 1s; animation-timing-function: steps(4, end) }</style>
     <div id=a></div><p id=c>x</p><div id=d></div><div id=e></div><div id=f></div>|} in
   let doc = Html.parse html in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let at t = Style.clock := (fun () -> t); Style.compute ~width:800 ~height:600 sheets doc in
   let el id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
   let ml st id = match Style.get st (el id) with Some s -> (match s.Style.margin.(3) with Style.Len (p, _) -> p | Auto -> -1.) | None -> -2. in
   let op st id = match Style.get st (el id) with Some s -> s.Style.own_opacity | None -> -1. in
   let col st id = match Style.get st (el id) with Some s -> s.Style.color land 0xFFFFFF | None -> -1 in
   let near a b = Float.abs (a -. b) < 0.01 in
   let s0 = at 1000. in
   check "animation: at its start, the from keyframe" (near (ml s0 "a") 0. && near (op s0 "a") 0.);
   check "animation: a delay with fill both: the from values before it" (near (ml s0 "d") 0.);
   let s1 = at 1001. in
   check "animation: half way (linear): 50px, opacity .5" (near (ml s1 "a") 50. && near (op s1 "a") 0.5);
   check "animation: a colour half way, red to blue (premultiplied)"
     (let s = at 1000.5 in col s "c" = 0x800080 || col s "c" = 0x7F007F);
   check "animation: alternate: the second iteration backwards" (let s = at 1001.25 in near (ml s "e") 75.);
   check "animation: steps(4, end)" (let s = at 1000.6 in near (ml s "f") 50.);
   let s3 = at 1003. in
   check "animation: ended, fill none: its own values again" (near (ml s3 "a") 0. && near (op s3 "a") 1.);
   check "animation: ended, fill both: the to values kept" (near (ml s3 "d") 100.);
   check "animation: the ease curve (0.5 -> 0.802)"
     (match Style.timing_of [ Css.Tok (Css.Ident "ease") ] with Some f -> Float.abs (f 0.5 -. 0.8024) < 0.001 | None -> false);
   (* a timing function as its parameters (what displayd's keyframes take),
      its function the same as before *)
   let e s = Style.easing_of (Css.parse_values s) in
   check "animation: timing functions as parameters"
     (e "ease" = Some (Style.Ease_bezier (0.25, 0.1, 0.25, 1.)) && e "linear" = Some Style.Ease_linear
      && e "cubic-bezier(0.1, 0.7, 1, 0.1)" = Some (Style.Ease_bezier (0.1, 0.7, 1., 0.1))
      && e "steps(4, jump-both)" = Some (Style.Ease_steps (4, "jump-both")) && e "step-start" = Some (Style.Ease_steps (1, "start"))
      && e "steps(3)" = Some (Style.Ease_steps (3, "end"))
      && e "cubic-bezier(2, 0, 0, 1)" = None && e "steps(1, jump-none)" = None && e "bounce" = None
      && (match Style.timing_of (Css.parse_values "ease-in-out"), e "ease-in-out" with
          | Some f, Some d -> List.for_all (fun x -> f x = Style.timing_fn d x) [ 0.; 0.25; 0.5; 0.9; 1. ]
          | _ -> false));
   (* an animation or transition of opacity and translate as displayd's
      keyframes would run it (mynos-b9xa.5) *)
   let kctx = { Style.vw = 800.; vh = 600.; root_fs = 16.; fs = 16.; parent_fs = 16. } in
   let d name v = { Css.name; value = Css.parse_values v; important = false } in
   let plan frames = Style.keyframes_plan kctx ~w:200. ~h:50. ~base:(0., 0., 1.) ~frames ~dur:1000. ~delay:0.
       ~iterations:1. ~direction:"normal" ~fill:"none" ~easing:(Style.Ease_bezier (0.25, 0.1, 0.25, 1.)) in
   let fade = plan [ ([ 0. ], [ d "opacity" "0" ]); ([ 1. ], [ d "opacity" "1" ]) ] in
   check "keyframes plan: a fade in, one segment from 0 to 1"
     (match fade with
      | Some { Style.kf_from_opacity = Some 0.; kf_segs = [ { kf_ms = 1000.; kf_opacity = Some 1.; kf_x = None; _ } ]; _ } -> true
      | _ -> false);
   let slide = plan [ ([ 0. ], [ d "transform" "translateX(-100%)"; d "animation-timing-function" "linear" ]);
                      ([ 0.5 ], [ d "transform" "translate(10px, 5px)" ]) ] in
   check "keyframes plan: a slide by its width, a keyframe's timing, 100% the element's own"
     (match slide with
      | Some { Style.kf_from_x = Some (-200.); kf_from_y = Some 0.;
               kf_segs = [ { kf_ms = 500.; kf_x = Some 10.; kf_y = Some 5.; kf_easing = Style.Ease_linear; _ };
                           { kf_ms = 500.; kf_x = Some 0.; kf_y = Some 0.; kf_easing = Style.Ease_bezier _; _ } ]; _ } -> true
      | _ -> false);
   check "keyframes plan: a scale, another property, or values at different offsets: not run by the display"
     (plan [ ([ 0. ], [ d "transform" "scale(2)" ]); ([ 1. ], [ d "transform" "none" ]) ] = None
      && plan [ ([ 1. ], [ d "color" "red" ]) ] = None
      && plan [ ([ 0. ], [ d "opacity" "0"; d "transform" "none" ]); ([ 0.5 ], [ d "opacity" "0.5" ]);
                ([ 1. ], [ d "opacity" "1"; d "transform" "translateY(4px)" ]) ] = None);
   let tp prop a b = Style.transition_plan kctx ~w:200. ~h:50. ~prop ~from:(Css.parse_values a) ~to_:(Css.parse_values b)
       ~dur:300. ~delay:100. ~easing:Style.Ease_linear in
   check "transition plan: opacity and a translation; a rotation not"
     ((match tp "opacity" "1" "0.25" with
       | Some { Style.kf_from_opacity = Some 1.; kf_delay = 100.; kf_fill = "both";
                kf_segs = [ { kf_ms = 300.; kf_opacity = Some 0.25; _ } ]; _ } -> true
       | _ -> false)
      && (match tp "transform" "none" "translateY(50%)" with
          | Some { Style.kf_from_y = Some 0.; kf_segs = [ { kf_y = Some 25.; _ } ]; _ } -> true | _ -> false)
      && tp "transform" "none" "rotate(10deg)" = None && tp "width" "1px" "2px" = None);
   let evs = List.map (fun (_, t, nm, _, _) -> t ^ " " ^ nm) (Style.take_anim_events ()) in
   check "animation: its events (start, iteration, end)"
     (List.mem "animationstart slide" evs && List.mem "animationend slide" evs && List.mem "animationiteration slide" evs));
  (* CSS Animations 3 on a ::before (the clock set by hand) *)
  (let html = {|<style>@keyframes grow { from { margin-left: 0px } to { margin-left: 100px } }
     #p::before { content: "x"; animation: grow 2s linear }</style><div id=p>y</div>|} in
   let doc = Html.parse html in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   ignore (Style.take_anim_events ());
   let at t = Style.clock := (fun () -> t); Style.compute ~width:800 ~height:600 sheets doc in
   let el = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some "p") doc) in
   let ml st = match Style.pseudo st el "before" with
     | Some (s, _) -> (match s.Style.margin.(3) with Style.Len (p, _) -> p | Auto -> -1.) | None -> -2. in
   let near a b = Float.abs (a -. b) < 0.01 in
   ignore (at 2000.);
   let s1 = at 2001. in
   check "animation: a ::before's, half way" (near (ml s1) 50.);
   check "animation: its element's own style not animated"
     (match Style.get s1 el with Some s -> (match s.Style.margin.(3) with Style.Len (p, _) -> near p 0. | Auto -> false) | None -> false);
   check "animation: a ::before's restyles its element each frame"
     (List.memq el (Style.running_animations doc));
   let s3 = at 2003. in
   check "animation: a ::before's ended" (near (ml s3) 0.);
   check "animation: a ::before's events, its pseudoElement"
     (List.exists (fun (n, t, _, _, p) -> n == el && t = "animationend" && p = Some "before") (Style.take_anim_events ())));
  (* CSS Transitions 1 (the clock set by hand) *)
  (let html = {|<style>#t { margin-left: 0px; transition: margin-left 1s linear }
     #t.moved { margin-left: 100px; padding-left: 40px }</style><div id=t></div>|} in
   let doc = Html.parse html in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let at t = Style.clock := (fun () -> t); Style.compute ~width:800 ~height:600 sheets doc in
   let el = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some "t") doc) in
   let len f st = match Style.get st el with Some s -> (match f s with Style.Len (p, _) -> p | Auto -> -1.) | None -> -2. in
   let ml = len (fun s -> s.Style.margin.(3)) and pl = len (fun s -> s.Style.padding.(3)) in
   let near a b = Float.abs (a -. b) < 0.01 in
   ignore (Style.take_anim_events ());
   let s0 = at 1000. in
   check "transition: none at first" (near (ml s0) 0.);
   Nodes.set_attribute el "class" "moved";
   let s1 = at 1000. in
   check "transition: a change starts it (its start: the old value)" (near (ml s1) 0.);
   let s2 = at 1000.5 in
   check "transition: half way (linear)" (near (ml s2) 50.);
   check "transition: a property not listed changes at once" (near (pl s2) 40.);
   let s3 = at 1001.2 in
   check "transition: done, the new value" (near (ml s3) 100.);
   check "transition: transitionend"
     (List.exists (fun (_, t, p, _, _) -> t = "transitionend" && p = "margin-left") (Style.take_anim_events ())));
  (* CSS Transitions 1: a shorthand's longhands transition, each its own
     (padding: its four sides; transition-property naming the shorthand) *)
  (let html = {|<style>#t { padding: 0px; transition: padding 1s linear }
     #t.on { padding: 10px 20px }</style><div id=t></div>|} in
   let doc = Html.parse html in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let at t = Style.clock := (fun () -> t); Style.compute ~width:800 ~height:600 sheets doc in
   let el = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some "t") doc) in
   let pad st i = match Style.get st el with Some s -> (match s.Style.padding.(i) with Style.Len (p, _) -> p | Auto -> -1.) | None -> -2. in
   let near a b = Float.abs (a -. b) < 0.01 in
   ignore (Style.take_anim_events ());
   ignore (at 3000.);
   Nodes.set_attribute el "class" "on";
   ignore (at 3000.);
   let s1 = at 3000.5 in
   check "transition: padding's sides half way (5px, 10px)" (near (pad s1 0) 5. && near (pad s1 1) 10. && near (pad s1 3) 10.);
   let runs = List.filter_map (fun (_, t, p, _, _) -> if t = "transitionrun" then Some p else None) (Style.take_anim_events ()) in
   check "transition: padding's four longhands, each its transitionrun"
     (List.sort compare runs = [ "padding-bottom"; "padding-left"; "padding-right"; "padding-top" ]));
  (* CSS Animations 1 4.2: animation-name's list changed, an animation
     still named keeps running (matched from the list's end), a new one starts *)
  (let html = {|<style>@keyframes slide { from { margin-left: 0px } to { margin-left: 100px } }
     @keyframes up { from { margin-top: 0px } to { margin-top: 100px } }
     #a { animation: slide 2s linear } #a.two { animation: up 2s linear, slide 2s linear }</style><div id=a></div>|} in
   let doc = Html.parse html in
   let sheets = List.concat_map (function
       | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | _ -> []) (Style.sources doc) in
   let at t = Style.clock := (fun () -> t); Style.compute ~width:800 ~height:600 sheets doc in
   let el = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some "a") doc) in
   let side st i = match Style.get st el with Some s -> (match s.Style.margin.(i) with Style.Len (p, _) -> p | Auto -> -1.) | None -> -2. in
   let near a b = Float.abs (a -. b) < 0.01 in
   ignore (at 4000.);
   ignore (Style.take_anim_events ());
   Nodes.set_attribute el "class" "two";
   let s1 = at 4001. in
   check "animation: one moved in animation-name's list keeps its start (50px)" (near (side s1 3) 50.);
   check "animation: the new one at its start (0px)" (near (side s1 0) 0.);
   let evs = List.map (fun (_, t, nm, _, _) -> t ^ " " ^ nm) (Style.take_anim_events ()) in
   check "animation: no cancel for the moved one, a start for the new"
     (not (List.mem "animationcancel slide" evs) && List.mem "animationstart up" evs));
  (* z-index (CSS 2.1 Appendix E): the painting order *)
  (let d = layout_of {|<style>body{margin:0} div{width:50px;height:50px}</style>
     <div style="position:absolute;z-index:2;background:#ff0000"></div>
     <div style="position:absolute;z-index:1;background:#00ff00"></div>
     <div style="position:relative;z-index:-1;background:#0000ff"></div>
     <div style="background:#888888"></div>|} in
   let lines = String.split_on_char '\n' d in
   let at c = let rec go i = function [] -> -1 | l :: r -> if String.length l > 0 &&
       (let m = String.length c in let n = String.length l in
        let rec has j = j + m <= n && (String.sub l j m = c || has (j + 1)) in has 0) then i else go (i + 1) r in go 0 lines in
   let red = at "#ff0000" and green = at "#00ff00" and blue = at "#0000ff" and grey = at "#888888" in
   check "z-index: a higher z-index painted later (above)" (red > green && green >= 0);
   check "z-index: a negative one under the flow" (blue >= 0 && blue < grey));
  (* CSS Transforms: translations moved; the rest one group, drawn
     through its matrix (about the origin, the box's centre at first) *)
  (let d = layout_of {|<style>body{margin:0} div{width:100px;height:40px}</style>
     <div style="transform:translate(10px,5px);background:#ff0000"></div>
     <div style="transform:rotate(90deg);background:#00ff00"></div>
     <div style="transform:scale(2) translateX(5px);transform-origin:0 0;background:#0000ff"></div>
     <div style="rotate:180deg;background:#888888"></div>
     <div style="transform:rotate(bad);background:#123456"></div>|} in
   let has sub = let n = String.length d and m = String.length sub in
     let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
   check "transform: a translation moves the box" (has "fill 10,5 100x40 #ff0000");
   check "transform: rotate(90deg) about the centre (a group)"
     (has "group 0,40 100x40 matrix(6.12e-17,1,-1,6.12e-17,110,10)");
   check "transform: scale then translate, origin 0 0" (has "group 0,80 100x40 matrix(2,0,0,2,10,-80)");
   check "transform: the rotate property" (has "group 0,120 100x40 matrix(-1,1.22e-16,-1.22e-16,-1,100,280)");
   check "transform: an invalid list ignored" (has "fill 0,160 100x40 #123456"));
  (* CSS Color 4's opacity: a translucent element whose content overlaps
     (its background under its text, a child over another) one group,
     blended once; nothing overlapping, its items as before *)
  (let d = layout_of {|<style>body{margin:0} div{width:100px;height:20px}</style>
     <div style="opacity:0.5;background:#ff0000">over</div>
     <div style="opacity:0.5"><div style="background:#00ff00;height:10px"></div></div>
     <div style="opacity:0.5;background:#0000ff"><div style="opacity:0.5;background:#ffff00;height:10px">x</div></div>|} in
   let has sub = let n = String.length d and m = String.length sub in
     let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
   check "opacity: a background under its text, one group at its opacity" (has "group 0,0 100x20 matrix(1,0,0,1,0,0) 2 items alpha 128");
   check "opacity: nothing overlapping, its items translucent as before"
     (has "fill 0,20 100x10 #00ff00" && not (has "group 0,20"));
   (let d = layout_of {|<style>body{margin:0}</style><div style="will-change:transform;background:#ff0000;width:10px;height:10px"></div><div style="will-change:color;background:#00ff00;width:10px;height:10px"></div>|} in
    let has sub = let n = String.length d and m = String.length sub in
      let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
    check "will-change: transform, the element one group of its own (a layer's), opaque; color, none"
      (has "group 0,0 10x10 matrix(1,0,0,1,0,0) 1 items layer" && has "fill 0,10 10x10 #00ff00"));
   (let d = layout_of {|<style>body{margin:0} @keyframes pu{from{transform:scale(0.5);opacity:1}to{transform:scale(2);opacity:0}}
      li{position:relative;list-style:none;width:50px;height:20px} li::before{content:'';position:absolute;right:0;top:0;width:10px;height:10px;background:#3366cc;animation:pu 3s ease-out infinite}</style><ul><li>x</li></ul>|} in
    let has sub = let n = String.length d and m = String.length sub in
      let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
    check "a ::before's animation of transform and opacity: a layer's group" (has " layer"));
   (let d = layout_of {|<style>body{margin:0}</style><div style="will-change:transform;transform:translateX(30px);background:#ff0000;width:10px;height:10px"></div>|} in
    let has sub = let n = String.length d and m = String.length sub in
      let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
    check "will-change: a translation on the layer's group, its items where laid out (the layer moved, not painted again)"
      (has "group 0,0 10x10 matrix(1,0,0,1,30,0) 1 items layer"));
   (let d = layout_of {|<style>body{margin:0} @keyframes sl{from{transform:translateX(0)}to{transform:translateX(100px)}}
      @keyframes co{from{color:red}to{color:blue}}</style>
      <div id=a style="animation:sl 1s linear infinite;background:#ff0000;width:10px;height:20px"></div>
      <div style="animation:co 1s linear infinite;background:#00ff00;width:10px;height:10px"></div>|} in
    let has sub = let n = String.length d and m = String.length sub in
      let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
    check "an animation of transform: a layer's group; of color: none" (has "group 0,0 10x20 matrix(1,0,0,1,0,0) 1 items layer" && has "fill 0,20 10x10 #00ff00");
    let plan = Hashtbl.fold (fun _ (da : Style.display_anim) acc ->
        if String.length da.da_key > 4 && String.sub da.da_key 0 4 = "a sl" then
          (match da.da_box with Some (w, h) -> da.da_plan ~w ~h | None -> None) else acc) Style.display_anims None in
    check "an animation of transform: the display's plan, from its box (layout's)"
      (match plan with
       | Some { Style.kf_segs = [ { kf_ms = 1000.; kf_x = Some 100.; kf_y = Some 0.; kf_opacity = None; _ } ];
                kf_from_x = Some 0.; kf_iterations; _ } -> kf_iterations = infinity
       | _ -> false));
   check "opacity: a translucent group in another, its opacity its own"
     (has "group 0,40 100x20 matrix(1,0,0,1,0,0) 2 items alpha 128"
      && (match Layout.unop 128 (Layout.Fill { x = 0; y = 0; w = 1; h = 1; color = Argb.make 64 0xffff00 }) with
          | Layout.Fill { color; _ } -> Argb.alpha color = 127 | _ -> false)
      && (match Layout.unop 128 (Layout.Fill { x = 0; y = 0; w = 1; h = 1; color = Argb.make 128 0xffff00 }) with
          | Layout.Fill { color; _ } -> Argb.alpha color = 0 | _ -> false)));
  (let ctx = { Style.vw = 800.; vh = 600.; root_fs = 16.; fs = 16.; parent_fs = 16. } in
   let tl s = Style.transform_list ctx (Css.parse_values s) in
   check "transform: matrix3d's plane" (tl "matrix3d(1,0,0,0, 0,1,0,0, 0,0,1,0, 5,6,0,1)" = Some [ Style.Tf_matrix (1., 0., 0., 1., 5., 6.) ]);
   check "transform: an unknown function" (tl "spin(1deg)" = None));
  (* border-radius (CSS Backgrounds 3) *)
  (let d = layout_of {|<style>body{margin:0} div{width:100px;height:40px}</style>
     <div style="border-radius:10px;background:#ff0000"></div>
     <div style="border-radius:50%;background:#00ff00"></div>
     <div style="border-radius:10px 20px / 5px;background:#0000ff"></div>
     <div style="border:2px solid #123456;border-radius:8px;box-sizing:border-box"></div>
     <div style="border-top-left-radius:30px 10px;background:#888888"></div>
     <div style="border-radius:200px;background:#abcdef"></div>
     <div style="border-radius:6px;overflow:hidden;background:#111111"><p style="margin:0">x</p></div>|} in
   let has sub = let n = String.length d and m = String.length sub in
     let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
   check "border-radius: one value" (has "round 0,0 100x40 r(10,10,10,10,10,10,10,10) #ff0000");
   check "border-radius: a percentage, of each side" (has "round 0,40 100x40 r(50,20,50,20,50,20,50,20) #00ff00");
   check "border-radius: horizontal / vertical" (has "round 0,80 100x40 r(10,5,20,5,10,5,20,5) #0000ff");
   check "border-radius: a border's ring and its hole" (has "hole 2,122 96x36");
   check "border-radius: a longhand's two radii" (has "round 0,160 100x40 r(30,10,0,0,0,0,0,0) #888888");
   check "border-radius: too large, scaled down" (has "round 0,200 100x40 r(20,20,20,20,20,20,20,20) #abcdef");
   check "border-radius: overflow hidden: a rounded group" (has "round 0,240 100x40"));
  (* aspect-ratio (CSS Sizing 4) *)
  (let d = layout_of {|<style>body{margin:0}</style><div style="width:320px;aspect-ratio:16/9;background:#0f0"></div><div style="height:50px;aspect-ratio:2;background:#00f;display:inline-block"></div><div style="width:100px;aspect-ratio:1;background:#f00">a lot of text that does not fit in the square box at all, so it grows taller than wide, many lines of it, more and more and more of them</div>|} in
   let has sub = let n = String.length d and m = String.length sub in
     let rec go i = i + m <= n && (String.sub d i m = sub || go (i + 1)) in go 0 in
   check "aspect-ratio: a height from the width" (has "fill 0,0 320x180 #00ff00");
   check "aspect-ratio: a width from the height (an inline-block)" (has "100x50 #0000ff");
   check "aspect-ratio: content makes it taller" (not (has "100x100 #ff0000")));
  check "img: picture: a source whose media fails skipped, then src"
    (src {|<picture><source srcset="w.png" media="(max-width: 600px)"><img src="z.png"></picture>|} = Some "z.png");
  check "img: picture: a source whose media holds"
    (src {|<picture><source srcset="w.png" media="(min-width: 800px)"><img src="z.png"></picture>|} = Some "w.png");
  (* the HTML Standard's source selection: sizes, src as 1x, densities *)
  let choice h = Layout.img_choice ~vw:1000 ~vh:800 (first_img h) in
  check "img: srcset's widths over sizes (300px): 400w"
    (choice {|<img src="s.png" srcset="a.png 200w, b.png 400w, c.png 800w" sizes="300px">|} = Some ("b.png", 400. /. 300.));
  check "img: sizes' first holding condition"
    (choice {|<img srcset="a.png 200w, b.png 600w, c.png 1000w" sizes="(max-width: 500px) 100px, (min-width: 900px) 50vw, 10px">|}
     = Some ("b.png", 600. /. 500.));
  check "img: no sizes: 100vw"
    (choice {|<img srcset="a.png 200w, b.png 1000w, c.png 2000w">|} = Some ("b.png", 1.));
  check "img: src the 1x candidate, among densities"
    (choice {|<img src="s.png" srcset="d.png 2x">|} = Some ("s.png", 1.));
  check "img: a 2x only: its pixels halved"
    (choice {|<img srcset="d.png 2x">|} = Some ("d.png", 2.) && Layout.density_corrected 2. (400, 300) = (200, 150))

(* forms: the state, what controls show, a submission (M5) *)
let forms () =
  let doc = Html.parse (List.assoc "forms" Pages.pages) in
  let by_name n = Option.get (Dom.find (fun x -> Dom.attr x "name" = Some n) doc) in
  let forms = let out = ref [] in
    Dom.iter (fun x -> if Dom.is_html x "form" then out := x :: !out) doc; List.rev !out in
  let f = List.hd forms in
  check "forms: the controls of a form, one outside it"
    (List.map (fun n -> Option.value (Dom.attr n "name") ~default:"-") (Forms.controls f)
     = [ "name"; "q"; "pw"; "c"; "d"; "r"; "r"; "s"; "t"; "go"; "-"; "no"; "out" ]);
  check "forms: what they show"
    ((Forms.shown (by_name "pw")).text = "\xe2\x80\xa2\xe2\x80\xa2"
     && (Forms.shown (by_name "q")).placeholder && (Forms.shown (by_name "q")).text = "Search..."
     && (Forms.shown (by_name "s")).text = "second"
     && (Forms.shown (by_name "c")).mark = `Check && (Forms.shown (by_name "d")).mark = `None);
  let base = "about:test/forms" in
  check "forms: GET, by a button"
    (Forms.submit ~base ~submitter:(by_name "go") f
     = Forms.Get "about:test/basic?name=Ada&q=&pw=ab&c=on&r=2&s=b&t=hello&h=x+y%26z&go=Send&out=1");
  Forms.toggle (by_name "d");
  Forms.toggle (Option.get (Dom.find (fun x -> Dom.attr x "value" = Some "1") doc));
  Forms.set_value (by_name "name") "Grace Hopper";
  Forms.select (by_name "s") (List.nth (Forms.options (by_name "s")) 2);
  check "forms: changed, and by Enter (no button)"
    (Forms.submit ~base f
     = Forms.Get "about:test/basic?name=Grace+Hopper&q=&pw=ab&c=on&d=yes&r=1&s=third&t=hello&h=x+y%26z&out=1");
  check "forms: POST, a button element's value"
    (Forms.submit ~base:"https://a.org/x" ~submitter:(by_name "btn") (List.nth forms 1)
     = Forms.Post ("https://a.org/post", ("application/x-www-form-urlencoded", "a=b&btn=v")))

(* the DOM's operations for scripts (M6) *)
let dom_api () =
  (* a long selector list, indexed by its subjects: an element matches as
     it matches the list tried whole (mynos-3a9g.89) *)
  (let doc = Html.parse {|<div id=a class="x y" data-k=1><p>one</p><p class=x title=t>two</p><span lang=en>s</span>
     <x-foo><x-bar data-v="q"></x-bar></x-foo><svg viewBox="0 0 1 1"><foreignObject><b>f</b></foreignObject><linearGradient/></svg></div>|} in
   let sels = String.concat ", " [ "x-foo"; "x-bar[data-v=q]"; "#a"; ".y p"; "p.x"; "[title]"; "[viewbox]"; "foreignobject";
                                    "lineargradient"; "div > span"; ":not(p)"; "span:first-child"; "[lang|=en]"; "b"; "#zz"; ".nope" ] in
   let sels_no_any = String.concat ", " [ "x-foo"; "x-bar[data-v=q]"; "#a"; ".y p"; "p.x"; "[title]"; "[viewbox]"; "foreignobject";
                                          "lineargradient"; "div > span"; "[lang|=en]"; "b"; "#zz"; ".nope" ] in
   List.iter (fun (what, sel) ->
       let l = Option.get (Selector.parse_list (Css.parse_values sel)) in
       let m = Dom_api.matcher l in
       let ok = ref true and n = ref 0 in
       Dom.iter (fun e -> match e.kind with
           | Dom.Element _ -> if m e <> Selector.any l e then ok := false; if m e then incr n
           | _ -> ()) doc;
       check ("dom api: a long selector list indexed, as tried whole, " ^ what) (!ok && !n > 5))
     [ ("some for any element", sels); ("each with a subject's key", sels_no_any) ]);
  let doc = Html.parse {|<div id="a" class="x y"><p>one</p><p class="x">two &amp; three</p></div>|} in
  let t = Dom_api.create doc in
  let call op args = Dom_api.call t op args in
  let handles l = List.filteri (fun i _ -> i mod 3 = 0) l in
  let d = List.hd (call "document" []) in
  let a = call "byId" [ d; "a" ] in
  check "dom api: a node, as handle, type, name" (List.length a = 3 && List.nth a 1 = "1" && List.nth a 2 = "DIV");
  let a = List.hd a in
  check "dom api: querySelectorAll" (List.length (handles (call "queryAll" [ a; "p" ])) = 2
                                    && List.length (handles (call "byClass" [ d; "x" ])) = 2);
  call "setAttr" [ a; "title"; "t" ] |> ignore;
  check "dom api: attributes" (call "getAttr" [ a; "title" ] = [ "t" ] && call "getAttr" [ a; "nope" ] = []);
  let li = List.hd (call "create" [ d; "li" ]) in
  ignore (call "setText" [ li; "new <one>" ]);
  ignore (call "insert" [ a; li; "" ]);
  check "dom api: innerHTML, as the page now is"
    (call "html" [ a ] = [ {|<p>one</p><p class="x">two &amp; three</p><li>new &lt;one&gt;</li>|} ] && t.changed);
  ignore (call "setHtml" [ a; "<b>b</b>c" ]);
  check "dom api: innerHTML set" (call "text" [ a ] = [ "bc" ] && List.length (handles (call "children" [ a ])) = 2);
  check "dom api: a node into its own child is refused"
    (match call "insert" [ List.hd (call "children" [ a ]); a; "" ] with _ -> false | exception Failure _ -> true);
  check "dom api: a bad selector is an error"
    (match call "query" [ a; "p[" ] with _ -> false | exception Failure m -> String.length m > 0);
  (* a query's answer kept while nothing changed, not after an attribute,
     an insertion, a removal *)
  (let n sel = List.length (handles (call "queryAll" [ d; sel ])) in
   let before = n "b[data-k]" in
   let b = List.hd (handles (call "queryAll" [ d; "b" ])) in
   ignore (call "setAttr" [ b; "data-k"; "1" ]);
   let after_attr = n "b[data-k]" in
   let i = List.hd (call "create" [ d; "b" ]) in
   ignore (call "setAttr" [ i; "data-k"; "2" ]);
   let detached = n "b[data-k]" in
   ignore (call "insert" [ a; i; "" ]);
   let inserted = n "b[data-k]" in
   ignore (call "removeChild" [ a; b ]);
   let removed = n "b[data-k]" in
   check "dom api: a query again, after changes" (before = 0 && after_attr = 1 && detached = 1 && inserted = 2 && removed = 1
                                                  && call "query" [ d; "i[title]" ] = []));
  (* an iframe's sandbox attribute: its flags (the HTML Standard's parse a
     sandboxing directive: tokens ASCII case-insensitive, each allow- token
     lifting its flags); a sandboxed document's popups and forms refused *)
  (let f = Dom_api.sandbox_flags "ALLOW-scripts\tallow-same-origin  allow-top-navigation-by-user-activation" in
   let all = Dom_api.sandbox_flags "" in
   check "dom api: sandbox flags from the sandbox attribute"
     (not (List.mem "scripts" f) && not (List.mem "origin" f) && List.mem "forms" f && List.mem "top-navigation" f
      && not (List.mem "top-navigation-user" f) && List.mem "navigation" f
      && List.for_all (fun x -> List.mem x all) [ "scripts"; "origin"; "forms"; "auxiliary-navigation"; "modals"; "downloads" ]
      && Dom_api.sandbox_union [ "forms" ] [ "forms"; "scripts" ] = [ "forms"; "scripts" ]);
   t.sandbox <- all;
   t.activation <- t.clock ();
   let opened = call "open" [ "https://example.com/" ] in
   let submitted = call "submitNav" [ a; ""; "get"; "https://example.com/"; ""; "" ] in
   t.sandbox <- [];
   check "dom api: a sandboxed document opens no tab, sends no form"
     (opened = [ "0" ] && submitted = [] && t.submit_request = None && t.opened = []));
  (* the DOM Standard's core (Nodes) *)
  let throws name f = match f () with _ -> false | exception Failure m -> m = "DOMException:" ^ name ^ ":" ^ (String.concat ":" (List.tl (List.tl (String.split_on_char ':' m)))) in
  check "dom core: names validated (createElement, createElementNS)"
    (throws "InvalidCharacterError" (fun () -> call "create" [ d; "1a" ])
     && throws "NamespaceError" (fun () -> call "createNS" [ d; ""; "p:x" ])
     && throws "NamespaceError" (fun () -> call "createNS" [ d; "urn:x"; "xmlns" ])
     && List.nth (call "create" [ d; "A" ]) 2 = "A" && List.nth (call "create" [ d; "\xc3\xa9" ]) 1 = "1");
  let x = List.hd (call "newDocument" [ "application/xml" ]) in
  let e = List.hd (call "createNS" [ x; "urn:x"; "p:Foo" ]) in
  check "dom core: an XML document's element: its case, namespace, prefix"
    (call "elementNs" [ e ] = [ "1urn:x"; "p"; "Foo" ] && List.nth (call "create" [ x; "Bar" ]) 2 = "Bar"
     && List.nth (call "create" [ x; "Bar" ]) 1 = "1n");
  ignore (call "insert" [ x; e; "" ]);
  check "dom core: a document has one element"
    (throws "HierarchyRequestError" (fun () -> call "insert" [ x; List.hd (call "createNS" [ x; ""; "b" ]); "" ])
     && throws "HierarchyRequestError" (fun () -> call "insert" [ x; List.hd (call "createText" [ x; "t" ]); "" ])
     && throws "NotFoundError" (fun () -> call "removeChild" [ a; e ]));
  check "dom core: namespaces looked up"
    (call "lookupNs" [ e; "1p" ] = [ "urn:x" ] && call "lookupPrefix" [ e; "urn:x" ] = [ "p" ] && call "lookupNs" [ e; "0" ] = []);
  ignore (call "setAttrNS" [ e; "urn:y"; "q:k"; "v" ]);
  check "dom core: attributes by namespace"
    (call "getAttrNS" [ e; "urn:y"; "k" ] = [ "v" ] && call "getAttr" [ e; "q:k" ] = [ "v" ]
     && call "attrList" [ e ] = [ "urn:y"; "q"; "k"; "v" ]);
  let c = List.hd (call "import" [ d; a; "1" ]) in
  check "dom core: clone, equal, owner"
    (call "isEqual" [ a; c ] = [ "1" ] && call "ownerDocument" [ c ] = call "document" [] && c <> a
     && List.hd (call "ownerDocument" [ e ]) = x);
  ignore (call "adopt" [ x; c ]);
  check "dom core: adopted" (List.hd (call "ownerDocument" [ c ]) = x)

(* the XML parser *)
let xml () =
  let doc = Xml.parse {|<?xml version="1.0"?>
<!DOCTYPE r [ <!ENTITY e "an &#233;ntity"> ]>
<r xmlns="urn:a" xmlns:p="urn:p"><p:k p:at="1" b="&lt;&e;">t&amp;x<![CDATA[<raw>]]></p:k><!--c--></r>|} in
  let root = Option.get (Nodes.document_element doc) in
  let k = List.hd (Dom.children root) in
  check "xml: namespaces, prefixes"
    (Dom.ns root = Some (Dom.Other_ns "urn:a") && Dom.ns k = Some (Dom.Other_ns "urn:p") && Nodes.qualified_name k = "p:k"
     && Nodes.find_attr_ns k (Some "urn:p") "at" <> None && Nodes.find_attr_ns k None "b" <> None);
  check "xml: references, entities, CDATA, comments"
    (Dom.attr k "b" = Some "<an \xc3\xa9ntity"
     && List.map (fun (n : Dom.node) -> match n.kind with Text { data; cdata } -> (data, cdata) | _ -> ("", false)) (Dom.children k)
        = [ ("t&x", false); ("<raw>", true) ]
     && List.length (Dom.children root) = 2);
  let bad s = match Xml.parse s with _ -> false | exception Xml.Error _ -> true in
  check "xml: not well-formed"
    (bad "<a><b></a>" && bad "<a>&nope;</a>" && bad "<p:a/>" && bad "<a x='1' x='2'/>" && bad "<a/><b/>" && bad "<a>]]></a>");
  let x = Xml.parse {|<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "x"><html xmlns="http://www.w3.org/1999/xhtml">&nbsp;</html>|} in
  check "xml: XHTML's named references" (Dom.text_content x = "\xc2\xa0" && Dom.ns (Option.get (Nodes.document_element x)) = Some Dom.Html)

(* cookies (RFC 6265) *)
let cookies () =
  check "cookies: dates"
    (Cookies.parse_date "Sun, 06 Nov 1994 08:49:37 GMT" = Some 784111777.
     && Cookies.parse_date "Sunday, 06-Nov-94 08:49:37 GMT" = Some 784111777.
     && Cookies.parse_date "Sun Nov  6 08:49:37 1994" = Some 784111777.);
  let now = 1_800_000_000. in
  let j = Cookies.create () in
  let set ?(host = "www.example.com") ?(path = "/a/b") ?(secure = true) h =
    Cookies.set j ~now ~host ~path ~secure_origin:secure h in
  let get ?script ?(host = "www.example.com") ?(path = "/a/b") ?(secure = true) () =
    Cookies.header ?script j ~now ~host ~path ~secure in
  set "a=1";
  set "b=2; Domain=example.com; Path=/";
  set "c=3; Secure; HttpOnly";
  set "d=4; Max-Age=60";
  check "cookies: sent back, host-only and the domain's"
    (get () = Some "a=1; c=3; d=4; b=2" && get ~host:"news.example.com" ~path:"/" () = Some "b=2");
  check "cookies: the path, secure, HttpOnly"
    (get ~path:"/x" () = Some "b=2" && get ~secure:false () = Some "a=1; d=4; b=2"
     && get ~script:true () = Some "a=1; d=4; b=2");
  set "a=one";
  set "d=gone; Max-Age=0";
  check "cookies: replaced, and deleted" (get () = Some "a=one; c=3; b=2");
  set "e=5; Domain=com";
  set "f=6; Domain=other.org";
  check "cookies: a domain too wide, or another's, refused" (get ~host:"x.com" ~path:"/" () = None
                                                            && get ~host:"other.org" ~path:"/" () = None);
  set "h=x\ny; Path=/";
  set "i=x\001y; Path=/";
  set "k=a\tb; Path=/";
  check "cookies: control characters: refused, a tab kept"
    (get ~host:"www.example.com" ~path:"/" () = Some "b=2; k=a\tb");
  set "g=7; Expires=Wed, 01 Jan 2031 00:00:00 GMT; Path=/";
  let back = Cookies.of_string (Cookies.to_string j ~now) in
  check "cookies: saved, those that outlive the session"
    (Cookies.header back ~now ~host:"www.example.com" ~path:"/" ~secure:true = Some "g=7");
  (* RFC 6265bis's storage model: a script's (non-HTTP) cookies, the
     prefixes, an insecure origin, the sizes *)
  let j = Cookies.create () in
  let set ?http ?(host = "www.example.com") ?(secure = true) h =
    Cookies.set ?http j ~now ~host ~path:"/" ~secure_origin:secure h in
  let get ?(secure = true) () = Cookies.header j ~now ~host:"www.example.com" ~path:"/" ~secure in
  set "h=1; HttpOnly";
  set ~http:false "h=2";
  set ~http:false "s=1; HttpOnly";
  check "cookies: a script's: no HttpOnly one, none replaced" (get () = Some "h=1");
  set "__Secure-a=1";
  set "__secure-b=1; Path=/";
  set "__Secure-c=1; Secure";
  set "__Host-d=1; Secure; Domain=example.com; Path=/";
  set "__Host-e=1; Secure";
  set "__Host-f=1; Secure; Path=/";
  check "cookies: the __Secure- and __Host- prefixes" (get () = Some "h=1; __Secure-c=1; __Host-f=1");
  set "t=1; Secure";
  set ~secure:false "t=2";
  check "cookies: a secure one not shadowed from an insecure origin"
    (get () = Some "h=1; __Secure-c=1; __Host-f=1; t=1" && get ~secure:false () = Some "h=1");
  set ("big=" ^ String.make 4094 'x');
  set ("fit=" ^ String.make 4093 'x' ^ "; Max-Age=0");
  set "solo";
  set "=";
  set "__Host-g";
  check "cookies: over 4096 bytes refused, a nameless one its value alone"
    (get ~secure:false () = Some "h=1; solo");
  set "n=1";
  set "n=2; Domain=example.com";
  check "cookies: host-only and the domain's, two of a name"
    (List.length (List.filter (fun (c : Cookies.cookie) -> c.name = "n") j.cookies) = 2)

(* the painting order (CSS 2.1 Appendix E, step 8): positioned boxes of
   z-index auto and 0 in tree order, a rounded one clipping its content
   (a group) at its own place, a stacking context's background with it *)
let stacking () =
  let pos what d = let rec find i = if i + String.length what > String.length d then -1
                     else if String.sub d i (String.length what) = what then i else find (i + 1) in find 0 in
  (* (groups' items too) *)
  let layout_of html =
    let doc = Html.parse html in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    Layout.dump ~deep:true (Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc) in
  (* (a YouTube Short: its thumbnail first in the tree, its player, a
     rounded context of z-index 0 deeper in positioned boxes, after) *)
  let d = layout_of {|<style>body{margin:0}.seq{position:relative;width:300px;height:200px}
    .thumb{position:absolute;left:0;top:0;width:300px;height:200px;background:#ff0000}
    .rel{position:relative}
    #sp{position:relative;z-index:0;overflow:hidden;border-radius:12px;width:300px;height:200px;background:#000000}
    .v{position:absolute;left:0;top:0;width:300px;height:200px;background:#00ff00}</style>
    <div class=seq><div class=thumb></div><div class=rel><div class=rel><div id=sp><div class=v></div></div></div></div></div>|} in
  let t = pos "#ff0000" d and v = pos "#00ff00" d in
  check "stacking: a later rounded context of z-index 0 over an earlier positioned box" (t >= 0 && v > t);
  (* the other order: the later z-index auto box on top *)
  let d = layout_of {|<style>body{margin:0}.seq{position:relative;width:300px;height:200px}
    .thumb{position:absolute;left:0;top:0;width:300px;height:200px;background:#ff0000}
    .rel{position:relative}
    #sp{position:relative;z-index:0;overflow:hidden;border-radius:12px;width:300px;height:200px;background:#000000}
    .v{position:absolute;left:0;top:0;width:300px;height:200px;background:#00ff00}</style>
    <div class=seq><div class=rel><div class=rel><div id=sp><div class=v></div></div></div></div><div class=thumb></div></div>|} in
  let t = pos "#ff0000" d and v = pos "#00ff00" d in
  check "stacking: a later positioned box over an earlier rounded context" (v >= 0 && t > v);
  (* a rounded box clipping its content that forms no stacking context: a
     z-index -1 inside goes under the page's flow, the box and the rest of
     it stay in theirs (Gmail's list, its panel rounded: all of it was
     under the page's background) *)
  let panel ?(inner = "position:relative;z-index:-1") ?(after = "") css = layout_of (Printf.sprintf
      {|<style>body{margin:0}#page{background:#00ff00;width:300px;height:200px}
      #panel{overflow:hidden;border-radius:16px;background:#fefefe;width:280px;height:180px;%s}</style>
      <div id=page><div id=panel><p>MAIL</p><div style="%s;background:#0000ff">INNER</div></div>%s</div>|} css inner after) in
  let order d l = let p = List.map (fun w -> pos w d) l in List.for_all (fun x -> x >= 0) p && List.sort compare p = p in
  check "stacking: a rounded box in the flow, a z-index -1 in it"
    (order (panel "") [ "#0000ff"; "#00ff00"; "#fefefe"; "MAIL" ]);
  check "stacking: a rounded z-index auto box, a z-index -1 in it"
    (order (panel "position:relative") [ "#00ff00"; "#fefefe"; "MAIL" ]);
  check "stacking: a rounded stacking context keeps its z-index -1 over its background"
    (order (panel "position:relative;z-index:0") [ "#00ff00"; "#fefefe"; "#0000ff"; "MAIL" ]);
  check "stacking: a rounded box in the flow, a z-index 3 in it over a later z-index 1"
    (order (panel ~inner:"position:relative;z-index:3"
              ~after:"<div style='position:absolute;left:0;top:0;z-index:1;width:99px;height:99px;background:#ff0000'></div>" "")
       [ "#00ff00"; "#fefefe"; "MAIL"; "#ff0000"; "#0000ff" ]);
  (* (the Short's player again, in a rounded box of the flow: the group at
     the player's level, not at its background's below it) *)
  let d = layout_of {|<style>body{margin:0}.seq{position:relative;width:300px;height:200px}
    .thumb{position:absolute;left:0;top:0;width:300px;height:200px;background:#ff0000}
    .box{overflow:hidden;border-radius:12px;width:300px;height:200px}
    #sp{position:relative;z-index:0;width:300px;height:200px;background:#0000ff}</style>
    <div class=seq><div class=thumb></div><div class=box><div id=sp></div></div></div>|} in
  check "stacking: a context of z-index 0 in a rounded box of the flow, over an earlier positioned box"
    (order d [ "#ff0000"; "#0000ff" ]);
  (* two positioned neighbours, nothing between them: each with its content *)
  List.iter (fun (name, a, b) ->
      let d = layout_of (Printf.sprintf {|<style>body{margin:0}.a{position:absolute;left:0;top:0;width:90px;height:90px}i{display:block;width:50px;height:50px}</style>
        <div class=a style="background:#aa0000;%s"><i style="background:#aa1111"></i></div><div class=a style="background:#bb0000;%s"><i style="background:#bb1111"></i></div>|} a b) in
      check ("stacking: two neighbours, each with its content: " ^ name) (order d [ "#aa0000"; "#aa1111"; "#bb0000"; "#bb1111" ]))
    [ "auto, auto", "", ""; "3, 3", "z-index:3", "z-index:3"; "0, auto", "z-index:0", ""; "fixed, fixed", "position:fixed", "position:fixed";
      "fixed, absolute", "position:fixed", ""; "absolute, fixed", "", "position:fixed";
      "relative 3, absolute 3", "position:relative;z-index:3", "z-index:3"; "absolute 3, relative 3", "z-index:3", "position:relative;z-index:3" ];
  (* Gmail's message window (mynos-3a9g.122): over the list's toolbar,
     sticky, earlier in the tree and of its z-index; its Send row, fixed in
     it, over its white, whatever clips between them *)
  List.iter (fun css ->
      let d = layout_of (Printf.sprintf {|<style>body{margin:0}.t{position:relative;height:500px}.sc{overflow:hidden auto;height:400px}
        .bar{position:sticky;top:0;z-index:3;height:48px;background:#ff0000}.dw{position:absolute;left:0;top:0;width:100%%;height:100%%;z-index:3;overflow:hidden}
        .w{background:#00ff00;height:300px}</style><div class=t><div style="%s"><div class=sc><div class=bar></div><div style="height:900px"></div></div></div></div>
        <div class=dw><div class=w></div></div>|} css) in
      check ("stacking: a window over a sticky bar of its z-index, earlier: " ^ css) (order d [ "#ff0000"; "#00ff00" ]))
    [ ""; "overflow:hidden;border-radius:16px" ];
  List.iter (fun (name, panel, after) ->
      let d = layout_of (Printf.sprintf {|<style>body{margin:0}.dw{position:absolute;left:0;top:0;width:100%%;height:100%%;z-index:3;overflow:hidden}
        .p{background:#fefefe;overflow:hidden;height:420px;%s}.x{position:relative;z-index:0;background:#0000ff;height:360px}
        .s{position:fixed;bottom:16px;left:0;width:418px;height:60px;background:#ff0000}</style>
        <div class=dw><div class=p><div class=x></div><div style="position:relative;z-index:1"><div class=s></div></div></div>%s</div>|} panel after) in
      check ("stacking: a fixed box in a window, over the window's own: " ^ name)
        (order d ([ "#fefefe"; "#0000ff"; "#ff0000" ] @ if after = "" then [] else [ "#00ff00" ])))
    [ "plain", "", ""; "rounded", "border-radius:20px", ""; "rounded, scrolled", "border-radius:20px;overflow-y:auto", "";
      "a rounded context", "border-radius:20px;position:relative;z-index:0", "";
      "under a later box of a higher z-index there", "", "<div style='position:absolute;top:0;z-index:2;width:9px;height:9px;background:#00ff00'></div>" ]

(* what a click finds: the box painted last there. A message's window, its
   Send row fixed in it, among contexts sorted and numbered or not (seal) *)
let clicks () =
  let at html pts =
    let doc = Html.parse html in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    let page = Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc in
    List.map (fun (x, y) -> match Layout.element_at () page ~x ~y with
        | Some n -> Option.value (Dom.attr n "id") ~default:(Dom.name n) | None -> "-") pts in
  let window ~send ~extra = Printf.sprintf {|<style>body{margin:0}#list{position:relative;height:600px}#bar{position:sticky;top:0;z-index:3;height:48px}
    #dw{position:absolute;left:0;top:0;width:100%%;height:100%%;z-index:3;overflow:hidden}#w{position:relative;height:600px;width:400px}
    #text{position:relative;z-index:0;height:590px}#send{position:fixed;left:0;bottom:16px;width:300px;height:60px;%s}</style>
    <div id=list><div id=bar>bar</div><div>%s</div></div>
    <div id=dw><div id=w>%s<div id=text></div><div style="position:relative;z-index:1"><div id=send><b id=b>Send</b></div></div></div></div>|}
      send (String.concat "" (List.init 40 (fun i -> Printf.sprintf "<p style='position:relative;z-index:%d'>%d</p>" (i mod 3) i))) extra in
  List.iter (fun (name, extra) ->
      check ("clicks: a fixed row in a window, " ^ name)
        (at (window ~send:"" ~extra) [ (200, 560); (5, 535); (200, 300); (200, 20) ] = [ "send"; "b"; "text"; "text" ]))
    [ "in order", ""; "among z-indexes out of order",
                      "<i style='position:absolute;z-index:5;left:700px;top:0'>x</i><i style='position:absolute;z-index:-1'>y</i>" ];
  check "clicks: a fixed row that takes none, what is under it"
    (at (window ~send:"pointer-events:none" ~extra:"") [ (200, 560) ] = [ "text" ])

(* a table's columns (CSS Tables 3, distributing the width): the room left
   to the columns with no width; a cell no narrower than its content *)
let table_widths () =
  let widths ?(css = "") cells =
    let doc = Html.parse (Printf.sprintf {|<style>body{margin:0}table{width:450px;border-collapse:collapse;%s}td{padding:0;height:20px}
      i{display:inline-block;width:28px;height:9px}</style><table><tr>%s</tr></table>|} css cells) in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    let page = Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc in
    let idx = Layout.index page in
    let out = ref [] in
    Dom.walk ~enter:(fun n -> if Dom.is_html n "td" then
                        Option.iter (fun (r : Layout.rect) -> out := r.rw :: !out) (Layout.element_box idx n); true) ~leave:ignore doc;
    List.rev !out in
  let check name got want =
    if got <> want then Printf.printf "table widths: %s: %s\n" name (String.concat " " (List.map string_of_int got));
    check ("table widths: " ^ name) (got = want) in
  check "a column with no width takes the room (Gmail's title), its buttons' as wide as they are"
    (widths "<td>New<td style='width:60px;padding:0 12px 0 4px;white-space:nowrap'><i></i><i></i><i></i>") [ 350; 100 ];
  check "a length wider than its content" (widths "<td>New<td style='width:120px'><i></i>") [ 330; 120 ];
  check "a percentage" (widths "<td style='width:20%'><i></i><td>New") [ 90; 360 ];
  check "lengths alone share it" (widths "<td style='width:50px'><td style='width:100px'>") [ 150; 300 ];
  check "table-layout: fixed, a cell's own width" (widths ~css:"table-layout:fixed" "<td>New<td style='width:60px;white-space:nowrap'><i></i><i></i><i></i>") [ 390; 60 ]

(* clip-path: inset(), and a caret on a line break (Gmail's message window) *)
let compose_bits () =
  let lay html =
    let doc = Html.parse ("<style>body{margin:0}</style>" ^ html) in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    (doc, Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc) in
  let has d what = let n = String.length what in
    let rec find i = i + n <= String.length d && (String.sub d i n = what || find (i + 1)) in find 0 in
  let row css = Layout.dump ~deep:true (snd (lay (Printf.sprintf {|<div style="width:100px;height:20px;background:#eeeeee;%s">
    <div style="width:20px;height:30px;background:#ff0000"></div><div style="width:20px;height:20px;background:#0000ff"></div></div>|} css))) in
  let d = row "" in
  check "clip-path: none: what overflows is drawn" (has d "20x30 #ff0000" && has d "20x20 #0000ff");
  let d = row "clip-path:inset(-100vh -100vw 0 -100vw)" in
  check "clip-path: inset(): cut at the bottom, the rest whole" (has d "20x20 #ff0000" && has d "100x20 #eeeeee" && not (has d "#0000ff"));
  let d = row "clip-path:inset(5px 85px 0 10%)" in
  check "clip-path: inset(): each side, a percentage" (has d "10,5 5x15 #ff0000" && has d "10,5 5x15 #eeeeee" && not (has d "#0000ff"));
  let caret html =
    let doc, page = lay html in
    let brs = ref [] in
    Dom.walk ~enter:(fun n -> if Dom.is_html n "br" then brs := n :: !brs; true) ~leave:ignore doc;
    List.rev_map (fun br -> Layout.caret_rect page br 0) !brs in
  check "caret: on the line break alone in an empty paragraph"
    (caret "<div style='min-height:85px;line-height:20px;padding:7px'><div><br></div></div>" = [ Some (7, 7, 20) ]);
  check "caret: on a second line break, a line down"
    (caret "<div style='line-height:20px'><br><br></div>" = [ Some (0, 0, 20); Some (0, 20, 20) ])

(* an inline box's background over its padding, its borders, its corners
   rounded, a piece in each line (CSS 2.1 10.8, Backgrounds 3 7.1,
   box-decoration-break: slice): badges, tags, <code> with padding *)
(* a shorthand's longhands, as CSSOM holds them (Shorthand) *)
let shorthands () =
  let ex name text = match Shorthand.expand name (Css.parse_values text) with
    | Some l -> String.concat "; " (List.map (fun (n, v) -> n ^ ": " ^ v) l)
    | None -> "(as written)" in
  let eq name got want = if got <> want then Printf.printf "  got: %s\n" got; check ("shorthands: " ^ name) (got = want) in
  eq "margin, two values" (ex "margin" "1px 2px") "margin-top: 1px; margin-right: 2px; margin-bottom: 1px; margin-left: 2px";
  eq "border-top, any order, color initial" (ex "border-top" "solid 2px") "border-top-width: 2px; border-top-style: solid; border-top-color: currentcolor";
  eq "text-decoration, a line of two words" (ex "text-decoration" "underline overline red")
    "text-decoration-line: underline overline; text-decoration-thickness: auto; text-decoration-style: solid; text-decoration-color: red";
  eq "border-radius with a slash" (ex "border-radius" "1px 2px / 3px")
    "border-top-left-radius: 1px 3px; border-top-right-radius: 2px 3px; border-bottom-right-radius: 1px 3px; border-bottom-left-radius: 2px 3px";
  eq "flex: 1" (ex "flex" "1") "flex-grow: 1; flex-shrink: 1; flex-basis: 0%";
  eq "flex: none" (ex "flex" "none") "flex-grow: 0; flex-shrink: 0; flex-basis: auto";
  eq "place-items, one value" (ex "place-items" "center") "align-items: center; justify-items: center";
  eq "a CSS-wide keyword to all" (ex "gap" "inherit") "row-gap: inherit; column-gap: inherit";
  eq "var() kept as written" (ex "margin" "var(--m)") "(as written)";
  eq "background kept as written" (ex "background" "red") "(as written)"

(* a table's row groups' and rows' backgrounds (CSS 2.1 17.5.1), their
   alpha kept: sql.js's results, a stripe of rgba(255,255,255,.03) on a
   dark page, were opaque white *)
let table_backgrounds () =
  let body = {|<style>body{margin:0;background:#0f1923;color:#e9ecef;font:14px sans-serif}table{width:300px;border-collapse:collapse}td{padding:2px}tr:nth-child(even){background:rgba(255,255,255,0.03)}thead{background:#ff0000}tfoot{background:rgba(0,0,255,0.5)}</style><table><thead><tr><td>h</td></tr><tr><td>h2</td></tr></thead><tr><td>a</td></tr><tr><td>b</td></tr><tr><td>c</td></tr><tfoot><tr><td>f</td></tr></tfoot></table>|} in
  let doc = Html.parse body in
  let sheets = List.concat_map (function
      | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
      | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
  let d = Layout.dump (Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc) in
  let has what = let n = String.length what in
    let rec find i = i + n <= String.length d && (String.sub d i n = what || find (i + 1)) in find 0 in
  let check name ok = if not ok then print_string d; check ("table backgrounds: " ^ name) ok in
  check "a translucent row's, translucent" (has "fill 0,66 300x22 #ffffff/08" && not (has "#ffffff\n"));
  let at what = let n = String.length what in
    let rec find i = if i + n > String.length d then max_int else if String.sub d i n = what then i else find (i + 1) in find 0 in
  check "a thead's over its rows, under the row's own" (has "fill 0,0 300x44 #ff0000" && at "fill 0,0 300x44 #ff0000" < at "fill 0,22 300x22 #ffffff/08");
  check "a tfoot's" (has "fill 0,110 300x22 #0000ff/80")

(* a translucent border: as given (rgba(0,0,0,.1): drawn opaque black,
   every faint divider; a ring's colour the same) *)
let translucent_borders () =
  let lay body =
    let doc = Html.parse ({|<style>body{margin:0}</style>|} ^ body) in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    Layout.dump (Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc) in
  let has d what = let n = String.length what in
    let rec find i = i + n <= String.length d && (String.sub d i n = what || find (i + 1)) in find 0 in
  let d = lay "<div style='height:10px;border-bottom:1px solid rgba(0,0,0,.1)'></div>" in
  if not (has d "fill 0,10 800x1 #000000/1a") then print_string d;
  check "borders: a translucent one, translucent" (has d "fill 0,10 800x1 #000000/1a");
  let d = lay "<div style='height:10px;border:2px solid rgba(255,0,0,.5);border-radius:4px'></div>" in
  if not (has d "#ff0000/80") then print_string d;
  check "borders: a translucent ring, translucent" (has d "#ff0000/80");
  let d = lay "<div style='height:10px;border-bottom:1px solid #00ff00'></div>" in
  check "borders: an opaque one, opaque" (has d "fill 0,10 800x1 #00ff00\n")

let inline_boxes () =
  let lay ?(width = 800) body =
    let doc = Html.parse ({|<style>body{margin:0;font:14px sans-serif;line-height:20px}</style>|} ^ body) in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    Layout.dump (Layout.layout ~width ~height:600 (Style.compute ~width ~height:600 sheets doc) doc) in
  let has d what = let n = String.length what in
    let rec find i = i + n <= String.length d && (String.sub d i n = what || find (i + 1)) in find 0 in
  let check name d yes no = let ok = List.for_all (has d) yes && not (List.exists (has d) no) in
    if not ok then print_string d; check ("inline boxes: " ^ name) ok in
  check "a background over the padding" (lay "<p>a <span style='background:#ff0000;padding:2px 8px'>bb</span> c</p>")
    [ "fill 12,13 32x22 #ff0000"; "text 20,29 sans 14 #000000 bb" ] [];
  check "its border, nothing drawn in its padding's room"
    (lay "<p>a <span style='border:1px solid #0000ff;padding:0 4px'>bb</span> c</p>")
    [ "fill 12,14 26x1 #0000ff"; "fill 12,14 1x20 #0000ff"; "fill 37,14 1x20 #0000ff" ] [ "x0 #0000ff"; "1x1 #0000ff" ];
  check "a badge, rounded" (lay "<p>a <span style='background:#ff0000;padding:2px 8px;border-radius:10px'>bb</span> c</p>")
    [ "round 12,13 32x22 r(10,10,10,10,10,10,10,10) #ff0000" ] [ "fill 12,13" ];
  check "two lines: the left edge on the first piece, the right on the last"
    (lay ~width:120 "<p>aaaa <span style='background:#ff0000;padding:0 8px;border:2px solid #0000ff;border-radius:4px'>bb cccc dddd eeee</span> f</p>")
    [ "round 35,13 58x22 r(4,4,0,0,0,0,4,4) #ff0000"; "hole 37,15 56x18 #0000ff";
      "round 0,33 76x22 r(0,0,4,4,4,4,0,0) #ff0000"; "hole 0,35 74x18 #0000ff" ] [];
  check "nested: the outer one under the inner one"
    (lay "<p><span style='background:#ff0000'>x <b style='background:#00ff00'>y</b> z</span></p>")
    [ "fill 0,15 30x18 #ff0000\nfill 11,15 8x18 #00ff00" ] [];
  check "display: contents: none of its own"
    (lay "<p><span style='display:contents;background:#ff0000;padding:0 9px'>x</span></p>") [ "text 0,29" ] [ "#ff0000" ]

(* ::before and ::after of a flex or grid container: its first and last
   items (CSS Flexbox 4, CSS Grid 6: generated boxes are children as any),
   blockified; positioned ones placed as its children (Gmail's stars,
   checkboxes, its buttons' icons) *)
let generated_items () =
  let lay ?(css = "") body =
    let doc = Html.parse (Printf.sprintf {|<style>body{margin:0;font-size:14px;line-height:20px}.c{display:flex;width:200px;height:20px}
      .b::before{content:"";width:20px;height:20px;background:#ff0000}.a::after{content:"";width:30px;height:20px;background:#0000ff}
      i{display:block;width:40px;height:20px;background:#00ff00}%s</style>%s|} css body) in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    Layout.dump ~deep:true (Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc) in
  let has d what = let n = String.length what in
    let rec find i = i + n <= String.length d && (String.sub d i n = what || find (i + 1)) in find 0 in
  let check name d l = let ok = List.for_all (has d) l in
    if not ok then print_string d; check ("generated items: " ^ name) ok in
  check "a flex container's ::before first, ::after last" (lay "<div class='c b a'><i></i></div>")
    [ "fill 0,0 20x20 #ff0000"; "fill 20,0 40x20 #00ff00"; "fill 60,0 30x20 #0000ff" ];
  check "with no other child (an icon's button)" (lay "<div class='c b' style='justify-content:center'></div>") [ "fill 90,0 20x20 #ff0000" ];
  check "an inline-flex's width with it" (lay "<span class=b style='display:inline-flex;background:#eeeeee'><i></i></span>") [ "fill 0,0 60x20 #eeeeee"; "fill 0,0 20x20 #ff0000" ];
  check "order" (lay ~css:".b::before{order:1}" "<div class='c b'><i></i></div>") [ "fill 0,0 40x20 #00ff00"; "fill 40,0 20x20 #ff0000" ];
  check "a grid container's" (lay "<div class='b a' style='display:grid;grid-template-columns:50px 50px 50px'><i></i></div>")
    [ "fill 0,0 20x20 #ff0000"; "fill 50,0 40x20 #00ff00"; "fill 100,0 30x20 #0000ff" ];
  check "a positioned one, over its container" (lay ~css:".b::before{position:absolute;left:5px;top:3px}" "<div class='c b' style='position:relative'><i></i></div>")
    [ "fill 0,0 40x20 #00ff00"; "fill 5,3 20x20 #ff0000" ];
  check "a positioned one in a grid" (lay ~css:".b::before{position:absolute;left:5px;top:3px}" "<div class=b style='display:grid;position:relative'><i></i></div>")
    [ "fill 0,0 40x20 #00ff00"; "fill 5,3 20x20 #ff0000" ];
  check "text in it" (lay ~css:".t::before{content:'>>'}" "<div class='c t'><i></i></div>") [ ">>"; "#00ff00" ];
  (* an inline one's own background behind its text (CSS 2.1 12.1) *)
  check "an inline ::after's background" (lay ~css:".d::after{content:' x';background:#ffff00}" "<p class=d>a</p>") [ "#ffff00" ];
  check "an inline ::before's padding, as a span's"
    (lay ~css:".e::before{content:'x';padding-left:30px}" "<p class=e>a</p>")
    (let d = lay ~css:".f{padding-left:30px}" "<p><span class=f>x</span>a</p>" in
     List.filter (fun l -> has l "text") (String.split_on_char '\n' d))

(* white-space: nowrap (CSS Text 3, 3 and 5: no soft wrap opportunity, so
   none by overflow-wrap either): each box one line, 20 high, as Chrome's *)
let nowrap () =
  let lay body =
    let doc = Html.parse ({|<style>body{margin:0;font-size:14px;line-height:20px}div{white-space:nowrap;background:#eeeeee}
      i{display:inline-block;width:30px;height:10px;white-space:normal;background:#0000ff}b{float:left}
      .e{overflow:hidden;text-overflow:ellipsis}.f{display:flex;width:60px}</style>|} ^ body) in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc in
  let texts (p : Layout.page) = List.filter (fun l -> String.length l > 5 && String.sub l 0 5 = "text ") (String.split_on_char '\n' (Layout.dump p)) in
  let one_line name body =
    let p = lay body in
    if p.Layout.height <> 20 then Printf.printf "nowrap test: %d high\n%s" p.Layout.height (Layout.dump p);
    check ("nowrap: " ^ name) (p.Layout.height = 20) in
  one_line "a word wider than its box, not cut" "<div style='width:20px'>aaaaaaaa bbbb</div>";
  one_line "white-space: pre, the same" "<div style='width:20px;white-space:pre'>aaaaaaaa bbbb</div>";
  one_line "a narrow box's ellipsis on its line (Gmail's subjects)" "<div class=e style='width:24px'><span>aaaaaaaa bbbb</span></div>";
  check "nowrap: the ellipsis after the letters that fit"
    (match texts (lay "<div class=e style='width:30px'>aaaaaaaa bbbb</div>") with
     | [ a; b ] -> String.ends_with ~suffix:" a" a && String.ends_with ~suffix:"\u{2026}" b
                   || String.ends_with ~suffix:"aa" a && String.ends_with ~suffix:"\u{2026}" b
     | l -> List.iter print_endline l; false);
  one_line "inline-blocks side by side, no space between" "<div style='width:50px'><i></i><i></i><i></i></div>";
  one_line "no width left beside a float (Gmail's snippets)" "<div class=e style='width:0'><b>-</b> aaaa bbbb</div>";
  one_line "a little width left beside a float" "<div class=e style='width:12px'><b>-</b> aaaa bbbb</div>";
  (* (a flex item's automatic minimum: all its inline-blocks' line) *)
  let p = lay "<div class=f><div><i></i><i></i><i></i></div><div style='background:#ff0000'>x</div></div>" in
  check "nowrap: the min-content width of inline-blocks side by side, their sum"
    (p.Layout.height = 20 && (let d = Layout.dump p in
                              let what = "fill 90,0" in
                              let rec find i = i + String.length what <= String.length d && (String.sub d i (String.length what) = what || find (i + 1)) in find 0));
  (* (allowed to wrap: beside a float too wide, still below it) *)
  let p = lay "<div style='width:40px;white-space:normal'><b><i></i></b>aaaa</div>" in
  check "nowrap: where wrapping is allowed, a word too wide beside a float goes below it" (p.Layout.height > 20)

(* a stacking context painted as a unit (CSS 2.1 Appendix E), mynos-3a9g.115 *)
let atomic_contexts () =
  let pos what d = let rec find i = if i + String.length what > String.length d then -1
                     else if String.sub d i (String.length what) = what then i else find (i + 1) in find 0 in
  let layout_of html =
    let doc = Html.parse html in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    Layout.dump ~deep:true (Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc) in
  let d = layout_of {|<div style="position:relative"><div style="background:#ffffff;width:200px;height:100px"><div style="position:relative;z-index:0;background:#ff0000;width:20px;height:20px"></div></div></div>|} in
  check "stacking: a context of z-index 0, its background over its unit's earlier one" (pos "#ffffff" d >= 0 && pos "#ff0000" d > pos "#ffffff" d);
  let d = layout_of {|<div style="position:relative;z-index:0"><div style="position:relative;z-index:9;background:#ff0000;width:50px;height:50px"></div></div><div style="position:relative;margin-top:-50px"><div style="background:#0000ff;width:50px;height:50px"></div></div>|} in
  check "stacking: a context's z-index 9 kept in it, under a later sibling" (pos "#ff0000" d >= 0 && pos "#0000ff" d > pos "#ff0000" d);
  (* (two contexts of one z-index: each whole, in tree order) *)
  let d = layout_of {|<div style="position:relative;z-index:1"><div style="position:relative;z-index:5;background:#ff0000;width:50px;height:50px"></div></div><div style="position:relative;z-index:1;margin-top:-50px;background:#0000ff;width:50px;height:50px"></div>|} in
  check "stacking: of two contexts of z-index 1, the later over all of the earlier" (pos "#ff0000" d >= 0 && pos "#0000ff" d > pos "#ff0000" d)

(* CSS Scroll Snap: where a scroll ends (Snap) *)
let snapping () =
  let open Snap in
  let port = { size = 500; p0 = 0; p1 = 0; furthest = 4500; v0 = 0; v1 = 300 } in
  let area ?(stop = false) ?(align = Start) ?(c = (0, 300)) id a0 a1 = { id; a0; a1; c0 = fst c; c1 = snd c; align; stop } in
  let ends ?(s = Mandatory) ?(port = port) areas ~from i = fst (settle s port areas ~from i) in
  let pages = List.init 10 (fun i -> area i (i * 500) ((i + 1) * 500)) in
  check "snap: a scroll to a place ends at the nearest"
    (ends pages ~from:0 (To 230) = 0 && ends pages ~from:0 (To 270) = 500 && ends pages ~from:0 (To 99999) = 4500);
  check "snap: one that way goes to the next, however little"
    (ends pages ~from:500 (Toward 548) = 1000 && ends pages ~from:500 (Toward 452) = 0
     && ends pages ~from:0 (Toward (-48)) = 0 && ends pages ~from:4500 (Toward 4548) = 4500);
  check "snap: far that way, the nearest to it; scroll-snap-stop: always, the first"
    (ends pages ~from:0 (Toward 1480) = 1500 && ends (List.map (fun a -> { a with stop = true }) pages) ~from:0 (Toward 1480) = 500);
  (* (a YouTube Short in a low window: 576 in 486, 592 apart) *)
  let shorts = List.init 5 (fun i -> area ~stop:true i (i * 592) (i * 592 + 576)) in
  let low = { port with size = 486; furthest = 5 * 592 - 486 } in
  check "snap: an area larger than the view is read through, then the next"
    (ends ~port:low shorts ~from:0 (Toward 48) = 48 && ends ~port:low shorts ~from:48 (Toward 96) = 592
     && ends ~port:low shorts ~from:592 (Toward 544) = 0);
  let padded = { port with p0 = 50; p1 = 30 } in
  check "snap: end, center, scroll-padding"
    (ends ~port:padded [ area 1 1000 1100 ] ~from:0 (To 900) = 950
     && ends ~port:padded [ area ~align:End 1 1000 1100 ] ~from:0 (To 900) = 630
     && ends ~port:padded [ area ~align:Center 1 1000 1100 ] ~from:0 (To 900) = 790);
  check "snap: proximity: only near"
    (ends ~s:Proximity [ area 1 1000 1100 ] ~from:0 (To 900) = 1000 && ends ~s:Proximity [ area 1 1000 1100 ] ~from:0 (To 500) = 500);
  check "snap: one out of view across the axis is not snapped to"
    (ends [ area 1 0 100; area ~c:(400, 500) 2 700 800; area 3 1500 1600 ] ~from:0 (To 800) <> 700);
  check "snap: a new layout follows what it was snapped to"
    (fst (resettle Mandatory port (List.map (fun a -> { a with a0 = a.a0 + 80; a1 = a.a1 + 80 }) pages) ~at:1000 ~snapped:(Some 2)) = 1080
     && fst (resettle Proximity port pages ~at:1200 ~snapped:None) = 1200
     && fst (resettle Mandatory port pages ~at:1200 ~snapped:None) = 1000)

(* inline SVG: its painting from the cascade *)
let svg () =
  let html = {|<style>.hdr svg { fill: #5a5a5a } .red { color: #ff0000 } .x path { fill: #00ff00 }</style>
<svg style="display:none"><symbol id="s" viewBox="0 0 10 10"><path d="M0 0h10v10z"/></symbol>
<symbol id="r" viewBox="0 0 10 10"><circle r="4" stroke="currentColor" fill="none"/></symbol></svg>
<p class="hdr"><svg id="a"><use href="#s"/></svg></p>
<p class="red"><svg id="b"><use href="#r"/></svg></p>
<svg id="c"><rect width="5" height="5"/></svg>
<svg id="d" class="x"><path fill="#0000ff" d="M0 0h1v1z"/></svg>|} in
  let doc = Html.parse html in
  let sheets = List.concat_map (function
      | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ] | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
  let styles = Style.compute ~width:800 ~height:600 sheets doc in
  let text id = Svg.document styles ~w:10 ~h:10 (Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc)) in
  let has s sub = let n = String.length s and m = String.length sub in
    let rec go i = i + m <= n && (String.sub s i m = sub || go (i + 1)) in go 0 in
  check "svg: a CSS rule's fill, through a symbol" (has (text "a") {|fill="#5a5a5a"|} && has (text "a") {|viewBox="0 0 10 10"|});
  check "svg: currentColor through <use>: the use's colour" (has (text "b") {|stroke="#ff0000"|});
  check "svg: black by default" (has (text "c") {|fill="#000000"|});
  check "svg: CSS over a presentation attribute" (has (text "d") {|<path fill="#00ff00"|} && not (has (text "d") "0000ff"));
  (* the canvas: the root's background, else the body's; none for a
     document that sets neither (a frame's is transparent then) *)
  let canvas html =
    let doc = Html.parse html in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    (Layout.layout ~width:400 ~height:100 (Style.compute ~width:400 ~height:100 sheets doc) doc).canvas in
  check "canvas: the body's, the root's first, none"
    (canvas "<style>body{background:#eef4fb}</style><p>x" = Some 0xeef4fb
     && canvas "<style>html{background:red}body{background:#eef4fb}</style><p>x" = Some 0xff0000
     && canvas "<p>x" = None)

(* clearance and generated boxes: elements' boxes, y and height *)
let generated () =
  let laid html =
    let doc = Html.parse html in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked _ | Style.Linked_text _ -> []) (Style.sources doc) in
    (doc, Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc) in
  let by_id doc id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
  let box html id =
    let doc, page = laid html in
    Option.map (fun (r : Layout.rect) -> (r.ry, r.rh)) (Layout.element_box (Layout.index page) (by_id doc id)) in
  let base = "<style>body{margin:0;font:16px/20px serif}.f{float:left;width:100px;height:100px}</style>" in
  check "clear: an empty box with clearance, its parent around it"
    (box (base ^ "<div id=p><div class=f></div><div style='clear:both'></div></div>") "p" = Some (0, 100));
  check "clear: a clearfix (an empty ::after, block, clearing)"
    (box (base ^ "<style>#p::after{content:'';display:block;clear:both}</style><div id=p><div class=f></div></div>") "p"
     = Some (0, 100));
  check "clear: no clearance, an empty box's margins collapse through"
    (box (base ^ "<div id=p><div style='clear:both;margin:10px 0'></div><div id=c>x</div></div>") "c" = Some (10, 20)
     && box (base ^ "<div id=p style='border-top:1px solid'><div style='clear:both;margin:10px 0'></div><div id=c>x</div></div>") "c" = Some (11, 20));
  check "::before: a block, its element's first box"
    (box (base ^ "<style>#p::before{content:'a';display:block}</style><div id=p><div id=c>b</div></div>") "c" = Some (20, 20));
  check "::after: absolutely positioned, out of the flow"
    (box (base ^ "<style>#p::after{content:'x';position:absolute}</style><div id=p></div>") "p" = Some (0, 0));
  check "::before: floating, beside the line"
    (box (base ^ "<style>#p::before{content:'';float:left;width:50px;height:10px}</style><div id=p>x</div>") "p" = Some (0, 20));
  check "a line: an absolutely positioned box and a float in it, one line"
    (box (base ^ "<p id=p style='margin:0'>aaa <span style='position:absolute'>X</span> bbb <span style='float:right'>F</span> ccc</p>") "p"
     = Some (0, 20));
  check "content: its alternative text (after /) not shown"
    (let doc, page = laid (base ^ "<style>#p::after{content:'a' / ' (alt)'}</style><div id=p></div>") in
     ignore doc; not (String.exists (fun c -> c = '(') (Layout.dump page)));
  (* an absolutely positioned box between its insets: fit-content and
     auto margins center it (CSS Sizing 3, CSS 2 10.3.7, 10.6.4: a dialog's,
     a popover's UA style) *)
  let centered = base ^ "<div id=p style='position:absolute;inset:0;width:fit-content;height:fit-content;margin:auto'>x</div>" in
  check "absolute: fit-content and auto margins, centered"
    (match box centered "p" with Some (y, h) -> h = 20 && y = 290 | None -> false);
  check "absolute: max-height 100% of its containing block, at the top though taller"
    (match box (base ^ "<div id=p style='position:fixed;inset:0;margin:auto;height:20000px;max-height:100%'>x</div>") "p" with
     | Some (y, h) -> y = 0 && h = 600 | None -> false);
  check "absolute: auto margins, the top one not negative"
    (match box (base ^ "<div id=p style='position:fixed;inset:0;margin:auto;height:2000px'>x</div>") "p" with
     | Some (y, _) -> y = 0 | None -> false);
  check "absolute: auto width between insets, stretched"
    (let doc, page = laid (base ^ "<div id=p style='position:absolute;left:10px;right:10px;top:0;height:10px'>x</div>") in
     match Layout.element_box (Layout.index page) (by_id doc "p") with Some r -> r.rx = 10 && r.rw = 780 | None -> false);
  let doc, page = laid (base ^ "<style>#p::before{content:'';display:block;height:40px}</style><div id=p>x</div>") in
  check "::before: a hit on its box is on its element"
    (match Layout.element_at (Layout.index page) page ~x:5 ~y:5 with Some n -> n == by_id doc "p" | None -> false);
  (* a flex item's z-index applies though it is not positioned (CSS
     Flexbox 4.3): above a later positioned box with a lower one (Amazon's
     navbar over its cover); not a flex item: z-index ignored *)
  let over flex =
    let doc, page = laid (base ^ "<div style='display:" ^ flex ^ "'><div id=i style='z-index:5;width:100px;height:50px'>x</div></div>"
                          ^ "<div id=c style='position:absolute;top:0;left:0;width:800px;height:600px;z-index:4'></div>") in
    match Layout.element_at (Layout.index page) page ~x:10 ~y:10 with
    | Some n -> Some (Dom.attr n "id") | None -> None in
  check "z-index: a flex item's, not positioned, stacks it"
    (over "flex" = Some (Some "i") && over "grid" = Some (Some "i") && over "block" = Some (Some "c"));
  (* a fixed box: its containing block the viewport (CSS 2 10.1), not the
     page; scrolled, it stays where it is in the viewport (9.6.1), and it
     does not lengthen the page *)
  let doc, page = laid (base ^ "<div style='height:3000px'>long</div>"
                        ^ "<div id=f style='position:fixed;left:0;right:0;bottom:0;height:50px'>cookies</div>") in
  let f = by_id doc "f" in
  let at p = match Layout.element_box (Layout.index p) f with Some r -> Some r.ry | None -> None in
  let scrolled = Layout.scrolled page ~sx:0 ~sy:1000 in
  let on p y = match Layout.element_at (Layout.index p) p ~x:10 ~y with Some n -> n == f | None -> false in
  check "fixed: at the viewport's bottom, the page not longer"
    (at page = Some 550 && page.Layout.height = 3000);
  check "fixed: scrolled, where the viewport is"
    (at scrolled = Some 1550 && on scrolled 1560 && not (on scrolled 560)
     && Layout.scrolled scrolled ~sx:0 ~sy:0 |> at = Some 550);
  (* a form control's native frame: unless the page styles its border
     (border: none, Google's outlined fields; a border of its own drawn) *)
  let fills html color = let _, page = laid (base ^ html) in
    Array.fold_left (fun n it -> match it with Layout.Fill f when Argb.equal f.color (Argb.of_rgb color) -> n + 1 | _ -> n) 0 page.Layout.items in
  check "form controls: the native frame, unless the page styles the border"
    (fills "<input>" 0x767676 >= 4 && fills "<input style='border:none'>" 0x767676 = 0
     && fills "<input style='border:2px solid red'>" 0xFF0000 >= 4 && fills "<input style='border:2px solid red'>" 0x767676 = 0
     && fills "<input style='display:block;border:0'>" 0x767676 = 0 && fills "<input style='display:block'>" 0x767676 >= 4);
  (* positioned boxes with z-index auto, at the same level: painted in
     tree order (CSS 2.1 Appendix E), though an absolutely positioned one
     is laid out at its containing block's end: an earlier overlay under a
     later card (Google's sign-in: its heading was hidden) *)
  let under display =
    let doc, page = laid (base ^ "<div style='position:relative;display:" ^ display ^ "'>"
                          ^ "<div id=o style='position:absolute;inset:0;background:#fff'></div>"
                          ^ "<div id=c style='position:relative'><h1 id=h>Sign in</h1></div></div>") in
    let first p = let r = ref (-1) in Array.iteri (fun i it -> if !r < 0 && p it then r := i) page.Layout.items; !r in
    let overlay = first (function Layout.Fill f -> Argb.equal f.color (Argb.of_rgb 0xFFFFFF) && f.w > 50 | _ -> false)
    and text = first (function Layout.Text t -> t.s = "Sign" | _ -> false) in
    overlay >= 0 && text > overlay
    && (match Layout.element_at (Layout.index page) page ~x:10 ~y:40 with Some n -> n == by_id doc "h" | None -> false) in
  check "positioned, z-index auto: an earlier absolute box painted under a later relative one"
    (under "block" && under "flex" && under "grid");
  (* an ancestor's clip does not move with a relatively positioned or
     translated box (Leaflet's map pane in its container, a carousel) *)
  let visible html =
    let _, page = laid (base ^ "<div style='overflow:hidden;width:100px;height:50px'>" ^ html ^ "</div>") in
    Array.fold_left (fun (a, b) it -> match it with
        | Layout.Fill f when Argb.equal f.color (Argb.of_rgb 0xFF0000) -> (min a f.x, max b (f.x + f.w))
        | Layout.Group { m; items; _ } ->
          Array.fold_left (fun (a, b) it -> match it with
              | Layout.Fill f when Argb.equal f.color (Argb.of_rgb 0xFF0000) -> (min a (f.x + int_of_float m.(4)), max b (f.x + f.w + int_of_float m.(4)))
              | _ -> (a, b)) (a, b) items
        | _ -> (a, b)) (max_int, min_int) page.Layout.items in
  let red = "<div style='width:300px;height:20px;background:#f00'></div>" in
  check "clip: an ancestor's not moved with a relatively positioned box"
    (visible ("<div style='position:relative;left:-50px'>" ^ red ^ "</div>") = (0, 100));
  check "clip: an ancestor's applied after a translation"
    (let page_of html = snd (laid (base ^ "<div style='overflow:hidden;width:100px;height:50px'>" ^ html ^ "</div>")) in
     let p = page_of ("<div style='transform:translate(-50px,0)'>" ^ red ^ "</div>") in
     Array.exists (function Layout.Group { clip = Some (0, 0, 100, 50); _ } -> true | _ -> false) p.Layout.items);
  (* an inline-block with max-width: 100% in a flex item (GitHub's file
     names): its content's width counts in the item's (a cyclic percentage
     as none, CSS Sizing 3 5.2.1), not 0 *)
  let doc, page = laid (base ^ "<div style='display:flex;width:300px'><span style='width:16px;flex:none'>i</span>"
                        ^ "<div id=o style='overflow:hidden'><div><div style='display:inline-block;max-width:100%;"
                        ^ "overflow:hidden;white-space:nowrap'><a id=a>README.md</a></div></div></div></div>") in
  check "flex: an item's inline-block with max-width: 100% sized by its content"
    (match Layout.element_box (Layout.index page) (by_id doc "o") with Some r -> r.rw > 40 | None -> false);
  (* a z-index in a z-index auto positioned box: its level in the nearest
     stacking context (BBC's consent: an overlay, z 2147483646, first; then
     a relative box, z auto, holding the dialog, z 2147483646: the dialog
     on top, its buttons hit) *)
  let doc, page = laid (base ^ "<div id=o style='position:absolute;inset:0;z-index:10;background:#000;height:300px'></div>"
                        ^ "<div style='position:relative'><div style='position:absolute;z-index:10;top:0;left:0'>"
                        ^ "<p id=b>I agree</p></div></div>") in
  check "z-index: a box's in a z-index auto positioned one, in the nearest stacking context"
    (match Layout.element_at (Layout.index page) page ~x:10 ~y:24 with Some n -> n == by_id doc "b" | None -> false);
  (* sticky (CSS Positioned Layout 3 §3.4): in flow, then held inside the
     viewport less its insets, as far as its containing block goes *)
  let doc, page = laid (base ^ "<div style='height:60px'>top</div><div id=h style='position:sticky;top:0;height:40px'>header</div>"
                        ^ "<div style='height:3000px'>long</div>"
                        ^ "<div style='height:200px'><div id=k style='position:sticky;top:10px;height:40px'>in a box</div></div>"
                        ^ "<div style='height:3000px'>long</div><div id=b style='position:sticky;bottom:0;height:50px'>cookies</div>") in
  let y_of id p = match Layout.element_box (Layout.index p) (by_id doc id) with Some r -> r.ry | None -> -1 in
  let s0 = Layout.scrolled page ~sx:0 ~sy:0 and s500 = Layout.scrolled page ~sx:0 ~sy:500 in
  check "sticky: in flow until scrolled past, then at the top"
    (y_of "h" s0 = 60 && y_of "h" s500 = 500 && page.Layout.height = 6350);
  check "sticky: held within its containing block"
    (y_of "k" (Layout.scrolled page ~sx:0 ~sy:3100) = 3110 && y_of "k" (Layout.scrolled page ~sx:0 ~sy:3300) = 3260
     && y_of "k" s0 = 3100);
  check "sticky: bottom 0, at the viewport's bottom till the page reaches it"
    (y_of "b" s0 = 550 && y_of "b" s500 = 1050 && y_of "b" (Layout.scrolled page ~sx:0 ~sy:5750) = 6300
     && (match Layout.element_at (Layout.index s0) s0 ~x:10 ~y:560 with Some n -> n == by_id doc "b" | None -> false));
  (* (one with nothing to paint: an observer's sentinel; one in another) *)
  let doc, page = laid (base ^ "<div style='height:60px'></div><div id=e style='position:sticky;top:0;height:40px'></div>"
                        ^ "<div id=z style='position:sticky;top:5px;height:0'></div>"
                        ^ "<div id=o style='position:sticky;top:20px;height:100px'><div id=i style='position:sticky;top:30px;height:10px'></div></div>"
                        ^ "<div style='height:3000px'></div>") in
  let y_of id p = match Layout.element_box (Layout.index p) (by_id doc id) with Some r -> r.ry | None -> -1 in
  let s0 = Layout.scrolled page ~sx:0 ~sy:0 and s500 = Layout.scrolled page ~sx:0 ~sy:500 in
  check "sticky: an empty box sticks" (y_of "e" s0 = 60 && y_of "e" s500 = 500);
  check "sticky: one of no height sticks" (y_of "z" s0 = 100 && y_of "z" s500 = 505);
  check "sticky: empty, one in another" (y_of "o" s500 = 520 && y_of "i" s500 = 530)

(* a page closed (what Ariadne does then: Nodes.forget, Dom_api.disown):
   nothing keeps its document, of all the modules' tables (mynos-mjac: 50 MB
   a page kept). Made in a function of its own, so that no stack slot does *)
let forgotten () =
  let kept = Weak.create 1 in
  let open_and_close () =
    let doc = Html.parse {|<style>@keyframes k{from{margin-left:0}to{margin-left:100px}}.a{animation:k 9s infinite}
      .t{transition:color 9s;color:red}.t.on{color:blue}</style><body><div id=a class=a>a</div><div id=t class=t>t</div>
      <input id=i autofocus><video id=v></video><div id=h></div><form id=f><input></form>|} in
    let t = Dom_api.create ~clock:Sys.time doc in
    let el id = Option.get (Dom.find (fun n -> Dom.attr n "id" = Some id) doc) in
    let call op args = ignore (Dom_api.call t op args) in
    let h id = Dom_api.handle t (el id) in
    let sheets = List.filter_map (function Style.Inline_sheet (x, media) -> Some (Style.parse_sheet ?media x) | _ -> None) (Style.sources doc) in
    let at c = Style.clock := (fun () -> c); Style.compute ~width:800 ~height:600 sheets doc in
    ignore (at 1.);
    call "setAttr" [ h "t"; "class"; "t on" ];
    ignore (at 2.);
    call "popoverOpen" [ h "h"; "1" ];
    Nodes.set_hovered doc (Some (el "a"));
    Nodes.set_attribute (el "h") "inert" "";
    (* an observer, on an element then taken out of the page *)
    let gone = el "f" in
    Nodes.note_reg 1 gone; Hashtbl.replace Nodes.watched gone.Dom.id gone;
    Nodes.remove gone;
    call "byId" [ Dom_api.handle t doc; "a" ];
    ignore (Layout.layout ~width:800 ~height:600 (at 3.) doc);
    check "a page open: its animations are known" (Style.running_animations doc <> []);
    Weak.set kept 0 (Some doc);
    Nodes.forget doc;
    Dom_api.disown t in
  (Sys.opaque_identity open_and_close) ();
  Gc.full_major (); Gc.full_major ();
  check "a page closed: its document is not kept" (not (Weak.check kept 0))

(* rule 3: a tree far deeper than any stack would allow a recursion *)
let deep () =
  let depth = 5000 in
  let html = String.concat "" (List.init depth (fun _ -> "<div>")) ^ "deep" in
  let doc = Html.parse html in
  check (Printf.sprintf "dom: %d nested elements, walked in a loop" depth)
    (Dom.count doc = depth + 5 && Dom.text_content doc = "deep")   (* the document, html, head, body, the text *);
  check "text: the deep tree's text" ((Text.of_dom doc).blocks = Text.[ { kind = Paragraph; text = "deep" } ])

let dom () =
  let p = Dom.element "p" and a = Dom.text "a" and b = Dom.text "b" and c = Dom.text "c" in
  Dom.append p a; Dom.append p c; Dom.insert_before p b (Some c);
  check "dom: insert before" (Dom.text_content p = "abc");
  Dom.remove b;
  check "dom: remove" (Dom.text_content p = "ac" && b.Dom.parent = None);
  Dom.append p a;
  check "dom: append moves a node" (Dom.text_content p = "ca" && List.length (Dom.children p) = 2)

(* WebVTT: a file's blocks, timings and settings; a cue's text *)
let webvtt () =
  let f s = match Webvtt.file s with Some f -> f | None -> failwith "not WebVTT" in
  check "webvtt: not WebVTT" (Webvtt.file "WEBVT\n" = None && Webvtt.file "WEBVTTX\n" = None);
  let a = f "WEBVTT header\r\n\r\n1\n00:00:01.000 --> 00:00:02.500 align:start line:10% size:50%\nhello\nworld\n\n00:01:00.000-->01:00:00.001\nx\n" in
  check "webvtt: cues, their ids, times, text" (match a.cues with
    | [ c1; c2 ] -> c1.id = "1" && c1.start = 1. && c1.stop = 2.5 && c1.text = "hello\nworld"
                    && c1.align = "start" && c1.line = Some 10. && not c1.snap && c1.size = 50.
                    && c2.start = 60. && c2.stop = 3600.001 && c2.text = "x"
    | _ -> false);
  check "webvtt: bad timestamps drop the cue" ((f "WEBVTT\n\n00:00.000 --> 00:60.000\nx\n\n0:00.000 --> 00:01.000\ny\n").cues = []);
  let r = f "WEBVTT\n\nREGION\nid:r1 width:40% lines:2 regionanchor:0%,100% scroll:up\n\n00:00.000 --> 00:01.000 region:r1\nz\n" in
  check "webvtt: a region, a cue in it" (match r.regions, r.cues with
    | [ g ], [ c ] -> g.rid = "r1" && g.width = 40. && g.lines = 2 && g.scroll_up && c.region = 0
    | _ -> false);
  check "webvtt: a style sheet" ((f "WEBVTT\n\nSTYLE\n::cue { color: red }\n\n00:00.000 --> 00:01.000\nz\n").styles = [ "::cue { color: red }" ]);
  let t = Webvtt.cue_text_flat "<v Bob>Hi <c.a.b>&amp;</c> <00:00:01.500><ruby>x<rt>y</ruby>" in
  check "webvtt: a cue's text" (t = [ "E"; "v"; ""; "Bob"; ""; "T"; "Hi "; "E"; "c"; "a b"; ""; ""; "T"; "&"; "/"; "T"; " ";
                                      "P"; "00:00:01.500"; "E"; "ruby"; ""; ""; ""; "T"; "x"; "E"; "rt"; ""; ""; ""; "T"; "y"; "/"; "/"; "/" ])

(* find in page (Find): the laid-out text's matches, across elements,
   capitals and white space as one; blocks apart *)
let finds () =
  let page html =
    let doc = Html.parse html in
    Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 [] doc) doc in
  let p = page "<body><p>one two<b>three</b> Four</p><p>Citt\xc3\xa0  \xc3\x88 ok</p><div>ab</div><div>cd</div>" in
  let n q = Array.length (Find.matches p q) in
  check "find: across elements (two<b>three</b>), in two pieces" (match Find.matches p "twothree" with [| [ (a, _, _); (b, _, _) ] |] -> a <> b | _ -> false);
  check "find: capitals as small letters" (n "FOUR" = 1 && n "four" = 1);
  check "find: Latin-1's capitals too (\xc3\x80..\xc3\x9e)" (n "CITT\xc3\x80" = 1 && n "\xc3\xa8 OK" = 1);
  check "find: white space runs one space" (n "one   two" = 1 && n "citt\xc3\xa0 \xc3\xa8" = 1);
  check "find: nothing, or no match" (n "" = 0 && n " " = 0 && n "five" = 0);
  check "find: two blocks apart (a space between)" (n "bc" = 0 && n "b c" = 1);
  check "find: every match, not overlapping" (Array.length (Find.matches (page "<p>aaaa a</p>") "aa") = 2);
  check "find: a match's box within its word's" (match Find.matches p "two" with
      | [| [ part ] |] ->
        (match Find.rect p part, Find.matches p "one" with
         | Some (x, _, w, h), [| [ o ] |] ->
           (match Find.rect p o with Some (ox, _, ow, _) -> x > ox + ow && w > 0 && h > 0 | None -> false)
         | _ -> false)
      | _ -> false)

(* history and bookmarks (Places): visits counted, titles learnt later,
   the files read back, the address bar's suggestions in their order *)
let places () =
  let now = 1_000_000_000. in
  ignore (Places.visit ~now "https://www.repubblica.it/" "la Repubblica");
  ignore (Places.visit ~now:(now +. 10.) "https://www.repubblica.it/#top" "");
  ignore (Places.visit ~count:false ~now "https://news.ycombinator.com/" "Hacker News");
  ignore (Places.visit ~now:(now -. 86400. *. 60.) "https://example.org/repubblica-old" "An old page");
  check "places: about: and data: pages not kept" (Places.visit ~now "about:start" "" = None && Places.visit ~now "data:text/html,x" "" = None);
  let v = Hashtbl.find Places.visits "https://www.repubblica.it/" in
  check "places: a page's visits counted, its fragment not another page" (v.visits = 2 && v.title = "la Repubblica");
  check "places: a title learnt later (no visit counted)" ((Hashtbl.find Places.visits "https://news.ycombinator.com/").visits = 0);
  (match Places.suggest ~now:(now +. 20.) "repub" with
   | (u, _, _) :: _ -> check "places: the host typed first" (u = "https://www.repubblica.it/")
   | [] -> check "places: the host typed first" false);
  check "places: every word matched, in the address or the title" (List.length (Places.suggest ~now "old page") = 1 && Places.suggest ~now "nothing-like-it" = []);
  Places.bookmark ~now "https://example.org/repubblica-old#x" "Old, bookmarked";
  (match Places.suggest ~now:(now +. 20.) "a" with
   | _ -> ());
  (match List.filter (fun (u, _, _) -> u <> "https://www.repubblica.it/") (Places.suggest ~now:(now +. 20.) "repubblica") with
   | (u, _, star) :: _ -> check "places: a bookmark before pages visited about as often" (u = "https://example.org/repubblica-old" && star)
   | [] -> check "places: a bookmark before pages visited about as often" false);
  let h = Places.history_text () and b = Places.bookmarks_text () in
  Hashtbl.reset Places.visits; Places.bookmarks := [];
  Places.load_history h; Places.load_bookmarks b;
  check "places: the history read back (a rewrite)" ((Hashtbl.find Places.visits "https://www.repubblica.it/").visits = 2 && Hashtbl.length Places.visits = 3);
  check "places: the bookmarks read back" (Places.bookmarked "https://example.org/repubblica-old" && not (Places.bookmarked "https://news.ycombinator.com/"));
  Places.load_history "V\t5\thttps://a.example/\tA\nV\t9\thttps://a.example/\t\nT\t9\thttps://a.example/\tA, later\n";
  let a = Hashtbl.find Places.visits "https://a.example/" in
  check "places: the history's lines (visits, a title after)" (a.visits = 2 && a.last = 9. && a.title = "A, later");
  Places.unbookmark "https://example.org/repubblica-old";
  check "places: a bookmark taken away" (not (Places.bookmarked "https://example.org/repubblica-old"))

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "--print-layout"; name ] ->
    (match List.assoc_opt name Pages.pages with
     | Some html -> print_string (layout_of html)
     | None -> prerr_endline ("no test page " ^ name); exit 2)
  (* a page from a file, its linked sheets read from beside it (a
     developer's look at the layout: WPT's tests on the host) *)
  | [ "--layout-file"; path ] ->
    let read f = In_channel.with_open_bin f In_channel.input_all in
    let html = read path in
    let doc = Html.parse html in
    let root = try Sys.getenv "WPT_ROOT" with Not_found -> Filename.dirname path in
    let sheets = List.concat_map (function
        | Style.Inline_sheet (t, media) -> [ Style.parse_sheet ?media t ]
        | Style.Linked (h, media) ->
          let f = if String.length h > 0 && h.[0] = '/' then Filename.concat root h else Filename.concat (Filename.dirname path) h in
          (try [ Style.parse_sheet ?media (read f) ] with Sys_error _ -> [])
        | Style.Linked_text _ -> []) (Style.sources doc) in
    print_string (Layout.dump (Layout.layout ~width:800 ~height:600 (Style.compute ~width:800 ~height:600 sheets doc) doc));
    List.iter (fun u -> Printf.printf "web font wanted: %s\n" u) (Fonts.take_wanted ())
  | [ "--print"; name ] ->
    (match List.assoc_opt name Pages.pages with
     | Some html -> print_string (dump_of html)
     | None -> prerr_endline ("no test page " ^ name); exit 2)
  | _ ->
    dom ();
    webvtt ();
    urls ();
    encodings ();
    fonts ();
    sources ();
    forms ();
    dom_api ();
    xml ();
    cookies ();
    stacking ();
    clicks ();
  table_widths ();
  compose_bits ();
    atomic_contexts ();
    snapping ();
    nowrap ();
    generated_items ();
    inline_boxes ();
    shorthands ();
    table_backgrounds ();
    translucent_borders ();
    svg ();
    generated ();
    deep ();
    forgotten ();
    pages ();
    layouts ();
    finds ();
    places ();
    if !failures = 0 then print_endline "ariadne: all checks passed"
    else (Printf.printf "ariadne: FAIL (%d)\n%!" !failures; exit 1)
