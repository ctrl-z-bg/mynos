(* Clipboard: what was copied (mynos-0bvw.2), the last first, which is what
   Paste gives; a click on one copies it again. Below, the last one: its
   text, the files' paths, the picture. Forget all empties it: a password
   copied stays there otherwise, until the machine stops. *)

type shown =
  | Nothing
  | Lines of string list
  | Image of { natural : int * int; data : string; mutable drawn : ((int * int) * Gfx.image option) option }

type st = {
  mutable items : Clipboard.copied list;
  mutable last : int;                         (* the number of the one shown below *)
  mutable shown : shown;
  mutable message : string;
}

let reason = function
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error _ -> "the clipboard service does not answer"
  | e -> Printexc.to_string e

(* a text's first lines: it may be 1 MB *)
let lines s =
  let s = if String.length s > 20000 then String.sub s 0 20000 ^ "..." else s in
  String.split_on_char '\n' s

let look st =
  match Clipboard.call Clipboard.History with
  | exception e -> st.items <- []; st.message <- reason e
  | items ->
    st.items <- items;
    let last = match items with c :: _ -> c.Clipboard.id | [] -> 0 in
    if last <> st.last then begin
      st.last <- last;
      st.shown <- (match Clipboard.call Clipboard.Get_item with
          | Some (Clipboard.Text s) -> Lines (lines s)
          | Some (Clipboard.Files { paths; _ }) -> Lines paths
          | Some (Clipboard.Picture data) ->
            (match Images.size data with
             | natural -> Image { natural; data; drawn = None }
             | exception e -> Lines [ "This picture cannot be read: " ^ reason e ])
          | None | exception _ -> Nothing)
    end

let () =
  let st = { items = []; last = 0; shown = Nothing; message = "" } in
  Gui.run ~title:"Clipboard" ~tick:1.0 ~resizable:(420, 340) 560 460 () (fun ui () ->
      look st;
      let g = ui.Gui.g in
      let w = Gui.width ui and h = Gui.height ui in
      Gfx.fill g 0 0 w 34 0x1B3A57;
      Gui.label ~colour:0xFFFFFF ~bold:true ui 12 9 "Clipboard";
      if Gui.button ~h:24 ui (w - 108) 5 100 "Forget all" then begin
        (match Clipboard.call Clipboard.Forget with
         | () -> st.message <- "forgotten"
         | exception e -> st.message <- reason e);
        look st
      end;
      let list_h = (h - 100) / 2 in
      Gui.scroll ui 1 8 42 (w - 16) list_h (fun top ->
          List.iteri (fun i (c : Clipboard.copied) ->
              let y = top + i * 22 in
              let size = Gui.size_text c.size in
              let selected = i = 0 && st.shown <> Nothing in
              if Gui.list_item ui 9 y (w - 30 - 8 * 18) ~selected c.summary && i > 0 then begin
                (match Clipboard.call (Clipboard.Choose c.id) with
                 | () -> st.message <- "copied again: Paste gives it"
                 | exception e -> st.message <- reason e);
                look st;
                Gui.scroll_to ui 1 0
              end;
              ignore (Gfx.text g (w - 24 - 8 * 17) (y + 3) c.kind Gui.muted);
              ignore (Gfx.text g (w - 24 - 8 * String.length size) (y + 3) size Gui.muted)) st.items;
          if st.items = [] then
            ignore (Gfx.text g 16 (top + 4) "(nothing was copied)" Gui.muted);
          22 * List.length st.items + 4);
      let y = 42 + list_h + 8 in
      let box_h = h - y - 30 in
      Gui.scroll ui 2 8 y (w - 16) box_h (fun top ->
          match st.shown with
          | Nothing ->
            ignore (Gfx.text g 16 (top + 4) "Nothing to paste." Gui.muted); 24
          | Lines l ->
            List.iteri (fun i s ->
                let ly = top + 4 + i * 18 in
                if ly > y - 18 && ly < y + box_h then
                  ignore (Gfx.text ~max:((w - 44) / 8) g 16 ly
                            (String.map (fun c -> if c < ' ' then ' ' else c) s) Gui.foreground)) l;
            18 * List.length l + 8
          | Image i ->
            let nw, nh = i.natural in
            let k = Float.min 1. (Float.min (float (w - 44) /. float (max 1 nw)) (float (box_h - 18) /. float (max 1 nh))) in
            let iw = max 1 (int_of_float (k *. float nw)) and ih = max 1 (int_of_float (k *. float nh)) in
            (match i.drawn with
             | Some (size, _) when size = (iw, ih) -> ()
             | _ -> i.drawn <- Some ((iw, ih), match Images.decode ~width:iw ~height:ih i.data with
                 | p -> Some p.Images.image
                 | exception e -> st.message <- reason e; None));
            (match i.drawn with
             | Some (_, Some image) -> Picture.draw g 16 (top + 6) image
             | _ -> ());
            ih + 12);
      ignore (Gui.text ~max:((w - 24) / 8) ui 12 (h - 22)
                (if st.message <> "" then st.message
                 else "The first is what Paste gives. Click another to copy it again.") Gui.muted))
