(* Files: a file manager (doc/decisions/gui.md). On the left, the places
   (/, /tmp, the home) and which service serves the one shown: a file in
   MyNOS is what a process gives over IPC. In the middle, the entries: a
   click chooses one, a second click (or Open, or Enter) opens it; Ctrl or
   the box at its left adds another, Shift all those between. A folder is
   entered, each kind of file opened by its program (kinds.ml), a picture
   or a text shown here. Copy and Cut put the files in the system's
   clipboard, so another Files window pastes them; folders go with what is
   in them (fileops.ml, a step at a time: the window answers meanwhile).
   / is the RAM disk: read-only. Network: the machines of the local
   network that share files (a NAS), their shares opened at /net/NAME
   (netplace.ml, smbfs: mynos-iydl).

     files [DIR] *)

type shown =
  | Lines of string list
  | Mask of Gfx.mask                                     (* a .pgm *)
  | Image of { data : string; natural : int * int;
               mutable drawn : ((int * int) * Gfx.image option) option }   (* at the size that fits *)
  | Binary

type mode =
  | Browse
  | Naming of [ `Folder | `Rename of string ] * string   (* the name typed *)
  | Deleting of string list * int                        (* the paths, and how many with what is in them *)
  | Clash of { paths : string list; cut : bool; there : string list }
  | Working of work
  | Viewing of string * shown
  | Network                                              (* the machines sharing files: netplace.ml *)

and work = {
  job : Fileops.job;
  source : Clipboard.item option;                        (* what was pasted *)
  before : string list;                                  (* the names here before it *)
}

type order = Name | Kind | Size

module Names = Set.Make (String)

