(* in MyNOS: the C library's localtime (Unix's, in a program that starts now) and
   module Zone: the same, and what they say, across two years *)
let () =
  let z = Zone.current () in
  let same = ref 0 and other = ref 0 in
  for i = 0 to 365 * 2 * 4 do
    let t = 1798761600. +. float i *. 21600. in
    let m = Zone.moment z t and l = Unix.localtime t in
    if (l.Unix.tm_year + 1900, l.tm_mon + 1, l.tm_mday, l.tm_hour, l.tm_min, l.tm_wday)
       = (m.Zone.year, m.month, m.day, m.hour, m.minute, m.weekday) then incr same else incr other
  done;
  let l = Unix.localtime 1814400000. in                        (* 2027-07-01 00:00 UTC *)
  Printf.printf "zone-check: %s: %d the same, %d other; July's midnight is %02d:%02d\n"
    (Option.value (Sys.getenv_opt "TZ") ~default:(Zone.name ())) !same !other l.Unix.tm_hour l.tm_min
