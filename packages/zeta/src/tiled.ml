(* Tiled's maps for the build (msxdsl's World.from_tmx): a small XML
   reader, then the map's tile layer (CSV), its tileset (an external .tsx
   or inline: bool properties, animations), its objects. *)

exception Error of string

let err fmt = Printf.ksprintf (fun m -> raise (Error m)) fmt

(* ---------------------------------------------------------------- XML *)

type node = { tag : string; attrs : (string * string) list; kids : node list; text : string }

let unescape s =
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let rec go i =
    if i < n then
      if s.[i] = '&' then
        match String.index_from_opt s i ';' with
        | Some j ->
          (match String.sub s (i + 1) (j - i - 1) with
           | "lt" -> Buffer.add_char b '<' | "gt" -> Buffer.add_char b '>' | "amp" -> Buffer.add_char b '&'
           | "quot" -> Buffer.add_char b '"' | "apos" -> Buffer.add_char b '\''
           | e when String.length e > 1 && e.[0] = '#' ->
             let v = if e.[1] = 'x' then int_of_string ("0" ^ String.sub e 1 (String.length e - 1))
               else int_of_string (String.sub e 1 (String.length e - 1)) in
             if v < 128 then Buffer.add_char b (Char.chr v)
           | _ -> ());
          go (j + 1)
        | None -> Buffer.add_char b '&'; go (i + 1)
      else (Buffer.add_char b s.[i]; go (i + 1)) in
  go 0; Buffer.contents b

(* the first [p] in [s] from [i] *)
let find s p i =
  let n = String.length s and m = String.length p in
  let rec go j = if j + m > n then None else if String.sub s j m = p then Some j else go (j + 1) in
  go i

