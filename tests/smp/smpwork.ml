(* smpwork: bench's system measures, each alone and a given number of
   times, for kcount (mynos-23lz): the kernel's counters per operation.
     smpwork threads N      N thread switches (a mutex, a condition)
     smpwork ipc N SIZE     N round trips of SIZE bytes to an echo child
     smpwork spawn N        N programs started and ended (itself)
     smpwork tmpw N         1 MB written N times to /tmp
     smpwork tmpr N         read N times
     smpwork tmpf N         N files made and removed in /tmp
     smpwork none 0         nothing: its own start, to subtract
   It prints the time per operation, as bench measures it. *)

let self () =
  let a = Sys.argv.(0) in
  if Sys.file_exists a then a else "/home/user/smpwork.byte"

let spawn_self args =
  Mynos.spawn "ocamlrun" (Array.of_list ("ocamlrun" :: self () :: args))

let echo port =
  let ch = Mynos.connect port in
  let rec loop () =
    match Mynos.recv ch with
    | "" -> ()
    | m -> Mynos.send ch m; loop () in
  loop ();
  exit 0

let timed name n f =
  let t0 = Unix.gettimeofday () in
  f ();
  let t = Unix.gettimeofday () -. t0 in
  Printf.printf "smpwork: %s %d: %.2f us an operation (%.0f ms)\n%!" name n
    (if n > 0 then t *. 1e6 /. float n else 0.) (t *. 1000.)

let ipc n size =
  let port = Mynos.alloc_port () in
  let pid = spawn_self [ "--echo"; string_of_int port ] in
  let ch = Mynos.listen port in
  let m = String.make size 'x' in
  Mynos.send ch m; ignore (Mynos.recv ch);
  timed (Printf.sprintf "ipc(%d)" size) n (fun () ->
      for _ = 1 to n do Mynos.send ch m; ignore (Mynos.recv ch) done);
  Mynos.send ch "";
  ignore (Mynos.wait pid)

(* each switch is one of the two directions: n of them, n / 2 rounds *)
let threads n =
  let m = Mutex.create () and c = Condition.create () in
  let turn = ref 0 and stop = ref false in
  let other = Thread.create (fun () ->
      Mutex.lock m;
      while not !stop do
        while !turn = 0 && not !stop do Condition.wait c m done;
        turn := 0; Condition.broadcast c
      done;
      Mutex.unlock m) () in
  timed "threads" n (fun () ->
      Mutex.lock m;
      for _ = 1 to n / 2 do
        turn := 1; Condition.broadcast c;
        while !turn = 1 do Condition.wait c m done
      done;
      Mutex.unlock m);
  Mutex.lock m; stop := true; Condition.broadcast c; Mutex.unlock m;
  Thread.join other

let mb = String.init (1 lsl 20) (fun i -> Char.chr (i land 255))
let path = "/tmp/smpwork.tmp"
let write_file p d = Out_channel.with_open_bin p (fun oc -> output_string oc d)
let read_file p = In_channel.with_open_bin p In_channel.input_all

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "--echo"; port ] -> echo (int_of_string port)
  | [ "--exit" ] -> exit 0
  | [ "threads"; n ] -> threads (int_of_string n)
  | [ "ipc"; n; size ] -> ipc (int_of_string n) (int_of_string size)
  | [ "spawn"; n ] ->
    let n = int_of_string n in
    timed "spawn" n (fun () -> for _ = 1 to n do ignore (Mynos.wait (spawn_self [ "--exit" ])) done)
  | [ "tmpw"; n ] ->
    let n = int_of_string n in
    timed "tmpw" n (fun () -> for _ = 1 to n do write_file path mb done)
  | [ "tmpr"; n ] ->
    let n = int_of_string n in
    write_file path mb;
    timed "tmpr" n (fun () -> for _ = 1 to n do ignore (read_file path) done);
    Sys.remove path
  | [ "tmpf"; n ] ->
    let n = int_of_string n in
    timed "tmpf" n (fun () ->
        for i = 1 to n do
          let p = "/tmp/smpwork" ^ string_of_int (i land 15) ^ ".tmp" in
          write_file p "x"; Sys.remove p
        done)
  | [ "none"; _ ] -> timed "none" 0 ignore
  | _ -> prerr_endline "usage: smpwork threads|ipc|spawn|tmpw|tmpr|tmpf|none N [SIZE]"; exit 2
