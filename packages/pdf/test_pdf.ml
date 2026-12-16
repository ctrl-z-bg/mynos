(* The PDF reader's core checked on the host (make test): objects,
   filters, the cross-reference (and its repair), encryption's ciphers and
   hashes, pages drawn (paths, fill rules, clips, strokes, images, text
   with the standard fonts when Liberation is there). PDFs made here, by
   hand. *)

let failures = ref 0
let check name ok =
  Printf.printf "pdf: %-60s %s\n" name (if ok then "ok" else "FAIL");
  if not ok then incr failures

let unhex h = String.init (String.length h / 2) (fun i -> Char.chr (int_of_string ("0x" ^ String.sub h (2 * i) 2)))
let hex s = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (String.to_seq s)))

(* a PDF from its objects' bodies (1 0 obj is the catalog's), its
   cross-reference table right, or [broken] *)
let make_pdf ?(broken = false) objs =
  let b = Buffer.create 1024 in
  Buffer.add_string b "%PDF-1.4\n%\xe2\xe3\xcf\xd3\n";
  let offs = List.mapi (fun i o ->
      let off = Buffer.length b in
      Buffer.add_string b (Printf.sprintf "%d 0 obj\n%s\nendobj\n" (i + 1) o); off) objs in
  let x = Buffer.length b in
  Buffer.add_string b (Printf.sprintf "xref\n0 %d\n0000000000 65535 f \n" (List.length objs + 1));
  List.iter (fun o -> Buffer.add_string b (Printf.sprintf "%010d 00000 n \n" (if broken then o + 7 else o))) offs;
  Buffer.add_string b (Printf.sprintf "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" (List.length objs + 1) (if broken then x + 3 else x));
  Buffer.contents b

let page_pdf ?broken ?(extra = []) ?(resources = "<< >>") content =
  make_pdf ?broken ([ "<< /Type /Catalog /Pages 2 0 R >>";
                      "<< /Type /Pages /Kids [3 0 R] /Count 1 >>";
                      Printf.sprintf "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources %s /Contents 4 0 R >>" resources;
                      Printf.sprintf "<< /Length %d >>\nstream\n%s\nendstream" (String.length content) content ] @ extra)

let render ?broken ?extra ?resources content =
  let d = Doc.of_string (page_pdf ?broken ?extra ?resources content) in
  Render.page (Render.new_cache ()) d 0 1.

