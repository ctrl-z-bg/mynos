(* Pkgdb: what pkg (pkg.ml) and the Packages window (packages_window.ml)
   both read (and the package imager, which links it: mynos-36y6.2):
   where the packages live, the index, the installed ones
   (mynos-vcd, doc/decisions/packages.md; native packages:
   doc/decisions/binary-packages.md). *)

let default_url = "https://raw.githubusercontent.com/ctrl-z-bg/mynos-packages/main/"
let root = "/usr/local/pkg"
let bin = "/usr/local/bin"
(* where pkgsrc's packages put their files (they were built for it: their
   paths are in their programs) *)
let prefix = "/usr/local"

(* the native Mynos library of the running system (its RAM disk's: the
   Mynos, Num and Graphics libraries, libmynosrt.a, libmynos.a), which pkg
   optimize compiles against before the compiler's own copies: those are
   as old as the ocamlopt package, the system's are as new as the packages
   built with it (mynos-m6di) *)
let native_lib = "/lib/ocaml-native"

(* MyNOS's native compiler, for pkg optimize: the package ocamlopt's
   (mynos-gbwv), else a card's or a disk's /usr/local/ocaml
   (make-sd-raspi.sh, toolchain-to-disk.sh) *)
let ocamlopt () =
  List.find_opt Sys.file_exists
    [ root ^ "/ocamlopt/bin/ocamlopt"; "/usr/local/ocaml/bin/ocamlopt" ]
let index_file = root ^ "/index.json"

exception Fail of string
let fail fmt = Printf.ksprintf (fun s -> raise (Fail s)) fmt

(* a card's own repository, the packages the imager put on it
   (tools/mynos-imager.sh, mynos-36y6): a folder of the disk, with an index
   and the archives as the web repository has them, and the list of those
   to install at the first boot (pkg boot) *)
let firstboot_dir = root ^ "/firstboot"
let firstboot_list = firstboot_dir ^ "/install"

(* the repository pkg boot reads at the first boot: that folder, whatever
   the others say *)
let base_override : string option ref = ref None

(* a repository on this machine: a folder, named by its path (pkg reads
   its files, no web server needed) *)
let local_repository url = String.length url > 0 && url.[0] = '/'

