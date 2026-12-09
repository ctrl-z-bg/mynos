(* What the clipboard holds: the last item copied, and those before it.
   No IPC here: clipboard_service.ml serves it, tests/clipboard tests it. *)

open Clipboard

let max_text = 1 lsl 20 and max_picture = 4 lsl 20
let max_items = 20 and max_bytes = 8 lsl 20

type kept = { number : int; item : item }

(* [items]: the last copied first; the first is what is pasted if
   [current] (a program may copy "", nothing: then none is, and they stay) *)
type t = { mutable items : kept list; mutable current : bool; mutable next : int }

let create () = { items = []; current = false; next = 1 }

let size = function
  | Text s | Picture s -> String.length s
  | Files { paths; _ } -> List.fold_left (fun n p -> n + String.length p + 1) 0 paths

let png = "\137PNG\r\n\026\n"

let check = function
  | Text s -> if String.length s > max_text then failwith "more than 1 MB"
  | Picture s ->
    if String.length s > max_picture then failwith "a picture of more than 4 MB";
    if not (String.starts_with ~prefix:png s) then failwith "a picture is a PNG file's bytes"
  | Files { paths; _ } as f ->
    if paths = [] then failwith "no files";
    if List.exists Filename.is_relative paths then failwith "files by their whole path";
    if size f > max_text then failwith "more than 1 MB of paths"

(* at most so many, and so many bytes; the first stays whatever its size *)
let bounded items =
  let rec go n bytes = function
    | [] -> []
    | k :: rest ->
      let bytes = bytes + size k.item in
      if n > 0 && (n >= max_items || bytes > max_bytes) then []
      else k :: go (n + 1) bytes rest in
  go 0 0 items

let cut k = match k.item with Files { cut; _ } -> cut | Text _ | Picture _ -> false

let set t item =
  if item = Text "" then begin
    t.items <- List.filter (fun k -> not (cut k)) t.items;
    t.current <- false
  end else begin
    check item;
    (* the same thing again moves to the front; files cut are for one paste *)
    let others = List.filter (fun k -> k.item <> item && not (cut k)) t.items in
    t.items <- bounded ({ number = t.next; item } :: others);
    t.next <- t.next + 1;
    t.current <- true
  end

let get t = match t.items with k :: _ when t.current -> Some k.item | _ -> None

let text t = match get t with
  | Some (Text s) -> s
  | Some (Files { paths; _ }) -> String.concat "\n" paths
  | Some (Picture _) | None -> ""

let choose t number = match List.find_opt (fun k -> k.number = number) t.items with
  | Some k -> set t k.item
  | None -> failwith "no longer there"

let forget t = t.items <- []; t.current <- false

(* a text's first words on one line: up to 80 characters, of its first 400
   bytes; what is not UTF-8 shows as the replacement character *)
let first_words s =
  let b = Buffer.create 80 in
  let n = min 400 (String.length s) in
  let rec go i chars space =
    if i < n && chars < 80 then
      match s.[i] with
      | ' ' | '\n' | '\t' | '\r' -> go (i + 1) chars (chars > 0)
      | _ ->
        let d = String.get_utf_8_uchar s i in
        let u = Uchar.utf_decode_uchar d in
        if space then Buffer.add_char b ' ';
        if Uchar.to_int u < 32 || Uchar.to_int u = 127 then Buffer.add_char b '.'
        else Buffer.add_utf_8_uchar b u;
        go (i + Uchar.utf_decode_length d) (chars + if space then 2 else 1) false in
  go 0 0 false;
  Buffer.contents b

(* a PNG's width and height are in its first chunk *)
let picture_size s =
  if String.length s < 24 then "a picture"
  else
    let be o = (String.get_uint16_be s o lsl 16) lor String.get_uint16_be s (o + 2) in
    Printf.sprintf "a picture, %d x %d" (be 16) (be 20)

let summary = function
  | Text s -> first_words s
  | Picture s -> picture_size s
  | Files { paths; cut } ->
    let some = List.filteri (fun i _ -> i < 8) paths in
    (if cut then "cut: " else "")
    ^ first_words (String.concat ", " (List.map Filename.basename some))
    ^ (if List.compare_length_with paths 8 > 0
       then Printf.sprintf " and %d more" (List.length paths - 8) else "")

let kind = function Text _ -> "text" | Files _ -> "files" | Picture _ -> "picture"

let history t =
  List.map (fun k ->
      { id = k.number; kind = kind k.item; summary = summary k.item; size = size k.item }) t.items
