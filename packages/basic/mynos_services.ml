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
  if Sys.file_exists "/disk/basic" then "/disk/basic/trace.trc"
  else if Sys.file_exists "/disk" then "/disk/trace.trc" else "/tmp/trace.trc"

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
}

(* the tests' system inside MyNOS (basic --test) *)
let doctest_system = {
  Doctest.request_safe; call = call direct; services; describe; trace }
