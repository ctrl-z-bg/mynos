(* ipc: the bridge between machines, asked (ipcd must run).

     ipc peers                      the machines of /disk/ipc/peers
     ipc exports                    what this machine exports
     ipc list MACHINE               what another machine exports
     ipc import MACHINE SERVICE...  proxy names MACHINE/SERVICE here
     ipc imports                    the proxy names registered here

   doc/decisions/remote-ipc.md; ipcd.ml. *)

let die m = prerr_endline ("ipc: " ^ m); exit 1

let usage () =
  prerr_endline "usage: ipc peers | exports | list MACHINE | import MACHINE SERVICE... | imports";
  exit 2

let main args =
  let c = try Ipcd.I.connect "ipc"
    with Mynos.Error _ -> die "ipcd is not running (start it: ipcd &)" in
  let call r = try Ipcd.I.call c r with e -> die (Ipcd.message e) in
  match args with
  | [ "peers" ] ->
    (match call Ipcd.Peers with
     | [] -> print_endline ("no machines: write them in " ^ Ipcd.peers_file)
     | l -> List.iter (fun (n, h, p, up) ->
         Printf.printf "%-20s %s:%d%s\n" n h p (if up then "  connected" else "")) l)
  | [ "exports" ] ->
    (match call Ipcd.Exports with
     | [] -> print_endline ("nothing exported: write it in " ^ Ipcd.exports_file)
     | l -> List.iter (fun (s, m) -> Printf.printf "%-20s %s\n" s m) l)
  | [ "list"; m ] ->
    (match call (Ipcd.List m) with
     | [] -> Printf.printf "%s exports nothing\n" m
     | l -> List.iter (fun (s, md, sum) ->
         Printf.printf "%-20s %-10s %s\n" s md sum) l)
  | "import" :: m :: (_ :: _ as services) ->
    List.iter (fun s -> print_endline (call (Ipcd.Import (m, s)))) services
  | [ "imports" ] ->
    List.iter (fun (n, _, _) -> print_endline n) (call Ipcd.Imports)
  | _ -> usage ()