(* the pixel at (x, y), y from the page's bottom as PDF counts *)
let px (cv : Raster.canvas) x y = cv.Raster.px.((cv.Raster.h - 1 - y) * cv.Raster.w + x)

let near a b = let d s = abs (((a lsr s) land 255) - ((b lsr s) land 255)) in d 16 < 24 && d 8 < 24 && d 0 < 24

let () =
  (* objects *)
  let l = Pdfobj.lexer "<< /A [1 -2.5 .5 (a\\(b\\)\\n) <414> /N#20x 3 0 R] /B true /C null >>" in
  (match Pdfobj.parse l with
   | Pdfobj.Dict [ ("A", Pdfobj.Array [| Int 1; Real a; Real b; Str "a(b)\n"; Str "A@"; Name "N x"; Ref (3, 0) |]);
                   ("B", Bool true); ("C", Null) ] -> check "objects: a dictionary, numbers, strings, names, a reference" (a = -2.5 && b = 0.5)
   | v -> check ("objects: " ^ Pdfobj.to_string v) false);
  (* filters *)
  check "filters: ASCIIHexDecode" (Filters.ascii_hex "48 65 6c6C6f3>" = "Hello0");
  check "filters: ASCII85Decode" (Filters.ascii85 "9jqo^~>" = "Man ");
  check "filters: RunLengthDecode" (Filters.run_length "\002abc\254x\128" = "abcxxx");
  check "filters: LZWDecode (the specification's example)" (Filters.lzw (unhex "800b6050220c0c8501") = "-----A---B");
  check "filters: FlateDecode"
    (Filters.flate (unhex "789c730a51d0773354303452084953d0f048cdc9c9d75408c952700de172224b0a0034d7143e")
     = String.concat "" (List.init 3 (fun _ -> "BT /F1 12 Tf (Hello) Tj ET\n")));
  check "filters: FlateDecode cut short gives what it had"
    (let d = Filters.flate (String.sub (unhex "789c730a51d0773354303452084953d0f048cdc9c9d75408c952700de172224b0a0034d7143e") 0 20) in
     String.length d > 0 && String.length d < 81);
  check "filters: PNG predictor (Up)"
    (Filters.predict ~predictor:12 ~colors:1 ~bpc:8 ~columns:2 "\002\001\002\002\001\001" = "\001\002\002\003");
  (* ciphers and hashes: FIPS 197, FIPS 180 *)
  let k = Crypt.expand (unhex "000102030405060708090a0b0c0d0e0f") in
  let c = Crypt.encrypt_block k (Array.init 16 (fun i -> (i * 0x11) land 255)) in
  check "crypt: AES-128 (FIPS 197)" (hex (String.init 16 (fun i -> Char.chr c.(i))) = "69c4e0d86a7b0430d8cdb78070b4c55a");
  check "crypt: AES-128 decrypted" (Array.to_list (Crypt.decrypt_block k c) = List.init 16 (fun i -> (i * 0x11) land 255));
  check "crypt: SHA-256" (hex (Crypt.sha256 "abc") = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  check "crypt: SHA-384" (hex (Crypt.sha384 "abc") = "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7");
  check "crypt: SHA-512" (String.sub (hex (Crypt.sha512 "abc")) 0 32 = "ddaf35a193617abacc417349ae204131");
  check "crypt: RC4" (hex (Crypt.rc4 "Key" "Plaintext") = "bbf316e8d940af0ad3");
  (* the file *)
  let d = Doc.of_string (page_pdf "0 0 1 rg 10 10 30 30 re f") in
  check "file: a page, its size" (Array.length d.Doc.pages = 1 && Doc.size d.Doc.pages.(0) = (100., 100.));
  let d = Doc.of_string (page_pdf ~broken:true "0 0 1 rg 10 10 30 30 re f") in
  check "file: a wrong cross-reference repaired" (d.Doc.file.Pdffile.repaired && Array.length d.Doc.pages = 1);
  (* drawing *)
  let cv = render "1 0 0 rg 10 10 30 30 re f" in
  check "draw: a rectangle filled" (near (px cv 25 25) 0xFF0000 && near (px cv 50 50) 0xFFFFFF);
  let cv = render "0 g 50 50 m 90 50 l 50 90 l h f" in
  check "draw: a triangle, antialiased on its slope"
    (near (px cv 55 55) 0 && near (px cv 85 85) 0xFFFFFF && (let v = px cv 69 70 land 255 in v > 20 && v < 235));
  let ring = "0 0 1 rg 10 10 80 80 re 30 30 40 40 re " in
  check "draw: nonzero fills a hole drawn the same way" (near (px (render (ring ^ "f")) 50 50) 0x0000FF);
  check "draw: even-odd leaves it" (near (px (render (ring ^ "f*")) 50 50) 0xFFFFFF);
  let cv = render "40 40 20 20 re W n 0 1 0 rg 0 0 100 100 re f" in
  check "draw: a clip" (near (px cv 50 50) 0x00FF00 && near (px cv 20 20) 0xFFFFFF);
  let cv = render "0 0 0 RG 6 w 10 50 m 90 50 l S" in
  check "draw: a stroke's width" (near (px cv 50 50) 0 && near (px cv 50 52) 0 && near (px cv 50 56) 0xFFFFFF);
  let cv = render "q 0.5 0 0 0.5 0 0 cm 1 0 0 rg 0 0 100 100 re f Q 0 0 1 rg 60 60 10 10 re f" in
  check "draw: q, cm, Q" (near (px cv 25 25) 0xFF0000 && near (px cv 75 75) 0xFFFFFF && near (px cv 65 65) 0x0000FF);
  let cv = render "/GS gs 1 0 0 rg 10 10 80 80 re f" ~resources:"<< /ExtGState << /GS << /ca 0.5 >> >> >>" in
  check "draw: an opacity (ca)" (near (px cv 50 50) 0xFF8080);
  let cv = render "q 80 0 0 80 10 10 cm /Im Do Q"
      ~resources:"<< /XObject << /Im 5 0 R >> >>"
      ~extra:[ "<< /Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 6 >>\nstream\n\255\000\000\000\000\255\nendstream" ] in
  check "draw: an image (red | blue)" (near (px cv 30 50) 0xFF0000 && near (px cv 70 50) 0x0000FF);
  let cv = render "/Sh sh" ~resources:"<< /Shading << /Sh << /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 100 0] /Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >> >> >>" in
  check "draw: an axial shading" (px cv 10 50 land 255 < 50 && px cv 90 50 land 255 > 200);
  (* text, if the system's fonts are here *)
  let fonts = "../../../third_party/liberation-fonts" in
  if Sys.file_exists fonts then begin
    Font.system := (fun n -> let p = Filename.concat fonts n in if Sys.file_exists p then Some (In_channel.with_open_bin p In_channel.input_all) else None);
    let cv = render "BT /F1 40 Tf 10 30 Td (MM) Tj ET" ~resources:"<< /Font << /F1 5 0 R >> >>"
        ~extra:[ "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>" ] in
    let dark = ref 0 in
    for y = 30 to 58 do for x = 10 to 75 do if px cv x y land 255 < 100 then incr dark done done;
    check "draw: Helvetica, not embedded, drawn with Liberation Sans" (!dark > 300 && near (px cv 90 80) 0xFFFFFF)
  end;
  if !failures > 0 then (Printf.printf "pdf: FAIL (%d)\n" !failures; exit 1)
