(* A request's headers as the Fetch Standard sets them (no input or
   output: Loader sends them): Accept by destination, Accept-Language,
   Referer (Referrer Policy's default), Fetch Metadata's Sec-Fetch-*. *)

(* what a request is for (its destination) *)
type dest = Document | Iframe | Image | Style | Script | Font | Audio | Video | Empty

(* the language asked for: navigator.language's *)
let accept_language = "en"

(* the origin of a URL ("https://host:port"), its host *)
let origin_of u = fst (Url.split u)
let host_of u =
  let o = origin_of u in
  let o = match String.index_opt o '/' with Some i when String.length o > i + 1 && o.[i + 1] = '/' -> String.sub o (i + 2) (String.length o - i - 2) | _ -> o in
  let o = match String.rindex_opt o '@' with Some i -> String.sub o (i + 1) (String.length o - i - 1) | None -> o in
  String.lowercase_ascii (match String.rindex_opt o ':' with Some i when not (String.contains o ']') -> String.sub o 0 i | _ -> o)

(* a host's site, its registrable domain (no public suffix list: its last
   two labels, three under a second-level one such as co.uk, com.au; an
   IP address itself) *)
let site_of_host h =
  let labels = String.split_on_char '.' h in
  let n = List.length labels in
  let numeric = List.for_all (fun l -> l <> "" && String.for_all (fun c -> c >= '0' && c <= '9') l) labels in
  if numeric || n <= 2 || String.contains h ':' then h
  else
    let last k = String.concat "." (List.filteri (fun i _ -> i >= n - k) labels) in
    let sld = List.nth labels (n - 2) and tld = List.nth labels (n - 1) in
    if String.length tld = 2 && List.mem sld [ "co"; "com"; "org"; "net"; "gov"; "ac"; "edu"; "ne"; "or"; "go"; "gob"; "nic" ]
    then last 3 else last 2

(* the HTML Standard's "is a registrable domain suffix of or is equal to"
   (document.domain): [value] the host itself, or a domain of it no shorter
   than its registrable domain (a public suffix is not one); not for an IP
   address *)
let registrable_suffix ~value ~host =
  let v = String.lowercase_ascii value and h = String.lowercase_ascii host in
  let ip x = String.contains x ':'
             || List.for_all (fun l -> l <> "" && String.for_all (fun c -> c >= '0' && c <= '9') l) (String.split_on_char '.' x) in
  v <> "" && (v = h || (not (ip v) && not (ip h) && String.ends_with ~suffix:("." ^ v) h
                        && (let site = site_of_host h in v = site || String.ends_with ~suffix:("." ^ site) v)))

(* Referrer Policy's default, strict-origin-when-cross-origin: the whole
   URL (no fragment) to its origin, the origin elsewhere, nothing from
   https to http *)
let referer ~referrer url =
  match referrer with
  | Some r when (match Url.scheme_of r with Some ("http" | "https") -> true | _ -> false) ->
    let r, _ = Url.strip_fragment r in
    if Url.scheme_of r = Some "https" && Url.scheme_of url = Some "http" then None
    else if origin_of r = origin_of url then Some r
    else Some (origin_of r ^ "/")
  | _ -> None

(* the headers: Accept by destination, Accept-Language, Referer; and Fetch
   Metadata's (Sec-Fetch-Dest, -Mode, -Site, -User) to a potentially
   trustworthy URL (https). [user]: a navigation the user started *)
let fetch_headers ~dest ?referrer ?(user = false) ?mode url =
  let accept = match dest with
    | Document | Iframe -> "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    | Image -> "image/png,image/svg+xml,image/*;q=0.8,*/*;q=0.5"
    | Style -> "text/css,*/*;q=0.1"
    | Script | Font | Audio | Video | Empty -> "*/*" in
  let navigating = dest = Document || dest = Iframe in
  let mode = match mode with
    | Some m -> m
    | None -> (match dest with Document | Iframe -> "navigate" | Font | Empty -> "cors"
               | Image | Style | Script | Audio | Video -> "no-cors") in
  let site = match referrer with
    | None -> "none"
    | Some r when origin_of r = origin_of url -> "same-origin"
    | Some r when Url.scheme_of r = Url.scheme_of url && site_of_host (host_of r) = site_of_host (host_of url) -> "same-site"
    | Some _ -> "cross-site" in
  let dest_name = match dest with
    | Document -> "document" | Iframe -> "iframe" | Image -> "image" | Style -> "style" | Script -> "script"
    | Font -> "font" | Audio -> "audio" | Video -> "video" | Empty -> "empty" in
  [ "Accept", accept; "Accept-Language", accept_language ]
  (* (a navigation: Upgrade Insecure Requests' header, as Fetch's main
     fetch adds it to a navigation request) *)
  @ (if navigating then [ "Upgrade-Insecure-Requests", "1" ] else [])
  @ (match referer ~referrer url with Some r -> [ "Referer", r ] | None -> [])
  @ (if Url.scheme_of url = Some "https" then
       [ "Sec-Fetch-Dest", dest_name; "Sec-Fetch-Mode", mode; "Sec-Fetch-Site", site ]
       @ (if navigating && user then [ "Sec-Fetch-User", "?1" ] else [])
     else [])

