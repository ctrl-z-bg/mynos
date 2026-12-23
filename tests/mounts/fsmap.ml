(* fsmap FILE...: each file mapped by pagerd, to read and to write, which opens
   it itself: what a confined process gets (mynos-ih0t: held to its
   namespace, as fsdirect is by the file services). Says "fsmap: FILE:
   read ok, write denied" *)
let () =
  for i = 1 to Array.length Sys.argv - 1 do
    let f = Sys.argv.(i) in
    let how mode = match Pager.map_file ~mode f with
      | m -> Pager.unmap m; "ok"
      | exception Ipc.Remote_error (_, m) -> Fs.error_name (Fs.error_of m)
      | exception _ -> "error" in
    let r = how Pager.Read_only in
    Printf.printf "fsmap: %s: read %s, write %s\n%!" f r (how Pager.Shared)
  done
