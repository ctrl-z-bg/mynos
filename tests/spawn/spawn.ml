(* Starting programs from OCaml: init.byte, loaded by ocamlrun from the RAM
   disk, starts child.byte through ocamlrun (also on the RAM disk) with
   Mynos.spawn and collects the exit status with Mynos.wait. *)

let check what ok =
  Printf.printf "spawn: %-36s %s (free pages %d)\n%!" what
    (if ok then "ok" else "FAIL") (Mynos.stats ()).Mynos.free_pages;
  ok

let run args = Mynos.spawn "ocamlrun" (Array.append [| "ocamlrun"; "child.byte" |] args)

let fails f = match f () with _ -> false | exception Mynos.Error _ -> true

let () =
  let ok = ref true in
  let ( &&& ) r b = r := !r && b in
  let pid = run [| "hello"; "world" |] in
  ok &&& check "spawn returns a new pid" (pid > Mynos.getpid ());
  ok &&& check "child exit code 3" (Mynos.wait pid = Mynos.Exited 3);
  let a = run [| "5" |] in
  let b = run [| "7" |] in
  let r1 = Mynos.wait_any () and r2 = Mynos.wait_any () in
  ok &&& check "wait_any collects both children"
    (List.sort compare [ r1; r2 ]
     = List.sort compare [ (a, Mynos.Exited 5); (b, Mynos.Exited 7) ]);
  ok &&& check "wait with no children left fails"
    (fails (fun () -> Mynos.wait_any ()));
  ok &&& check "spawn of a missing file fails"
    (fails (fun () -> Mynos.spawn "nothing" [| "nothing" |]));
  ok &&& check "spawn of a non-ELF file fails"
    (fails (fun () -> Mynos.spawn "child.byte" [| "child.byte" |]));
  let c = run [| "crash" |] in
  ok &&& check "an uncaught exception: exit code 2"
    (Mynos.wait c = Mynos.Exited 2);
  (* arguments and variables in more than a page (mynos-h71q): 5000
     arguments, a variable of 100,000 bytes, both whole; more than 256 KB
     refused, and nothing taken *)
  let many n = Array.append [| "sum"; string_of_int n |]
      (Array.init n (fun i -> "argument " ^ string_of_int (i + 3))) in
  let long n = [| "LONG=" ^ String.init n (fun i -> Char.chr (97 + i mod 26)) |] in
  let run_env env args =
    Mynos.spawn ~env "ocamlrun" (Array.append [| "ocamlrun"; "child.byte" |] args) in
  ok &&& check "5000 arguments" (Mynos.wait (run (many 5000)) = Mynos.Exited 9);
  ok &&& check "a variable of 100,000 bytes"
    (Mynos.wait (run_env (long 100_000) (many 1000)) = Mynos.Exited 100);
  (* every size around the pages' ends *)
  let sizes = ref true in
  for i = 0 to 40 do
    if Mynos.wait (run_env (long (8000 + 8 * i)) [| "sum"; "0" |]) <> Mynos.Exited 8 then sizes := false
  done;
  ok &&& check "sizes around a page's end" !sizes;
  (* (the strings made once, each call tried once before the count: this
     program's own memory is not what is counted) *)
  let free () = (Mynos.stats ()).Mynos.free_pages in
  let too_long = long 270_000 and too_many = many 20_000 and big = long 100_000 in
  let refuse n =
    let all = ref true in
    for _ = 1 to n do
      if not (fails (fun () -> run_env too_long [| "0" |]) && fails (fun () -> run too_many))
      then all := false
    done;
    !all in
  ok &&& check "more than 256 KB refused" (refuse 3);
  (* six times 200: what the system's own programs do meanwhile moves the
     count up and down; what is lost at each refusal would only go down *)
  let after = List.init 6 (fun _ -> ignore (refuse 200); free ()) in
  Printf.printf "spawn: free pages after each 200 refused: %s\n%!"
    (String.concat " " (List.map string_of_int after));
  let best l = List.fold_left max 0 l in
  ok &&& check "and nothing taken"
    (best (List.filteri (fun i _ -> i < 3) after) - best (List.filteri (fun i _ -> i >= 3) after) <= 8);
  (* processes give their memory back when they end (mynos-pg6). First
     let this program touch all of its minor heap (1 MB, whose pages are
     allocated on first use), so that only the children count. *)
  let free () = (Mynos.stats ()).Mynos.free_pages in
  for _ = 1 to 400_000 do ignore (Sys.opaque_identity (ref 0)) done;
  let runs n = for i = 1 to n do
      ignore (Mynos.wait (if i mod 2 = 0 then run [| "0" |] else run_env big [| "0" |])) done in
  (* (counted from after the first 60: a few pages are taken once, not at
     each run: 3 to 5, as the programs' size has it. Then the lowest of
     three counts against the lowest of the next three, 30 runs later: a
     page lost every ten runs would show) *)
  runs 60;
  let counts = List.init 6 (fun _ -> runs 10; free ()) in
  Printf.printf "spawn: free pages after each 10 runs: %s\n%!"
    (String.concat " " (List.map string_of_int counts));
  let least l = List.fold_left min max_int l in
  ok &&& check "runs give their memory back"
    (least (List.filteri (fun i _ -> i < 3) counts)
     - least (List.filteri (fun i _ -> i >= 3) counts) <= 2);
  print_endline (if !ok then "spawn: all checks passed" else "spawn: FAIL")
