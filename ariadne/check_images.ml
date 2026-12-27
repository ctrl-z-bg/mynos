(* ariadne --check-images: imaged (services/image) checked from MyNOS, for
   tools/run-tests.sh. Its description against module Images', then three
   small pictures decoded and sampled: a PNG with transparency, a JPEG, an
   SVG drawn at twice its size. The pictures were made with PIL. Then
   pictures encoded, as PNG and JPEG, and made smaller. *)

(* 4 x 2, RGBA: red, green, blue, transparent; white at alpha 128,
   (10, 20, 30), (200, 100, 50), (1, 2, 3) *)
let png = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x04\x00\x00\x00\x02\x08\x06\x00\x00\x00\x7f\xa8\x7d\x63\x00\x00\x00\x28\x49\x44\x41\x54\x78\xda\x05\xc1\x31\x01\x80\x20\x00\x00\xc1\x13\x37\x76\x56\x4a\x58\xc9\x22\xb6\xa3\xd5\x7b\x27\x92\x28\x18\xea\x9b\x6b\x3b\xef\xe3\x1a\x77\x3f\xd2\xda\x0b\x1d\x1e\xa1\x7f\xbe\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82"
(* 16 x 16, one colour: (200, 40, 40), quality 95 *)
let jpeg = "\xff\xd8\xff\xe0\x00\x10\x4a\x46\x49\x46\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xdb\x00\x43\x00\x02\x01\x01\x01\x01\x01\x02\x01\x01\x01\x02\x02\x02\x02\x02\x04\x03\x02\x02\x02\x02\x05\x04\x04\x03\x04\x06\x05\x06\x06\x06\x05\x06\x06\x06\x07\x09\x08\x06\x07\x09\x07\x06\x06\x08\x0b\x08\x09\x0a\x0a\x0a\x0a\x0a\x06\x08\x0b\x0c\x0b\x0a\x0c\x09\x0a\x0a\x0a\xff\xdb\x00\x43\x01\x02\x02\x02\x02\x02\x02\x05\x03\x03\x05\x0a\x07\x06\x07\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\x0a\xff\xc0\x00\x11\x08\x00\x10\x00\x10\x03\x01\x22\x00\x02\x11\x01\x03\x11\x01\xff\xc4\x00\x1f\x00\x00\x01\x05\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\xff\xc4\x00\xb5\x10\x00\x02\x01\x03\x03\x02\x04\x03\x05\x05\x04\x04\x00\x00\x01\x7d\x01\x02\x03\x00\x04\x11\x05\x12\x21\x31\x41\x06\x13\x51\x61\x07\x22\x71\x14\x32\x81\x91\xa1\x08\x23\x42\xb1\xc1\x15\x52\xd1\xf0\x24\x33\x62\x72\x82\x09\x0a\x16\x17\x18\x19\x1a\x25\x26\x27\x28\x29\x2a\x34\x35\x36\x37\x38\x39\x3a\x43\x44\x45\x46\x47\x48\x49\x4a\x53\x54\x55\x56\x57\x58\x59\x5a\x63\x64\x65\x66\x67\x68\x69\x6a\x73\x74\x75\x76\x77\x78\x79\x7a\x83\x84\x85\x86\x87\x88\x89\x8a\x92\x93\x94\x95\x96\x97\x98\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4\xb5\xb6\xb7\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5\xd6\xd7\xd8\xd9\xda\xe1\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf1\xf2\xf3\xf4\xf5\xf6\xf7\xf8\xf9\xfa\xff\xc4\x00\x1f\x01\x00\x03\x01\x01\x01\x01\x01\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\xff\xc4\x00\xb5\x11\x00\x02\x01\x02\x04\x04\x03\x04\x07\x05\x04\x04\x00\x01\x02\x77\x00\x01\x02\x03\x11\x04\x05\x21\x31\x06\x12\x41\x51\x07\x61\x71\x13\x22\x32\x81\x08\x14\x42\x91\xa1\xb1\xc1\x09\x23\x33\x52\xf0\x15\x62\x72\xd1\x0a\x16\x24\x34\xe1\x25\xf1\x17\x18\x19\x1a\x26\x27\x28\x29\x2a\x35\x36\x37\x38\x39\x3a\x43\x44\x45\x46\x47\x48\x49\x4a\x53\x54\x55\x56\x57\x58\x59\x5a\x63\x64\x65\x66\x67\x68\x69\x6a\x73\x74\x75\x76\x77\x78\x79\x7a\x82\x83\x84\x85\x86\x87\x88\x89\x8a\x92\x93\x94\x95\x96\x97\x98\x99\x9a\xa2\xa3\xa4\xa5\xa6\xa7\xa8\xa9\xaa\xb2\xb3\xb4\xb5\xb6\xb7\xb8\xb9\xba\xc2\xc3\xc4\xc5\xc6\xc7\xc8\xc9\xca\xd2\xd3\xd4\xd5\xd6\xd7\xd8\xd9\xda\xe2\xe3\xe4\xe5\xe6\xe7\xe8\xe9\xea\xf2\xf3\xf4\xf5\xf6\xf7\xf8\xf9\xfa\xff\xda\x00\x0c\x03\x01\x00\x02\x11\x03\x11\x00\x3f\x00\xf9\x7e\x8a\x28\xaf\xc4\xcf\xf5\x00\xff\xd9"

