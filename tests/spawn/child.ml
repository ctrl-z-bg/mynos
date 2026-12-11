(* Started by init.byte (spawn.ml) through Mynos.spawn: prints its
   arguments and ends with an exit code the parent checks. *)

let () =
  let args = Array.to_list Sys.argv |> List.tl |> List.filteri (fun i _ -> i < 8) |> String.concat " " in
  Printf.printf "spawn child %d (parent %d): args [%s]\n%!"
    (Mynos.getpid ()) (Mynos.stats ()).Mynos.ppid args;
  match Sys.argv with
  (* many arguments, a long variable: the code says whether they came whole *)
  | a when Array.length a > 2 && a.(1) = "sum" ->
    let n = Array.length a - 2 in
    let ok = ref (int_of_string a.(2) = n - 1) in
    for i = 3 to n + 1 do if a.(i) <> "argument " ^ string_of_int i then ok := false done;
    (match Sys.getenv_opt "LONG" with
     | Some v -> if v <> String.init (String.length v) (fun i -> Char.chr (97 + i mod 26)) then ok := false;
       exit (if !ok then String.length v / 1000 else 1)
     | None -> exit (if !ok then 9 else 1))
  | [| _; "crash" |] -> Mynos.send (-1) "" ; exit 0  (* an error *)
  | [| _; code |] -> exit (int_of_string code)
  | _ -> exit 3
