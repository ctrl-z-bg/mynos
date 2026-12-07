(* Pkgdb: what pkg (pkg.ml) and the Packages window (packages_window.ml)
   both read: where the packages live, the index, the installed ones
   (mynos-vcd, doc/decisions/packages.md; native packages:
   doc/decisions/binary-packages.md). *)

let default_url = "https://raw.githubusercontent.com/ctrl-z-bg/mynos-packages/main/"
let root = "/disk/pkg"
let bin = "/disk/bin"
let index_file = root ^ "/index.json"

exception Fail of string
let fail fmt = Printf.ksprintf (fun s -> raise (Fail s)) fmt

(* the repository: MYNOS_PKG_URL, else the first line of /disk/pkg/url
   (it holds for every program, the Packages window too), else GitHub *)
let base () =
  let slash u = if String.ends_with ~suffix:"/" u then u else u ^ "/" in
  match Sys.getenv_opt "MYNOS_PKG_URL" with
  | Some u when u <> "" -> slash u
  | _ ->
    match In_channel.with_open_bin (root ^ "/url") In_channel.input_line with
    | Some u when String.trim u <> "" -> slash (String.trim u)
    | _ | exception Sys_error _ -> default_url

let read path = In_channel.with_open_bin path In_channel.input_all
let write path s = Out_channel.with_open_bin path (fun oc -> output_string oc s)

