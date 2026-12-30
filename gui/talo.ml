(* Talo: open the hood of a window (mynos-mnd8). Gui.run starts it at a
   Ctrl-Alt-click with a file that says which program, which point, and the
   addresses of the calls that drew it. Talo builds the program's source with
   debug information, reads the lines of those addresses, shows them, opens
   one in Studio (ide/1); Try it builds the changed source and puts its
   window in the old one's place: the old one stays if it does not compile, or
   ends at once.

   The sources of the system's programs: /share/src, talo.txt says which
   files make which program. What is changed is a copy, in ~/talo/PROGRAM. *)

module I = Ide_proto.I

let ( // ) = Filename.concat
let sources = "/share/src"
let read file = In_channel.with_open_bin file In_channel.input_all
let lines s = String.split_on_char '\n' s
let words s = List.filter (( <> ) "") (String.split_on_char ' ' s)
let rec folder d = if not (Sys.file_exists d) then begin folder (Filename.dirname d); (try Sys.mkdir d 0o755 with Sys_error _ -> ()) end
let copy a b = let s = read a in Out_channel.with_open_bin b (fun oc -> output_string oc s)

(* ---- the report ---- *)

type report = {
  program : string; pid : int; title : string; known : int array;
  drawn : (string * int array) list }              (* the last drawn, seen, first *)

let report file =
  let ints l = Array.of_list (List.map int_of_string l) in
  let r = List.fold_left (fun r l ->
      let rest k = String.sub l k (String.length l - k) in
      match words l with
      | "program" :: _ -> { r with program = rest 8 }
      | [ "pid"; n ] -> { r with pid = int_of_string n }
      | "title" :: _ -> { r with title = rest 6 }
      | "known" :: a -> { r with known = ints a }
      | "drawn" :: what :: a -> { r with drawn = (what, ints a) :: r.drawn }
      | _ -> r) { program = ""; pid = 0; title = ""; known = [||]; drawn = [] } (lines (read file)) in
  (try Sys.remove file with Sys_error _ -> ());
  { r with drawn = List.rev r.drawn }

(* ---- the source and its build ---- *)

let name_of program = Filename.remove_extension (Filename.basename program)
let files_of name =
  match List.find_map (fun l -> match words l with n :: fs when n = name -> Some fs | _ -> None)
          (lines (read (sources // "talo.txt"))) with
  | Some fs -> fs
  | None -> failwith (name ^ ": its source is not on this system (/share/src)")

let home () = try Sys.getenv "HOME" with Not_found -> "/tmp"
let bench name = home () // "talo" // name

(* ocamlc -g on the files of [dir], into [out]: its messages, "" if none *)
let compile dir files out =
  let said = Printf.sprintf "/tmp/talo-said-%d" (Mynos.getpid ()) in
  Out_channel.with_open_bin said (fun _ -> ());
  let ours = [ "OCAMLLIB"; "MYNOS_STDOUT"; "MYNOS_STDERR" ] in
  let env = List.filter (fun kv -> not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv) ours))
      (Array.to_list (Mynos.environment ()))
            @ [ "OCAMLLIB=/lib/ocaml"; "MYNOS_STDOUT=" ^ said; "MYNOS_STDERR=" ^ said ] in
  (try Sys.remove out with Sys_error _ -> ());
  let argv = [ "ocamlrun"; "/bin/ocamlc.byte"; "-g"; "-use-prims"; "/lib/ocaml/primitives"; "-I"; dir;
               "mynos.cma"; "caps.cmo"; "display_buffers.cmo"; "-o"; out ] @ List.map (( // ) dir) files in
  let status = Mynos.wait (Mynos.spawn ~env:(Array.of_list env) "ocamlrun" (Array.of_list argv)) in
  let text = String.trim (read said) in
  (try Sys.remove said with Sys_error _ -> ());
  if status = Mynos.Exited 0 && Sys.file_exists out then Ok text
  else Error (if text = "" then "ocamlc ended with an error" else text)

(* the build with debug information of the program that runs: a changed one's
   was kept beside it, a system's is made here *)
let debug_of program name files =
  let beside = Filename.remove_extension program ^ ".debug" in
  if Sys.file_exists beside then beside
  else begin
    let out = Printf.sprintf "/tmp/talo-%s.debug" name in
    (* (in a copy: ocamlc writes beside the source, and /share is read only) *)
    let dir = Printf.sprintf "/tmp/talo-src-%s" name in
    folder dir;
    List.iter (fun f -> copy (sources // f) (dir // f)) files;
    (match compile dir files out with Ok _ -> () | Error e -> failwith e);
    if Bytefile.section out "CODE" <> Bytefile.section program "CODE" then
      failwith (program ^ " was not built from the source in /share/src");
    out
  end

(* ---- from addresses to lines ---- *)

type step = { file : string; line : int; first : int; last : int; where : string }

(* an address is a word's, as OCaml shows it (half of it): two of them differ
   by half the bytes between them. [known] was called through three functions
   of the standard library (Gui.open_hood): the code begins, in that process,
   where all three are at their places. (One alone was not enough: a wrong
   beginning, by chance, gave more lines than the right one) *)
let through = [ "Stdlib__List.iter"; "Stdlib__Array.iter"; "Stdlib__List.fold_left" ]
let at events base a : Bytefile.event option = Hashtbl.find_opt events (2 * (a - base))

let beginning events r =
  let known = Array.to_list r.known in
  let places = Hashtbl.fold (fun p (e : Bytefile.event) l -> if e.defname = List.hd through then p :: l else l) events [] in
  let right base =
    let names = List.filter_map (fun a -> Option.map (fun e -> e.Bytefile.defname) (at events base a)) known in
    List.for_all (fun n -> List.mem n names) through in
  match List.find_opt right (List.concat_map (fun p -> List.map (fun a -> a - (p asr 1)) known) places) with
  | Some b -> b
  | None -> failwith "The program's addresses are not those of its source."

let steps events base addresses =
  List.filter_map (fun a ->
      Option.map (fun (e : Bytefile.event) ->
          { file = Filename.basename e.loc.first.pos_fname; line = e.loc.first.pos_lnum;
            first = e.loc.first.pos_cnum - e.loc.first.pos_bol;
            last = e.loc.last.pos_cnum - e.loc.first.pos_bol; where = e.defname }) (at events base a))
    (Array.to_list addresses)

(* ---- Studio ---- *)

let studio = "/usr/local/bin/studio.byte"
let studio_pid = ref 0
let alive pid = pid > 0 && (match Mynos.process_info pid with
    | Some i -> i.Mynos.alive | None -> false | exception Mynos.Error _ -> false)

let rec ide tries =
  match I.connect (Printf.sprintf "studio%d" !studio_pid) with
  | c -> c
  | exception Mynos.Error _ when tries > 0 && alive !studio_pid -> Mynos.sleep 0.25; ide (tries - 1)

let show_in_studio file line =
  if not (Sys.file_exists studio) then failwith "Studio is not installed: pkg install studio";
  if not (alive !studio_pid) then
    studio_pid := Mynos.spawn "ocamlrun" [| "ocamlrun"; studio; file |];
  let c = ide 60 in
  I.call c (Ide_proto.Open file);
  I.call c (Ide_proto.Goto (file, line))

(* ---- the window ---- *)

type state = {
  r : report; name : string; files : string list;
  mutable what : string;                  (* "a line", "text"... *)
  mutable found : step list;              (* the program's own, the nearest first *)
  mutable chosen : int;
  mutable said : string; mutable bad : bool;
  mutable busy : bool;
  mutable pid : int;                      (* the program that has the window now *)
}

(* (of what runs: a changed program's lines are its copy's) *)
let source_line st s =
  let dir = if Sys.file_exists (Filename.remove_extension st.r.program ^ ".debug")
    then Filename.dirname st.r.program else sources in
  match List.nth_opt (lines (read (dir // s.file))) (s.line - 1) with
  | Some l -> String.trim l | None -> "" | exception Sys_error _ -> ""

let ready st =
  let dir = bench st.name in
  folder dir;
  List.iter (fun f -> if not (Sys.file_exists (dir // f)) then copy (sources // f) (dir // f)) st.files;
  dir

let look st =
  let events = Bytefile.events (debug_of st.r.program st.name st.files) in
  let base = beginning events st.r in
  let mine a = List.filter (fun s -> List.mem s.file st.files) (steps events base a) in
  match List.find_map (fun (what, a) -> match mine a with [] -> None | l -> Some (what, l)) st.r.drawn with
  | Some (what, l) -> st.what <- what; st.found <- l; st.said <- ""
  | None -> st.said <- "Nothing of the program's own is drawn there (its background)."

let first_error text =
  List.find_map (fun l ->
      match Scanf.sscanf l "File %S, line %d" (fun f n -> f, n) with
      | r -> Some r
      | exception _ -> (match Scanf.sscanf l "File %S, lines %d" (fun f n -> f, n) with r -> Some r | exception _ -> None))
    (lines text)

(* the changed source in the old one's place *)
let try_it st =
  let dir = ready st in
  if alive !studio_pid then
    List.iter (fun f -> try I.call (ide 1) (Ide_proto.Save (dir // f)) with Ipc.Remote_error _ | Mynos.Error _ -> ()) st.files;
  let debug = dir // (st.name ^ ".new") and program = dir // (st.name ^ ".byte") in
  match compile dir st.files debug with
  | Error e ->
    (* the first error, without the code that ocamlc shows (Studio does) *)
    let rec message = function
      | l :: rest when String.starts_with ~prefix:"Error" l ->
        let rec more = function
          | m :: r when String.starts_with ~prefix:" " m -> String.trim m :: more r
          | _ -> [] in
        String.concat " " (l :: more rest)
      | _ :: rest -> message rest
      | [] -> e in
    let where = match first_error e with Some (f, n) -> Printf.sprintf "%s, line %d. " (Filename.basename f) n | None -> "" in
    let m = message (lines e) in
    let m = if String.length m > 280 then String.sub m 0 280 ^ "..." else m in
    st.bad <- true; st.said <- where ^ m ^ " The old window stays.";
    (match first_error e with
     | Some (f, n) when alive !studio_pid -> show_in_studio (dir // Filename.basename f) n
     | _ -> ())
  | Ok _ ->
    Bytefile.strip debug program;
    Sys.rename debug (dir // (st.name ^ ".debug"));
    let pid = Mynos.spawn "ocamlrun" [| "ocamlrun"; program |] in
    let t = Mynos.uptime () +. 2. in
    while Mynos.uptime () < t && alive pid do Mynos.sleep 0.1 done;
    if alive pid then begin
      if alive st.pid then Mynos.kill st.pid;
      st.pid <- pid; st.bad <- false;
      st.said <- "Changed: the new window has taken the old one's place."
    end else begin
      ignore (Mynos.wait pid);
      st.bad <- true; st.said <- "The new program ended at once. The old window stays."
    end

let original st =
  let pid = Mynos.spawn "ocamlrun" [| "ocamlrun"; "/bin" // (st.name ^ ".byte") |] in
  if alive st.pid then Mynos.kill st.pid;
  st.pid <- pid; st.bad <- false; st.said <- "The system's own again. Your copy stays in " ^ bench st.name

let () =
  let r = report Sys.argv.(1) in
  let st = { r; name = name_of r.program; files = []; what = ""; found = []; chosen = 0;
             said = "Reading the program..."; bad = false; busy = true; pid = r.pid } in
  let st = match files_of st.name with
    | files -> { st with files }
    | exception (Failure m | Sys_error m) -> { st with said = m; bad = true; busy = false } in
  let lock = Mutex.create () in
  let work f =
    Mutex.protect lock (fun () -> st.busy <- true);
    ignore (Domain.spawn (fun () ->
        (try f () with
         | Failure m | Sys_error m | Ipc.Remote_error (_, m) -> st.bad <- true; st.said <- m
         | e -> st.bad <- true; st.said <- Printexc.to_string e);
        Mutex.protect lock (fun () -> st.busy <- false))) in
  if st.files <> [] then work (fun () -> look st);
  let w = 600 in
  Gui.run ~title:("Talo: " ^ r.title) ~tick:0.2 w 400 () (fun ui () ->
      Gui.label ~bold:true ui 16 12
        (if st.found = [] then st.name else Printf.sprintf "%s: this %s is drawn by" st.name
             (match st.what with "fill" -> "surface" | s -> s));
      List.iteri (fun i s ->
          if i < 5 then begin
            let y = 38 + (i * 42) in
            if Gui.list_item ui 16 y (w - 32) ~selected:(i = st.chosen)
                (Printf.sprintf "%s%s, line %d   %s" (if i = 0 then "" else "called from ") s.file s.line s.where) then
              st.chosen <- i;
            ignore (Gui.text ~max:((w - 60) / Gfx.char_w) ui 32 (y + 20) (source_line st s) Gui.muted)
          end) st.found;
      ignore (Gui.paragraph ~colour:(if st.bad then 0xB03A2E else Gui.foreground) ui 16 256 (w - 32)
                (if st.busy && st.said = "" then "Working..." else st.said));
      if not st.busy && st.files <> [] then begin
        if st.found <> [] && Gui.button ui 16 358 150 "Open in Studio" then begin
          let s = List.nth st.found st.chosen in
          st.said <- "Studio is opening..."; st.bad <- false;
          work (fun () -> show_in_studio (ready st // s.file) s.line; st.said <- "Change it in Studio, then Try it.")
        end;
        if Gui.button ui 178 358 100 "Try it" then begin
          st.said <- "Compiling..."; st.bad <- false; work (fun () -> try_it st)
        end;
        if Gui.button ui 290 358 170 "The original again" then work (fun () -> original st)
      end)
