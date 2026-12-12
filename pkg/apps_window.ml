(* Applications: the installed packages that open a window (package.json's
   "run"), in the graphical session; a click starts one. The menu's
   Applications opens it. The list is read at the start and whenever the
   window gets the focus back (after Packages installed something): not
   at every frame, which would keep the packages' files open while pkg
   removes them (packages_window.ml). The applications are under the
   categories of the copy of the index on /home/user (mynos-944j), those that
   have one; with no categories there, one list. *)

open Pkgdb

let width = 460 and height = 420
let row_h = 44

type app = { name : string; description : string; run : string list }

let apps () =
  List.filter_map (fun name ->
      match manifest name with
      | Some { run = _ :: _ as run; description; _ } -> Some { name; description; run }
      | _ -> None)
    (installed_names ())

(* the rows: a category's title, then its applications *)
type row = Head of string | App of app

let head_h = 28

let rows () =
  let list = apps () in
  match cached_categories () with
  | [] -> List.map (fun a -> App a) list
  | cs ->
    let index = cached_index () in
    let category_of (a : app) = match List.find_opt (fun (e : entry) -> e.name = a.name) index with
      | Some e -> e.category | None -> "" in
    List.concat_map (fun (c, xs) ->
        if xs = [] then [] else Head c.title :: List.map (fun a -> App a) xs)
      (group cs category_of list)

let row_height = function Head _ -> head_h | App _ -> row_h

type state = { mutable list : row list; mutable focused : bool }

let () =
  let st = { list = rows (); focused = true } in
  Gui.run ~title:"Applications" ~resizable:(300, 220) width height st (fun ui st ->
      (* resizable: the size as it is now *)
      let width = Gui.width ui and height = Gui.height ui in
      if ui.Gui.focused && not st.focused then st.list <- rows ();
      st.focused <- ui.Gui.focused;
      let g = ui.Gui.g in
      Gui.label ~bold:true ui 12 10 "Applications";
      let list_h = height - 84 in
      if st.list = [] then
        ignore (Gui.paragraph ~colour:Gui.muted ui 12 40 (width - 24)
                  "No application is installed yet. Packages installs them: \
                   mines, paint, wiki, zmachine...")
      else
        Gui.scroll ui 1 8 34 (width - 16) list_h (fun top ->
            let w = width - 16 - 14 in
            ignore (List.fold_left (fun y r ->
                (match r with
                 | Head title ->
                   Gui.label ~bold:true ~colour:Gui.muted ui 12 (y + 8) title;
                   Gfx.fill g 12 (y + head_h - 3) (w - 8) 1 0xD5DBE1
                 | App a ->
                    let over = Gui.hovered ui 8 y w row_h in
                    if over then Gfx.fill g 8 y w row_h 0xDCE6EF;
                    ignore (Gfx.text ~bold:true ~max:((w - 16) / Gfx.char_w) g 16 (y + 5) a.name
                              Gui.foreground);
                    ignore (Gfx.text ~max:((w - 16) / Gfx.char_w) g 16 (y + 5 + Gfx.char_h + 2)
                              a.description Gui.muted);
                    let px, py = ui.Gui.press in
                    if ui.Gui.clicked && over && px >= 8 && px < 8 + w && py >= y && py < y + row_h then
                      (match a.run with
                       | p :: args -> Gui.spawn ~args (program_path p)
                       | [] -> ()));
                y + row_height r) top st.list);
            List.fold_left (fun h r -> h + row_height r) 0 st.list);
      Gui.label ~colour:Gui.muted ui 12 (height - 36) "More in Packages:";
      if Gui.button ui (width - 12 - 120) (height - 42) 120 "Packages" then
        Gui.spawn "/bin/packages.byte";
      st)
