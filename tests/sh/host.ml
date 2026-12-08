(* The shell's language on the host (tests/sh/run.sh): Syntax and Script
   with the host's programs, to compare with dash *)
open Script

let () =
  hooks.dollar <- Unix.getpid;
  hooks.program <- (fun ~background:_ args env io ->
      let fd_out = function
        | Out -> Unix.dup Unix.stdout
        | Err -> Unix.dup Unix.stderr
        | Path f -> Unix.openfile f.name [ O_WRONLY; O_APPEND; O_CREAT ] 0o644 in
      let inp = match io.inp with
        | Console -> Unix.dup Unix.stdin
        | File r ->
          let t = Lazy.force r.text in
          let f = hooks.temp () in
          Out_channel.with_open_bin f (fun c ->
              output_string c (String.sub t r.pos (String.length t - r.pos)));
          r.pos <- String.length t;
          let fd = Unix.openfile f [ O_RDONLY ] 0 in
          Sys.remove f; fd
        | Stream _ -> assert false in
      let out = fd_out io.out and err = fd_out io.err in
      let env = Hashtbl.fold (fun k v l -> if List.mem_assoc k env then l else (k, v) :: l) vars env in
      let env = Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env) in
      let st = match Unix.create_process_env (List.hd args) (Array.of_list args) env inp out err with
        | pid -> (match snd (Unix.waitpid [] pid) with WEXITED n -> n | WSIGNALED _ | WSTOPPED _ -> 130)
        | exception Unix.Unix_error _ -> say_error io (List.hd args ^ ": command not found"); 127 in
      List.iter Unix.close [ inp; out; err ];
      st);
  hooks.builtin <- (function
      | "cd" -> Some (fun a _ -> Sys.chdir (match a with d :: _ -> d | [] -> get "HOME"); 0)
      | _ -> None);
  Array.iter (fun kv ->
      let i = String.index kv '=' in
      set (String.sub kv 0 i) (String.sub kv (i + 1) (String.length kv - i - 1)))
    (Unix.environment ());
  match Array.to_list Sys.argv with
  | _ :: f :: args ->
    positional := Array.of_list (f :: args);
    exit (run_to_end (In_channel.with_open_bin f In_channel.input_all))
  | _ -> prerr_endline "usage: host SCRIPT [ARGUMENT...]"; exit 2
