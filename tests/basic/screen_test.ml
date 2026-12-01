(* The screen's logic, on the host (tests/basic/host.sh): lines longer
   than a row, scrolling, the text the editor reads back. *)

let font = Screen.parse_font (In_channel.with_open_bin "packages/basic/font.txt" In_channel.input_all)
let palette = Screen.parse_palette (In_channel.with_open_bin "packages/basic/palette.txt" In_channel.input_all)

let check name ok = if not ok then (Printf.printf "FAIL screen: %s\n" name; exit 1)

let () =
  check "the font's characters" (Hashtbl.length font >= 109);
  check "the palette" (palette.Screen.colours.(13) = 0x1d2a6b && palette.Screen.text = 1
                       && palette.Screen.background = 13 && palette.Screen.border = 13
                       && palette.Screen.errors = 5);
  let s = Screen.create font palette in
  Screen.print s "10 PRINT \"a line longer than one row of the screen\"\n";
  check "a logical line of two rows" (s.Screen.linked.(1) && not s.Screen.linked.(0));
  check "its text read back" (Screen.line_text s 1 = "10 PRINT \"a line longer than one row of the screen\"");
  check "the cursor after it" (s.Screen.cy = 2 && s.Screen.cx = 0);
  Screen.print s "città";
  check "a column counts characters" (Screen.column s = 5);
  check "à drawn" (Screen.char_at s 4 2 = 0xE0);
  for i = 1 to 30 do Screen.print s (Printf.sprintf "\nline %d" i) done;
  check "scrolled" (Screen.line_text s 23 = "line 30" && Screen.line_text s 0 = "line 7");
  check "the pixels scrolled with the text"
    (Screen.pixel s 3 (23 * 8 + 1) = palette.Screen.text);
  Screen.clear s;
  Screen.circle s 128 96 50 4;
  check "a circle's point" (Screen.pixel s 178 96 = 4);
  Screen.paint s 128 96 9;
  check "painted inside" (Screen.pixel s 128 96 = 9 && Screen.pixel s 10 10 = palette.Screen.background);
  print_endline "screen: ok"
