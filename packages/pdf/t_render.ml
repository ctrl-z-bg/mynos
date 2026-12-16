(* the core on the host, a page to a picture: t_render FILE.pdf PAGE DPI OUT.ppm
   (pages from 1; FONTS: where liberation-fonts and dejavu-fonts are;
   PDF_PROFILE=1: the time by kind of work), to compare with poppler's *)
let () =
  let path = Sys.argv.(1) and page = int_of_string Sys.argv.(2) - 1 in
  let dpi = float_of_string Sys.argv.(3) and out = Sys.argv.(4) in
  let fonts = try Sys.getenv "FONTS" with Not_found -> "../../third_party" in
  Font.system := (fun name ->
      List.find_map (fun dir ->
          let p = Filename.concat (Filename.concat fonts dir) name in
          if Sys.file_exists p then Some (In_channel.with_open_bin p In_channel.input_all) else None)
        [ "liberation-fonts"; "dejavu-fonts" ]);
  let d = Doc.of_string (In_channel.with_open_bin path In_channel.input_all) in
  let t0 = Sys.time () in
  let cv = Render.page (Render.new_cache ()) d page (dpi /. 72.) in
  Printf.eprintf "%s p%d: %.2f s\n" (Filename.basename path) (page + 1) (Sys.time () -. t0);
  Hashtbl.iter (fun k v -> Printf.eprintf "  %-14s %.2f s\n" k v) Render.times;
  let oc = open_out_bin out in
  Printf.fprintf oc "P6\n%d %d\n255\n" cv.Raster.w cv.Raster.h;
  Array.iter (fun p -> output_char oc (Char.chr ((p lsr 16) land 255)); output_char oc (Char.chr ((p lsr 8) land 255)); output_char oc (Char.chr (p land 255))) cv.Raster.px;
  close_out oc
