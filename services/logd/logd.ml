(* logd: each service's output (doc/decisions/service-management.md, 6).

   init starts the services of its second phase, and the packages', with
   MYNOS_SVCOUT=svcout: libmynos sends what they write on fds 1 and 2 to
   this console service (console/1, as a terminal window's), as Write
   requests. logd writes it on, as it was before (its own fd 1: the screen
   and the serial log, where the suite reads it), keeps the last [keep]
   lines of each service, and appends them to /var/log/services/NAME.log
   (rotated at [max_file] bytes into NAME.log.1) once /var/log is there.

   A writer is known by its pid: init says which service a pid is
   (svclog/1's name, right after it starts it); lines written before that
   wait under the pid. Most services write their messages to the kernel's
   log instead (Mynos.log, "httpd: serving..."): logd follows it, and a
   line is a service's by its first word (its name, or its program's, as
   init.rc and the packages' .rc files say), init's by the pid it names
   ("init: httpd.byte (pid 25) ended"). svclog/1 (Svclog) answers a
   service's lines. *)

let keep = 300
let max_file = 256 * 1024
let dir = "/var/log/services"

let lock = Mutex.create ()
let locked f = Mutex.protect lock f

(* a pid's service, once init has said it *)
let names : (int, string) Hashtbl.t = Hashtbl.create 64

(* each service's last lines (a queue: the oldest out first), and what
   waits for its file *)
let lines : (string, string Queue.t) Hashtbl.t = Hashtbl.create 64
let pending : (string, Buffer.t) Hashtbl.t = Hashtbl.create 64

(* a pid's line not ended yet, and its lines before it was named *)
let partial : (int, Buffer.t) Hashtbl.t = Hashtbl.create 64
let early : (int, string list) Hashtbl.t = Hashtbl.create 64

let add_line name l =
  let q = match Hashtbl.find_opt lines name with
    | Some q -> q
    | None -> let q = Queue.create () in Hashtbl.replace lines name q; q in
  Queue.push l q;
  if Queue.length q > keep then ignore (Queue.pop q);
  let b = match Hashtbl.find_opt pending name with
    | Some b -> b
    | None -> let b = Buffer.create 256 in Hashtbl.replace pending name b; b in
  Buffer.add_string b l;
  Buffer.add_char b '\n'

let line_of pid l =
  match Hashtbl.find_opt names pid with
  | Some n -> add_line n l
  | None ->
    let before = Option.value (Hashtbl.find_opt early pid) ~default:[] in
    (* (a writer init never names: its last lines only) *)
    let before = if List.length before >= keep then List.filteri (fun i _ -> i < keep - 1) before
      else before in
    (* (a service's children write here too, never named: 64 pids kept) *)
    if not (Hashtbl.mem early pid) && Hashtbl.length early >= 64 then
      Hashtbl.remove early (Hashtbl.fold (fun p _ m -> min p m) early max_int);
    Hashtbl.replace early pid (l :: before)

(* what a pid wrote: on to the screen as it came, and split into lines
   (a carriage return or an escape sequence kept as they are) *)
let wrote pid data =
  print_string data;
  flush stdout;
  locked (fun () ->
      let b = match Hashtbl.find_opt partial pid with
        | Some b -> b
        | None -> let b = Buffer.create 128 in Hashtbl.replace partial pid b; b in
      String.iter (fun c ->
          if c = '\n' then begin line_of pid (Buffer.contents b); Buffer.clear b end
          else if Buffer.length b < 4096 then Buffer.add_char b c) data)

(* ---- the kernel's log: a line's service by its first word ---- *)

(* a program's or a service's name -> the service: init.rc's, the
   packages' .rc files' (read again when a word is not known) *)
let aliases : (string, string) Hashtbl.t = Hashtbl.create 64

let read_rc file =
  match In_channel.with_open_text file In_channel.input_lines with
  | exception Sys_error _ -> ()
  | lines ->
    List.iter (fun l ->
        let words = List.filter (( <> ) "") (String.split_on_char ' ' (String.trim l)) in
        let base p = let b = Filename.basename p in
          Option.value (Filename.chop_suffix_opt ~suffix:".byte" b) ~default:b in
        let entry provides rest =
          let named, argv = match rest with "-n" :: n :: a -> (n, a) | a -> ("", a) in
          match argv with
          | prog :: _ ->
            let name = if provides <> "" then provides else if named <> "" then named else base prog in
            Hashtbl.replace aliases name name;
            if not (Hashtbl.mem aliases (base prog)) then Hashtbl.replace aliases (base prog) name
          | [] -> () in
        match words with
        | ("start" | "manual" | "driver" | "namespaces" | "respawn") :: rest -> entry "" rest
        | "provide" :: n :: rest -> entry n rest
        | _ -> ()) lines

let read_aliases () =
  read_rc (if Sys.file_exists "/sbin/init.rc" then "/sbin/init.rc" else "init.rc");
  match Sys.readdir "/usr/local/pkg/services" with
  | exception Sys_error _ -> ()
  | files -> Array.iter (fun f ->
      if Filename.check_suffix f ".rc" then read_rc (Filename.concat "/usr/local/pkg/services" f)) files

let reread = ref 0.

let alias w =
  match Hashtbl.find_opt aliases w with
  | Some n -> Some n
  | None ->
    (* (a package installed since: at most every 10 s) *)
    let now = Mynos.uptime () in
    if now -. !reread > 10. then begin reread := now; read_aliases () end;
    Hashtbl.find_opt aliases w

(* "init: ... (pid 25) ..." -> 25 *)
let pid_in l =
  match String.index_opt l '(' with
  | Some i when i + 5 < String.length l && String.sub l i 5 = "(pid " ->
    let j = ref (i + 5) in
    while !j < String.length l && l.[!j] >= '0' && l.[!j] <= '9' do incr j done;
    int_of_string_opt (String.sub l (i + 5) (!j - i - 5))
  | _ -> None

let kernel_line l =
  let first = match String.index_opt l ':' with
    | Some i when i > 0 && i < 24 && not (String.contains (String.sub l 0 i) ' ') -> Some (String.sub l 0 i)
    | _ -> None in
  match first with
  | Some "init" ->
    (* by the pid it names, else by a name among its first words ("init:
       started httpd.byte (pid 25)": logd is told the pid just after) *)
    let by_pid = match pid_in l with
      | Some p -> locked (fun () -> Hashtbl.find_opt names p)
      | None -> None in
    let by_word () =
      List.filteri (fun i _ -> i > 0 && i < 4) (String.split_on_char ' ' l)
      |> List.find_map (fun w ->
          let w = if String.ends_with ~suffix:":" w then String.sub w 0 (String.length w - 1) else w in
          let w = Option.value (Filename.chop_suffix_opt ~suffix:".byte" w) ~default:w in
          if w = "init" then None else Hashtbl.find_opt aliases w) in
    (match (match by_pid with Some n -> Some n | None -> by_word ()) with
     | Some n -> locked (fun () -> add_line n l)
     | None -> ())
  | Some w -> (match alias w with Some n -> locked (fun () -> add_line n l) | None -> ())
  | None -> ()

let kernel_log () =
  read_aliases ();
  let pos = ref (max 0 (Mynos.log_position () - 65536)) in
  let part = Buffer.create 256 in
  while true do
    let s = Mynos.log_read !pos 16384 in
    if s = "" then Mynos.sleep 0.3
    else begin
      pos := !pos + String.length s;
      String.iter (fun c ->
          if c = '\n' then begin kernel_line (Buffer.contents part); Buffer.clear part end
          else if c <> '\r' && Buffer.length part < 4096 then Buffer.add_char part c) s
    end
  done

let named pid name =
  locked (fun () ->
      Hashtbl.replace names pid name;
      match Hashtbl.find_opt early pid with
      | Some l -> Hashtbl.remove early pid; List.iter (add_line name) (List.rev l)
      | None -> ())

(* ---- console/1, as svcout: a console that only takes output ---- *)

module C = Ipc.Make (Console.Protocol)

let console () =
  C.serve "svcout" { C.handle = fun (type a) caller (r : a Console.request) : a ->
      match r with
      | Console.Write s -> wrote caller.Ipc.pid s
      | Console.Read _ -> ""                      (* no input: its end *)
      | Console.Mode _ -> ()
      | Console.Keymap _ -> Console.layout_us
      | Console.Foreground _ -> ()
      | Console.Size -> (80, 25)
      | Console.Ready -> true
      | Console.Front -> 0 }

(* ---- the files, every second, once /var/log is there ---- *)

let rec mkdirs d =
  if not (Sys.file_exists d) then begin
    mkdirs (Filename.dirname d);
    try Sys.mkdir d 0o755 with Sys_error _ -> ()
  end

let append name text =
  let file = Filename.concat dir (name ^ ".log") in
  let size = try Int64.to_int (In_channel.with_open_bin file In_channel.length) with Sys_error _ -> 0 in
  if size + String.length text > max_file then
    (try Sys.rename file (file ^ ".1") with Sys_error _ -> ());
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_append; Open_binary ] 0o644 file
    (fun oc -> output_string oc text)

let files () =
  while true do
    Mynos.sleep 1.0;
    let ready = Sys.file_exists "/var/log" in
    if ready then begin
      mkdirs dir;
      let out = locked (fun () ->
          let l = Hashtbl.fold (fun n b acc ->
              if Buffer.length b > 0 then (n, Buffer.contents b) :: acc else acc) pending [] in
          Hashtbl.iter (fun _ b -> Buffer.clear b) pending;
          l) in
      List.iter (fun (n, t) -> try append n t with Sys_error _ -> ()) out
    end
  done

(* ---- svclog/1 ---- *)

let last n q =
  let all = List.of_seq (Queue.to_seq q) in
  let len = List.length all in
  if n <= 0 || n >= len then all else List.filteri (fun i _ -> i >= len - n) all

let () =
  ignore (Domain.spawn console);
  ignore (Domain.spawn files);
  ignore (Domain.spawn kernel_log);
  Svclog.serve { Svclog.handle = fun (type a) caller (r : a Svclog.request) : a ->
      match r with
      | Svclog.Lines (name, n) ->
        locked (fun () -> match Hashtbl.find_opt lines name with
          | Some q -> last n q
          | None -> [])
      | Svclog.Name (pid, name) ->
        (* init's alone, its children's: a process is named by its parent *)
        let parent = try (List.find (fun p -> p.Mynos.p_pid = pid) (Mynos.processes ())).Mynos.parent
          with Not_found | Mynos.Error _ -> -1 in
        if parent <> caller.Ipc.pid then failwith "a service is named by its parent, init";
        named pid name
      | Svclog.Names ->
        locked (fun () -> List.sort compare (Hashtbl.fold (fun n _ acc -> n :: acc) lines [])) }
