(* pkg: MyNOS's package manager (mynos-vcd, doc/decisions/packages.md).

     pkg list                  the packages of the index, and which are installed
     pkg list -i               the installed packages only (without the network)
     pkg list -c CATEGORY      the packages of a category
     pkg categories            the categories, each with its packages
     pkg search WORD           the packages whose name, description or
                               category has WORD
     pkg info NAME             a package's description, version, licence, size
     pkg install [-s] NAME...  download (a bar shows the progress), check,
                               install in /usr/local/pkg/NAME, with the packages
                               it needs; its programs go to /usr/local/bin, on
                               sh's PATH
     pkg remove [-f] NAME...   uninstall, with the packages installed only
                               because NAME needed them; not one that
                               others need (-f: all the same)
     pkg optimize [-f] NAME... compile an installed package's programs to
                               native code here (the package ocamlopt's
                               compiler: pkg install ocamlopt; or a card's
                               /usr/local/ocaml); not again if it is
                               already (-f: again)
     pkg optimize -u NAME...   back to its bytecode
     pkg update                read the index again
     pkg upgrade               read it, install the newer versions it has
                               (or the same version built again)
     pkg check NAME            whether an installed package's native programs
                               are for this MyNOS; if not, it says so (sh
                               asks when one has crashed)
     pkg check [-o]            every installed package: bytecode, optimized
                               or native, and whether its native programs
                               are there and this MyNOS's (generation,
                               processor); -o: each bytecode or optimized one
                               also compiled, nothing installed: whether
                               pkg optimize would work with this ocamlopt
     pkg boot                  at the first boot of a card the imager made, the
                               packages it put on the card (/usr/local/pkg/firstboot);
                               pkg upgrade if /usr/local/pkg/autoupgrade is there
                               (init.rc; PKG=local tools/run-demo.sh)

   The index (index-1.0.json, else index.json) and the packages (tar
   archives) are files of a repository on the web, by default
   ctrl-z-bg/mynos-packages on GitHub; MYNOS_PKG_URL names another. A
   package holds its program as bytecode and its sources: the bytecode is
   installed when this MyNOS can run it (the same bytecode format, every
   primitive it needs in the runtime); otherwise, or with -s, the sources
   are compiled here by ocamlc. A native package (index-1.0.json; doc/
   decisions/binary-packages.md) holds programs for one processor, an
   archive for each, compressed (.tar.gz), by URL (a GitHub release's
   asset): its commands are scripts in /usr/local/bin ("#!!PROGRAM": sh runs
   the program with the command's arguments) that run them where they are, its configuration files are copied where its programs look (if
   not there yet). A package may have services, which init starts at each
   boot and supervises, and scripts of sh's, run when it is installed and
   removed (doc/decisions/package-services.md): pkg asks init to start,
   stop and restart them (Supervisor), a script through sh's service. The
   index and the installed packages are read by module Pkgdb, which the
   graphical session's Packages window shares. A package of pkgsrc's
   ("kind": "pkgsrc", mynos-7wqy.37) is native too: its files go into
   /usr/local, where they were built to be, its packing list into
   /usr/local/pkg/NAME ({1 pkgsrc's binary packages}, below). *)

open Pkgdb

(* what pkg says: on its output, or, at boot (pkg boot, started by init
   while sh shows its prompt), into the system's log (the Log window,
   log), a line each, so that the console keeps its prompt *)
let quiet = ref false

(* a removal whose files went but whose POST-DEINSTALL failed: pkg goes on,
   and ends with 1 (as pkg_delete; mynos-bn2u.3) *)
let late_error = ref false
(* pkg remove -f: a DEINSTALL that fails does not stop the removal *)
let forcing = ref false
let to_log s =
  List.iter (fun l -> if String.trim l <> "" then Mynos.log l) (String.split_on_char '\n' s)
(* (its terminal gone meanwhile: an ssh session whose sshd pkg restarted,
   mynos-prqf: the rest into the log, and pkg goes on) *)
let say fmt =
  Printf.ksprintf (fun s ->
      if not !quiet then
        (try print_string s; flush stdout with Sys_error _ -> quiet := true; to_log s)
      else to_log s) fmt
let say_line s = say "%s\n" s

(* {1 Files} *)

let rec mkdir_p d =
  if not (Sys.file_exists d) then begin
    mkdir_p (Filename.dirname d);
    Sys.mkdir d 0o755
  end

(* a file another program has open is removed all the same (fatfs, tmpfs:
   it goes on nameless until the last close, doc/decisions/loader.md). A
   system before that refuses, and packages are for both: tried again,
   for a second *)
let remove_file f =
  let rec go n =
    try Sys.remove f with Sys_error _ when n > 0 -> Mynos.sleep 0.1; go (n - 1) in
  go 10

let rec rm_rf p =
  (* (a symbolic link: it goes, what it leads to stays) *)
  let link = match (Unix.lstat p).Unix.st_kind with k -> k = Unix.S_LNK | exception Unix.Unix_error _ -> false in
  if not link && Sys.is_directory p then begin
    Array.iter (fun n -> rm_rf (Filename.concat p n)) (Sys.readdir p);
    Sys.rmdir p
  end else remove_file p

(* [src]'s contents at [path], whatever their size *)
let copy_file src path =
  In_channel.with_open_bin src (fun ic ->
      let size = Archive.piece_size in
      let piece = Bytes.create size in
      let rec fill n = match In_channel.input ic piece n (size - n) with
        | 0 -> n
        | k -> fill (n + k) in
      Save.with_open_bin path (fun oc ->
          let rec go () = match fill 0 with
            | 0 -> ()
            | n -> output oc piece 0 n; go () in
          go ()))

(* {1 Archives on their way}

   An archive comes to a file, by pieces, in root/.part: /tmp is memory. It
   goes when its package is in place, or could not be; one left by a pkg
   that ended midway (killed, the power gone) goes at the next pkg install,
   or at the next boot (pkg boot). A pkg that installs holds a lock on
   .part/lock, which ends with it: who gets it knows that nobody else is at
   work, and what is there is left over. (Two at once: the second does not
   get it, and leaves the first's alone.) *)
let part_dir = root ^ "/.part"
let part_lock = ref None

let clean_parts () =
  if !part_lock = None then
    let lock = part_dir ^ "/lock" in
    match Unix.openfile lock [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_CLOEXEC ] 0o600 with
    | exception Unix.Unix_error _ -> ()
    | fd ->
      match Unix.lockf fd Unix.F_TLOCK 0 with
      | () ->
        part_lock := Some fd;
        Array.iter (fun f -> if f <> "lock" then try Sys.remove (Filename.concat part_dir f) with Sys_error _ -> ())
          (try Sys.readdir part_dir with Sys_error _ -> [||])
      | exception Unix.Unix_error _ -> Unix.close fd

(* {1 The network} *)

(* A download's progress, as the body comes (mynos-iltn): on a console
   (pkg's output not redirected: no MYNOS_STDOUT), a bar redrawn in
   place, "\r" taking it back to its line's start; for the Packages
   window, "NAME RECEIVED TOTAL" in the file MYNOS_PKG_PROGRESS names,
   removed when the download ends. *)
let progress_file () =
  match Sys.getenv_opt progress_env with Some f when f <> "" -> Some f | _ -> None

let on_console () =
  not !quiet && (match Sys.getenv_opt "MYNOS_STDOUT" with Some s -> s = "" | None -> true)

let bar_cells = 30

let progress_line got total =
  let total = max total got in
  let filled = part got total bar_cells in
  (* the sizes padded: a shorter line ("1.3 MB" after "1012 KB") leaves
     nothing of the longer one *)
  Printf.sprintf "\r  [%s%s] %3d%%  %-20s"
    (String.make filled '=') (String.make (bar_cells - filled) ' ')
    (part got total 100)
    (size_text got ^ " of " ^ size_text total)

(* an archive the server no longer has (404): the index read is older
   than the server's, whose archives keep one generation *)
exception Gone

(* [url]'s body: an index *)
let download url =
  if local_repository url then try read url with Sys_error m -> fail "%s" m
  else match Http.request ~timeout:60000 url with
    | { Http.status = 200; body; _ } -> body
    | r -> fail "%s: %d %s" url r.Http.status r.reason
    | exception Http.Error m -> fail "%s: %s" url m

(* [url]'s body into [oc], by pieces, the progress of [name] ([size]
   expected) shown as it comes: its hash, taken as it comes too; an archive
   missing, Gone *)
let download_to oc ~name ~size url =
  let file = progress_file () and console = on_console () in
  let shown = ref (-1) and drawn = ref false in
  let report total got =
    let total' = max total got in
    let step = part got total' 100 in
    if step <> !shown then begin
      shown := step;
      if console then begin
        print_string (progress_line got total); flush stdout; drawn := true
      end;
      Option.iter (fun f ->
          try write f (Printf.sprintf "%s %d %d\n" name got total) with Sys_error _ -> ())
        file
    end in
  let came = ref 0 and unwritten = ref None and hash = Blake.create 32 "" in
  let stream status hs =
    if status <> 200 then None
    else begin
      (* the size the index says, else the server's *)
      let total = if size > 0 then size else
          match List.assoc_opt "content-length" hs with
          | Some l -> Option.value ~default:0 (int_of_string_opt (String.trim l))
          | None -> 0 in
      report total 0;
      Some (fun data ->
          (try output_string oc data with Sys_error m -> unwritten := Some m; raise (Sys_error m));
          Blake.update hash data 0 (String.length data);
          came := !came + String.length data; report total !came)
    end in
  let finish () =
    if !drawn then (print_string "\n"; flush stdout);
    Option.iter (fun f -> if Sys.file_exists f then try Sys.remove f with Sys_error _ -> ()) file in
  Fun.protect ~finally:finish (fun () ->
      match Http.request ~timeout:60000 ~stream url with
      | { Http.status = 200; truncated = true; _ } ->
        fail "%s: the connection ended after %d bytes" url !came
      | { Http.status = 200; _ } -> Digest.BLAKE256.to_hex (Blake.final hash 32)
      | { Http.status = 404; _ } -> raise Gone
      | r -> fail "%s: %d %s" url r.Http.status r.reason
      | exception Http.Error m -> fail "%s: %s" url (Option.value !unwritten ~default:m))

(* what [f] gives of the archive of [name], a file, and its hash: a card's
   own repository's (the imager's) where it is, the web's here meanwhile *)
let with_archive ~name ~size url f =
  if local_repository url then (if Sys.file_exists url then f url Digest.BLAKE256.(to_hex (file url)) else raise Gone)
  else begin
    mkdir_p part_dir;
    clean_parts ();
    (match free_kb part_dir with
     | Some free when free < size / 1024 ->
       fail "%s: no room for its archive: %s, the disk has %s free" name (size_text size) (size_text (free * 1024))
     | _ -> ());
    let part = Printf.sprintf "%s/%d.archive" part_dir (Mynos.getpid ()) in
    Fun.protect ~finally:(fun () -> try Sys.remove part with Sys_error _ -> ()) (fun () ->
        let hash =
          try Save.with_open_bin part (fun oc -> download_to oc ~name ~size url)
          with Sys_error m -> fail "%s: its archive cannot be written: %s" name m in
        f part hash)
  end

(* this generation's index (Pkgdb.index_name; format 2: native packages
   too), else index.json (format 1, bytecode only, what MyNOS 1.0's pkg
   reads): never another generation's *)
let update () =
  let url, text =
    let url2 = base () ^ index_name in
    if local_repository url2 then
      (match read url2 with
       | text -> url2, text
       | exception Sys_error _ -> let url = base () ^ "index.json" in url, download url)
    else
    match Http.get ~timeout:60000 url2 with
    | { Http.status = 200; body; _ } -> url2, body
    | { Http.status = 404; _ } -> let url = base () ^ "index.json" in url, download url
    | r -> fail "%s: %d %s" url2 r.Http.status r.reason
    | exception Http.Error m -> fail "%s: %s" url2 m in
  let n = List.length (entries text) in
  mkdir_p root;
  write index_file text;
  say "pkg: %d packages in the index (%s)\n%!" n url

let index () =
  if not (Sys.file_exists index_file) || foreign_index (read index_file) then update ();
  entries (read index_file)

let find name =
  match List.find_opt (fun e -> e.name = name) (index ()) with
  | Some e -> e
  | None -> fail "%s: no such package (pkg update reads the index again)" name

(* {1 Archives} (module Archive) *)

(* the size of the archive's tar, in KB: a gzip's last 4 bytes say it *)
let contents_kb (e : entry) archive =
  In_channel.with_open_bin archive (fun ic ->
      let size = In_channel.length ic in
      if e.compression <> "gzip" || size < 4L then Int64.to_int (Int64.div size 1024L)
      else begin
        In_channel.seek ic (Int64.sub size 4L);
        let b = really_input_string ic 4 in
        (Char.code b.[3] lsl 14) lor (Char.code b.[2] lsl 6) lor (Char.code b.[1] lsr 2)
      end)

(* read to its end before an older version goes: its paths inside it, whole,
   its CRC-32. (With none to lose it is read once, as it is put in place: what
   is wrong is found then, and what was put is taken away) *)
let look_through (e : entry) archive =
  try Archive.iter ~compression:e.compression archive (fun t _ -> ignore (Archive.parts t.name))
  with Archive.Bad m -> fail "%s: %s" e.archive m

(* room on the disk for what is in it, with what an older version leaves
   ([old], in KB, asked only if it counts); a tar's own headers (a tenth, at
   most, but for tiny files) not counted *)
let room_for (e : entry) archive ~old =
  let kb = contents_kb e archive in
  match free_kb root with
  | Some free when free < kb - kb / 10 && free + old () < kb - kb / 10 ->
    (* (an archive cut short says any size: that is what is wrong, then) *)
    look_through e archive;
    fail "%s: no room for it: %s, the disk has %s free" e.name (size_text (kb * 1024)) (size_text (free * 1024))
  | _ -> ()

(* a folder's files, in KB *)
let rec kb_of p =
  match Unix.lstat p with
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    Array.fold_left (fun n f -> n + kb_of (Filename.concat p f)) 0 (try Sys.readdir p with Sys_error _ -> [||])
  | { Unix.st_size; _ } -> st_size / 1024 + 1
  | exception Unix.Unix_error _ -> 0

(* what is run has its x, where files have modes (ext2: MyNOX's shell looks
   at it; mynos-t6ra.11) *)
let runs path = try Unix.chmod path 0o755 with Unix.Unix_error _ -> ()
let write_command path s = write path s; runs path

let unpack (e : entry) archive dir =
  Archive.iter ~compression:e.compression archive (fun t c ->
      let parts = Archive.parts t.name in
      let path = List.fold_left Filename.concat dir parts in
      match t.kind with
      | '5' -> mkdir_p path
      | '0' | '\000' when parts <> [] ->
        mkdir_p (Filename.dirname path);
        Save.with_open_bin path (Archive.copy c);
        if t.mode land 0o111 <> 0 then runs path
      | _ -> ())   (* links, devices: packages have none *)

(* {1 pkgsrc's binary packages} (mynos-7wqy.37, doc/decisions/pkgsrc.md)

   A .tgz as pkgsrc makes it (bsdtar: ustar, pax headers for long names):
   its +CONTENTS first, the packing list (pkg_create(1)): "@cwd PREFIX",
   then its files, relative to it; "@pkgdep PATTERN", "@comment", "@ignore"
   (the next line a file of its own, +BUILD_INFO...), "@dirrm", "@exec",
   "@unexec", "@mode"... Its files go into the prefix they were built for
   (/usr/local), its own (+CONTENTS, +INSTALL...) into root/NAME, kept to
   remove it; symbolic links (a library's names) and hard links (git's
   commands) made, else, where the disk has none (FAT), copies; the modes
   kept. Its install script is not run (MyNOS's sh is not POSIX's): what
   pkgsrc's would do for the files is read from it, "# FILE: PATH FLAGS
   EXAMPLE MODE" (CONF_FILES: an example copied where the program looks, if
   not there yet; removed with the package if still as it was) and "# DIR:
   PATH FLAGS" (made). *)

(* the packing list: its prefix, its files (relative to it), its
   @pkgdep patterns, how many @exec it has *)
type plist = { cwd : string; files : string list; pkgdeps : string list; execs : int }

let plist_of text =
  let lines = String.split_on_char '\n' text in
  let rec go cwd ignore acc = function
    | [] -> { acc with files = List.rev acc.files; pkgdeps = List.rev acc.pkgdeps }
    | l :: rest ->
      let l = String.trim l in
      let word w = String.starts_with ~prefix:(w ^ " ") l || l = w in
      let arg w = String.trim (String.sub l (String.length w) (String.length l - String.length w)) in
      if l = "" then go cwd ignore acc rest
      else if word "@cwd" then
        let c = arg "@cwd" in
        if acc.cwd <> "" && acc.cwd <> c then fail "+CONTENTS: two prefixes (%s, %s)" acc.cwd c;
        go c false { acc with cwd = c } rest
      else if word "@ignore" then go cwd true acc rest
      else if word "@pkgdep" then go cwd false { acc with pkgdeps = arg "@pkgdep" :: acc.pkgdeps } rest
      else if word "@exec" then go cwd false { acc with execs = acc.execs + 1 } rest
      else if l.[0] = '@' then go cwd false acc rest
      else if ignore then go cwd false acc rest
      else go cwd false { acc with files = l :: acc.files } rest in
  go "" false { cwd = ""; files = []; pkgdeps = []; execs = 0 } lines

(* its packing list: pkg's copy, else (pkg_add installed it) its record's
   in pkgsrc's registry (Pkgdb.record) *)
let pkgsrc_meta name =
  let own = Filename.concat (Filename.concat root name) "+CONTENTS" in
  match pkgsrc_record name with
  | Some full when not (Sys.file_exists own) -> record_path full "+CONTENTS"
  | _ -> own
let is_pkgsrc name = Sys.file_exists (pkgsrc_meta name)

(* the installed pkgsrc packages' files, pkg_add's too: path -> package.
   pkg_add's of a name pkg has a package of another kind of: "NAME
   (pkg_add)", so that neither goes over the other *)
let pkgsrc_owners () =
  let h = Hashtbl.create 1024 in
  let add n text =
    try let pl = plist_of text in
      List.iter (fun f -> Hashtbl.replace h (Filename.concat pl.cwd f) n) pl.files
    with Fail _ -> () in
  Array.iter (fun n ->
      let own = Filename.concat (Filename.concat root n) "+CONTENTS" in
      if Sys.file_exists own then (try add n (read own) with Sys_error _ -> ()))
    (try Sys.readdir root with Sys_error _ -> [||]);
  List.iter (fun full ->
      let n = base_of full in
      if not (Sys.file_exists (Filename.concat (Filename.concat root n) "+CONTENTS")) then
        let n = if pkgsrc_record n = None then n ^ " (pkg_add)" else n in
        try add n (read (record_path full "+CONTENTS")) with Sys_error _ -> ())
    (records ());
  h

(* a file of the prefix another package has: Fail, with its name.
   [native]: the commands of MyNOS's own packages, path -> package *)
let not_theirs name native pkgsrc path =
  match Hashtbl.find_opt pkgsrc path with
  | Some o when o <> name -> fail "%s: %s is %s's" name path o
  | _ ->
    match Hashtbl.find_opt native path with
    | Some o when o <> name -> fail "%s: %s is %s's" name path o
    | _ -> ()

(* its install script's "# FILE:" and "# DIR:" lines: (path, flags,
   example, mode), paths made absolute *)
let install_lines name kind =
  let abs p = if Filename.is_relative p then Filename.concat prefix p else p in
  match read (Filename.concat (Filename.concat root name) "+INSTALL") with
  | exception Sys_error _ -> []
  | text ->
    List.filter_map (fun l ->
        match String.split_on_char ' ' (String.trim l) |> List.filter (( <> ) "") with
        | "#" :: k :: path :: flags :: rest when k = kind ^ ":" ->
          let example = match rest with e :: _ when kind = "FILE" -> abs e | _ -> "" in
          let mode = match rest with
            | _ :: m :: _ when kind = "FILE" -> int_of_string_opt ("0o" ^ m)
            | m :: _ when kind = "DIR" -> int_of_string_opt ("0o" ^ m)
            | _ -> None in
          Some (abs path, flags, example, mode)
        | _ -> None) (String.split_on_char '\n' text)

(* a place a configuration may go: the prefix, /etc (not /etc/secrets), or
   /var, where pkgsrc's packages keep their state (pkgin's /var/db/pkgin,
   mynos-bn2u.3) *)
let config_place p =
  let ok = String.starts_with ~prefix:(prefix ^ "/") p
           || (String.starts_with ~prefix:"/etc/" p && not (String.starts_with ~prefix:"/etc/secrets/" p))
           || String.starts_with ~prefix:"/var/" p in
  if not ok || List.mem ".." (String.split_on_char '/' p) then
    fail "a configuration outside %s, /etc and /var: %s" prefix p

let chmod_ok path mode = try Unix.chmod path (mode land 0o7777) with Unix.Unix_error _ -> ()

(* what needs the archive alone, checked before anything of an older
   version goes: its packing list, its prefix, its files not another
   package's (a pkgsrc one's, or one of MyNOS's packages' commands: [native]) *)
type pkgsrc_archive = { plist : plist; listed : (string, unit) Hashtbl.t }

exception Contents of string

let pkgsrc_check (e : entry) archive native =
  let name = e.name in
  (* (its first entry, as pkgsrc makes them) *)
  let contents =
    match Archive.iter ~compression:e.compression archive (fun t c ->
        if t.name = "+CONTENTS" then raise_notrace (Contents (Archive.text c))) with
    | () -> fail "%s: no +CONTENTS: not one of pkgsrc's packages" name
    | exception Contents text -> text
    | exception Archive.Bad m -> fail "%s: %s" e.archive m in
  let pl = plist_of contents in
  if pl.cwd <> prefix then fail "%s: built for %s, not %s" name pl.cwd prefix;
  let listed = Hashtbl.create 256 in
  List.iter (fun f ->
      (try ignore (Archive.parts f) with Archive.Bad m -> fail "%s: %s" name m);
      Hashtbl.replace listed f ()) pl.files;
  let pkgsrc = pkgsrc_owners () in
  List.iter (fun f -> not_theirs name native pkgsrc (Filename.concat prefix f)) pl.files;
  { plist = pl; listed }

(* pkgsrc's install scripts run as pkg_add runs them, where /bin/sh is a
   POSIX one: MyNOX's, BusyBox's (mynos-bn2u.3); elsewhere their "# FILE:"
   and "# DIR:" lines are read instead (install_lines). "sh SCRIPT
   NAME-VERSION STAGE" in the package's folder, with pkg_add's PKG_PREFIX,
   PKG_METADATA_DIR and PKG_REFCOUNT_DBDIR; whether it ended with 0 (or
   did not run) *)
let posix_sh () = Sys.file_exists "/bin/busybox"

let pkgsrc_run name script stage =
  (* (pkg's copy of its files; pkg_add's record's, for one pkg_add installed) *)
  let dir =
    let own = Filename.concat root name in
    match pkgsrc_record name with
    | Some full when not (Sys.file_exists (Filename.concat own "+CONTENTS")) -> Filename.concat pkgsrc_db full
    | _ -> own in
  let path = Filename.concat dir script in
  if posix_sh () && Sys.file_exists path then begin
    let full = match List.find_map (fun l -> let l = String.trim l in
                  if String.starts_with ~prefix:"@name " l
                  then Some (String.trim (String.sub l 6 (String.length l - 6))) else None)
                  (String.split_on_char '\n' (read (Filename.concat dir "+CONTENTS"))) with
      | Some f -> f | None -> name
      | exception Sys_error _ -> name in
    let vars = [ "PKG_PREFIX", prefix; "PKG_METADATA_DIR", dir;
                 "PKG_REFCOUNT_DBDIR", pkgsrc_db ^ ".refcount" ] in
    let env = Array.of_list (
        List.filter (fun kv -> not (List.exists (fun (k, _) -> String.starts_with ~prefix:(k ^ "=") kv) vars))
          (Array.to_list (Mynos.environment ()))
        @ List.map (fun (k, v) -> k ^ "=" ^ v) vars) in
    let here = Sys.getcwd () in
    Sys.chdir dir;
    let status = Fun.protect ~finally:(fun () -> Sys.chdir here) (fun () ->
        Mynos.wait (Mynos.spawn ~env "/bin/sh" [| "/bin/sh"; path; full; stage |])) in
    status = Mynos.Exited 0
  end else true

(* the same, Fail if it fails *)
let pkgsrc_script name script stage =
  if not (pkgsrc_run name script stage) then fail "%s: its %s %s failed" name script stage

let install_pkgsrc (e : entry) archive { plist = pl; listed } =
  let name = e.name in
  let meta = Filename.concat root name in
  mkdir_p meta;
  let links = ref [] in
  (* (PRE-INSTALL once its own files are in meta: before the first other
     entry, or after the loop if there is none) *)
  let pre_done = ref false in
  let pre () = if not !pre_done then begin pre_done := true; pkgsrc_script name "+INSTALL" "PRE-INSTALL" end in
  Archive.iter ~compression:e.compression archive (fun t c ->
      let parts = Archive.parts t.name in
      match parts with
      | [ m ] when String.length m > 0 && m.[0] = '+' -> write (Filename.concat meta m) (Archive.text c)
      | [] -> ()
      | _ ->
        pre ();
        let rel = String.concat "/" parts in
        let path = Filename.concat prefix rel in
        (match t.kind with
         | '5' -> mkdir_p path
         | '0' | '\000' | '7' ->
           if not (Hashtbl.mem listed rel) then fail "%s: %s is not in its +CONTENTS" name rel;
           mkdir_p (Filename.dirname path);
           if Sys.file_exists path then remove_file path;
           Save.with_open_bin path (Archive.copy c);
           chmod_ok path t.mode
         | '1' | '2' ->
           if not (Hashtbl.mem listed rel) then fail "%s: %s is not in its +CONTENTS" name rel;
           links := (t, path) :: !links
         | _ -> ()));
  (* the links, the files there: a hard link to the archive's file, or a
     copy; a symbolic link, or (FAT has none) a copy of what it leads to *)
  List.iter (fun ((t : Archive.entry), path) ->
      mkdir_p (Filename.dirname path);
      (try if (Unix.lstat path).Unix.st_kind <> Unix.S_DIR then Unix.unlink path with Unix.Unix_error _ -> ());
      let copy_of src =
        if Sys.file_exists src && not (Sys.is_directory src) then begin
          copy_file src path;
          chmod_ok path (Unix.stat src).Unix.st_perm
        end in
      if t.kind = '1' then begin
        let src = Filename.concat prefix (String.concat "/" (Archive.parts t.link)) in
        try Unix.link src path with Unix.Unix_error _ -> copy_of src
      end else
        try Unix.symlink t.link path with Unix.Unix_error _ ->
          copy_of (if Filename.is_relative t.link
                   then Filename.concat (Filename.dirname path) t.link else t.link))
    (List.rev !links);
  pre ();
  if posix_sh () then pkgsrc_script name "+INSTALL" "POST-INSTALL"
  else begin
  (* what its install script would have done for its files *)
  List.iter (fun (d, flags, _, mode) ->
      if String.contains flags 'm' then begin
        config_place d; mkdir_p d; Option.iter (chmod_ok d) mode
      end) (install_lines name "DIR");
  List.iter (fun (f, flags, example, mode) ->
      if String.contains flags 'c' && example <> "" then begin
        config_place f;
        if not (Sys.file_exists f) && Sys.file_exists example then begin
          mkdir_p (Filename.dirname f);
          write f (read example);
          Option.iter (chmod_ok f) mode
        end
      end) (install_lines name "FILE")
  end;
  if pl.execs > 0 then
    say "pkg: %s: %d @exec command%s of its packing list not run\n%!" name pl.execs
      (if pl.execs = 1 then "" else "s")

(* pkgsrc's registry changed: its folder's time one second on, so that
   pkgin, which compares it with what it saw (to the nanosecond; ext2's are
   seconds), reads the installed packages again *)
let pkgdb_changed () =
  try let t = Unix.gettimeofday () +. 1. in Unix.utimes pkgsrc_db t t
  with Unix.Unix_error _ -> ()

(* its files gone: its configurations if still as their examples (the
   user's changes stay), its files, the folders they leave empty *)
let delete_pkgsrc ?(scripts = true) name =
  let meta = Filename.concat root name in
  (* (its DEINSTALL and POST-DEINSTALL where a POSIX sh is, not when what
     an installation stopped midway put is taken away: [scripts]) *)
  let run = scripts && posix_sh () in
  (* (DEINSTALL failing: nothing has gone, it stops, but with -f; as
     pkg_delete) *)
  if run && not (pkgsrc_run name "+DEINSTALL" "DEINSTALL") then begin
    if !forcing then say "pkg: %s: its +DEINSTALL DEINSTALL failed: removed all the same (-f)\n%!" name
    else fail "%s: its +DEINSTALL DEINSTALL failed: not removed (pkg remove -f %s: all the same)" name name
  end;
  (match plist_of (read (pkgsrc_meta name)) with
   | exception (Sys_error _ | Fail _) -> ()
   | pl ->
     if not run then List.iter (fun (f, flags, example, _) ->
         if String.contains flags 'c' && Sys.file_exists f && Sys.file_exists example
            && (try read f = read example with Sys_error _ -> false) then remove_file f)
       (install_lines name "FILE");
     let dirs = ref [] in
     List.iter (fun f ->
         let path = Filename.concat pl.cwd f in
         (match Unix.lstat path with
          | { Unix.st_kind = Unix.S_DIR; _ } -> ()
          | _ -> remove_file path
          | exception Unix.Unix_error _ -> ());
         dirs := Filename.dirname path :: !dirs) pl.files;
     (* (the deepest first; up to the prefix, never it) *)
     let rec up d =
       if String.starts_with ~prefix:(pl.cwd ^ "/") d then
         match Sys.readdir d with
         | [||] -> (try Sys.rmdir d; up (Filename.dirname d) with Sys_error _ -> ())
         | _ -> ()
         | exception Sys_error _ -> () in
     (* the folders its install script made, if empty now (as pkgsrc's) *)
     List.iter (fun (d, flags, _, _) -> if String.contains flags 'm' then dirs := d :: !dirs)
       (install_lines name "DIR");
     List.iter up (List.sort_uniq (fun a b -> compare (String.length b, b) (String.length a, a)) !dirs));
  (* (POST-DEINSTALL failing: its files are gone, the rest goes too; pkg
     ends with 1) *)
  if run && not (pkgsrc_run name "+DEINSTALL" "POST-DEINSTALL") then begin
    say "pkg: %s: its +DEINSTALL POST-DEINSTALL failed\n%!" name;
    late_error := true
  end;
  record_forget name;                   (* (pkgsrc's registry: mynos-bn2u.2) *)
  pkgdb_changed ();
  if Sys.file_exists meta then rm_rf meta

(* pkgsrc's registry against pkg's own records, at each pkg (mynos-bn2u.3):
   one of pkgsrc's packages pkg installed whose record in /usr/local/pkgdb
   is of another version was upgraded by pkg_add (pkgin upgrade): the record
   wins, pkg forgets its own (the package is pkg_add's from then on);
   without a record, it was taken away by pkg_delete (pkgin), if none of its
   files is there: pkg forgets it too; else it was installed by a pkg that
   kept no registry: its record is written *)
let reconcile_pkgsrc () =
  let changed = ref false in
  let at_name text =
    List.find_map (fun l -> let l = String.trim l in
                    if String.starts_with ~prefix:"@name " l
                    then Some (String.trim (String.sub l 6 (String.length l - 6))) else None)
      (String.split_on_char '\n' text) in
  Array.iter (fun n ->
      let dir = Filename.concat root n in
      let own = Filename.concat dir "+CONTENTS" in
      if Sys.file_exists own && Sys.file_exists (Filename.concat dir "installed") then
        match record n, (try at_name (read own) with Sys_error _ -> None) with
        | Some full, Some mine when full <> mine ->
          rm_rf dir;
          say "pkg: %s: now %s, upgraded by pkg_add (pkgin)\n%!" n full
        | _ -> ()) (try Sys.readdir root with Sys_error _ -> [||]);
  Array.iter (fun n ->
      let dir = Filename.concat root n in
      let own = Filename.concat dir "+CONTENTS" in
      if Sys.file_exists own && Sys.file_exists (Filename.concat dir "installed") && record n = None then
        match plist_of (read own) with
        | exception (Sys_error _ | Fail _) -> ()
        | pl ->
          changed := true;
          if pl.files = [] || List.exists (fun f -> Sys.file_exists (Filename.concat pl.cwd f)) pl.files
          then begin
            record_write ~from:dir ~auto:(Sys.file_exists (auto_file n)) n;
            (try Sys.remove (auto_file n) with Sys_error _ -> ())
          end else begin
            rm_rf dir;
            say "pkg: %s was removed by pkg_delete (pkgin): forgotten\n%!" n
          end)
    (try Sys.readdir root with Sys_error _ -> [||]);
  if !changed then pkgdb_changed ()

(* {1 Bytecode: can this MyNOS run it?} *)

(* A bytecode file ends with its sections' table: for each section a name
   of 4 bytes and a length of 4 (big-endian), then their number, then the
   magic number of its format, 12 bytes. The sections come before the
   table, in its order. *)
let trailer path =
  let s = read path in
  let n = String.length s in
  let be32 o = (Char.code s.[o] lsl 24) lor (Char.code s.[o + 1] lsl 16)
               lor (Char.code s.[o + 2] lsl 8) lor Char.code s.[o + 3] in
  if n < 16 then None
  else
    let k = be32 (n - 16) in
    let table = n - 16 - 8 * k in
    if k < 1 || k > 64 || table < 0 then None
    else
      let entries = List.init k (fun i ->
          (String.sub s (table + 8 * i) 4, be32 (table + 8 * i + 4))) in
      let total = List.fold_left (fun a (_, l) -> a + l) 0 entries in
      if total > table then None
      else
        let _, sections = List.fold_left (fun (pos, acc) (name, len) ->
            (pos + len, (name, String.sub s pos len) :: acc))
            (table - total, []) entries in
        Some (String.sub s (n - 12) 12, sections)

(* the magic number of a file, from its last 12 bytes only *)
let magic path =
  In_channel.with_open_bin path (fun ic ->
      let len = Int64.to_int (In_channel.length ic) in
      In_channel.seek ic (Int64.of_int (len - 12));
      really_input_string ic 12)

(* why this MyNOS cannot run a program's bytecode, if it cannot: another
   bytecode format, or primitives its runtime lacks (a program built on a
   newer MyNOS) *)
let incompatible program =
  match trailer program with
  | None -> Some "not bytecode"
  | Some (m, sections) ->
    if m <> magic "/bin/ocamlc.byte" then Some "another bytecode format"
    else match List.assoc_opt "PRIM" sections with
      | None -> None
      | Some prim ->
        let have = Hashtbl.create 1024 in
        List.iter (fun p -> Hashtbl.replace have p ())
          (String.split_on_char '\n' (read "/lib/ocaml/primitives"));
        match List.filter (fun p -> p <> "" && not (Hashtbl.mem have p))
                (String.split_on_char '\000' prim) with
        | [] -> None
        | missing ->
          let n = List.length missing in
          Some (Printf.sprintf "%d primitive%s this runtime lacks: %s%s" n
                  (if n = 1 then "" else "s")
                  (String.concat ", " (List.filteri (fun i _ -> i < 3) missing))
                  (if n > 3 then ", ..." else ""))

(* {1 Compiling from the sources} *)

let libraries names =
  List.fold_left (fun acc l ->
      let cmas = match l with
        | "unix" -> [ "unix.cma" ]
        | "threads" -> [ "unix.cma"; "threads.cma" ]
        | "str" -> [ "str.cma" ]
        | "num" | "nums" -> [ "nums.cma" ]
        | "graphics" -> [ "graphics.cma" ]
        | l -> fail "unknown library %s" l in
      acc @ List.filter (fun c -> not (List.mem c acc)) cmas) [] names

(* the sources with a file for each word size (a package's "variants"):
   this MyNOS's put in place, NAME_32.ml or NAME_64.ml as NAME.ml *)
let choose_variants dir variants =
  List.iter (fun v ->
      let f = Printf.sprintf "%s_%d%s" (Filename.remove_extension v) Sys.word_size (Filename.extension v) in
      match read (Filename.concat dir f) with
      | text -> write (Filename.concat dir v) text
      | exception Sys_error _ -> fail "%s: no %s among its sources" v f) variants

let compile dir sources libs target =
  let env = Array.of_list (
      List.filter (fun kv -> not (String.starts_with ~prefix:"OCAMLLIB=" kv))
        (Array.to_list (Mynos.environment ())) @ [ "OCAMLLIB=/lib/ocaml" ]) in
  let argv = [ "ocamlrun"; "/bin/ocamlc.byte"; "-use-prims"; "/lib/ocaml/primitives";
               "-noautolink"; "mynos.cma" ] @ libraries libs
             @ [ "-o"; target ] @ sources in
  let here = Sys.getcwd () in
  (* in the sources' directory: a module of the package's comes before a
     library's of the same name (2048 has a Gui, as mynos.cma has) *)
  Sys.chdir dir;
  let status =
    Fun.protect ~finally:(fun () -> Sys.chdir here) (fun () ->
        Mynos.wait (Mynos.spawn ~env "ocamlrun" (Array.of_list argv))) in
  Array.iter (fun f ->
      if Filename.check_suffix f ".cmo" || Filename.check_suffix f ".cmi" then
        Sys.remove (Filename.concat dir f)) (Sys.readdir dir);
  if status <> Mynos.Exited 0 then fail "ocamlc could not compile the sources"

(* why [installed name] is None: the installed file's error, or what it
   holds *)
let why_not_installed name =
  let f = Printf.sprintf "%s/%s/installed" root name in
  match read f with
  | s -> Printf.sprintf "%s holds %S" f s
  | exception Sys_error e -> e

(* {1 Native code: pkg optimize}

   A package's programs compiled from its sources (src/, as installed)
   by MyNOS's own native compiler (Pkgdb.ocamlopt: the package ocamlopt's,
   or a card's /usr/local/ocaml/bin/ocamlopt), into
   /usr/local/bin/PROG.opt beside PROG.byte, which stays: sh finds NAME, then
   NAME.opt, then NAME.byte, and the commands' scripts name the .opt. A
   program run so has the same arguments as its bytecode had, and the
   same directory, /usr/local/bin. *)


let native_file p =
  Option.value ~default:p.file (Filename.chop_suffix_opt ~suffix:".byte" p.file) ^ ".opt"

(* LIBRARIES as ocamlopt's directories and archives *)
let native_libraries names =
  let dirs, libs = List.fold_left (fun (ds, ls) l ->
      let d, x = match l with
        | "unix" -> [ "+unix" ], [ "unix.cmxa" ]
        | "threads" -> [ "+unix"; "+threads" ], [ "unix.cmxa"; "threads.cmxa" ]
        | "str" -> [ "+str" ], [ "str.cmxa" ]
        | "num" | "nums" -> [], [ "nums.cmxa" ]
        | "graphics" -> [], [ "graphics.cmxa" ]
        | l -> fail "unknown library %s" l in
      let add acc ys = acc @ List.filter (fun y -> not (List.mem y acc)) ys in
      (add ds d, add ls x)) ([], []) names in
  List.concat_map (fun d -> [ "-I"; d ]) dirs @ libs

(* linked in /tmp (quicker than on the disk), then copied to target *)
let compile_native dir sources libs target =
  let ocamlopt = match ocamlopt () with Some c -> c | None -> fail "no native compiler" in
  let tmp = Filename.concat "/tmp" ("pkg-" ^ Filename.basename target) in
  (* the system's own native library first (Pkgdb.native_lib): its -I is
     searched before the compiler's library for the .cmi and .cmx, and
     ocamlopt makes it a -L ahead of the compiler's c/ for libmynosrt.a and
     libmynos.a. A system without it (older than mynos-m6di): the
     compiler's copies, as before *)
  let system = if Sys.file_exists native_lib then [ "-I"; native_lib ] else [] in
  let argv = [ ocamlopt ] @ system @ [ "mynos.cmxa" ] @ native_libraries libs @ [ "-o"; tmp ] @ sources in
  let here = Sys.getcwd () in
  Sys.chdir dir;
  let status =
    Fun.protect ~finally:(fun () -> Sys.chdir here) (fun () ->
        Mynos.wait (Mynos.spawn ocamlopt (Array.of_list argv))) in
  Array.iter (fun f ->
      if List.exists (Filename.check_suffix f) [ ".cmi"; ".cmx"; ".cmo"; ".o" ] then
        Sys.remove (Filename.concat dir f)) (Sys.readdir dir);
  if status <> Mynos.Exited 0 then begin
    if Sys.file_exists tmp then remove_file tmp;
    fail "ocamlopt could not compile the sources%s"
      (if ocamlopt = root ^ "/ocamlopt/bin/ocamlopt" then ""
       else " (" ^ ocamlopt ^ ": perhaps another MyNOS's compiler; pkg install ocamlopt)")
  end;
  write target (read tmp);
  remove_file tmp

(* the installed file's fourth line: native or not; the fifth: the
   generation it was compiled for (Pkgdb.outdated) *)
let mark_native name on =
  let f = Printf.sprintf "%s/%s/installed" root name in
  let lines = List.filteri (fun i _ -> i < 3) (String.split_on_char '\n' (read f)) in
  let lines = lines @ List.init (3 - List.length lines) (fun _ -> "") in
  write f (String.concat "\n" (lines @ if on then [ "native"; generation; "" ] else [ "" ]))

(* the commands' scripts: the program they run *)
let point_commands m prog =
  List.iter (fun c -> write_command (Filename.concat bin c) (Printf.sprintf "#!%s\n" prog)) m.commands

(* optimized already: marked native for this generation (an install, an
   upgrade write the installed file again: the mark goes), every program's
   .opt there *)
let optimized name m =
  native name && outdated name = None && m.progs <> []
  && List.for_all (fun p -> Sys.file_exists (Filename.concat bin (native_file p))) m.progs

let optimize ?(force = false) name =
  if installed name = None then fail "%s: not installed (%s)" name (why_not_installed name);
  match manifest name with
  | Some m when not force && optimized name m ->
    say "pkg: %s: optimized already (pkg optimize -f %s compiles it again)\n%!" name name
  | _ ->
  if ocamlopt () = None then
    fail "no native compiler here: pkg install ocamlopt";
  let m = match manifest name with Some m -> m | None -> fail "%s: no package.json" name in
  if m.native_kind then fail "%s: its programs are native code already" name;
  if m.progs = [] then fail "%s: a package of data, nothing to compile" name;
  let dir = Filename.concat root name in
  choose_variants (Filename.concat dir "src") m.variants;
  List.iter (fun p ->
      say "pkg: %s: compiling %d files to native code (this takes a while)\n%!"
        (Filename.remove_extension p.file) (List.length p.sources);
      compile_native (Filename.concat dir "src") p.sources m.libraries
        (Filename.concat bin (native_file p))) m.progs;
  (match m.progs with
   | p :: _ -> point_commands m (Filename.concat bin (native_file p))
   | [] -> ());
  mark_native name true;
  say "pkg: %s optimized: %s\n%!" name
    (String.concat " " (List.map (fun p -> Filename.concat bin (native_file p)) m.progs))

let unoptimize name =
  if installed name = None then fail "%s: not installed (%s)" name (why_not_installed name);
  Option.iter (fun m ->
      List.iter (fun p ->
          let f = Filename.concat bin (native_file p) in
          if Sys.file_exists f then remove_file f) m.progs;
      match m.progs with
      | p :: _ -> point_commands m (Filename.concat bin p.file)
      | [] -> ()) (manifest name);
  mark_native name false;
  say "pkg: %s: its bytecode again\n%!" name

(* {1 The commands} *)

(* an installed package's files in /usr/local/bin, its native programs too *)
let bin_files m =
  List.map (fun p -> p.file) m.progs @ List.map native_file m.progs @ m.commands
  @ List.map (fun (c, _, _, _) -> c) m.binaries

let remove_programs m =
  List.iter (fun f ->
      let f = Filename.concat bin f in
      if Sys.file_exists f then remove_file f) (bin_files m)

(* the commands of MyNOS's own installed packages: path -> package *)
let native_owners () =
  let h = Hashtbl.create 64 in
  List.iter (fun n ->
      if not (is_pkgsrc n) then
        Option.iter (fun m -> List.iter (fun f -> Hashtbl.replace h (Filename.concat bin f) n) (bin_files m))
          (manifest n)) (installed_names ());
  h

(* a command of a package of MyNOS's about to be written: not a pkgsrc
   package's file ([pkgsrc]: path -> package), and a symbolic link there
   taken away, not written through. [made]: those of the package being
   installed, to take away if it cannot be *)
let made : string list ref = ref []

let claim_bin name pkgsrc path =
  not_theirs name (Hashtbl.create 1) pkgsrc path;
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_LNK; _ } -> Unix.unlink path; made := path :: !made
  | _ | exception Unix.Unix_error _ -> made := path :: !made

(* {1 Services}

   Those of a package are init's to start, stop and restart (Supervisor),
   each by its command line; /usr/local/pkg/services/NAME.rc names them, for
   init, at each boot and at a request. *)

let services_dir = root ^ "/services"
let services_file name = Printf.sprintf "%s/%s.rc" services_dir name

(* a path inside the package: relative, without ".." *)
let inside name what p =
  let parts = String.split_on_char '/' p in
  if p = "" || not (Filename.is_relative p) || List.mem ".." parts then
    fail "%s: %s: not a path inside the package: %s" name what p

(* a service's line, of a spec's SERVICES or of a .rc after its word:
   [manual] [-n NAME] PROGRAM ARGS (doc/decisions/service-management.md, 4):
   whether it is off at boot by default, its name ("": its program's), its
   command line *)
let service_spec l =
  let words = List.filter (( <> ) "") (String.split_on_char ' ' (String.trim l)) in
  let manual, words = match words with "manual" :: w -> (true, w) | w -> (false, w) in
  let named, argv = match words with "-n" :: n :: a -> (n, a) | a -> ("", a) in
  (manual, named, argv)

type service_line = { manual : bool; named : string; command : string }

(* an installed package's services, from its .rc *)
let service_lines name =
  match read (services_file name) with
  | text -> List.filter_map (fun l ->
      match String.index_opt l ' ' with
      | Some i when (let w = String.sub l 0 i in w = "start" || w = "manual") ->
        let _, named, argv = service_spec (String.sub l (i + 1) (String.length l - i - 1)) in
        Some { manual = String.sub l 0 i = "manual"; named; command = String.concat " " argv }
      | _ -> None) (String.split_on_char '\n' text)
  | exception Sys_error _ -> []

(* the services it is a provider of: each with its command line *)
let provider_lines name =
  match read (services_file name) with
  | text -> List.filter_map (fun l ->
      match String.split_on_char ' ' l with
      | "provide" :: n :: (_ :: _ as argv) -> Some (n, String.concat " " argv)
      | _ -> None) (String.split_on_char '\n' text)
  | exception Sys_error _ -> []

(* the provider chosen by hand (pkg use), which init reads *)
let choice_file service = Printf.sprintf "%s/%s.use" services_dir service
let choice service = try String.trim (read (choice_file service)) with Sys_error _ -> ""

let service_name { named; command; _ } =
  if named <> "" then named
  else
    let f = Filename.basename (List.hd (String.split_on_char ' ' command)) in
    Option.value (Filename.chop_suffix_opt ~suffix:".byte" f) ~default:f

(* [ask line]: init's answer, or why not *)
let ask_init ask line =
  match ask line with
  | infos -> Ok (infos : Supervisor.info list)
  | exception Ipc.Remote_error (_, m) -> Error m
  | exception (Mynos.Error (_, code)) -> Error ("init: " ^ Mynos.error_name code)

(* those of a package that goes, or whose files changed: [lines] and
   [provided], its .rc's as they were *)
let stop_lines name lines provided =
  List.iter (fun sl ->
      let l = sl.command in
      let running = match ask_init (fun _ -> Supervisor.list ()) l with
        | Ok infos -> List.exists (fun (i : Supervisor.info) -> i.command = l && i.pid <> 0) infos
        | Error _ -> false in
      match ask_init Supervisor.stop l with
      | Ok _ when running -> say "pkg: %s: service %s stopped\n%!" name (service_name sl)
      | _ -> ()) lines;
  (* a provider: the next one serves, the system's at last *)
  List.iter (fun (n, l) ->
      let running = List.find_opt (fun (i : Supervisor.info) -> i.name = n && i.pid <> 0) in
      let before = match ask_init (fun _ -> Supervisor.list ()) l with
        | Ok infos -> running infos | Error _ -> None in
      match ask_init Supervisor.stop l with
      | Ok infos when (match before with Some b -> b.package = name | None -> false) ->
        (match running infos with
         | Some i -> say "pkg: %s is provided by %s now\n%!" n (provider i)
         | None -> say "pkg: %s: no provider is running (log says why)\n%!" n)
      | _ -> ()) provided

let stop_services name = stop_lines name (service_lines name) (provider_lines name)

(* how a service is provided, after a change, as init answered *)
let say_provided service wanted infos =
  match List.find_opt (fun (i : Supervisor.info) -> provider i = wanted) infos with
  | Some { state = "running"; _ } -> say "pkg: %s is provided by %s now\n%!" service wanted
  | Some { state = "next"; _ } ->
    say "pkg: %s is in use (open pages would lose their scripts): provided by %s from the next \
         boot, or after service restart %s\n%!" service wanted service
  | Some { state = "failed"; _ } ->
    say "pkg: %s: %s does not work here (log says why): %s\n%!" service wanted
      (match List.find_opt (fun (i : Supervisor.info) -> i.pid <> 0) infos with
       | Some i -> "still provided by " ^ provider i | None -> "nothing provides it")
  | Some _ ->
    say "pkg: %s: %s was chosen by hand (pkg use %s %s changes it)\n%!" service (choice service)
      service wanted
  | None -> ()

(* those of a package just installed: from their files as they are now *)
let start_services ?(was_running = []) name =
  List.iter (fun sl ->
      let s = service_name sl in
      (* one off at boot by default: started only if turned on
         (/etc/services), or if it ran before the change *)
      let at_boot = not sl.manual ||
                    (try List.exists (fun (d : Supervisor.detail) -> d.info.name = s && d.at_boot)
                           (Supervisor.details ()) with _ -> false) in
      if not at_boot && not (List.mem s was_running) then
        say "pkg: %s: service %s, off at boot (service on %s; service start %s)\n%!" name s s s
      else
        match ask_init Supervisor.restart sl.command with
        | Ok _ -> say "pkg: %s: service %s started%s\n%!" name s
                    (if at_boot then " (and at each boot)" else " again (off at boot)")
        | Error m -> say "pkg: %s: service %s not started: %s\n%!" name s m) (service_lines name);
  List.iter (fun (n, l) ->
      match ask_init Supervisor.start l with
      | Ok infos -> say_provided n name infos
      | Error m -> say "pkg: %s does not provide %s: %s\n%!" name n m) (provider_lines name)

(* {2 Restarts at the end}

   A package's services are stopped and started again once all of the
   command's packages are in place, not before their files change
   (mynos-prqf): a program's file is read whole when it starts
   (mynos_spawn, ocamlrun), so the running one goes on as it was while its
   files are replaced. pkg run in an ssh session upgrading nettools stopped
   sshd before its new files were there: the session ended, pkg with it,
   nettools half installed, the machine unreachable. Now: the files first,
   then the restarts, the one pkg itself runs under (sshd, whose session
   it is in) last; its terminal gone, pkg goes on into the log (say). *)
type pending = {
  p_name : string;
  p_lines : service_line list;          (* its .rc's lines before the change *)
  p_provided : (string * string) list;
  p_start : bool;                       (* installed (its new services start), or removed *)
}
let pending : pending list ref = ref []

(* to do at the end: [lines] and [provided] as the .rc says before *)
let defer ~start name =
  if not (List.exists (fun p -> p.p_name = name) !pending) then
    pending := !pending @ [ { p_name = name; p_lines = service_lines name;
                              p_provided = provider_lines name; p_start = start } ]
  else pending := List.map (fun p -> if p.p_name = name then { p with p_start = start } else p) !pending

(* this process and those above it *)
let ancestors () =
  let ps = try Mynos.processes () with _ -> [] in
  let rec up pid acc =
    if pid <= 0 || List.mem pid acc then acc
    else match List.find_opt (fun (p : Mynos.process) -> p.p_pid = pid) ps with
      | Some p -> up p.parent (pid :: acc)
      | None -> pid :: acc in
  up (Mynos.getpid ()) []

let restart_pending () =
  let todo = !pending in
  pending := [];
  if todo <> [] then begin
    let infos = match ask_init (fun _ -> Supervisor.list ()) "" with Ok l -> l | Error _ -> [] in
    let pid_of l = match List.find_opt (fun (i : Supervisor.info) -> i.command = l && i.pid <> 0) infos with
      | Some i -> i.pid | None -> 0 in
    let mine = ancestors () in
    let lifeline p = List.exists (fun sl -> List.mem (pid_of sl.command) mine) p.p_lines in
    let first, last = List.partition (fun p -> not (lifeline p)) todo in
    List.iter (fun p ->
        let was_running = List.filter_map (fun sl ->
            if pid_of sl.command <> 0 then Some (service_name sl) else None) p.p_lines in
        stop_lines p.p_name p.p_lines p.p_provided;
        if p.p_start then start_services ~was_running p.p_name) (first @ last)
  end

(* the package's services, for init: the .rc *)
let write_services name dir m =
  if Sys.file_exists (services_file name) then remove_file (services_file name);
  let lines = List.map (fun l ->
      match List.filter (( <> ) "") (String.split_on_char ' ' (String.trim l)) with
      | prog :: args ->
        inside name "services" prog;
        let path = Filename.concat dir prog in
        if not (Sys.file_exists path) then fail "%s: %s is not in the package" name prog;
        path :: args
      | [] -> fail "%s: an empty service" name) in
  let manual = List.map (fun l ->
      match List.filter (( <> ) "") (String.split_on_char ' ' (String.trim l)) with
      | n :: (_ :: _ as argv) ->
        Printf.sprintf "manual -n %s %s\n" n
          (String.concat " " (List.hd (lines [ String.concat " " argv ])))
      | _ -> fail "%s: manual_services: NAME PROGRAM ARGS: %s" name l) m.manual_services in
  let provided = List.map (fun l ->
      match String.index_opt (String.trim l) ' ' with
      | Some i -> let l = String.trim l in
        (String.sub l 0 i, String.sub l i (String.length l - i))
      | None -> fail "%s: provides: no program: %s" name l) m.provides in
  let text =
    List.map (fun a -> "start " ^ String.concat " " a ^ "\n") (lines m.services) @ manual
    @ List.map2 (fun (n, _) a -> Printf.sprintf "provide %s %s\n" n (String.concat " " a))
      provided (lines (List.map snd provided)) in
  if text <> [] then begin
    mkdir_p services_dir;
    write (services_file name) (String.concat "" text)
  end

(* {1 Scripts}

   A package's script, run by sh in the package's directory, with
   PKG_NAME, PKG_VERSION, PKG_DIR and PKG_OLD_VERSION (the version it takes
   the place of; empty: none); sh's service starts, stops and restarts
   services in it. Whether it ended with 0. At boot (quiet), what it
   prints goes to the log, as pkg's own. *)
let run_script name version ~old file =
  let dir = Filename.concat root name in
  inside name "scripts" file;
  let path = Filename.concat dir file in
  if not (Sys.file_exists path) then fail "%s: its script %s is not in the package" name file;
  let vars = [ "PKG_NAME", name; "PKG_VERSION", version; "PKG_DIR", dir; "PKG_OLD_VERSION", old ] in
  let out = Printf.sprintf "/tmp/pkg-%d.out" (Mynos.getpid ()) in
  let vars = if !quiet then vars @ [ "MYNOS_STDOUT", out; "MYNOS_STDERR", ">>" ^ out ] else vars in
  let env = Array.of_list (
      List.filter (fun kv ->
          not (List.exists (fun (k, _) -> String.starts_with ~prefix:(k ^ "=") kv) vars))
        (Array.to_list (Mynos.environment ()))
      @ List.map (fun (k, v) -> k ^ "=" ^ v) vars) in
  let here = Sys.getcwd () in
  Sys.chdir dir;
  let status = Fun.protect ~finally:(fun () -> Sys.chdir here) (fun () ->
      Mynos.wait (Mynos.spawn ~env "ocamlrun" [| "ocamlrun"; "/bin/sh.byte"; path |])) in
  if !quiet && Sys.file_exists out then begin
    say "%s" (read out); remove_file out
  end;
  status = Mynos.Exited 0

(* {1 Native packages} *)

(* the home of who installs: HOME; without it (the system's: the first boot of a
   card, a package asked for by who is no administrator), the first user's. Not the
   home of who asked: the system writes nothing where another user may have put a link *)
let home () = match Sys.getenv_opt "HOME" with
  | Some h when String.starts_with ~prefix:"/home/" h -> h
  | _ ->
    match Users.parse (read "/etc/users") with
    | u :: _, _ -> u.Users.e_home
    | [], _ | exception _ -> (List.hd Users.default).Users.e_home

(* where a configuration goes: "/home/user/X" in a package is X in the home of who
   installs, whatever its name (the format's from before the users; "~/X" too) *)
let config_dest dest =
  let old = "/home/user/" in
  let under p = String.sub dest (String.length p) (String.length dest - String.length p) in
  if String.starts_with ~prefix:old dest then Some (Filename.concat (home ()) (under old))
  else if String.starts_with ~prefix:"~/" dest then Some (Filename.concat (home ()) (under "~/"))
  else if String.starts_with ~prefix:"/etc/" dest && not (String.starts_with ~prefix:"/etc/secrets/" dest) then Some dest
  else None

(* its commands and configuration, once its files are in dir *)
let install_native name pkgsrc dir m =
  if m.binaries <> [] then mkdir_p bin;
  List.iter (fun (c, f, args, script) ->
      if c = "" || Filename.basename c <> c then fail "%s: a bad command name" name;
      inside name "binaries" f;
      let path = Filename.concat dir f in
      if not (Sys.file_exists path) then fail "%s: %s is not in the package" name f;
      if List.exists (fun a -> a = "" || String.contains a ' ' || String.contains a '\n') args then
        fail "%s: %s: an argument sh would split" name c;
      (* "#!!": sh runs the program with these arguments and the
         command's, not the script's path; "#!", with the script's path
         too (a program that tells its commands apart by it) *)
      claim_bin name pkgsrc (Filename.concat bin c);
      write_command (Filename.concat bin c)
        (Printf.sprintf "%s%s\n" (if script then "#!" else "#!!")
           (String.concat " " (path :: args)))) m.binaries;
  (* a configuration: where its programs look, if not there yet (the
     user's own stays); only in /etc (the machine's) or the home of who
     installs (a program's dot file), not /etc/secrets (mynos-ewyy.2). The
     other users' the program makes itself, when they first start it *)
  List.iter (fun (f, dest) ->
      inside name "config" f;
      let dest = match config_dest dest with
        | Some d when not (List.mem ".." (String.split_on_char '/' dest)) -> d
        | _ -> fail "%s: config: not a place in /etc or in a home: %s" name dest in
      if not (Sys.file_exists dest) then begin
        mkdir_p (Filename.dirname dest);
        write dest (read (Filename.concat dir f))
      end) m.config

(* a package's files, services' file and programs, gone *)
let delete name m =
  if is_pkgsrc name then delete_pkgsrc name;
  Option.iter remove_programs m;
  if Sys.file_exists (services_file name) then remove_file (services_file name);
  let dir = Filename.concat root name in
  if Sys.file_exists dir then rm_rf dir

(* [name] and the packages it needs all run on this MyNOS, or Fail: asked
   before anything is downloaded or removed *)
let check_runs name =
  let rec go seen name =
    if List.mem name seen then seen
    else begin
      let e = find name in
      Option.iter (fun why -> fail "%s %s %s" name e.version why) e.refused;
      (* (MyNOX has pkg, and none of MyNOS's OCaml, which compiles these) *)
      if not e.native && not e.pkgsrc && e.programs <> [] && not (Sys.file_exists "/bin/ocamlc.byte") then
        fail "%s is one of MyNOS's own programs, in OCaml: install it in MyNOS (MyNOX runs the native packages, and pkgsrc's)" name;
      List.fold_left go (name :: seen) e.depends
    end in
  ignore (go [] name)

(* what an installed package leaves free if it goes, in KB: its folder, its files
   elsewhere *)
let kb_there name =
  kb_of (Filename.concat root name)
  + (match plist_of (read (pkgsrc_meta name)) with
      | pl -> List.fold_left (fun n f -> n + kb_of (Filename.concat pl.cwd f)) 0 pl.files
      | exception (Sys_error _ | Fail _) -> 0)
  + (match manifest name with
      | Some m -> List.fold_left (fun n f -> n + kb_of (Filename.concat bin f)) 0 (bin_files m)
      | None -> 0)

(* before the first download: the room [name] and what it needs take, said if
   they are more than one; refused, with nothing done, if the disk has not got it
   (python313 stopped at its twelfth package, after minutes: mynos-k760) *)
let look_for_room name =
  let todo = to_install (index ()) name in
  match free_kb root with
  | None -> ()
  | Some free ->
    let kb, known = room_of ~copies:(copies_links root) todo in
    let download = List.fold_left (fun n (e : entry) -> n + e.size / 1024) 0 todo in
    let others = List.length todo - 1 in
    let least = if known then "about " else "at least " in
    (* (the last one's archive is there until its files are) *)
    let last = if local_repository (base ()) then 0
      else match List.rev todo with e :: _ -> e.size / 1024 | [] -> 0 in
    if kb + last > free
    && kb + last > free + List.fold_left (fun n (e : entry) -> if installed e.name = None then n else n + kb_there e.name) 0 todo then
      fail "%s: no room for it%s: %s%s, the disk has %s free. Nothing was installed" name
        (match others with 0 -> "" | 1 -> " and the package it needs" | n -> Printf.sprintf " and the %d packages it needs" n)
        least (kb_text (kb + last)) (kb_text free);
    if others > 0 then
      (* (what they take only if the index says it of all: "at least" would be far
         from it) *)
      if known then
        say "pkg: %s and %d more: %s to download, about %s on the disk, which has %s free\n%!" name others
          (kb_text download) (kb_text kb) (kb_text free)
      else say "pkg: %s and %d more: %s to download, the disk has %s free\n%!" name others (kb_text download) (kb_text free)

(* [name] and the packages it needs, not yet installed in the index's
   version, those it needs first. [why]: asked for by its name, upgraded,
   or (with a [chain]) needed by another: marked so (Pkgdb.auto), unless it
   was there already, asked for *)
let rec install ~source ?(chain = []) ?(why = `Asked) name =
  if List.mem name chain then
    fail "%s: the packages need each other (%s)" name (String.concat ", " (List.rev chain));
  if chain = [] then (check_runs name; look_for_room name);
  let e = find name in
  List.iter (fun d ->
      match installed d with
      | Some (v, _) when compare_versions v (find d).version >= 0 && outdated d = None ->
        (* there: its services too, if they were stopped *)
        List.iter (fun sl -> if not sl.manual then ignore (ask_init Supervisor.start sl.command))
          (service_lines d)
      | _ ->
        say "pkg: %s needs %s\n%!" name d;
        install ~source ~chain:(name :: chain) ~why:`Needed d) e.depends;
  let get e =
    if local_repository (base ()) then
      say "pkg: %s %s: %d bytes, from %s\n%!" e.name e.version e.size (base ())
    else say "pkg: %s %s: downloading %d bytes\n%!" e.name e.version e.size;
    let url = if String.starts_with ~prefix:"http://" e.archive
              || String.starts_with ~prefix:"https://" e.archive then e.archive
      else base () ^ e.archive in
    with_archive ~name:e.name ~size:e.size url (put_in_place ~source ~why e) in
  (* the index older than the server's: read again, once *)
  try get e with Gone ->
    say "pkg: %s: not on the server, the index is older: reading it again\n%!" e.archive;
    update ();
    let e' = find name in
    check_runs name;
    if e'.archive = e.archive then fail "%s: not on the server (404)" e.archive;
    (try get e' with Gone -> fail "%s: not on the server (404)" e'.archive)

(* the package [e] from its archive, a file: checked, then installed *)
and put_in_place ~source ~why (e : entry) archive hash =
  let name = e.name in
  let size = In_channel.with_open_bin archive In_channel.length in
  if size <> Int64.of_int e.size then
    fail "%s: %Ld bytes, the index says %d" e.archive size e.size;
  if hash <> e.hash then
    fail "%s: its BLAKE2b hash is not the index's" e.archive;
  let dir = Filename.concat root name in
  let was_native = native name in
  let old = match installed name with Some (v, _) -> v | None -> "" in
  let mark_auto = match why with
    | `Asked -> false
    | `Upgraded -> auto name
    | `Needed -> old = "" || auto name in
  (* an older version: its programs go, the new one may have others; its
     services, running, stop and start again at the end (restart_pending) *)
  (* what may refuse it, before an older version goes: another package's
     files (pkgsrc's), or its commands a pkgsrc package's files *)
  let pkgsrc = pkgsrc_owners () in
  room_for e archive ~old:(fun () -> kb_there name);
  if old <> "" then look_through e archive;
  let checked =
    if e.pkgsrc then Some (pkgsrc_check e archive (native_owners ()))
    else begin
      List.iter (fun c -> List.iter (fun f -> not_theirs name (Hashtbl.create 1) pkgsrc (Filename.concat bin f))
                    [ c; c ^ ".byte"; c ^ ".opt" ]) e.programs;
      None
    end in
  defer ~start:true name;
  delete name (manifest name);
  made := [];
  (* from here on, whatever stops it leaves nothing of it behind *)
  try
  if e.pkgsrc then begin
    (* (pkgsrc's: its files in the prefix, its own in dir) *)
    install_pkgsrc e archive (Option.get checked);
    (* what the rest of pkg reads of an installed package: who it needs (pkg
       remove, the packages installed for it), its kind *)
    write (Filename.concat dir "package.json")
      (Json.to_string (Json.Object [
           ("name", Json.String name); ("kind", Json.String "native"); ("pkgsrc", Json.Bool true);
           ("generation", Json.String generation); ("description", Json.String e.description);
           ("depends", Json.Array (List.map (fun d -> Json.String d) e.depends)) ]));
    (* (installed for another: its record says it, below, not an auto file) *)
    write (Filename.concat dir "installed") (e.version ^ "\npkgsrc, " ^ machine () ^ "\n" ^ e.hash ^ "\n");
    record_write ~from:dir ~auto:mark_auto name;   (* (pkgsrc's registry: mynos-bn2u.2) *)
    pkgdb_changed ();
    say "pkg: %s %s installed (pkgsrc, %s)%s\n%!" name e.version (machine ())
      (match e.programs with [] -> "" | ps -> ": " ^ String.concat " " ps)
  end else begin
  mkdir_p dir;
  unpack e archive dir;
  let m = try manifest_of (read (Filename.concat dir "package.json"))
    with Json.Error m | Failure m -> fail "%s: package.json: %s" name m in
  if m.native_kind <> e.native then
    fail "%s: package.json says %s, the index %s" name
      (if m.native_kind then "native" else "bytecode") (if e.native then "native" else "bytecode");
  if m.native_kind then install_native name pkgsrc dir m;
  if m.progs <> [] then mkdir_p bin;
  let hows = List.map (fun p ->
      if Filename.basename p.file <> p.file then fail "%s: a bad program name" name;
      let target = Filename.concat bin p.file in
      claim_bin name pkgsrc target;
      let bytecode = Filename.concat dir p.file in
      let refused = if source || not (Sys.file_exists bytecode) then None
        else match m.word_size with
          (* (bytecode of another word size, the sources having a file for
             each: compiled here, this one's) *)
          | Some w when m.variants <> [] && w <> Sys.word_size ->
            Some (Printf.sprintf "built for a %d-bit OCaml" w)
          | _ -> incompatible bytecode in
      if not source && Sys.file_exists bytecode && refused = None then begin
        write target (read bytecode);
        `Bytecode
      end else begin
        say "pkg: %s: compiling %s\n%!" (Filename.remove_extension p.file)
          (String.concat " " p.sources);
        choose_variants (Filename.concat dir "src") m.variants;
        (try compile (Filename.concat dir "src") p.sources m.libraries target
         with Fail _ when refused <> None ->
           (* neither runs here: the package was made for a newer MyNOS *)
           fail "%s %s needs a newer MyNOS: it was built on MyNOS %s, this is \
                 %s (its bytecode: %s; its sources do not compile against \
                 this system's libraries either); update MyNOS"
             name e.version e.mynos (Mynos.version ())
             (Option.get refused));
        (* a service runs from the package's directory *)
        if m.services <> [] || m.manual_services <> [] then write bytecode (read target);
        `Compiled
      end) m.progs in
  (* each command: a script that runs the program (which tells the
     commands apart by the script's name), or, in a package of data, the
     window it runs (a story and its interpreter) *)
  let interpreter = match m.progs, m.run with
    | p :: _, _ -> Some (Filename.concat bin p.file)
    | [], prog :: args -> Some (String.concat " " (Filename.concat bin prog :: args))
    | [], [] -> None in
  Option.iter (fun line ->
      List.iter (fun c ->
          if Filename.basename c <> c then fail "%s: a bad command name" name;
          claim_bin name pkgsrc (Filename.concat bin c);
          write_command (Filename.concat bin c) (Printf.sprintf "#!%s\n" line)) m.commands) interpreter;
  let how =
    if m.native_kind then "native, " ^ machine ()
    else if m.progs = [] then "data"
    else if List.for_all (( = ) `Bytecode) hows then "its bytecode"
    else if List.for_all (( = ) `Compiled) hows then "compiled from its sources"
    else "bytecode and sources" in
  write_services name dir m;
  (* its script, before its services start: it may make what they need *)
  Option.iter (fun f ->
      if not (run_script name e.version ~old f) then begin
        stop_services name;
        pending := List.map (fun p -> if p.p_name = name then { p with p_start = false } else p) !pending;
        delete name (Some m);
        fail "%s: its install script failed" name
      end) m.on_install;
  (* installed, a provider is the one that serves, whichever was chosen by
     hand before; an upgrade leaves the choice as it is *)
  if old = "" then List.iter (fun (n, _) ->
      if choice n <> "" then remove_file (choice_file n)) (provider_lines name);
  if mark_auto then write (auto_file name) "";
  write (Filename.concat dir "installed") (e.version ^ "\n" ^ how ^ "\n" ^ e.hash ^ "\n");
  say "pkg: %s %s installed (%s)%s\n%!" name e.version how
    ((match m.commands, m.progs with
      | [], [] -> ""
      | [], ps -> ": " ^ String.concat " " (List.map (fun p -> Filename.remove_extension p.file) ps)
      | cs, _ -> ": " ^ String.concat " " cs)
     ^ (match m.binaries with
         | [] -> "" | bs -> ": " ^ String.concat " " (List.map (fun (c, _, _, _) -> c) bs)));
  (* it was native: native again (else its bytecode, said) *)
  if was_native && m.progs <> [] then
    (try optimize name with Fail msg ->
       say "pkg: %s: not native this time (%s): its bytecode runs\n%!" name msg)
  end
  with (Fail _ | Sys_error _ | Archive.Bad _ | Unix.Unix_error _ | Sys.Break) as stop ->
    let quietly f = try f () with Fail _ | Sys_error _ | Unix.Unix_error _ -> () in
    pending := List.map (fun p -> if p.p_name = name then { p with p_start = false } else p) !pending;
    List.iter (fun f -> quietly (fun () -> if Sys.file_exists f then remove_file f)) !made;
    if e.pkgsrc then quietly (fun () -> delete_pkgsrc ~scripts:false name);
    quietly (fun () -> if Sys.file_exists (services_file name) then remove_file (services_file name));
    quietly (fun () -> if Sys.file_exists dir then rm_rf dir);
    let gone = if old = "" then "" else Printf.sprintf "; its version %s is gone" old in
    match stop with
    | Fail m | Sys_error m | Archive.Bad m ->
      let m = if String.starts_with ~prefix:(name ^ ":") m then m else name ^ ": " ^ m in
      fail "%s: not installed%s" m gone
    | Unix.Unix_error (err, _, what) -> fail "%s: %s: %s: not installed%s" name what (Unix.error_message err) gone
    | _ -> say "pkg: %s: not installed%s\n%!" name gone; raise stop

(* one package: its script first (what it needs still there; if it fails,
   said, the package goes all the same), its services stopped *)
let remove_one name =
  let m = manifest name in
  let version = match installed name with Some (v, _) -> v | None -> "" in
  (match m with
   | Some { on_remove = Some f; _ } ->
     if not (try run_script name version ~old:"" f with Fail _ -> false) then
       say "pkg: %s: its remove script failed\n%!" name
   | _ -> ());
  defer ~start:false name;
  List.iter (fun (n, _) -> if choice n = name then remove_file (choice_file n))
    (provider_lines name);
  delete name m;
  say "pkg: %s removed\n%!" name

(* who provides a service; or the one to, chosen by hand, kept for the
   next boots (as Linux's update-alternatives) *)
let use service wanted =
  if not (List.mem service (providable ())) then
    fail "%s: not a service with a choice of providers (%s)" service
      (String.concat ", " (providable ()));
  let ask f = match ask_init f service with
    | Ok infos -> List.filter (fun (i : Supervisor.info) -> i.name = service) infos
    | Error m -> fail "%s" m in
  let providers = ask (fun _ -> Supervisor.list ()) in
  match wanted with
  | None ->
    List.iter (fun (i : Supervisor.info) ->
        say "%-10s %-20s %s%s\n" (provider i) (provider_state i.state)
          (if i.package = "" then "the system's" else "a package")
          (if choice service = provider i then ", chosen by hand" else "")) providers
  | Some w ->
    if not (List.exists (fun i -> provider i = w) providers) then
      fail "%s: not a provider of %s (%s)" w service
        (String.concat ", " (List.map provider providers));
    mkdir_p services_dir;
    write (choice_file service) (w ^ "\n");
    say_provided service w (ask Supervisor.start)

(* a package's directory that cannot be read as an installed one (a disk's
   error, an installation cut short): what it needs is not known *)
let unreadable () =
  (try Array.to_list (Sys.readdir root) with Sys_error _ -> [])
  |> List.find_opt (fun n ->
      let d = Filename.concat root n in
      d <> services_dir && d <> part_dir && (try Sys.is_directory d with Sys_error _ -> true)
      && (installed n = None || manifest n = None))

(* the packages installed only because others needed them, which none
   needs now: removed, then those they needed; none, if a package there
   may need them *)
let rec remove_unneeded () =
  match List.filter (fun n -> auto n && needed_by n = []) (installed_names ()), unreadable () with
  | [], _ -> ()
  | ns, Some bad ->
    say "pkg: %s: no package seems to need it now; kept, as %s/%s cannot be read\n%!"
      (String.concat ", " ns) root bad
  | ns, None ->
    List.iter (fun n -> say "pkg: %s: no package needs it now\n%!" n; remove_one n) ns;
    remove_unneeded ()

(* all checked before any goes: not one that a package which stays needs
   (-f: all the same); those that need others of them first *)
let remove ~force names =
  forcing := force;
  let names = List.sort_uniq compare names in
  List.iter (fun n ->
      (* (pkg's, or pkg_add's: its record in pkgsrc's registry, mynos-bn2u.2) *)
      if not (Sys.file_exists (Printf.sprintf "%s/%s/installed" root n)) && record n = None then
        fail "%s: not installed" n) names;
  let staying n = List.filter (fun d -> not (List.mem d names)) (needed_by n) in
  List.iter (fun n ->
      match staying n with
      | [] -> ()
      | ds when force -> say "pkg: %s was needed by %s\n%!" n (String.concat ", " ds)
      | ds -> fail "%s is needed by %s: not removed (pkg remove -f %s: all the same)" n
                (String.concat ", " ds) n) names;
  let rec go = function
    | [] -> ()
    | names ->
      let free n = not (List.exists (fun d -> List.mem d names) (needed_by n)) in
      let n = Option.value (List.find_opt free names) ~default:(List.hd names) in
      remove_one n;
      go (List.filter (( <> ) n) names) in
  go names;
  remove_unneeded ()

(* the index read again, then every installed package it has a later
   version of (never an older one: said, and left), or the same version
   built again (another archive: a
   repository of packages being made, PKG=local tools/run-demo.sh; or the
   native packages of a new generation). One this MyNOS cannot run is
   left as it is, said. The programs pkg optimize made on a MyNOS of
   another generation: the bytecode again, then compiled if they can be *)
let upgrade () =
  update ();
  let index = index () in
  let kept = ref false in
  let old = List.filter_map (fun n ->
      match installed n, List.find_opt (fun e -> e.name = n) index with
      | Some (v, _), Some e when upgrades e ->
        (match try check_runs n; None with Fail m -> Some m with
         | None -> Some (n, `Install)
         | Some why ->
           kept := true;
           say "pkg: %s: %s stays: %s\n%!" n v why;
           None)
      | Some _, _ when outdated n <> None && native n -> Some (n, `Optimize)
      | Some _, None when outdated n <> None ->
        kept := true;
        say "pkg: %s %s, and the index has no other\n%!" n
          (Option.value (refusal (outdated n) "") ~default:"");
        None
      | Some (v, _), Some e when compare_versions e.version v < 0 ->
        kept := true;
        say "pkg: %s: %s stays: the index has %s, an older one\n%!" n v e.version;
        None
      | _ -> None) (installed_names ()) in
  if old = [] then (if not !kept then say_line "pkg: every installed package is the index's")
  else begin
    List.iter (fun (n, what) -> match what with
        | `Install -> install ~source:false ~why:`Upgraded n
        | `Optimize ->
          unoptimize n;
          (try optimize n with Fail m ->
             say "pkg: %s: not native this time (%s): its bytecode runs\n%!" n m)) old;
    remove_unneeded ()
  end

(* at boot (init.rc): pkg upgrade, if /usr/local/pkg/autoupgrade is there
   (PKG=local tools/run-demo.sh puts it, with a repository on the host);
   the network may take a few seconds to come up *)
(* the first boot of a card the imager made (mynos-36y6): the packages
   its profile named, installed from the card's own folder, as pkg install
   would from the web (their scripts, services, native programs, sources
   compiled if their bytecode does not run here), without the network;
   then the folder goes, and the index with it: the next pkg reads the
   web's. A stick's disk can come after init's wait for it (a PC's USB):
   pkg boot waits for it a while (/home/user is the disk's) *)
let first_boot () =
  let rec wait n =
    if not (Sys.file_exists "/home/user") && n > 0 then (Mynos.sleep 1.; wait (n - 1)) in
  wait 120;
  if Sys.file_exists firstboot_list then begin
    let names = List.filter (( <> ) "")
        (List.map String.trim (String.split_on_char '\n' (read firstboot_list))) in
    base_override := Some firstboot_dir;
    let failed = ref [] in
    (try update () with Fail m -> say "pkg: the first boot's index: %s\n" m);
    List.iter (fun n ->
        match installed n with
        | Some _ -> ()
        | None ->
          try install ~source:false n
          with Fail m | Sys_error m -> say "pkg: %s: %s\n%!" n m; failed := n :: !failed) names;
    base_override := None;
    remove_file index_file;
    rm_rf firstboot_dir;
    say "pkg: the first boot: %d package%s from the card%s\n%!" (List.length names)
      (if List.length names = 1 then "" else "s")
      (match !failed with
       | [] -> ", installed"
       | f -> Printf.sprintf ", not installed: %s (pkg install them)" (String.concat " " (List.rev f)))
  end

let boot () =
  quiet := true;
  if Sys.file_exists part_dir then clean_parts ();
  first_boot ();
  if Sys.file_exists (root ^ "/autoupgrade") then begin
    let rec go n =
      match upgrade () with
      | () -> ()
      | exception Fail m when n > 0 -> ignore m; Mynos.sleep 2.; go (n - 1)
      | exception Fail m -> Mynos.log ("pkg boot: " ^ m) in
    go 10
  end

(* the categories, as the index (read first, if there is no copy) has them *)
let index_categories () =
  ignore (index ());
  categories (read index_file) (index ())

(* a category's name, its number of packages, their names, wrapped at 80
   columns under the names' column *)
let categories_cmd () =
  if index_categories () = [] then
    say_line "pkg: this index has no categories (one made before them: pkg update reads it again)"
  else
  List.iter (fun (c, es) ->
      let head = Printf.sprintf "%-14s %3d  " c.id (List.length es) in
      let pad = String.make (String.length head) ' ' in
      let names = if es = [] then [ "(no package yet)" ]
        else List.sort compare (List.map (fun e -> e.name) es) in
      let line, lines = List.fold_left (fun (line, lines) n ->
          if line <> "" && String.length head + String.length line + 1 + String.length n > 79
          then (n, line :: lines)
          else ((if line = "" then n else line ^ " " ^ n), lines)) ("", []) names in
      List.iteri (fun i l -> say "%s%s\n" (if i = 0 then head else pad) l)
        (List.rev (line :: lines)))
    (group (index_categories ()) (fun e -> e.category) (index ()))

let category_of word =
  match find_category (index_categories ()) word with
  | Some c -> c
  | None -> fail "%s: no such category (pkg categories lists them)" word

let search word =
  let cs = index_categories () in
  match List.filter (about cs word) (index ()) with
  | [] -> say "pkg: no package about %s\n" word
  | es -> List.iter (fun e -> say "%-10s %-8s %s\n" e.name e.version e.description) es

let list ?category () =
  let es = match category with
    | None -> index ()
    | Some word ->
      let c = category_of word in
      let cs = index_categories () in
      (* Other: the packages of no category the list has *)
      let es = List.assoc c.id (List.map (fun (k, es) -> (k.id, es))
                               (group cs (fun e -> e.category) (index ()))
                             @ [ (c.id, []) ]) in
      if es = [] then say "pkg: no package in %s yet\n" c.title;
      es in
  List.iter (fun e ->
      let mark = match installed e.name with
        | Some (v, _) when v = e.version -> "installed"
        | Some (v, _) -> "installed " ^ v
        | None -> "" in
      say "%-10s %-8s %-12s %s%s\n" e.name e.version mark e.description
        (match e.refused with None -> "" | Some why -> " (" ^ why ^ ")"))
    es

(* the packages installed, from /usr/local/pkg alone; the index, if a copy is
   there, tells which have a newer version *)
let list_installed () =
  let index = cached_index () in
  let names = installed_names () in
  List.iter (fun name ->
      Option.iter (fun (v, how) ->
          let newer = match List.find_opt (fun e -> e.name = name) index with
            | Some e when e.version <> v -> Printf.sprintf " (the index has %s)" e.version
            | _ -> "" in
          let runs = match outdated name with
            | Some g -> Printf.sprintf "; for MyNOS %s, does not run here: pkg upgrade" g
            | None -> "" in
          say "%-10s %-8s %s%s%s%s\n" name v how (if native name then ", native" else "")
            runs newer) (installed name)) names;
  if names = [] then say_line "pkg: no package is installed"

(* why an installed package's programs do not run on this MyNOS, if they do
   not (sh asks, when one of them crashed) *)
let check name =
  Option.iter (fun g ->
      raise (Fail (Printf.sprintf "%s was built for MyNOS %s and does not run on this one: pkg upgrade"
                     name g))) (outdated name)

(* an ELF file's processor (its header's e_machine), or None: not one *)
let elf_machine path =
  match In_channel.with_open_bin path (fun ic -> really_input_string ic 20) with
  | h when String.sub h 0 4 = "\127ELF" ->
    (match Char.code h.[18] lor (Char.code h.[19] lsl 8) with
     | 3 -> Some "i386" | 62 -> Some "x86_64" | 183 -> Some "aarch64"
     | n -> Some (Printf.sprintf "processor %d" n))
  | _ -> None
  | exception (Sys_error _ | End_of_file) -> None

(* pkg optimize's compilation tried, nothing installed: its programs
   compiled into /tmp and deleted; None, or why it fails (ocamlopt's own
   messages are shown as it compiles) *)
let try_optimize name (m : Pkgdb.manifest) =
  match ocamlopt () with
  | None -> Some "no native compiler here: pkg install ocamlopt"
  | Some _ ->
    let dir = Filename.concat (Filename.concat root name) "src" in
    try
      choose_variants dir m.variants;
      List.iter (fun (p : Pkgdb.program) ->
          let target = Filename.concat "/tmp" ("pkg-check-" ^ Filename.basename (native_file p)) in
          Fun.protect ~finally:(fun () -> if Sys.file_exists target then remove_file target)
            (fun () -> compile_native dir p.sources m.libraries target)) m.progs;
      None
    with Fail msg | Sys_error msg -> Some msg

(* pkg check: every installed package, a line each: its version, its kind
   (bytecode; optimized: pkg optimize compiled it here; native: a native
   package; pkgsrc's), and what is wrong with its native programs, if
   anything: made for another generation (pkg upgrade makes them again),
   or a program missing or not this processor's; with [compile] each
   bytecode or optimized one compiled too (try_optimize) *)
let check_all ~compile =
  let names = installed_names () in
  let wrong = ref 0 in
  List.iter (fun name ->
      Option.iter (fun (v, how) ->
          let problems = ref [] in
          let add fmt = Printf.ksprintf (fun s -> problems := s :: !problems) fmt in
          Option.iter (fun g -> add "made for MyNOS %s, not this one: pkg upgrade" g) (outdated name);
          let program path = match elf_machine path with
            | Some a when a = machine () -> ()
            | Some a -> add "%s: %s code" (Filename.basename path) a
            | None -> add "%s: %s" (Filename.basename path)
                        (if Sys.file_exists path then "not native code" else "missing") in
          let m = manifest name in
          let kind = match m with
            | _ when String.length how >= 6 && String.sub how 0 6 = "pkgsrc" -> "pkgsrc"
            | Some m when m.native_kind ->
              List.iter (fun (_, p, _, _) -> program (Filename.concat (Filename.concat root name) p)) m.binaries;
              "native"
            | Some m when native name ->
              List.iter (fun p -> program (Filename.concat bin (native_file p))) m.progs;
              "optimized"
            | Some m when m.progs = [] -> "data"
            | Some _ -> "bytecode"
            | None -> how in
          let tried = compile && (kind = "bytecode" || kind = "optimized") in
          (match m with
           | Some m when tried ->
             say "pkg: %s: compiling to try (nothing installed)\n%!" name;
             (match try_optimize name m with
              | None -> ()
              | Some why -> add "pkg optimize would fail: %s" why)
           | _ -> ());
          if !problems <> [] then incr wrong;
          say "%-12s %-10s %-9s %s\n%!" name v kind
            (if !problems = [] then (if tried then "ok, compiles" else "ok")
             else String.concat "; " (List.rev !problems))) (installed name)) names;
  if names = [] then say_line "pkg: no package is installed"
  else if !wrong = 0 then say "pkg: %d packages, all as they should be\n" (List.length names)
  else fail "%d of %d packages with something wrong (above)" !wrong (List.length names)

let info name =
  let e = find name in
  say "%s %s\n%s\nlicence: %s\narchive: %s, %d bytes%s\nbuilt on MyNOS %s\n"
    e.name (version_text e.version e.revision) e.description e.license e.archive e.size
    (if e.compression = "none" then "" else ", " ^ e.compression) e.mynos;
  (match List.find_opt (fun c -> c.id = e.category) (index_categories ()) with
   | Some c -> say "category: %s\n" c.title
   | None -> ());
  if e.native then say "native code for %s\n" (machine ());
  if e.min_mynos <> "" then say "for MyNOS %s or later\n" e.min_mynos;
  Option.iter (say "cannot be installed: it %s\n") e.refused;
  if e.programs <> [] then say "commands: %s\n" (String.concat " " e.programs);
  if e.depends <> [] then say "needs: %s\n" (String.concat " " e.depends);
  match installed name with
  | Some (v, how) ->
    say "installed: %s (%s%s)\n" v how (if native name then ", native" else "");
    (match needed_by name with
     | [] -> ()
     | ns -> say "needed by: %s%s\n" (String.concat " " ns)
               (if auto name then " (installed for that: it goes with the last of them)" else ""));
    (match service_lines name with
     | [] -> ()
     | ls -> say "services: %s\n" (String.concat " " (List.map service_name ls)));
    List.iter (fun (n, l) ->
        say "provides: %s%s\n" n
          (match ask_init (fun _ -> Supervisor.list ()) l with
           | Ok infos ->
             (match List.find_opt (fun (i : Supervisor.info) -> i.command = l) infos with
              | Some i -> Printf.sprintf " (%s)" (provider_state i.state) | None -> "")
           | Error _ -> "")) (provider_lines name);
    Option.iter (fun m -> Option.iter (fun d ->
        say "documentation: %s/%s/%s\n" root name d) m.doc) (manifest name)
  | None -> say_line "not installed"

let usage () =
  prerr_endline "usage: pkg list [-i | -c CATEGORY] | categories | search WORD | info NAME | install [-s] NAME... | remove [-f] NAME... | optimize [-u | -f] NAME... | use SERVICE [PROVIDER] | update | upgrade | check [-o | NAME]";
  exit 2

let () =
  let each f names = if names = [] then usage () else List.iter f names in
  (* (Ctrl-C: Break, so that what is on its way is taken away) *)
  Sys.catch_break true;
  try
    (Fun.protect ~finally:(fun () -> try restart_pending () with _ -> ()) @@ fun () ->
    (try reconcile_pkgsrc () with Fail _ | Sys_error _ | Unix.Unix_error _ -> ());
    match List.tl (Array.to_list Sys.argv) with
    | [ "list" ] -> list ()
    | [ "list"; "-i" ] -> list_installed ()
    | [ "list"; "-c"; c ] -> list ~category:c ()
    | [ "categories" ] -> categories_cmd ()
    | [ "info"; name ] -> info name
    (* who is no administrator asks one (userd): pkg then runs as the system
       there, and says here what it said *)
    | ("install" | "remove" as what) :: names
      when Users.there () && not (Identity.admin (Identity.of_pid 0)) && List.for_all (fun n -> n <> "" && n.[0] <> '-') names ->
      List.iter (fun n ->
          Printf.printf "pkg: an administrator is asked: %s %s\n%!" what n;
          print_string (Users.call (Users.Package (what, n)))) names
    | "install" :: "-s" :: names -> each (fun n -> install ~source:true n) names
    | "install" :: names -> each (fun n -> install ~source:false n) names
    | [ "remove" ] | [ "remove"; "-f" ] -> usage ()
    | "remove" :: "-f" :: names -> remove ~force:true names
    | "remove" :: names -> remove ~force:false names
    | "optimize" :: ("-u" | "--undo") :: names -> each unoptimize names
    | "optimize" :: ("-f" | "--force") :: names -> each (optimize ~force:true) names
    | "optimize" :: names -> each (fun n -> optimize n) names
    | [ "use"; service ] -> use service None
    | [ "use"; service; provider ] -> use service (Some provider)
    | [ "update" ] -> update ()
    | [ "upgrade" ] -> upgrade ()
    | [ "boot" ] -> boot ()
    | [ "check" ] -> check_all ~compile:false
    | [ "check"; "-o" ] -> check_all ~compile:true
    | [ "check"; name ] -> check name
    | [ "search"; word ] -> search word
    | _ -> usage ());
    if !late_error then exit 1
  with
  | Fail m | Sys_error m -> prerr_endline ("pkg: " ^ m); exit 1
  | Sys.Break -> prerr_endline "pkg: interrupted"; exit 130
  | Json.Error m -> prerr_endline ("pkg: package.json: " ^ m); exit 1
