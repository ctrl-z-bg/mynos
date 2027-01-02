(* time zones: see zone.mli. The files' format is RFC 9636's (TZif): the moments
   when the zone's offset changed, and a rule for after the last *)

type kind = { ahead : int; short : string }

(* a day of the year, and the seconds from its midnight *)
type day = Month of int * int * int | Julian of int | Nth of int
type rule = { standard : kind; summer : (kind * (day * int) * (day * int)) option }

type t = {
  changes : float array;             (* in order *)
  kinds : kind array;                (* from each on *)
  before : kind;
  after : rule option;               (* past the last *)
}

let utc_kind = { ahead = 0; short = "UTC" }
let utc = { changes = [||]; kinds = [||]; before = utc_kind; after = None }

(* ---- days (proleptic Gregorian; 0: 1 January 1970) ---- *)

let div a b = if a >= 0 then a / b else - ((b - 1 - a) / b)
let civil days =
  let z = days + 719468 in
  let era = div z 146097 in
  let doe = z - era * 146097 in
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365 in
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100) in
  let mp = (5 * doy + 2) / 153 in
  let m = if mp < 10 then mp + 3 else mp - 9 in
  (yoe + era * 400 + (if m <= 2 then 1 else 0), m, doy - (153 * mp + 2) / 5 + 1)
let days_of y m d =
  let y = if m <= 2 then y - 1 else y in
  let era = div y 400 in
  let yoe = y - era * 400 in
  let doy = (153 * (if m > 2 then m - 3 else m + 9) + 2) / 5 + d - 1 in
  era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468
let weekday_of days = let d = (days + 4) mod 7 in if d < 0 then d + 7 else d
let leap y = y mod 4 = 0 && (y mod 100 <> 0 || y mod 400 = 0)

(* ---- a rule ---- *)

let fail () = failwith "not a time zone"

let read_rule s =
  let n = String.length s and i = ref 0 in
  let peek () = if !i < n then s.[!i] else '\000' in
  let number () =
    let from = !i in
    while (match peek () with '0' .. '9' -> true | _ -> false) do incr i done;
    if !i = from || !i - from > 4 then fail ();
    int_of_string (String.sub s from (!i - from)) in
  let eat c = if peek () = c then (incr i; true) else false in
  let name () =
    let from = !i in
    if eat '<' then begin
      while !i < n && peek () <> '>' do incr i done;
      if not (eat '>') then fail ();
      String.sub s (from + 1) (!i - from - 2)
    end else begin
      while (match peek () with 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false) do incr i done;
      if !i - from < 3 then fail ();
      String.sub s from (!i - from)
    end in
  let time () =
    let minus = eat '-' in
    if not minus then ignore (eat '+');
    let h = number () in
    let m = if eat ':' then number () else 0 in
    let sec = if eat ':' then number () else 0 in
    let t = h * 3600 + m * 60 + sec in
    if minus then - t else t in
  let day () =
    let d =
      if eat 'M' then begin
        let m = number () in
        if not (eat '.') then fail ();
        let w = number () in
        if not (eat '.') then fail ();
        let d = number () in
        if m < 1 || m > 12 || w < 1 || w > 5 || d > 6 then fail ();
        Month (m, w, d)
      end else if eat 'J' then Julian (number ()) else Nth (number ()) in
    d, if eat '/' then time () else 7200 in
  let short = name () in
  let standard = { short; ahead = - (time ()) } in
  let summer =
    if !i = n then None
    else begin
      let short = name () in
      let ahead = match peek () with ',' | '\000' -> standard.ahead + 3600 | _ -> - (time ()) in
      if !i = n then Some ({ short; ahead }, (Month (3, 2, 0), 7200), (Month (11, 1, 0), 7200))
      else begin
        if not (eat ',') then fail ();
        let first = day () in
        if not (eat ',') then fail ();
        Some ({ short; ahead }, first, day ())
      end
    end in
  if !i <> n then fail ();
  { standard; summer }

let rule s = let r = read_rule s in { utc with before = r.standard; after = Some r }

let by_rule r t =
  match r.summer with
  | None -> r.standard
  | Some (summer, first, last) ->
    let y, _, _ = civil (int_of_float (floor ((t +. float r.standard.ahead) /. 86400.))) in
    (* the moment, in UTC, of a day of that year in a zone so much ahead *)
    let moment (d, time) ahead =
      let january = days_of y 1 1 in
      let day = match d with
        | Nth k -> january + k
        | Julian k -> january + k - 1 + (if leap y && k >= 60 then 1 else 0)
        | Month (m, w, d) ->
          let first = days_of y m 1 in
          let day = first + (d - weekday_of first + 7) mod 7 + 7 * (w - 1) in
          if day >= (if m = 12 then days_of (y + 1) 1 1 else days_of y (m + 1) 1) then day - 7 else day in
      float day *. 86400. +. float (time - ahead) in
    let first = moment first r.standard.ahead and last = moment last summer.ahead in
    if (if first < last then t >= first && t < last else t >= first || t < last) then summer else r.standard

(* ---- a file ---- *)

