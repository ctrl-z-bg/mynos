(* ask.byte SERVICE PROTOCOL CASE [TEXT] [N]: a request with one string, or none, to a
   service, whatever it is (tests/ipc/pyoffer.py: services offered from Linux): "ask: ok
   ANSWER", "ask: error WHY", "ask: broken". N: that many at once, each on a channel
   of its own, all sent before any answer is read, from the last: how many were answered,
   told that it is busy, or found their channel closed *)
let () =
  let a = Sys.argv in
  let w = Wire.writer () in
  Wire.write w Wire.string a.(2);
  Wire.write w Wire.int (int_of_string a.(3));
  if Array.length a > 4 then Wire.write w Wire.string a.(4);
  let n = if Array.length a > 5 then int_of_string a.(5) else 1 in
  let port = try Mynos.lookup a.(1) with Mynos.Error _ -> print_endline "ask: no such name"; exit 1 in
  (* (a send waits until it is taken; one that nobody takes ends with the channel) *)
  let chans = List.init n (fun _ ->
      let c = Mynos.connect port in
      (try Mynos.send c (Wire.contents w) with Mynos.Error _ -> ());
      c) in
  let read c = match Wire.of_string (Wire.result Wire.string Wire.string) (Mynos.recv c) with
    | Ok s -> "ok " ^ s | Error e -> "error " ^ e | exception Mynos.Error _ -> "broken" in
  if n = 1 then print_endline ("ask: " ^ read (List.hd chans))
  else begin
    let r = List.map (fun c -> read c) (List.rev chans) in
    let count p = List.length (List.filter p r) in
    Printf.printf "ask: %d: %d ok, %d busy, %d closed\n%!" n (count (String.starts_with ~prefix:"ok"))
      (count (String.starts_with ~prefix:"error busy: ")) (count (( = ) "broken"));
    List.iter (fun c -> try Mynos.free_channel c with Mynos.Error _ -> ()) chans
  end
