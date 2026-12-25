(* tests/ipc: typed IPC between machines, from the importing side
   (mynos-3vfk.2, doc/decisions/remote-ipc.md). Run by tools/run-tests.sh
   after ipcd has imported MACHINE/fatfs (exported read-only) and
   MACHINE/tmpfs (not exported):

     ipctest.byte MACHINE

   The proxy describes itself as fs/1; a directory listed, a file read
   (small, then 100000 bytes in pieces); an open for writing, a remove
   refused as read_only; a service not exported refused as not_found
   ("ipctest.byte MACHINE down": the machine stopped, an error naming it;
   "untrusted": it does not trust this one yet). One
   line per check, "ipctest: ok NAME" or "ipctest: FAIL NAME: WHY", then
   "ipctest: done N failed". *)

let failed = ref 0

let check name ok detail =
  if ok then Printf.printf "ipctest: ok %s\n%!" name
  else begin
    incr failed;
    Printf.printf "ipctest: FAIL %s: %s\n%!" name (detail ())
  end

let message = function
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | e -> Printexc.to_string e

let starts p s = String.length s >= String.length p && String.sub s 0 (String.length p) = p

(* the disk's service: fatfs, or ext2; the machines of a test have the same *)
let the_disk = match Mount.call (Mount.Resolve "/mnt/disk0") with "ext2", _, _ -> "/ext2" | _ | exception _ -> "/fatfs"

(* the call's error message, or "" if it succeeded *)
let refused f = match f () with _ -> "" | exception e -> message e

(* ipctest.byte MACHINE down: the machine has stopped; a call through its
   proxy fails with an error that names it *)
let down machine =
  let m = refused (fun () -> Fs.call (Fs.connect (machine ^ the_disk)) (Fs.List "")) in
  check "machine down" (starts (machine ^ ":") m) (fun () -> if m = "" then "it answered" else m);
  Printf.printf "ipctest: done %d failed\n%!" !failed;
  exit 0

(* ipctest.byte MACHINE untrusted: this machine trusts MACHINE, which does
   not trust it yet (phase 1b): a call is refused, and says what to do.
   One line, no "done" *)
let untrusted machine =
  let m = refused (fun () -> Fs.call (Fs.connect (machine ^ the_disk)) (Fs.List "")) in
  let has p = let n = String.length p in
    let rec go i = i + n <= String.length m && (String.sub m i n = p || go (i + 1)) in go 0 in
  check "refused until trusted" (has "does not trust this machine yet")
    (fun () -> if m = "" then "it answered" else m);
  exit 0

let () =
  let machine = Sys.argv.(1) in
  if Array.length Sys.argv > 2 && Sys.argv.(2) = "down" then down machine;
  if Array.length Sys.argv > 2 && Sys.argv.(2) = "untrusted" then untrusted machine;
  let fatfs = machine ^ the_disk and tmpfs = machine ^ "/tmpfs" in
  (match Ipc.describe ~timeout:30.0 fatfs with
   | d -> check "describe" (d.Ipc.protocol = "fs/1") (fun () -> d.Ipc.protocol)
   | exception e -> check "describe" false (fun () -> message e));
  let c = Fs.connect fatfs in
  (match Fs.call c (Fs.List "etc/ipc") with
   | l -> check "list" (List.mem ("hello.txt", 12) l && List.mem ("big.bin", 100000) l)
            (fun () -> String.concat " " (List.map (fun (n, s) -> Printf.sprintf "%s:%d" n s) l))
   | exception e -> check "list" false (fun () -> message e));
  (match
     let fd = Fs.call c (Fs.Open ("etc/ipc/hello.txt", 0)) in
     let s = Fs.call c (Fs.Read (fd, 100)) in
     Fs.call c (Fs.Close fd); s
   with
   | s -> check "read" (s = "hello, ipc!\n") (fun () -> String.escaped s)
   | exception e -> check "read" false (fun () -> message e));
  (match
     let fd = Fs.call c (Fs.Open ("etc/ipc/big.bin", 0)) in
     let b = Buffer.create 100000 in
     let rec go () = match Fs.call c (Fs.Read (fd, Fs.io_max)) with
       | "" -> () | s -> Buffer.add_string b s; go () in
     go ();
     Fs.call c (Fs.Close fd);
     Buffer.contents b
   with
   | s ->
     let expected = String.init 100000 (fun i -> Char.chr (i mod 251)) in
     check "read big" (s = expected) (fun () -> Printf.sprintf "%d bytes" (String.length s))
   | exception e -> check "read big" false (fun () -> message e));
  let m = refused (fun () -> Fs.call c (Fs.Open ("etc/ipc/new.txt", Fs.o_write lor Fs.o_creat))) in
  check "open for writing refused" (starts "read_only" m) (fun () -> m);
  let m = refused (fun () -> Fs.call c (Fs.Remove "etc/ipc/hello.txt")) in
  check "remove refused" (starts "read_only" m) (fun () -> m);
  let m = refused (fun () -> Fs.call (Fs.connect tmpfs) (Fs.List "")) in
  check "not exported" (starts (machine ^ ": not_found") m) (fun () -> m);
  Printf.printf "ipctest: done %d failed\n%!" !failed
