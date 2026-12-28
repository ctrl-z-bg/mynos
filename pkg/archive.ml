(* The packages' archives read by pieces: see archive.mli. The gunzip is the
   runtime's (mynos-runtime/gunzip_stubs.c), called by name (Caps). *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

type entry = { name : string; kind : char; mode : int; link : string; size : int }

(* [read b off len]: up to len bytes, 0 at the end *)
type contents = { read : bytes -> int -> int -> int; piece : bytes; mutable left : int }

(* (large: read and written by turns on the same FAT disk, 12 MB took 11 s in
   pieces of 64 KB, against 3 for the reading and the writing alone) *)
let piece_size = 512 * 1024

let with_reader ~compression path f =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (e, _, _) -> raise (Sys_error (path ^ ": " ^ Unix.error_message e))
  | fd ->
    Fun.protect ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ()) (fun () ->
        f (match compression with
            | "none" ->
              let rec read b off len =
                try Unix.read fd b off len with
                | Unix.Unix_error (Unix.EINTR, _, _) -> read b off len
                | Unix.Unix_error (e, _, _) -> raise (Sys_error (path ^ ": " ^ Unix.error_message e)) in
              read
            | "gzip" ->
              let gunzip = Caps.call1 "caml_mynos_gunzip_open" fd in
              (fun b off len ->
                 try Caps.call4 "caml_mynos_gunzip_read" gunzip b off len
                 with Failure m -> raise (Bad m))
            | c -> bad "a compression this pkg does not know: %s" c))

(* up to [len] bytes, fewer only at the end *)
let rec fill read b off len =
  if len = 0 then 0
  else match read b off len with
    | 0 -> 0
    | n -> n + fill read b (off + n) (len - n)

let cut () = bad "the archive is cut short"

(* the next piece of the contents, in [c.piece]: its length, 0 at the end *)
let next c =
  if c.left = 0 then 0
  else match c.read c.piece 0 (min c.left piece_size) with
    | 0 -> cut ()
    | n -> c.left <- c.left - n; n

let rec copy c oc =
  match next c with
  | 0 -> ()
  | n -> output oc c.piece 0 n; copy c oc

let text c =
  if c.left > 8 * 1024 * 1024 then bad "a text of %d bytes" c.left;
  let b = Bytes.create c.left in
  if fill c.read b 0 c.left < c.left then cut ();
  c.left <- 0;
  Bytes.unsafe_to_string b

let rec skip c = if next c > 0 then skip c

(* a pax header's records: "LENGTH KEY=VALUE\n" *)
let pax data =
  let size = String.length data in
  let rec go i acc =
    if i >= size then acc
    else match String.index_from_opt data i ' ' with
      | None -> acc
      | Some sp ->
        let len = match int_of_string_opt (String.sub data i (sp - i)) with
          | Some l when l > sp - i + 1 && i + l <= size -> l
          | _ -> bad "a damaged pax header" in
        let record = String.sub data (sp + 1) (len - (sp - i) - 2) in
        let acc = match String.index_opt record '=' with
          | Some e -> (String.sub record 0 e, String.sub record (e + 1) (String.length record - e - 1)) :: acc
          | None -> acc in
        go (i + len) acc in
  go 0 []

let iter ~compression path f =
  with_reader ~compression path (fun read ->
      let head = Bytes.create 512 and piece = Bytes.create piece_size in
      let field off len =
        let s = Bytes.sub_string head off len in
        match String.index_opt s '\000' with Some i -> String.sub s 0 i | None -> s in
      let octal what off len =
        match String.trim (field off len) with
        | "" -> 0
        | t -> (match int_of_string_opt ("0o" ^ t) with
            | Some n when n >= 0 -> n
            | _ -> bad "a damaged header, or a file too large for this pkg (its %s: %S)" what t) in
      let rec go ext =
        match fill read head 0 512 with
        | 0 -> ()
        | n when n < 512 -> cut ()
        | _ when field 0 100 = "" ->
          (* (the end's blocks of zeros, and what a gzip has after: its trailer) *)
          while read piece 0 piece_size > 0 do () done
        | _ ->
          let size = octal "size" 124 12 in
          let c = { read; piece; left = size } in
          let ext = match Bytes.get head 156 with
            | 'x' -> pax (text c)
            | 'g' -> ext
            | kind ->
              let name = field 0 100 and prefix = field 345 155 in
              let name = if prefix = "" then name else prefix ^ "/" ^ name in
              let name = Option.value (List.assoc_opt "path" ext) ~default:name in
              let link = Option.value (List.assoc_opt "linkpath" ext) ~default:(field 157 100) in
              f { name; kind; mode = octal "mode" 100 8; link; size } c;
              [] in
          skip c;
          let pad = (512 - size land 511) land 511 in
          if fill read head 0 pad = pad then go ext in
      go [])

let parts name =
  let parts = List.filter (fun p -> p <> "" && p <> ".") (String.split_on_char '/' name) in
  if List.mem ".." parts || (name <> "" && name.[0] = '/') then
    bad "the archive names a file outside its directory: %s" name;
  parts