type st = {
  mutable dir : string;
  mutable listing : Gui.entry list;                      (* as it is sorted *)
  mutable order : order;
  mutable reverse : bool;
  mutable chosen : Names.t;
  mutable at : string option;                            (* the last one clicked, or the arrows' *)
  mutable anchor : string option;                        (* Shift chooses from it *)
  mutable clicked : string option;                       (* a click chose it: the next opens it *)
  mutable filter : string;
  mutable found : Gui.entry list option;                 (* a search below dir: paths from it *)
  mutable searching : string list;                       (* the folders still to look in *)
  mutable mode : mode;
  mutable menu : (string * (unit -> unit)) list;
  mutable copied : string;                               (* what the clipboard holds *)
  mutable message : string;
  mutable services : (string * int * int) list;
  mutable procs : Mynos.process list;
  mutable last_poll : float;
}

let width = 860 and height = 560
let side_w = 176
let list_x = side_w + 8 and list_y = 76
let row = 22

(* the boxes that scroll: 1 the entries, 2 what is viewed. Where one is to
   go, at the next frame; the first entry in sight, as last drawn *)
let scroll_asked : (int * int) list ref = ref []
let scroll_to box offset = scroll_asked := (box, offset) :: List.remove_assoc box !scroll_asked
let first_row = ref 0

(* ---- what serves a place ---- *)

(* the mount table (Mount, mountd: mynos-ewyy.2): what serves a folder is
   the longest mounted path that holds it, read again at each look *)
let root_entry = { Mount.path = "/"; service = "memrofs"; root = ""; ro = true }

let table () = try Mount.call Mount.List with _ -> [ root_entry ]

let holds (e : Mount.entry) dir =
  e.path = "/" || dir = e.path || String.starts_with ~prefix:(e.path ^ "/") dir

let entry_of dir =
  List.fold_left (fun (acc : Mount.entry) (e : Mount.entry) ->
      if holds e dir && String.length e.path > String.length acc.path then e else acc)
    root_entry (table ())

(* where to go: home, the RAM disk, the memory, and what is mounted in
   /mnt and /net (sticks, other machines) *)
let places () =
  [ Users.home (), "Home  your files"; "/", "/  RAM disk"; "/tmp", "/tmp  memory" ]
  @ List.filter_map (fun (e : Mount.entry) ->
      if String.starts_with ~prefix:"/mnt/" e.path || String.starts_with ~prefix:"/net/" e.path
      then Some (e.path, e.path ^ "  " ^ e.service) else None) (table ())

let place_of dir = let e = entry_of dir in (e.path, e.service)

let served st dir =
  let place, service = place_of dir in
  let who name = match List.find_opt (fun (n, _, _) -> n = name) st.services with
    | Some (_, _, pid) ->
      (match List.find_opt (fun p -> p.Mynos.p_pid = pid) st.procs with
       | Some p -> Printf.sprintf "%s (pid %d, %s)" name pid (if p.bytecode then "OCaml" else "C")
       | None -> Printf.sprintf "%s (pid %d)" name pid)
    | None -> name ^ " (not running)" in
  match service with
  | "tmpfs" -> place ^ ": in memory, lost at shutdown. Served by " ^ who service ^ "."
  | "fatfs" -> place ^ ": on the FAT disk, kept across boots. Served by " ^ who service
               ^ "; its blocks come from " ^ who "ata0" ^ "."
  | "ext2" -> place ^ ": on the ext2 disk, kept across boots. Served by " ^ who service
              ^ "; its blocks come from " ^ who "ata0" ^ "."
  | "memrofs" -> place ^ ": the RAM disk, read-only, loaded at boot. Served by " ^ who service ^ "."
  | _ -> place ^ ": served by " ^ who service ^ "."

(* ---- the entries ---- *)

(* names and sizes in one request, from the service (Gui.entries opens each
   file); / also shows the other places: libmynos's *)
let entries dir =
  match entry_of dir with
  | { path = "/"; _ } -> Gui.entries dir
  | { path = place; service; root; _ } ->
    let n = String.length place in
    let rest = if dir = place then "" else String.sub dir (n + 1) (String.length dir - n - 1) in
    let inside = if root = "" then rest else if rest = "" then root else root ^ "/" ^ rest in
    match Fs.call (Fs.connect service) (Fs.List inside) with
    | l -> List.map (fun (name, size) -> { Gui.name; is_dir = size < 0; size = max 0 size }) l
    | exception _ -> Gui.entries dir

(* what a symbolic link says; asked once for each name shown, of the services
   that have links *)
let links : (string, string option) Hashtbl.t = Hashtbl.create 64
let link_at dir (e : Gui.entry) =
  if e.is_dir then None
  else match (entry_of dir).service with
    | "fatfs" | "memrofs" -> None
    | _ ->
      let path = Fileops.join dir e.name in
      match Hashtbl.find_opt links path with
      | Some l -> l
      | None -> let l = Fileops.link path in Hashtbl.replace links path l; l

let kind_name (e : Gui.entry) = if e.is_dir then "folder" else fst (Kinds.of_name e.name)

let sorted st l =
  let name (e : Gui.entry) = String.lowercase_ascii e.name in
  let by a b = match st.order with
    | Name -> compare (name a) (name b)
    | Kind -> compare (kind_name a, name a) (kind_name b, name b)
    | Size -> compare (a.Gui.size, name a) (b.Gui.size, name b) in
  let folders, files = List.partition (fun (e : Gui.entry) -> e.is_dir) l in
  let sort l = let l = List.sort by l in if st.reverse then List.rev l else l in
  sort folders @ sort files

let contains s part =
  let s = String.lowercase_ascii s and part = String.lowercase_ascii part in
  let n = String.length part in
  let rec go i = i + n <= String.length s && (String.sub s i n = part || go (i + 1)) in
  go 0

(* what the list shows *)
let visible st = match st.found with
  | Some l -> l
  | None when st.filter = "" -> st.listing
  | None -> List.filter (fun (e : Gui.entry) -> contains e.name st.filter) st.listing

let choose st names =
  st.chosen <- Names.of_list names;
  st.at <- (match names with n :: _ -> Some n | [] -> None);
  st.anchor <- st.at;
  st.clicked <- None

(* the folder read again; what is gone is no longer chosen *)
let refresh st =
  Hashtbl.reset links;
  st.listing <- sorted st (entries st.dir);
  if st.found = None then begin
    let there = Names.of_list (List.map (fun (e : Gui.entry) -> e.name) st.listing) in
    st.chosen <- Names.inter st.chosen there
  end

let no_search st = st.filter <- ""; st.found <- None; st.searching <- []

let go st dir =
  let from = st.dir in
  st.dir <- dir; st.mode <- Browse; no_search st; choose st [];
  refresh st;
  scroll_to 1 0;
  (* up: the folder it comes from, chosen *)
  if from <> dir && Gui.parent from = dir then choose st [ Filename.basename from ]

(* a search below the folder, some folders at each frame *)
let most_found = 500
let search st =
  if st.filter <> "" then begin
    choose st []; st.found <- Some []; st.searching <- [ "" ]
  end
let search_on st =
  match st.searching, st.found with
  | rel :: rest, Some hits ->
    let es = entries (if rel = "" then st.dir else Gui.join st.dir rel) in
    let path (e : Gui.entry) = if rel = "" then e.name else rel ^ "/" ^ e.name in
    let hits = hits @ List.filter_map (fun (e : Gui.entry) ->
        if contains e.name st.filter then Some { e with name = path e } else None) es in
    st.found <- Some (List.filteri (fun i _ -> i < most_found) hits);
    st.searching <-
      (if List.compare_length_with hits most_found >= 0 then []
       else List.filter_map (fun (e : Gui.entry) -> if e.is_dir then Some (path e) else None) es @ rest)
  | _ -> st.searching <- []

let path_of st name = Gui.join st.dir name
let chosen_entries st =
  List.filter (fun (e : Gui.entry) -> Names.mem e.name st.chosen) (visible st)
let chosen_paths st = List.map (fun (e : Gui.entry) -> path_of st e.name) (chosen_entries st)

let things n = if n = 1 then "1 thing" else Printf.sprintf "%d things" n

(* ---- opening ---- *)

let printable s =
  String.for_all (fun c -> c >= ' ' || c = '\n' || c = '\t' || c = '\r' || Char.code c >= 128) s

let first_bytes path =
  In_channel.with_open_bin path (fun ic ->
      really_input_string ic (Int64.to_int (min 65536L (In_channel.length ic))))

let reason = function
  | Sys_error m | Failure m | Fileops.Refused m -> m
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error _ -> "the service does not answer"
  | e -> Printexc.to_string e

let show st path shown =
  st.mode <- Viewing (path, shown); st.message <- "";
  scroll_to 2 0

let view_text st path =
  match first_bytes path with
  | s when printable s -> show st path (Lines (String.split_on_char '\n' s))
  | _ -> show st path Binary
  | exception e -> st.message <- reason e

let largest_picture = 32 * 1024 * 1024

let view_picture st path =
  try
    if Filename.check_suffix (String.lowercase_ascii path) ".pgm" then show st path (Mask (Gfx.load_mask path))
    else begin
      if In_channel.with_open_bin path In_channel.length > Int64.of_int largest_picture then
        failwith "a picture of more than 32 MB";
      let data = In_channel.with_open_bin path In_channel.input_all in
      show st path (Image { data; natural = Images.size data; drawn = None })
    end
  with e -> st.message <- Filename.basename path ^ ": " ^ reason e

let open_entry st (e : Gui.entry) =
  let path = path_of st e.name in
  (* (a link to a folder: opened, it is that folder) *)
  if e.is_dir || (try Sys.is_directory path with Sys_error _ -> false) then go st path
  else match snd (Kinds.of_name e.name) with
    | Kinds.Run -> Gui.spawn path; st.message <- "started " ^ path
    | Recordings ->
      Gui.spawn ~args:[ path ] "/bin/recordings.byte";
      st.message <- "opened in Recordings: " ^ path
    | Picture -> view_picture st path
    | Text -> view_text st path
    | Package (package, name) ->
      match Kinds.installed package with
      | Some (program, before) ->
        Gui.spawn ~args:(before @ [ path ]) program;
        st.message <- Printf.sprintf "opened with %s: %s" name path
      | None ->
        st.message <- Printf.sprintf "%s opens this: install the package %s (the menu's Packages)" name package

let edit st path =
  Gui.spawn ~args:[ path ] "/bin/text.byte";
  st.message <- "opened in Text: " ^ path

(* the picture before or after this one in the folder *)
let another_picture st path step =
  let pictures = List.filter (fun (e : Gui.entry) ->
      not e.is_dir && snd (Kinds.of_name e.name) = Kinds.Picture) (visible st) in
  let rec place i = function
    | [] -> None
    | (e : Gui.entry) :: rest -> if path_of st e.name = path then Some i else place (i + 1) rest in
  match place 0 pictures with
  | Some i when i + step >= 0 && i + step < List.length pictures ->
    let e = List.nth pictures (i + step) in
    choose st [ e.name ]; view_picture st (path_of st e.name)
  | _ -> ()

(* ---- the clipboard ---- *)

let look_at_clipboard st =
  st.copied <- (match Clipboard.call Clipboard.History with
      | c :: _ -> c.Clipboard.summary
      | [] | exception _ -> "")

let put st item said =
  (match Clipboard.call (Clipboard.Set_item item) with
   | () -> st.message <- said
   | exception e -> st.message <- "not copied: " ^ reason e);
  look_at_clipboard st

let copy st ~cut = match chosen_paths st with
  | [] -> st.message <- "choose what to copy first"
  | paths ->
    put st (Clipboard.Files { paths; cut })
      (Printf.sprintf "%s %s: Paste in another folder" (things (List.length paths)) (if cut then "cut" else "copied"))

let copy_picture st data =
  match
    if String.starts_with ~prefix:"\137PNG" data then data
    else let _, _, png = Images.recode `Png data in png
  with
  | png -> put st (Clipboard.Picture png) "the picture is copied"
  | exception e -> st.message <- "not copied: " ^ reason e

(* ---- work: copies, moves, removals ---- *)

let start st ?source job =
  st.message <- "";
  st.mode <- Working { job; source; before = List.map (fun (e : Gui.entry) -> e.name) st.listing };
  Gui.set_tick (Some 0.02)

let paste_files st paths cut clash =
  match Fileops.paste ~cut ~clash paths st.dir with
  | job -> start st ~source:(Clipboard.Files { paths; cut }) job
  | exception e -> st.mode <- Browse; st.message <- reason e

let write_new st name data =
  match
    let name = Fileops.free_name st.dir name in
    Save.with_open_bin (path_of st name) (fun oc -> output_string oc data); name
  with
  | name -> no_search st; refresh st; choose st [ name ]; st.message <- "pasted as " ^ name
  | exception e -> st.message <- reason e

let paste st =
  match Clipboard.call Clipboard.Get_item with
  | exception e -> st.message <- reason e
  | None -> st.message <- "nothing to paste: Copy or Cut something first"
  | Some (Clipboard.Text s) -> write_new st "pasted.txt" s
  | Some (Clipboard.Picture s) -> write_new st "pasted.png" s
  | Some (Clipboard.Files { paths; cut }) ->
    if cut && List.for_all (fun p -> Filename.dirname p = st.dir) paths then
      st.message <- "it is already here"
    else match Fileops.clashes paths st.dir with
      | [] -> paste_files st paths cut `Keep_both
      | there -> st.mode <- Clash { paths; cut; there }

(* a job ended: what it did said, the new names chosen. What was cut and is
   here is now copied; what could not be moved can be pasted again *)
let ended st { job; source; before } =
  Gui.set_tick None;
  st.mode <- Browse;
  let did = Printf.sprintf "%s %s" (things job.files) job.verb in
  st.message <- (match job.state with
      | `Failed m -> Printf.sprintf "stopped: %s (%s)" m did
      | `Stopped -> Printf.sprintf "stopped: %s" did
      | `Done | `Running -> did);
  (match source with
   | Some (Clipboard.Files { paths; cut = true } as item)
     when (try Clipboard.call Clipboard.Get_item = Some item with _ -> false) ->
     let left = List.filter Sys.file_exists paths in
     let item = if left <> [] then Clipboard.Files { paths = left; cut = true }
       else Clipboard.Files { paths = List.map (fun p -> path_of st (Filename.basename p)) paths; cut = false } in
     (try Clipboard.call (Clipboard.Set_item item) with _ -> ())
   | _ -> ());
  if source <> None then no_search st;
  refresh st;
  if st.found <> None then search st;
  if source <> None then
    choose st (List.filter_map (fun (e : Gui.entry) ->
        if List.mem e.name before then None else Some e.name) st.listing);
  look_at_clipboard st

let ask_delete st = match chosen_paths st with
  | [] -> st.message <- "choose what to delete first"
  | paths -> st.mode <- Deleting (paths, Fileops.count paths)

let ask_rename st = match chosen_entries st with
  | [ e ] -> st.mode <- Naming (`Rename e.name, Filename.basename e.name)
  | [] -> st.message <- "choose what to rename first"
  | _ -> st.message <- "one at a time: choose one to rename"

(* the folder of a found entry stays *)
let name_it st what name =
  (match
     if String.contains name '/' then failwith "a name has no /";
     match what with
     | `Folder -> Sys.mkdir (path_of st name) 0o755; name
     | `Rename old ->
       let dir = Filename.dirname old in
       let fresh = if dir = "." then name else dir ^ "/" ^ name in
       if String.lowercase_ascii fresh <> String.lowercase_ascii old && Sys.file_exists (path_of st fresh) then
         failwith (name ^ " is already there");
       Sys.rename (path_of st old) (path_of st fresh); fresh
   with
   | fresh ->
     st.message <- (match what with `Folder -> "new folder " | `Rename _ -> "renamed: ") ^ name;
     no_search st; refresh st; choose st [ fresh ]
   | exception e -> st.message <- reason e);
  st.mode <- Browse

(* ---- the list: clicks and keys ---- *)

let between st a b =
  let names = List.map (fun (e : Gui.entry) -> e.name) (visible st) in
  let a = if List.mem a names then a else b in
  let inside = ref false in
  List.filter (fun n ->
      let edge = n = a || n = b in
      let was = !inside in
      if edge then inside := (if a = b then false else not was);
      edge || was) names

let toggle st name =
  st.chosen <- (if Names.mem name st.chosen then Names.remove name st.chosen else Names.add name st.chosen);
  st.at <- Some name; st.anchor <- Some name

let extend st name =
  (match st.anchor with
   | Some a -> st.chosen <- Names.of_list (between st a name)
   | None -> choose st [ name ]);
  st.at <- Some name

let clicked st (e : Gui.entry) (shift, ctrl) =
  if shift then extend st e.name
  else if ctrl then toggle st e.name
  else if st.clicked = Some e.name && Names.equal st.chosen (Names.singleton e.name) then open_entry st e
  else begin
    (* (one chosen by the window, a folder just left, a file just pasted, is
       not opened by a single click) *)
    choose st [ e.name ]; st.clicked <- Some e.name
  end

(* the arrows: by so many rows ([far]: to an end), the row kept in sight *)
let far = 1_000_000
let move st list_h ~shift by =
  let names = Array.of_list (List.map (fun (e : Gui.entry) -> e.name) (visible st)) in
  let n = Array.length names in
  if n > 0 then begin
    let here = match st.at with
      | Some a -> Option.value ~default:(-1) (Array.find_index (( = ) a) names)
      | None -> -1 in
    let i = if here < 0 then (if by = -1 || by = far then n - 1 else 0)
      else max 0 (min (n - 1) (here + by)) in
    if shift then extend st names.(i) else choose st [ names.(i) ];
    let rows = max 1 (list_h / row - 1) in
    if i < !first_row then scroll_to 1 (i * row)
    else if i >= !first_row + rows then scroll_to 1 ((i - rows + 1) * row)
  end

let select_all st =
  st.chosen <- Names.of_list (List.map (fun (e : Gui.entry) -> e.name) (visible st))

let sort_by st order =
  if st.order = order then st.reverse <- not st.reverse
  else begin st.order <- order; st.reverse <- false end;
  st.listing <- sorted st st.listing;
  st.found <- Option.map (sorted st) st.found

let menu_of st = function
  | `Nothing ->
    [ "New folder", (fun () -> no_search st; st.mode <- Naming (`Folder, ""));
      "Paste", (fun () -> paste st);
      "-", ignore;
      "Choose all", (fun () -> select_all st);
      "Refresh", (fun () -> refresh st) ]
  | `Chosen ->
    let one = match chosen_entries st with [ e ] -> Some e | _ -> None in
    (match one with
     | Some e ->
       ("Open", (fun () -> open_entry st e))
       :: (if e.is_dir then [] else [ "Edit as text", (fun () -> edit st (path_of st e.name)) ])
       @ [ "-", ignore ]
     | None -> [])
    @ [ "Copy", (fun () -> copy st ~cut:false);
        "Cut", (fun () -> copy st ~cut:true);
        "Paste", (fun () -> paste st);
        "Copy the path", (fun () ->
            put st (Clipboard.Text (String.concat "\n" (chosen_paths st))) "the path is copied, as text");
        "-", ignore ]
    @ (if one <> None then [ "Rename", (fun () -> ask_rename st) ] else [])
    @ [ "Delete", (fun () -> ask_delete st) ]

(* ---- what is viewed ---- *)

let draw_viewed ui st path shown list_w list_h =
  let g = ui.Gui.g in
  let right = list_x + list_w in
  let b x w label = Gui.button ui (right - x) (list_y + 2) w label in
  if b 80 72 "Back" then st.mode <- Browse;
  (match shown with
   | Lines _ -> if b 160 72 "Edit" then edit st path
   | Image i ->
     if b 160 72 "Copy" then copy_picture st i.data;
     if b 200 32 ">" then another_picture st path 1;
     if b 240 32 "<" then another_picture st path (-1)
   | Mask _ | Binary -> ());
  ignore (Gfx.text ~bold:true ~max:((list_w - 250) / 8) g (list_x + 4) (list_y + 6) path Gui.foreground);
  Gui.scroll ui 2 list_x (list_y + 32) list_w (list_h - 32) (fun top ->
      match shown with
      | Lines lines ->
        List.iteri (fun i l ->
            let y = top + 4 + i * 18 in
            if y > list_y && y < list_y + list_h then
              ignore (Gui.text ~max:((list_w - 30) / 8) ui (list_x + 8) y
                        (String.map (fun c -> if c = '\t' || c = '\r' then ' ' else c) l)
                        Gui.foreground)) lines;
        18 * List.length lines + 8
      | Mask m ->
        Gfx.draw_mask g (list_x + 8) (top + 8) m 0x1A2228;
        m.Gfx.mask_height + 16
      | Image i ->
        (* as large as fits, never larger than it is *)
        let nw, nh = i.natural in
        let bw = list_w - 32 and bh = list_h - 76 in
        let k = Float.min 1. (Float.min (float bw /. float (max 1 nw)) (float bh /. float (max 1 nh))) in
        let w = max 1 (int_of_float (k *. float nw)) and h = max 1 (int_of_float (k *. float nh)) in
        (match i.drawn with
         | Some (size, _) when size = (w, h) -> ()
         | _ ->
           (* (one that cannot be read is not asked for again at every frame) *)
           i.drawn <- Some ((w, h), match Images.decode ~width:w ~height:h i.data with
             | p -> Some p.Images.image
             | exception e -> st.message <- reason e; None));
        (match i.drawn with
         | Some (_, Some image) -> Picture.draw g (list_x + 8 + (bw - w) / 2) (top + 8) image
         | _ -> ignore (Gfx.text g (list_x + 8) (top + 6) "This picture cannot be read." Gui.muted));
        ignore (Gfx.text g (list_x + 8) (top + h + 14)
                  (Printf.sprintf "%d x %d, %s%s" nw nh (Gui.size_text (String.length i.data))
                     (if k < 1. then Printf.sprintf ", shown at %.0f%%" (100. *. k) else "")) Gui.muted);
        h + 36
      | Binary ->
        ignore (Gfx.text g (list_x + 8) (top + 6)
                  "Not text: data. A program (.byte) is started by Open." Gui.muted);
        30)

(* ---- the entries ---- *)

let draw_entries ui st list_w list_h modifiers =
  let g = ui.Gui.g in
  let right = list_x + list_w - 14 in
  let size_x = right - 80 and kind_x = right - 210 in
  (* the heads: a click sorts *)
  let head x w label order =
    let over = Gui.hovered ui x list_y w row in
    Gfx.fill g x list_y w row (if over then 0xC9D6E2 else 0xDFE6EC);
    ignore (Gfx.text ~bold:true g (x + 8) (list_y + 3)
              (if st.order <> order then label
               else label ^ if st.reverse then " \xe2\x86\x91" else " \xe2\x86\x93") Gui.foreground);
    let px, py = ui.Gui.press in
    if ui.Gui.clicked && over && px >= x && px < x + w && py >= list_y && py < list_y + row then
      sort_by st order in
  head list_x (kind_x - list_x) (if st.found <> None then "   Found" else "   Name") Name;
  head kind_x (size_x - kind_x) "Kind" Kind;
  head size_x (list_x + list_w - size_x) "Size" Size;
  let es = visible st in
  let box_y = list_y + row and box_h = list_h - row in
  let on_row = ref false in
  Gui.scroll ui 1 list_x box_y list_w box_h (fun top ->
      first_row := (box_y + row - top) / row;
      List.iteri (fun i (e : Gui.entry) ->
          let y = top + i * row in
          if y > box_y - row && y < box_y + box_h then begin
            let x = list_x + 1 and w = list_w - 13 in
            let selected = Names.mem e.name st.chosen in
            let over = Gui.hovered ui x y w row in
            if selected then Gfx.fill g x y w row Gui.accent
            else if over then Gfx.fill g x y w row 0xDCE6EF;
            let ink = if selected then 0xFFFFFF else Gui.foreground
            and pale = if selected then 0xFFFFFF else Gui.muted in
            (* its box: one more, without Ctrl *)
            Gfx.rect g (x + 7) (y + 5) 12 12 pale;
            if selected then Gfx.fill g (x + 10) (y + 8) 6 6 0xFFFFFF;
            ignore (Gfx.text ~max:((kind_x - x - 40) / 8) g (x + 31) (y + 3)
                      (if e.is_dir then e.name ^ "/" else match link_at st.dir e with
                         | Some text -> e.name ^ " \u{2192} " ^ text
                         | None -> e.name) ink);
            ignore (Gfx.text ~max:15 g (kind_x + 8) (y + 3) (kind_name e) pale);
            if not e.is_dir then begin
              let s = Gui.size_text e.size in
              ignore (Gfx.text g (right - 6 - 8 * String.length s) (y + 3) s pale)
            end;
            let px, py = ui.Gui.press in
            if st.mode = Browse && ui.Gui.clicked && over
               && px >= x && py >= y && px < x + w && py < y + row then begin
              ui.Gui.field <- -1;
              if px < x + 24 then toggle st e.name else clicked st e modifiers
            end;
            if Gui.right_clicked ui x y w row then begin
              on_row := true;
              if st.mode = Browse && not selected then choose st [ e.name ]
            end
          end) es;
      if es = [] then
        ignore (Gfx.text g (list_x + 8) (top + 4)
                  (if st.searching <> [] then "(looking...)"
                   else if st.filter <> "" then "(nothing of that name)" else "(empty)") Gui.muted);
      row * List.length es + 4);
  if st.mode = Browse && Gui.right_clicked ui list_x box_y list_w box_h then begin
    ui.Gui.field <- -1;
    if not !on_row then choose st [];
    st.menu <- menu_of st (if !on_row then `Chosen else `Nothing);
    Gui.open_menu ui 3 (List.map fst st.menu)
  end

(* ---- the bottom: a question, the work going on, or the state ---- *)

let draw_bottom ui st by list_w h =
  let x = list_x + 10 in
  let cells = (list_w - 20) / 8 in
  Gui.panel ui list_x by list_w h;
  let title s = ignore (Gui.text ~bold:true ~max:cells ui x (by + 10) s Gui.foreground) in
  let more s = ignore (Gui.text ~max:46 ui x (by + 36) s Gui.muted) in
  let b dx w label = Gui.button ui (list_x + dx) (by + 32) w label in
  let typed k = List.mem k ui.Gui.keys in
  match st.mode with
  | Naming (what, name) ->
    title (match what with `Folder -> "New folder:" | `Rename n -> "Rename " ^ n ^ " to:");
    ui.Gui.field <- 5;
    let name = Gui.text_field ui 5 x (by + 32) 380 name in
    st.mode <- Naming (what, name);
    let ok = b 400 80 "OK" || typed "\r" || typed "\n" in
    if b 486 80 "Cancel" || typed "\027" then begin st.mode <- Browse; ui.Gui.field <- -1 end
    else if ok && String.trim name <> "" then begin
      name_it st what (String.trim name); ui.Gui.field <- -1
    end
  | Deleting (paths, n) ->
    let all = if n >= 1000 then "1000 things or more" else things n in
    title (match paths with
        | [ p ] when n = 1 -> Printf.sprintf "Delete %s?" p
        | [ p ] -> Printf.sprintf "Delete the folder %s and what is in it, %s?" p all
        | l when List.length l = n -> Printf.sprintf "Delete these %d?" n
        | l -> Printf.sprintf "Delete these %d and what is in them, %s?" (List.length l) all);
    more "It cannot be undone.";
    if b 400 80 "Delete" then start st (Fileops.delete paths)
    else if b 486 80 "Cancel" || typed "\027" then st.mode <- Browse
  | Clash { paths; cut; there } ->
    title (match there with
        | [ p ] -> Printf.sprintf "%s is already here." (Filename.basename p)
        | l -> Printf.sprintf "%d of these names are already here." (List.length l));
    more "Replace: a folder keeps its other files.";
    if b 390 92 "Keep both" then paste_files st paths cut `Keep_both
    else if b 488 80 "Replace" then paste_files st paths cut `Replace
    else if b 574 76 "Cancel" || typed "\027" then st.mode <- Browse
  | Working w ->
    Fileops.run ~now:Mynos.uptime 0.04 w.job;
    title w.job.current;
    more (Printf.sprintf "%s %s%s" (things w.job.files) w.job.verb
            (if w.job.bytes = 0L then ""
             else Printf.sprintf ", %.1f MB" (Int64.to_float w.job.bytes /. 1048576.)));
    if b 400 80 "Stop" || typed "\027" then Fileops.stop w.job;
    if w.job.state <> `Running then ended st w
  | Network -> ignore (Netplace.draw_bottom ui ~x ~y:by ~cells)
  | Browse | Viewing _ ->
    let info = match st.mode, chosen_entries st with
      | Viewing _, _ -> ""
      | _, [ e ] when e.is_dir -> path_of st e.name ^ "/: a folder (Open enters it)"
      | _, [ e ] ->
        let kind, opener = Kinds.of_name e.name in
        Printf.sprintf "%s: %s, %s" (path_of st e.name) kind
          (match opener with
           | Kinds.Run -> "Open starts it"
           | Recordings -> "Open shows it in Recordings"
           | Picture | Text -> "Open shows it"
           | Package (_, name) -> "Open gives it to " ^ name)
      | _, [] ->
        let n = List.length (visible st) in
        if st.found <> None then
          Printf.sprintf "%d found below %s%s" n st.dir
            (if st.searching <> [] then ", looking..." else if n >= most_found then " (the first ones)" else "")
        else if st.filter <> "" then
          Printf.sprintf "%d here. Enter looks in the folders below too." n
        else Printf.sprintf "%d entries. Click to choose, again to open; the right button: a menu." n
      | _, l ->
        let total = List.fold_left (fun n (e : Gui.entry) -> n +. float e.size) 0. l in
        Printf.sprintf "%d chosen%s" (List.length l)
          (if List.exists (fun (e : Gui.entry) -> e.is_dir) l then ""      (* not counted inside *)
           else if total < 1e9 then ", " ^ Gui.size_text (int_of_float total)
           else Printf.sprintf ", %.1f GB" (total /. 1073741824.)) in
    ignore (Gui.text ~max:cells ui x (by + 10) info Gui.foreground);
    ignore (Gui.text ~max:cells ui x (by + 34) st.message Gui.muted)

(* ---- the keys ---- *)

let search_field = 6

let keys ui st list_h =
  let in_field = ui.Gui.field = search_field in
  let list_key = function
    | "\r" | "\n" -> (match chosen_entries st with [ e ] -> open_entry st e | _ -> ())
    | "\127" | "\b" -> go st (Gui.parent st.dir)
    | "\027[3~" -> ask_delete st
    | "\003" -> copy st ~cut:false
    | "\024" -> copy st ~cut:true
    | "\022" -> paste st
    | "\001" -> select_all st
    | "\006" -> ui.Gui.field <- search_field
    | "\027[H" -> move st list_h ~shift:false (- far)
    | "\027[F" -> move st list_h ~shift:false far
    | _ -> () in
  List.iter (fun k ->
      let arrow ~shift by = ui.Gui.field <- -1; move st list_h ~shift by in
      let page = max 1 (list_h / row - 2) in
      match st.mode, k with
      | Browse, "\027[A" -> arrow ~shift:false (-1)
      | Browse, "\027[B" -> arrow ~shift:false 1
      | Browse, "\027[1;2A" -> arrow ~shift:true (-1)
      | Browse, "\027[1;2B" -> arrow ~shift:true 1
      | Browse, "\027[5~" -> arrow ~shift:false (- page)
      | Browse, "\027[6~" -> arrow ~shift:false page
      | Browse, "\027" ->
        if st.filter <> "" || in_field then begin no_search st; ui.Gui.field <- -1 end else choose st []
      | Browse, ("\r" | "\n") when in_field -> search st
      | Browse, k when not in_field -> list_key k
      | Viewing _, ("\027" | "\127" | "\b") when not in_field -> st.mode <- Browse
      | Viewing (p, Image _), "\027[D" when not in_field -> another_picture st p (-1)
      | Viewing (p, Image _), "\027[C" when not in_field -> another_picture st p 1
      | _ -> ()) ui.Gui.keys

(* ---- the window ---- *)

let () =
  let start = if Array.length Sys.argv > 1 then Sys.argv.(1) else "/" in
  let st = { dir = "/"; listing = []; order = Name; reverse = false; chosen = Names.empty; at = None;
             anchor = None; clicked = None; filter = ""; found = None; searching = []; mode = Browse; menu = [];
             copied = ""; message = ""; services = []; procs = []; last_poll = -10. } in
  go st (if Fileops.is_dir start then start else "/");
  let had_focus = ref false in
  Gui.run ~title:"Files" ~tick:1.0 ~resizable:(860, 400) width height () (fun ui () ->
      (* resizable: the size as it is now *)
      let width = Gui.width ui and height = Gui.height ui in
      let list_w = width - side_w - 16 and list_h = height - 180 in
      let g = ui.Gui.g in
      let modifiers = Gui.modifiers ui in
      List.iter (fun (box, offset) -> Gui.scroll_to ~content:(offset + 100000) ui box offset) !scroll_asked;
      scroll_asked := [];
      let now = Mynos.uptime () in
      if now -. st.last_poll > 2. then begin
        st.services <- (try Mynos.registered () with _ -> st.services);
        st.procs <- (try Mynos.processes () with _ -> st.procs);
        st.last_poll <- now
      end;
      (* back to this window: what other programs changed meanwhile *)
      if ui.Gui.focused && not !had_focus then begin
        look_at_clipboard st;
        if st.mode = Browse then refresh st
      end;
      had_focus := ui.Gui.focused;
      let busy = match st.mode with Working _ -> true | _ -> false in
      if st.searching <> [] then begin
        let until = now +. 0.04 in
        while st.searching <> [] && (search_on st; Mynos.uptime () < until) do () done;
        Gui.set_tick (if st.searching <> [] then Some 0.02 else None);
        if st.searching = [] then st.found <- Option.map (sorted st) st.found
      end;
      (* the header: where, and the search *)
      Gfx.fill g 0 0 width 34 0x1B3A57;
      Gui.label ~colour:0xFFFFFF ~bold:true ui 12 9 "Files";
      ignore (Gfx.text ~max:((width - 330) / 8) g 70 9 st.dir 0xB8C7D3);
      let filter = Gui.text_field ui search_field (width - 248) 5 240 st.filter in
      if filter = "" && ui.Gui.field <> search_field then
        ignore (Gfx.text g (width - 240) 9 "Search (Ctrl-F)" Gui.muted);
      if filter <> st.filter && not busy then begin
        st.filter <- filter; st.found <- None; st.searching <- []; choose st []; scroll_to 1 0;
        (match st.mode with Viewing _ -> st.mode <- Browse | _ -> ())
      end;
      (* the places, and what serves the one shown *)
      Gui.panel ui 8 40 (side_w - 8) (height - 48);
      Gui.label ~colour:Gui.muted ~bold:true ui 18 48 "Places";
      let here = st.dir and ps = places () in
      let in_net = st.mode = Network in
      List.iteri (fun i (p, label) ->
          if Gui.list_item ui 10 (70 + i * 24) (side_w - 12) ~selected:(p = here && not in_net) label && not busy then
            go st p) ps;
      let ny = 70 + List.length ps * 24 in
      if Gui.list_item ui 10 ny (side_w - 12) ~selected:in_net "Network  shared folders" && not busy
         && not in_net then begin
        no_search st; choose st []; st.mode <- Network;
        if Netplace.(locked (fun () -> st.hosts)) = None || Netplace.(locked (fun () -> st.at)) = None then Netplace.look ()
      end;
      let said_at = max 160 (ny + 36) in
      let said = (Gui.paragraph ~colour:Gui.muted ui 18 said_at (side_w - 28)
                (if in_net then "The network: the machines that share files (SMB), found by mDNS and NetBIOS. A folder opened is served by smbfs, at /net."
                 else served st st.dir)) in
      (* a drive that can be taken out: let go (as the command eject) *)
      (match place_of st.dir with
       | place, service when not in_net && Filename.dirname place = "/mnt" && place <> "/mnt/disk0"
                             && Gui.button ui 18 (said_at + said + 8) 64 "Eject" && not busy ->
         (match Fs.call (Fs.connect service) Fs.Finish with
          | () -> go st (Users.home ()); st.message <- Filename.basename place ^ " can be taken out"
          | exception Ipc.Remote_error (_, m) -> st.message <- "Not ejected: " ^ m
          | exception _ -> st.message <- "Not ejected: its service does not answer")
       | _ -> ());
      if st.copied <> "" then begin
        ignore (Gfx.text g 18 (height - 64) "Clipboard:" Gui.muted);
        ignore (Gfx.text ~max:19 g 18 (height - 46) st.copied Gui.foreground)
      end;
      (* the toolbar *)
      let b x w label = Gui.button ui (list_x + x) 42 w label && not busy in
      let in_net = st.mode = Network in
      let fb x w label = b x w label && not in_net in
      if b 0 48 "Up" then (if in_net then ignore (Netplace.up ()) else go st (Gui.parent st.dir));
      if fb 54 64 "Open" then (match chosen_entries st with [ e ] -> open_entry st e | _ -> ());
      if fb 124 104 "New folder" then begin no_search st; st.mode <- Naming (`Folder, "") end;
      if fb 234 72 "Rename" then ask_rename st;
      if fb 312 72 "Delete" then ask_delete st;
      if fb 390 56 "Copy" then copy st ~cut:false;
      if fb 452 48 "Cut" then copy st ~cut:true;
      if fb 506 64 "Paste" then paste st;
      if b 576 76 "Refresh" then begin
        if in_net then Netplace.look () else (refresh st; look_at_clipboard st)
      end;
      (* this frame's keys: the list's, unless a menu is open *)
      if st.menu = [] then keys ui st (list_h - row);
      (match st.mode with
       | Viewing (path, shown) -> draw_viewed ui st path shown list_w list_h
       | Network ->
         (match Netplace.draw ui ~x:list_x ~y:list_y ~w:list_w ~h:list_h with
          | Some (`Host h) -> Netplace.choose_host h
          | Some (`Share sh) -> (match Netplace.open_chosen sh with Some p -> go st p | None -> ())
          | None -> ());
         Gui.set_tick (if Netplace.busy () then Some 0.2 else None)
       | _ -> draw_entries ui st list_w list_h modifiers);
      (* a share being opened (smbfs): entered once mounted *)
      (match Netplace.arrived () with Some p -> go st p | None -> ());
      let by = list_y + list_h + 10 in
      draw_bottom ui st by list_w (height - by - 8);
      if st.menu <> [] then begin
        let items = st.menu in
        match Gui.menu ui 3 with
        | Some i -> st.menu <- []; (snd (List.nth items i)) ()
        | None -> if not (Gui.menu_open 3) then st.menu <- []
      end);
  (* closed while it copied: no half file stays *)
  match st.mode with Working w -> Fileops.stop w.job | _ -> ()
