(* httpd: a small web server for MyNOS, in OCaml, over the network service
   (module Net). It serves the files of a directory over HTTP/1.0, with 8
   worker domains, and lists directories. The directory is /var/www,
   made at the first start if there is none: only what is put there is
   on the web, not the rest of the disk. Hidden files (".name") and
   ".env" files (configuration, keys) are neither served nor listed.

     httpd [-w] [DIR [PORT]]   DIR: /var/www by default, PORT: 80

   It also receives files: PUT writes one (curl -T FILE URL), and a
   directory's listing has a form that sends several (POST, multipart),
   into the served directory. Writing is allowed to the computer QEMU runs on
   (the client 10.0.2.2, when MyNOS is 10.0.2.15 on QEMU's user network:
   what tools/run-demo.sh forwards), and to anyone with -w. A write must
   name this server in Host, and in Origin if there is one: a page of
   another site, open in a browser, cannot send it.

   The graphical session's screen in a browser (mynos-c9g3.4): /screen is
   a page (/share/screen.html on the RAM disk) whose RFB client talks over a
   WebSocket, /screen/ws, which httpd joins to vncd (127.0.0.1:5900).
   Allowed to whom may write (above), and to ssh -L to httpd, no other
   program of this machine; Host and Origin must name this server.

   The agents' questions (mynos-hhmr.7): /approvals lists what agents ask
   approvalsd before they change things, with buttons and a note, for a
   phone or another computer. Off until /etc/secrets/approvals.key holds a key
   (12 characters or more); the page asks for it once, then keeps it in a
   cookie (SameSite=Strict). Its forms, as writes, must name this server
   in Host and Origin. Plain HTTP: over WireGuard or an SSH tunnel, or a
   network you trust.

   init starts it at boot; tools/run-demo.sh forwards the host's port 8080
   to it: http://localhost:8080/ shows /var/www. *)

let open_writes, args =
  match List.tl (Array.to_list Sys.argv) with
  | "-w" :: rest -> true, rest
  | rest -> false, rest
let root = match args with d :: _ -> d | [] -> "/var/www"
let port = match args with _ :: p :: _ -> int_of_string p | _ -> 80

let log fmt = Printf.ksprintf (fun s -> Mynos.log ("httpd: " ^ s ^ "\n")) fmt

let content_type name =
  match String.lowercase_ascii (Filename.extension name) with
  | ".html" | ".htm" -> "text/html"
  | ".txt" | ".ml" | ".mli" | ".c" | ".h" | ".md" | ".rc" | ".bat" | "" ->
    "text/plain; charset=utf-8"
  | ".png" -> "image/png"
  | ".jpg" | ".jpeg" -> "image/jpeg"
  | ".css" -> "text/css"
  | _ -> "application/octet-stream"

let html_escape s =
  let b = Buffer.create (String.length s) in
  String.iter (function
      | '<' -> Buffer.add_string b "&lt;" | '>' -> Buffer.add_string b "&gt;"
      | '&' -> Buffer.add_string b "&amp;" | '"' -> Buffer.add_string b "&quot;"
      | c -> Buffer.add_char b c) s;
  Buffer.contents b

(* %XX in a path *)
let decode s =
  let b = Buffer.create (String.length s) in
  let rec go i =
    if i < String.length s then
      if s.[i] = '%' && i + 2 < String.length s then
        match int_of_string_opt ("0x" ^ String.sub s (i + 1) 2) with
        | Some c -> Buffer.add_char b (Char.chr c); go (i + 3)
        | None -> Buffer.add_char b '%'; go (i + 1)
      else (Buffer.add_char b s.[i]; go (i + 1)) in
  go 0;
  Buffer.contents b

(* names not to be served: hidden files, and .env files, which hold
   configuration and keys (mynos-n16); FAT names ignore case *)
let private_name n =
  n = "" || n.[0] = '.' || Filename.check_suffix (String.lowercase_ascii n) ".env"

(* [upload]: the listing ends with a form that sends files into it *)
let listing ~upload path dir =
  let names = Sys.readdir dir |> Array.to_list
              |> List.filter (fun n -> not (private_name n)) |> Array.of_list in
  Array.sort compare names;
  let link n =
    let d = try Sys.is_directory (Filename.concat dir n) with Sys_error _ -> false in    (* (a link to nothing) *)
    Printf.sprintf "<li><a href=\"%s%s\">%s%s</a></li>\n"
      (html_escape n) (if d then "/" else "") (html_escape n) (if d then "/" else "") in
  Printf.sprintf
    "<!doctype html>\n<html><head><meta charset=\"utf-8\"><title>MyNOS %s</title></head>\n\
     <body><h1>MyNOS: %s</h1>\n<ul>\n%s</ul>\n%s\
     <p><small>served by httpd, in OCaml, on MyNOS</small></p></body></html>\n"
    (html_escape path) (html_escape path)
    (String.concat "" (Array.to_list (Array.map link names)))
    (if upload then
       "<form method=\"post\" enctype=\"multipart/form-data\">\
        <input type=\"file\" name=\"file\" multiple> \
        <button>Upload</button> (into this directory)</form>\n"
     else "")

let response ?(headers = "") status ctype body =
  Printf.sprintf "HTTP/1.0 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\n%s\
                  Server: MyNOS httpd\r\nConnection: close\r\n\r\n%s"
    status ctype (String.length body) headers body

let text status body = response status "text/plain" (body ^ "\n")

(* {1 Reading a connection} *)

(* [sub] in [s] from [from]: its place *)
let find sub s from =
  let n = String.length sub and m = String.length s in
  let rec go i =
    if i + n > m then None
    else if String.unsafe_get s i = String.unsafe_get sub 0 && String.sub s i n = sub then Some i
    else go (i + 1) in
  go from

(* a connection's bytes: those read but not yet used, then more on demand *)
type conn = { recv : unit -> string; mutable pending : string }

let more c =
  match c.recv () with
  | "" -> false
  | data -> c.pending <- c.pending ^ data; true

(* the request's head: up to the empty line, without it; what follows
   stays pending *)
let read_head c =
  let rec go () =
    match find "\r\n\r\n" c.pending 0 with
    | Some i ->
      let head = String.sub c.pending 0 i in
      c.pending <- String.sub c.pending (i + 4) (String.length c.pending - i - 4);
      head
    | None ->
      if String.length c.pending > 16384 || not (more c) then c.pending
      else go () in
  go ()

type request = { meth : string; target : string; headers : (string * string) list }

let parse_head head =
  match String.split_on_char '\n' head with
  | [] -> None
  | first :: lines ->
    match String.split_on_char ' ' (String.trim first) with
    | meth :: target :: _ ->
      let headers = List.filter_map (fun l ->
          match String.index_opt l ':' with
          | Some i ->
            Some (String.lowercase_ascii (String.trim (String.sub l 0 i)),
                  String.trim (String.sub l (i + 1) (String.length l - i - 1)))
          | None -> None) lines in
      Some { meth; target; headers }
    | _ -> None

let header r name = List.assoc_opt name r.headers

(* {1 The files} *)

(* a target's path inside [root], or the answer that refuses it *)
let resolve target =
  let path = decode (List.hd (String.split_on_char '?' target)) in
  let parts = List.filter (fun p -> p <> "" && p <> ".") (String.split_on_char '/' path) in
  if List.mem ".." parts then Error (text "403 Forbidden" "forbidden")
  else if List.exists private_name parts then Error (text "404 Not Found" "not found")
  else begin
    (* a symbolic link in the folder served is not followed: who puts one
       there does not publish the place it leads to (doc/decisions/ext2.md) *)
    let link p = match (Unix.lstat p).Unix.st_kind with k -> k = Unix.S_LNK | exception Unix.Unix_error _ -> false in
    let file, out = List.fold_left (fun (at, out) n -> let p = Filename.concat at n in p, out || link p) (root, false) parts in
    if out then Error (text "404 Not Found" "not found") else Ok (path, file)
  end

let rec mkdirs d =
  if not (Sys.file_exists d) then begin
    mkdirs (Filename.dirname d);
    Sys.mkdir d 0o755
  end

(* write [file] from [chunks] (it gives "" at the end): into a hidden
   file first, which replaces [file] only when complete, so that a
   transfer cut short leaves the old one. The bytes written *)
let save file chunks =
  let dir = Filename.dirname file in
  mkdirs dir;
  let part = Filename.concat dir (".upload-" ^ Filename.basename file) in
  let written = ref 0 in
  (match Save.with_open_bin part (fun oc ->
       let rec go () =
         match chunks () with
         | "" -> ()
         | s -> Out_channel.output_string oc s; written := !written + String.length s; go () in
       go ()) with
   | () -> ()
   | exception e -> (try Sys.remove part with Sys_error _ -> ()); raise e);
  if Sys.file_exists file then Sys.remove file;
  Sys.rename part file;
  !written

exception Incomplete

(* the body: [len] bytes, the pending ones first, as chunks *)
let body_chunks c len =
  let left = ref len in
  fun () ->
    if !left = 0 then ""
    else begin
      if c.pending = "" && not (more c) then raise Incomplete;
      let n = min !left (String.length c.pending) in
      let s = String.sub c.pending 0 n in
      c.pending <- String.sub c.pending n (String.length c.pending - n);
      left := !left - n;
      s
    end

(* a multipart/form-data body (RFC 7578): each part with a file name is
   saved into [dir], as it arrives. The names saved, and their sizes *)
let save_parts c len boundary dir =
  let chunk = body_chunks c len in
  (* the body's bytes not yet used: [c.pending] holds the rest of the
     connection's; [buf] the body's *)
  let buf = ref "" in
  let fill () = match chunk () with "" -> false | s -> buf := !buf ^ s; true in
  let rec upto sub =
    match find sub !buf 0 with
    | Some i ->
      let before = String.sub !buf 0 i in
      buf := String.sub !buf (i + String.length sub) (String.length !buf - i - String.length sub);
      before
    | None -> if fill () then upto sub else raise Incomplete in
  let delim = "\r\n--" ^ boundary in
  (* a part's data, as chunks, up to the delimiter (kept: its last bytes
     may be in the next chunk) *)
  let data () =
    let finished = ref false in
    fun () ->
      if !finished then ""
      else
        let rec go () =
          match find delim !buf 0 with
          | Some i ->
            let s = String.sub !buf 0 i in
            buf := String.sub !buf (i + String.length delim) (String.length !buf - i - String.length delim);
            finished := true;
            s
          | None ->
            let keep = String.length delim - 1 in
            let n = String.length !buf - keep in
            if n > 0 then begin
              let s = String.sub !buf 0 n in
              buf := String.sub !buf n keep; s
            end else if fill () then go () else raise Incomplete in
        go () in
  let filename headers =
    (* Content-Disposition: form-data; name="file"; filename="a.png" *)
    match find "filename=\"" headers 0 with
    | None -> None
    | Some i ->
      let j = i + 10 in
      match String.index_from_opt headers j '"' with
      | Some k -> Some (Filename.basename (String.sub headers j (k - j)))
      | None -> None in
  ignore (upto ("--" ^ boundary));
  let rec parts acc =
    (* after a delimiter: "--" ends the body, CRLF begins a part *)
    while String.length !buf < 2 && fill () do () done;
    if String.length !buf >= 2 && String.sub !buf 0 2 = "--" then List.rev acc
    else begin
      ignore (upto "\r\n");
      let headers = upto "\r\n\r\n" in
      let chunks = data () in
      match filename headers with
      | Some name when name <> "" && not (private_name name) && name <> ".." ->
        let n = save (Filename.concat dir name) chunks in
        parts ((name, n) :: acc)
      | _ ->
        (* a field, or no file chosen, or a name refused: read past it *)
        while chunks () <> "" do () done;
        parts acc
    end in
  let saved = parts [] in
  (* the epilogue, if any *)
  (try while chunk () <> "" do () done with Incomplete -> ());
  saved

(* {1 Who may write} *)

(* the host part of "name:port" *)
let host_name h =
  let h = String.lowercase_ascii h in
  match String.rindex_opt h ':' with Some i -> String.sub h 0 i | None -> h

(* Host names this server, and Origin, if any, too: a browser always
   sends Origin with a form posted from another site's page, and a page
   whose name leads here (DNS rebinding) still sends its own Host *)
let addressed_here r address =
  let ours h = List.mem (host_name h) [ "localhost"; "127.0.0.1"; address ] in
  (match header r "host" with Some h -> ours h | None -> false)
  && (match header r "origin" with
      | None -> true
      | Some o ->
        let p = "http://" in
        String.length o > String.length p && String.sub o 0 (String.length p) = p
        && ours (String.sub o (String.length p) (String.length o - String.length p)))

let config n = try Some (Net.call n Net.Config) with _ -> None

(* QEMU's user network: MyNOS 10.0.2.15, the gateway 10.0.2.2, which is
   also where the host's forwarded connections come from *)
let may_write n peer =
  open_writes
  || (match config n with
      | Some c -> c.Net.address = "10.0.2.15" && c.Net.gateway = "10.0.2.2" && peer = "10.0.2.2"
      | None -> false)

(* {1 The agents' questions: /approvals} *)

let approvals_key () =
  match In_channel.with_open_bin "/etc/secrets/approvals.key" In_channel.input_all with
  | k -> String.trim k
  | exception Sys_error _ -> ""

let cookie r name =
  match header r "cookie" with
  | None -> None
  | Some c ->
    List.find_map (fun kv ->
        match String.index_opt kv '=' with
        | Some i when String.trim (String.sub kv 0 i) = name ->
          Some (String.trim (String.sub kv (i + 1) (String.length kv - i - 1)))
        | _ -> None) (String.split_on_char ';' c)

(* application/x-www-form-urlencoded *)
let form body =
  List.filter_map (fun kv ->
      let plus = String.map (fun c -> if c = '+' then ' ' else c) in
      match String.index_opt kv '=' with
      | Some i -> Some (decode (plus (String.sub kv 0 i)),
                        decode (plus (String.sub kv (i + 1) (String.length kv - i - 1))))
      | None -> None) (String.split_on_char '&' body)

let page title body =
  response "200 OK" "text/html; charset=utf-8"
    (Printf.sprintf
       "<!doctype html>\n<html><head><meta charset=\"utf-8\">\
        <meta name=\"viewport\" content=\"width=device-width\">%s<title>%s</title>\
        <style>body{font-family:sans-serif;max-width:40em;margin:1em auto;padding:0 1em}\
        .q{border:1px solid #c8d2dc;border-radius:6px;padding:.6em;margin:.8em 0}\
        .m{color:#5a6670;font-size:90%%}button{font-size:110%%;margin:.2em}\
        input[type=text]{width:95%%}</style></head>\n<body><h1>%s</h1>\n%s\
        <p class=\"m\">approvalsd, through httpd, on MyNOS</p></body></html>\n"
       (if title = "Approvals" then "<meta http-equiv=\"refresh\" content=\"5\">" else "")
       title title body)

let see_other ?(headers = "") () =
  response ~headers:("Location: /approvals\r\n" ^ headers) "303 See Other" "text/plain" ""

let approvals_page n c r =
  let key = approvals_key () in
  let address = match config n with Some cfg -> cfg.Net.address | None -> "" in
  if String.length key < 12 then
    text "404 Not Found"
      "no approvals page: write a key of 12 characters or more in /etc/secrets/approvals.key"
  else
    let signed = cookie r "approvals" = Some key in
    let body () =
      match Option.bind (header r "content-length") int_of_string_opt with
      | Some len when len <= 65536 ->
        let b = Buffer.create len in
        let next = body_chunks c len in
        let rec go () = match next () with "" -> () | d -> Buffer.add_string b d; go () in
        go (); form (Buffer.contents b)
      | _ -> [] in
    match r.meth with
    | "POST" when not (addressed_here r address) ->
      text "403 Forbidden" "Host or Origin is not this server"
    | "POST" ->
      let f = body () in
      (match List.assoc_opt "key" f, List.assoc_opt "id" f with
       | Some k, _ when k = key ->
         see_other ~headers:(Printf.sprintf "Set-Cookie: approvals=%s; Path=/approvals; \
                                              HttpOnly; SameSite=Strict\r\n" key) ()
       | Some _, _ -> text "403 Forbidden" "not the key"
       | None, Some id when signed ->
         let a = match List.assoc_opt "answer" f with
           | Some "yes" -> Some Approvals.Yes | Some "no" -> Some No | Some "all" -> Some All
           | _ -> None in
         (match int_of_string_opt id, a with
          | Some id, Some a ->
            (match Approvals.call (Approvals.connect ()) (Approvals.Answer (id, a,
                     String.trim (Option.value (List.assoc_opt "note" f) ~default:""))) with
             | () -> see_other ()
             | exception Ipc.Remote_error (_, m) -> text "409 Conflict" m
             | exception Mynos.Error _ -> text "503 Service Unavailable" "no approvals service")
          | _ -> text "400 Bad Request" "an id and an answer are needed")
       | _ -> text "403 Forbidden" "the key first")
    | _ when not signed ->
      page "The key"
        "<form method=\"post\" action=\"/approvals\"><p>The key of this machine's \
         approvals (/etc/secrets/approvals.key):</p><input type=\"password\" name=\"key\"> \
         <button>Enter</button></form>"
    | _ ->
      match Approvals.call (Approvals.connect ()) Approvals.Pending with
      | exception Mynos.Error _ -> page "Approvals" "<p>No approvals service (approvalsd).</p>"
      | [] -> page "Approvals" "<p>Nothing waits for an answer.</p>"
      | ps ->
        page "Approvals" (String.concat "" (List.map (fun (p : Approvals.pending) ->
            Printf.sprintf
              "<div class=\"q\"><b>%s</b><br><span class=\"m\">%s; task: %s</span>\
               <form method=\"post\" action=\"/approvals\">\
               <input type=\"hidden\" name=\"id\" value=\"%d\">\
               <input type=\"text\" name=\"note\" placeholder=\"a note for the agent (optional)\"><br>\
               <button name=\"answer\" value=\"yes\">Allow</button>\
               <button name=\"answer\" value=\"no\">Deny</button>\
               <button name=\"answer\" value=\"all\">Allow the task</button></form></div>\n"
              (html_escape p.action) (html_escape p.asker) (html_escape p.task) p.id) ps))

(* {1 Answers} *)

let get n peer r =
  match resolve r.target with
  | Error answer -> answer
  | Ok (path, file) ->
    match Sys.is_directory file with
    | true -> response "200 OK" "text/html; charset=utf-8" (listing ~upload:(may_write n peer) path file)
    | false ->
      response "200 OK" (content_type file) (In_channel.with_open_bin file In_channel.input_all)
    | exception Sys_error _ -> text "404 Not Found" "not found"

let write n peer c r =
  let address = match config n with Some cfg -> cfg.Net.address | None -> "" in
  if not (may_write n peer) then
    text "403 Forbidden" "writing is off (httpd -w turns it on)"
  else if not (addressed_here r address) then
    text "403 Forbidden" "Host or Origin is not this server"
  else
    match resolve r.target, Option.bind (header r "content-length") int_of_string_opt with
    | Error answer, _ -> answer
    | _, None -> text "411 Length Required" "a length is needed (Content-Length)"
    | Ok (path, file), Some len ->
      match r.meth with
      | "PUT" ->
        if Sys.file_exists file && Sys.is_directory file then
          text "409 Conflict" (path ^ " is a directory")
        else begin
          let existed = Sys.file_exists file in
          let n = save file (body_chunks c len) in
          log "%s PUT %s: %d bytes written" peer path n;
          text (if existed then "200 OK" else "201 Created")
            (Printf.sprintf "%s: %d bytes written" path n)
        end
      | _ ->
        let ctype = Option.value (header r "content-type") ~default:"" in
        match find "boundary=" ctype 0 with
        | None -> text "415 Unsupported Media Type" "a form (multipart/form-data) is needed"
        | Some i ->
          let b = String.sub ctype (i + 9) (String.length ctype - i - 9) in
          let b = match String.index_opt b ';' with Some j -> String.sub b 0 j | None -> b in
          let b = String.trim b in
          let b = if String.length b >= 2 && b.[0] = '"' then String.sub b 1 (String.length b - 2) else b in
          if not (Sys.file_exists file && Sys.is_directory file) then
            text "404 Not Found" "not a directory"
          else begin
            let saved = save_parts c len b file in
            List.iter (fun (name, n) -> log "%s POST %s: %s, %d bytes written" peer path name n) saved;
            (* back to the listing, which now shows them *)
            response ~headers:(Printf.sprintf "Location: %s\r\n" r.target) "303 See Other" "text/plain"
              (String.concat "" (List.map (fun (name, n) -> Printf.sprintf "%s: %d bytes written\n" name n) saved))
          end

(* {1 The screen: a WebSocket (RFC 6455) joined to vncd} *)

(* SHA-1 (RFC 3174), for the handshake: in Int32, an int being 31 bits
   on the i386 *)
let sha1 s =
  let ( +: ) = Int32.add and rol x n = Int32.logor (Int32.shift_left x n) (Int32.shift_right_logical x (32 - n)) in
  let ml = String.length s in
  let padded = Buffer.create (ml + 72) in
  Buffer.add_string padded s; Buffer.add_char padded '\x80';
  while (Buffer.length padded + 8) mod 64 <> 0 do Buffer.add_char padded '\000' done;
  let bits = ml * 8 in
  for k = 7 downto 0 do Buffer.add_char padded (Char.chr (if k >= 4 then 0 else (bits lsr (8 * k)) land 0xFF)) done;
  let m = Buffer.contents padded in
  let h = [| 0x67452301l; 0xEFCDAB89l; 0x98BADCFEl; 0x10325476l; 0xC3D2E1F0l |] in
  let w = Array.make 80 0l in
  for chunk = 0 to String.length m / 64 - 1 do
    for i = 0 to 15 do w.(i) <- String.get_int32_be m (chunk * 64 + 4 * i) done;
    for i = 16 to 79 do
      w.(i) <- rol (Int32.logxor (Int32.logxor w.(i - 3) w.(i - 8)) (Int32.logxor w.(i - 14) w.(i - 16))) 1
    done;
    let a = ref h.(0) and b = ref h.(1) and c = ref h.(2) and d = ref h.(3) and e = ref h.(4) in
    for i = 0 to 79 do
      let f, k =
        if i < 20 then Int32.logor (Int32.logand !b !c) (Int32.logand (Int32.lognot !b) !d), 0x5A827999l
        else if i < 40 then Int32.logxor !b (Int32.logxor !c !d), 0x6ED9EBA1l
        else if i < 60 then
          Int32.logor (Int32.logor (Int32.logand !b !c) (Int32.logand !b !d)) (Int32.logand !c !d), 0x8F1BBCDCl
        else Int32.logxor !b (Int32.logxor !c !d), 0xCA62C1D6l in
      let t = rol !a 5 +: f +: !e +: k +: w.(i) in
      e := !d; d := !c; c := rol !b 30; b := !a; a := t
    done;
    h.(0) <- h.(0) +: !a; h.(1) <- h.(1) +: !b; h.(2) <- h.(2) +: !c;
    h.(3) <- h.(3) +: !d; h.(4) <- h.(4) +: !e
  done;
  let out = Bytes.create 20 in
  Array.iteri (fun i v -> Bytes.set_int32_be out (4 * i) v) h;
  Bytes.to_string out

let base64 s =
  let tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" in
  let b = Buffer.create (4 * (String.length s + 2) / 3) and n = String.length s in
  let byte i = if i < n then Char.code s.[i] else 0 in
  let i = ref 0 in
  while !i < n do
    let v = (byte !i lsl 16) lor (byte (!i + 1) lsl 8) lor byte (!i + 2) in
    Buffer.add_char b tbl.[(v lsr 18) land 63];
    Buffer.add_char b tbl.[(v lsr 12) land 63];
    Buffer.add_char b (if !i + 1 < n then tbl.[(v lsr 6) land 63] else '=');
    Buffer.add_char b (if !i + 2 < n then tbl.[v land 63] else '=');
    i := !i + 3
  done;
  Buffer.contents b

(* a frame of ours (a server's: not masked) *)
let ws_frame opcode payload =
  let n = String.length payload in
  let b = Buffer.create (n + 10) in
  Buffer.add_char b (Char.chr (0x80 lor opcode));
  if n < 126 then Buffer.add_char b (Char.chr n)
  else if n < 65536 then begin
    Buffer.add_char b '\126'; Buffer.add_char b (Char.chr (n lsr 8)); Buffer.add_char b (Char.chr (n land 0xFF))
  end else begin
    Buffer.add_char b '\127';
    for k = 7 downto 0 do Buffer.add_char b (Char.chr (if k >= 4 then 0 else (n lsr (8 * k)) land 0xFF)) done
  end;
  Buffer.add_string b payload;
  Buffer.contents b

(* the client's next frame: (opcode, payload unmasked); End_of_file at the end *)
let rec ws_read c =
  let need k = while String.length c.pending < k do if not (more c) then raise End_of_file done in
  need 2;
  let b0 = Char.code c.pending.[0] and b1 = Char.code c.pending.[1] in
  let len7 = b1 land 0x7F and masked = b1 land 0x80 <> 0 in
  let hd, len =
    if len7 = 126 then (need 4; 4, String.get_uint16_be c.pending 2)
    else if len7 = 127 then (need 10; 10, Int32.to_int (String.get_int32_be c.pending 6))
    else 2, len7 in
  let mk = if masked then 4 else 0 in
  need (hd + mk + len);
  let key = String.sub c.pending hd mk in
  let payload = Bytes.of_string (String.sub c.pending (hd + mk) len) in
  if masked then Bytes.iteri (fun i ch -> Bytes.set payload i (Char.chr (Char.code ch lxor Char.code key.[i land 3]))) payload;
  c.pending <- String.sub c.pending (hd + mk + len) (String.length c.pending - hd - mk - len);
  match b0 land 0x0F with
  | 9 -> (9, Bytes.to_string payload)                (* a ping: its pong, by the caller *)
  | 10 -> ws_read c                                  (* a pong: nothing *)
  | op -> (op, Bytes.to_string payload)

(* who drives the screen has the keyboard and the mouse: of this
   machine's programs only nettools' (sshd: ssh -L), a person's
   (mynos-ljp7; vncd does the same with who connects to it, us too) *)
let may_see_screen n s peer =
  match Net.call n (Net.Peers s) with
  | [] -> may_write n peer
  (* (the screen's user's, or the system's sshd for that user; another's ssh -L
     connects as that other: doc/decisions/users.md) *)
  | pids ->
    let first = if Users.there () then (try Users.call Users.First with _ -> 0) else 0 in
    List.for_all (fun p -> List.mem (Identity.of_pid p).user [ 0; first ] && Person.refused [ "nettools" ] p = None) pids
  | exception _ -> false

(* /screen/ws: the handshake, then the browser's frames to vncd and
   vncd's bytes to the browser, until one side ends *)
let screen_ws n s peer c r =
  let address = match config n with Some cfg -> cfg.Net.address | None -> "" in
  if not (may_see_screen n s peer) then
    Some (text "403 Forbidden" "the screen: through ssh -L, from QEMU's host, or with httpd -w")
  else if not (addressed_here r address) then
    Some (text "403 Forbidden" "Host or Origin is not this server")
  else match header r "sec-websocket-key" with
    | None -> Some (text "400 Bad Request" "a WebSocket is needed (Upgrade: websocket)")
    | Some key ->
      let accept = base64 (sha1 (key ^ "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")) in
      ignore (Net.call n (Net.Send (s, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\
                                         Connection: Upgrade\r\nSec-WebSocket-Accept: " ^ accept ^ "\r\n\r\n")));
      Net.call n (Net.Set_timeout (s, 0));
      let wl = Mutex.create () in
      let to_browser op data = Mutex.protect wl (fun () -> ignore (Net.call n (Net.Send (s, ws_frame op data)))) in
      (match Net.call n (Net.Connect ("127.0.0.1", 5900)) with
       | exception _ ->
         to_browser 8 "\003\243vncd is not running (start it: vncd &)"
       | v ->
         log "%s: the screen, through vncd" peer;
         let vr = Net.connect () and vw = Net.connect () in
         let back = Domain.spawn (fun () ->
             let rec go () =
               match Net.call vr (Net.Recv (v, 65536)) with
               | "" -> ()
               | d -> to_browser 2 d; go ()
               | exception _ -> () in
             go ();
             (try to_browser 8 "" with _ -> ());
             (try Net.call vw (Net.Close s) with _ -> ())) in
         (try
            let rec go () =
              match ws_read c with
              | (2 | 0 | 1), d -> ignore (Net.call vw (Net.Send (v, d))); go ()
              | 9, d -> to_browser 10 d; go ()
              | _ -> () in
            go ()
          with _ -> ());
         (try Net.call vw (Net.Close v) with _ -> ());
         Domain.join back;
         log "%s: the screen closed" peer);
      None

(* one connection: the request, the reply. A connection that sends nothing
   (browsers open some in advance) times out instead of holding a worker *)
let serve n s peer =
  (try
     Net.call n (Net.Set_timeout (s, 10000));
     let c = { recv = (fun () -> Net.call n (Net.Recv (s, 65536))); pending = "" } in
     let head = read_head c in
     if head <> "" then begin
       let reply =
         match parse_head head with
         | Some ({ meth = "GET"; target = "/screen/ws"; _ } as r) ->
           (match screen_ws n s peer c r with Some answer -> answer | None -> "")
         | Some { meth = "GET"; target = "/screen" | "/screen/"; _ } ->
           (match In_channel.with_open_bin "/share/screen.html" In_channel.input_all with
            | page -> response "200 OK" "text/html; charset=utf-8" page
            | exception Sys_error _ -> text "404 Not Found" "no /share/screen.html")
         | Some ({ meth = "GET" | "POST"; target = "/approvals" | "/approvals/"; _ } as r) ->
           approvals_page n c r
         | Some ({ meth = "GET"; _ } as r) -> get n peer r
         | Some ({ meth = "PUT" | "POST"; _ } as r) ->
           (* curl waits a second for this before it sends a large body *)
           if header r "expect" = Some "100-continue" then
             ignore (Net.call n (Net.Send (s, "HTTP/1.1 100 Continue\r\n\r\n")));
           (match write n peer c r with
            | answer -> answer
            | exception Incomplete -> text "400 Bad Request" "the body ended early"
            | exception Sys_error m -> log "%s: %s" peer m; text "500 Internal Server Error" m)
         | _ -> text "400 Bad Request" "bad request" in
       log "%s %s" peer (String.trim (List.hd (String.split_on_char '\n' head)));
       if reply <> "" then ignore (Net.call n (Net.Send (s, reply)))
     end
   with Ipc.Remote_error (_, m) -> log "%s: %s" peer m);
  (try Net.call n (Net.Close s) with Ipc.Remote_error _ -> ())

(* connections are served by a few domains at once, so that a slow or idle
   one does not stop the others: the main domain accepts them and queues
   them for the workers *)
let workers = 8
let queue = Queue.create ()
let lock = Mutex.create ()
let nonempty = Condition.create ()

(* each connection comes with the network service it was accepted from:
   after netd restarts, the next ones come from the new one *)
let worker () =
  while true do
    Mutex.lock lock;
    while Queue.is_empty queue do Condition.wait nonempty lock done;
    let n, s, peer = Queue.pop queue in
    Mutex.unlock lock;
    serve n s peer
  done

let listen () =
  match Net.connect () with
  | exception Mynos.Error _ -> Error "no network service"
  | n ->
    match Net.call n (Net.Listen port) with
    | l -> Ok (n, l)
    | exception Ipc.Remote_error (_, m) -> Error (Printf.sprintf "port %d: %s" port m)

(* the served directory, made if there is none (the first start); with
   no disk, the server still runs, and answers 404 *)
let make_root () =
  try mkdirs root with Sys_error m -> log "%s: %s" root m

(* accept, and queue for the workers. Errors in a row mean that the
   listening socket is gone (netd ended, and init started it again: its
   sockets are new): listen again, on the new netd, instead of asking the
   dead socket for ever (mynos-f2d) *)
let rec accept n l errors =
  match Net.call n (Net.Accept l) with
  | s, peer, _ ->
    Mutex.lock lock;
    Queue.push (n, s, peer) queue;
    Condition.signal nonempty;
    Mutex.unlock lock;
    accept n l 0
  | exception e when errors < 3 ->
    log "accept: %s" (match e with Ipc.Remote_error (_, m) -> m | e -> Printexc.to_string e);
    accept n l (errors + 1)
  | exception _ ->
    log "the listening socket is gone: listening again";
    relisten ()
and relisten () =
  Mynos.sleep 1.0;
  match listen () with
  | Ok (n, l) -> make_root (); log "serving %s on port %d again" root port; accept n l 0
  | Error _ -> relisten ()

(* at start: a port still held by the httpd before (service restart: netd
   lets a dead listener's port go a moment later) is waited for, 5 s *)
let in_use m =
  let n = String.length m in
  let rec at i = i + 6 <= n && (String.sub m i 6 = "in use" || at (i + 1)) in
  at 0

let rec first_listen tries =
  match listen () with
  | Error m when tries > 0 && in_use m ->
    Mynos.sleep 0.25; first_listen (tries - 1)
  | r -> r

let () =
  match first_listen 20 with
  | Error m -> log "%s" m
  | Ok (n, l) ->
    make_root ();
    log "serving %s on port %d, %d connections at a time%s" root port workers
      (if open_writes then ", writes from anyone (-w)" else "");
    for _ = 1 to workers do ignore (Domain.spawn worker) done;
    accept n l 0
