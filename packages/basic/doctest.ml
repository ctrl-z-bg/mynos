(* The examples of a Markdown file run as tests (doc/decisions/basic.md,
   "How the examples are tests"): a ```basic block and the ```output
   block after it, a ```session block. ⟨Esc⟩ presses Esc once what comes
   before it has been written; ⟨type Ada⟩ types Ada and Enter; ⟨key q⟩
   (or ⟨key left⟩...) presses a key for INKEY$; ⟨hold left⟩ and
   ⟨release left⟩ (the arrows, space) hold a key down and let it go, for
   STICK and STRIG, one at each time they ask. RND gives the same
   numbers in every run (a seed of the tests').

   basic --test FILE.md... (and tests/basic/host.sh on the host): the
   exit status is 1 if one fails. *)

type event =
  | Expect of string                    (* written by the machine *)
  | Command of string                   (* typed at Ready.: "> " in a session *)
  | Esc
  | Type of string                      (* typed for an INPUT *)
  | Key of string                       (* pressed for INKEY$, as INKEY$ gives it *)
  | Hold of int * bool                  (* an arrow or space held down (true) or let go: STICK, STRIG *)

module Str_find = struct
  let find s w =
    let n = String.length s and m = String.length w in
    let rec go i = if i + m > n then raise Not_found else if String.sub s i m = w then i else go (i + 1) in
    go 0
end

(* ⟨key …⟩: a character, or a key's name; as INKEY$ gives it (the MSX's
   codes for the arrows) *)
let key_of name =
  match String.lowercase_ascii name with
  | "left" -> "\029" | "right" -> "\028" | "up" -> "\030" | "down" -> "\031"
  | "enter" -> "\r" | "backspace" -> "\b" | "space" -> " "
  | _ -> name

(* ⟨hold …⟩, ⟨release …⟩: the key's bit in Interp.host's held *)
let held_bit name =
  match String.lowercase_ascii name with
  | "up" -> 1 | "right" -> 2 | "down" -> 4 | "left" -> 8 | "space" -> 16
  | _ -> failwith ("doctest: no key to hold " ^ name)

(* "Name? ⟨type Ada⟩" -> Expect "Name? ", Type "Ada"; ⟨Esc⟩, ⟨key q⟩ *)
let events_of_line ~session line =
  if session && String.length line >= 2 && String.sub line 0 2 = "> " then
    [ Command (String.sub line 2 (String.length line - 2)) ]
  else begin
    let opening = "⟨" and closing = "⟩" in
    let find s w = try Some (Str_find.find s w) with Not_found -> None in
    let cut s i = String.sub s i (String.length s - i) in
    let rec go s acc text_before =
      match find s opening with
      | Some i when (match find (cut s i) closing with Some _ -> true | None -> false) ->
        let acc = if i > 0 then Expect (String.sub s 0 i) :: acc else acc in
        let rest = cut s (i + String.length opening) in
        let k = Str_find.find rest closing in
        let inside = String.sub rest 0 k in
        let after = cut rest (k + String.length closing) in
        let starts p = String.length inside > String.length p && String.sub inside 0 (String.length p) = p in
        if inside = "Esc" then go after (Esc :: acc) (text_before || i > 0)
        else if starts "type " then go after (Type (cut inside 5) :: acc) false
        else if starts "key " then go after (Key (key_of (cut inside 4)) :: acc) (text_before || i > 0)
        else if starts "hold " then go after (Hold (held_bit (cut inside 5), true) :: acc) (text_before || i > 0)
        else if starts "release " then go after (Hold (held_bit (cut inside 8), false) :: acc) (text_before || i > 0)
        else go after (Expect (opening ^ inside ^ closing) :: acc) true
      | _ ->
        (match acc with
         | Type _ :: _ when s = "" -> List.rev acc
         | (Esc | Key _ | Hold _) :: _ when s = "" -> List.rev (if text_before then Expect "\n" :: acc else acc)
         | _ -> List.rev (Expect (s ^ "\n") :: acc)) in
    go line [] false
  end

(* the transcript the events expect *)
let transcript events =
  String.concat "" (List.map (function
      | Expect s -> s
      | Command c -> "> " ^ c ^ "\n"
      | Esc | Key _ | Hold _ -> ""
      | Type w -> w ^ "\n") events)

let rstrip s =
  let n = ref (String.length s) in
  while !n > 0 && (s.[!n - 1] = ' ' || s.[!n - 1] = '\n') do decr n done;
  String.sub s 0 !n

let lines_of s = List.map (fun l -> let n = ref (String.length l) in
                            while !n > 0 && l.[!n - 1] = ' ' do decr n done; String.sub l 0 !n)
    (String.split_on_char '\n' (rstrip s))

(* {1 Running one example} *)

(* {1 The things of 2026, for the tests}

   The model is the fake provider (it answers "echo: " and the
   question), or none (<!-- test: no model -->); the network a fake
   server for the hosts of .test; the services and the recorder MyNOS's
   own, when the tests run inside it (basic --test gives them), for the
   examples marked <!-- test: mynos --> *)

type system = {
  request_safe : string -> string -> bool;
  call : string -> string -> string -> float -> string;
  services : unit -> string;
  describe : string -> string;
  trace : bool -> string;
}

let no_system = {
  request_safe = (fun _ _ -> raise (Value.Error "No services here"));
  call = (fun _ _ _ _ -> raise (Value.Error "No services here"));
  services = (fun () -> raise (Value.Error "No services here"));
  describe = (fun _ -> raise (Value.Error "No services here"));
  trace = (fun _ -> raise (Value.Error "No recorder here"));
}

let pages = [
  "/hello.txt", "Hello, BASIC!";
  "/data.json", {|{"name": "MyNOS BASIC", "year": 2026, "tags": ["retro", "exact"], "parent": null}|};
]

(* SHARE's directory in the tests: served by the .test hosts as /basic;
   a directory of its own, or the temporary directory itself where one
   cannot be made (MyNOS's /tmp) *)
let share_root =
  let tmp = Filename.get_temp_dir_name () in
  let d = Filename.concat tmp "basic-share-test" in
  (try Sys.mkdir d 0o755 with Sys_error _ -> ());
  if Sys.file_exists d && Sys.is_directory d then d else tmp

let fake_http _meth url _body _headers _timeout =
  let host = Interp.host_of url in
  if not (String.ends_with ~suffix:".test" host) then raise (Value.Error ("Network error: host not found"));
  let i = String.index_from url (String.index url ':' + 3) '/' in
  let path = String.sub url i (String.length url - i) in
  match List.assoc_opt path pages with
  | Some body -> (200, "OK", body)
  | None ->
    let shared = "/basic/" in
    let n = String.length shared in
    if String.length path > n && String.sub path 0 n = shared && not (String.contains path '\\')
       && not (String.length path > n + 1 && String.sub path n 2 = "..") then
      match In_channel.with_open_bin (Filename.concat share_root (String.sub path n (String.length path - n)))
              In_channel.input_all with
      | body -> (200, "OK", body)
      | exception Sys_error _ -> (404, "Not Found", "")
    else (404, "Not Found", "")

(* LINK, for the tests: two ends of a pipe of lines, in this process;
   the machine waiting is 127.0.0.1, and a link to any address reaches it *)
let fake_waiting : (Interp.link -> unit) option ref = ref None
let fake_lock = Mutex.create ()

let fake_pair sleep =
  let m = Mutex.create () and closed = ref false in
  let ab = Queue.create () and ba = Queue.create () in
  let side inq outq = {
    Interp.peer = "127.0.0.1";
    send_line = (fun s -> Mutex.protect m (fun () ->
        if !closed then raise (Value.Error "Link lost");
        Queue.add s outq));
    recv_line = (fun t ->
        let rec go w =
          match Mutex.protect m (fun () ->
              if not (Queue.is_empty inq) then `Line (Queue.pop inq)
              else if !closed then `Gone else `Nothing) with
          | `Line s -> Some s
          | `Gone -> raise End_of_file
          | `Nothing -> if w >= t then None else (sleep 0.005; go (w +. 0.005)) in
        go 0.);
    close = (fun () -> Mutex.protect m (fun () -> closed := true));
  } in
  (side ba ab, side ab ba)

let fake_link_wait sleep check waiting =
  let got = ref None in
  Mutex.protect fake_lock (fun () -> fake_waiting := Some (fun l -> got := Some l));
  waiting "127.0.0.1";
  let rec go () =
    match Mutex.protect fake_lock (fun () -> !got) with
    | Some l -> l
    | None -> check (); sleep 0.005; go () in
  Fun.protect ~finally:(fun () -> Mutex.protect fake_lock (fun () -> fake_waiting := None)) go

(* echo.test: a machine of the tests' own that sends back what it gets *)
let echo sleep =
  let mine, its = fake_pair sleep in
  ignore (Domain.spawn (fun () ->
      let rec go () =
        match its.Interp.recv_line 0.05 with
        | Some l -> its.Interp.send_line l; go ()
        | None -> go ()
        | exception _ -> () in
      go ()));
  { mine with Interp.peer = "echo.test" }

let fake_link_to sleep addr =
  if addr = "echo.test" then echo sleep else
  Mutex.protect fake_lock (fun () ->
      match !fake_waiting with
      | Some give ->
        let a, b = fake_pair sleep in
        fake_waiting := None;
        give b;
        a
      | None -> raise (Value.Error ("Cannot link with " ^ addr)))

(* the machine's font and palette, for the tests' screen (the window's) *)
let font_text = ref ""
let palette_text = ref ""
let manual_dir = ref ""                 (* HELP's *)

let run_example ?(model = true) ?(system = no_system) ?(sleep = fun _ -> Domain.cpu_relax ()) ~session (program : string list) (expected : event list) =
  let out = Buffer.create 256 in
  let column = ref 0 in
  let pending = ref expected in
  let consumed = Buffer.create 256 in      (* the transcript of the events passed *)
  let rec skip_expects () =
    match !pending with
    | Expect s :: rest -> Buffer.add_string consumed s; pending := rest; skip_expects ()
    | _ -> () in
  let print s =
    Buffer.add_string out s;
    String.iter (fun c -> if c = '\n' then column := 0 else if Char.code c land 0xC0 <> 0x80 then incr column) s in
  let ready_for_event () =
    (* the machine has written what comes before the next event *)
    let before = Buffer.length consumed + (let rec go acc = function
        | Expect s :: rest -> go (acc + String.length s) rest
        | _ -> acc in go 0 !pending) in
    Buffer.length out >= before in
  let next_event () =
    let rec go = function
      | Expect _ :: rest -> go rest
      | e :: _ -> Some e
      | [] -> None in
    go !pending in
  let take_event () =
    skip_expects ();
    match !pending with
    | e :: rest -> pending := rest; (match e with
        | Command c -> Buffer.add_string consumed ("> " ^ c ^ "\n")
        | Type w -> Buffer.add_string consumed (w ^ "\n")
        | _ -> ())
    | [] -> () in
  let clock = ref 1000. in
  (* RND as the same numbers in every run of the tests (RANDOMIZE alone
     still draws a seed of its own) *)
  Random.init 2026;
  (* a screen of the test's own, the window's colours: the drawing
     statements run as in the window, POINT, XSIZE and HIT read it (what
     PRINT writes goes to the test's text, not to it) *)
  let held = ref 0 in                  (* the keys held down: ⟨hold …⟩ *)
  let screen = Screen.create (Screen.parse_font !font_text) (Screen.parse_palette !palette_text) in
  let host = {
    Interp.print;
    column = (fun () -> !column);
    input = (fun () ->
        match next_event () with
        | Some (Type w) -> take_event (); print (w ^ "\n"); Some w
        | Some Esc -> take_event (); None
        | _ -> None);
    poll = (fun () ->
        match next_event () with
        | Some Esc when ready_for_event () -> take_event (); true
        | _ -> false);
    on_break = (fun _ -> ());
    (* WAIT moves a clock of the test's own, which TIMER reads *)
    command = (fun k args ->
        match k, args with
        | "WAIT", [ Value.Num n ] -> clock := !clock +. Number.to_float n
        | _ -> ignore (Screen.command screen k args));
    point = (fun x y ->
        if x < 0 || y < 0 || x >= screen.Screen.width || y >= screen.Screen.height then -1
        else Screen.pixel screen x y);
    (* a key of the transcript, once what comes before it is written *)
    inkey = (fun () ->
        match next_event () with
        | Some (Key k) when ready_for_event () -> take_event (); k
        | _ -> "");
    held = (fun () ->
        (match next_event () with
         | Some (Hold (b, down)) when ready_for_event () ->
           take_event (); held := if down then !held lor b else !held land lnot b
         | _ -> ());
        !held);
    timer = (fun () -> !clock);
    ask = (fun _system q _timeout ->
        if model then ("echo: " ^ q, 10 + String.length q)
        else raise (Value.Error "No language model (llm.env)"));
    http = fake_http;
    request_safe = system.request_safe;
    call = system.call;
    confirm = (fun question ->
        print question;
        match next_event () with
        | Some (Type w) -> take_event (); print (w ^ "\n"); if w = "" then 'N' else Char.uppercase_ascii w.[0]
        | _ -> print "\n"; 'N');
    services = system.services;
    describe = system.describe;
    trace = system.trace;
    sleep;
    playing = (fun _ -> false);
    query = Screen.query screen;
    link_wait = fake_link_wait sleep;
    link_to = fake_link_to sleep;
  } in
  let r = Repl.create host in
  Repl.set_host r host;
  (* going back, what the program writes again is not the test's *)
  r.Repl.quiet_back <- true;
  r.Repl.at_run <- (fun () -> Screen.at_run screen);
  r.Repl.manual <- !manual_dir;
  r.Repl.snapshot <- (fun () -> Screen.snapshot screen);
  r.Repl.dir <- Filename.get_temp_dir_name ();
  (* SHARE: nothing shared at each example's start *)
  r.Repl.share_dir <- share_root;
  List.iter (fun e -> try Sys.remove (Filename.concat share_root (Repl.field_s e "name" ^ ".bas")) with Sys_error _ -> ())
    (Repl.read_index r);
  (try Sys.remove (Repl.index_file r) with Sys_error _ -> ());
  r.Repl.address <- (fun () -> "example.test");
  if session then begin
    r.Repl.read <- (fun () ->
        match next_event () with
        | Some (Command c) -> take_event (); print ("> " ^ c ^ "\n"); Some c
        | Some Esc -> take_event (); None
        | _ -> None);
    Repl.main r
  end else
    ignore (Repl.batch r program);
  let got = lines_of (Buffer.contents out) and want = lines_of (transcript expected) in
  (got = want, Buffer.contents out, transcript expected,
   List.filter (function Expect _ -> false | _ -> true) !pending)

(* {1 Markdown} *)

type example = {
  at : int;
  session : bool;
  program : string list;
  output : string list;
  compile_only : bool;                  (* a program without output: it must be BASIC *)
  no_model : bool;                      (* <!-- test: no model --> before it *)
  mynos : bool;                         (* <!-- test: mynos -->: only inside MyNOS *)
  not_yet : bool;                       (* <!-- test: not yet -->: a statement still to be made *)
}

let examples file =
  let ic = open_in_bin file in
  let lines = ref [] in
  (try while true do lines := input_line ic :: !lines done with End_of_file -> ());
  close_in ic;
  let a = Array.of_list (List.rev !lines) in
  let n = Array.length a in
  let block i =
    (* the lines of the block whose fence is at i, and the line after it *)
    let j = ref (i + 1) in
    while !j < n && String.trim a.(!j) <> "```" do incr j done;
    (Array.to_list (Array.sub a (i + 1) (!j - i - 1)), !j + 1) in
  let out = ref [] in
  let i = ref 0 in
  while !i < n do
    let l = String.trim a.(!i) in
    (* the marks of the line before the fence *)
    let mark w = !i > 0 && String.trim a.(!i - 1) = "<!-- test: " ^ w ^ " -->" in
    let no_model = mark "no model" and mynos = mark "mynos" and not_yet = mark "not yet" in
    if l = "```basic" then begin
      let prog, after = block !i in
      if after < n && String.trim a.(after) = "```output" then begin
        let output, after2 = block after in
        out := { at = !i + 1; session = false; program = prog; output; compile_only = false; no_model; mynos; not_yet } :: !out;
        i := after2
      end else begin
        out := { at = !i + 1; session = false; program = prog; output = []; compile_only = true; no_model; mynos; not_yet } :: !out;
        i := after
      end
    end else if l = "```session" then begin
      let s, after = block !i in
      out := { at = !i + 1; session = true; program = []; output = s; compile_only = false; no_model; mynos; not_yet } :: !out;
      i := after
    end else incr i
  done;
  List.rev !out

