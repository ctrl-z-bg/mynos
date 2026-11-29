(* Building a file with the ocamlc inside MyNOS (/ocamlc.byte, on the RAM
   disk): the libraries chosen as the agent chooses them (Agent's
   ocamlc_libraries: mynos.cma, and unix, threads, str... when the code
   names them), its program beside it (NAME.byte), the compiler's messages
   read back, its errors made marks for the text. *)

type error = {
  line : int;            (* from 1 *)
  first : int;           (* bytes in the line; first = last: the whole line *)
  last : int;
  text : string;         (* "Error: ..." or "Warning ...", whole *)
  is_error : bool;
}

(* a game in Zeta (the zeta package): built by zt into a cartridge *)
let is_zeta file = Filename.check_suffix file ".zt"

let target file = Filename.remove_extension file ^ (if is_zeta file then ".rom" else ".byte")

(* zt, the zeta package's program, as its command zt starts it *)
let zt_program = "/disk/bin/zeta.byte"
let zt_argv args = "ocamlrun" :: zt_program :: "/disk/bin/zt" :: args

(* the compiler, as a process: its messages into [out]; [args] what it
   is asked (by default: build [file] beside it) *)
let rec spawn ?args file out =
  if is_zeta file && args = None then spawn_zt file out else
  let code = try In_channel.with_open_bin file In_channel.input_all with Sys_error _ -> "" in
  let dir = Filename.dirname file in
  let args = match args with Some a -> a | None -> [ "-o"; target file; file ] in
  let env = Array.of_list (
      List.filter (fun kv ->
          not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv)
                 [ "OCAMLLIB"; "MYNOS_STDOUT"; "MYNOS_STDERR"; "MYNOS_STDIN"; "MYNOS_CONSOLE" ]))
        (Array.to_list (Mynos.environment ()))
      @ [ "OCAMLLIB=/"; "MYNOS_STDOUT=" ^ out; "MYNOS_STDERR=" ^ out ]) in
  Out_channel.with_open_bin out (fun _ -> ());
  let argv = [ "ocamlrun"; "/ocamlc.byte"; "-use-prims"; "/primitives" ]
             @ Agent.ocamlc_libraries code
             @ [ "-I"; dir ] @ args in
  Mynos.spawn ~env "ocamlrun" (Array.of_list argv)

(* zt build FILE -o FILE.rom, its messages into [out]; the old cartridge
   removed first, so that a failure leaves none *)
and spawn_zt file out =
  if not (Sys.file_exists zt_program) then failwith "zt: pkg install zeta";
  (try Sys.remove (target file) with Sys_error _ -> ());
  let env = Array.of_list (
      List.filter (fun kv ->
          not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv)
                 [ "OCAMLLIB"; "MYNOS_STDOUT"; "MYNOS_STDERR"; "MYNOS_STDIN"; "MYNOS_CONSOLE" ]))
        (Array.to_list (Mynos.environment ()))
      @ [ "OCAMLLIB=/"; "MYNOS_STDOUT=" ^ out; "MYNOS_STDERR=" ^ out ]) in
  Out_channel.with_open_bin out (fun _ -> ());
  Mynos.spawn ~env "ocamlrun" (Array.of_list (zt_argv [ "build"; file; "-o"; target file ]))

(* a module's interface, as the compiler knows it from its .cmi (the
   system's, OCaml's, or one beside the files in [dir]): "include M"
   compiled with -i prints it. [Error] the compiler's message. *)
let interface ~dir m =
  let stem = Printf.sprintf "/tmp/studio%d_%s" (Mynos.getpid ()) (String.lowercase_ascii m) in
  let src = stem ^ ".ml" and out = stem ^ ".txt" in
  Out_channel.with_open_bin src (fun oc -> output_string oc ("include " ^ m ^ "\n"));
  let pid = spawn ~args:[ "-I"; dir; "-i"; src ] src out in
  let status = Mynos.wait pid in
  let text = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
  List.iter (fun f -> try Sys.remove f with Sys_error _ -> ()) [ src; out ];
  if status = Mynos.Exited 0 then Ok text else Error (String.trim text)

(* ocamlc's messages: a header (File "f", line L, characters A-B:, or
   lines L1-L2), the code shown, then the error or warning, until the
   next header *)
let rec parse file messages =
  if is_zeta file then parse_zt file messages else
  let lines = String.split_on_char '\n' messages in
  let header l =
    try
      Scanf.sscanf l "File %S, line %d, characters %d-%d:" (fun f n a b -> Some (f, n, a, b))
    with _ ->
      try Scanf.sscanf l "File %S, lines %d-%d, characters %d-%d:" (fun f n _ a _ -> Some (f, n, a, a))
      with _ ->
        try Scanf.sscanf l "File %S, line %d" (fun f n -> Some (f, n, 0, 0))
        with _ -> None in
  let same f = f = file || Filename.basename f = Filename.basename file in
  let rec go acc cur = function
    | [] -> List.rev (match cur with Some e -> e :: acc | None -> acc)
    | l :: rest ->
      match header l with
      | Some (f, n, a, b) ->
        let acc = match cur with Some e -> e :: acc | None -> acc in
        go acc (if same f then Some { line = n; first = a; last = b; text = ""; is_error = false }
                else None) rest
      | None ->
        (match cur with
         | Some e ->
           (* the code shown ("3 | let x"), and "^^^" under it, are skipped *)
           let t = String.trim l in
           let code = (try let i = String.index l '|' in
                         String.for_all (fun c -> c = ' ' || (c >= '0' && c <= '9'))
                           (String.sub l 0 i) && i > 0 with Not_found -> false)
                      || (t <> "" && String.for_all (fun c -> c = '^' || c = ' ' || c = '.') t) in
           if code || t = "" then go acc cur rest
           else
             (* one space where the compiler aligned ("Hint:   Did you mean") *)
             let t = String.concat " " (List.filter (( <> ) "") (String.split_on_char ' ' t)) in
             let text = if e.text = "" then t else e.text ^ " " ^ t in
             let is_error = e.is_error || String.starts_with ~prefix:"Error" t in
             go acc (Some { e with text; is_error }) rest
         | None -> go acc None rest) in
  go [] None lines

(* zt's messages: FILE:LINE: message (a line of the game), or FILE:
   message (the build's); each an error *)
and parse_zt file messages =
  List.filter_map (fun l ->
      match String.split_on_char ':' l with
      | f :: n :: rest when (f = file || Filename.basename f = Filename.basename file) && int_of_string_opt n <> None ->
        Some { line = int_of_string n; first = 0; last = 0; text = String.trim (String.concat ":" rest); is_error = true }
      | _ -> None) (String.split_on_char '\n' messages)

let marks errors =
  List.map (fun e -> { Textarea.mline = e.line; first = e.first; last = e.last; message = e.text })
    errors

(* compile and wait: the messages, and the errors in [file] *)
let run file =
  let out = Printf.sprintf "/tmp/studio-build-%d.txt" (Mynos.getpid ()) in
  let pid = spawn file out in
  ignore (Mynos.wait pid);
  let messages = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
  (String.trim messages, parse file messages)
