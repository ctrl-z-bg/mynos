(* The event recorder and its player: see tracer.mli. The event layout is
   the kernel's (mynos-core/kernel/trace.h). *)

external control : int -> int = "caml_mynos_trace_control"
external read_raw : int -> string = "caml_mynos_trace_read"
external info_raw : unit -> string = "caml_mynos_trace_info"

type kind = Process | Spawn | Exit | Connect | Send | Recv | Free | Irq | Mark | Other of int

type event = {
  seq : int; time : float; kind : kind; pid : int; tid : int; peer : int;
  channel : int; size : int; arg : int; data : string;
}

type recording = {
  events : event array;
  dropped : int;
  names : (int, (int * string) list) Hashtbl.t;
}

let event_size = 96

(* ---- recording ---- *)

exception Busy

let start () =
  match control 0 with
  | _ -> ()
  | exception Mynos.Error (_, code) when Mynos.error_name code = "busy" -> raise Busy
let start_for user =
  match control (16 * user) with
  | _ -> ()
  | exception Mynos.Error (_, code) when Mynos.error_name code = "busy" -> raise Busy
let stop () = ignore (control 1)
let free () = try ignore (control 4) with Mynos.Error _ -> ()
external mark_raw : string -> int = "caml_mynos_trace_mark"
let mark s = try ignore (mark_raw s) with _ -> ()

let read () =
  let b = Buffer.create 4096 in
  let rec go () =
    let s = read_raw 512 in
    Buffer.add_string b s;
    if String.length s = 512 * event_size then go () in
  go ();
  Buffer.contents b

type info = { recording : bool; pending : int; dropped_now : int; khz : float }

let u32 s i =
  let x = Int32.to_float (String.get_int32_le s i) in
  if x < 0. then x +. 4294967296. else x

let i32 s i = Int32.to_int (String.get_int32_le s i)

let info () =
  let w = info_raw () in
  let word n = u32 w (4 * n) in
  let tsc0 = word 3 +. word 4 *. 4294967296. and tsc1 = word 6 +. word 7 *. 4294967296. in
  let ticks = word 8 -. word 5 in
  (* the counter's rate as the kernel measured it at boot; if it does not
     know, by the recording's ticks, 10 ms each: off by up to one, 10% of a
     recording of 100 ms (mynos-odrx) *)
  let measured = if String.length w >= 40 then word 9 else 0. in
  let khz = if measured > 0. then measured
    else if ticks > 0. then (tsc1 -. tsc0) /. (ticks *. 10.) else 1e6 in
  { recording = word 0 <> 0.; pending = int_of_float (word 1);
    dropped_now = int_of_float (word 2); khz }

let magic = "MYNOSTR1"

let save file ~raw i =
  Save.with_open_bin file (fun oc ->
      output_string oc magic;
      let b = Bytes.create 12 in
      Bytes.set_int64_le b 0 (Int64.bits_of_float i.khz);
      Bytes.set_int32_le b 8 (Int32.of_int i.dropped_now);
      output_bytes oc b;
      output_string oc raw)

let of_raw ~raw i =
  let n = String.length raw / event_size in
  let tsc o = u32 raw (o + 4) +. u32 raw (o + 8) *. 4294967296. in
  let t0 = if n > 0 then tsc 0 else 0. in
  let names = Hashtbl.create 32 in
  let events = Array.init n (fun k ->
      let o = k * event_size in
      let u16 i = String.get_uint16_le raw (o + i) in
      let nd = min (u16 36) 56 in
      let kind = match u16 12 with
        | 1 -> Process | 2 -> Spawn | 3 -> Exit | 4 -> Connect | 5 -> Send
        | 6 -> Recv | 7 -> Free | 8 -> Irq | 9 -> Mark | k -> Other k in
      let e = { seq = int_of_float (u32 raw o); time = (tsc o -. t0) /. i.khz;
                kind; pid = u16 14; tid = i32 raw (o + 16); peer = i32 raw (o + 20);
                channel = i32 raw (o + 24); size = int_of_float (u32 raw (o + 28));
                arg = i32 raw (o + 32); data = String.sub raw (o + 40) nd } in
      let named p =
        let old = Option.value (Hashtbl.find_opt names p) ~default:[] in
        Hashtbl.replace names p ((e.seq, e.data) :: old) in
      (match kind with Process -> named e.pid | Spawn -> named e.peer | _ -> ());
      e) in
  { events; dropped = i.dropped_now; names }

let load file =
  let s = In_channel.with_open_bin file In_channel.input_all in
  if String.length s < 20 || String.sub s 0 8 <> magic then
    failwith (file ^ ": not a MyNOS recording");
  let khz = Int64.float_of_bits (String.get_int64_le s 8) in
  let dropped = i32 s 16 in
  of_raw ~raw:(String.sub s 20 (String.length s - 20))
    { recording = false; pending = 0; dropped_now = dropped; khz }

let stop_and_get () =
  stop ();
  let raw = read () in
  let i = info () in
  free ();
  of_raw ~raw i

let stop_and_save file =
  stop ();
  let raw = read () in
  let i = info () in
  free ();
  save file ~raw i;
  of_raw ~raw i

(* ---- names ---- *)

let program r ?(seq = max_int) pid =
  match Hashtbl.find_opt r.names pid with
  | None -> if pid = 0 then "kernel" else "?"
  | Some l ->
    (match List.find_opt (fun (s, _) -> s <= seq) l with
     | Some (_, n) -> n
     | None -> snd (List.nth l (List.length l - 1)))

let name r ?seq pid =
  if pid < 0 then "-" else Printf.sprintf "%s(%d)" (program r ?seq pid) pid

(* ---- messages ---- *)

(* a lenient reader: the data may be cut short *)
type cur = { s : string; mutable p : int }

let varint c =
  let rec go z shift =
    if c.p >= String.length c.s || shift > 56 then None
    else
      let b = Char.code c.s.[c.p] in
      c.p <- c.p + 1;
      let z = z lor ((b land 0x7F) lsl shift) in
      if b land 0x80 = 0 then Some z else go z (shift + 7) in
  go 0 0

let get_int c = Option.map (fun z -> (z lsr 1) lxor (- (z land 1))) (varint c)

let get_bool c =
  if c.p >= String.length c.s then None
  else (c.p <- c.p + 1; Some (if c.s.[c.p - 1] = '\000' then "false" else "true"))

let printable s =
  String.for_all (fun ch -> ch >= ' ' && ch < '\127' || ch = '\n' || ch = '\t') s

let show_bytes s total =
  let shown = String.map (fun ch -> if ch = '\n' || ch = '\t' then ' ' else ch) s in
  if total = 0 then "\"\""
  else if printable s && String.length s = total && total <= 32 then
    Printf.sprintf "%S" shown
  else if printable s && String.length s > 0 then
    Printf.sprintf "%S… (%d bytes)" (String.sub shown 0 (min 20 (String.length shown))) total
  else Printf.sprintf "(%d bytes)" total

let get_string c =
  match get_int c with
  | None -> None
  | Some n when n < 0 -> None
  | Some n ->
    let avail = max 0 (min n (String.length c.s - c.p)) in
    let s = String.sub c.s c.p avail in
    c.p <- c.p + avail;
    Some (show_bytes s n)

type arg = I | S | B

(* the typed protocols the player knows: request names and arguments, and
   the replies' types (mynos-lib/ocaml/block.ml, net.ml, llm.ml) *)
let protocols = [
  "block/1", [| "Info", [], [ I ]; "Read", [ I; I ], [ S ]; "Write", [ I; S ], [];
                "Flush", [], []; "Model", [], [ S ] |];
  "net/1", [| "Config", [], [ S; S; S; S; S ]; "Ping", [ S; I ], [ I ];
              "Resolve", [ S ], [ S ]; "Connect", [ S; I ], [ I ]; "Listen", [ I ], [ I ];
              "Accept", [ I ], [ I; S; I ]; "Send", [ I; S ], [ I ];
              "Recv", [ I; I ], [ S ]; "Close", [ I ], []; "Set_timeout", [ I; I ], [];
              "Connect_tls", [ S; I ], [ I ]; "Udp_bind", [ I ], [ I ];
              "Send_to", [ I; S; I; S ], [ I ]; "Recv_from", [ I; I ], [ S; I; S ];
              "Poll", [], []; "Interface", [], [ S; I ]; "Shutdown", [ I ], [];
              "Connect_h2", [ S; I ], [ I ]; "Alpn", [ I ], [ S ];
              (* (its argument: the keys, not shown) *)
              "Wg_up", [], []; "Wg_show", [], []; "Wg_down", [], [];
              "Take", [ I ], []; "Has", [ I; I ], [ B ] |];
  (* Chat, Billed_chat: the profile; Chat_for, Billed_chat_for: the machine *)
  "llm/1", [| "Profiles", [], []; "Chat", [ S ], []; "Models", [], []; "Usage", [], [];
              "Chat_for", [ S ], []; "Billed_chat", [ S ], []; "Billed_chat_for", [ S ], [] |];
  "fs/1", [| "Open", [ S; I ], [ I ]; "Close", [ I ], []; "Read", [ I; I ], [ S ];
             "Write", [ I; S ], [ I ]; "Seek", [ I; I; I ], [ I ]; "List", [ S ], [];
             "Remove", [ S ], []; "Mkdir", [ S ], []; "Rmdir", [ S ], [];
             "Rename", [ S; S ], []; "Space", [], [ I; I ];
             "Truncate", [ I; I ], []; "Ready", [ I ], [ I ]; "Share", [ I; B ], [ I ];
             "Take", [ I; I ], []; "Lock", [ I; I ], [ I; I ];
             "Identity", [ I ], [ I; I ]; "Lend", [ I ], [ I ];
             "Lent", [ I; B ], [ I; B ] |];
  "registry/1", [| "Register", [ S ], [ I ]; "Lookup", [ S ], [ I ]; "List", [], [];
                   "Keep", [ S ], [] |];
  (* by case number, as console.ml: 3 Write, 4 Foreground, 5 Size, 6 Ready *)
  "console/1", [| "Read", [ I ], [ S ]; "Mode", [ I; I; I ], []; "Keymap", [ I ], [ I ];
                  "Write", [ S ], []; "Foreground", [ I ], [];
                  "Size", [], [ I; I ]; "Ready", [], [] |];
]

let get_args c args =
  let one = function
    | I -> Option.map string_of_int (get_int c)
    | B -> get_bool c
    | S -> get_string c in
  let parts = List.map (fun a -> Option.value (one a) ~default:"…") args in
  match parts with
  | [] -> ""
  | [ x ] -> " " ^ x
  | xs -> " (" ^ String.concat ", " xs ^ ")"

let protocol_id d =
  if String.length d < 2 then None
  else
    let n = Char.code d.[0] in
    if n land 1 <> 0 || n / 2 < 3 || n / 2 > 24 || String.length d < 1 + n / 2 then None
    else
      let id = String.sub d 1 (n / 2) in
      if String.contains id '/'
      && String.for_all (fun ch -> ch = '/' || ch = '_' || ch = '-'
                                   || (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9')) id
      then Some id else None

(* a typed request: its text, and what decodes its reply *)
let typed_request d =
  match protocol_id d with
  | None -> None
  | Some id ->
    let c = { s = d; p = 1 + String.length id } in
    let case = get_int c in
    let known = List.assoc_opt id protocols in
    let text, reply_args = match case, known with
      | Some k, Some cases when k >= 0 && k < Array.length cases ->
        let nm, args, reply = cases.(k) in
        (id ^ " " ^ nm ^ get_args c args, Some reply)
      | Some k, _ -> (Printf.sprintf "%s #%d" id k, None)
      | None, _ -> (id, None) in
    Some (text, reply_args)

let typed_reply d reply_args =
  let c = { s = d; p = 0 } in
  match get_int c with
  | Some 0 ->
    (match reply_args with
     | Some [] -> "Ok"
     | Some args -> "Ok" ^ get_args c args
     | None -> "Ok")
  | Some 1 -> "Error " ^ Option.value (get_string c) ~default:"…"
  | _ -> show_bytes d (String.length d)

(* the C protocols before typed IPC (fs/1, registry/1, console/1), in
   older recordings *)
let cstring s off =
  if off >= String.length s then ""
  else match String.index_from_opt s off '\000' with
    | Some e -> String.sub s off (e - off)
    | None -> String.sub s off (String.length s - off) ^ "…"

let fs_service = function "memrofsd" | "tmpfs" | "fatfs" | "ext2fs" -> true | _ -> false

let fs_request d =
  let w i = if String.length d >= i + 4 then i32 d i else 0 in
  let name = Printf.sprintf "%S" (cstring d 20) in
  match w 0 with
  | 0 -> "fs OPEN " ^ name
  | 1 -> Printf.sprintf "fs CLOSE %d" (w 8)
  | 2 -> Printf.sprintf "fs READ %d %d" (w 8) (w 12)
  | 3 -> Printf.sprintf "fs LSEEK %d %d" (w 8) (w 12)
  | 4 -> Printf.sprintf "fs LIST %s %d" name (w 12)
  | 5 -> Printf.sprintf "fs WRITE %d %d" (w 8) (w 12)
  | 6 -> "fs UNLINK " ^ name
  | 7 -> "fs MKDIR " ^ name
  | 8 -> "fs RMDIR " ^ name
  | 9 -> "fs RENAME " ^ name
  | t -> Printf.sprintf "fs #%d" t

let fs_status = [| "OK"; "NOT_FOUND"; "TOO_MANY"; "DENIED"; "NOT_OPEN"; "INVALID";
                   "READONLY"; "NO_SPACE"; "IS_DIR"; "NOT_EMPTY"; "EXISTS"; "NOT_DIR" |]

let fs_reply d =
  let st = i32 d 0 and v = i32 d 4 in
  if st = 0 then Printf.sprintf "OK %d" v
  else if st > 0 && st < Array.length fs_status then fs_status.(st)
  else Printf.sprintf "status %d" st

let registry_request d =
  match if String.length d >= 4 then i32 d 0 else 0 with
  | 1 -> Printf.sprintf "registry REGISTER %S" (cstring d 4)
  | 2 -> Printf.sprintf "registry LOOKUP %S" (cstring d 4)
  | 3 -> Printf.sprintf "registry DELETE %S" (cstring d 4)
  | n -> Printf.sprintf "registry #%d" n

let console_request d =
  match i32 d 0 with
  | 1 -> Printf.sprintf "console READ %d" (i32 d 4)
  | 2 -> Printf.sprintf "console MODE %d" (i32 d 12)
  | n -> Printf.sprintf "console #%d" n

(* every Send's description, in one pass: replies need their request *)
let memo : (event array * (int, string) Hashtbl.t) option ref = ref None

let descriptions r =
  match !memo with
  | Some (evs, t) when evs == r.events -> t
  | _ ->
    let t = Hashtbl.create 256 in
    let pending = Hashtbl.create 32 in       (* channel -> reply decoder *)
    Array.iter (fun e ->
        if e.kind = Send then begin
          let d = e.data in
          let receiver = program r ~seq:e.seq e.peer
          and sender = program r ~seq:e.seq e.pid in
          let text =
            match typed_request d with
            | Some (text, reply) -> Hashtbl.replace pending e.channel (e.peer, reply); text
            | None ->
              match Hashtbl.find_opt pending e.channel with
              | Some (server, reply) when server = e.pid ->
                Hashtbl.remove pending e.channel;
                typed_reply d reply
              | _ ->
                if e.size = 84 && fs_service receiver then fs_request d
                else if e.size = 8 && fs_service sender then fs_reply d
                else if e.size = 40 && receiver = "registry" then registry_request d
                else if e.size = 4 && sender = "registry" && String.length d = 4 then
                  Printf.sprintf "port %d" (i32 d 0)
                else if e.size = 24 && receiver = "consoled" then console_request d
                else if e.size = 0 then "(sync)"
                else show_bytes d e.size in
          Hashtbl.replace t e.seq text
        end) r.events;
    memo := Some (r.events, t);
    t

let describe r e =
  match e.kind with
  | Send -> Option.value (Hashtbl.find_opt (descriptions r) e.seq) ~default:""
  | Process | Spawn -> e.data
  | Exit -> Printf.sprintf "status %d" e.arg
  | Connect -> Printf.sprintf "port %d" e.arg
  | Recv -> Printf.sprintf "%d bytes" e.size
  | Irq -> Printf.sprintf "IRQ %d" e.arg
  | Mark -> e.data
  (* page numbers: an address would not fit in 31 bits *)
  | Other 10 -> Printf.sprintf "page fault at 0x%x000, for the pager" e.arg
  | Other 11 -> Printf.sprintf "page 0x%x000 given" e.arg
  | Free | Other _ -> ""

let print_events oc r =
  let duration = if Array.length r.events = 0 then 0.
    else r.events.(Array.length r.events - 1).time in
  Printf.fprintf oc "%d events in %.3f ms%s\n" (Array.length r.events) duration
    (if r.dropped > 0 then Printf.sprintf " (%d lost: the buffer was full)" r.dropped else "");
  Printf.fprintf oc "%9s  %-16s %-3s %-16s %s\n" "ms" "who" "" "with" "what";
  (* the two ends of each channel: the kernel cannot name the sender of a
     message received after the sender freed its end *)
  let ends = Hashtbl.create 32 in
  Array.iter (fun e ->
      (match e.kind with
       | Connect | Send -> Hashtbl.replace ends e.channel (e.pid, e.peer)
       | _ -> ());
      let peer =
        if e.peer >= 0 || e.kind <> Recv then e.peer
        else match Hashtbl.find_opt ends e.channel with
          | Some (a, b) -> if a = e.pid then b else a
          | None -> -1 in
      let who = name r ~seq:e.seq e.pid and other = name r ~seq:e.seq peer in
      let line arrow other what =
        Printf.fprintf oc "%9.3f  %-16s %-3s %-16s %s\n" e.time who arrow other what in
      match e.kind with
      | Process -> line "" "" ("running: " ^ e.data)
      | Spawn -> line "+" other ("spawn " ^ e.data)
      | Exit -> line "x" "" (Printf.sprintf "exit, status %d" e.arg)
      | Connect -> line "=>" other (Printf.sprintf "connect, channel %d" e.channel)
      | Send -> line "->" other (describe r e)
      | Recv -> line "<-" other (Printf.sprintf "received %d bytes" e.size)
      | Free -> line "" "" (Printf.sprintf "free channel %d" e.channel)
      | Irq -> line "!" other (Printf.sprintf "IRQ %d (interrupted %s)" e.arg other)
      | Mark -> line "#" "" e.data
      | Other 10 -> line "!" other (describe r e)
      | Other 11 -> line "->" other (describe r e)
      | Other k -> line "?" "" (Printf.sprintf "event %d" k))
    r.events

(* ---- calls ---- *)

type call = {
  client : int; server : int; start : float; finish : float;
  request : string; reply : string; depth : int; client_tid : int;
  server_tid : int; server_start : float; server_finish : float;
  request_bytes : string; reply_bytes : string; request_size : int; reply_size : int;
}

type building = {
  b_client : int; b_server : int; b_start : float; b_request : string;
  b_tid : int; mutable b_finish : float; mutable b_reply : string;
  mutable b_server_tid : int; mutable b_server_start : float;
  b_request_bytes : string; b_request_size : int;
  mutable b_reply_bytes : string; mutable b_reply_size : int;
  mutable b_server_finish : float;
}

let calls r =
  let channels = Hashtbl.create 32 in        (* channel -> client, server *)
  let current = Hashtbl.create 32 in        (* channel -> the call *)
  let all = ref [] in
  Array.iter (fun e ->
      let ends () =
        match Hashtbl.find_opt channels e.channel with
        | Some ends -> ends
        | None ->
          (* a connection made before the recording: the first sender is
             the client *)
          let ends = (e.pid, e.peer) in
          Hashtbl.replace channels e.channel ends; ends in
      match e.kind with
      | Connect ->
        Hashtbl.replace channels e.channel (e.pid, e.peer);
        Hashtbl.remove current e.channel
      | Send ->
        let client, server = ends () in
        let cur = Hashtbl.find_opt current e.channel in
        if e.pid = client then begin
          match cur with
          | Some b when Float.is_nan b.b_finish -> ()   (* more of the request *)
          | _ ->
            let b = { b_client = client; b_server = server; b_start = e.time;
                      b_request = describe r e; b_tid = e.tid; b_finish = nan;
                      b_reply = ""; b_server_tid = 0; b_server_start = nan;
                      b_server_finish = nan; b_request_bytes = e.data;
                      b_request_size = e.size; b_reply_bytes = ""; b_reply_size = 0 } in
            Hashtbl.replace current e.channel b;
            all := b :: !all
        end else (match cur with
            | Some b ->
              b.b_server_finish <- e.time;
              if b.b_reply = "" then begin
                b.b_reply <- describe r e;
                b.b_reply_bytes <- e.data;
                b.b_reply_size <- e.size
              end
            | None -> ())
      | Recv ->
        let client, server = ends () in
        (match Hashtbl.find_opt current e.channel with
         | Some b when e.pid = server && Float.is_nan b.b_server_start ->
           b.b_server_start <- e.time;
           b.b_server_tid <- e.tid
         | Some b when e.pid = client && b.b_reply <> "" -> b.b_finish <- e.time
         | _ -> ())
      | Free ->
        (match Hashtbl.find_opt channels e.channel with
         | Some (client, _) when client = e.pid -> Hashtbl.remove current e.channel
         | _ -> ())
      | _ -> ()) r.events;
  let built = List.rev !all in
  (* nesting: a call is inside the call its client was serving *)
  let serving = ref [] in                  (* calls already placed *)
  List.map (fun b ->
      let parent =
        List.find_opt (fun (p : call) ->
            p.server = b.b_client
            && not (Float.is_nan p.server_start) && p.server_start <= b.b_start
            && (Float.is_nan p.server_finish || b.b_start <= p.server_finish))
          !serving in
      let c = { client = b.b_client; server = b.b_server; start = b.b_start;
                finish = b.b_finish; request = b.b_request; reply = b.b_reply;
                depth = (match parent with Some p -> p.depth + 1 | None -> 0);
                client_tid = b.b_tid; server_tid = b.b_server_tid;
                server_start = b.b_server_start; server_finish = b.b_server_finish;
                request_bytes = b.b_request_bytes; reply_bytes = b.b_reply_bytes;
                request_size = b.b_request_size; reply_size = b.b_reply_size } in
      serving := c :: !serving;
      c) built

let print_calls oc r =
  let cs = calls r in
  Printf.fprintf oc "%d calls%s\n" (List.length cs)
    (if r.dropped > 0 then Printf.sprintf " (%d events lost)" r.dropped else "");
  Printf.fprintf oc "%9s %9s  %s\n" "ms" "took" "call";
  (* the marks, between the calls *)
  let marks = ref (List.filter (fun e -> e.kind = Mark) (Array.to_list r.events)) in
  let marks_until t =
    let rec go () = match !marks with
      | m :: rest when m.time <= t ->
        Printf.fprintf oc "%9.3f %9s  # %s: %s\n" m.time "" (name r ~seq:m.seq m.pid) m.data;
        marks := rest; go ()
      | _ -> () in go () in
  List.iter (fun c ->
      marks_until c.start;
      let took = if Float.is_nan c.finish then "?" else Printf.sprintf "%.3f" (c.finish -. c.start) in
      Printf.fprintf oc "%9.3f %9s  %s%s -> %s  %s%s\n" c.start took
        (String.make (2 * c.depth) ' ') (name r c.client) (name r c.server) c.request
        (if c.reply = "" then "" else "  =>  " ^ c.reply))
    cs;
  marks_until infinity

(* ---- Chrome trace event format ---- *)

let json_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter (fun ch ->
      match ch with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | c when c < ' ' || c >= '\127' -> Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c) s;
  Buffer.add_char b '"';
  Buffer.contents b

(* a mark of the IPC bridge (ipcd): "bridge >pc q12.3", a message sent to
   another machine; "<", one received (Tracing) *)
let is_bridge_mark d = String.length d > 8 && String.sub d 0 8 = "bridge >"
                       || String.length d > 8 && String.sub d 0 8 = "bridge <"

let json_events ?machine ?(pid_base = 0) r add =
  let us t = t *. 1000. in
  let last = if Array.length r.events = 0 then 0.
    else r.events.(Array.length r.events - 1).time in
  let pid p = pid_base + p in
  (* the processes: their names (and, among machines, in their order) *)
  let pids = Hashtbl.create 32 in
  Array.iter (fun e -> Hashtbl.replace pids e.pid ();
               if e.peer >= 0 then Hashtbl.replace pids e.peer ()) r.events;
  Hashtbl.iter (fun p () ->
      let n = match machine with Some m -> m ^ ": " ^ name r p | None -> name r p in
      add (Printf.sprintf "{\"ph\": \"M\", \"name\": \"process_name\", \"pid\": %d, \"tid\": 0, \"args\": {\"name\": %s}}"
             (pid p) (json_string n));
      if machine <> None then
        add (Printf.sprintf "{\"ph\": \"M\", \"name\": \"process_sort_index\", \"pid\": %d, \"tid\": 0, \"args\": {\"sort_index\": %d}}"
               (pid p) (pid p))) pids;
  (* spawns and exits; marks: a program's across the whole picture, one
     recording's; its process's, among machines; the bridge's, a moment
     on its thread that an arrow can start or end at *)
  let instant scope name p tid t =
    add (Printf.sprintf "{\"ph\": \"i\", \"s\": \"%s\", \"name\": %s, \"pid\": %d, \"tid\": %d, \"ts\": %.3f}"
           scope (json_string name) (pid p) tid (us t)) in
  Array.iter (fun e ->
      match e.kind with
      | Spawn -> instant "p" ("spawn " ^ name r ~seq:e.seq e.peer) e.pid e.tid e.time
      | Exit -> instant "p" (Printf.sprintf "exit %d" e.arg) e.pid e.tid e.time
      | Irq -> instant "p" (Printf.sprintf "IRQ %d" e.arg) e.pid 0 e.time
      | Mark when is_bridge_mark e.data ->
        add (Printf.sprintf "{\"ph\": \"X\", \"cat\": \"bridge\", \"name\": %s, \"pid\": %d, \"tid\": %d, \"ts\": %.3f, \"dur\": 1}"
               (json_string e.data) (pid e.pid) e.tid (us e.time))
      | Mark -> instant (if machine = None then "g" else "p") e.data e.pid e.tid e.time
      | _ -> ()) r.events;
  (* calls: a box on the client while it waits, one on the server while it
     serves, an arrow from one to the other *)
  List.iteri (fun k c ->
      let finish = if Float.is_nan c.finish then last else c.finish in
      let args = Printf.sprintf "{\"server\": %s, \"reply\": %s}"
          (json_string (name r c.server)) (json_string c.reply) in
      add (Printf.sprintf "{\"ph\": \"X\", \"cat\": \"call\", \"name\": %s, \"pid\": %d, \"tid\": %d, \"ts\": %.3f, \"dur\": %.3f, \"args\": %s}"
             (json_string c.request) (pid c.client) c.client_tid (us c.start)
             (us (finish -. c.start)) args);
      if not (Float.is_nan c.server_start) then begin
        let sfinish = if Float.is_nan c.server_finish then last else c.server_finish in
        let id = pid_base * 100000 + k in
        add (Printf.sprintf "{\"ph\": \"X\", \"cat\": \"serve\", \"name\": %s, \"pid\": %d, \"tid\": %d, \"ts\": %.3f, \"dur\": %.3f, \"args\": %s}"
               (json_string c.request) (pid c.server) c.server_tid (us c.server_start)
               (us (max 0. (sfinish -. c.server_start))) args);
        add (Printf.sprintf "{\"ph\": \"s\", \"cat\": \"ipc\", \"name\": \"request\", \"id\": %d, \"pid\": %d, \"tid\": %d, \"ts\": %.3f}"
               id (pid c.client) c.client_tid (us c.start));
        add (Printf.sprintf "{\"ph\": \"f\", \"bp\": \"e\", \"cat\": \"ipc\", \"name\": \"request\", \"id\": %d, \"pid\": %d, \"tid\": %d, \"ts\": %.3f}"
               id (pid c.server) c.server_tid (us c.server_start))
      end) (calls r)

let json_document emit =
  let b = Buffer.create 65536 in
  let first = ref true in
  Buffer.add_string b "{\"displayTimeUnit\": \"ms\", \"traceEvents\": [\n";
  emit (fun s ->
      if not !first then Buffer.add_string b ",\n";
      first := false;
      Buffer.add_string b s);
  Buffer.add_string b "\n]}\n";
  Buffer.contents b

let to_json r = json_document (json_events r)