(* the repository: the first boot's folder; MYNOS_PKG_URL, else the first
   line of /usr/local/pkg/url (it holds for every program, the Packages
   window too), else GitHub. A URL, or a folder's path *)
let base () =
  let slash u = if String.ends_with ~suffix:"/" u then u else u ^ "/" in
  match !base_override with
  | Some u -> slash u
  | None ->
  match Sys.getenv_opt "MYNOS_PKG_URL" with
  | Some u when u <> "" -> slash u
  | _ ->
    match In_channel.with_open_bin (root ^ "/url") In_channel.input_line with
    | Some u when String.trim u <> "" -> slash (String.trim u)
    | _ | exception Sys_error _ -> default_url

(* BLAKE2b-256 by pieces (the standard Digest.BLAKE256's primitives, which
   it does not show): the archives' sums, as they come (pkg, and the
   imager's package, which links this file: mynos-36y6.2) *)
module Blake = struct
  type state
  external create : int -> string -> state = "caml_blake2_create"
  external update : state -> string -> int -> int -> unit = "caml_blake2_update"
  external final : state -> int -> string = "caml_blake2_final"
end

let read path = In_channel.with_open_bin path In_channel.input_all
let write path s = Save.with_open_bin path (fun oc -> output_string oc s)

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

(* {1 This MyNOS, and the native programs it runs} (mynos-dlno,
   doc/decisions/binary-packages.md)

   The system's native generation: the first MyNOS whose native programs
   run on this one. It changes only when the kernel stops running the
   programs built before (then every native package is built again), in
   the same commit; not at each release. The tools that build and publish
   the packages read this line (tools/pkg-generation.sh): keep its form.
   2.1: the hierarchy of mynos-ewyy.2 (/etc, /home/user, /var, /usr/local;
   no /disk): the packages built before name /disk, and 2.1 has its own
   index of packages built again (mynos-ewyy.10) *)
let generation = "2.1"

(* what this system has beyond its generation's first: a package built with it
   asks for it (MIN_MYNOS), and a system of the same generation without it, whose
   version says only how many commits it has, refuses the package and keeps the
   one it has. Raised when bytecode built here no longer starts there, or when a
   package cannot do without what is new here ("2.0.1+N" stops no system of 2.1:
   at_least).
   2.1.1: the users (mynos-t6ra: native 52, and the primitives over it)
   2.1.2: what gcc, make and Perl need of libmynos and pkg (mynos-7wqy.49, .51):
   ppoll's and pselect's masks, an empty path an error, packages' commands from
   any program, dirfd, a library loaded beside other threads, a server at the
   address it was bound to *)
let level = "2.1.2"

(* the index of its packages: index-1.0.json, index-2.0.json, index-2.1.json *)
let index_name = "index-" ^ generation ^ ".json"

(* a version's numbers, to compare: "1.0.1+977-next-f0de406a" (977 commits
   after 1.0.1) is [1; 0; 1; 977]; [] if it is not one *)
let version_numbers v =
  let upto c s = match String.index_opt s c with Some i -> String.sub s 0 i | None -> s in
  let v = upto '-' v in
  let release = upto '+' v in
  let commits =
    if release = v then Some 0
    else let n = String.length release + 1 in
      int_of_string_opt (String.sub v n (String.length v - n)) in
  match List.map int_of_string_opt (String.split_on_char '.' release), commits with
  | [ Some a; Some b ], Some n -> [ a; b; 0; n ]
  | [ Some a; Some b; Some c ], Some n -> [ a; b; c; n ]
  | _ -> []

(* whether this MyNOS is [v] or later: by its version, or by its
   generation (a build of 2.0 before its tag calls itself 1.0.1+N), or by its
   level *)
let at_least v =
  let have = List.fold_left max (version_numbers (Mynos.version ())) [ version_numbers generation; version_numbers level ] in
  match version_numbers v with [] -> false | want -> compare want have <= 0

(* why a package cannot run here, if it cannot: [gen], its native
   programs' generation (None: bytecode), [min], the oldest MyNOS it needs
   ("": any) *)
let refusal gen min =
  match gen with
  | Some g when g <> generation ->
    Some (if compare (version_numbers g) (version_numbers generation) > 0
          then Printf.sprintf "needs MyNOS %s or later (this is %s)"
              (if min = "" then g else min) (Mynos.version ())
          else Printf.sprintf "is native code for MyNOS %s, which MyNOS %s and later do not run"
              g generation)
  | _ when min <> "" && not (at_least min) ->
    Some (Printf.sprintf "needs MyNOS %s or later (this is %s)" min (Mynos.version ()))
  | _ -> None

(* {1 The index} *)

type entry = {
  name : string;
  version : string;       (* a port's: the version it was ported from *)
  revision : int;         (* a port's: MyNOS's changes to that version,
                             1, 2...; 0: none (mynos-pjz1) *)
  description : string;
  license : string;
  archive : string;       (* its path, from the repository's root, or (a
                             native package's) its URL *)
  size : int;
  room : int;             (* its files on the disk, in KB, at least; -1: the index
                             does not say *)
  links : int;            (* and what its links take where they are copies (FAT) *)
  hash : string;          (* BLAKE2b-256 of the archive, in hexadecimal *)
  mynos : string;         (* the MyNOS its bytecode was built on *)
  depends : string list;  (* the packages it needs, installed first *)
  programs : string list; (* its commands; none: a package of data *)
  native : bool;          (* programs for this processor (ELF), not bytecode *)
  pkgsrc : bool;          (* one of pkgsrc's binary packages (a .tgz with
                             its +CONTENTS), installed in the prefix,
                             /usr/local: mynos-7wqy.37 *)
  compression : string;   (* "none", or "gzip": a .tar.gz *)
  category : string;      (* one of the index's categories; "": none said *)
  pkgsrc_category : string;  (* a pkgsrc package's own category, the first
                             part of its PKGPATH ("lang"): shown in its
                             sheet, found by the search; "": none
                             (mynos-uu03) *)
  min_mynos : string;     (* the oldest MyNOS it runs on; "": none said *)
  refused : string option;   (* why it cannot run on this one *)
}

(* the processor this MyNOS runs on: "i386", "x86_64", "aarch64" *)
let machine () = Machine.name ()

(* a port's revision (mynos-pjz1): "revision", 0 when it is not there *)
let revision_of v = match Json.member "revision" v with
  | Json.Null -> 0
  | r -> Json.to_int r

(* a version as it is shown: a port's revision after its version, never
   in it ("6.5.2, MyNOS revision 1"): the version stays its authors' *)
let version_text v r =
  if r > 0 then Printf.sprintf "%s, MyNOS revision %d" v r else v

(* an optional list of strings: [] when the field is not there *)
let strings k v =
  match Json.member k v with
  | Json.Null -> []
  | l -> Json.(to_list l |> List.map to_string_value)

(* "depends" and, from "machine_depends", this machine's own: a package
   that needs another on one processor only (Euterpe's bytecode needs
   euterpe-hosts on the i386, where it carries no hosts of its own:
   mynos-dchy.34; on x86_64 and aarch64 its native package has them).
   An older pkg reads "depends" alone. *)
let depends_of v =
  strings "depends" v
  @ (match Json.member "machine_depends" v with
      | Json.Object _ as o -> strings (machine ()) o
      | _ -> [])

(* the generation an index, a native package of it or a package.json says *)
let made_for v = match Json.member "generation" v with
  | Json.Null -> "1.0" | g -> Json.to_string_value g

(* two packages' versions, the later the greater: their numbers and their
   words in turn, numbers as numbers (1.10 after 1.7; 0.74-3 after 0.74;
   2026.4.0 after 2026.4) *)
let compare_versions a b =
  let digit c = c >= '0' && c <= '9' in
  let parts s =
    let n = String.length s in
    let rec go i acc =
      if i >= n then List.rev acc
      else if digit s.[i] || (s.[i] >= 'a' && s.[i] <= 'z') || (s.[i] >= 'A' && s.[i] <= 'Z') then begin
        let j = ref i in
        let same c = if digit s.[i] then digit c else not (digit c || c = '.' || c = '-' || c = '+') in
        while !j < n && same s.[!j] do incr j done;
        let w = String.sub s i (!j - i) in
        go !j ((match int_of_string_opt ("0u" ^ w) with
            | Some k when digit s.[i] -> (k, "") | _ -> (-1, w)) :: acc)
      end else go (i + 1) acc in
    go 0 [] in
  compare (parts a) (parts b)

(* The index: format 1 (index.json, bytecode packages, which the pkgs of
   MyNOS 1.0 read), or 2 (index_name: those, and native packages, with
   an archive for each processor: {"url", "size", "blake2b-256",
   "compression"}). A native package with no archive for this processor
   is left out; one with an archive here takes the place of a bytecode
   package of the same name (an emulator compiled for the Raspberry Pis
   only, its bytecode for the other processors), unless it cannot run on
   this MyNOS and the bytecode can ([refused]: "generation", a native
   package's, 1.0 if it is not said; "min_mynos"), or is of an older
   version than the bytecode (the bytecode published since without it:
   mynos-i21l, a Pi given zxspectrum 1.8 when 1.14 was out; pkg-publish.sh
   refuses that now). *)
let entries text =
  try
    let open Json in
    let v = of_string text in
    let format = member "format" v |> to_int in
    if format <> 1 && format <> 2 then fail "index: a format this pkg does not know";
    member "packages" v |> to_list |> List.filter_map (fun p ->
        let s k = member k p |> to_string_value in
        let so k = match member k p with Null -> "" | x -> to_string_value x in
        let base = { name = s "name"; version = s "version"; revision = revision_of p; description = s "description";
                     license = so "license"; archive = ""; size = 0; room = -1; links = 0; hash = ""; mynos = so "mynos";
                     depends = depends_of p; programs = strings "programs" p;
                     native = false; pkgsrc = false; compression = "none"; category = so "category";
                     pkgsrc_category = so "pkgsrc_category";
                     min_mynos = so "min_mynos"; refused = refusal None (so "min_mynos") } in
        match member "kind" p with
        | String ("native" | "pkgsrc" as kind) when format = 2 ->
          (match (match member "archives" p with
               | Object _ as a -> member (machine ()) a | _ -> Null) with
           | Object _ as a ->
             let s k = member k a |> to_string_value in
             let kb k none = match member k a with Null -> none | n -> to_int n in
             Some { base with archive = s "url"; size = member "size" a |> to_int;
                              room = kb "installed" (-1); links = kb "links" 0;
                              hash = s "blake2b-256"; native = true; pkgsrc = kind = "pkgsrc";
                              refused = refusal (Some (made_for p)) base.min_mynos;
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
    let runs native name =
      List.exists (fun e -> e.native = native && e.name = name && e.refused = None) es
    and there native name = List.exists (fun e -> e.native = native && e.name = name) es in
    (* a native one that runs here and is not older than a bytecode one
       that runs: it takes the bytecode's place *)
    let wins n =
      n.native && n.refused = None
      && not (List.exists (fun b -> not b.native && b.name = n.name && b.refused = None
                                    && compare_versions b.version n.version > 0) es) in
    List.filter (fun e ->
        if e.native then wins e || not (runs false e.name)
        else not (there true e.name)
             || (e.refused = None && not (List.exists (fun n -> n.name = e.name && wins n) es))) es
  with Json.Error m -> fail "index: %s" m

(* whether an index is another generation's: the copy on /home/user of a system
   upgraded since. (Format 1, bytecode only, is every generation's.) *)
let foreign_index text =
  try
    let v = Json.of_string text in
    Json.(member "format" v |> to_int) <> 1 && made_for v <> generation
  with Json.Error _ -> false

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

(* the package is about WORD: in its name, its description, its
   category's name or title or pkgsrc's category (mynos-uu03), in any case
   (pkg search, the Packages window's search field, mynos-c332) *)
let about cs word e =
  let w = String.lowercase_ascii word in
  let has s =
    let s = String.lowercase_ascii s in
    let n = String.length w in
    let rec go i = i + n <= String.length s && (String.sub s i n = w || go (i + 1)) in
    go 0 in
  let title = match List.find_opt (fun c -> c.id = e.category) cs with
    | Some c -> c.id ^ " " ^ c.title | None -> e.category in
  has e.name || has e.description || has title || has e.pkgsrc_category

(* a category named by its name or its title, in any case *)
let find_category cs word =
  let w = String.lowercase_ascii word in
  List.find_opt (fun c -> String.lowercase_ascii c.id = w || String.lowercase_ascii c.title = w)
    (cs @ [ other ])

(* the installed version, and how it was installed *)
(* {1 pkgsrc's registry} (mynos-bn2u.2, doc/decisions/pkgsrc.md)

   pkgsrc's tools (pkg_info, pkg_add, pkgin) know the installed packages by
   pkgsrc's pkgdb: a folder for each, NAME-VERSION, with the package's own
   files (+CONTENTS, +COMMENT, +DESC, +BUILD_INFO...), +REQUIRED_BY (the
   installed packages that need it, one NAME-VERSION a line) and
   +INSTALLED_INFO ("automatic=yes": installed for another). pkg writes one
   for each of pkgsrc's packages it installs (its own record in root/NAME
   stays), and takes for installed those it finds without one of its own:
   pkg_add's. (pkgdb.byfile.db, the files' index pkg_add keeps, is not
   written: pkg_admin rebuild makes it.) *)

let pkgsrc_db = prefix ^ "/pkgdb"

(* NAME and VERSION of NAME-VERSION (a version has no "-") *)
let base_of full = match String.rindex_opt full '-' with
  | Some i when i > 0 -> String.sub full 0 i | _ -> full
let version_of full = match String.rindex_opt full '-' with
  | Some i -> String.sub full (i + 1) (String.length full - i - 1) | None -> ""

let record_path full f = Filename.concat (Filename.concat pkgsrc_db full) f

(* the records, NAME-VERSION *)
let records () =
  (try Array.to_list (Sys.readdir pkgsrc_db) with Sys_error _ -> [])
  |> List.filter (fun d -> Sys.file_exists (record_path d "+CONTENTS"))
  |> List.sort compare

(* the record of the package [name] *)
let record name = List.find_opt (fun f -> base_of f = name) (records ())

(* the record that is [name]'s, pkg's own pkgsrc package or pkg_add's alone:
   not when pkg has a package of that name of another kind (MyNOS's "lua",
   pkg_add's "lua" beside it: pkg's commands are its own package's) *)
let pkgsrc_record name =
  let own f = Sys.file_exists (Printf.sprintf "%s/%s/%s" root name f) in
  if own "+CONTENTS" || not (own "installed") then record name else None

(* the package a @pkgdep pattern names: "zlib>=1.2", "zlib-[0-9]*",
   "zlib-1.3{,nb[0-9]*}", "{a,b}>=1" (the first), as pkg-build-pkgsrc.sh *)
let dep_base p =
  let p = if String.length p > 0 && p.[0] = '{' then
      (match String.index_from_opt p 1 ',', String.index_from_opt p 1 '}' with
       | Some i, Some j -> String.sub p 1 (min i j - 1)
       | Some i, None | None, Some i -> String.sub p 1 (i - 1)
       | None, None -> p) else p in
  let p = match List.filter_map (String.index_opt p) [ '<'; '>'; '=' ] with
    | [] -> p | l -> String.sub p 0 (List.fold_left min max_int l) in
  match String.rindex_opt p '-' with
  | Some i when i + 1 < String.length p && (p.[i + 1] = '[' || (p.[i + 1] >= '0' && p.[i + 1] <= '9')) ->
    String.sub p 0 i
  | _ -> p

let nonblank_lines path =
  try List.filter (( <> ) "") (List.map String.trim (String.split_on_char '\n' (read path)))
  with Sys_error _ -> []
let set_lines path = function
  | [] -> (try Sys.remove path with Sys_error _ -> ())
  | ls -> write path (String.concat "\n" ls ^ "\n")

(* the packages a packing list needs, by name *)
let pkgdeps_of text =
  List.filter_map (fun l ->
      let l = String.trim l in
      if String.starts_with ~prefix:"@pkgdep " l
      then Some (dep_base (String.trim (String.sub l 8 (String.length l - 8)))) else None)
    (String.split_on_char '\n' text)
let record_deps full = try pkgdeps_of (read (record_path full "+CONTENTS")) with Sys_error _ -> []

(* who needed a record gone, kept beside them for the version that comes
   after it (pkg removes the old version before it installs the new one); a
   dot file, which pkgsrc's tools do not read as a package *)
let needers_file name = Filename.concat pkgsrc_db ("." ^ name ^ ".required_by")

(* the record of [name] gone, and its name from the +REQUIRED_BY of those it
   needs *)
let record_forget name =
  match record name with
  | None -> ()
  | Some full ->
    set_lines (needers_file name) (nonblank_lines (record_path full "+REQUIRED_BY"));
    List.iter (fun d ->
        match record d with
        | Some df -> let p = record_path df "+REQUIRED_BY" in
          set_lines p (List.filter (( <> ) full) (nonblank_lines p))
        | None -> ()) (record_deps full);
    let dir = Filename.concat pkgsrc_db full in
    Array.iter (fun f -> try Sys.remove (Filename.concat dir f) with Sys_error _ -> ())
      (try Sys.readdir dir with Sys_error _ -> [||]);
    (try Sys.rmdir dir with Sys_error _ -> ())

(* the record of [name], which pkg has just installed: its own files, read
   from [from] (root/NAME); who needs it, the records whose packing lists
   name it; it, in the +REQUIRED_BY of those it needs *)
let record_write ~from ~auto name =
  (* (who needs it: the record of before says, at an upgrade, kept by
     record_forget; a package new here is needed by none yet) *)
  record_forget name;
  let needers = List.filter (fun r -> Sys.file_exists (record_path r "+CONTENTS"))
      (nonblank_lines (needers_file name)) in
  set_lines (needers_file name) [];
  let contents = read (Filename.concat from "+CONTENTS") in
  let full =
    match List.find_opt (String.starts_with ~prefix:"@name ") (List.map String.trim (String.split_on_char '\n' contents)) with
    | Some l -> String.trim (String.sub l 6 (String.length l - 6))
    | None -> fail "%s: its +CONTENTS has no @name" name in
  if base_of full <> name then fail "%s: its +CONTENTS names %s" name full;
  let dir = Filename.concat pkgsrc_db full in
  (try Sys.mkdir pkgsrc_db 0o755 with Sys_error _ -> ());
  (try Sys.mkdir dir 0o755 with Sys_error _ -> ());
  Array.iter (fun f ->
      if String.length f > 1 && f.[0] = '+' then
        write (Filename.concat dir f) (read (Filename.concat from f))) (Sys.readdir from);
  if auto then write (Filename.concat dir "+INSTALLED_INFO") "automatic=yes\n";
  set_lines (Filename.concat dir "+REQUIRED_BY") (List.filter (( <> ) full) needers);
  List.iter (fun d ->
      match record d with
      | Some df -> let p = record_path df "+REQUIRED_BY" in
        let ls = nonblank_lines p in
        if not (List.mem full ls) then set_lines p (ls @ [ full ])
      | None -> ()) (pkgdeps_of contents)

let installed name =
  match String.split_on_char '\n' (read (Printf.sprintf "%s/%s/installed" root name)) with
  | version :: how :: _ -> Some (version, how)
  | _ -> None
  | exception Sys_error _ ->
    (* (one of pkgsrc's installed by pkg_add: its record alone) *)
    match record name with
    | Some full -> Some (version_of full, "pkgsrc, by pkg_add")
    | None -> None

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

(* the copy of the index on /home/user, if there is one *)
let cached_index () =
  try entries (read index_file) with Fail _ | Sys_error _ -> []

(* its categories *)
let cached_categories () =
  try let text = read index_file in categories text (entries text)
  with Fail _ | Sys_error _ -> []

(* the packages installed, by name *)
let installed_names () =
  let own = (try Array.to_list (Sys.readdir root) with Sys_error _ -> [])
            |> List.filter (fun n -> installed n <> None) in
  List.sort_uniq compare (own @ List.map base_of (records ()))

(* {1 An installed package's package.json} *)

type program = { file : string; sources : string list }

type manifest = {
  description : string;
  progs : program list;        (* in /usr/local/bin *)
  commands : string list;      (* scripts in /usr/local/bin that run the program *)
  libraries : string list;
  needs : string list;         (* "depends" *)
  run : string list;           (* the window to start, and its arguments *)
  doc : string option;         (* a file of the package: its documentation *)
  revision : int;              (* a port's revision (mynos-pjz1): 0, none *)
  native_kind : bool;          (* "kind": "native" *)
  native_for : string;         (* ... its programs' generation *)
  binaries : (string * string * string list * bool) list;
  (* a native package's commands: name, its program's path in the
     package, the arguments it is given first, and whether it is given
     the script's path too (a script /usr/local/bin/NAME runs it: "#!!PROGRAM
     ARGS", or "#!PROGRAM ARGS" for a program that tells its commands
     apart by their scripts' names, as zxspectrum and zx128) *)
  config : (string * string) list;
  (* files of the package copied, if not there yet, to a place where its programs
     look (a configuration), in /etc or (/home/user/X, ~/X) the home of who
     installs: path in the package, place *)
  services : string list;
  (* its services: "PROGRAM ARGS" lines (PROGRAM in the package), started
     by init at each boot (/usr/local/pkg/services/NAME.rc), never as drivers *)
  manual_services : string list;
  (* its services off at boot unless turned on (/etc/services: service on
     NAME): "NAME PROGRAM ARGS" lines, as provides'
     (doc/decisions/service-management.md, 4; a field the pkgs before it do
     not read: they install the package without these services) *)
  provides : string list;
  (* the services it is a provider of: "NAME PROGRAM ARGS" lines (PROGRAM in
     the package), in the system's place (doc/decisions/service-providers.md) *)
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
    libraries = strings "libraries" v; needs = depends_of v; run;
    doc = (match member "doc" v with Null -> None | d -> Some (to_string_value d));
    revision = revision_of v;
    native_kind; native_for = made_for v;
    binaries = (match member "binaries" v with
        | Null -> []
        | l -> List.map (fun b -> (member "command" b |> to_string_value,
                                   member "file" b |> to_string_value,
                                   strings "args" b,
                                   member "script" b = Bool true)) (to_list l));
    config = pairs "config" "file" "to"; services = strings "services" v;
    provides = strings "provides" v; manual_services = strings "manual_services" v;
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

(* the generation of an installed package's native programs, if it is not
   this MyNOS's (the system was upgraded under them: they do not run): a
   native package's, or those pkg optimize made (the installed file's
   fifth line; 1.0 if it has none) *)
let outdated name =
  let gen = match manifest name with
    | Some m when m.native_kind -> Some m.native_for
    | _ when native name ->
      (match String.split_on_char '\n' (read (Printf.sprintf "%s/%s/installed" root name)) with
       | _ :: _ :: _ :: _ :: g :: _ when g <> "" -> Some g
       | _ -> Some "1.0"
       | exception Sys_error _ -> None)
    | _ -> None in
  match gen with Some g when g <> generation -> gen | _ -> None

(* {1 Services with more than one provider}
   (doc/decisions/service-providers.md) *)

(* a provider's name: its package, or the system's program *)
let provider (i : Supervisor.info) =
  if i.package <> "" then i.package
  else
    let f = Filename.basename (List.hd (String.split_on_char ' ' i.command)) in
    Option.value (Filename.chop_suffix_opt ~suffix:".byte" f) ~default:f

(* the services a package may provide: init.rc's provide lines *)
let providable () =
  match read "/sbin/init.rc" with
  | text -> List.filter_map (fun l ->
      match String.split_on_char ' ' l with "provide" :: n :: _ -> Some n | _ -> None)
      (String.split_on_char '\n' text)
  | exception Sys_error _ -> []

(* what a provider's state means, for the user *)
let provider_state = function
  | "running" -> "in use"
  | "next" -> "from the next boot"
  | "standby" -> "not in use"
  | s -> s

(* whether the index's [e] is an upgrade of the installed package of its
   name: a later version; the same one built again (another archive); any,
   if it is a native package whose programs do not run on this MyNOS. Not an
   older one: a package may be newer than the index (put on a card with the
   system; mynos-g7ft). Whether it runs here is e.refused's to say *)
let upgrades (e : entry) =
  match installed e.name with
  | None -> false
  | Some (v, _) ->
    (outdated e.name <> None && not (native e.name))
    || (match compare_versions e.version v with
        | 0 -> installed_hash e.name <> e.hash
        | c -> c > 0)

(* {1 Room} (mynos-k760) *)

(* what installing [name] puts on the disk: the packages it needs that are not
   there in the index's version, those needed first, then itself *)
let to_install index name =
  let rec go (seen, todo) name =
    if List.mem name seen then (seen, todo)
    else match List.find_opt (fun (e : entry) -> e.name = name) index with
      | None -> (name :: seen, todo)                  (* (pkg says so, installing) *)
      | Some e ->
        let there (d : entry) = match installed d.name with
          | Some (v, _) -> compare_versions v d.version >= 0 && outdated d.name = None
          | None -> false in
        let needs = List.filter (fun n -> match List.find_opt (fun (d : entry) -> d.name = n) index with
            | Some d -> not (there d) | None -> false) e.depends in
        let seen, todo = List.fold_left go (name :: seen, todo) needs in
        (seen, e :: todo) in
  List.rev (snd (go ([], []) name))

(* the room those take, in KB, and whether all of them say it. It is never more
   than they do take: one that does not say it takes its archive's size, about.
   [copies]: the disk has no links, FAT *)
let room_of ~copies es =
  List.fold_left (fun (kb, known) (e : entry) ->
      if e.room >= 0 then (kb + e.room + (if copies then e.links else 0), known)
      else (kb + e.size / 1024 * 9 / 10, false)) (0, true) es

(* the space free on the disk of a folder, in KB; none said: None *)
let free_kb dir =
  match
    let service, _, _ = Mount.call (Mount.Resolve dir) in
    Fs.call (Fs.connect service) Fs.Space
  with
  | _, free -> Some free
  | exception _ -> None

(* whether links are copies there *)
let copies_links dir = match Mount.call (Mount.Resolve dir) with
  | service, _, _ -> String.starts_with ~prefix:"fatfs" service
  | exception _ -> false

let kb_text kb = if kb < 1024 then Printf.sprintf "%d KB" kb else Printf.sprintf "%.0f MB" (float kb /. 1024.)

(* a program to start, as a package's "run" names it: in /usr/local/bin, or
   (a native package's) its absolute path *)
let program_path p = if Filename.is_relative p then Filename.concat bin p else p

(* installed because another package needs it, not asked for by name: the
   file "auto" beside "installed" *)
let auto_file name = Printf.sprintf "%s/%s/auto" root name
(* (one of pkgsrc's: its record's +INSTALLED_INFO says it, as pkgin and
   pkg_admin read and change it, mynos-bn2u.2) *)
let auto name =
  match pkgsrc_record name with
  | Some full -> List.mem "automatic=yes" (nonblank_lines (record_path full "+INSTALLED_INFO"))
  | None -> Sys.file_exists (auto_file name)

(* the installed packages that need [name] *)
let needed_by name =
  let own = List.filter (fun n ->
      match manifest n with Some m -> List.mem name m.needs | None -> false)
      (installed_names ()) in
  (* (and those pkg_add installed, by its record's +REQUIRED_BY) *)
  let theirs = match pkgsrc_record name with
    | Some full -> List.filter_map (fun r ->
        if Sys.file_exists (record_path r "+CONTENTS") then Some (base_of r) else None)
        (nonblank_lines (record_path full "+REQUIRED_BY"))
    | None -> [] in
  own @ List.filter (fun n -> not (List.mem n own)) theirs
