(* The HTTP cache (RFC 9111, a private cache: the browser's own), in
   Ariadne's memory: GET answers kept by URL (and the request headers
   their Vary names), fresh ones answered from it, stale ones with a
   validator asked again conditionally (If-None-Match, If-Modified-Since:
   a 304 freshens the kept answer). No I/O: Loader calls the network. *)

type answer = {
  status : int;
  reason : string;
  headers : (string * string) list;      (* names in lower case *)
  body : string;
}

type entry = {
  key : string;
  vary : (string * string option) list;  (* Vary's request headers, their values then *)
  mutable a : answer;
  mutable stored_at : float;             (* the answer's response time *)
  mutable used : int;                    (* for dropping the least recently used *)
}

let max_bytes = ref (128 * 1024 * 1024)
let table : (string, entry list) Hashtbl.t = Hashtbl.create 256
let bytes = ref 0
let clock = ref 0
let lock = Mutex.create ()

let lower = String.lowercase_ascii
let header k (h : (string * string) list) = List.assoc_opt k h
let size a = String.length a.body + List.fold_left (fun n (k, v) -> n + String.length k + String.length v) 64 a.headers

(* Cache-Control's directives: (name, value) *)
let directives v =
  String.split_on_char ',' v
  |> List.filter_map (fun d ->
      let d = String.trim d in
      if d = "" then None
      else match String.index_opt d '=' with
        | Some i ->
          let v = String.trim (String.sub d (i + 1) (String.length d - i - 1)) in
          let v = if String.length v >= 2 && v.[0] = '"' && v.[String.length v - 1] = '"' then String.sub v 1 (String.length v - 2) else v in
          Some (lower (String.trim (String.sub d 0 i)), Some v)
        | None -> Some (lower d, None))
let cc h = match header "cache-control" h with Some v -> directives v | None -> []
let has d l = List.mem_assoc d l
let seconds d l = match List.assoc_opt d l with Some (Some v) -> int_of_string_opt v | _ -> None

(* an HTTP-date (RFC 9110 5.6.7: IMF-fixdate; RFC 850's and asctime's
   too), as seconds since the epoch *)
let http_date s =
  let months = [ "jan"; "feb"; "mar"; "apr"; "may"; "jun"; "jul"; "aug"; "sep"; "oct"; "nov"; "dec" ] in
  let month m = let rec go i = function [] -> None | x :: r -> if x = lower m then Some i else go (i + 1) r in go 0 months in
  let words = String.split_on_char ' ' (String.trim s) |> List.filter (( <> ) "") in
  let parts = match words with
    | [ _; d; m; y; t; _ ] -> Some (d, m, y, t)                          (* Sun, 06 Nov 1994 08:49:37 GMT *)
    | [ _; dmy; t; _ ] ->                                                (* Sunday, 06-Nov-94 08:49:37 GMT *)
      (match String.split_on_char '-' dmy with
       | [ d; m; y ] -> Some (d, m, (match int_of_string_opt y with Some n when n < 70 -> string_of_int (2000 + n) | Some n when n < 100 -> string_of_int (1900 + n) | _ -> y), t)
       | _ -> None)
    | [ _; m; d; t; y ] -> Some (d, m, y, t)                             (* Sun Nov  6 08:49:37 1994 *)
    | _ -> None in
  match parts with
  | None -> None
  | Some (d, m, y, t) ->
    match int_of_string_opt d, month m, int_of_string_opt y, String.split_on_char ':' t with
    | Some d, Some m, Some y, [ hh; mm; ss ] ->
      (match int_of_string_opt hh, int_of_string_opt mm, int_of_string_opt ss with
       | Some hh, Some mm, Some ss ->
         (* days since the epoch (a civil-from-days inverse) *)
         let y' = if m < 2 then y - 1 else y in
         let era = (if y' >= 0 then y' else y' - 399) / 400 in
         let yoe = y' - era * 400 in
         let mp = (m + 10) mod 12 in   (* (m from 0: March the year's first) *)
         let doy = (153 * mp + 2) / 5 + d - 1 in
         let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy in
         let days = era * 146097 + doe - 719468 in
         Some (float_of_int (days * 86400 + hh * 3600 + mm * 60 + ss))
       | _ -> None)
    | _ -> None

(* may an answer be kept (9111 3)? *)
let storable ~(req : (string * string) list) (a : answer) =
  let rc = cc req and c = cc a.headers in
  List.mem a.status [ 200; 203; 204; 300; 301; 308; 404; 410 ]
  && not (has "no-store" rc) && not (has "no-store" c)
  && header "authorization" req = None
  && (match header "vary" a.headers with Some v -> String.trim v <> "*" | None -> true)
  && (has "max-age" c || header "expires" a.headers <> None || has "public" c
      || header "last-modified" a.headers <> None || header "etag" a.headers <> None)

(* its freshness lifetime (4.2.1), seconds; the heuristic's (4.2.2): a
   tenth of its age since last modified, at most a day *)
let lifetime (a : answer) =
  let c = cc a.headers in
  if has "no-cache" c then 0.
  else match seconds "max-age" c with
    | Some n -> float_of_int n
    | None ->
      let date = Option.bind (header "date" a.headers) http_date in
      match header "expires" a.headers with
      | Some e -> (match http_date e, date with
          | Some e, Some d -> Float.max 0. (e -. d)
          | _ -> 0.)                             (* an Expires that is no date: expired *)
      | None ->
        match Option.bind (header "last-modified" a.headers) http_date, date with
        | Some lm, Some d when d > lm -> Float.min 86400. ((d -. lm) /. 10.)
        | _ -> 0.

(* its current age (4.2.3) *)
let age e ~now =
  let given = match header "age" e.a.headers with Some v -> Option.value (int_of_string_opt (String.trim v)) ~default:0 | None -> 0 in
  float_of_int given +. Float.max 0. (now -. e.stored_at)

let strip_fragment u = match String.index_opt u '#' with Some i -> String.sub u 0 i | None -> u

let vary_of ~req (a : answer) =
  match header "vary" a.headers with
  | None -> []
  | Some v -> String.split_on_char ',' v |> List.map (fun n -> let n = lower (String.trim n) in (n, header n req))
              |> List.filter (fun (n, _) -> n <> "")

let drop_lru () =
  while !bytes > !max_bytes && Hashtbl.length table > 0 do
    let oldest = Hashtbl.fold (fun _ l acc -> List.fold_left (fun acc e ->
        match acc with Some o when o.used <= e.used -> acc | _ -> Some e) acc l) table None in
    match oldest with
    | None -> bytes := 0
    | Some o ->
      let l = List.filter (fun e -> e != o) (Option.value (Hashtbl.find_opt table o.key) ~default:[]) in
      if l = [] then Hashtbl.remove table o.key else Hashtbl.replace table o.key l;
      bytes := !bytes - size o.a
  done

let store ~url ~req ~now (a : answer) =
  if storable ~req a then
    Mutex.protect lock (fun () ->
        let key = strip_fragment url in
        let vary = vary_of ~req a in
        let others = List.filter (fun e -> if e.vary = vary then (bytes := !bytes - size e.a; false) else true)
            (Option.value (Hashtbl.find_opt table key) ~default:[]) in
        incr clock;
        (* (its cookies set once, by the network's answer: not again from here) *)
        let a = { a with headers = List.filter (fun (k, _) -> k <> "set-cookie") a.headers } in
        Hashtbl.replace table key ({ key; vary; a; stored_at = now; used = !clock } :: others);
        bytes := !bytes + size a;
        drop_lru ())

(* an unsafe method's answer (4.4): the URL's kept answers gone *)
let invalidate url = Mutex.protect lock (fun () ->
    let key = strip_fragment url in
    List.iter (fun e -> bytes := !bytes - size e.a) (Option.value (Hashtbl.find_opt table key) ~default:[]);
    Hashtbl.remove table key)

(* the kept answer the request may use, whether it is fresh, and the
   conditional request's headers (none: no validator) *)
let lookup ~url ~req ~now =
  Mutex.protect lock (fun () ->
      match List.find_opt (fun e -> List.for_all (fun (n, v) -> header n req = v) e.vary)
              (Option.value (Hashtbl.find_opt table (strip_fragment url)) ~default:[]) with
      | None -> None
      | Some e ->
        incr clock; e.used <- !clock;
        let rc = cc req in
        let no_cache = has "no-cache" rc || seconds "max-age" rc = Some 0
                       || (match header "pragma" req with Some p -> lower (String.trim p) = "no-cache" | None -> false) in
        let fresh = not no_cache && age e ~now < lifetime e.a in
        let cond = (match header "etag" e.a.headers with Some t -> [ "If-None-Match", t ] | None -> [])
                   @ (match header "last-modified" e.a.headers with Some t -> [ "If-Modified-Since", t ] | None -> []) in
        Some (e.a, fresh, cond))

(* a 304 to a conditional request: the kept answer, its headers updated
   from the 304's (4.3.4), fresh again *)
let freshen ~url ~req ~now (r : answer) =
  Mutex.protect lock (fun () ->
      match List.find_opt (fun e -> List.for_all (fun (n, v) -> header n req = v) e.vary)
              (Option.value (Hashtbl.find_opt table (strip_fragment url)) ~default:[]) with
      | None -> None
      | Some e ->
        let skip = [ "content-length"; "content-encoding"; "transfer-encoding"; "content-range" ] in
        let updated = List.filter (fun (k, _) -> List.mem k skip || not (List.mem_assoc k r.headers)) e.a.headers
                      @ List.filter (fun (k, _) -> not (List.mem k skip)) r.headers in
        e.a <- { e.a with headers = updated };
        e.stored_at <- now;
        Some e.a)

exception Not_cached

(* the network's answer, or the cache's: [call extra] asks the network,
   [extra] more request headers (a conditional request's, or no-cache's).
   [mode]: the request's cache mode (the Fetch Standard's: default,
   no-store, reload, no-cache, force-cache, only-if-cached) *)
let request ?(mode = "default") ~meth ~url ~req ~now ~(call : (string * string) list -> answer) () =
  let nocache = (if List.mem_assoc "pragma" req then [] else [ "Pragma", "no-cache" ])
                @ (if List.mem_assoc "cache-control" req then [] else [ "Cache-Control", "no-cache" ]) in
  let conditional = List.exists (fun k -> List.mem_assoc k req)
      [ "if-modified-since"; "if-none-match"; "if-unmodified-since"; "if-match"; "if-range" ] in
  if meth <> "GET" && meth <> "HEAD" then begin
    let r = call [] in
    if r.status < 400 then invalidate url;
    r
  end else if meth = "HEAD" then call []
  (* (a request with its own conditional headers: the cache mode no-store) *)
  else if conditional then call []
  else if mode = "no-store" then call nocache
  else if has "no-store" (cc req) then call []
  else if mode = "reload" then (let r = call nocache in store ~url ~req ~now:(now ()) r; r)
  else
    let revalidate (cond : (string * string) list) =
      let r = call cond in
      if r.status = 304 then (match freshen ~url ~req ~now:(now ()) r with Some a -> a | None -> r)
      else (store ~url ~req ~now:(now ()) r; r) in
    match lookup ~url ~req ~now:(now ()), mode with
    | Some (a, _, _), ("force-cache" | "only-if-cached") -> a
    | None, "only-if-cached" -> raise Not_cached
    | Some (a, true, _), "default" -> a
    | Some (_, _, (_ :: _ as cond)), _ -> revalidate cond
    | _ ->
      let r = call [] in
      store ~url ~req ~now:(now ()) r;
      r

let clear () = Mutex.protect lock (fun () -> Hashtbl.reset table; bytes := 0)
