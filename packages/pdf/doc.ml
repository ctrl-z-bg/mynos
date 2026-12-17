(* A document: its pages (the page tree, 7.7.3, with the attributes a page
   inherits: Resources, MediaBox, CropBox, Rotate), its title, its outline
   (bookmarks, 12.3.3) and links. *)

open Pdfobj

type page = {
  dict : dict;
  resources : dict;
  media : float * float * float * float;   (* x0, y0, x1, y1, ordered *)
  crop : float * float * float * float;
  rotate : int;                            (* 0, 90, 180, 270 *)
  num : int;                               (* its object's number (links name it) *)
}

type t = {
  file : Pdffile.t;
  pages : page array;
  catalog : dict;
}

let box f v =
  match Pdffile.nums f v with
  | [| a; b; c; d |] -> Some (min a c, min b d, max a c, max b d)
  | _ -> None

let pages_of f catalog =
  let acc = ref [] in
  let seen = Hashtbl.create 64 in
  let rec walk v inherited depth =
    let num = match v with Ref (n, _) -> n | _ -> -1 in
    if depth > 64 || (num >= 0 && Hashtbl.mem seen num) then ()
    else begin
      if num >= 0 then Hashtbl.replace seen num ();
      let d = Pdffile.dict f v in
      let pick k = match find d k with Null -> List.assoc_opt k inherited | x -> Some x in
      let inherited = List.filter_map (fun k -> Option.map (fun x -> (k, x)) (pick k))
          [ "Resources"; "MediaBox"; "CropBox"; "Rotate" ] in
      let kids = Pdffile.get f d "Kids" in
      match Pdffile.get_name f d "Type", kids with
      | Some "Pages", Array a | None, Array a -> Array.iter (fun k -> walk k inherited (depth + 1)) a
      | _ ->
        let get k = Option.value (List.assoc_opt k inherited) ~default:Null in
        let media = Option.value (box f (get "MediaBox")) ~default:(0., 0., 612., 792.) in
        let crop = match box f (get "CropBox") with
          | Some (a, b, c, d) ->
            let (ma, mb, mc, md) = media in
            let c' = (max a ma, max b mb, min c mc, min d md) in
            let (x0, y0, x1, y1) = c' in
            if x1 > x0 && y1 > y0 then c' else media
          | None -> media in
        let rotate = ((int (Pdffile.resolve f (get "Rotate")) mod 360) + 360) mod 360 / 90 * 90 in
        acc := { dict = d; resources = Pdffile.dict f (get "Resources"); media; crop; rotate; num } :: !acc
    end in
  walk (find catalog "Pages") [] 0;
  Array.of_list (List.rev !acc)

(* no page tree (a file cut short before its catalog): the page objects
   found, in their numbers' order, each with what its parents give *)
let loose_pages f =
  let nums = Hashtbl.fold (fun n _ acc -> n :: acc) f.Pdffile.xref [] |> List.sort compare in
  let rec inherited d k depth =
    match find d k with
    | Null when depth < 16 -> (match Pdffile.resolve f (find d "Parent") with Dict p -> inherited p k (depth + 1) | _ -> Null)
    | v -> v in
  List.filter_map (fun n ->
      match Pdffile.fetch f n with
      | Dict d when find d "Type" = Name "Page" ->
        let media = Option.value (box f (inherited d "MediaBox" 0)) ~default:(0., 0., 612., 792.) in
        let crop = Option.value (box f (inherited d "CropBox" 0)) ~default:media in
        let rotate = ((int (Pdffile.resolve f (inherited d "Rotate" 0)) mod 360) + 360) mod 360 / 90 * 90 in
        Some { dict = d; resources = Pdffile.dict f (inherited d "Resources" 0); media; crop; rotate; num = n }
      | _ -> None) nums
  |> Array.of_list

let of_file file =
  let catalog = Pdffile.dict file (Pdfobj.find file.Pdffile.trailer "Root") in
  let pages = pages_of file catalog in
  let pages =
    if Array.length pages > 0 || file.Pdffile.repaired then pages
    else begin
      (* a page tree that leads nowhere: read the file again by scanning *)
      Pdffile.repair file;
      pages_of file (Pdffile.dict file (Pdfobj.find file.Pdffile.trailer "Root"))
    end in
  let pages = if Array.length pages > 0 then pages else loose_pages file in
  { file; pages; catalog = Pdffile.dict file (Pdfobj.find file.Pdffile.trailer "Root") }

let of_string ?password s = of_file (Pdffile.of_string ~setup:(Crypt.install ?password) s)

(* the page's size as shown: its crop box, turned *)
let size p =
  let (x0, y0, x1, y1) = p.crop in
  if p.rotate mod 180 = 90 then (y1 -. y0, x1 -. x0) else (x1 -. x0, y1 -. y0)

(* ---- text strings (7.9.2.2): PDFDocEncoding or UTF-16BE, as UTF-8 ---- *)

let text_string s =
  let n = String.length s in
  let b = Buffer.create n in
  if n >= 2 && s.[0] = '\254' && s.[1] = '\255' then begin
    let i = ref 2 in
    while !i + 1 < n do
      let u = (Char.code s.[!i] lsl 8) lor Char.code s.[!i + 1] in
      i := !i + 2;
      if u >= 0xD800 && u < 0xDC00 && !i + 1 < n then begin
        let lo = (Char.code s.[!i] lsl 8) lor Char.code s.[!i + 1] in
        i := !i + 2;
        Glyphs.utf8 b (0x10000 + ((u - 0xD800) lsl 10) + (lo - 0xDC00))
      end else Glyphs.utf8 b u
    done
  end else if n >= 3 && s.[0] = '\239' && s.[1] = '\187' && s.[2] = '\191' then Buffer.add_substring b s 3 (n - 3)
  else
    String.iter (fun c ->
        let code = Char.code c in
        if code < 128 then Buffer.add_char b c
        else match Glyphs.unicode_of_name Pdf_tables.pdf_doc.(code) with
          | Some u -> Glyphs.utf8 b u
          | None -> Glyphs.utf8 b code) s;
  Buffer.contents b

let title d =
  match Pdffile.get d.file (Pdffile.dict d.file (Pdfobj.find d.file.Pdffile.trailer "Info")) "Title" with
  | Str s when s <> "" -> Some (text_string s)
  | _ -> None

(* ---- destinations (12.3.2): a page's index and a height on it ---- *)

let page_index d v =
  match v with
  | Ref (n, _) -> Array.find_index (fun p -> p.num = n) d.pages
  | Int i when i >= 0 && i < Array.length d.pages -> Some i
  | _ -> None

let rec dest d v depth =
  if depth > 8 then None
  else match Pdffile.resolve d.file v with
    | Array a when Array.length a >= 1 ->
      (match page_index d a.(0) with
       | Some i ->
         let top = match Array.length a >= 2, Pdffile.resolve d.file a.(1) with
           | true, Name "XYZ" when Array.length a >= 4 -> Pdfobj.to_float (Pdffile.resolve d.file a.(3))
           | true, Name ("FitH" | "FitBH") when Array.length a >= 3 -> Pdfobj.to_float (Pdffile.resolve d.file a.(2))
           | true, Name "FitR" when Array.length a >= 6 -> Pdfobj.to_float (Pdffile.resolve d.file a.(5))
           | _ -> None in
         Some (i, top)
       | None -> None)
    | Dict dd -> dest d (Pdfobj.find dd "D") (depth + 1)
    | Name n | Str n -> named d n depth
    | _ -> None

(* a named destination: the catalog's /Dests, or the name tree /Names /Dests *)
and named d n depth =
  let f = d.file in
  match Pdffile.get f (Pdffile.get_dict f d.catalog "Dests") n with
  | Null ->
    let rec tree node depth' =
      if depth' > 32 then None
      else
        let nd = Pdffile.dict f node in
        let in_names = match Pdffile.get f nd "Names" with
          | Array a ->
            let rec look i = if i + 1 >= Array.length a then None
              else match Pdffile.resolve f a.(i) with
                | Str k when k = n -> Some a.(i + 1)
                | _ -> look (i + 2) in
            look 0
          | _ -> None in
        match in_names with
        | Some v -> Some v
        | None ->
          match Pdffile.get f nd "Kids" with
          | Array kids ->
            Array.fold_left (fun acc k ->
                match acc with
                | Some _ -> acc
                | None ->
                  let kd = Pdffile.dict f k in
                  let inside = match Pdffile.get f kd "Limits" with
                    | Array [| lo; hi |] ->
                      (match Pdffile.resolve f lo, Pdffile.resolve f hi with
                       | Str lo, Str hi -> n >= lo && n <= hi
                       | _ -> true)
                    | _ -> true in
                  if inside then tree k (depth' + 1) else None) None kids
          | _ -> None in
    (match tree (Pdfobj.find (Pdffile.get_dict f d.catalog "Names") "Dests") 0 with
     | Some v -> dest d v (depth + 1)
     | None -> None)
  | v -> dest d v (depth + 1)

(* ---- the outline ---- *)

type item = { label : string; target : (int * float option) option; children : item list }

let outline d =
  let f = d.file in
  let seen = Hashtbl.create 64 in
  let rec items v depth =
    match v with
    | Ref (n, _) when not (Hashtbl.mem seen n) && depth < 32 ->
      Hashtbl.replace seen n ();
      let it = Pdffile.dict f v in
      let label = match Pdffile.get f it "Title" with Str s -> text_string s | _ -> "" in
      let target = match Pdfobj.find it "Dest" with
        | Null ->
          let a = Pdffile.get_dict f it "A" in
          if Pdffile.get_name f a "S" = Some "GoTo" then dest d (Pdfobj.find a "D") 0 else None
        | x -> dest d x 0 in
      let children = items (Pdfobj.find it "First") (depth + 1) in
      { label; target; children } :: items (Pdfobj.find it "Next") depth
    | _ -> [] in
  items (Pdfobj.find (Pdffile.get_dict f d.catalog "Outlines") "First") 0

(* ---- links: rectangles of a page and where they go ---- *)

type link = Internal of int * float option | Uri of string

let links d i =
  let f = d.file in
  let p = d.pages.(i) in
  Pdffile.get_array f p.dict "Annots"
  |> Array.to_list
  |> List.filter_map (fun a ->
      match a with
      | Dict ad when Pdffile.get_name f ad "Subtype" = Some "Link" ->
        (match Pdffile.nums f (Pdfobj.find ad "Rect") with
         | [| x0; y0; x1; y1 |] ->
           let r = (min x0 x1, min y0 y1, max x0 x1, max y0 y1) in
           let target =
             match Pdfobj.find ad "Dest" with
             | Null ->
               let act = Pdffile.get_dict f ad "A" in
               (match Pdffile.get_name f act "S" with
                | Some "GoTo" -> Option.map (fun (i, y) -> Internal (i, y)) (dest d (Pdfobj.find act "D") 0)
                | Some "URI" -> (match Pdffile.get f act "URI" with Str u -> Some (Uri u) | _ -> None)
                | _ -> None)
             | x -> Option.map (fun (i, y) -> Internal (i, y)) (dest d x 0) in
           Option.map (fun t -> (r, t)) target
         | _ -> None)
      | _ -> None)
