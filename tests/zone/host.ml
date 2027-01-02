(* module Zone against the C library's (Python's zoneinfo: compare.py), on the
   host: for each line NAME, the zone at the moments given as arguments *)
let () =
  let times = List.map float_of_string (List.tl (Array.to_list Sys.argv)) in
  let top = Sys.getenv "ZONES" in
  try while true do
      let name = input_line stdin in
      let z = Zone.parse (In_channel.with_open_bin (Filename.concat top name) In_channel.input_all) in
      List.iter (fun t ->
          let m = Zone.moment z t in
          let back = Zone.seconds z m.Zone.year m.month m.day m.hour m.minute m.second in
          Printf.printf "%s %.0f %04d-%02d-%02d %02d:%02d:%02d %d %d %s %.0f\n" name t m.Zone.year m.month m.day
            m.hour m.minute m.second m.weekday m.offset m.zone (back -. t)) times
    done with End_of_file -> ()
