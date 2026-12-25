(* The little of PulseAudio's native protocol that xbridge speaks
   (mynos-1vvg.10): streams of 16-bit stereo samples to the server that
   PULSE_SERVER names, a local socket (PipeWire's too): ssh -R's, that
   leads to the far machine's. Version 13 of the protocol: a message is a
   header of 20 bytes, then either a command, its fields each with a letter
   before (its type), or a stream's samples.

   The server asks for as many bytes as it wants (REQUEST): it holds
   [ahead] ms of them, for the sound to follow the program, and the rest
   waits here, up to a second, as in soundd. *)

exception Error of string

let ahead = 150                                   (* ms at the server *)

let be32 n = let b = Bytes.create 4 in Bytes.set_int32_be b 0 (Int32.of_int n); Bytes.unsafe_to_string b
let get32 s i = Int32.to_int (String.get_int32_be s i)

(* {1 Fields} *)

let u32 n = "L" ^ be32 n
let bool b = if b then "1" else "0"
let str s = "t" ^ s ^ "\000"
let null = "N"
let props l = "P" ^ String.concat "" (List.map (fun (k, v) ->
    str k ^ u32 (String.length v + 1) ^ "x" ^ be32 (String.length v + 1) ^ v ^ "\000") l) ^ null
(* 0 to 100 of the loudness as soundd scales samples, in PulseAudio's
   units, whose cube that is *)
let volume v =
  let n = int_of_float (65536. *. Float.cbrt (float v /. 100.)) in
  "v\002" ^ be32 n ^ be32 n

(* a reply's fields, in their order: numbers only, the others passed over *)
type field = Num of int | Long of int64 | Other

let fields s =
  let rec go i =
    if i >= String.length s then []
    else match s.[i] with
      | 'L' -> Num (get32 s (i + 1)) :: go (i + 5)
      | 'U' | 'R' | 'r' -> Long (String.get_int64_be s (i + 1)) :: go (i + 9)
      | 'T' -> Other :: go (i + 9)
      | '0' -> Num 0 :: go (i + 1)
      | '1' -> Num 1 :: go (i + 1)
      | 'N' -> Other :: go (i + 1)
      | 't' -> Other :: go (String.index_from s i '\000' + 1)
      | 'a' -> Other :: go (i + 7)
      | 'm' -> Other :: go (i + 2 + Char.code s.[i + 1])
      | 'v' -> Other :: go (i + 2 + 4 * Char.code s.[i + 1])
      | _ -> [] in                                (* (nothing after it is read) *)
  try go 0 with Invalid_argument _ | Not_found -> []

(* {1 The connection} *)

type stream = {
  channel : int;
  input : int;                                    (* the server's number for its volume *)
  rate : int;
  waiting : string Queue.t;                       (* written, not sent *)
  mutable queued : int;                           (* their frames *)
  mutable sent : int;                             (* frames *)
  mutable credit : int;                           (* bytes the server asked for *)
  mutable over : bool;
  mutable at : float * int;                       (* the position asked last: when, frames played *)
  mutable paused : bool;
}

type t = {
  fd : Unix.file_descr;
  m : Mutex.t;                                    (* all that changes *)
  changed : Condition.t;
  w : Mutex.t;                                    (* a message is written whole *)
  answers : (int, (field list, string) result option) Hashtbl.t;
  streams : (int, stream) Hashtbl.t;
  mutable tag : int;
  mutable down : string option;
}

let locked t f = Mutex.lock t.m; Fun.protect ~finally:(fun () -> Mutex.unlock t.m) f

let message t channel body =
  Mutex.lock t.w;
  Fun.protect ~finally:(fun () -> Mutex.unlock t.w) (fun () ->
      try Ssh_x11.write_all t.fd (be32 (String.length body) ^ be32 channel ^ String.make 12 '\000' ^ body)
      with Unix.Unix_error (e, _, _) -> raise (Error (Unix.error_message e)))

(* a command, and its reply's fields *)
let command t n body =
  let tag = locked t (fun () ->
      Option.iter (fun why -> raise (Error why)) t.down;
      t.tag <- t.tag + 1; Hashtbl.replace t.answers t.tag None; t.tag) in
  message t (-1) (u32 n ^ u32 tag ^ body);
  let r = locked t (fun () ->
      let rec wait () = match Hashtbl.find_opt t.answers tag, t.down with
        | Some (Some r), _ -> r
        | _, Some why -> Error why
        | _ -> Condition.wait t.changed t.m; wait () in
      let r = wait () in Hashtbl.remove t.answers tag; r) in
  match r with Ok f -> f | Error why -> raise (Error why)

let read_n fd n =
  let b = Bytes.create n in
  let rec go o =
    if o < n then match Unix.read fd b o (n - o) with
      | 0 -> raise (Error "the sound server closed the connection")
      | k -> go (o + k)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> go o
      | exception Unix.Unix_error (e, _, _) -> raise (Error (Unix.error_message e)) in
  go 0; Bytes.unsafe_to_string b

let reader t =
  let handle = function
    | Num 2 :: Num tag :: rest when Hashtbl.mem t.answers tag -> Hashtbl.replace t.answers tag (Some (Ok rest))
    | Num 0 :: Num tag :: rest when Hashtbl.mem t.answers tag ->
      let why = match rest with
        | Num 1 :: _ -> "the sound server refuses: no access"
        | Num n :: _ -> Printf.sprintf "the sound server's error %d" n
        | _ -> "the sound server's error" in
      Hashtbl.replace t.answers tag (Some (Error why))
    | Num 61 :: _ :: Num channel :: Num bytes :: _ ->                     (* REQUEST *)
      Option.iter (fun s -> s.credit <- s.credit + bytes) (Hashtbl.find_opt t.streams channel)
    | Num 64 :: _ :: Num channel :: _ ->                                  (* killed *)
      Option.iter (fun s -> s.over <- true; Hashtbl.remove t.streams channel) (Hashtbl.find_opt t.streams channel)
    | _ -> () in
  let why = try
      while true do
        let h = read_n t.fd 20 in
        let n = get32 h 0 in
        if n < 0 || n > 1 lsl 20 then raise (Error "not a sound server");
        let body = read_n t.fd n in
        if get32 h 4 = -1 then locked t (fun () -> handle (fields body); Condition.broadcast t.changed)
      done; ""
    with Error why -> why in
  locked t (fun () ->
      t.down <- Some why;
      Hashtbl.iter (fun _ s -> s.over <- true) t.streams;
      Condition.broadcast t.changed);
  Mutex.lock t.w; Unix.close t.fd; Mutex.unlock t.w

let shut t = try Unix.shutdown t.fd Unix.SHUTDOWN_ALL with Unix.Unix_error _ -> ()

(* "unix:/path", or the path *)
let path_of server =
  let p = if String.starts_with ~prefix:"unix:" server then String.sub server 5 (String.length server - 5) else server in
  if p <> "" && p.[0] = '/' then p else raise (Error ("PULSE_SERVER is " ^ server ^ ", not a socket of this machine"))

let connect server =
  let fd = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  (try Unix.connect fd (Unix.ADDR_UNIX (path_of server))
   with Unix.Unix_error (e, _, _) -> Unix.close fd; raise (Error (Unix.error_message e))
      | e -> Unix.close fd; raise e);
  let t = { fd; m = Mutex.create (); changed = Condition.create (); w = Mutex.create ();
            answers = Hashtbl.create 8; streams = Hashtbl.create 4; tag = 0; down = None } in
  ignore (Thread.create reader t);
  try
    (* (no cookie: it knows the ssh that connects as its own user's) *)
    ignore (command t 8 (u32 13 ^ "x" ^ be32 256 ^ String.make 256 '\000'));
    ignore (command t 9 (props [ "application.name", "MyNOS" ]));
    t
  with e -> shut t; raise e

(* {1 Streams} *)

(* what the server asks for, sent: a stream's thread *)
let sender t s =
  let rec go () =
    let next = locked t (fun () ->
        while not s.over && (Queue.is_empty s.waiting || s.credit < 4) do Condition.wait t.changed t.m done;
        if s.over then None
        else begin
          let d = Queue.pop s.waiting in
          let n = min (String.length d) (min (s.credit land lnot 3) 16384) in
          let d = if n = String.length d then d else begin
              (* (the rest is the next again) *)
              let later = Queue.copy s.waiting in
              Queue.clear s.waiting;
              Queue.push (String.sub d n (String.length d - n)) s.waiting;
              Queue.transfer later s.waiting;
              String.sub d 0 n
            end in
          s.credit <- s.credit - n;
          Some d
        end) in
    match next with
    | Some d ->
      message t s.channel d;
      (* (sent only now: close asks for the end once all is) *)
      let n = String.length d / 4 in
      locked t (fun () ->
          s.queued <- s.queued - n; s.sent <- s.sent + n;
          Condition.broadcast t.changed);
      go ()
    | None -> () in
  try go () with Error _ -> ()

(* a number for each stream: those with the same one the server keeps in
   step, and it refuses to join a new one to one that plays *)
let sync = Atomic.make 0

let open_stream t ~rate ~level =
  let ms n = 4 * (rate * n / 1000) in
  let r = command t 3
      ("a\003\002" ^ be32 rate ^ "m\002\001\002" ^ u32 (-1) ^ null ^ u32 (-1) ^ bool false
       (* it plays from the first frame, and again so after a silence *)
       ^ u32 (ms ahead) ^ u32 4 ^ u32 (ms 20) ^ u32 (Atomic.fetch_and_add sync 1) ^ volume level
       ^ String.concat "" (List.init 7 (fun _ -> bool false))
       ^ bool false ^ bool true ^ props [ "media.name", "MyNOS" ]) in
  match r with
  | Num channel :: Num input :: Num credit :: _ ->
    let s = { channel; input; rate; waiting = Queue.create (); queued = 0; sent = 0; credit; over = false;
              at = 0., 0; paused = false } in
    locked t (fun () -> Hashtbl.replace t.streams channel s);
    ignore (Thread.create (sender t) s);
    s
  | _ -> raise (Error "the sound server's reply is short")

let ended t s = if s.over then raise (Error (match t.down with Some w -> w | None -> "the stream has ended"))

(* waits while a second is waiting *)
let write t s data =
  let data = if String.length data land 3 = 0 then data else String.sub data 0 (String.length data land lnot 3) in
  locked t (fun () ->
      ended t s;
      if data <> "" then begin
        Queue.push data s.waiting;
        s.queued <- s.queued + String.length data / 4;
        Condition.broadcast t.changed;
        while not s.over && s.queued > s.rate do Condition.wait t.changed t.m done
      end)

let stop t s =
  let was = locked t (fun () ->
      let w = s.over in
      s.over <- true; Hashtbl.remove t.streams s.channel; Condition.broadcast t.changed; w) in
  if not was then ignore (command t 4 (u32 s.channel))

(* once all has played *)
let close t s =
  locked t (fun () -> while not s.over && s.queued > 0 do Condition.wait t.changed t.m done);
  if not s.over && s.sent > 0 then ignore (command t 12 (u32 s.channel));
  stop t s

let set_volume t s level = ignore (command t 37 (u32 s.input ^ volume level))

let pause t s on =
  ignore (command t 41 (u32 s.channel ^ bool on));
  s.paused <- on; s.at <- 0., 0

(* the frames heard, and those not yet: asked to the server ten times a
   second at most, between them by the clock *)
let position t s =
  let now = Unix.gettimeofday () in
  let clamp n = locked t (fun () -> max 0 (min n s.sent)) in
  let asked, played = s.at in
  let played =
    if now -. asked < 0.1 && not s.paused then clamp (played + int_of_float ((now -. asked) *. float s.rate))
    else match command t 14 (u32 s.channel ^ "T" ^ be32 0 ^ be32 0) with
      | Long latency :: _ :: _ :: _ :: _ :: _ :: Long read :: _ ->
        let n = clamp (Int64.to_int (Int64.div read 4L)
                       - int_of_float (Int64.to_float latency *. float s.rate /. 1e6)) in
        s.at <- now, n; n
      | _ -> clamp s.sent in
  locked t (fun () -> played, s.queued + s.sent - played)
