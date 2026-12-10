(* screenshot: the screen of the graphical session, as composed, into a
   PNG file (display/1's viewers: screen_open, changes, frame;
   mynos-c9g3.2). While it reads, the top bar says SHARED.

     screenshot [-d SECONDS] [FILE]       (FILE: /tmp/screen.png)
     screenshot [-d SECONDS] -c           on the clipboard, to paste (in Files: a file)

   The PNG is compressed by the picture service, imaged (Images.encode,
   mynos-hhmr.3); without it, this file's own PNG, not compressed (its
   deflate's stored blocks): 2.3 MB for 1024x768. *)

(* CRC and Adler are 32 bits: Int32 (an int is 31 bits on the i386), as
   packages/retro/png.ml *)
let crc_table = Array.init 256 (fun n ->
    let c = ref (Int32.of_int n) in
    for _ = 0 to 7 do
      c := if Int32.logand !c 1l <> 0l then Int32.logxor 0xEDB88320l (Int32.shift_right_logical !c 1)
        else Int32.shift_right_logical !c 1
    done;
    !c)

let crc s =
  let c = ref 0xFFFFFFFFl in
  String.iter (fun ch ->
      let i = Int32.to_int (Int32.logand (Int32.logxor !c (Int32.of_int (Char.code ch))) 0xFFl) in
      c := Int32.logxor crc_table.(i) (Int32.shift_right_logical !c 8)) s;
  Int32.logxor !c 0xFFFFFFFFl

let be32l b (v : int32) =
  for k = 3 downto 0 do
    Buffer.add_char b (Char.chr (Int32.to_int (Int32.logand (Int32.shift_right_logical v (8 * k)) 0xFFl)))
  done

let be32 b v = be32l b (Int32.of_int v)

let chunk out kind data =
  be32 out (String.length data);
  Buffer.add_string out kind; Buffer.add_string out data;
  be32l out (crc (kind ^ data))

(* zlib's format, deflate's stored blocks: no compression *)
let zlib raw =
  let b = Buffer.create (String.length raw + String.length raw / 65535 * 5 + 16) in
  Buffer.add_string b "\x78\x01";
  let n = String.length raw in
  let rec blocks off =
    let k = min 65535 (n - off) in
    Buffer.add_char b (if off + k >= n then '\001' else '\000');
    Buffer.add_char b (Char.chr (k land 0xFF));
    Buffer.add_char b (Char.chr (k lsr 8));
    Buffer.add_char b (Char.chr (lnot k land 0xFF));
    Buffer.add_char b (Char.chr ((lnot k lsr 8) land 0xFF));
    Buffer.add_substring b raw off k;
    if off + k < n then blocks (off + k) in
  blocks 0;
  let a = ref 1 and s = ref 0 in
  String.iter (fun ch -> a := (!a + Char.code ch) mod 65521; s := (!s + !a) mod 65521) raw;
  be32l b (Int32.logor (Int32.shift_left (Int32.of_int !s) 16) (Int32.of_int !a));
  Buffer.contents b

(* w x h pixels, 32-bit little-endian 0xRRGGBB, as a PNG (RGB, 8 bits) *)
let png w h pixels =
  let raw = Bytes.create (h * (1 + 3 * w)) in
  for y = 0 to h - 1 do
    let o = y * (1 + 3 * w) in
    Bytes.set raw o '\000';
    for x = 0 to w - 1 do
      let p = 4 * (y * w + x) in
      Bytes.set raw (o + 1 + 3 * x) pixels.[p + 2];
      Bytes.set raw (o + 2 + 3 * x) pixels.[p + 1];
      Bytes.set raw (o + 3 + 3 * x) pixels.[p]
    done
  done;
  let out = Buffer.create (Bytes.length raw + 1024) in
  Buffer.add_string out "\137PNG\r\n\026\n";
  let ihdr = Buffer.create 13 in
  be32 ihdr w; be32 ihdr h;
  Buffer.add_string ihdr "\008\002\000\000\000";       (* 8 bits, RGB *)
  chunk out "IHDR" (Buffer.contents ihdr);
  chunk out "IDAT" (zlib (Bytes.unsafe_to_string raw));
  chunk out "IEND" "";
  Buffer.contents out

let () =
  let file = ref "/tmp/screen.png" and delay = ref 0. and clip = ref false in
  let rec opts = function
    | "-d" :: s :: rest -> delay := float_of_string s; opts rest
    | "-c" :: rest -> clip := true; opts rest
    | [ f ] when f <> "" && f.[0] <> '-' -> file := f
    | [] -> ()
    | _ -> prerr_endline "usage: screenshot [-d SECONDS] [-c | FILE]"; exit 2 in
  opts (List.tl (Array.to_list Sys.argv));
  if !delay > 0. then Mynos.sleep !delay;
  match Display.screen_open () with
  | exception e -> prerr_endline ("screenshot: no display: " ^ Printexc.to_string e); exit 1
  | v ->
    let c = Display.changes ~timeout:(-1.) v in
    if not c.active then begin
      Display.screen_close v;
      prerr_endline "screenshot: no graphical session (start it with gui)"; exit 1
    end;
    let pixels = Display.frame v 0 0 c.width c.height in
    Display.screen_close v;
    (* imaged's PNG: 0xRRGGBB little endian is blue, green, red and a byte
       that is not an alpha, made opaque *)
    let encoded () =
      let px = Bytes.of_string pixels in
      for i = 0 to c.width * c.height - 1 do Bytes.unsafe_set px (4 * i + 3) '\255' done;
      Images.encode `Png { Gfx.image_width = c.width; image_height = c.height;
                           bgra = Bytes.unsafe_to_string px } in
    let data = try encoded () with Mynos.Error _ | Ipc.Remote_error _ -> png c.width c.height pixels in
    if !clip then
      match Clipboard.call (Clipboard.Set_item (Clipboard.Picture data)) with
      | () -> Printf.printf "on the clipboard: %dx%d\n" c.width c.height; exit 0
      | exception Ipc.Remote_error (_, m) -> prerr_endline ("screenshot: " ^ m); exit 1
      | exception Mynos.Error _ -> prerr_endline "screenshot: no clipboard service"; exit 1
    else
    Out_channel.with_open_bin !file (fun oc -> output_string oc data);
    Printf.printf "%s: %dx%d\n" !file c.width c.height