(* the document's root element; comments, the prologue and DOCTYPE skipped *)
let parse name s =
  let n = String.length s in
  let i = ref 0 in
  let fail m = err "%s: %s (at byte %d)" name m !i in
  let skip_ws () = while !i < n && (s.[!i] = ' ' || s.[!i] = '\n' || s.[!i] = '\t' || s.[!i] = '\r') do incr i done in
  let starts p = !i + String.length p <= n && String.sub s !i (String.length p) = p in
  let skip_to p = match find s p !i with Some j -> i := j + String.length p | None -> fail ("no " ^ p) in
  let name_ () =
    let j = !i in
    while !i < n && (match s.[!i] with 'a'..'z' | 'A'..'Z' | '0'..'9' | '_' | '-' | ':' | '.' -> true | _ -> false) do incr i done;
    if j = !i then fail "a name expected";
    String.sub s j (!i - j) in
  let rec element () =
    (* at '<' *)
    incr i;
    let tag = name_ () in
    let attrs = ref [] in
    let rec at () =
      skip_ws ();
      if starts "/>" then (i := !i + 2; true)
      else if starts ">" then (incr i; false)
      else begin
        let a = name_ () in
        skip_ws (); if not (starts "=") then fail "= expected"; incr i; skip_ws ();
        let q = s.[!i] in
        if q <> '"' && q <> '\'' then fail "a quoted value expected";
        incr i;
        let j = !i in
        while !i < n && s.[!i] <> q do incr i done;
        attrs := (a, unescape (String.sub s j (!i - j))) :: !attrs;
        incr i; at ()
      end in
    let empty = at () in
    if empty then { tag; attrs = List.rev !attrs; kids = []; text = "" }
    else begin
      let kids = ref [] and text = Buffer.create 16 in
      let rec content () =
        if !i >= n then fail ("</" ^ tag ^ "> missing")
        else if starts "<!--" then (skip_to "-->"; content ())
        else if starts "<![CDATA[" then begin
          let j = !i + 9 in skip_to "]]>"; Buffer.add_string text (String.sub s j (!i - 3 - j)); content ()
        end
        else if starts "</" then (skip_to ">")
        else if starts "<?" then (skip_to "?>"; content ())
        else if s.[!i] = '<' then (kids := element () :: !kids; content ())
        else begin
          let j = !i in
          while !i < n && s.[!i] <> '<' do incr i done;
          Buffer.add_string text (unescape (String.sub s j (!i - j))); content ()
        end in
      content ();
      { tag; attrs = List.rev !attrs; kids = List.rev !kids; text = Buffer.contents text }
    end in
  let rec root () =
    skip_ws ();
    if starts "<?" then (skip_to "?>"; root ())
    else if starts "<!--" then (skip_to "-->"; root ())
    else if starts "<!" then (skip_to ">"; root ())
    else if starts "<" then element ()
    else fail "no element" in
  root ()

let attr (x : node) k = List.assoc_opt k x.attrs
let iattr x k d = match attr x k with Some v -> (try int_of_string v with _ -> d) | None -> d
let fattr x k = match attr x k with Some v -> (try float_of_string v with _ -> 0.) | None -> 0.
let kids (x : node) t = List.filter (fun k -> k.tag = t) x.kids
let kid x t = match kids x t with k :: _ -> Some k | [] -> None

(* ---------------------------------------------------------------- the map *)

type map = {
  width : int; height : int;                 (* tiles *)
  cells : int array;                          (* the tile's number in the tileset (gid - firstgid), 0 for none *)
  props : (int * string list) list;           (* a tile's true bool properties *)
  anims : (int * int list * int) list;        (* a tile, its frames, frames a step at 60 Hz *)
  objects : (string * int * int * (string * int) list) list;   (* kind, x, y in map pixels (top-left), int/bool properties *)
}

let read ~read_file path =
  let root = parse path (read_file path) in
  if root.tag <> "map" then err "%s: not a Tiled map" path;
  let ts = match kid root "tileset" with Some t -> t | None -> err "%s: no tileset" path in
  let first = iattr ts "firstgid" 1 in
  let tsn = match attr ts "source" with
    | Some src ->
      let p = if Filename.is_relative src then Filename.concat (Filename.dirname path) src else src in
      parse p (read_file p)
    | None -> ts in
  let props = ref [] and anims = ref [] in
  List.iter (fun t ->
      let id = iattr t "id" 0 in
      (match kid t "properties" with
       | Some ps ->
         let on = List.filter_map (fun p ->
             let v = String.lowercase_ascii (Option.value (attr p "value") ~default:"true") in
             if List.mem v [ "false"; "0"; "" ] then None
             else Option.map String.lowercase_ascii (attr p "name")) (kids ps "property") in
         if on <> [] then props := (id, on) :: !props
       | None -> ());
      match kid t "animation" with
      | Some a ->
        let fr = List.map (fun f -> iattr f "tileid" 0, iattr f "duration" 100) (kids a "frame") in
        (match List.sort_uniq compare (List.map snd fr) with
         | [ d ] -> anims := (id, List.map fst fr, max 1 (Mml.fround (float_of_int d *. 60. /. 1000.))) :: !anims
         | _ -> err "%s: tile %d: frames of different durations" path id)
      | None -> ()) (kids tsn "tile");
  let lay = match kid root "layer" with Some l -> l | None -> err "%s: no tile layer" path in
  let data = match kid lay "data" with Some d -> d | None -> err "%s: no layer data" path in
  if attr data "encoding" <> Some "csv" then err "%s: only the CSV layer encoding (Tiled: Map Properties, Tile Layer Format)" path;
  let w = iattr lay "width" 0 and h = iattr lay "height" 0 in
  let vals = List.filter_map (fun x -> let x = String.trim x in if x = "" then None else Some (int_of_string x land 0x1FFFFFFF))
      (String.split_on_char ',' data.text) in
  if List.length vals <> w * h then err "%s: %d cells for %d x %d" path (List.length vals) w h;
  let cells = Array.of_list (List.map (fun v -> if v = 0 then 0 else v - first) vals) in
  let tw = iattr root "tilewidth" 8 and th = iattr root "tileheight" 8 in
  let objects = List.concat_map (fun og ->
      List.filter_map (fun o ->
          match (match attr o "type" with Some t -> Some t | None -> match attr o "class" with Some c -> Some c | None -> attr o "name") with
          | None | Some "" -> None
          | Some kind ->
            let x = fattr o "x" *. 8. /. float_of_int tw and y = fattr o "y" *. 8. /. float_of_int th in
            let y = if attr o "gid" <> None then y -. (match attr o "height" with Some _ -> fattr o "height" | None -> float_of_int th) *. 8. /. float_of_int th else y in
            let ps = match kid o "properties" with
              | Some ps -> List.filter_map (fun p ->
                  let v = match attr p "value" with Some v -> v | None -> p.text in
                  match Option.value (attr p "type") ~default:"string", attr p "name" with
                  | "bool", Some nm -> Some (nm, if String.lowercase_ascii v = "true" then 1 else 0)
                  | ("int" | "string"), Some nm -> (try Some (nm, int_of_string v) with _ -> None)
                  | _ -> None) (kids ps "property")
              | None -> [] in
            Some (kind, int_of_float x, int_of_float y, ps)) (kids og "object")) (kids root "objectgroup") in
  { width = w; height = h; cells; props = !props; anims = !anims; objects }
