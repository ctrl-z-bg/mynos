(* what ssh_x11.ml takes of nettools' Net_io, without MyNOS's network *)
let error = Printexc.to_string
let write_file f s = Out_channel.with_open_bin f (fun oc -> output_string oc s)
