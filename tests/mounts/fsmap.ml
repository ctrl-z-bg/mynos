(* fsmap [-hold SECONDS] FILE...: each file mapped by pagerd, to read and to
   write, which opens it itself: what a confined process gets (mynos-ih0t:
   held to its namespace, as fsdirect is by the file services). Says "fsmap:
   FILE: read ok ok, write denied denied": by pager/1's map, then by its
   map_at (C's mmap). -hold: the files kept mapped that long, their first
   byte read, so that pagerd has their pages when another asks *)
module P = Ipc.Make (Pager.Protocol)

let hold, files = match List.tl (Array.to_list Sys.argv) with
  | "-hold" :: s :: files -> float_of_string s, files
  | files -> 0., files

let how f = match f () with
  | () -> "ok"
  | exception Ipc.Remote_error (_, m) -> Fs.error_name (Fs.error_of m)
  | exception _ -> "error"

let () =
  let c = P.connect "pager" in
  List.iter (fun f ->
      let by_map mode = how (fun () ->
          let m = Pager.map_file ~mode f in
          ignore (Sys.opaque_identity m.{0});
          if hold = 0. then Pager.unmap m) in
      let by_map_at mode = how (fun () ->
          let page = P.call c (Pager.Map_at ((f, 0, 4096), (mode, false, 0))) in
          P.call c (Pager.Unmap page)) in
      let both mode = let a = by_map mode in a ^ " " ^ by_map_at mode in
      let r = both Pager.Read_only in
      Printf.printf "fsmap: %s: read %s, write %s\n%!" f r (both Pager.Shared)) files;
  if hold > 0. then (print_endline "fsmap: held"; Mynos.sleep hold)