let parse s =
  try
    let u8 i = Char.code s.[i] in
    let i32 i = Int32.to_int (String.get_int32_be s i) in
    let count i = let n = i32 i in if n < 0 || n > 100000 then fail (); n in
    (* the header, where its data are, and how long *)
    let header at wide =
      if String.sub s at 4 <> "TZif" then fail ();
      let isutc = count (at + 20) and isstd = count (at + 24) and leaps = count (at + 28)
      and times = count (at + 32) and types = count (at + 36) and chars = count (at + 40) in
      if types = 0 then fail ();
      times, types, chars, times * wide + times + types * 6 + chars + leaps * (wide + 4) + isstd + isutc in
    let version = u8 4 in
    let at, wide = if version = 0 then 0, 4 else (let _, _, _, n = header 0 4 in 44 + n, 8) in
    let times, types, chars, length = header at wide in
    let data = at + 44 in
    let of_time i = data + times * wide + i in
    let texts = data + times * (wide + 1) + types * 6 in
    let kind k =
      if k >= types then fail ();
      let i = data + times * (wide + 1) + k * 6 in
      let from = texts + u8 (i + 5) in
      if from >= texts + chars then fail ();
      let stop = String.index_from s from '\000' in
      { ahead = i32 i; short = String.sub s from (stop - from) } in
    let changes = Array.init times (fun i ->
        if wide = 4 then Int32.to_float (String.get_int32_be s (data + 4 * i)) else Int64.to_float (String.get_int64_be s (data + 8 * i))) in
    let after =
      if version = 0 then None
      else
        let from = data + length in
        if s.[from] <> '\n' then fail ();
        match String.sub s (from + 1) (String.index_from s (from + 1) '\n' - from - 1) with
        | "" -> None
        | r -> Some (read_rule r) in
    { changes; kinds = Array.init times (fun i -> kind (u8 (of_time i))); before = kind 0; after }
  with Invalid_argument _ | Not_found -> fail ()

let at z t =
  let n = Array.length z.changes in
  if n = 0 || t >= z.changes.(n - 1) then
    (match z.after with Some r -> by_rule r t | None -> if n = 0 then z.before else z.kinds.(n - 1))
  else if t < z.changes.(0) then z.before
  else
    let rec find lo hi = if lo >= hi then lo else let m = (lo + hi + 1) / 2 in if z.changes.(m) <= t then find m hi else find lo (m - 1) in
    z.kinds.(find 0 (n - 1))

(* ---- shown ---- *)

type moment = {
  year : int; month : int; day : int; weekday : int;
  hour : int; minute : int; second : int;
  offset : int; zone : string;
}

let moment z t =
  let k = at z t in
  let t = floor t +. float k.ahead in
  let days = int_of_float (floor (t /. 86400.)) in
  let s = int_of_float (t -. float days *. 86400.) in
  let year, month, day = civil days in
  { year; month; day; weekday = weekday_of days; hour = s / 3600; minute = s / 60 mod 60; second = s mod 60;
    offset = k.ahead; zone = k.short }

let seconds z year month day hour minute second =
  let local = float (days_of year month day) *. 86400. +. float (hour * 3600 + minute * 60 + second) in
  let near = local -. float (at z local).ahead in
  local -. float (at z near).ahead

let date z t = let m = moment z t in Printf.sprintf "%04d-%02d-%02d" m.year m.month m.day
let to_minute z t =
  let m = moment z t in
  Printf.sprintf "%04d-%02d-%02d %02d:%02d" m.year m.month m.day m.hour m.minute

(* ---- the database, and the machine's ---- *)

let top = "/share/zoneinfo"

let names () =
  let rec walk rel l =
    Array.fold_left (fun l n ->
        let p = if rel = "" then n else rel ^ "/" ^ n in
        if Sys.is_directory (top ^ "/" ^ p) then walk p l else p :: l) l (Sys.readdir (top ^ "/" ^ rel)) in
  match walk "" [] with l -> List.sort compare l | exception Sys_error _ -> []

let file path = In_channel.with_open_bin path In_channel.input_all

let load name =
  let good = function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '/' | '_' | '-' | '+' -> true | _ -> false in
  if name = "" || name.[0] = '/' || not (String.for_all good name) then failwith "no such time zone"
  else match file (top ^ "/" ^ name) with
    | s -> ignore (parse s); s
    | exception Sys_error _ -> failwith "no such time zone"

let current () =
  let of_file path = match parse (file path) with z -> z | exception (Sys_error _ | Failure _) -> utc in
  match Sys.getenv_opt "TZ" with
  | None -> of_file "/etc/localtime"
  | Some "" -> utc
  | Some tz ->
    let tz = if tz.[0] = ':' then String.sub tz 1 (String.length tz - 1) else tz in
    if tz <> "" && tz.[0] = '/' then of_file tz
    else match parse (load tz) with z -> z | exception Failure _ -> (try rule tz with Failure _ -> utc)

let name () =
  match String.trim (file "/etc/timezone") with "" -> "UTC" | s -> s | exception Sys_error _ -> "UTC"
