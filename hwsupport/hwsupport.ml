(* hwsupport: which of this machine's hardware MyNOS supports, partly
   supports or does not, and whether each driver runs this boot (Report;
   the table: /share/hwsupport.txt; doc/decisions/hwsupport.md).

     hwsupport               by kind: display, network, Wi-Fi, storage,
                             sound, USB, input, power, other; a summary
                             line first
     hwsupport --all         the bridges and other parts that need no
                             driver too
     hwsupport --pci FILE    another list of PCI functions (hwinfo's
                             pci.txt, from a stick's /var/hwinfo): only
                             those, classified
     hwsupport --table FILE  another table (one being written)
     hwsupport --check       the table's faults, if any (exit 1) *)

let usage () =
  prerr_endline "usage: hwsupport [--all] [--pci FILE] [--table FILE] [--check]";
  exit 2

let titles = [ "display", "display"; "network", "network"; "wifi", "Wi-Fi"; "storage", "storage";
               "sound", "sound"; "usb", "USB"; "input", "input"; "power", "power"; "other", "other" ]

let show all (r : Report.t) =
  let sup, part, uns, unknown, internal = Report.counts r in
  Printf.printf "hwsupport: %d supported, %d partial, %d unsupported%s%s\n" sup part uns
    (if unknown > 0 then Printf.sprintf " (%d not in the table)" unknown else "")
    (if internal = 0 then ""
     else if all then Printf.sprintf "; %d internal (no driver needed)" internal
     else Printf.sprintf "; %d internal not shown (hwsupport --all)" internal);
  List.iter (fun n -> Printf.printf "  note: %s\n" n) r.notes;
  List.iter (fun (kind, title) ->
      let items = List.filter (fun (i : Report.item) ->
          i.kind = kind && (all || i.verdict.status <> Table.Internal)) r.items |> Report.grouped in
      let live = List.filter_map (fun (k, l) -> if k = kind then Some l else None) r.live in
      if items <> [] || live <> [] then begin
        Printf.printf "\n%s\n" title;
        List.iter (fun (i : Report.item) ->
            Printf.printf "  %-13s %s  %s: %s\n" i.place i.ids (Report.status_words i) i.verdict.name;
            if i.verdict.note <> "" then Printf.printf "      %s\n" i.verdict.note;
            if i.extra <> "" then Printf.printf "      %s\n" i.extra;
            (match i.verdict.status with
             | Table.Unknown -> Printf.printf "      not in the table: report it, with its ids\n"
             | _ -> ());
            if i.driver <> "" then
              Printf.printf "      %s %s\n" (if i.running then "driver:" else "but:") i.driver) items;
        List.iter (Printf.printf "  * %s\n") live
      end) titles

let () =
  let all = ref false and pci = ref None and table = ref Report.table_file and check = ref false in
  let rec args = function
    | [] -> ()
    | "--all" :: r -> all := true; args r
    | "--check" :: r -> check := true; args r
    | "--pci" :: f :: r -> pci := Some f; args r
    | "--table" :: f :: r -> table := f; args r
    | _ -> usage () in
  args (List.tl (Array.to_list Sys.argv));
  if !check then begin
    let entries, errors = Table.load !table in
    List.iter (fun e -> Printf.printf "%s: %s\n" !table e) errors;
    Printf.printf "%s: %d lines%s\n" !table (List.length entries)
      (if errors = [] then ", no faults" else Printf.sprintf ", %d faults" (List.length errors));
    exit (if errors = [] then 0 else 1)
  end;
  let pci_text = Option.map (fun f ->
      try In_channel.with_open_bin f In_channel.input_all
      with Sys_error e -> prerr_endline ("hwsupport: " ^ e); exit 1) !pci in
  show !all (Report.collect ~table:!table ?pci_text ())
