(* Building a file with the ocamlc inside MyNOS (/bin/ocamlc.byte, on the RAM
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

let has_game_line text =
  List.exists (fun l -> String.starts_with ~prefix:"game " l || String.starts_with ~prefix:"game\t" l)
    (String.split_on_char '\n' text)

let read file = try In_channel.with_open_bin file In_channel.input_all with Sys_error _ -> ""

(* a game of several files (Zeta's SPEC A1): the file of its game line,
   for a file without one the folder's (if one only); built, run and
   tested for any of its files *)
let roots : (string, string) Hashtbl.t = Hashtbl.create 8
let lines : (string, string list) Hashtbl.t = Hashtbl.create 8

(* the window asks at every frame: the answers kept until a file is saved
   or built (forget) *)
(* (the window's domain and the service's, the agent's, both ask) *)
let cache_lock = Mutex.create ()
let forget () = Mutex.protect cache_lock (fun () -> Hashtbl.reset roots; Hashtbl.reset lines)

let rec zeta_root file =
  match Mutex.protect cache_lock (fun () -> Hashtbl.find_opt roots file) with
  | Some r -> r
  | None -> let r = find_root file in Mutex.protect cache_lock (fun () -> Hashtbl.replace roots file r); r

and find_root file =
  if has_game_line (read file) then file
  else
    let dir = Filename.dirname file in
    let games = (try Array.to_list (Sys.readdir dir) with Sys_error _ -> [])
                |> List.filter (fun n -> Filename.check_suffix n ".zt")
                |> List.map (Filename.concat dir)
                |> List.filter (fun f -> has_game_line (read f)) in
    match games with [ g ] -> g | _ -> file

(* a game's machines: those of its game line (game "X" for msx1, zx48),
   msx1 if it names none *)
let rec zeta_machines file =
  let root = zeta_root file in
  match Mutex.protect cache_lock (fun () -> Hashtbl.find_opt lines root) with
  | Some ms -> ms
  | None -> let ms = machines_of root in Mutex.protect cache_lock (fun () -> Hashtbl.replace lines root ms); ms

and machines_of root =
  let text = read root in
  let line = List.find_opt (fun l -> String.starts_with ~prefix:"game " (String.trim l))
      (String.split_on_char '\n' text) in
  let words = match line with
    | None -> []
    | Some l ->
      let l = match String.index_opt l '#' with Some i -> String.sub l 0 i | None -> l in
      (* after the name's closing quote, the word for *)
      let rest = match String.rindex_opt l '"' with
        | Some i -> String.sub l (i + 1) (String.length l - i - 1) | None -> "" in
      String.split_on_char ' ' (String.map (fun c -> if c = ',' || c = '\t' then ' ' else c) rest)
      |> List.filter (fun w -> List.mem w [ "msx1"; "msx2"; "zx48"; "zx128" ]) in
  if words = [] then [ "msx1" ] else words

(* the machine a build is for: [machine] if the game line names it, else
   the line's first *)
let zeta_machine ?(machine = "") file =
  let ms = zeta_machines file in
  if List.mem machine ms then machine else List.hd ms

(* what a build makes: NAME.byte; a game's image for its machine, named
   as zt names it (GAME.rom, GAME.z80; GAME-zx128.z80 when another
   machine of the game line makes a .z80 before it) *)
let target ?machine file =
  if not (is_zeta file) then Filename.remove_extension file ^ ".byte"
  else
    let m = zeta_machine ?machine file in
    let ext t = if String.starts_with ~prefix:"zx" t then ".z80" else ".rom" in
    let first = match List.find_opt (fun t -> ext t = ext m) (zeta_machines file) with
      | Some t -> t = m | None -> true in
    Filename.remove_extension (zeta_root file) ^ (if first then "" else "-" ^ m) ^ ext m

(* zt, the zeta package's program, as its command zt starts it *)
let zt_program = "/usr/local/bin/zeta.byte"
let zt_argv args = "ocamlrun" :: zt_program :: "/usr/local/bin/zt" :: args

(* the compiler, as a process: its messages into [out]; [args] what it
   is asked (by default: build [file] beside it) *)
let rec spawn ?args ?machine file out =
  if is_zeta file && args = None then spawn_zt ?machine file out else
  let code = try In_channel.with_open_bin file In_channel.input_all with Sys_error _ -> "" in
  let dir = Filename.dirname file in
  let args = match args with Some a -> a | None -> [ "-o"; target file; file ] in
  let env = Array.of_list (
      List.filter (fun kv ->
          not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv)
                 [ "OCAMLLIB"; "MYNOS_STDOUT"; "MYNOS_STDERR"; "MYNOS_STDIN"; "MYNOS_CONSOLE" ]))
        (Array.to_list (Mynos.environment ()))
      @ [ "OCAMLLIB=/lib/ocaml"; "MYNOS_STDOUT=" ^ out; "MYNOS_STDERR=" ^ out ]) in
  Out_channel.with_open_bin out (fun _ -> ());
  let argv = [ "ocamlrun"; "/bin/ocamlc.byte"; "-use-prims"; "/lib/ocaml/primitives" ]
             @ Agent.ocamlc_libraries code
             @ [ "-I"; dir ] @ args in
  Mynos.spawn ~env "ocamlrun" (Array.of_list argv)

(* zt build FILE --target M -o IMAGE, its messages into [out]; the old
   image removed first, so that a failure leaves none *)
and spawn_zt ?machine file out =
  if not (Sys.file_exists zt_program) then failwith "zt: pkg install zeta";
  let m = zeta_machine ?machine file and image = target ?machine file in
  (try Sys.remove image with Sys_error _ -> ());
  let env = Array.of_list (
      List.filter (fun kv ->
          not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv)
                 [ "OCAMLLIB"; "MYNOS_STDOUT"; "MYNOS_STDERR"; "MYNOS_STDIN"; "MYNOS_CONSOLE" ]))
        (Array.to_list (Mynos.environment ()))
      @ [ "OCAMLLIB=/lib/ocaml"; "MYNOS_STDOUT=" ^ out; "MYNOS_STDERR=" ^ out ]) in
  Out_channel.with_open_bin out (fun _ -> ());
  Mynos.spawn ~env "ocamlrun" (Array.of_list (zt_argv [ "build"; zeta_root file; "--target"; m; "-o"; image ]))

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
let run ?machine file =
  let out = Printf.sprintf "/tmp/studio-build-%d.txt" (Mynos.getpid ()) in
  let pid = spawn ?machine file out in
  ignore (Mynos.wait pid);
  let messages = try In_channel.with_open_bin out In_channel.input_all with Sys_error _ -> "" in
  (String.trim messages, parse file messages)