(* only inside MyNOS: the services, the recorder *)
let later ~inside e = e.mynos && not inside

let quiet_host = {
  Interp.print = ignore; column = (fun () -> 0); input = (fun () -> None); poll = (fun () -> false);
  on_break = ignore; command = (fun _ _ -> ()); point = (fun _ _ -> -1); inkey = (fun () -> ""); held = (fun () -> 0);
  timer = (fun () -> 0.);
  ask = (fun _ _ _ -> ("", 0)); http = fake_http; request_safe = (fun _ _ -> true);
  call = (fun _ _ _ _ -> "null"); confirm = (fun _ -> 'N'); services = (fun () -> "");
  describe = (fun _ -> ""); trace = (fun _ -> ""); sleep = ignore; playing = (fun _ -> false);
  query = (fun _ _ -> Value.Null);
  link_wait = (fun _ _ -> raise (Value.Error "No network here"));
  link_to = (fun _ -> raise (Value.Error "No network here"));
}

let run ?system ?sleep ?(font = "") ?(palette = "") ?(manual = "") args =
  font_text := font;
  palette_text := palette;
  manual_dir := manual;
  let inside = system <> None in
  (* a directory: its .md files, in order *)
  let files = List.concat_map (fun a ->
      if Sys.file_exists a && Sys.is_directory a then
        List.map (Filename.concat a)
          (List.sort compare (List.filter (fun f -> Filename.check_suffix f ".md") (Array.to_list (Sys.readdir a))))
      else [ a ]) args in
  let failed = ref 0 and passed = ref 0 and skipped = ref 0 and not_yet = ref 0 in
  List.iter (fun file ->
      List.iter (fun e ->
          if e.not_yet then incr not_yet
          else if later ~inside e then incr skipped
          else if e.compile_only then begin
            match Interp.compile (Interp.create quiet_host) e.program with
            | _ -> incr passed
            | exception Interp.Compile_error (m, loc) ->
              incr failed;
              Printf.printf "FAIL %s:%d: %s\n" file e.at (Interp.error_text m loc)
          end else begin
            let events = List.concat_map (events_of_line ~session:e.session) e.output in
            match run_example ~model:(not e.no_model) ?system ?sleep ~session:e.session e.program events with
            | true, _, _, [] -> incr passed
            | ok, got, want, _ ->
              incr failed;
              Printf.printf "FAIL %s:%d%s\n--- expected\n%s--- got\n%s---\n" file e.at
                (if ok then " (events not used)" else "") want got
            | exception ex ->
              incr failed;
              Printf.printf "FAIL %s:%d: %s\n" file e.at (Printexc.to_string ex)
          end) (examples file)) files;
  Printf.printf "basic examples: %d passed, %d failed, %d for later%s\n%!" !passed !failed !skipped
    (if !not_yet > 0 then Printf.sprintf ", %d not yet made" !not_yet else "");
  if !failed > 0 then 1 else 0
