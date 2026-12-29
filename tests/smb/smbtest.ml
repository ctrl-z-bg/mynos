(* The SMB client on the host, against a real server (tests/smb/run.sh:
   Samba in a container): its transport a Unix socket.

     smbtest HOST PORT USER PASSWORD shares
     smbtest HOST PORT USER PASSWORD ls SHARE PATH
     smbtest HOST PORT USER PASSWORD scenario SHARE

   USER "" logs in anonymously. SMB=1 forces SMB1, SMB=2 SMB2 (else
   SMB2, then SMB1 when the server offers nothing else). *)

open Smb_client

let transport host port =
  let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.connect s (Unix.ADDR_INET (Unix.inet_addr_of_string host, port));
  { send = (fun d -> let n = String.length d in
             let rec go o = if o < n then go (o + Unix.write_substring s d o (n - o)) in go 0);
    recv = (fun n ->
        let b = Bytes.create n in
        let rec go o = if o < n then (let k = Unix.read s b o (n - o) in if k = 0 then raise Closed; go (o + k)) in
        go 0; Bytes.to_string b);
    close = (fun () -> Unix.close s) }

let bad = ref 0
let check name ok = if ok then Printf.printf "ok    %s\n%!" name else (incr bad; Printf.printf "not ok %s\n%!" name)

let () =
  match Array.to_list Sys.argv with
  | _ :: host :: port :: user :: password :: cmd ->
    let port = int_of_string port in
    let cr = { Ntlm.user; domain = ""; password } in
    let login () =
      match Sys.getenv_opt "SMB" with
      | Some "1" -> Smb1.login (transport host port) ~server:host cr
      | Some "2" -> Smb2.login (transport host port) ~server:host cr
      | _ -> Smbconnect.login ~connect:(fun () -> transport host port) ~server:host cr in
    let s = login () in
    Printf.printf "dialect %s%s\n%!" s.dialect (if s.guest then " (guest)" else "");
    (match cmd with
     | [ "shares" ] ->
       List.iter (fun sh -> Printf.printf "share %s kind %d%s  %s\n" sh.share sh.kind (if sh.hidden then " hidden" else "") sh.comment)
         (s.shares ())
     | [ "ls"; share; path ] ->
       let t = s.connect share in
       List.iter (fun e -> Printf.printf "%s %d %s\n" (if e.dir then "d" else "-") e.size e.name) (t.list path);
       t.disconnect ()
     | [ "scenario"; share ] ->
       let t = s.connect share in
       let d = "mynos-test" in
       (try t.rmdir d with _ -> ());
       (match t.list d with _ -> List.iter (fun e -> t.remove (d ^ "/" ^ e.name)) (t.list d); t.rmdir d | exception _ -> ());
       t.mkdir d;
       check "mkdir: a folder" (match t.stat d with Some e -> e.dir | None -> false);
       let f = t.open_ (d ^ "/a.txt") Write Create in
       let big = String.init 200_000 (fun i -> Char.chr (32 + i mod 90)) in
       let rec put o = if o < String.length big then
             put (o + t.write f o (String.sub big o (min 60000 (String.length big - o)))) in
       put 0;
       t.close f;
       check "stat: its size" (match t.stat (d ^ "/a.txt") with Some e -> e.size = 200_000 && not e.dir | None -> false);
       let f = t.open_ (d ^ "/a.txt") Read Open in
       let b = Buffer.create 200_000 in
       let rec get o = let x = t.read f o 16384 in if x <> "" then (Buffer.add_string b x; get (o + String.length x)) in
       get 0;
       check "read back: the same bytes" (Buffer.contents b = big);
       check "size of an open file" (t.size f = 200_000);
       t.close f;
       let f = t.open_ (d ^ "/a.txt") Read_write Open in
       t.truncate f 10;
       check "truncate" (t.size f = 10);
       t.close f;
       check "create on an existing file: refused"
         (match t.open_ (d ^ "/a.txt") Write Create with _ -> false | exception Error _ -> true);
       t.rename (d ^ "/a.txt") (d ^ "/b.txt");
       check "rename" (t.stat (d ^ "/a.txt") = None && t.stat (d ^ "/b.txt") <> None);
       t.mkdir (d ^ "/sub");
       let names = List.sort compare (List.map (fun e -> (e.name, e.dir)) (t.list d)) in
       check "list" (names = [ ("b.txt", false); ("sub", true) ]);
       check "rmdir of a folder not empty: refused" (match t.rmdir d with () -> false | exception Error _ -> true);
       t.rmdir (d ^ "/sub");
       t.remove (d ^ "/b.txt");
       t.rmdir d;
       check "all gone" (t.stat d = None);
       check "a missing file: None" (t.stat "no/such/file" = None);
       let total, free = t.space () in
       check (Printf.sprintf "space (%d KB, %d free)" total free) (total > 0 && free > 0);
       t.disconnect ()
     | _ -> prerr_endline "a command: shares, ls SHARE PATH, scenario SHARE"; exit 2);
    s.logoff ();
    if !bad > 0 then (Printf.printf "%d failed\n" !bad; exit 1)
  | _ -> prerr_endline "usage: smbtest HOST PORT USER PASSWORD COMMAND..."; exit 2
