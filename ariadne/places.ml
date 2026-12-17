(* Ariadne's history and bookmarks (its "places"): the pages visited, each
   with its title, how often and when last; the pages bookmarked, in the
   order they were. Kept here as tables (the window writes them to /home/user:
   the history a line a visit, appended; the bookmarks a file rewritten);
   the address bar's suggestions ranked from them, by how often and how
   lately a page was visited ("frecency", as browsers rank), bookmarks
   first among equals. No input or output here (the core's rule) *)

type visit = { url : string; mutable title : string; mutable visits : int; mutable last : float }
type bookmark = { burl : string; mutable btitle : string; added : float }

let lock = Mutex.create ()
let visits : (string, visit) Hashtbl.t = Hashtbl.create 256
let bookmarks : bookmark list ref = ref []          (* the last added first *)
let gen = ref 0                                     (* one more at each change *)
(* one more each time a page is visited the first time (or the history is
   read): what :visited matches changed *)
let visited_gen = Atomic.make 0

(* the most pages kept: past it, those visited longest ago dropped *)
let max_visits = 20000

(* a field of a line: no tabs, no line breaks *)
let clean s = String.map (fun c -> if c = '\t' || c = '\n' || c = '\r' then ' ' else c) s

(* the pages worth keeping: the web's and files; not about:, data:,
   javascript:, blob: *)
let kept url = match Url.scheme_of url with Some ("http" | "https" | "file") -> true | _ -> false

(* a visit (or a page's title learnt later: [count] false); the line the
   history file gets for it *)
let visit ?(count = true) ~now url title =
  let url = fst (Url.strip_fragment url) and title = String.trim (clean title) in
  if not (kept url) then None
  else Mutex.protect lock (fun () ->
      (match Hashtbl.find_opt visits url with
       | Some v ->
         if count then (v.visits <- v.visits + 1; v.last <- now);
         if title <> "" then v.title <- title
       | None -> Hashtbl.replace visits url { url; title; visits = (if count then 1 else 0); last = now }; Atomic.incr visited_gen);
      incr gen;
      Some (Printf.sprintf "%s\t%.0f\t%s\t%s\n" (if count then "V" else "T") now (clean url) title))

(* the history file read: its lines, V (a visit), T (a title), E (a page,
   after a rewrite: its visits and last visit) *)
let load_history text =
  Atomic.incr visited_gen;
  Mutex.protect lock (fun () ->
      List.iter (fun line ->
          match String.split_on_char '\t' line with
          | [ k; t; url; title ] ->
            let t = Option.value (float_of_string_opt t) ~default:0. in
            (match k, Hashtbl.find_opt visits url with
             | "V", Some v -> v.visits <- v.visits + 1; v.last <- Float.max v.last t; if title <> "" then v.title <- title
             | "V", None -> Hashtbl.replace visits url { url; title; visits = 1; last = t }
             | "T", Some v -> if title <> "" then v.title <- title
             | "T", None -> Hashtbl.replace visits url { url; title; visits = 0; last = t }
             | _ -> ())
          | [ "E"; t; n; url; title ] ->
            let t = Option.value (float_of_string_opt t) ~default:0. and n = Option.value (int_of_string_opt n) ~default:1 in
            (match Hashtbl.find_opt visits url with
             | Some v -> v.visits <- v.visits + n; v.last <- Float.max v.last t; if v.title = "" then v.title <- title
             | None -> Hashtbl.replace visits url { url; title; visits = n; last = t })
          | _ -> ()) (String.split_on_char '\n' text);
      incr gen)

(* the history as one line a page (a rewrite: the file grown past twice
   its pages' lines), the most lately visited first, [max_visits] of them *)
let history_text () =
  Mutex.protect lock (fun () ->
      let l = List.sort (fun a b -> compare b.last a.last) (List.of_seq (Hashtbl.to_seq_values visits)) in
      let l = List.filteri (fun i _ -> i < max_visits) l in
      if List.length l < Hashtbl.length visits then begin
        Hashtbl.reset visits; List.iter (fun v -> Hashtbl.replace visits v.url v) l
      end;
      String.concat "" (List.map (fun v -> Printf.sprintf "E\t%.0f\t%d\t%s\t%s\n" v.last v.visits v.url v.title) l))
let history_size () = Mutex.protect lock (fun () -> Hashtbl.length visits)

(* bookmarks: B lines, the order they were added *)
let load_bookmarks text =
  Mutex.protect lock (fun () ->
      bookmarks := List.rev (List.filter_map (fun line ->
          match String.split_on_char '\t' line with
          | [ "B"; t; url; title ] -> Some { burl = url; btitle = title; added = Option.value (float_of_string_opt t) ~default:0. }
          | _ -> None) (String.split_on_char '\n' text));
      incr gen)
let bookmarks_text () =
  Mutex.protect lock (fun () ->
      String.concat "" (List.rev_map (fun b -> Printf.sprintf "B\t%.0f\t%s\t%s\n" b.added (clean b.burl) (clean b.btitle)) !bookmarks))
(* a page in the history: a link to it matches :visited *)
let visited url = let url = fst (Url.strip_fragment url) in
  Mutex.protect lock (fun () -> Hashtbl.mem visits url)
let bookmarked url = let url = fst (Url.strip_fragment url) in
  Mutex.protect lock (fun () -> List.exists (fun b -> b.burl = url) !bookmarks)
let bookmark ~now url title =
  let url = fst (Url.strip_fragment url) in
  Mutex.protect lock (fun () ->
      if not (List.exists (fun b -> b.burl = url) !bookmarks) then begin
        bookmarks := { burl = url; btitle = String.trim (clean title); added = now } :: !bookmarks; incr gen
      end)
let unbookmark url =
  let url = fst (Url.strip_fragment url) in
  Mutex.protect lock (fun () -> bookmarks := List.filter (fun b -> b.burl <> url) !bookmarks; incr gen)
let all_bookmarks () = Mutex.protect lock (fun () -> !bookmarks)
let recent n = Mutex.protect lock (fun () ->
    List.filteri (fun i _ -> i < n) (List.sort (fun a b -> compare b.last a.last) (List.of_seq (Hashtbl.to_seq_values visits))))

(* ---- the address bar's suggestions ---- *)

(* small letters (ASCII), for matching *)
let low = String.lowercase_ascii
(* (sub, small letters, in s, any case: no copies, each keystroke goes
   through every page) *)
let contains s sub =
  let n = String.length s and m = String.length sub in
  let rec same i j = j >= m || (Char.lowercase_ascii s.[i + j] = sub.[j] && same i (j + 1)) in
  let rec at i = i + m <= n && (same i 0 || at (i + 1)) in
  m = 0 || at 0

(* a URL without its scheme and www.: what one types of it *)
let bare url =
  let u = match String.index_opt url ':' with
    | Some i when i + 3 <= String.length url && String.sub url i 3 = "://" -> String.sub url (i + 3) (String.length url - i - 3)
    | _ -> url in
  if String.starts_with ~prefix:"www." u then String.sub u 4 (String.length u - 4) else u

(* a page's weight from its visits, more the more lately (Firefox's
   frecency buckets: 4 days, 2 weeks, a month, 3 months) *)
let frecency ~now v =
  let days = (now -. v.last) /. 86400. in
  let w = if days < 4. then 100. else if days < 14. then 70. else if days < 31. then 50. else if days < 90. then 30. else 10. in
  w *. float (max 1 v.visits)

(* the pages for what is typed: each of its words in the page's address
   or title; those whose address starts with it first (the host typed),
   then by weight, a bookmark as a page visited ten times; at most [n]:
   (url, title, bookmarked) *)
let suggest ?(n = 8) ~now typed =
  let words = List.filter (( <> ) "") (String.split_on_char ' ' (low (String.trim typed))) in
  if words = [] then []
  else Mutex.protect lock (fun () ->
      let marked = Hashtbl.create 16 in
      List.iter (fun b -> Hashtbl.replace marked b.burl b) !bookmarks;
      let cands = Hashtbl.create 64 in
      let consider url title =
        if List.for_all (fun w -> contains url w || contains title w) words then begin
          let v = Hashtbl.find_opt visits url in
          let star = Hashtbl.mem marked url in
          let base = match v with Some v -> frecency ~now v | None -> 0. in
          let score = base +. (if star then 1000. else 0.) in
          let first = String.starts_with ~prefix:(low (String.trim typed)) (low (bare url)) in
          Hashtbl.replace cands url (first, score, title, star)
        end in
      Hashtbl.iter (fun url v -> consider url v.title) visits;
      List.iter (fun b -> if not (Hashtbl.mem cands b.burl) then consider b.burl b.btitle) !bookmarks;
      let l = List.of_seq (Hashtbl.to_seq cands) in
      let l = List.sort (fun (u1, (f1, s1, _, _)) (u2, (f2, s2, _, _)) ->
          match compare f2 f1 with 0 -> (match compare s2 s1 with 0 -> compare (String.length u1) (String.length u2) | c -> c) | c -> c) l in
      List.filteri (fun i _ -> i < n) l |> List.map (fun (u, (_, _, t, star)) -> (u, t, star)))
