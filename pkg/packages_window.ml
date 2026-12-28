(* Packages: the graphical session's window on pkg (mynos-vcd,
   doc/decisions/packages.md). It reads the index and the installed
   packages itself (module Pkgdb), and runs pkg (/bin/pkg.byte) as a process
   for what changes them: Update index, Install, Remove, Optimize (native
   code, where the card has the compiler) and back. The window keeps
   drawing while pkg works, and shows pkg's output as it comes, and a
   bar while it downloads (the file MYNOS_PKG_PROGRESS names). The list
   is under the index's categories (mynos-944j), each heading closed or
   opened by a click, one with no package yet greyed; Libraries (pkgsrc's
   packages there for another's sake, mynos-uu03) closed at first. A field above it
   searches (mynos-c332): the packages whose name, description or
   category has the words, as pkg search, the list filtered as one types
   (typing anywhere in the window types there; Esc clears it, Enter
   picks the first). An installed package is started from here, or by
   its name in a Terminal. *)

open Pkgdb

let width = 720 and height = 460
let side = 220                      (* the list's width *)

type job = { pid : int; out : string; what : string; progress : string }

type state = {
  mutable index : entry list;
  mutable installed : (string * (string * string)) list;
    (* name, (version, how): read at the start and after each job only.
       reading the packages' files at every frame made pkg remove fail
       where fatfs does not remove a file that is open (before
       doc/decisions/loader.md), and is work for nothing anywhere *)
  mutable runs : (string * string list) list;
    (* an installed package's window (package.json's run): read with
       [installed], for the same reason *)
  mutable outdated : (string * string) list;
    (* name, the MyNOS its native programs are for, not this one
       (Pkgdb.outdated): read with [installed] *)
  mutable provides : (string * string) list;
    (* name, the service it provides and whether it is in use: read with
       [installed] *)
  mutable natives : (string * (bool * bool)) list;
    (* name, (has programs, compiled native): read with [installed] *)
  mutable revisions : (string * int) list;
    (* name, its revision (a port's, mynos-pjz1): read with [installed] *)
  mutable cats : category list;     (* the index's; none: a list without headings *)
  mutable closed : string list;     (* the categories whose packages are hidden *)
  mutable search : string;          (* the search field's words; "": all *)
  mutable selected : string;        (* a package's name *)
  mutable job : job option;
  mutable output : string list;     (* the last job's lines *)
  mutable verdict : (bool * string) option;
  mutable download : (string * int * int) option;
    (* pkg's download going on: name, bytes received, total (mynos-iltn) *)
}

let reload st =
  st.index <- cached_index ();
  st.cats <- cached_categories ();
  st.installed <- List.filter_map (fun n -> Option.map (fun i -> (n, i)) (installed n))
      (installed_names ());
  st.runs <- List.map (fun (n, _) ->
      (n, match manifest n with Some m -> m.run | None -> [])) st.installed;
  st.outdated <- List.filter_map (fun (n, _) -> Option.map (fun g -> (n, g)) (outdated n))
      st.installed;
  st.provides <-
    (if List.exists (fun (n, _) -> match manifest n with
         | Some m -> m.provides <> [] | None -> false) st.installed then
       let all = providable () in
       match Supervisor.list () with
       | infos -> List.filter_map (fun (i : Supervisor.info) ->
           if i.package <> "" && List.mem i.name all then
             Some (i.package, Printf.sprintf "%s (%s)" i.name (provider_state i.state))
           else None) infos
       | exception _ -> []
     else []);
  st.revisions <- List.map (fun (n, _) ->
      (n, match manifest n with Some m -> m.revision | None -> 0)) st.installed;
  st.natives <- List.map (fun (n, _) ->
      (n, ((match manifest n with Some m -> m.progs <> [] | None -> false), native n)))
      st.installed

(* pkg optimize's compiler (the package ocamlopt's, or a card's), looked
   at each time: installed meanwhile, from this window too *)
let can_optimize () = Pkgdb.ocamlopt () <> None

(* a program to run: its native code if pkg optimize made it *)
let program p =
  let f = program_path p in
  match Filename.chop_suffix_opt ~suffix:".byte" f with
  | Some b when Sys.file_exists (b ^ ".opt") -> b ^ ".opt"
  | _ -> f

(* the packages: the index's, then the installed ones it lacks *)
let packages st =
  List.map (fun e -> (e.name, Some e)) st.index
  @ List.filter_map (fun n ->
      if List.exists (fun e -> e.name = n) st.index then None else Some (n, None))
    (List.map fst st.installed)

(* the list's rows: each category's heading, its packages below unless it
   is closed (an installed package the index lacks: in Other); an index
   without categories, the packages alone *)
type row = Heading of category * int | Package of string * entry option

(* a package the search field's words find (an installed one the index
   lacks: by its name) *)
let found st (n, e) =
  let w = String.trim st.search in
  w = "" || (match e with
      | Some e -> about st.cats w e
      | None ->
        let w = String.lowercase_ascii w and n = String.lowercase_ascii n in
        let k = String.length w in
        let rec go i = i + k <= String.length n && (String.sub n i k = w || go (i + 1)) in
        go 0)

let rows st =
  let ps = List.filter (found st) (packages st) in
  let searching = String.trim st.search <> "" in
  if st.cats = [] then List.map (fun (n, e) -> Package (n, e)) ps
  else
    (* searching: every category open, those with nothing found left out *)
    List.concat_map (fun (c, ps) ->
        if searching && ps = [] then []
        else
        Heading (c, List.length ps)
        :: (if List.mem c.id st.closed && not searching then []
            else List.map (fun (n, e) -> Package (n, e))
                (List.sort (fun (a, _) (b, _) -> compare a b) ps)))
      (group st.cats (fun (_, e) -> match e with Some e -> e.category | None -> "") ps)

(* a heading's mark: pointing right when closed, down when open *)
let triangle g x y closed colour =
  if closed then for i = 0 to 4 do Gfx.fill g (x + i) (y + i) 1 (9 - 2 * i) colour done
  else for i = 0 to 4 do Gfx.fill g (x + i) (y + 2 + i) (9 - 2 * i) 1 colour done

(* a category's heading: a click closes or opens it; with no package, greyed *)
let heading ui st c n x y w =
  let g = ui.Gui.g in
  let h = 22 in
  let empty = n = 0 in
  let over = not empty && Gui.hovered ui x y w h in
  if over then Gfx.fill g x y w h 0xDCE6EF;
  let closed = List.mem c.id st.closed in
  if not empty then triangle g (x + 6) (y + 6) closed Gui.muted;
  Gui.label ~bold:true ~colour:(if empty then 0xA7B0B9 else Gui.foreground) ui (x + 20) (y + 3)
    c.title;
  let right = if empty then "none yet" else string_of_int n in
  Gui.label ~colour:(if empty then 0xA7B0B9 else Gui.muted) ui
    (x + w - Gfx.char_w * String.length right - 6) (y + 3) right;
  let px, py = ui.Gui.press in
  if ui.Gui.clicked && over && px >= x && py >= y && px < x + w && py < y + h then
    st.closed <- (if closed then List.filter (( <> ) c.id) st.closed else c.id :: st.closed)

let lines_of file =
  try List.filter (( <> ) "") (String.split_on_char '\n' (read file))
  with Sys_error _ -> []

(* a line of output, cut to the box's width (in characters) *)
let wrap per s =
  let rec go acc s =
    if String.length s <= per then List.rev (s :: acc)
    else go (String.sub s 0 per :: acc) (String.sub s per (String.length s - per)) in
  go [] s

(* pkg ARGS, its output into a file of /tmp *)
let start st what args =
  let out = Printf.sprintf "/tmp/packages-%d.out" (Mynos.getpid ()) in
  let inp = out ^ ".in" in
  let progress = out ^ ".progress" in
  write out ""; write inp "";
  if Sys.file_exists progress then (try Sys.remove progress with Sys_error _ -> ());
  let env = Array.of_list (
      List.filter (fun kv ->
          not (List.exists (fun p -> String.starts_with ~prefix:(p ^ "=") kv)
                 [ "MYNOS_STDIN"; "MYNOS_STDOUT"; "MYNOS_STDERR"; progress_env ]))
        (Array.to_list (Mynos.environment ()))
      @ [ "MYNOS_STDIN=" ^ inp; "MYNOS_STDOUT=>>" ^ out; "MYNOS_STDERR=>>" ^ out;
          progress_env ^ "=" ^ progress ]) in
  st.output <- []; st.verdict <- None; st.download <- None;
  match Mynos.spawn ~env "ocamlrun" (Array.of_list ("ocamlrun" :: "/bin/pkg.byte" :: args)) with
  | pid -> st.job <- Some { pid; out; what; progress }
  | exception Mynos.Error (_, code) ->
    st.verdict <- Some (false, "cannot start pkg: " ^ Mynos.error_name code)

(* at each frame: pkg's output so far, and its end *)
let poll st =
  match st.job with
  | None -> ()
  | Some j ->
    st.output <- lines_of j.out;
    (* a file read while pkg writes it says nothing: the last value stays *)
    if not (Sys.file_exists j.progress) then st.download <- None
    else Option.iter (fun d -> st.download <- Some d) (read_progress j.progress);
    (match Mynos.process_info j.pid with
     | Some { Mynos.alive = true; _ } -> ()
     | _ ->
       let ok = match Mynos.wait j.pid with
         | Mynos.Exited 0 -> true
         | _ -> false
         | exception Mynos.Error _ -> true in
       st.output <- lines_of j.out;
       List.iter (fun f -> try Sys.remove f with Sys_error _ -> ())
         [ j.out; j.out ^ ".in"; j.progress ];
       st.job <- None; st.download <- None;
       st.verdict <- Some (ok, j.what ^ (if ok then ": done." else ": it failed, see above."));
       reload st)

(* the right side: the selected package, what can be done with it *)
let details ui st x =
  let w = Gui.width ui - x - 12 in
  let busy = st.job <> None in
  match List.assoc_opt st.selected (packages st) with
  | None ->
    let text =
      if st.index = [] && st.installed = [] then
        "No index yet. Update index reads the list of packages from the \
         repository on the web (ctrl-z-bg/mynos-packages on GitHub)."
      else "Choose a package on the left." in
    20 + Gui.paragraph ~colour:Gui.muted ui x 20 w text
  | Some e ->
    let name = st.selected in
    let inst = List.assoc_opt name st.installed in
    let title = match e with Some e -> name ^ " " ^ version_text e.version e.revision | None -> name in
    let rev = Option.value (List.assoc_opt name st.revisions) ~default:0 in
    Gui.label ~bold:true ui x 16 title;
    (* its category, beside *)
    (match e with
     | Some e ->
       (match List.find_opt (fun c -> c.id = e.category) st.cats with
        | Some c ->
          Gui.label ~colour:Gui.muted ui (x + Gfx.char_w * (String.length title + 2)) 16 c.title
        | None -> ())
     | None -> ());
    let h, rows = match e with
      | None ->
        Gui.paragraph ~colour:Gui.muted ui x 40 w
          "Installed, but no longer in the index.", []
      | Some e ->
        Gui.paragraph ui x 40 w e.description,
        [ "Licence", e.license;
          "Size", Gui.size_text e.size
                  ^ (if e.room < 0 then "" else Printf.sprintf " to download, %s on the disk" (kb_text e.room));
          "Built on", "MyNOS " ^ e.mynos ]
        @ (if e.min_mynos = "" then [] else [ "Runs on", "MyNOS " ^ e.min_mynos ^ " or later" ])
        @ (if e.depends = [] then [] else [ "Needs", String.concat ", " e.depends ])
        @ (if e.pkgsrc_category = "" then [] else [ "pkgsrc", e.pkgsrc_category ])
        @ (match e.programs with
            | [] -> []
            | ps -> [ "Commands", String.concat " " ps ]) in
    (* below the description the same places for every package, as long
       as it takes four lines at most; a longer one pushes them down
       (mynos-gtba: msx 2.1's takes six) *)
    let y = max 128 (40 + h + 16) in
    List.iteri (fun i (k, v) ->
        Gui.label ~colour:Gui.muted ui x (y + i * 18) k;
        ignore (Gfx.text ~max:((w - 96) / Gfx.char_w) ui.Gui.g (x + 96) (y + i * 18) v
                  Gui.foreground)) rows;
    let y = y + max 3 (List.length rows) * 18 + 6 in
    let status, newer = match inst, e with
      | None, Some { refused = Some why; _ } -> "no: it " ^ why, false
      | None, _ -> "not installed", false
      (* its native programs another generation's: the system was upgraded *)
      | Some (v, _), Some { refused = None; _ } when List.mem_assoc name st.outdated ->
        Printf.sprintf "%s, for MyNOS %s: to install again" v (List.assoc name st.outdated), true
      | Some (v, how), Some { refused = Some _; _ } -> Printf.sprintf "%s (%s)" v how, false
      | Some (v, how), Some e when compare_versions e.version v < 0 ->
        Printf.sprintf "%s (%s), later than the index's %s" v how e.version, false
      | Some (v, how), Some e when v <> e.version ->
        Printf.sprintf "%s (%s); the index has %s" v how e.version, true
      (* the same version, a later revision of its port *)
      | Some (v, how), Some e when e.revision > rev ->
        Printf.sprintf "%s (%s); the index has revision %d" (version_text v rev) how e.revision, true
      | Some (v, how), _ -> Printf.sprintf "%s (%s)" (version_text v rev) how, false in
    let has_progs, is_native =
      Option.value (List.assoc_opt name st.natives) ~default:(false, false) in
    let status = if is_native then status ^ ", native" else status in
    let status = match List.assoc_opt name st.provides with
      | Some p when inst <> None -> Printf.sprintf "%s; provides %s" status p
      | _ -> status in
    Gui.label ~colour:Gui.muted ui x y "Installed";
    Gui.label ui (x + 96) y status;
    let y = y + 30 in
    let run = Option.value (List.assoc_opt name st.runs) ~default:[] in
    let buttons =
      (match inst, e with
       | None, Some { refused = None; _ } -> [ "Install", `Install ]
       | Some _, Some _ when newer -> [ "Upgrade", `Install ]
       | _ -> [])
      @ (if run <> [] then [ "Run", `Run ] else [])
      @ (if inst <> None && has_progs && can_optimize () then
           [ (if is_native then "Bytecode" else "Optimize"), `Optimize ] else [])
      @ (if inst <> None then [ "Remove", `Remove ] else []) in
    List.iteri (fun i (label, act) ->
        if Gui.button ui (x + i * 104) y 96 label && not busy then
          match act with
          | `Install -> start st ("Installing " ^ name) [ "install"; name ]
          | `Remove -> start st ("Removing " ^ name) [ "remove"; name ]
          | `Optimize when is_native ->
            start st ("Back to the bytecode of " ^ name) [ "optimize"; "-u"; name ]
          | `Optimize ->
            start st ("Compiling " ^ name ^ " to native code") [ "optimize"; name ]
          | `Run ->
            (match run with
             | p :: args -> Gui.spawn ~args (program p)
             | [] -> ()))
      buttons;
    y + 40

let () =
  let st = { index = []; installed = []; runs = []; outdated = []; provides = []; natives = []; revisions = []; cats = []; closed = [ "libraries" ]; search = "";
             selected = ""; job = None; output = []; verdict = None; download = None } in
  reload st;
  if not (Sys.file_exists index_file) then start st "Reading the index" [ "update" ];
  Gui.run ~title:"Packages" ~tick:0.25 ~resizable:(560, 380) width height st (fun ui st ->
      (* resizable: the size as it is now *)
      let width = Gui.width ui and height = Gui.height ui in
      poll st;
      let g = ui.Gui.g in
      (* the list *)
      Gfx.fill g 0 0 side height 0xE6EBF0;
      Gui.label ~bold:true ui 12 10 "Packages";
      (* the search field: typing anywhere in the window types there *)
      if ui.Gui.field < 0
      && List.exists (fun k -> String.length k = 1 && k.[0] >= ' ' && k.[0] <> '\127') ui.Gui.keys
      then ui.Gui.field <- 1;
      st.search <- Gui.text_field ui 1 8 32 (side - 16) st.search;
      if ui.Gui.field = 1 && List.mem "\027" ui.Gui.keys then st.search <- "";
      if String.trim st.search = "" && ui.Gui.field <> 1 then
        Gui.label ~colour:Gui.muted ui 14 36 "Search";
      let rs = rows st in
      (* Enter in the field: the first package found *)
      if ui.Gui.field = 1 && List.exists (fun k -> k = "\r" || k = "\n") ui.Gui.keys then
        Option.iter (fun n -> st.selected <- n)
          (List.find_map (function Package (n, _) -> Some n | Heading _ -> None) rs);
      (* at first, the first package shown *)
      if st.selected = "" then
        Option.iter (fun n -> st.selected <- n)
          (List.find_map (function Package (n, _) -> Some n | Heading _ -> None) rs);
      (* under headings, the packages a little to the right *)
      let indent = if st.cats = [] then 0 else 12 in
      Gui.scroll ~colour:0xE6EBF0 ui 1 4 60 (side - 8) (height - 116) (fun top ->
          if rs = [] && String.trim st.search <> "" then
            Gui.label ~colour:Gui.muted ui 8 (top + 4) ("No package about " ^ String.trim st.search);
          List.iteri (fun i r ->
              let y = top + i * 24 in
              match r with
              | Heading (c, n) -> heading ui st c n 4 y (side - 16)
              | Package (name, e) ->
              if Gui.list_item ui (4 + indent) y (side - 16 - indent) ~selected:(name = st.selected) name
              && name <> st.selected then begin
                st.selected <- name;
                (* the last job's output belongs to the package it was for *)
                if st.job = None then begin st.output <- []; st.verdict <- None end
              end;
              let mark = match List.assoc_opt name st.installed, e with
                | None, _ -> ""
                | Some _, Some { refused = None; _ } when List.mem_assoc name st.outdated -> "newer"
                | Some (v, _), Some { refused = None; version; _ } when compare_versions version v > 0 -> "newer"
                | Some (v, _), Some { refused = None; version; revision; _ }
                  when version = v && revision > Option.value (List.assoc_opt name st.revisions) ~default:0 -> "newer"
                | Some _, _ -> "installed" in
              Gui.label ~colour:(if name = st.selected then 0xD8E6F2 else Gui.muted) ui
                (side - 16 - Gfx.char_w * String.length mark - 6) (y + 3) mark)
            rs;
          24 * List.length rs);
      if Gui.button ui 12 (height - 44) (side - 24) "Update index" && st.job = None then
        start st "Reading the index" [ "update" ];
      (* the package, and pkg's output *)
      let x = side + 16 in
      Gfx.fill g (side) 0 1 height 0xD5DBE1;
      let y = details ui st x in
      let w = width - x - 12 in
      let y = max y 230 in
      (match st.job, st.verdict with
       | Some j, _ -> Gui.label ~bold:true ui x y (j.what ^ "...")
       | None, Some (ok, text) ->
         Gui.label ~bold:true ~colour:(if ok then 0x2E7D32 else 0xC62828) ui x y text
       | None, None -> ());
      (* the download's bar, below: its package (a dependency's too), how
         much of it has come *)
      let y = match st.download with
        | Some (name, got, total) when st.job <> None ->
          let total' = max total got in
          let text = Printf.sprintf "%s: %s of %s" name (size_text got)
              (if total = 0 then "?" else size_text total) in
          let tw = Gfx.char_w * String.length text in
          let bw = max 80 (w - tw - 12) in
          let by = y + 22 in
          Gfx.fill g x by bw 14 0xE6EBF0;
          if total' > 0 then Gfx.fill g x by (part got total' bw) 14 Gui.accent;
          Gfx.rect g x by bw 14 0xB8C2CC;
          ignore (Gfx.text ~max:((w - bw - 12) / Gfx.char_w) g (x + bw + 10) (by - 1) text
                    Gui.muted);
          y + 22
        | _ -> y in
      if st.output <> [] then begin
        let lines = List.concat_map (wrap ((w - 20) / Gfx.char_w)) st.output in
        Gui.scroll ~colour:0xF4F6F8 ui 2 x (y + 22) w (height - y - 34) (fun top ->
            List.iteri (fun i l ->
                ignore (Gfx.text g (x + 6) (top + 4 + i * 18) l Gui.foreground)) lines;
            8 + 18 * List.length lines);
        if st.job <> None then Gui.scroll_to_end ui 2
      end;
      st)
