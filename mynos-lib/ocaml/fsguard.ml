(* A file service's check of its callers: see fsguard.mli. *)

external namespace_raw : int -> int -> int -> int = "caml_mynos_namespace"

let ns_of pid = namespace_raw 0 pid 0                  (* MYNOS_NS_OF *)
let generation ns = namespace_raw 2 ns 1               (* MYNOS_NS_GENERATION of ns *)

let clean = Mount.clean

let ask_view pid service = Mount.call (Mount.View (pid, service))

(* namespace, service -> (generation, confined, its folders there). (The
   service too: pagerd asks for the files of all) *)
let cache : (int * string, int * bool * (string * bool * bool) list) Hashtbl.t = Hashtbl.create 8
let lock = Mutex.create ()

let seen pid service ns =
  let gen = generation ns in
  match Mutex.protect lock (fun () -> Hashtbl.find_opt cache (ns, service)) with
  | Some (g, c, l) when g = gen -> (c, l)
  | _ ->
    let c, l = try ask_view pid service with _ -> (true, []) in
    Mutex.protect lock (fun () -> Hashtbl.replace cache (ns, service) (gen, c, l));
    (c, l)

let inside root name = root = "" || name = root || String.starts_with ~prefix:(root ^ "/") name

let check caller ~service name ~write =
  let pid = caller.Ipc.pid in
  let ns = ns_of pid in
  if ns > 0 then begin
    let confined, folders = seen pid service ns in
    if confined then begin
      let name = clean name in
      match List.fold_left (fun best ((root, _, _) as f) ->
          if inside root name then
            match best with
            | Some (r, _, _) when String.length r >= String.length root -> best
            | _ -> Some f
          else best) None folders with
      | None | Some (_, _, true) -> Fs.fail Fs.denied
      | Some (_, ro, false) -> if write && ro then Fs.fail Fs.read_only
    end
  end

let confined pid ~service =
  let ns = ns_of pid in
  ns > 0 && fst (seen pid service ns)

let may_set caller ~service ~writable =
  if not writable && confined caller.Ipc.pid ~service then Fs.fail Fs.denied

let reaches pid ~service =
  let ns = ns_of pid in
  ns <= 0 || (let confined, folders = seen pid service ns in
              not confined || List.exists (fun (_, _, hidden) -> not hidden) folders)

let changes = Fs.(o_write lor o_creat lor o_trunc lor o_append)

let guard (type a) caller ~service (r : a Fs.request) =
  match r with
  | Fs.Open (name, flags) -> check caller ~service name ~write:(flags land changes <> 0)
  | Fs.List name -> check caller ~service name ~write:false
  | Fs.Remove name | Fs.Mkdir name | Fs.Rmdir name -> check caller ~service name ~write:true
  | Fs.Rename (a, b) | Fs.Link (a, b) -> check caller ~service a ~write:true; check caller ~service b ~write:true
  | Fs.Stat (name, _) | Fs.Readlink name -> check caller ~service name ~write:false
  | Fs.Set ((-1, name, _), _) | Fs.Symlink (_, name) -> check caller ~service name ~write:true
  | _ -> ()

let child_of pid parent =
  List.exists (fun (p : Mynos.process) -> p.p_pid = pid && p.parent = parent) (Mynos.processes ())

let heir ~caller ~owner pid =
  let who = if pid = 0 then caller else pid in
  if (pid <> 0 && owner <> caller) || not (child_of who owner) then Fs.fail Fs.denied;
  who

let the_pager = ref (-1)
let lives pid = match Mynos.process_info pid with
  | Some { Mynos.alive; _ } -> alive | None -> false | exception Mynos.Error _ -> false

let pager () =
  if !the_pager < 0 || not (lives !the_pager) then
    the_pager := (match List.find_opt (fun (n, _, _) -> n = "pager") (Mynos.registered ()) with
        | Some (_, _, owner) -> owner | None -> -1 | exception _ -> -1);
  !the_pager

type held = { mutable times : int; mutable by : int }
let not_held () = { times = 0; by = -1 }
let hold h pid = if h.by <> pid then (h.by <- pid; h.times <- 0); h.times <- h.times + 1
let let_go h pid = if h.by = pid && h.times > 0 then h.times <- h.times - 1
let held h = h.times > 0 && (lives h.by || (h.times <- 0; false))
