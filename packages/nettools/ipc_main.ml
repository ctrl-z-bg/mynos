(* ipc: the bridge between machines, asked (ipcd must run).

     ipc peers                      the machines trusted, and those heard
     ipc trust MACHINE              pair with a machine heard (on both)
     ipc exports                    what this machine exports
     ipc list MACHINE               what another machine exports
     ipc import MACHINE SERVICE...  proxy names MACHINE/SERVICE here
     ipc imports                    the proxy names registered here

   doc/decisions/remote-ipc.md; ipcd.ml. *)

let die m = prerr_endline ("ipc: " ^ m); exit 1

let usage () =
  prerr_endline "usage: ipc peers | trust MACHINE | exports | list MACHINE | import MACHINE SERVICE... | unimport MACHINE SERVICE... | imports";
  exit 2

let main args =
  let c = try Ipcd.I.connect "ipc"
    with Mynos.Error _ -> die "ipcd is not running (start it: ipcd &)" in
  let call r = try Ipcd.I.call c r with e -> die (Ipcd.message e) in
  match args with
  | [ "peers" ] ->
    let me, fp = call Ipcd.Me in
    Printf.printf "this machine: %s (%s)\n" me fp;
    (match call Ipcd.Peers with
     | [] -> print_endline "no machines trusted or heard yet"
     | l -> List.iter (fun (n, h, p, state) ->
         Printf.printf "%-20s %-21s %s\n" n (if h = "-" then "-" else Printf.sprintf "%s:%d" h p) state) l)
  | [ "trust"; m ] ->
    let me, _ = call Ipcd.Me in
    let code, fp = call (Ipcd.Trust m) in
    Printf.printf "%s: key %s\ncode: %s\n" m fp code;
    Printf.printf "On %s, ipc trust %s must show the same code.\nThe same (yes/no)? %!" m me;
    (match In_channel.input_line stdin with
     | Some a when String.lowercase_ascii (String.trim a) = "yes" ->
       call (Ipcd.Accept m);
       Printf.printf "%s trusted (%s)\n" m Ipcd.peers_file
     | _ -> print_endline "not trusted")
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
  | "unimport" :: m :: (_ :: _ as services) ->
    List.iter (fun s -> call (Ipcd.Unimport (m, s)); Printf.printf "%s/%s: not imported any more\n" m s)
      services
  | [ "imports" ] ->
    List.iter (fun (n, _, _) -> print_endline n) (call Ipcd.Imports)
  | _ -> usage ()