(* {1 A download's progress} (mynos-iltn)

   pkg install, given MYNOS_PKG_PROGRESS=FILE (the Packages window does),
   writes into FILE "NAME RECEIVED TOTAL" as an archive comes, and
   removes it when the download ends. *)

let progress_env = "MYNOS_PKG_PROGRESS"

(* the package being downloaded, the bytes received, the total (0: not
   known); None if no download is going on, or FILE is being written *)
let read_progress file =
  match String.split_on_char ' ' (String.trim (read file)) with
  | [ name; got; total ] ->
    (match int_of_string_opt got, int_of_string_opt total with
     | Some g, Some t when name <> "" -> Some (name, g, t)
     | _ -> None)
  | _ -> None
  | exception Sys_error _ -> None

(* how much of [n] (100: percent; a bar's cells or pixels) [got] of
   [total] bytes is: in floating point, as got * n passes the i386's
   31-bit integers (mynos-o7ri: 10.4 MB * 100 was -95%) *)
let part got total n =
  if total <= 0 then n else int_of_float (float got *. float n /. float total)

let size_text n =
  if n < 1024 then Printf.sprintf "%d B" n
  else if n < 1024 * 1024 then Printf.sprintf "%d KB" ((n + 512) / 1024)
  else Printf.sprintf "%.1f MB" (float n /. 1048576.)

(* {1 The index} *)

type entry = {
  name : string;
  version : string;
  description : string;
  license : string;
  archive : string;       (* its path, from the repository's root, or (a
                             native package's) its URL *)
  size : int;
  hash : string;          (* BLAKE2b-256 of the archive, in hexadecimal *)
  mynos : string;         (* the MyNOS its bytecode was built on *)
  depends : string list;  (* the packages it needs, installed first *)
  programs : string list; (* its commands; none: a package of data *)
  native : bool;          (* programs for this processor (ELF), not bytecode *)
  compression : string;   (* "none", or "gzip": a .tar.gz *)
  category : string;      (* one of the index's categories; "": none said *)
}

(* the processor this MyNOS runs on: "i386", "x86_64", "aarch64" *)
let machine () = Machine.name ()

(* an optional list of strings: [] when the field is not there *)
let strings k v =
  match Json.member k v with
  | Json.Null -> []
  | l -> Json.(to_list l |> List.map to_string_value)

(* The index: format 1 (index.json, bytecode packages, which the pkgs of
   MyNOS 1.0 read), or 2 (index-2.json: those, and native packages, with
   an archive for each processor: {"url", "size", "blake2b-256",
   "compression"}). A native package with no archive for this processor
   is left out; one with an archive here takes the place of a bytecode
   package of the same name (an emulator compiled for the Raspberry Pis
   only, its bytecode for the other processors). *)
let entries text =
  try
    let open Json in
    let v = of_string text in
    let format = member "format" v |> to_int in
    if format <> 1 && format <> 2 then fail "index: a format this pkg does not know";
    member "packages" v |> to_list |> List.filter_map (fun p ->
        let s k = member k p |> to_string_value in
        let so k = match member k p with Null -> "" | x -> to_string_value x in
        let base = { name = s "name"; version = s "version"; description = s "description";
                     license = so "license"; archive = ""; size = 0; hash = ""; mynos = so "mynos";
                     depends = strings "depends" p; programs = strings "programs" p;
                     native = false; compression = "none"; category = so "category" } in
        match member "kind" p with
        | String "native" when format = 2 ->
          (match (match member "archives" p with
               | Object _ as a -> member (machine ()) a | _ -> Null) with
           | Object _ as a ->
             let s k = member k a |> to_string_value in
             Some { base with archive = s "url"; size = member "size" a |> to_int;
                              hash = s "blake2b-256"; native = true;
                              compression = (match member "compression" a with
                                  | Null -> "none" | c -> to_string_value c) }
           | _ -> None)
        (* (bytecode that needs a wider int than this MyNOS's: left out,
           as a native package with no archive here; unless its sources
           have variants for each word size: then compiled here) *)
        | Null | String "bytecode" when (match member "word_size" p with
            | Null -> false | w -> to_int w > Sys.word_size) && strings "variants" p = [] -> None
        | Null | String "bytecode" ->
          Some { base with archive = s "archive"; size = member "size" p |> to_int;
                           hash = s "blake2b-256" }
        | _ -> None)
    |> fun es ->
    let natives = List.filter_map (fun e -> if e.native then Some e.name else None) es in
    List.filter (fun e -> e.native || not (List.mem e.name natives)) es
  with Json.Error m -> fail "index: %s" m

(* {1 Categories} (mynos-944j)

   The index's "categories": the list, in its order, each a name (a
   package's "category") and a title; a category may have no package yet.
   An index without them (before mynos-944j) has none; a package's
   category the list lacks is a category of its own, titled after its
   name; a package without one is in Other. MyNOS 1.0's pkg reads
   neither: the index's format is still 1 (or 2). *)

type category = { id : string; title : string }

let other = { id = "other"; title = "Other" }

let declared text =
  try
    let open Json in
    match member "categories" (of_string text) with
    | Array l -> List.filter_map (fun c ->
        match member "name" c, member "title" c with
        | String id, String title when id <> "" -> Some { id; title }
        | String id, _ when id <> "" -> Some { id; title = String.capitalize_ascii id }
        | _ -> None) l
    | _ -> []
  with Json.Error _ -> []

(* the categories of an index's text and its entries *)
let categories text es =
  let cs = declared text in
  let extra = List.sort_uniq compare (List.filter_map (fun e ->
      if e.category = "" || e.category = other.id
         || List.exists (fun c -> c.id = e.category) cs then None
      else Some e.category) es) in
  cs @ List.map (fun id -> { id; title = String.capitalize_ascii id }) extra

(* items by category, in the list's order, every category there (an
   empty one too); those of no category in it last, in Other *)
let group cs category_of items =
  let known c = List.exists (fun k -> k.id = c) cs in
  List.map (fun c -> (c, List.filter (fun x -> category_of x = c.id) items)) cs
  @ (match List.filter (fun x -> not (known (category_of x))) items with
      | [] -> []
      | xs -> [ (other, xs) ])

(* a category named by its name or its title, in any case *)
let find_category cs word =
  let w = String.lowercase_ascii word in
  List.find_opt (fun c -> String.lowercase_ascii c.id = w || String.lowercase_ascii c.title = w)
    (cs @ [ other ])

(* the installed version, and how it was installed *)
let installed name =
  match String.split_on_char '\n' (read (Printf.sprintf "%s/%s/installed" root name)) with
  | version :: how :: _ -> Some (version, how)
  | _ -> None
  | exception Sys_error _ -> None

(* whether an installed package's programs were compiled to native code
   here (pkg optimize: the installed file's fourth line) *)
let native name =
  match String.split_on_char '\n' (read (Printf.sprintf "%s/%s/installed" root name)) with
  | _ :: _ :: _ :: "native" :: _ -> true
  | _ -> false
  | exception Sys_error _ -> false

(* the hash of the archive installed ("" if it was not kept: installed
   before pkg kept it) *)
let installed_hash name =
  match String.split_on_char '\n' (read (Printf.sprintf "%s/%s/installed" root name)) with
  | _ :: _ :: h :: _ -> String.trim h
  | _ -> ""
  | exception Sys_error _ -> ""

(* the copy of the index on /disk, if there is one *)
let cached_index () =
  try entries (read index_file) with Fail _ | Sys_error _ -> []

(* its categories *)
let cached_categories () =
  try let text = read index_file in categories text (entries text)
  with Fail _ | Sys_error _ -> []

(* the packages installed, by name *)
let installed_names () =
  (try Array.to_list (Sys.readdir root) with Sys_error _ -> [])
  |> List.filter (fun n -> installed n <> None)
  |> List.sort compare

(* {1 An installed package's package.json} *)

type program = { file : string; sources : string list }

type manifest = {
  description : string;
  progs : program list;        (* in /disk/bin *)
  commands : string list;      (* scripts in /disk/bin that run the program *)
  libraries : string list;
  needs : string list;         (* "depends" *)
  run : string list;           (* the window to start, and its arguments *)
  doc : string option;         (* a file of the package: its documentation *)
  native_kind : bool;          (* "kind": "native" *)
  binaries : (string * string * string list * bool) list;
  (* a native package's commands: name, its program's path in the
     package, the arguments it is given first, and whether it is given
     the script's path too (a script /disk/bin/NAME runs it: "#!!PROGRAM
     ARGS", or "#!PROGRAM ARGS" for a program that tells its commands
     apart by their scripts' names, as zxspectrum and zx128) *)
  config : (string * string) list;
  (* files of the package copied, if not there yet, to a place on /disk
     where its programs look (a configuration): path in the package, place *)
  services : string list;
  (* its services: "PROGRAM ARGS" lines (PROGRAM in the package), started
     by init at each boot (/disk/pkg/services/NAME.rc), never as drivers *)
  on_install : string option;
  on_remove : string option;
  (* "scripts": {"install": FILE, "remove": FILE}, sh's, run by pkg once its
     files are in place, and before they go (doc/decisions/package-services.md) *)
  word_size : int option;
  (* "word_size": with variants, its bytecode's OCaml's (32, 64); without,
     the least it needs *)
  variants : string list;
  (* sources with one file for each word size (argb.ml: src/argb_32.ml and
     src/argb_64.ml): on a MyNOS of another word size than its bytecode's,
     its sources are compiled, each of these its own word size's (mynos-nqm5) *)
}

(* "programs", or (the first packages) one "program" and its "sources" *)
let manifest_of text =
  let open Json in
  let v = of_string text in
  let programs =
    match member "programs" v with
    | Null ->
      (match member "program" v with
       | Null -> []
       | p -> [ { file = to_string_value p; sources = strings "sources" v } ])
    | l -> List.map (fun p -> { file = member "program" p |> to_string_value;
                                sources = strings "sources" p }) (to_list l) in
  let run = match member "run" v with
    | Null -> (match programs with
        | [ p ] when member "programs" v = Null -> [ p.file ]   (* the first packages: windows *)
        | _ -> [])
    | String s -> [ s ]
    | l -> List.map to_string_value (to_list l) in
  let pairs k a b = match member k v with
    | Null -> []
    | l -> List.map (fun x -> (member a x |> to_string_value, member b x |> to_string_value))
             (to_list l) in
  let native_kind = member "kind" v = String "native" in
  let script k = match member "scripts" v with
    | Object _ as o -> (match member k o with Null -> None | f -> Some (to_string_value f))
    | _ -> None in
  { description = (match member "description" v with Null -> "" | d -> to_string_value d);
    progs = (if native_kind then [] else programs);
    commands = (if native_kind then [] else strings "commands" v);
    libraries = strings "libraries" v; needs = strings "depends" v; run;
    doc = (match member "doc" v with Null -> None | d -> Some (to_string_value d));
    native_kind;
    binaries = (match member "binaries" v with
        | Null -> []
        | l -> List.map (fun b -> (member "command" b |> to_string_value,
                                   member "file" b |> to_string_value,
                                   strings "args" b,
                                   member "script" b = Bool true)) (to_list l));
    config = pairs "config" "file" "to"; services = strings "services" v;
    on_install = script "install"; on_remove = script "remove";
    word_size = (match member "word_size" v with Null -> None | w -> Some (to_int w));
    variants = strings "variants" v }

(* an installed package's manifest; a native one's "run" names a program
   of the package: its path made absolute *)
let manifest name =
  try
    let m = manifest_of (read (Printf.sprintf "%s/%s/package.json" root name)) in
    if m.native_kind then
      Some { m with run = (match m.run with
          | p :: args when Filename.is_relative p ->
            Filename.concat (Filename.concat root name) p :: args
          | r -> r) }
    else Some m
  with Sys_error _ | Json.Error _ -> None

(* a program to start, as a package's "run" names it: in /disk/bin, or
   (a native package's) its absolute path *)
let program_path p = if Filename.is_relative p then Filename.concat bin p else p

(* installed because another package needs it, not asked for by name: the
   file "auto" beside "installed" *)
let auto_file name = Printf.sprintf "%s/%s/auto" root name
let auto name = Sys.file_exists (auto_file name)

(* the installed packages that need [name] *)
let needed_by name =
  List.filter (fun n ->
      match manifest n with Some m -> List.mem name m.needs | None -> false)
    (installed_names ())
