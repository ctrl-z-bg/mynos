let () =
  let m = Mutex.create () and c = Condition.create () and turn = ref 0 in
  let l = List.init 3 (fun me -> Domain.spawn (fun () ->
      for _ = 1 to 500 do Mutex.lock m; while !turn <> me do Condition.wait c m done; turn := (me + 1) mod 3; Condition.broadcast c; Mutex.unlock m done)) in
  List.iter Domain.join l