let svg = {|<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect x="0" y="0" width="5" height="10" fill="#00ff00"/></svg>|}

let run () =
  let ok = ref true in
  let check name cond =
    Printf.printf "ariadne: imaged: %-40s %s\n%!" name (if cond then "ok" else "FAIL");
    if not cond then ok := false in
  let images = Images.connect () in
  let shape (rs : Ipc.request_doc list) =
    List.map (fun (r : Ipc.request_doc) -> (r.case, r.name, r.args, r.reply, r.safe)) rs in
  let d = Ipc.describe "image" in
  check "described as images.ml says"
    (d.Ipc.protocol = Images.Protocol.id && shape d.requests = shape Images.Protocol.requests);
  (* a pixel: red, green, blue, alpha *)
  let px (p : Images.picture) x y =
    let o = (y * p.image.Gfx.image_width + x) * 4 and b = p.image.bgra in
    let c k = Char.code b.[o + k] in
    (c 2, c 1, c 0, c 3) in
  let near (r, g, b, a) (r', g', b', a') t = abs (r - r') <= t && abs (g - g') <= t && abs (b - b') <= t && a = a' in
  let p = Images.decode ~images png in
  check "PNG: its size" (p.natural_width = 4 && p.natural_height = 2 && p.image.image_width = 4);
  check "PNG: red, green, blue, transparent"
    (px p 0 0 = (255, 0, 0, 255) && px p 1 0 = (0, 255, 0, 255) && px p 2 0 = (0, 0, 255, 255)
     && (let _, _, _, a = px p 3 0 in a = 0));
  check "PNG: half transparent, and colours" (px p 0 1 = (255, 255, 255, 128) && px p 3 1 = (1, 2, 3, 255));
  check "PNG: its size alone" (Images.size ~images png = (4, 2));
  let j = Images.decode ~images jpeg in
  check "JPEG: its size, its colour"
    (j.natural_width = 16 && near (px j 8 8) (200, 40, 40, 255) 6 && near (px j 0 15) (200, 40, 40, 255) 6);
  let j2 = Images.decode ~images ~width:4 ~height:4 jpeg in
  check "JPEG: scaled to 4 x 4" (j2.image.image_width = 4 && j2.image.image_height = 4
                                  && near (px j2 2 2) (200, 40, 40, 255) 6);
  let s = Images.decode ~images ~width:20 ~height:20 svg in
  check "SVG: drawn at 20 x 20, its own size 10 x 10"
    (s.natural_width = 10 && s.image.image_width = 20 && near (px s 4 10) (0, 255, 0, 255) 2
     && (let _, _, _, a = px s 15 10 in a = 0));
  check "not a picture: an error"
    (match Images.decode ~images "not a picture" with _ -> false | exception Ipc.Remote_error _ -> true);
  (* encoded (mynos-hhmr.3): PNG without loss, alpha kept; JPEG; a picture
     made smaller; compressed; bad requests refused *)
  let again data = Images.decode ~images data in
  let png2 = Images.encode ~images `Png p.image in
  check "encode: PNG, decoded the same, alpha kept"
    (Llm.image_type png2 = Some "image/png" && (again png2).image = p.image);
  let j3 = Images.encode ~images ~quality:90 `Jpeg j.image in
  let j3d = again j3 in
  check "encode: JPEG, its size and colour"
    (Llm.image_type j3 = Some "image/jpeg" && j3d.natural_width = 16 && near (px j3d 8 8) (200, 40, 40, 255) 8);
  (* JPEG mixes colours within its blocks of 8 x 8: a picture all
     transparent, so that white is all there is to see *)
  check "encode: JPEG, the transparent on white"
    (let clear = { Gfx.image_width = 16; image_height = 16; bgra = String.make (16 * 16 * 4) '\000' } in
     let t = again (Images.encode ~images `Jpeg clear) in
     near (px t 0 0) (255, 255, 255, 255) 2 && near (px t 15 15) (255, 255, 255, 255) 2);
  let plain = { Gfx.image_width = 300; image_height = 200;
                bgra = String.init (300 * 200 * 4) (fun i -> if i land 3 = 3 then '\255' else '\120') } in
  let big = Images.encode ~images `Png plain in
  check "encode: PNG compressed (240 000 bytes of pixels)" (String.length big < 3000);
  (match Images.recode ~images ~max_side:100 `Jpeg big with
   | w, h, d -> check "recode: 300 x 200 to 100 x 66, JPEG"
                  (w = 100 && h = 66 && Llm.image_type d = Some "image/jpeg"
                   && (let r = again d in r.natural_width = 100 && r.natural_height = 66))
   | exception e -> print_endline (Printexc.to_string e); check "recode: 300 x 200 to 100 x 66, JPEG" false);
  check "recode: never larger, PNG kept as it was"
    (match Images.recode ~images ~max_side:1000 `Png png with
     | w, h, d -> w = 4 && h = 2 && (again d).image = p.image
     | exception _ -> false);
  let refused r = match Images.call images r with _ -> false | exception Ipc.Remote_error _ -> true in
  check "encode: too few pixels, a GIF, a quality of 101: refused"
    (refused (Images.Encode (("abc", 4, 2), ("png", 0)))
     && refused (Images.Encode ((p.image.bgra, 4, 2), ("gif", 0)))
     && refused (Images.Encode ((p.image.bgra, 4, 2), ("jpeg", 101))));
  print_endline (if !ok then "ariadne: imaged: all checks passed" else "ariadne: imaged: FAIL");
  (* compd (services/comp): its description, encodings and decodings, a
     bomb stopped, bad data refused *)
  let cok = ref true in
  let check name cond =
    Printf.printf "ariadne: compd: %-41s %s\n%!" name (if cond then "ok" else "FAIL");
    if not cond then cok := false in
  let comp = Comp.connect () in
  let d = Ipc.describe "comp" in
  check "described as comp.ml says" (d.Ipc.protocol = Comp.Protocol.id && shape d.requests = shape Comp.Protocol.requests);
  let text = String.concat "" (List.init 200 (fun i -> Printf.sprintf "line %d of a page, " i)) in
  let round coding = Comp.decode ~comp ~coding (Comp.encode ~comp ~coding text) = text in
  check "gzip, zlib, raw: encoded and decoded" (round "gzip" && round "zlib" && round "raw");
  check "deflate: zlib's, and a bare stream"
    (Comp.decode ~comp ~coding:"deflate" (Comp.encode ~comp ~coding:"zlib" text) = text
     && Comp.decode ~comp ~coding:"deflate" (Comp.encode ~comp ~coding:"raw" text) = text);
  check "br decoded"
    (Comp.decode ~comp ~coding:"br" "\x1b\x74\x00\x00\x44\xe7\x96\xea\xd7\x19\xa1\x93\x22\x7a\x02\x73\xaa\x03\x53\x20\xa0\x60\x2b\x4b\x2d\x56\xe9\x3c\x01\xef\xd5\x32\xe5\x28\xc1\xbc\xfb\x11\x0c\x36\xd4\xc8\xaf\xa0"
     = String.concat "" (List.init 3 (fun _ -> "Ariadne asks for br, compd decodes it. ")));
  let bomb = Comp.encode ~comp ~level:9 ~coding:"gzip" (String.make 4_000_000 '\000') in
  check "a bomb stopped at its limit"
    (String.length bomb < 20_000
     && (match Comp.decode ~comp ~limit:1_000_000 ~coding:"gzip" bomb with _ -> false | exception Ipc.Remote_error _ -> true));
  check "bad data: an error"
    (match Comp.decode ~comp ~coding:"gzip" "not gzip at all" with _ -> false | exception Ipc.Remote_error _ -> true);
  print_endline (if !cok then "ariadne: compd: all checks passed" else "ariadne: compd: FAIL");
  (* fontd (services/font): its description; Liberation Sans as fontd
     reads it against Ariadne's own reader; a glyph drawn; WOFF (made by
     compd's zlib) read; not a font refused *)
  let fok = ref true in
  let check name cond =
    Printf.printf "ariadne: fontd: %-41s %s\n%!" name (if cond then "ok" else "FAIL");
    if not cond then fok := false in
  let fontd = Fontd.connect () in
  let d = Ipc.describe "font" in
  check "described as fontd.ml says" (d.Ipc.protocol = Fontd.Protocol.id && shape d.requests = shape Fontd.Protocol.requests);
  let path = List.find_opt Sys.file_exists [ "/share/fonts/LiberationSans-Regular.ttf"; (Url.home ^ "/LiberationSans-Regular.ttf") ] in
  (match path with
   | None -> check "Liberation Sans found" false
   | Some path ->
     let data = In_channel.with_open_bin path In_channel.input_all in
     let local = Ttf.load data in
     let f = Fontd.load ~fontd data in
     let same cp = let g = Ttf.glyph_index local cp in Fontd.glyph_index f cp = g && f.advances.(g) = Ttf.advance local g in
     check "Sans: sizes as Ariadne reads them"
       (f.upem = local.Ttf.upem && f.ascent = local.ascent && f.descent = local.descent && f.glyphs = local.glyphs);
     check "Sans: cmap and advances as Ariadne's"
       (List.for_all same [ 0x41; 0x61; 0x20; 0xe9; 0x20ac; 0x416 ] && Fontd.glyph_index f 0x10ffff = 0);
     (match Fontd.glyphs ~fontd f ~size:32 [ Fontd.glyph_index f 0x41; Fontd.glyph_index f 0x20 ] with
      | [ a; sp ] ->
        let inked = ref 0 in
        String.iter (fun c -> if Char.code c < 128 then incr inked) a.grey;
        check "an A drawn at 32 px, a space empty"
          (a.width > 10 && a.width < 32 && a.height > 15 && a.height < 32 && a.top > 15 && !inked > 50 && sp.width = 0)
      | _ -> check "an A drawn at 32 px, a space empty" false);
     (* WOFF 1.0 from the same font: its tables deflated by compd *)
     let u16 i = (Char.code data.[i] lsl 8) lor Char.code data.[i + 1] in
     let u32 i = (u16 i lsl 16) lor u16 (i + 2) in
     let n = u16 4 in
     let tables = List.init n (fun k ->
         let r = 12 + 16 * k in
         (String.sub data r 4, String.sub data (u32 (r + 8)) (u32 (r + 12)))) in
     let packed = List.map (fun (tag, t) ->
         let z = Comp.encode ~comp ~coding:"zlib" t in
         (tag, (if String.length z < String.length t then z else t), String.length t)) tables in
     let b = Buffer.create (String.length data) in
     let p16 v = Buffer.add_char b (Char.chr ((v lsr 8) land 255)); Buffer.add_char b (Char.chr (v land 255)) in
     let p32 v = p16 ((v lsr 16) land 0xffff); p16 (v land 0xffff) in
     let pad l = (l + 3) land lnot 3 in
     Buffer.add_string b "wOFF"; p32 0x00010000; p32 0; p16 n; p16 0; p32 0; p16 1; p16 0; p32 0; p32 0; p32 0; p32 0; p32 0;
     let off = ref (44 + 20 * n) in
     List.iter (fun (tag, z, orig) -> Buffer.add_string b tag; p32 !off; p32 (String.length z); p32 orig; p32 0;
                 off := !off + pad (String.length z)) packed;
     List.iter (fun (_, z, _) -> Buffer.add_string b z; Buffer.add_string b (String.make (pad (String.length z) - String.length z) '\000')) packed;
     let w = Fontd.load ~fontd (Buffer.contents b) in
     check "WOFF: read, as the TrueType file" (w.glyphs = f.glyphs && w.advances = f.advances && w.cmap = f.cmap));
  (* every font of the system: seven of them were refused on the i386, their
     numbers too big for its int (mynos-8na3) *)
  let all = match Sys.readdir "/share/fonts" with
    | names -> List.filter (fun f -> Filename.check_suffix f ".ttf") (Array.to_list names)
    | exception Sys_error _ -> [] in
  let refused = List.filter (fun name ->
      match Fontd.load ~fontd (In_channel.with_open_bin ("/share/fonts/" ^ name) In_channel.input_all) with
      | _ -> false
      | exception e -> Printf.printf "ariadne: fontd: %s: %s\n%!" name (Printexc.to_string e); true) all in
  check "every font of the system taken" (List.length all >= 12 && refused = []);
  check "not a font: an error"
    (match Fontd.load ~fontd "this is not a font, not at all" with _ -> false | exception Ipc.Remote_error _ -> true);
  print_endline (if !fok then "ariadne: fontd: all checks passed" else "ariadne: fontd: FAIL");
  if not !ok || not !cok || not !fok then exit 1
