(* The machines sharing files that Netbrowse finds, as MyNOS sees the
   network (run inside MyNOS: ocamlrun browse.byte) *)
let () =
  let t0 = Mynos.uptime () in
  let hs = Netbrowse.smb_hosts () in
  List.iter (fun (h : Netbrowse.host) ->
      Printf.printf "%-16s %-15s %d  %s\n" h.name h.address h.port (String.concat "," h.via)) hs;
  Printf.printf "%d found in %.1f s\n" (List.length hs) (Mynos.uptime () -. t0)
