(* disk: the drives, their partitions and formats (mynos-onhm.2;
   doc/decisions/disks.md 4), through the disks service (disksd, Diskctl).

     disk [list [DRIVE]]
         the drives: size, model, whether MyNOS runs from it, where its
         volumes are mounted; each one's partitions and free room
     disk [-n] [--yes] part DRIVE OP [+ OP...]
         the drive's table changed; OP:
           new gpt|mbr                 a new, empty table
           add SIZE|rest KIND [NAME] [at SECTOR]
                                       a partition (KIND: fat32, fat16,
                                       ext2, esp, linux, data, swap, ntfs,
                                       an MBR type 0x0C, a GPT type's GUID)
           remove N | resize N SIZE|rest | active N | name N NAME | type N KIND
           format N|whole fat|fat16|fat32 [LABEL]
     disk [-n] [--yes] format DRIVE|DRIVEpN fat|fat16|fat32 [LABEL]
         an empty volume made on the whole drive (no table) or partition N

   SIZE: 512M, 20G, 1T (binary: M is 1024 x 1024 bytes), or a number of
   sectors. The plan is shown first; -n: only the plan. Without --yes the
   drive's name is typed to carry it out. Several operations joined by +
   are one job: the drive let go once, written once. *)

let die fmt = Printf.ksprintf (fun s -> prerr_endline ("disk: " ^ s); exit 1) fmt

let usage () =
  prerr_endline
    "usage: disk [list [DRIVE]]\n\
    \       disk [-n] [--yes] part DRIVE OP [+ OP...]\n\
    \         OP: new gpt|mbr | add SIZE|rest KIND [NAME] [at SECTOR] | remove N | resize N SIZE|rest\n\
    \             | active N | name N NAME | type N KIND | format N|whole fat|fat16|fat32 [LABEL]\n\
    \       disk [-n] [--yes] format DRIVE|DRIVEpN fat|fat16|fat32 [LABEL]";
  exit 2

let client () = try Diskctl.client () with Failure m -> die "%s" m

let call c r = try Diskctl.I.call c r with
  | Ipc.Remote_error (_, m) -> die "%s" m
  | Ipc.Protocol_error m -> die "the service: %s" m

let size_text s =
  if s >= 2048 * 1024 * 10 then Printf.sprintf "%d GB" (s / (2048 * 1024))
  else if s >= 2048 * 1024 then Printf.sprintf "%.1f GB" (float s /. float (2048 * 1024))
  else Printf.sprintf "%d MB" (s / 2048)

let list only =
  let c = client () in
  let ds = call c Diskctl.Protocol.Drives in
  let ds = match only with Some n -> List.filter (fun (d : Diskctl.drive) -> d.name = n) ds | None -> ds in
  if ds = [] then print_endline (match only with Some n -> "disk: no drive " ^ n | None -> "disk: no drive");
  List.iter (fun (d : Diskctl.drive) ->
      Printf.printf "%s  %s, %s%s%s\n" d.name d.model (size_text d.sectors)
        (if d.system then "  (MyNOS runs from it)" else "")
        (match d.mounted with [] -> "" | l -> "  mounted at " ^ String.concat ", " l);
      List.iter (fun l -> print_endline ("    " ^ l)) d.table) ds

(* "512M", "20G", "rest", or sectors (floats: 1T is 2^31 sectors, past an
   i386's int) *)
let size s =
  if s = "rest" then 0
  else
    let n = String.length s in
    if n = 0 then die "a size: 512M, 20G, rest";
    let num, mult = match Char.uppercase_ascii s.[n - 1] with
      | 'K' -> (String.sub s 0 (n - 1), 2.)
      | 'M' -> (String.sub s 0 (n - 1), 2048.)
      | 'G' -> (String.sub s 0 (n - 1), 2048. *. 1024.)
      | 'T' -> (String.sub s 0 (n - 1), 2048. *. 1024. *. 1024.)
      | _ -> (s, 1.) in
    match float_of_string_opt num with
    | Some v when v > 0. && v *. mult < float max_int -> int_of_float (v *. mult)
    | _ -> die "%s: a size: 512M, 20G, rest" s

let num s = match int_of_string_opt s with Some n when n > 0 -> n | _ -> die "%s: a partition's number (from 1)" s

let op words =
  match words with
  | [ "new"; "gpt" ] -> Diskctl.New Parttab.Gpt
  | [ "new"; "mbr" ] -> Diskctl.New Parttab.Mbr
  | "add" :: sz :: kind :: rest ->
    let rec go name at = function
      | "at" :: s :: l -> go name (match int_of_string_opt s with Some v -> v | None -> die "at %s: a sector" s) l
      | n :: l when name = "" -> go n at l
      | [] -> (name, at)
      | w :: _ -> die "add: %s: what is it?" w in
    let name, at = go "" 0 rest in
    Diskctl.Add (size sz, at, kind, name)
  | [ "remove"; n ] -> Diskctl.Remove (num n)
  | [ "resize"; n; sz ] -> Diskctl.Resize (num n, size sz)
  | [ "active"; n ] -> Diskctl.Active (num n)
  | [ "name"; n; name ] -> Diskctl.Name (num n, name)
  | [ "type"; n; kind ] -> Diskctl.Type (num n, kind)
  | "format" :: n :: fs :: rest ->
    let n = if n = "whole" then 0 else num n in
    Diskctl.Format (n, fs, (match rest with [ l ] -> l | [] -> "" | _ -> die "format: one label (quoted, if it has spaces)"))
  | [] -> die "an operation is missing (around a +)"
  | w :: _ -> die "%s: new, add, remove, resize, active, name, type, format" w

(* OP + OP + ... *)
let ops words =
  let rec split acc cur = function
    | "+" :: l -> split (List.rev cur :: acc) [] l
    | w :: l -> split acc (w :: cur) l
    | [] -> List.rev (List.rev cur :: acc) in
  List.map op (split [] [] words)

(* DRIVE or DRIVEpN: usb0, usb0p2 *)
let volume v =
  match String.rindex_opt v 'p' with
  | Some i when i > 0 && i < String.length v - 1
               && v.[i - 1] >= '0' && v.[i - 1] <= '9'
               && String.for_all (fun c -> c >= '0' && c <= '9') (String.sub v (i + 1) (String.length v - i - 1)) ->
    (String.sub v 0 i, int_of_string (String.sub v (i + 1) (String.length v - i - 1)))
  | _ -> (v, 0)

let carry ~plan_only ~yes drive ops =
  let c = client () in
  let job = { Diskctl.drive; ops; plan_only = true } in
  let line l = print_endline ("disk: " ^ l) in
  let result = try Diskctl.run ~line c job with
    | Failure m -> die "%s" m
    | Ipc.Remote_error (_, m) -> die "%s" m in
  if not plan_only then begin
    if not yes then begin
      Printf.printf "disk: type the drive's name (%s) to carry it out: %!" drive;
      let a = try String.trim (input_line stdin) with End_of_file -> "" in
      if a <> drive then die "nothing written"
    end;
    let result = try Diskctl.run ~line c { job with plan_only = false } with
      | Failure m -> die "%s" m
      | Ipc.Remote_error (_, m) -> die "%s" m in
    print_endline ("disk: " ^ drive ^ ": " ^ result)
  end else print_endline ("disk: " ^ result)

let () =
  let rec flags plan_only yes = function
    | "-n" :: l -> flags true yes l
    | "--yes" :: l -> flags plan_only true l
    | l -> (plan_only, yes, l) in
  let plan_only, yes, rest = flags false false (List.tl (Array.to_list Sys.argv)) in
  match rest with
  | [] | [ "list" ] -> list None
  | [ "list"; d ] -> list (Some d)
  | "part" :: drive :: (_ :: _ as words) -> carry ~plan_only ~yes drive (ops words)
  | "format" :: v :: fs :: rest ->
    let drive, n = volume v in
    let label = match rest with [ l ] -> l | [] -> "" | _ -> die "format: one label (quoted, if it has spaces)" in
    carry ~plan_only ~yes drive [ Diskctl.Format (n, fs, label) ]
  | _ -> usage ()
