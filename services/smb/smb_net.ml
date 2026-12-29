(* An SMB client's transport in MyNOS (mynos-iydl): a TCP connection
   through netd, for smbfs and Files (the protocol modules have no I/O of
   their own). *)

open Smb_client

let transport host port =
  let n = Net.connect () in
  let s = Net.call n (Net.Connect (host, port)) in
  (try Net.call n (Net.Set_timeout (s, 30_000)) with _ -> ());
  let pending = Buffer.create 65536 and start = ref 0 in
  { send = (fun d ->
        let len = String.length d in
        let rec go o = if o < len then go (o + Net.call n (Net.Send (s, String.sub d o (len - o)))) in
        go 0);
    recv = (fun k ->
        while Buffer.length pending - !start < k do
          match Net.call n (Net.Recv (s, 65536)) with
          | "" -> raise Closed
          | d ->
            if !start > 0 && !start = Buffer.length pending then (Buffer.clear pending; start := 0);
            Buffer.add_string pending d
          | exception (Ipc.Remote_error _ | Mynos.Error _) -> raise Closed
        done;
        let r = Buffer.sub pending !start k in
        start := !start + k;
        if !start = Buffer.length pending then (Buffer.clear pending; start := 0);
        r);
    close = (fun () -> try Net.call n (Net.Close s) with _ -> ()) }

