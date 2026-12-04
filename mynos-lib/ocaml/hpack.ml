(* HPACK, HTTP/2's header compression (RFC 7541): a decoder (its dynamic
   table, Huffman-coded strings) and an encoder that uses neither (each
   field a literal not indexed, its name the static table's where it has
   it: what section 6.2.2 allows, the decoder's table untouched) *)

exception Error of string
let error fmt = Printf.ksprintf (fun s -> raise (Error s)) fmt

let static_table = [|
  (":authority", "");
  (":method", "GET");
  (":method", "POST");
  (":path", "/");
  (":path", "/index.html");
  (":scheme", "http");
  (":scheme", "https");
  (":status", "200");
  (":status", "204");
  (":status", "206");
  (":status", "304");
  (":status", "400");
  (":status", "404");
  (":status", "500");
  ("accept-charset", "");
  ("accept-encoding", "gzip, deflate");
  ("accept-language", "");
  ("accept-ranges", "");
  ("accept", "");
  ("access-control-allow-origin", "");
  ("age", "");
  ("allow", "");
  ("authorization", "");
  ("cache-control", "");
  ("content-disposition", "");
  ("content-encoding", "");
  ("content-language", "");
  ("content-length", "");
  ("content-location", "");
  ("content-range", "");
  ("content-type", "");
  ("cookie", "");
  ("date", "");
  ("etag", "");
  ("expect", "");
  ("expires", "");
  ("from", "");
  ("host", "");
  ("if-match", "");
  ("if-modified-since", "");
  ("if-none-match", "");
  ("if-range", "");
  ("if-unmodified-since", "");
  ("last-modified", "");
  ("link", "");
  ("location", "");
  ("max-forwards", "");
  ("proxy-authenticate", "");
  ("proxy-authorization", "");
  ("range", "");
  ("referer", "");
  ("refresh", "");
  ("retry-after", "");
  ("server", "");
  ("set-cookie", "");
  ("strict-transport-security", "");
  ("transfer-encoding", "");
  ("user-agent", "");
  ("vary", "");
  ("via", "");
  ("www-authenticate", "");
|]
let huffman_codes = [|
  0x1ff8; 0x7fffd8; 0xfffffe2; 0xfffffe3; 0xfffffe4; 0xfffffe5; 0xfffffe6; 0xfffffe7; 0xfffffe8; 0xffffea; 0x3ffffffc; 0xfffffe9; 0xfffffea; 0x3ffffffd; 0xfffffeb; 0xfffffec; 0xfffffed; 0xfffffee; 0xfffffef; 0xffffff0; 0xffffff1; 0xffffff2; 0x3ffffffe; 0xffffff3; 0xffffff4; 0xffffff5; 0xffffff6; 0xffffff7; 0xffffff8; 0xffffff9; 0xffffffa; 0xffffffb; 0x14; 0x3f8; 0x3f9; 0xffa; 0x1ff9; 0x15; 0xf8; 0x7fa; 0x3fa; 0x3fb; 0xf9; 0x7fb; 0xfa; 0x16; 0x17; 0x18; 0x0; 0x1; 0x2; 0x19; 0x1a; 0x1b; 0x1c; 0x1d; 0x1e; 0x1f; 0x5c; 0xfb; 0x7ffc; 0x20; 0xffb; 0x3fc; 0x1ffa; 0x21; 0x5d; 0x5e; 0x5f; 0x60; 0x61; 0x62; 0x63; 0x64; 0x65; 0x66; 0x67; 0x68; 0x69; 0x6a; 0x6b; 0x6c; 0x6d; 0x6e; 0x6f; 0x70; 0x71; 0x72; 0xfc; 0x73; 0xfd; 0x1ffb; 0x7fff0; 0x1ffc; 0x3ffc; 0x22; 0x7ffd; 0x3; 0x23; 0x4; 0x24; 0x5; 0x25; 0x26; 0x27; 0x6; 0x74; 0x75; 0x28; 0x29; 0x2a; 0x7; 0x2b; 0x76; 0x2c; 0x8; 0x9; 0x2d; 0x77; 0x78; 0x79; 0x7a; 0x7b; 0x7ffe; 0x7fc; 0x3ffd; 0x1ffd; 0xffffffc; 0xfffe6; 0x3fffd2; 0xfffe7; 0xfffe8; 0x3fffd3; 0x3fffd4; 0x3fffd5; 0x7fffd9; 0x3fffd6; 0x7fffda; 0x7fffdb; 0x7fffdc; 0x7fffdd; 0x7fffde; 0xffffeb; 0x7fffdf; 0xffffec; 0xffffed; 0x3fffd7; 0x7fffe0; 0xffffee; 0x7fffe1; 0x7fffe2; 0x7fffe3; 0x7fffe4; 0x1fffdc; 0x3fffd8; 0x7fffe5; 0x3fffd9; 0x7fffe6; 0x7fffe7; 0xffffef; 0x3fffda; 0x1fffdd; 0xfffe9; 0x3fffdb; 0x3fffdc; 0x7fffe8; 0x7fffe9; 0x1fffde; 0x7fffea; 0x3fffdd; 0x3fffde; 0xfffff0; 0x1fffdf; 0x3fffdf; 0x7fffeb; 0x7fffec; 0x1fffe0; 0x1fffe1; 0x3fffe0; 0x1fffe2; 0x7fffed; 0x3fffe1; 0x7fffee; 0x7fffef; 0xfffea; 0x3fffe2; 0x3fffe3; 0x3fffe4; 0x7ffff0; 0x3fffe5; 0x3fffe6; 0x7ffff1; 0x3ffffe0; 0x3ffffe1; 0xfffeb; 0x7fff1; 0x3fffe7; 0x7ffff2; 0x3fffe8; 0x1ffffec; 0x3ffffe2; 0x3ffffe3; 0x3ffffe4; 0x7ffffde; 0x7ffffdf; 0x3ffffe5; 0xfffff1; 0x1ffffed; 0x7fff2; 0x1fffe3; 0x3ffffe6; 0x7ffffe0; 0x7ffffe1; 0x3ffffe7; 0x7ffffe2; 0xfffff2; 0x1fffe4; 0x1fffe5; 0x3ffffe8; 0x3ffffe9; 0xffffffd; 0x7ffffe3; 0x7ffffe4; 0x7ffffe5; 0xfffec; 0xfffff3; 0xfffed; 0x1fffe6; 0x3fffe9; 0x1fffe7; 0x1fffe8; 0x7ffff3; 0x3fffea; 0x3fffeb; 0x1ffffee; 0x1ffffef; 0xfffff4; 0xfffff5; 0x3ffffea; 0x7ffff4; 0x3ffffeb; 0x7ffffe6; 0x3ffffec; 0x3ffffed; 0x7ffffe7; 0x7ffffe8; 0x7ffffe9; 0x7ffffea; 0x7ffffeb; 0xffffffe; 0x7ffffec; 0x7ffffed; 0x7ffffee; 0x7ffffef; 0x7fffff0; 0x3ffffee; 0x3fffffff
|]
let huffman_lengths = [|
  13; 23; 28; 28; 28; 28; 28; 28; 28; 24; 30; 28; 28; 30; 28; 28; 28; 28; 28; 28; 28; 28; 30; 28; 28; 28; 28; 28; 28; 28; 28; 28; 6; 10; 10; 12; 13; 6; 8; 11; 10; 10; 8; 11; 8; 6; 6; 6; 5; 5; 5; 6; 6; 6; 6; 6; 6; 6; 7; 8; 15; 6; 12; 10; 13; 6; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 7; 8; 7; 8; 13; 19; 13; 14; 6; 15; 5; 6; 5; 6; 5; 6; 6; 6; 5; 7; 7; 6; 6; 6; 5; 6; 7; 6; 5; 5; 6; 7; 7; 7; 7; 7; 15; 11; 14; 13; 28; 20; 22; 20; 20; 22; 22; 22; 23; 22; 23; 23; 23; 23; 23; 24; 23; 24; 24; 22; 23; 24; 23; 23; 23; 23; 21; 22; 23; 22; 23; 23; 24; 22; 21; 20; 22; 22; 23; 23; 21; 23; 22; 22; 24; 21; 22; 23; 23; 21; 21; 22; 21; 23; 22; 23; 23; 20; 22; 22; 22; 23; 22; 22; 23; 26; 26; 20; 19; 22; 23; 22; 25; 26; 26; 26; 27; 27; 26; 24; 25; 19; 21; 26; 27; 27; 26; 27; 24; 21; 21; 26; 26; 28; 27; 27; 27; 20; 24; 20; 21; 22; 21; 21; 23; 22; 22; 25; 25; 24; 24; 26; 23; 26; 27; 26; 26; 27; 27; 27; 27; 27; 28; 27; 27; 27; 27; 27; 26; 30
|]

(* ---- Huffman (Appendix B): the codes as a binary tree ---- *)
type tree = { mutable sym : int; mutable zero : tree option; mutable one : tree option }
let leaf () = { sym = -1; zero = None; one = None }

let tree = lazy (
  let root = leaf () in
  Array.iteri (fun sym code ->
      let len = huffman_lengths.(sym) in
      let t = ref root in
      for i = len - 1 downto 0 do
        let bit = (code lsr i) land 1 in
        let next = match bit, !t.zero, !t.one with
          | 0, Some n, _ -> n
          | 0, None, _ -> let n = leaf () in !t.zero <- Some n; n
          | _, _, Some n -> n
          | _, _, None -> let n = leaf () in !t.one <- Some n; n in
        t := next
      done;
      !t.sym <- sym) huffman_codes;
  root)

(* a Huffman-coded string: its padding (at the end, under 8 bits) the
   EOS code's first bits, all ones (5.2); EOS itself an error *)
let huffman_decode s =
  let root = Lazy.force tree in
  let b = Buffer.create (String.length s * 8 / 5 + 1) in
  let t = ref root and bits = ref 0 and ones = ref true in
  String.iter (fun c ->
      let c = Char.code c in
      for i = 7 downto 0 do
        let bit = (c lsr i) land 1 in
        let next = if bit = 0 then !t.zero else !t.one in
        match next with
        | None -> error "HPACK: a bad Huffman code"
        | Some n ->
          incr bits; if bit = 0 then ones := false;
          if n.sym >= 0 then begin
            if n.sym = 256 then error "HPACK: EOS in a string";
            Buffer.add_char b (Char.chr n.sym);
            t := root; bits := 0; ones := true
          end else t := n
      done) s;
  if !bits >= 8 || not !ones then error "HPACK: bad Huffman padding";
  Buffer.contents b

(* ---- integers (5.1) and strings (5.2) ---- *)
let decode_int s pos prefix =
  if !pos >= String.length s then error "HPACK: a truncated integer";
  let mask = (1 lsl prefix) - 1 in
  let v = Char.code s.[!pos] land mask in
  incr pos;
  if v < mask then v
  else begin
    let v = ref v and m = ref 0 and go = ref true in
    while !go do
      if !pos >= String.length s then error "HPACK: a truncated integer";
      if !m > 28 then error "HPACK: an integer too large";
      let c = Char.code s.[!pos] in
      incr pos;
      v := !v + ((c land 127) lsl !m);
      m := !m + 7;
      if c land 128 = 0 then go := false
    done;
    !v
  end

let decode_string s pos =
  if !pos >= String.length s then error "HPACK: a truncated string";
  let huff = Char.code s.[!pos] land 0x80 <> 0 in
  let len = decode_int s pos 7 in
  if !pos + len > String.length s then error "HPACK: a truncated string";
  let raw = String.sub s !pos len in
  pos := !pos + len;
  if huff then huffman_decode raw else raw

let encode_int b ~first prefix v =
  let mask = (1 lsl prefix) - 1 in
  if v < mask then Buffer.add_char b (Char.chr (first lor v))
  else begin
    Buffer.add_char b (Char.chr (first lor mask));
    let v = ref (v - mask) in
    while !v >= 128 do Buffer.add_char b (Char.chr (!v land 127 lor 128)); v := !v lsr 7 done;
    Buffer.add_char b (Char.chr !v)
  end

let encode_string b s = encode_int b ~first:0 7 (String.length s); Buffer.add_string b s

(* ---- the decoder's dynamic table (2.3.2, 4): the newest first; an
   entry's size its name's and value's lengths and 32 ---- *)
type decoder = {
  mutable dyn : (string * string) list;
  mutable size : int;
  mutable max : int;         (* as the encoder last set it (6.3) *)
  limit : int;               (* SETTINGS_HEADER_TABLE_SIZE, as this side said it *)
}

let decoder ?(limit = 4096) () = { dyn = []; size = 0; max = limit; limit }

let entry_size (n, v) = String.length n + String.length v + 32

let evict d =
  while d.size > d.max do
    match List.rev d.dyn with
    | last :: rest -> d.dyn <- List.rev rest; d.size <- d.size - entry_size last
    | [] -> d.size <- 0
  done

let add d e =
  d.dyn <- e :: d.dyn; d.size <- d.size + entry_size e; evict d

let field d i =
  if i <= 0 then error "HPACK: index 0"
  else if i <= Array.length static_table then static_table.(i - 1)
  else match List.nth_opt d.dyn (i - Array.length static_table - 1) with
    | Some e -> e
    | None -> error "HPACK: index %d past the table" i

(* a header block: its fields in order (6) *)
let decode d s =
  let pos = ref 0 and out = ref [] in
  let n = String.length s in
  while !pos < n do
    let c = Char.code s.[!pos] in
    if c land 0x80 <> 0 then out := field d (decode_int s pos 7) :: !out
    else if c land 0xC0 = 0x40 then begin
      let i = decode_int s pos 6 in
      let name = if i = 0 then decode_string s pos else fst (field d i) in
      let value = decode_string s pos in
      add d (name, value); out := (name, value) :: !out
    end else if c land 0xE0 = 0x20 then begin
      let m = decode_int s pos 5 in
      if m > d.limit then error "HPACK: a table size %d past %d" m d.limit;
      d.max <- m; evict d
    end else begin
      (* without indexing (0000), never indexed (0001) *)
      let i = decode_int s pos 4 in
      let name = if i = 0 then decode_string s pos else fst (field d i) in
      let value = decode_string s pos in
      out := (name, value) :: !out
    end
  done;
  List.rev !out

(* a header block for these fields (names in lower case): literals
   without indexing, a name the static table has by its index *)
let static_name = lazy (
  let h = Hashtbl.create 64 in
  Array.iteri (fun i (n, _) -> if not (Hashtbl.mem h n) then Hashtbl.replace h n (i + 1)) static_table; h)

let encode fields =
  let b = Buffer.create 256 in
  List.iter (fun (n, v) ->
      match Hashtbl.find_opt (Lazy.force static_name) n with
      | Some i -> encode_int b ~first:0 4 i; encode_string b v
      | None -> Buffer.add_char b '\000'; encode_string b n; encode_string b v) fields;
  Buffer.contents b
