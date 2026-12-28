(* ipc: the bridge between machines, asked (ipcd must run).

     ipc peers                      the machines trusted, and those heard
     ipc trust MACHINE              pair with a machine heard (on both)
     ipc exports                    what this machine exports
     ipc list MACHINE               what another machine exports
     ipc import MACHINE SERVICE...  proxy names MACHINE/SERVICE here
     ipc imports                    the proxy names registered here
     ipc open MACHINE               that machine may do everything here
     ipc close MACHINE              only what is exported, each user as its own

   doc/decisions/remote-ipc.md; ipcd.ml. *)

let die m = prerr_endline ("ipc: " ^ m); exit 1

let usage () =
  prerr_endline "usage: ipc peers | trust MACHINE | exports | list MACHINE | import MACHINE SERVICE... | unimport MACHINE SERVICE... | imports | open MACHINE | close MACHINE";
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
    let me, my_fp = call Ipcd.Me in
    Printf.printf "Waiting for %s, two minutes at most. There, type: ipc trust %s\n%!" m me;
    let code, fp = call (Ipcd.Trust m) in
    if code <> "" then
      Printf.printf "code: %s\n%s must show the same code. The same (yes/no)? %!" code m
    else
      (* (its six digits can be made to agree by who stands between: mynos-cog0) *)
      Printf.printf "%s has an older version of ipcd, or somebody makes it look so. Its six digits prove\n\
                     nothing: do not look at them. Compare the two keys, whole:\n\
                     \  %s's:  %s\n\    (there, ipc peers, the first line)\n\
                     \  this one's:  %s\n\    (there, ipc trust %s says it, after \"key\")\n\
                     Both the same (yes/no)? %!" m m fp my_fp me;
    (match In_channel.input_line stdin with
     | Some a when String.lowercase_ascii (String.trim a) = "yes" ->
       call (Ipcd.Accept m);
       Printf.printf "%s trusted (%s)\n" m Ipcd.peers_file
     | _ -> call (Ipcd.Refuse m); print_endline "not trusted")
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
    (* (who offers, says the machine's state: "..., offers: A B") *)
    let offered s = List.exists (fun (n, _, _, state) ->
        n = m && match String.index_opt state ':' with
        | Some i -> List.mem s (String.split_on_char ' ' (String.sub state i (String.length state - i)))
        | None -> false) (call Ipcd.Peers) in
    List.iter (fun s ->
        let o = offered s in
        let name = call (Ipcd.Import (m, s)) in
        print_endline (if o then name ^ " (offered by a program of " ^ m ^ "'s: kept in " ^ Ipcd.imports_file ^ ")" else name)) services
  | "unimport" :: m :: (_ :: _ as services) ->
    List.iter (fun s -> call (Ipcd.Unimport (m, s)); Printf.printf "%s/%s: not imported any more\n" m s)
      services
  | [ "open"; m ] ->
    call (Ipcd.Set_open (m, true));
    Printf.printf "%s is open: any program of it may do here what this system's own can, to every user's files too\n\
                   (ipc close %s: no more)\n" m m
  | [ "close"; m ] ->
    call (Ipcd.Set_open (m, false));
    Printf.printf "%s: what is exported (ipc exports), each of its users as the one of the same name here\n" m
  | [ "imports" ] ->
    List.iter (fun (n, _, _) -> print_endline n) (call Ipcd.Imports)
  | _ -> usage ()
