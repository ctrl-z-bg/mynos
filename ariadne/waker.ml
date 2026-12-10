(* A thread's wait with an end, that the others can cut short: until a time
   or until woken, whichever first (OCaml's conditions have no timeout). A
   channel of the process to itself: wake sends on one end, wait receives
   at the other, with the kernel's timeout. A wake before the wait counts:
   the wait returns at once; many are one.

   A send waits for its receiver: it is made only when the thread waits
   (its own wakes, the window's, would else wait for themselves), and one
   on its way as the wait's time ends is received all the same. *)

type t = {
  inp : int; out : int; m : Mutex.t;
  mutable told : bool;       (* woken, not seen yet *)
  mutable waiting : bool;    (* its thread is in wait's receive *)
  mutable sent : bool;       (* a message sent, or about to be, not received *)
}

let create () =
  let port = Mynos.alloc_port () in
  let out = ref (-1) in
  let th = Thread.create (fun () -> out := Mynos.connect port) () in
  let inp = Mynos.listen port in
  Thread.join th;
  Mynos.free_port port;
  { inp; out = !out; m = Mutex.create (); told = false; waiting = false; sent = false }

let wake t =
  let send = Mutex.protect t.m (fun () ->
      t.told <- true;
      let s = t.waiting && not t.sent in
      if s then t.sent <- true;
      s) in
  if send then try Mynos.send t.out "w" with Mynos.Error _ -> ()

(* for [timeout] seconds at most; true: woken. (What the waker left is
   looked for after it) *)
let wait t timeout =
  let already = Mutex.protect t.m (fun () -> if not t.told then t.waiting <- true; t.told) in
  let got = not already && (match Mynos.recv ~timeout:(Float.max 0.001 timeout) t.inp with
      | _ -> true
      | exception Mynos.Error _ -> false) in
  let coming, told = Mutex.protect t.m (fun () ->
      let c = t.sent && not got and d = t.told in
      t.waiting <- false; t.sent <- false; t.told <- false;
      (c, d)) in
  if coming then (try ignore (Mynos.recv t.inp) with Mynos.Error _ -> ());
  told

(* by the thread that waits, its last wait done: later wakes send nothing *)
let free t = List.iter (fun c -> try Mynos.free_channel c with Mynos.Error _ -> ()) [ t.out; t.inp ]
