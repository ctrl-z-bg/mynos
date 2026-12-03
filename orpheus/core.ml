(* Orpheus's core: what has no input or output (the media files of a
   folder, times as they are shown, a video fitted to the window), built
   and checked on the host too (make test). *)

(* the extensions of the files mediad plays (Media.type_of_name's) *)
let extensions =
  [ ".mp3"; ".ogg"; ".oga"; ".opus"; ".flac"; ".wav"; ".m4a"; ".aac"; ".mp4"; ".m4v";
    ".webm"; ".mkv"; ".mka"; ".ogv" ]

let is_media name =
  let n = String.lowercase_ascii name in
  List.exists (Filename.check_suffix n) extensions

(* a folder's media, by name (as a listing has them: name, is a folder),
   sorted as people read numbers: "2 x" before "10 x" *)
let natural_compare a b =
  let a = String.lowercase_ascii a and b = String.lowercase_ascii b in
  let la = String.length a and lb = String.length b in
  let digit c = c >= '0' && c <= '9' in
  let rec number s i = if i < String.length s && digit s.[i] then number s (i + 1) else i in
  let rec go i j =
    if i >= la || j >= lb then compare (la - i) (lb - j)
    else if digit a.[i] && digit b.[j] then begin
      let ei = number a i and ej = number b j in
      (* (leading zeros apart: the longer number the greater) *)
      let strip s k e = let rec z k = if k < e - 1 && s.[k] = '0' then z (k + 1) else k in z k in
      let si = strip a i ei and sj = strip b j ej in
      let c = compare (ei - si) (ej - sj) in
      if c <> 0 then c
      else let c = compare (String.sub a si (ei - si)) (String.sub b sj (ej - sj)) in
        if c <> 0 then c else go ei ej
    end
    else if a.[i] <> b.[j] then compare a.[i] b.[j]
    else go (i + 1) (j + 1) in
  go 0 0

let media_of entries =
  entries
  |> List.filter_map (fun (name, is_dir) -> if not is_dir && is_media name then Some name else None)
  |> List.sort natural_compare

(* a time shown: m:ss, h:mm:ss from an hour on; unknown: --:-- *)
let time_text = function
  | None -> "--:--"
  | Some t when Float.is_nan t || t < 0. -> "--:--"
  | Some t ->
    let s = int_of_float t in
    if s >= 3600 then Printf.sprintf "%d:%02d:%02d" (s / 3600) (s / 60 mod 60) (s mod 60)
    else Printf.sprintf "%d:%02d" (s / 60) (s mod 60)

(* a picture of w x h fitted into a box of bw x bh, its proportions kept,
   centred: x, y (in the box), width, height *)
let fit ~w ~h ~bw ~bh =
  if w <= 0 || h <= 0 || bw <= 0 || bh <= 0 then (0, 0, 0, 0)
  else
    let fw, fh =
      if w * bh <= h * bw then (max 1 (w * bh / h), bh)   (* taller than the box: its height *)
      else (bw, max 1 (h * bw / w)) in
    ((bw - fw) / 2, (bh - fh) / 2, fw, fh)

(* the volume's steps (0 to 100) *)
let volume_step v d = max 0 (min 100 (v + d))

(* the next or previous of a list, around its ends *)
let neighbour l x d =
  let n = List.length l in
  match List.find_index (( = ) x) l with
  | Some i when n > 0 -> Some (List.nth l (((i + d) mod n + n) mod n))
  | _ -> None

(* ---- playlists (Orpheus 3) ---- *)

let is_playlist name =
  let n = String.lowercase_ascii name in
  Filename.check_suffix n ".m3u" || Filename.check_suffix n ".m3u8"

(* an M3U playlist's entries: each a file's path (relative to the
   playlist's folder dir, or absolute) and its title (#EXTINF's, if it
   says one); comments, blank lines and URLs left out *)
let parse_m3u ~dir text =
  let text =
    if String.length text >= 3 && String.sub text 0 3 = "\xEF\xBB\xBF" then String.sub text 3 (String.length text - 3)
    else text in
  let lines = String.split_on_char '\n' text |> List.map (fun l ->
      let l = if String.ends_with ~suffix:"\r" l then String.sub l 0 (String.length l - 1) else l in
      String.trim l) in
  let title_of l =
    (* #EXTINF:seconds,Title *)
    match String.index_opt l ',' with
    | Some i -> let t = String.trim (String.sub l (i + 1) (String.length l - i - 1)) in if t = "" then None else Some t
    | None -> None in
  let rec go title acc = function
    | [] -> List.rev acc
    | l :: rest when l = "" -> go title acc rest
    | l :: rest when String.length l >= 8 && String.uppercase_ascii (String.sub l 0 8) = "#EXTINF:" -> go (title_of l) acc rest
    | l :: rest when l.[0] = '#' -> go title acc rest
    | l :: rest when String.contains l ':' && (match String.index_opt l ':' with Some i -> i > 1 | None -> false) ->
      go None acc rest                                    (* (a URL: not a file) *)
    | l :: rest ->
      let l = String.map (fun c -> if c = '\\' then '/' else c) l in
      let path = if l.[0] = '/' then l else Filename.concat dir l in
      go None ((path, title) :: acc) rest in
  go None [] lines

(* the next or previous entry, without going around: None at the ends *)
let step l x d =
  match List.find_index (( = ) x) l with
  | Some i when i + d >= 0 && i + d < List.length l -> Some (List.nth l (i + d))
  | _ -> None
