(* SFTP, version 3 (draft-ietf-secsh-filexfer-02), what OpenSSH's sftp
   and scp (which has used SFTP since OpenSSH 9.0) speak: a server, for
   sshd's "sftp" subsystem, over the files of this system, and the
   client's few requests that scp needs. Packets: a uint32 length, a type,
   a request's id, its fields. Sizes and offsets are 64 bits on the wire;
   here, on i386's 31-bit ints, files stop at 1 GB. *)

open Ssh_wire

(* types *)
let init = 1 and version = 2 and op_open = 3 and op_close = 4 and op_read = 5
let op_write = 6 and op_lstat = 7 and op_fstat = 8 and op_setstat = 9
let op_fsetstat = 10 and op_opendir = 11 and op_readdir = 12 and op_remove = 13
let op_mkdir = 14 and op_rmdir = 15 and op_realpath = 16 and op_stat = 17
let op_rename = 18 and op_readlink = 19 and op_symlink = 20
let status = 101 and handle_ = 102 and data = 103 and name = 104 and attrs_ = 105

(* status codes *)
let ok = 0 and eof = 1 and no_such_file = 2 and permission_denied = 3
let failure = 4 and bad_message = 5 and op_unsupported = 8

(* open flags *)
let f_read = 1 and f_write = 2 and f_append = 4 and f_creat = 8 and f_trunc = 0x10
let f_excl = 0x20

exception Error of int * string

(* {1 Numbers} *)

(* a uint32 from a float (times pass 2^30) *)
let u32f f =
  let f = Float.max 0. (Float.min f 4294967295.) in
  let hi = int_of_float (f /. 65536.) in
  let lo = int_of_float (f -. float hi *. 65536.) in
  String.init 4 (fun i -> Char.chr (match i with
      | 0 -> hi lsr 8 | 1 -> hi land 255 | 2 -> lo lsr 8 | _ -> lo land 255))

let u64 n = u32 0 ^ u32 n

let get_u32f r =
  let s = get_raw r 4 in
  let b i = float (Char.code s.[i]) in
  ((b 0 *. 256. +. b 1) *. 256. +. b 2) *. 256. +. b 3

let get_u64 r =
  let hi = get_u32f r and lo = get_u32f r in
  if hi <> 0. || lo > float max_int then raise (Error (failure, "beyond 1 GB")) else int_of_float lo

(* {1 Attributes} *)

type attrs = {
  size : int option;
  perm : int option;
  mtime : float option;
  atime : float option;
}

let no_attrs = { size = None; perm = None; mtime = None; atime = None }

let put_attrs a =
  let flags = (if a.size <> None then 1 else 0) lor (if a.perm <> None then 4 else 0)
              lor (if a.mtime <> None then 8 else 0) in
  u32 flags
  ^ (match a.size with Some s -> u64 s | None -> "")
  ^ (match a.perm with Some p -> u32 p | None -> "")
  ^ (match a.mtime with
      | Some m -> u32f (Option.value a.atime ~default:m) ^ u32f m | None -> "")

let get_attrs r =
  let f = get_raw r 4 in
  let bit byte mask = Char.code f.[byte] land mask <> 0 in
  let size = if bit 3 1 then Some (get_u64 r) else None in
  if bit 3 2 then ignore (get_raw r 8);                       (* uid, gid *)
  let perm = if bit 3 4 then Some (int_of_float (get_u32f r)) else None in
  let atime, mtime =
    if bit 3 8 then let a = get_u32f r in let m = get_u32f r in Some a, Some m
    else None, None in
  if bit 0 0x80 then
    for _ = 1 to get_u32 r do ignore (get_str r); ignore (get_str r) done;
  { size; perm; mtime; atime }

(* {1 Packets} *)

let packet typ body = let p = byte typ ^ body in u32 (String.length p) ^ p

(* the packets whole in a buffer of bytes received: each taken out *)
let take buf =
  let s = Buffer.contents buf in
  let n = String.length s in
  if n < 4 then None
  else
    let len = get_u32 (reader s) in
    if len > 262144 + 64 then raise (Error (bad_message, "packet too long"))
    else if n < 4 + len then None
    else begin
      Buffer.clear buf;
      Buffer.add_string buf (String.sub s (4 + len) (n - 4 - len));
      Some (String.sub s 4 len)
    end

(* {1 The server} *)

(* follow: what a link leads to; else the link itself (lstat, a folder's list:
   who copies a folder does not go out of it by one) *)
let file_attrs ?(follow = true) path =
  let st = try Some ((if follow then Unix.stat else Unix.lstat) path) with _ -> None in
  let link = match st with Some { Unix.st_kind = Unix.S_LNK; _ } -> true | _ -> false in
  let dir = not link && (try Sys.is_directory path with Sys_error _ -> false) in
  let size = if dir then 0 else
      (match st with Some s -> s.Unix.st_size
                   | None -> (try In_channel.with_open_bin path In_channel.length |> Int64.to_int
                              with Sys_error _ -> 0)) in
  let mtime = match st with Some s -> s.Unix.st_mtime | None -> 0. in
  { size = Some size; perm = Some (if link then 0o120777 else if dir then 0o40755 else 0o100644);
    mtime = Some mtime; atime = Some mtime }

let longname n a =
  let kind k = match a.perm with Some p -> p land 0o170000 = k | None -> false in
  let tm = Unix.localtime (Option.value a.mtime ~default:0.) in
  let months = [| "Jan"; "Feb"; "Mar"; "Apr"; "May"; "Jun"; "Jul"; "Aug"; "Sep"; "Oct"; "Nov"; "Dec" |] in
  Printf.sprintf "%s    1 mynos    mynos  %8d %s %2d %02d:%02d %s"
    (if kind 0o40000 then "drwxr-xr-x" else if kind 0o120000 then "lrwxrwxrwx" else "-rw-r--r--") (Option.value a.size ~default:0)
    months.(tm.tm_mon) tm.tm_mday tm.tm_hour tm.tm_min n

(* "." and ".." taken out; relative paths from [home] *)
let normalize ~home p =
  let p = if p = "" then home else if p.[0] = '/' then p else Filename.concat home p in
  let parts = List.fold_left (fun acc c ->
      match c with "" | "." -> acc | ".." -> (match acc with _ :: r -> r | [] -> []) | c -> c :: acc)
      [] (String.split_on_char '/' p) in
  "/" ^ String.concat "/" (List.rev parts)

type handle = File of { path : string; ic : in_channel option; mutable oc : out_channel option }
            | Dir of string list ref * string

(* what a write could not do (the disk full), as the client should hear it *)
let writing f = try f () with Sys_error m -> raise (Error (failure, m))

let reopen f = open_out_gen [ Open_wronly; Open_binary; Open_creat ] 0o644 f

(* the file [f], open by nobody here, made [size] bytes long. MyNOS's file
   services cannot cut a file: the part that stays is copied to a file
   beside it, which takes its place; nothing is lost if that fails *)
let resize f size =
  let length = In_channel.with_open_bin f In_channel.length |> Int64.to_int in
  if size > length then
    writing (fun () ->
        Out_channel.with_open_gen [ Open_wronly; Open_binary; Open_append ] 0o644 f (fun oc ->
            let zeros = String.make 32768 '\000' in
            let rec go left =
              if left > 0 then (output_substring oc zeros 0 (min left 32768); go (left - 32768)) in
            go (size - length); flush oc))
  else if size < length then begin
    let rec free n =
      let t = Printf.sprintf "%s.sftp%d" f n in if Sys.file_exists t then free (n + 1) else t in
    let t = free 0 in
    (try
       In_channel.with_open_bin f (fun ic ->
           Out_channel.with_open_bin t (fun oc ->
               let b = Bytes.create 32768 in
               let rec go left =
                 if left > 0 then
                   match input ic b 0 (min left 32768) with
                   | 0 -> raise (Sys_error (f ^ ": shorter than it was"))
                   | n -> output oc b 0 n; go (left - n) in
               go size; flush oc));
       Sys.remove f                (* refused if another program has it open *)
     with Sys_error m ->
       (try Sys.remove t with Sys_error _ -> ());
       raise (Error (failure, m)));
    writing (fun () -> Sys.rename t f)
  end

(* a server's session: [input] gets the client's bytes, [reply] sends *)
let server ~home ~log ~(reply : string -> unit) =
  let buf = Buffer.create 65536 in
  let handles : (string, handle) Hashtbl.t = Hashtbl.create 8 in
  let next = ref 0 in
  let new_handle h = incr next; let k = string_of_int !next in Hashtbl.replace handles k h; k in
  let find k = match Hashtbl.find_opt handles k with
    | Some h -> h | None -> raise (Error (failure, "no such handle")) in
  let send_status id code msg = reply (packet status (u32 id ^ u32 code ^ str msg ^ str "")) in
  let path r = normalize ~home (get_str r) in
  let close_handle = function
    | File { ic; oc; _ } -> Option.iter close_in_noerr ic; Option.iter close_out_noerr oc
    | Dir _ -> () in
  let handle_packet p =
    let r = reader ~pos:1 p in
    let typ = Char.code p.[0] in
    if typ = init then reply (packet version (u32 3))
    else begin
      let id = get_u32 r in
      try
        match typ with
        | 3 ->
          let f = path r in
          let flags = get_u32 r in
          let _ = get_attrs r in
          let h =
            if flags land f_write <> 0 then begin
              if flags land f_excl <> 0 && Sys.file_exists f then raise (Error (failure, "exists"));
              if flags land f_creat = 0 && not (Sys.file_exists f) then raise (Error (no_such_file, f));
              let mode = [ Open_wronly; Open_binary; Open_creat ]
                         @ (if flags land f_trunc <> 0 then [ Open_trunc ] else [])
                         @ (if flags land f_append <> 0 then [ Open_append ] else []) in
              File { path = f; ic = None; oc = Some (open_out_gen mode 0o644 f) }
            end else begin
              if Sys.file_exists f && Sys.is_directory f then raise (Error (failure, f ^ " is a directory"));
              File { path = f; ic = Some (open_in_bin f); oc = None }
            end in
          reply (packet handle_ (u32 id ^ str (new_handle h)))
        | 4 ->
          let k = get_str r in
          let h = find k in
          Hashtbl.remove handles k;
          (* what was still to be written: if it cannot be, the client must
             know (it was an "ok" and a file cut short: mynos-plmg) *)
          (match h with
           | File { oc = Some oc; _ } ->
             writing (fun () -> try flush oc with e -> close_out_noerr oc; raise e)
           | _ -> ());
          close_handle h; send_status id ok ""
        | 5 ->
          let k = get_str r in
          let off = get_u64 r in
          let len = min (get_u32 r) 65536 in
          (match find k with
           | File { ic = Some ic; _ } ->
             seek_in ic off;
             let b = Bytes.create len in
             (* as much as asked, unless the file ends: one input gives
                what the channel's buffer holds, and a short read in the
                middle of a file was taken by Linux's sshfs for the
                file's bytes there (mynos-rvp5) *)
             let rec fill n =
               if n = len then n
               else match input ic b n (len - n) with 0 -> n | k -> fill (n + k) in
             let n = fill 0 in
             if n = 0 then send_status id eof "end of file"
             else reply (packet data (u32 id ^ str (Bytes.sub_string b 0 n)))
           | _ -> raise (Error (failure, "not open for reading")))
        | 6 ->
          let k = get_str r in
          let off = get_u64 r in
          let d = get_str r in
          (match find k with
           | File { oc = Some oc; _ } ->
             writing (fun () -> seek_out oc off; output_string oc d); send_status id ok ""
           | _ -> raise (Error (failure, "not open for writing")))
        | 7 | 17 ->
          let f = path r in
          if not (Sys.file_exists f) then raise (Error (no_such_file, f));
          reply (packet attrs_ (u32 id ^ put_attrs (file_attrs ~follow:(typ <> 7) f)))
        | 8 ->
          (match find (get_str r) with
           | File { path; oc; _ } -> Option.iter flush oc; reply (packet attrs_ (u32 id ^ put_attrs (file_attrs path)))
           | Dir (_, d) -> reply (packet attrs_ (u32 id ^ put_attrs (file_attrs d))))
        | 9 ->
          let f = path r in
          (* times and modes are not kept; a size is *)
          Option.iter (resize f) (get_attrs r).size;
          send_status id ok ""
        | 10 ->
          (* OpenSSH's scp opens a file without emptying it, writes it, then
             says its size: shorter than the file it wrote over, that one's
             end stayed (mynos-plmg) *)
          (match find (get_str r), (get_attrs r).size with
           | File ({ oc = Some oc; path; _ } as h), Some size ->
             writing (fun () -> flush oc);
             if out_channel_length oc <> size then begin
               h.oc <- None;
               close_out_noerr oc;
               Fun.protect ~finally:(fun () ->
                   h.oc <- (try Some (reopen path) with Sys_error _ -> None))
                 (fun () -> resize path size)
             end
           | _, Some _ -> raise (Error (failure, "not open for writing"))
           | _, None -> ());
          send_status id ok ""
        | 11 ->
          let d = path r in
          let names = try Sys.readdir d with Sys_error _ -> raise (Error (no_such_file, d)) in
          Array.sort compare names;
          reply (packet handle_ (u32 id ^ str (new_handle (Dir (ref (Array.to_list names), d)))))
        | 12 ->
          (match find (get_str r) with
           | Dir (left, d) ->
             if !left = [] then send_status id eof "end of directory"
             else begin
               let now = List.filteri (fun i _ -> i < 64) !left in
               left := List.filteri (fun i _ -> i >= 64) !left;
               let entries = List.map (fun n ->
                   let a = file_attrs ~follow:false (Filename.concat d n) in
                   str n ^ str (longname n a) ^ put_attrs a) now in
               reply (packet name (u32 id ^ u32 (List.length now) ^ String.concat "" entries))
             end
           | File _ -> raise (Error (failure, "not a directory")))
        | 13 -> let f = path r in
          (try Sys.remove f with Sys_error e -> raise (Error (failure, e))); send_status id ok ""
        | 14 -> let d = path r in
          (try Sys.mkdir d 0o755 with Sys_error e -> raise (Error (failure, e))); send_status id ok ""
        | 15 -> let d = path r in
          (try Sys.rmdir d with Sys_error e -> raise (Error (failure, e))); send_status id ok ""
        | 16 ->
          let p = path r in
          reply (packet name (u32 id ^ u32 1 ^ str p ^ str p ^ put_attrs no_attrs))
        | 18 ->
          let a = path r in
          let b = path r in
          (try Sys.rename a b with Sys_error e -> raise (Error (failure, e))); send_status id ok ""
        | _ -> send_status id op_unsupported "not supported"
      with
      | Error (code, m) -> send_status id code m
      | Sys_error m -> send_status id (if Sys.file_exists m then failure else no_such_file) m
      | Bad m -> send_status id bad_message m
    end in
  let input d =
    Buffer.add_string buf d;
    let rec go () = match take buf with
      | Some p when p <> "" -> handle_packet p; go ()
      | _ -> () in
    try go () with Error (_, m) | Bad m -> log ("sftp: " ^ m) in
  let stop () = Hashtbl.iter (fun _ h -> close_handle h) handles; Hashtbl.reset handles in
  input, stop

(* {1 The client} *)

type client = {
  send : string -> unit;          (* bytes to the server *)
  recv : unit -> string;          (* the next packet, waited for *)
  mutable id : int;
}

let request c typ body =
  c.id <- c.id + 1;
  c.send (packet typ (u32 c.id ^ body));
  let p = c.recv () in
  let r = reader ~pos:1 p in
  if get_u32 r <> c.id then raise (Error (bad_message, "reply out of order"));
  Char.code p.[0], r

let check (typ, r) =
  if typ = status then begin
    let code = get_u32 r in
    let msg = get_str r in
    if code <> ok then raise (Error (code, msg))
  end else raise (Error (bad_message, "unexpected reply"))

let start c =
  c.send (packet init (u32 3));
  let p = c.recv () in
  if p = "" || Char.code p.[0] <> version then raise (Error (bad_message, "no SFTP version"))

let realpath c p =
  match request c op_realpath (str p) with
  | 104, r -> let _ = get_u32 r in get_str r
  | x -> check x; p

let stat c p =
  match request c op_stat (str p) with
  | 105, r -> Some (get_attrs r)
  | 101, r -> let code = get_u32 r in
    if code = no_such_file then None else raise (Error (code, get_str r))
  | x -> check x; None

let is_dir a = match a.perm with Some p -> p land 0o170000 = 0o040000 | None -> false

let open_ c p flags =
  match request c op_open (str p ^ u32 flags ^ put_attrs { no_attrs with perm = Some 0o644 }) with
  | 102, r -> get_str r
  | x -> check x; ""

let close c h = check (request c op_close (str h))

let chunk = 32768

(* a remote file to [out]; its size *)
let download c p out =
  let h = open_ c p f_read in
  let rec go off =
    match request c op_read (str h ^ u64 off ^ u32 chunk) with
    | 103, r -> let d = get_str r in out d; go (off + String.length d)
    | 101, r ->
      let code = get_u32 r in
      if code = eof then off else raise (Error (code, get_str r))
    | x -> check x; off in
  let n = go 0 in
  close c h; n

(* bytes from [input] (a chunk at a time, "" at the end) to a remote file *)
let upload c p input =
  let h = open_ c p (f_write lor f_creat lor f_trunc) in
  let rec go off =
    match input chunk with
    | "" -> off
    | d -> check (request c op_write (str h ^ u64 off ^ str d)); go (off + String.length d) in
  let n = go 0 in
  close c h; n

let mkdir c p = check (request c op_mkdir (str p ^ put_attrs no_attrs))

(* a directory's names (without . and ..) and their attributes *)
let readdir c p =
  let h = match request c op_opendir (str p) with
    | 102, r -> get_str r | x -> check x; "" in
  let rec go acc =
    match request c op_readdir (str h) with
    | 104, r ->
      let n = get_u32 r in
      let l = List.init n (fun _ -> let f = get_str r in let _ = get_str r in f, get_attrs r) in
      go (List.rev_append l acc)
    | 101, r ->
      let code = get_u32 r in
      if code = eof then List.rev acc else raise (Error (code, get_str r))
    | x -> check x; List.rev acc in
  let l = go [] in
  close c h;
  List.filter (fun (f, _) -> f <> "." && f <> "..") l
