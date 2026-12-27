(* module Gzip, string to string, on the files of tests/pkgbig/run.py *)
let get f = Gzip.decompress (In_channel.with_open_bin ("/home/user/" ^ f) In_channel.input_all)
let () =
  print_endline ("gzip-" ^ Digest.to_hex (Digest.string (get "t.gz")));
  print_endline (match get "bad.gz" with _ -> "bad-taken" | exception Gzip.Error _ -> "bad-refused")
