(* deed.byte: a service that does what it is asked and frees the channel with no
   answer (tests/ipc/link.py: is a message that was taken ever said not to be?).
   Messages: "deed/1", then 0: do one; 2: be busy for 8 s; 1: how many were done, answered *)
let () =
  let port = Mynos.register "deed" and done_ = ref 0 in
  while true do
    let ch = Mynos.listen port in
    (try
       let r = Wire.reader (Mynos.recv ch) in
       match (let p = Wire.read r Wire.string in let c = Wire.read r Wire.int in p, c) with
       | "deed/1", 0 -> incr done_
       | "deed/1", 2 -> Mynos.sleep 8.                  (* busy: nobody else is taken meanwhile *)
       | "deed/1", 1 -> Mynos.send ch (Wire.to_string (Wire.result Wire.string Wire.string) (Ok (string_of_int !done_)))
       | _ -> ()
     with _ -> ());
    (try Mynos.free_channel ch with Mynos.Error _ -> ())
  done
