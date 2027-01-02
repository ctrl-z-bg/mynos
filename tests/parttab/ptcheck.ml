(* ptcheck: mynos-lib's Parttab on a disk image file, for tests/parttab/run.sh.

     ptcheck IMAGE dump                  the table, one line each (below)
     ptcheck IMAGE gaps                  FIRST LAST of each gap
     ptcheck IMAGE new gpt|mbr           an empty table written
     ptcheck IMAGE rewrite               the table read, written back as it is
     ptcheck IMAGE add FIRST LAST TYPE [NAME] [active]
                                         TYPE: an MBR's number (0x0C) or a
                                         GPT's GUID or esp|linux|data|swap
     ptcheck IMAGE remove N | resize N LAST | name N NAME | active N
     ptcheck IMAGE type N TYPE

   dump: "scheme gpt|mbr DISKGUID|SIGNATURE FIRSTUSABLE LASTUSABLE", then
   "part N FIRST LAST TYPE GUID NAME ACTIVE LOGICAL" (N from 1, TYPE the
   MBR's number in hex or the GPT's GUID, GUID "-" for an MBR, NAME "-" if
   none), then "note TEXT". Changes are written with Parttab.to_write. *)

let image = Sys.argv.(1)

let size = let ic = open_in_bin image in let n = in_channel_length ic in close_in ic; n

let sectors = size / 512

let read lba n =
  let ic = open_in_bin image in
  Fun.protect ~finally:(fun () -> close_in ic) (fun () ->
      seek_in ic (lba * 512);
      really_input_string ic (n * 512))

let write lba data =
  let oc = open_out_gen [ Open_wronly; Open_binary ] 0o644 image in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () ->
      seek_out oc (lba * 512);
      output_string oc data)

let table () =
  match Parttab.read read ~sectors with
  | Some t -> t
  | None -> prerr_endline "ptcheck: no table"; exit 1

let save t = List.iter (fun (lba, data) -> write lba data) (Parttab.to_write (Parttab.image t))

let gpt_type = function
  | "esp" -> Parttab.esp
  | "linux" -> Parttab.linux_fs
  | "data" -> Parttab.basic_data
  | "swap" -> Parttab.linux_swap
  | g -> Parttab.guid_of_text g

let set_type t ty = match t.Parttab.scheme with
  | Parttab.Gpt -> (None, Some (gpt_type ty))
  | Parttab.Mbr -> (Some (int_of_string ty), None)

let dump t =
  (match t.Parttab.scheme with
   | Parttab.Gpt -> Printf.printf "scheme gpt %s %d %d\n" (Parttab.guid_text t.disk_guid) t.first_usable t.last_usable
   | Parttab.Mbr -> Printf.printf "scheme mbr %08x %d %d\n" (Parttab.u32 t.signature 0) t.first_usable t.last_usable);
  List.iter (fun (p : Parttab.part) ->
      Printf.printf "part %d %d %d %s %s %s %b %b\n" (p.slot + 1) p.first p.last
        (if p.type_guid <> "" then Parttab.guid_text p.type_guid else Printf.sprintf "%x" p.mbr_type)
        (if p.guid <> "" then Parttab.guid_text p.guid else "-")
        (if p.name = "" then "-" else String.map (fun c -> if c = ' ' then '_' else c) p.name)
        p.active p.logical) t.parts;
  List.iter (fun n -> Printf.printf "note %s\n" n) t.notes

let () =
  try
    match Array.to_list Sys.argv |> List.tl |> List.tl with
    | [ "dump" ] -> dump (table ())
    | [ "describe" ] -> List.iter print_endline (Parttab.describe (table ()))
    | [ "rewrite" ] -> save (table ())
    | [ "gaps" ] -> List.iter (fun (a, b) -> Printf.printf "%d %d\n" a b) (Parttab.gaps (table ()))
    | [ "new"; s ] -> save (Parttab.empty (if s = "gpt" then Parttab.Gpt else Parttab.Mbr) ~sectors)
    | "add" :: first :: last :: ty :: rest ->
      let t = table () in
      let mbr_type, type_guid = set_type t ty in
      let name = match rest with n :: _ when n <> "active" -> Some n | _ -> None in
      let active = List.mem "active" rest in
      let t, p = Parttab.add t ~first:(int_of_string first) ~last:(int_of_string last) ?mbr_type ?type_guid ?name ~active () in
      save t;
      Printf.printf "added %d\n" (p.slot + 1)
    | [ "remove"; n ] -> save (Parttab.remove (table ()) (int_of_string n - 1))
    | [ "resize"; n; last ] -> save (Parttab.resize (table ()) (int_of_string n - 1) ~last:(int_of_string last))
    | [ "name"; n; name ] -> save (Parttab.set_name (table ()) (int_of_string n - 1) name)
    | [ "active"; n ] -> save (Parttab.set_active (table ()) (int_of_string n - 1))
    | [ "type"; n; ty ] ->
      let t = table () in
      let mbr_type, type_guid = set_type t ty in
      save (Parttab.set_type t (int_of_string n - 1) ?mbr_type ?type_guid ())
    | _ -> prerr_endline "ptcheck: usage: IMAGE dump|describe|gaps|new|add|remove|resize|name|active|type ..."; exit 2
  with Parttab.Bad m -> Printf.printf "bad %s\n" m; exit 3
