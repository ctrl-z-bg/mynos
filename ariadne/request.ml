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

(* Referrer Policy's (W3C, 8.3 "determine request's referrer"): the
   referrer [referrer] (a document's URL) sends a request for [url] under
   [policy], one of the policies' names; "" (none given, or not one of
   them: an attribute's invalid value) the default,
   strict-origin-when-cross-origin. The referrer stripped for use: no
   fragment, no user or password; an origin alone ends in "/"; a local
   scheme's (about:, data:, blob:) nothing. A URL past 4096 bytes: its
   origin. "Potentially trustworthy": https (wss), a file:, localhost *)
let policies = [ "no-referrer"; "no-referrer-when-downgrade"; "same-origin"; "origin"; "strict-origin";
                 "origin-when-cross-origin"; "strict-origin-when-cross-origin"; "unsafe-url" ]
let policy_of_attr = function
  | None -> ""
  | Some v -> let v = String.lowercase_ascii v in if List.mem v policies then v else ""
let trustworthy u =
  match Url.scheme_of u with
  | Some ("https" | "wss" | "file") -> true
  | Some ("http" | "ws") ->
    let h = host_of u in
    h = "localhost" || String.ends_with ~suffix:".localhost" h || String.starts_with ~prefix:"127." h || h = "[::1]"
  | _ -> false
let referer ?(policy = "") ~referrer url =
  match referrer with
  | Some r when (match Url.scheme_of r with Some ("http" | "https") -> true | _ -> false) ->
    let r, _ = Url.strip_fragment r in
    (* (no user or password: the URL's userinfo, before its host) *)
    let r = match String.index_opt r '@', String.index_opt r '/' with
      | Some at, Some sl when sl + 1 < String.length r && r.[sl + 1] = '/' ->
        let host_end = match String.index_from_opt r (sl + 2) '/' with Some i -> i | None -> String.length r in
        if at > sl + 1 && at < host_end then String.sub r 0 (sl + 2) ^ String.sub r (at + 1) (String.length r - at - 1) else r
      | _ -> r in
    let origin = origin_of r ^ "/" in
    let full = if String.length r > 4096 then origin else r in
    let same = origin_of r = origin_of url in
    let downgrade = trustworthy r && not (trustworthy url) in
    (match policy_of_attr (Some policy) with
     | "no-referrer" -> None
     | "origin" -> Some origin
     | "unsafe-url" -> Some full
     | "strict-origin" -> if downgrade then None else Some origin
     | "same-origin" -> if same then Some full else None
     | "origin-when-cross-origin" -> if same then Some full else Some origin
     | "no-referrer-when-downgrade" -> if downgrade then None else Some full
     | _ -> if same then Some full else if downgrade then None else Some origin)
  | _ -> None

(* the headers: Accept by destination, Accept-Language, Referer; and Fetch
   Metadata's (Sec-Fetch-Dest, -Mode, -Site, -User) to a potentially
   trustworthy URL (https). [user]: a navigation the user started *)
let fetch_headers ~dest ?referrer ?policy ?(user = false) ?mode url =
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
  @ (match referer ?policy ~referrer url with Some r -> [ "Referer", r ] | None -> [])
  @ (if Url.scheme_of url = Some "https" then
       [ "Sec-Fetch-Dest", dest_name; "Sec-Fetch-Mode", mode; "Sec-Fetch-Site", site ]
       @ (if navigating && user then [ "Sec-Fetch-User", "?1" ] else [])
     else [])

