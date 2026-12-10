(* The processors' load, each one's: see cpus.mli. *)

type times = { cycles : float; idle : float array }

external raw : unit -> float * float array = "caml_mynos_cpu_times"

let times () = let cycles, idle = raw () in { cycles; idle }

let busy a b =
  let dt = b.cycles -. a.cycles in
  Array.mapi (fun i i1 ->
      let i0 = if i < Array.length a.idle then a.idle.(i) else i1 in
      if dt <= 0. then 0.
      else Float.min 100. (Float.max 0. (100. -. 100. *. (i1 -. i0) /. dt))) b.idle
