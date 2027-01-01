(* A MyNOS Imager's profile (doc/guides/imager.md), the words and meanings
   of the PC's tools/imager/imager.py, class Profile; and the machines,
   from the same data (tools/imager/machines, in this package as
   machines). One format for the PC and MyNOS (mynos-36y6).

   The files a profile names (secrets too) are read when it is read, by the
   person who runs imager, with that person's rights: the profile then
   holds them, and the service that writes the device (it is the system)
   never opens a file of theirs. A folder (packages-from) is a path. *)

exception Bad of string
let bad fmt = Printf.ksprintf (fun s -> raise (Bad s)) fmt

(* {1 The machines} *)

type machine = {
  m_name : string;
  kind : string;               (* "raspi", "pc" *)
  arches : string list;        (* "aarch64"; "x86_64", "i386" *)
  ram : int;
  ethernet : string;           (* "yes", "no", "?" *)
  wifi : string;
  msize : int;                 (* MB, the image's if the profile says none *)
  description : string;
}

let words line = List.filter (( <> ) "") (String.split_on_char ' ' (String.map (fun c -> if c = '\t' then ' ' else c) line))

let machines_of_text text =
  List.filter_map (fun line ->
      let t = String.trim line in
      if t = "" || t.[0] = '#' then None
      else match words t with
        | name :: kind :: arches :: ram :: ethernet :: wifi :: size :: (_ :: _ as d) ->
          (match int_of_string_opt ram, int_of_string_opt size with
           | Some ram, Some msize ->
             Some { m_name = name; kind; arches = String.split_on_char ',' arches; ram; ethernet; wifi; msize;
                    description = String.concat " " d }
           | _ -> bad "machines: a line whose memory or size is not a number: %s" t)
        | _ -> bad "machines: a line of fewer than 8 fields: %s" t)
    (String.split_on_char '\n' text)

(* {1 The profile} *)

type t = {
  path : string;
  mutable machine : string;
  mutable name : string option;
  mutable keymap : string option;
  mutable wifi_ssid : string option;
  mutable wifi_pass : string option;       (* the passphrase (its file's first line) *)
  mutable wifi_env : string option;        (* a wifi.env's text *)
  mutable llm : string option;
  mutable telegram : string option;
  mutable ssh_host_key : (string * string) option;   (* the key, its .pub *)
  mutable ssh_keys : string list;
  mutable ntp : string list;
  mutable hosts : string list;
  mutable packages : string list;
  mutable services : string list;
  mutable files : (string * string) list;    (* a file's text, where it goes *)
  mutable secrets : (string * string) list;
  mutable packages_from : string;            (* a URL, or a folder's path *)
  mutable size : int option;
  mutable verbose : bool option;
  mutable filesystem : string;
  mutable ocaml_native : bool;
  mutable keep : string list;                (* MyNOS paths of this machine kept on a copy of it *)
  mutable partitions : string option;        (* a machine's own disk: "mbr" or "gpt" (else as it starts) *)
}

let published = Pkgdb.default_url

(* a MyNOS path on the disk's FAT partition (mynos-ewyy.2: etc, home, var,
   local): imager.py's on_disk *)
let on_disk path =
  let parts = String.split_on_char '/' path in
  if List.mem ".." parts then None
  else
    List.find_map (fun (top, there) ->
        if String.starts_with ~prefix:top path then
          Some (there ^ String.sub path (String.length top) (String.length path - String.length top))
        else None)
      [ "/etc/", "etc/"; "/home/", "home/"; "/var/", "var/"; "/usr/local/", "local/" ]

let good_name n =
  let l = String.length n in
  l >= 1 && l <= 63
  && (match n.[0] with 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' -> true | _ -> false)
  && String.for_all (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> true | _ -> false) n

let is_address w =
  match String.split_on_char '.' w with
  | [ _; _; _; _ ] as l -> List.for_all (fun p -> p <> "" && String.for_all (fun c -> c >= '0' && c <= '9') p) l
  | _ -> false

let is_url w = String.starts_with ~prefix:"http://" w || String.starts_with ~prefix:"https://" w

(* [resolve name ~folder]: the file (or folder) a profile names, ~ and paths
   from the profile's folder, if it is there; [load path]: its bytes *)
let parse ~path ~text ~resolve ~load =
  let p = { path; machine = ""; name = None; keymap = None; wifi_ssid = None; wifi_pass = None; wifi_env = None;
            llm = None; telegram = None; ssh_host_key = None; ssh_keys = []; ntp = []; hosts = []; packages = [];
            services = []; files = []; secrets = []; packages_from = published; size = None; verbose = None;
            filesystem = "fat"; ocaml_native = false; keep = []; partitions = None } in
  List.iteri (fun i line ->
      let n = i + 1 in
      let line = String.trim line in
      if line <> "" && line.[0] <> '#' then begin
        let key, rest = match String.index_opt line ' ' with
          | Some j -> String.sub line 0 j, String.trim (String.sub line j (String.length line - j))
          | None -> line, "" in
        let ws = words rest in
        let fail why = bad "%s:%d: %s: %s" path n key why in
        let one () = match ws with [ w ] -> w | _ -> fail "one word wanted" in
        let yes_no () = match one () with "yes" -> true | "no" -> false | _ -> fail "yes or no" in
        let file ?(folder = false) name =
          match resolve name ~folder with
          | Some f -> f
          | None -> fail (Printf.sprintf "no %s %s" (if folder then "folder" else "file") name) in
        let text_of name =
          let f = file name in
          try load f with Sys_error m -> fail m in
        match key with
        | "machine" -> p.machine <- one ()
        | "name" -> let w = one () in if not (good_name w) then fail "letters, digits and -"; p.name <- Some w
        | "keymap" -> let w = one () in if w <> "us" && w <> "it" then fail "us or it"; p.keymap <- Some w
        | "wifi-ssid" -> if rest = "" then fail "the network's name"; p.wifi_ssid <- Some rest
        | "wifi-passphrase" ->
          let t = text_of (one ()) in
          p.wifi_pass <- Some (match String.index_opt t '\n' with Some j -> String.sub t 0 j | None -> t)
        | "wifi-env" -> p.wifi_env <- Some (text_of (one ()))
        | "llm" -> p.llm <- Some (text_of (one ()))
        | "telegram" -> p.telegram <- Some (text_of (one ()))
        | "ssh-key" -> p.ssh_keys <- p.ssh_keys @ [ text_of (one ()) ]
        | "ssh-host-key" ->
          let k = file (one ()) in
          let pub = match resolve (k ^ ".pub") ~folder:false with
            | Some f -> f | None -> fail (Printf.sprintf "no %s.pub beside it" k) in
          (try p.ssh_host_key <- Some (load k, load pub) with Sys_error m -> fail m)
        | "ntp" -> p.ntp <- p.ntp @ [ one () ]
        | "host" ->
          (match ws with
           | a :: _ :: _ when is_address a -> p.hosts <- p.hosts @ [ String.concat " " ws ]
           | _ -> fail "ADDRESS NAME...")
        | "package" ->
          if ws = [] then fail "a package's name";
          List.iter (fun w -> if not (List.mem w p.packages) then p.packages <- p.packages @ [ w ]) ws
        | "packages-from" ->
          let w = one () in
          p.packages_from <- (if is_url w then w else file ~folder:true w)
        | "service" ->
          (match ws with
           | [ ("on" | "off"); _ ] -> p.services <- p.services @ [ String.concat " " ws ]
           | _ -> fail "on NAME, or off NAME")
        | "file" | "secret" ->
          (match ws with
           | [ src; dest ] ->
             let inside = String.starts_with ~prefix:"/etc/secrets/" dest in
             if key = "file" && inside then fail "in /etc/secrets: a secret, not a file";
             if key = "secret" && not inside then fail "a secret goes in /etc/secrets";
             if on_disk dest = None then
               bad "%s: not a place on MyNOS's disk (/etc, /home, /var, /usr/local)" dest;
             let t = text_of src in
             if key = "secret" then p.secrets <- p.secrets @ [ (t, dest) ] else p.files <- p.files @ [ (t, dest) ]
           | _ -> fail "FILE PATH (a file here, where it goes in MyNOS)")
        | "size" ->
          (match int_of_string_opt (one ()) with
           | Some s when s >= 256 && String.for_all (fun c -> c >= '0' && c <= '9') (one ()) -> p.size <- Some s
           | _ -> fail "megabytes, 256 at least")
        | "partitions" ->
          (* MyNOS's imager installing on a machine's own disk: an MBR, as a
             BIOS starts it, or a GPT, as UEFI does (mynos-hxql); without it,
             as this machine was started *)
          let w = one () in if w <> "mbr" && w <> "gpt" then fail "mbr or gpt"; p.partitions <- Some w
        | "filesystem" -> let w = one () in if w <> "fat" && w <> "ext2" then fail "fat or ext2"; p.filesystem <- w
        | "verbose" -> p.verbose <- Some (yes_no ())
        | "ocaml-native" -> p.ocaml_native <- yes_no ()
        | "keep" ->
          (* MyNOS's imager, --from self: a file or folder of this MyNOS kept
             on the copy, which the clean-up would take off (a hardware
             round's switches and keys: tests/hwround) *)
          let w = one () in
          if on_disk w = None || String.ends_with ~suffix:"/" w then
            bad "%s: not a place on MyNOS's disk (/etc, /home, /var, /usr/local)" w;
          p.keep <- p.keep @ [ w ]
        | _ -> bad "%s:%d: %s: not a word of a profile (doc/guides/imager.md)" path n key
      end)
    (String.split_on_char '\n' text);
  if p.machine = "" then bad "%s: no machine" path;
  if p.wifi_env <> None && (p.wifi_ssid <> None || p.wifi_pass <> None) then
    bad "%s: wifi-env, or wifi-ssid and wifi-passphrase: not both" path;
  if p.wifi_pass <> None && p.wifi_ssid = None then bad "%s: wifi-passphrase without wifi-ssid" path;
  p

let wifi p = p.wifi_env <> None || p.wifi_ssid <> None

(* the files the profile puts on the disk: (MyNOS path, its bytes), as
   imager.py's stage_settings with the secrets (a device is the machine's
   own); the Wi-Fi's wifi.env left out (named in [left_out]) when there is
   no passphrase *)
let settings p ~left_out =
  let l = ref [] in
  let put path text = l := (path, text) :: !l in
  let lines xs = String.concat "" (List.map (fun s -> s ^ "\n") xs) in
  Option.iter (fun n -> put "/etc/ipc/name" (n ^ "\n")) p.name;
  Option.iter (fun k -> put "/etc/keymap" (k ^ "\n")) p.keymap;
  if p.ntp <> [] then put "/etc/ntp" (lines p.ntp);
  if p.hosts <> [] then put "/etc/hosts" (lines p.hosts);
  if p.services <> [] then put "/etc/services" (lines p.services);
  List.iter (fun (t, dest) -> put dest t) p.files;
  let strip_nl s =
    let n = ref (String.length s) in
    while !n > 0 && s.[!n - 1] = '\n' do decr n done;
    String.sub s 0 !n in
  if p.ssh_keys <> [] then put "/etc/secrets/ssh/authorized_keys" (lines (List.map strip_nl p.ssh_keys));
  Option.iter (fun (k, pub) ->
      put "/etc/secrets/ssh/ssh_host_ed25519_key" k;
      put "/etc/secrets/ssh/ssh_host_ed25519_key.pub" pub) p.ssh_host_key;
  (match p.wifi_env, p.wifi_ssid, p.wifi_pass with
   | Some t, _, _ -> put "/etc/secrets/wifi.env" t
   | None, Some ssid, Some pw -> put "/etc/secrets/wifi.env" (Printf.sprintf "SSID=%s\nPASSPHRASE=%s\n" ssid pw)
   | None, Some _, None -> left_out := "/etc/secrets/wifi.env" :: !left_out
   | None, None, _ -> ());
  Option.iter (put "/etc/secrets/llm.env") p.llm;
  Option.iter (put "/etc/secrets/telegram.env") p.telegram;
  List.iter (fun (t, dest) -> put dest t) p.secrets;
  List.rev !l
