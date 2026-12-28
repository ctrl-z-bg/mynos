(* MyNOS BASIC and the things of 2026 (doc/decisions/basic.md, "Phase
   3"): the language model (llmd, Llm), the network (Http), MyNOS's
   typed services (Ipc.describe, Tools) and the recorder (Tracer).

   Each waiting call goes through [await]: the window's runs it in a
   thread and goes on drawing, with Esc heard (window.ml); here, on
   standard output, it simply runs. *)

let fail m = raise (Value.Error m)

type await = { await : 'a. what:string -> timeout:float -> (unit -> 'a) -> 'a }

(* without a window: the call made here (the machine left to the other
   tasks meanwhile) *)
let direct = { await = (fun ~what:_ ~timeout:_ f -> Interp.released f) }

(* {1 The model} *)

let ask aw system question timeout =
  let l = try Llm.connect () with _ -> fail "No language model (llm.env)" in
  let chat = { Llm.chat with Llm.system; messages = [ Llm.user question ] } in
  match aw.await ~what:"the model" ~timeout (fun () -> Llm.call l (Llm.Chat chat)) with
  | a -> (Llm.text a, a.Llm.input_tokens + a.Llm.output_tokens)
  | exception Ipc.Remote_error (_, m) ->
    if String.starts_with ~prefix:"no model configured" m then fail "No language model (llm.env)"
    else fail ("Model: " ^ m)
  | exception Mynos.Error _ -> fail "No language model (llm.env)"

(* {1 The network} *)

let http aw meth url body headers timeout =
  let timeout_ms = int_of_float (timeout *. 1000.) in
  match aw.await ~what:"the network" ~timeout (fun () ->
      Http.request ~meth ~headers ?body ~timeout:timeout_ms url) with
  | r -> (r.Http.status, r.Http.reason, r.Http.body)
  | exception Http.Error m -> fail ("Network error: " ^ m)
  | exception Mynos.Error _ -> fail "Network error: no network"

(* {1 The services} *)

let description name =
  try Ipc.describe ~timeout:2. name with
  | Mynos.Error _ -> fail ("No service " ^ name)
  | Ipc.Remote_error _ -> fail (name ^ " does not describe itself")

let request_safe svc req =
  let d = description svc in
  match List.find_opt (fun r -> r.Ipc.name = req) d.Ipc.requests with
  | Some r -> r.Ipc.safe
  | None -> fail (Printf.sprintf "No request %s/%s" svc req)

let call aw svc req json timeout =
  let tools = try Tools.of_service svc with _ -> fail ("No service " ^ svc) in
  let t = try Tools.find tools (svc ^ "_" ^ req) with Not_found -> fail (Printf.sprintf "No request %s/%s" svc req) in
  match aw.await ~what:svc ~timeout (fun () -> Tools.call t json) with
  | r -> r
  | exception Ipc.Remote_error (_, m) -> fail (Printf.sprintf "%s/%s: %s" svc req m)
  | exception Failure m -> fail (Printf.sprintf "%s/%s: %s" svc req m)

(* a shape, in the compact notation of displayd's descriptions *)
let rec shape = function
  | Wire.Unit -> "U" | Wire.Bool -> "B" | Wire.Int -> "I" | Wire.Float -> "F" | Wire.String -> "S"
  | Wire.Option s -> "?" ^ shape s
  | Wire.List s -> "L<" ^ shape s ^ ">"
  | Wire.Tuple l -> "(" ^ String.concat "," (List.map shape l) ^ ")"
  | Wire.Named (n, s) -> n ^ ":" ^ shape s
  | Wire.Variant cs -> "V(" ^ String.concat "," (List.map (fun (_, n, s) ->
      if s = Wire.Unit then n else n ^ "=" ^ shape s) cs) ^ ")"
  | Wire.Rec (_, s) -> shape s
  | Wire.Var v -> v

let services () =
  let names = List.sort_uniq compare (List.map (fun (n, _, _) -> n) (Mynos.registered ())) in
  let lines = List.map (fun n ->
      let proto = try (Ipc.describe ~timeout:0.5 n).Ipc.protocol with _ -> "" in
      Printf.sprintf "%-12s %s\n" n proto) names in
  String.concat "" lines

let describe svc =
  let d = description svc in
  let b = Buffer.create 512 in
  Buffer.add_string b (Printf.sprintf "%s (%s): %s\n" svc d.Ipc.protocol d.Ipc.summary);
  List.iter (fun r ->
      Buffer.add_string b (Printf.sprintf "%s %s -> %s%s\n" r.Ipc.name (shape r.Ipc.args)
                             (shape r.Ipc.reply) (if r.Ipc.safe then "  (reads)" else ""))) d.Ipc.requests;
  Buffer.contents b

(* {1 The recorder} *)

let trace_file () =
  if Sys.file_exists (Repl.home ^ "/basic") then (Repl.home ^ "/basic/trace.trc")
  else if Sys.file_exists Repl.home then (Repl.home ^ "/trace.trc") else "/tmp/trace.trc"

(* the calls this process made, and the ones made for them, nested;
   the window's own (display, sound) left out *)
let report rc file =
  let me = Mynos.getpid () in
  let calls = Tracer.calls rc in
  let quiet c = let p = Tracer.program rc c.Tracer.server in p = "displayd" || p = "soundd" in
  let rec keep acc depth_ok = function
    | [] -> List.rev acc
    | c :: rest ->
      if c.Tracer.depth = 0 then begin
        if c.Tracer.client = me && not (quiet c) then keep (c :: acc) true rest
        else keep acc false rest
      end else if depth_ok then keep (c :: acc) true rest
      else keep acc false rest in
  let mine = keep [] false calls in
  let b = Buffer.create 1024 in
  List.iteri (fun i c ->
      if i < 40 then begin
        let ms = if Float.is_nan c.Tracer.finish then "" else Printf.sprintf "%.1f ms" (c.Tracer.finish -. c.Tracer.start) in
        Buffer.add_string b (Printf.sprintf "%s%s > %s %s %s\n" (String.make (2 * c.Tracer.depth) ' ')
                               (Tracer.name rc c.Tracer.client) (Tracer.name rc c.Tracer.server)
                               c.Tracer.request ms)
      end) mine;
  Buffer.add_string b (Printf.sprintf "TRACE: %d calls, kept in %s\n" (List.length mine) file);
  Buffer.contents b

let trace on =
  if on then begin
    (try Tracer.start () with Tracer.Busy -> fail "The recorder is busy");
    ""
  end else begin
    let file = trace_file () in
    match Tracer.stop_and_save file with
    | rc -> report rc file
    | exception Sys_error _ ->
      let rc = Tracer.stop_and_get () in
      report rc "(not kept: cannot write)"
  end

(* {1 LINK: two machines (doc/decisions/basic.md, "LINK")}

   TCP, port 6502; each message a line. The socket is the process's:
   the link's reader (a domain of its own) has its own connection to
   netd, the senders share the one that made it, one at a time. *)

let link_port = 6502

let timed_out m = String.length m >= 7 && String.sub m 0 7 = "timeout"

let link_of n peer s =
  let buf = Buffer.create 256 and rn = ref None in
  let take_line () =
    let b = Buffer.contents buf in
    match String.index_opt b '\n' with
    | Some i ->
      Buffer.clear buf;
      Buffer.add_string buf (String.sub b (i + 1) (String.length b - i - 1));
      Some (String.sub b 0 i)
    | None -> None in
  {
    Interp.peer;
    send_line = (fun l ->
        try ignore (Net.call n (Net.Send (s, l ^ "\n")))
        with Ipc.Remote_error _ | Mynos.Error _ -> raise (Value.Error "Link lost"));
    recv_line = (fun t ->
        match take_line () with
        | Some l -> Some l
        | None ->
          let r = match !rn with Some r -> r | None -> let r = Net.connect () in rn := Some r; r in
          (try Net.call r (Net.Set_timeout (s, max 1 (int_of_float (t *. 1000.))))
           with Ipc.Remote_error _ | Mynos.Error _ -> raise End_of_file);
          match Net.call r (Net.Recv (s, 16384)) with
          | "" -> raise End_of_file
          | data -> Buffer.add_string buf data; take_line ()
          | exception Ipc.Remote_error (_, m) when timed_out m -> None
          | exception (Ipc.Remote_error _ | Mynos.Error _) -> raise End_of_file);
    close = (fun () -> try Net.call n (Net.Close s) with Ipc.Remote_error _ | Mynos.Error _ -> ());
  }

let is_address a = a <> "" && String.for_all (fun c -> c = '.' || (c >= '0' && c <= '9')) a

let link_to addr =
  let fail () = raise (Value.Error ("Cannot link with " ^ addr)) in
  match Net.connect () with
  | exception (Ipc.Remote_error _ | Mynos.Error _ | Failure _) -> raise (Value.Error "No network")
  | n ->
    let ip = if is_address addr then addr
      else try Net.call n (Net.Resolve addr) with Ipc.Remote_error _ | Mynos.Error _ -> fail () in
    match Net.call n (Net.Connect (ip, link_port)) with
    | s -> link_of n ip s
    | exception (Ipc.Remote_error _ | Mynos.Error _) -> fail ()

let link_wait check waiting =
  match Net.connect () with
  | exception (Ipc.Remote_error _ | Mynos.Error _ | Failure _) -> raise (Value.Error "No network")
  | n ->
    let address = try (Net.call n Net.Config).Net.address with Ipc.Remote_error _ | Mynos.Error _ -> "?" in
    let l = try Net.call n (Net.Listen link_port)
      with Ipc.Remote_error (_, m) | Mynos.Error (m, _) -> raise (Value.Error ("Cannot wait for a link: " ^ m)) in
    Fun.protect ~finally:(fun () -> try Net.call n (Net.Close l) with Ipc.Remote_error _ | Mynos.Error _ -> ())
      (fun () ->
         (try Net.call n (Net.Set_timeout (l, 200)) with Ipc.Remote_error _ | Mynos.Error _ -> ());
         waiting address;
         let rec go () =
           check ();
           match Net.call n (Net.Accept l) with
           | s, peer, _ ->
             (try Net.call n (Net.Set_timeout (s, 0)) with Ipc.Remote_error _ | Mynos.Error _ -> ());
             link_of n peer s
           | exception Ipc.Remote_error (_, m) when timed_out m -> go ()
           | exception (Ipc.Remote_error (_, m) | Mynos.Error (m, _)) -> raise (Value.Error ("Cannot wait for a link: " ^ m)) in
         go ())

(* {1 A host's fields} *)

let host_fields ?(aw = direct) (h : Interp.host) = {
  h with
  Interp.ask = ask aw;
  http = http aw;
  request_safe;
  call = call aw;
  services;
  describe;
  trace;
  link_wait;
  link_to;
}

(* the tests' system inside MyNOS (basic --test) *)
let doctest_system = {
  Doctest.request_safe; call = call direct; services; describe; trace }
