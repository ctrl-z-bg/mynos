(* The packages a profile asks for, put on the device as a repository of
   its own (/usr/local/pkg/firstboot): imager.py's read_index, resolve and
   download, the same index, archives and install list, which MyNOS's pkg
   boot installs at the first start (pkg/pkg.ml, first_boot). The index is
   pkg's (Pkgdb: its generation, the default repository), its sums
   BLAKE2b-256 by pieces (Pkgdb.Blake), the downloads through netd
   (Http). *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

let is_url = Profile.is_url

let file_of base name =
  if is_url base then (if String.ends_with ~suffix:"/" base then base ^ name else base ^ "/" ^ name)
  else Filename.concat base name

let fetch url =
  if not (is_url url) then (try In_channel.with_open_bin url In_channel.input_all with Sys_error m -> bad "%s" m)
  else match Http.request ~timeout:60000 ~headers:[ "user-agent", "mynos-imager" ] url with
    | { Http.status = 200; body; _ } -> body
    | r -> bad "%s: %d %s" url r.Http.status r.Http.reason
    | exception Http.Error m -> bad "%s: %s" url m

(* this generation's index, else index.json (format 1): the Json, as read *)
let read_index base =
  let rec go = function
    | [] -> bad "no index at %s (%s, index.json)" base Pkgdb.index_name
    | name :: rest ->
      match Json.of_string (fetch (file_of base name)) with
      | v -> v
      | exception (Bad _ | Json.Error _) -> go rest in
  go [ Pkgdb.index_name; "index.json" ]

(* an archive the device needs: where it comes from, its size and sum, its
   file in the device's repository *)
type archive = { url : string; size : int; hash : string; dest : string }

let str k v = match Json.member k v with Json.Null -> None | x -> Some (Json.to_string_value x)
let set k x = function
  | Json.Object l -> Json.Object (List.map (fun (k', v) -> if k' = k then (k, x) else (k', v)) l
                                  @ (if List.mem_assoc k l then [] else [ (k, x) ]))
  | v -> v

let basename u = match String.rindex_opt u '/' with Some i -> String.sub u (i + 1) (String.length u - i - 1) | None -> u

(* every entry pkg on the device may choose, for each asked package and
   those it needs: a bytecode one, a native one for each of the machine's
   processors; the entries rewritten for the device's repository *)
let resolve index base names (m : Profile.machine) notes =
  let entries = try Json.to_list (Json.member "packages" index) with Json.Error e -> bad "index: %s" e in
  let by_name n = List.filter (fun e -> str "name" e = Some n) entries in
  let chosen = ref [] and archives = ref [] and seen = Hashtbl.create 16 in
  let rec go n need =
    if not (Hashtbl.mem seen n) then begin
      Hashtbl.add seen n ();
      let es = by_name n in
      if es = [] then bad "%s: no such package in the index%s" n need;
      let usable = ref [] and deps = ref [] in
      List.iter (fun e ->
          let kind = Option.value (str "kind" e) ~default:"bytecode" in
          let ok =
            if kind = "native" then begin
              let arcs = match Json.member "archives" e with
                | Json.Object l -> List.filter (fun (a, _) -> List.mem a m.Profile.arches) l
                | _ -> [] in
              if arcs = [] then false
              else begin
                let missing = List.filter (fun a -> not (List.mem_assoc a arcs)) m.arches in
                let bytecode_too = List.exists (fun x -> Option.value (str "kind" x) ~default:"bytecode" = "bytecode") es in
                if missing <> [] && not bytecode_too then
                  notes := Printf.sprintf "%s: native, none for %s: there it is not installed" n (String.concat ", " missing) :: !notes;
                let card = List.map (fun (a, x) ->
                    let url = Option.value (str "url" x) ~default:"" in
                    let f = "native/" ^ basename url in
                    archives := { url; size = Json.(to_int (member "size" x)); hash = Option.value (str "blake2b-256" x) ~default:"";
                                  dest = f } :: !archives;
                    (a, set "url" (Json.String f) x)) arcs in
                usable := set "archives" (Json.Object card) e :: !usable;
                true
              end
            end else if kind = "bytecode" then begin
              let ws = match Json.member "word_size" e with Json.Null -> 0 | w -> Json.to_int w in
              let variants = match Json.member "variants" e with Json.Array (_ :: _) -> true | _ -> false in
              if ws > 32 && not variants && List.mem "i386" m.arches then
                notes := Printf.sprintf "%s: bytecode for 64 bits: not on an i386" n :: !notes;
              if ws > 32 && not variants && m.arches = [ "i386" ] then false
              else begin
                let a = Option.value (str "archive" e) ~default:"" in
                let f = "packages/" ^ basename a in
                let url = if is_url a then a else file_of base a in
                archives := { url; size = Json.(to_int (member "size" e)); hash = Option.value (str "blake2b-256" e) ~default:"";
                              dest = f } :: !archives;
                usable := set "archive" (Json.String f) e :: !usable;
                true
              end
            end else false in
          if ok then
            List.iter (fun d -> if not (List.mem d !deps) then deps := !deps @ [ d ])
              (match Json.member "depends" e with Json.Array l -> List.map Json.to_string_value l | _ -> []))
        es;
      if !usable = [] then bad "%s: none of its archives is for %s (%s)" n m.m_name (String.concat ", " m.arches);
      chosen := !chosen @ List.rev !usable;
      List.iter (fun d -> go d (Printf.sprintf " (%s needs it)" n)) !deps
    end in
  List.iter (fun n -> go n "") names;
  (!chosen, List.rev !archives)

(* {1 Downloads}: into a cache (/var/cache/imager/packages on the system's
   disk), by their sums; one there is checked again, not fetched *)

let cache = "/var/cache/imager"

let rec mkdir_p d =
  if d <> "/" && d <> "." && not (Sys.file_exists d) then begin
    mkdir_p (Filename.dirname d);
    try Sys.mkdir d 0o755 with Sys_error _ when Sys.file_exists d -> ()
  end

let blake_file path = Digest.BLAKE256.(to_hex (file path))

(* [url] into [path] by pieces, its BLAKE2b-256 taken as it comes: the sum *)
let download_to ~say path url =
  let hash = Pkgdb.Blake.create 32 "" and got = ref 0 in
  Out_channel.with_open_bin path (fun oc ->
      if not (is_url url) then
        In_channel.with_open_bin url (fun ic ->
            let b = Bytes.create 65536 in
            let rec go () = match In_channel.input ic b 0 65536 with
              | 0 -> ()
              | n -> let s = Bytes.sub_string b 0 n in
                Pkgdb.Blake.update hash s 0 n; output_string oc s; got := !got + n; go () in
            go ())
      else begin
        let last = ref 0 in
        let stream status _ =
          if status <> 200 then None
          else Some (fun data ->
              output_string oc data;
              Pkgdb.Blake.update hash data 0 (String.length data);
              got := !got + String.length data;
              if !got - !last >= 8 lsl 20 then (last := !got; say (Printf.sprintf "  %d MB" (!got lsr 20)))) in
        match Http.request ~timeout:60000 ~headers:[ "user-agent", "mynos-imager" ] ~stream url with
        | { Http.status = 200; truncated = true; _ } -> bad "%s: the connection ended after %d bytes" url !got
        | { Http.status = 200; _ } -> ()
        | r -> bad "%s: %d %s" url r.Http.status r.Http.reason
        | exception Http.Error m -> bad "%s: %s" url m
      end);
  (Digest.BLAKE256.to_hex (Pkgdb.Blake.final hash 32), !got)

(* each archive, checked; the cached files' paths, with their files on the device *)
let download ~say archives =
  let dir = Filename.concat cache "packages" in
  mkdir_p dir;
  List.map (fun a ->
      let kept = Filename.concat dir (a.hash ^ "-" ^ basename a.dest) in
      let fine () =
        Sys.file_exists kept
        && (try In_channel.with_open_bin kept In_channel.length = Int64.of_int a.size with Sys_error _ -> false)
        && blake_file kept = a.hash in
      if not (fine ()) then begin
        say (Printf.sprintf "downloading %s (%d KB)" (basename a.dest) ((a.size + 1023) / 1024));
        let part = kept ^ ".part" in
        let h, n = try download_to ~say part a.url with e -> (try Sys.remove part with Sys_error _ -> ()); raise e in
        if n <> a.size then (Sys.remove part; bad "%s: %d bytes, the index says %d" a.url n a.size);
        if h <> a.hash then (Sys.remove part; bad "%s: its BLAKE2b sum is not the index's" a.url);
        Sys.rename part kept
      end;
      (kept, a.dest))
    archives

(* the device's index: the source index's format, generation and
   categories, its packages the chosen entries (format 2) *)
let device_index index chosen =
  let keep = match index with
    | Json.Object l -> List.filter (fun (k, _) -> List.mem k [ "format"; "generation"; "categories" ]) l
    | _ -> [] in
  let keep = List.map (fun (k, v) -> if k = "format" then (k, Json.Number 2.) else (k, v)) keep in
  let keep = if List.mem_assoc "format" keep then keep else ("format", Json.Number 2.) :: keep in
  Json.to_string (Json.Object (keep @ [ ("packages", Json.Array chosen) ]))

(* the room the packages want at the first boot: the archives, and what they
   become *)
let need archives =
  List.fold_left (fun n a -> n + a.size * (if Filename.check_suffix a.dest ".gz" then 4 else 2)) 0 archives
